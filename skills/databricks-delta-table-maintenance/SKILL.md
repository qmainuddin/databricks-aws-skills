---
name: databricks-delta-table-maintenance
description: Keep Delta Lake tables on Databricks fast and cheap — fix the small-files problem, choose between partitioning, Z-ORDER and liquid clustering, run OPTIMIZE / VACUUM / ANALYZE safely, use predictive optimization, and recover from bad writes with time travel / RESTORE. Use when queries on a Delta table got slow, storage costs grow, VACUUM or OPTIMIZE questions come up, or someone needs to undo a bad MERGE/overwrite.
---

# Delta table maintenance

## 1. Health check a table

```sql
DESCRIBE DETAIL catalog.schema.table;      -- numFiles, sizeInBytes, partitionColumns, clusteringColumns
DESCRIBE HISTORY catalog.schema.table LIMIT 50;  -- who wrote what, operationMetrics
SHOW TBLPROPERTIES catalog.schema.table;
```

Compute average file size = `sizeInBytes / numFiles`.

| Finding | Meaning |
|---|---|
| Avg file < 32 MB and numFiles in the thousands | Small-files problem → section 2 |
| Partitioned by a high-cardinality column (id, timestamp, user) | Over-partitioning → section 3 |
| History full of tiny `WRITE`/`MERGE` every minute | Streaming/micro-batch writes without compaction → enable auto compaction |
| Storage much larger than `sizeInBytes` | Old files not vacuumed → section 4 |

## 2. Small files

```sql
-- Let writes produce fewer, bigger files
ALTER TABLE t SET TBLPROPERTIES (
  'delta.autoOptimize.optimizeWrite' = 'true',
  'delta.autoOptimize.autoCompact'   = 'true'
);
-- One-off compaction
OPTIMIZE t;                                 -- whole table
OPTIMIZE t WHERE event_date >= '2026-12-01'; -- only recent partitions (partitioned tables)
```

For Unity Catalog managed tables, prefer **predictive optimization**, which runs OPTIMIZE / VACUUM / ANALYZE for you:
```sql
ALTER CATALOG my_catalog ENABLE PREDICTIVE OPTIMIZATION;   -- or ALTER SCHEMA / per table
-- See what it did and what it cost
SELECT * FROM system.storage.predictive_optimization_operations_history
WHERE table_name = 't' ORDER BY start_time DESC;
```

## 3. Layout: partitioning vs Z-ORDER vs liquid clustering

| Situation | Choose |
|---|---|
| New table, or filters change over time | **Liquid clustering** (`CLUSTER BY`), or `CLUSTER BY AUTO` with predictive optimization |
| Huge table (> 1 TB) with one low-cardinality date filter used everywhere, and existing pipelines depend on partitions | Keep date partitioning |
| Existing non-partitioned table filtered on 1–4 columns | Convert to liquid clustering; Z-ORDER is the legacy option |

```sql
-- New table
CREATE TABLE t (...) CLUSTER BY (customer_id, event_date);
-- Existing unpartitioned Delta table
ALTER TABLE t CLUSTER BY (customer_id, event_date);
OPTIMIZE t;          -- clusters incrementally; OPTIMIZE t FULL reclusters everything (expensive)
```
Liquid clustering cannot be combined with partitioning or Z-ORDER on the same table; a partitioned table must be rewritten (CTAS / deep clone into a new clustered table) to switch.

Pick clustering keys from real filters: query `system.query.history` for the table's most common `WHERE` columns rather than guessing.

## 4. VACUUM safely

```sql
VACUUM t DRY RUN;          -- lists files that would be deleted
VACUUM t;                  -- default retention 7 days
```
- **Never** set retention below 7 days (or disable `spark.databricks.delta.retentionDurationCheck.enabled`) without confirming that no streaming job, long query or time-travel need reads older versions — you will corrupt readers and lose time travel.
- Time travel only reaches back as far as both `delta.logRetentionDuration` (default 30 days) and `delta.deletedFileRetentionDuration` (default 7 days) allow.

## 5. Statistics

```sql
ANALYZE TABLE t COMPUTE STATISTICS FOR ALL COLUMNS;   -- helps the optimizer pick join strategies
```
Data skipping stats are collected on the first 32 columns by default (`delta.dataSkippingNumIndexedCols`) — put filter columns early, or set `delta.dataSkippingStatsColumns`.

## 6. Undo a bad write

```sql
DESCRIBE HISTORY t;                                    -- find the last good version
SELECT count(*) FROM t VERSION AS OF 41;               -- check it
RESTORE TABLE t TO VERSION AS OF 41;                   -- or TIMESTAMP AS OF '2026-12-16T08:00:00'
```
RESTORE is itself a new commit (reversible). Tell downstream streaming consumers: a restore can make them reprocess or fail; they may need `skipChangeCommits` or a checkpoint reset.

## Guardrails
- Run OPTIMIZE FULL / big rewrites off-peak and state the expected compute cost.
- Show `VACUUM … DRY RUN` output to the user before the real VACUUM on production tables.
- Clone before experiments: `CREATE TABLE t_test SHALLOW CLONE t;`
