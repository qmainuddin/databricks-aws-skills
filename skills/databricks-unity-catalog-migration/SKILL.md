---
name: databricks-unity-catalog-migration
description: Plan and run a migration from the legacy Hive metastore (hive_metastore) to Unity Catalog on Databricks — inventory with UCX, choose SYNC vs deep clone vs CTAS per table type, set up storage credentials and external locations, map groups and grants, repoint jobs/notebooks, and validate. Use when someone asks to "move to Unity Catalog", "upgrade tables to UC", hits "table not found in UC", or plans to retire instance profiles / table ACLs.
---

# Hive metastore → Unity Catalog migration

Work in phases. Each phase ends with a check the user signs off on.

## Phase 0 — Prerequisites
- Workspace attached to a UC metastore (account console). One metastore per region.
- Account-level groups (workspace-local groups don't work with UC grants). Plan the mapping from workspace groups to account groups.
- Compute for migrated workloads: UC-enabled access modes (Standard/shared or Dedicated/single user) on a recent DBR; legacy "No isolation" clusters cannot read UC.

## Phase 1 — Assess (UCX)
```bash
databricks labs install ucx            # installs the UCX jobs + dashboards in the workspace
databricks labs ucx ensure-assessment-run
```
The assessment dashboard lists tables by type, mount points, incompatible code (RDD APIs, `sc.`, DBFS paths, `input_file_name()`), init scripts, and cluster configs. Export it and size the work: tables × type, jobs to change, notebooks to change.

## Phase 2 — Storage access
For every S3 path that holds external tables or is mounted:
1. IAM role + UC **storage credential** (see `databricks-aws-s3-access`).
2. **External location** per bucket/prefix.
```sql
CREATE EXTERNAL LOCATION raw_landing
  URL 's3://acme-raw/landing/'
  WITH (STORAGE CREDENTIAL acme_raw_cred);
GRANT READ FILES ON EXTERNAL LOCATION raw_landing TO `data-engineers`;
```
UCX can generate these: `databricks labs ucx create-uber-principal` / `migrate-credentials`, `migrate-locations`.

## Phase 3 — Table migration strategy

| Table type in Hive metastore | Method | Notes |
|---|---|---|
| External Delta (data in your S3) | `SYNC` (upgrade in place) | Metadata only, fast. Keep both readable during cutover. |
| Managed Delta on DBFS root | `CREATE TABLE … DEEP CLONE` into UC managed | Copies data; DBFS root is not allowed in UC. |
| External Parquet/CSV/JSON | `SYNC` as external, or CTAS to Delta | Consider converting to Delta + managed. |
| Views | Recreate in UC with 3-level names | Rewrite references in the SQL text. |
| Tables on mount points (`/mnt/...`) | Resolve mount → S3 URL, then SYNC | Mounts are deprecated with UC. |

```sql
SYNC SCHEMA main.sales FROM hive_metastore.sales DRY RUN;   -- check first
SYNC SCHEMA main.sales FROM hive_metastore.sales;
CREATE TABLE main.sales.orders DEEP CLONE hive_metastore.sales.orders;
```
UCX automates this: `databricks labs ucx migrate-tables` (uses a table-mapping CSV you review first: `create-table-mapping`).

## Phase 4 — Permissions
- Translate legacy table ACLs/grants: UCX `migrate-groups` and grant migration, or generate `GRANT` statements from the assessment.
- UC privileges are hierarchical: a reader needs `USE CATALOG` + `USE SCHEMA` + `SELECT`.
- Replace instance-profile-based access with external-location grants.

## Phase 5 — Code and jobs
- Replace two-level names with three-level, or set the default catalog per workspace/job (`spark.databricks.sql.initial.catalog.name`) as a bridge.
- Replace `/mnt/...` and `dbfs:/` paths with UC volumes (`/Volumes/catalog/schema/volume/...`) or external locations.
- Move jobs to UC-capable access modes. UCX `migrate-local-code` / linter flags incompatible code.

## Phase 6 — Validate and cut over
For each migrated table: row counts, schema, and a checksum on key columns between old and new, plus one representative downstream query. Then switch jobs, monitor a full cycle, and only after that mark old tables read-only / drop (keep the data for an agreed grace period).

```sql
SELECT (SELECT count(*) FROM hive_metastore.sales.orders) AS hms,
       (SELECT count(*) FROM main.sales.orders) AS uc;
```

## Guardrails
- Never drop Hive tables or DBFS data during the migration window; dropping an external table in HMS after SYNC is fine, dropping a managed one deletes data.
- Run every SYNC/migration with `DRY RUN` first and show the output.
- Migrate one schema end-to-end (pilot) before bulk.
