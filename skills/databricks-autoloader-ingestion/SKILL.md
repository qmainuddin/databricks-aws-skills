---
name: databricks-autoloader-ingestion
description: Build and troubleshoot incremental file ingestion from S3 into Delta with Databricks Auto Loader (cloudFiles) — directory listing vs file events/notifications, schema inference and evolution, _rescued_data, checkpoints, backfills, exactly-once with foreachBatch/MERGE, and Lakeflow declarative pipelines. Use when files land in S3 and must flow into bronze tables, when a stream fails on a schema change, files are skipped or duplicated, or ingestion is slow/expensive.
---

# Auto Loader ingestion from S3

## Reference pipeline (bronze)

```python
from pyspark.sql import functions as F

source   = "s3://acme-raw/orders/"                 # external location in UC
ckpt     = "/Volumes/main/bronze/_checkpoints/orders"
target   = "main.bronze.orders"

(spark.readStream.format("cloudFiles")
    .option("cloudFiles.format", "json")
    .option("cloudFiles.schemaLocation", ckpt + "/schema")
    .option("cloudFiles.inferColumnTypes", "true")
    .option("cloudFiles.schemaEvolutionMode", "addNewColumns")
    .option("cloudFiles.schemaHints", "amount DECIMAL(18,2), order_ts TIMESTAMP")
    .load(source)
    .withColumn("_ingest_file", F.col("_metadata.file_path"))
    .withColumn("_ingest_ts", F.current_timestamp())
  .writeStream
    .option("checkpointLocation", ckpt)
    .option("mergeSchema", "true")
    .trigger(availableNow=True)        # batch-style; use processingTime for continuous
    .toTable(target))
```

Rules: **one checkpoint per stream**, never shared, never deleted casually. Use `_metadata.file_path` (not `input_file_name()`, unsupported on UC shared compute).

## Choose file discovery mode

| Mode | When | Setup |
|---|---|---|
| Directory listing (default) | < ~a few thousand new files per run, simple setup | Nothing extra |
| File events (`cloudFiles.useManagedFileEvents=true`) | Many files / large directories, UC external location with file events enabled | Enable file events on the external location |
| Legacy notifications (`cloudFiles.useNotifications=true`) | Older setups | Auto Loader creates SNS + SQS; needs IAM permissions for those |

## Schema evolution modes (`cloudFiles.schemaEvolutionMode`)

| Mode | New column appears |
|---|---|
| `addNewColumns` (default when no schema given) | Stream **fails once** with `UnknownFieldException`, schema is updated; **restart** and it continues. Run jobs with retries so this is automatic. |
| `rescue` | Schema never changes; unexpected data goes to `_rescued_data` |
| `failOnNewColumns` | Fails until you change the schema |
| `none` | New columns ignored silently |

Type mismatches and malformed values always land in `_rescued_data` (when enabled). Monitor it:
```sql
SELECT count(*) FROM main.bronze.orders WHERE _rescued_data IS NOT NULL AND _ingest_ts > now() - INTERVAL 1 DAY;
```

## Troubleshooting

| Symptom | Cause → Fix |
|---|---|
| Stream fails right after a new field appears | Expected with `addNewColumns`; add job retries (`max_retries` ≥ 1) |
| Files never picked up | Wrong path/glob; files written before the stream started and `includeExistingFiles=false`; files overwritten in place (same name) are not reprocessed unless `cloudFiles.allowOverwrites=true` |
| Duplicates in bronze | Producer re-uploads with new names, or checkpoint was reset. Dedupe downstream (silver MERGE on business key) |
| Need to re-ingest everything | New checkpoint + new/truncated target, or `cloudFiles.backfillInterval` for missed files; never edit checkpoint files |
| `AccessDenied` / 403 on S3 | See `databricks-aws-s3-access` |
| Slow first run on huge history | Use `cloudFiles.maxFilesPerTrigger` / `maxBytesPerTrigger`, or file events; check listing time in the stream's progress metrics |
| `numFilesOutstanding` keeps growing | Cluster too small or trigger too infrequent; read `query.lastProgress["sources"][0]["metrics"]` |

## Silver: idempotent upsert
```python
def upsert(batch_df, batch_id):
    batch_df = batch_df.dropDuplicates(["order_id"])
    batch_df.createOrReplaceTempView("updates")
    batch_df.sparkSession.sql("""
      MERGE INTO main.silver.orders t USING updates s ON t.order_id = s.order_id
      WHEN MATCHED AND s.order_ts > t.order_ts THEN UPDATE SET *
      WHEN NOT MATCHED THEN INSERT *""")

(spark.readStream.table("main.bronze.orders")
   .writeStream.foreachBatch(upsert)
   .option("checkpointLocation", "/Volumes/main/silver/_checkpoints/orders")
   .trigger(availableNow=True).start())
```

## Lakeflow Declarative Pipelines (DLT) equivalent
```sql
CREATE OR REFRESH STREAMING TABLE bronze_orders
AS SELECT *, _metadata.file_path AS _ingest_file
FROM STREAM read_files('s3://acme-raw/orders/', format => 'json');
```
Add expectations (`CONSTRAINT valid_id EXPECT (order_id IS NOT NULL) ON VIOLATION DROP ROW`) for data quality.

## Guardrails
- Deleting a checkpoint = reprocessing all files. Confirm with the user and plan dedupe first.
- Test schema changes on a dev target with a copy of sample files.
