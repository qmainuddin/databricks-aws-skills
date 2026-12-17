---
name: databricks-cost-optimization
description: Find out where Databricks money goes and cut it — attribute DBU spend by workspace, SKU, job, cluster, user and tag using system tables (system.billing.usage, list_prices), spot idle all-purpose clusters, jobs running on interactive compute, oversized SQL warehouses, and missing tags; then recommend cluster policies, job compute, serverless, Photon and auto-termination. Use for "our Databricks bill went up", chargeback/showback, or budget reviews.
---

# Databricks cost optimization

The bill has two parts: **Databricks DBUs** (system tables) and **cloud infrastructure** (EC2, EBS, S3, NAT, data transfer — on the AWS bill; see `aws-cost-investigation`). Serverless compute is DBU-only. Always say which part a finding belongs to.

Queries are in [`queries.sql`](queries.sql). Requires access to `system.billing` (account admin must grant it).

## Workflow

1. **Trend** — daily cost for 90 days by SKU (query 1). Identify *when* it rose and *which SKU* (ALL_PURPOSE, JOBS, SQL, SERVERLESS, DLT, MODEL_SERVING...).
2. **Attribute** — break the increase down by job, cluster, warehouse and owner (queries 2–4). Use `usage_metadata.job_id`, `cluster_id`, `warehouse_id`, `identity_metadata.run_as`, and `custom_tags`.
3. **Explain** — for the top 5 items, find the cause: new job, schedule change, larger cluster, longer runtime (see `databricks-spark-performance-tuning`), no auto-termination, warehouse sized up, someone's runaway notebook.
4. **Recommend** — with estimated monthly saving each (cost × expected reduction). Rank by saving / effort.
5. **Prevent** — policies, budgets, tags, alerts.

## Common findings and fixes

| Finding | Fix | Typical saving |
|---|---|---|
| Scheduled jobs running on all-purpose clusters | Move to job compute or serverless jobs | All-purpose DBUs cost roughly 2–3× jobs DBUs |
| All-purpose clusters with long auto-termination or none | Policy: `autotermination_minutes` fixed at 30–60 | Idle hours |
| Jobs with fixed large clusters, low CPU | Autoscaling with a sensible max; right-size node type | 20–50% |
| SQL warehouse min clusters > 1 or long auto-stop | Auto-stop 5–10 min, scale min to 1, serverless warehouses | Idle hours |
| Untagged usage | Policy-enforced `custom_tags` (team, cost_center, project) | Makes chargeback possible |
| Dev/test using production-size compute | Separate policies per environment with max workers | — |
| Spot not used for workers on batch jobs (classic compute) | `aws_attributes.availability: SPOT_WITH_FALLBACK`, driver on-demand | Large EC2 saving |
| Photon on jobs that are mostly Python UDFs | Photon costs more DBUs; only keep it where the query profile shows Photon operators doing the work | Varies |

Example cluster policy fragment:
```json
{
  "autotermination_minutes": { "type": "range", "maxValue": 60, "defaultValue": 30 },
  "custom_tags.cost_center": { "type": "unlimited", "isOptional": false },
  "autoscale.max_workers": { "type": "range", "maxValue": 10 },
  "aws_attributes.availability": { "type": "fixed", "value": "SPOT_WITH_FALLBACK" },
  "aws_attributes.first_on_demand": { "type": "fixed", "value": 1 }
}
```

## Prevent regressions
- Account console → **Budgets** with email alerts per workspace/tag.
- A scheduled SQL alert on query 1 when daily cost > N% above the 14-day average.
- Review the top 10 jobs by cost monthly (query 2).

## Guardrails
- `list_prices` gives **list** price; tell the user that negotiated discounts make real cost lower.
- Don't terminate or resize anyone's cluster or job yourself — produce the report and the proposed changes; the owner applies them.
