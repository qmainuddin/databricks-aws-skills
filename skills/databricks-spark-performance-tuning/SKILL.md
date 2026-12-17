---
name: databricks-spark-performance-tuning
description: Diagnose and fix slow or failing Spark jobs on Databricks — data skew, disk spill, too many/too few shuffle partitions, OOM (driver or executor), slow joins, small-file reads and stragglers. Use when a Databricks job or notebook got slower, times out, fails with OutOfMemoryError / "executor lost" / "FetchFailed", or costs more than it should.
---

# Databricks Spark performance tuning

Goal: find the **one** bottleneck that dominates runtime, fix it, and prove the fix with numbers. Do not apply a pile of configs "just in case".

## 1. Collect evidence first

Ask for (or fetch) these before suggesting anything:

| Evidence | Where |
|---|---|
| Runtime trend of the job | `system.lakeflow.job_run_timeline` (query below) or the Jobs UI run history |
| The slowest stage | Spark UI → Stages, sort by Duration |
| Task duration spread in that stage | Stage page → Summary Metrics (min / median / max) |
| Spill (memory / disk) and shuffle read/write | Same stage page |
| Physical plan | `df.explain("formatted")` or SQL `EXPLAIN FORMATTED` / Query Profile |
| Cluster shape | DBR version, node type, workers, Photon on/off, autoscaling |
| Error text | Driver log + the first failed task's stderr, not just the final exception |

```sql
-- Runtime trend for one job (last 30 days)
SELECT run_id, period_start_time, period_end_time,
       timestampdiff(MINUTE, period_start_time, period_end_time) AS minutes,
       result_state
FROM system.lakeflow.job_run_timeline
WHERE job_id = :job_id
  AND period_start_time >= current_date() - INTERVAL 30 DAYS
ORDER BY period_start_time DESC;
```

If the runtime jumped on a specific date, look for what changed that day (input volume, code deploy, DBR upgrade, cluster policy) before tuning anything.

## 2. Classify the symptom

| Symptom | Likely cause | Go to |
|---|---|---|
| Max task time ≫ median (e.g. 20×) in one stage | **Skew** | 3a |
| "Spill (Disk)" large, tasks slow | Partitions too big / not enough memory | 3b |
| Thousands of tiny tasks of a few ms each | Too many shuffle partitions or small files | 3c |
| `SortMergeJoin` with one small side | Missing broadcast | 3d |
| Driver OOM / `collect` / `toPandas` in code | Data pulled to driver | 3e |
| Executor OOM, "Container killed", lost executors | Huge partitions, UDF memory, explode | 3b / 3f |
| Long gaps between stages, low CPU | Driver-side work, Python UDFs, listing files | 3f / 3g |
| Scan stage reads far more than needed | No data skipping / predicate on non-clustered column | 3g |

## 3. Fixes (apply the one that matches)

### 3a. Skew
1. Confirm: find the hot keys.
   ```python
   df.groupBy("join_key").count().orderBy("count", ascending=False).show(20)
   ```
2. Make sure AQE skew handling is on (default on modern DBR): `spark.sql.adaptive.enabled=true`, `spark.sql.adaptive.skewJoin.enabled=true`.
3. If one key is null or a placeholder ("UNKNOWN", 0, ""), filter it out or handle it separately — this is the most common real cause.
4. Still skewed: salt the key on the big side and explode the small side over the salt range, or split the hot keys into a separate broadcast join and `unionByName` the results.

### 3b. Spill / big partitions
- Let AQE coalesce: `spark.sql.shuffle.partitions=auto` (Databricks) or set it so each shuffle partition is ~100–200 MB: `partitions ≈ shuffle_bytes / 128MB`.
- Use memory-optimized nodes only after partition size is sane.
- Avoid `repartition(1)`/`coalesce(1)` before big writes.

### 3c. Too many small tasks
- Reduce `spark.sql.shuffle.partitions` or use `auto`.
- If the *scan* has thousands of tiny files, fix the table, not the job → see `databricks-delta-table-maintenance` (OPTIMIZE / liquid clustering / auto compaction).

### 3d. Join strategy
- Broadcast a small dimension explicitly: `big.join(F.broadcast(small), "id")`, or raise `spark.sql.autoBroadcastJoinThreshold` carefully (keep the broadcast side well under driver memory).
- Join on columns with the same type — implicit casts disable optimizations.
- Filter and select columns **before** the join.

### 3e. Driver OOM
- Remove `collect()`, `toPandas()`, `.count()` in loops, and `display()` of huge frames from production code.
- Write results to a table instead of collecting.
- Large broadcast variables also live on the driver.

### 3f. Python UDFs and loops
- Replace row-wise Python UDFs with built-in `pyspark.sql.functions`, or with pandas UDFs (Arrow) if no built-in exists.
- Replace Python `for` loops that run one Spark query per item with one set-based query.
- Photon cannot accelerate Python UDFs; the query plan shows which operators ran in Photon.

### 3g. Reading too much
- Check the scan node in Query Profile: files/bytes pruned vs read.
- Filter on clustering / partition columns; avoid wrapping them in functions (`WHERE date(ts) = …` defeats skipping; use a range on `ts`).

## 4. Prove it

Re-run on the same input and report a before/after table: total runtime, slowest stage time, spill, shuffle bytes, DBUs (from `system.billing.usage` for that `job_run_id`). If the gain is under ~10%, say so and revert speculative configs.

## Guardrails
- Change one thing at a time on production jobs; test on a copy of the job or a dev target.
- Never disable AQE as a "fix" without evidence.
- Bigger clusters are the last resort, not the first — report the cost impact if you recommend one.
