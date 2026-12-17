-- Databricks cost queries (Unity Catalog system tables).
-- Cost = usage_quantity * list price effective at the time of usage.

-- 1. Daily list cost by SKU, last 90 days
SELECT u.usage_date,
       u.sku_name,
       SUM(u.usage_quantity * p.pricing.default) AS list_cost_usd
FROM system.billing.usage u
JOIN system.billing.list_prices p
  ON u.sku_name = p.sku_name
 AND u.cloud = p.cloud
 AND u.usage_start_time >= p.price_start_time
 AND (p.price_end_time IS NULL OR u.usage_start_time < p.price_end_time)
WHERE u.usage_date >= current_date() - INTERVAL 90 DAYS
GROUP BY ALL
ORDER BY u.usage_date, list_cost_usd DESC;

-- 2. Top 20 jobs by cost, last 30 days (with job name and owner)
WITH job_cost AS (
  SELECT u.workspace_id,
         u.usage_metadata.job_id AS job_id,
         SUM(u.usage_quantity * p.pricing.default) AS list_cost_usd,
         COUNT(DISTINCT u.usage_metadata.job_run_id) AS runs
  FROM system.billing.usage u
  JOIN system.billing.list_prices p
    ON u.sku_name = p.sku_name AND u.cloud = p.cloud
   AND u.usage_start_time >= p.price_start_time
   AND (p.price_end_time IS NULL OR u.usage_start_time < p.price_end_time)
  WHERE u.usage_metadata.job_id IS NOT NULL
    AND u.usage_date >= current_date() - INTERVAL 30 DAYS
  GROUP BY ALL
),
jobs AS (
  SELECT workspace_id, job_id, name, run_as,
         ROW_NUMBER() OVER (PARTITION BY workspace_id, job_id ORDER BY change_time DESC) AS rn
  FROM system.lakeflow.jobs
)
SELECT c.*, j.name, j.run_as, c.list_cost_usd / NULLIF(c.runs, 0) AS cost_per_run
FROM job_cost c
LEFT JOIN jobs j ON c.workspace_id = j.workspace_id AND c.job_id = j.job_id AND j.rn = 1
ORDER BY list_cost_usd DESC
LIMIT 20;

-- 3. Jobs that ran on ALL-PURPOSE compute (should usually be job compute)
SELECT u.usage_metadata.job_id, u.usage_metadata.cluster_id,
       SUM(u.usage_quantity) AS dbus
FROM system.billing.usage u
WHERE u.sku_name LIKE '%ALL_PURPOSE%'
  AND u.usage_metadata.job_id IS NOT NULL
  AND u.usage_date >= current_date() - INTERVAL 30 DAYS
GROUP BY ALL
ORDER BY dbus DESC;

-- 4. Cost by tag (chargeback). Change 'cost_center' to your tag key.
SELECT COALESCE(u.custom_tags['cost_center'], '(untagged)') AS cost_center,
       SUM(u.usage_quantity * p.pricing.default) AS list_cost_usd
FROM system.billing.usage u
JOIN system.billing.list_prices p
  ON u.sku_name = p.sku_name AND u.cloud = p.cloud
 AND u.usage_start_time >= p.price_start_time
 AND (p.price_end_time IS NULL OR u.usage_start_time < p.price_end_time)
WHERE u.usage_date >= current_date() - INTERVAL 30 DAYS
GROUP BY ALL
ORDER BY list_cost_usd DESC;

-- 5. All-purpose clusters without sensible auto-termination (latest config)
SELECT cluster_id, cluster_name, owned_by, auto_termination_minutes, worker_count, max_autoscale_workers
FROM (
  SELECT *, ROW_NUMBER() OVER (PARTITION BY cluster_id ORDER BY change_time DESC) AS rn
  FROM system.compute.clusters
  WHERE cluster_source IN ('UI', 'API') AND delete_time IS NULL
)
WHERE rn = 1 AND (auto_termination_minutes IS NULL OR auto_termination_minutes = 0 OR auto_termination_minutes > 120);

-- 6. SQL warehouse cost, last 30 days
SELECT u.usage_metadata.warehouse_id,
       SUM(u.usage_quantity * p.pricing.default) AS list_cost_usd
FROM system.billing.usage u
JOIN system.billing.list_prices p
  ON u.sku_name = p.sku_name AND u.cloud = p.cloud
 AND u.usage_start_time >= p.price_start_time
 AND (p.price_end_time IS NULL OR u.usage_start_time < p.price_end_time)
WHERE u.usage_metadata.warehouse_id IS NOT NULL
  AND u.usage_date >= current_date() - INTERVAL 30 DAYS
GROUP BY ALL
ORDER BY list_cost_usd DESC;
