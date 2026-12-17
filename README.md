# Databricks + AWS skills for Claude

Ten [Agent Skills](https://docs.claude.com/en/docs/agents-and-tools/agent-skills/overview) that teach Claude how to work through real data-platform problems on Databricks and AWS, step by step: what evidence to gather, which commands and queries to run, how to read the results, and what to fix. Each skill has guardrails (read-only first, dry runs, owner approval for changes).

| # | Skill | Problem it solves |
|---|---|---|
| 1 | [databricks-spark-performance-tuning](skills/databricks-spark-performance-tuning/SKILL.md) | Slow or failing Spark jobs: skew, spill, OOM, bad joins, shuffle partitions |
| 2 | [databricks-delta-table-maintenance](skills/databricks-delta-table-maintenance/SKILL.md) | Small files, OPTIMIZE/VACUUM, liquid clustering, predictive optimization, RESTORE |
| 3 | [databricks-cost-optimization](skills/databricks-cost-optimization/SKILL.md) | DBU cost attribution with system tables ([queries.sql](skills/databricks-cost-optimization/queries.sql)), policies, waste |
| 4 | [databricks-unity-catalog-migration](skills/databricks-unity-catalog-migration/SKILL.md) | Hive metastore → Unity Catalog with UCX, SYNC, DEEP CLONE, grants, code changes |
| 5 | [databricks-autoloader-ingestion](skills/databricks-autoloader-ingestion/SKILL.md) | S3 → Delta with Auto Loader: schema evolution, checkpoints, dedupe, file events |
| 6 | [databricks-asset-bundles-cicd](skills/databricks-asset-bundles-cicd/SKILL.md) | Jobs as code with Asset Bundles, dev/staging/prod, GitHub Actions with OIDC |
| 7 | [databricks-aws-s3-access](skills/databricks-aws-s3-access/SKILL.md) | UC storage credentials, IAM trust policies, KMS, cross-account S3, AccessDenied |
| 8 | [aws-cost-investigation](skills/aws-cost-investigation/SKILL.md) | "Why did the AWS bill jump?" with Cost Explorer + CUR; NAT, cross-AZ, EBS, logs |
| 9 | [aws-iam-access-denied](skills/aws-iam-access-denied/SKILL.md) | Debug AccessDenied through SCPs, resource policies, boundaries, KMS, trust policies |
| 10 | [aws-incident-triage](skills/aws-incident-triage/SKILL.md) | Production incident runbook: alarms, CloudTrail changes, Logs Insights, ALB/ECS/Lambda/RDS/SQS |

## Install

**Claude Code plugin (all ten):**
```
/plugin marketplace add qmainuddin/databricks-aws-skills
/plugin install databricks-aws-skills@databricks-aws-skills
```

**Or copy individual skills:**
```bash
git clone https://github.com/qmainuddin/databricks-aws-skills
cp -r databricks-aws-skills/skills/aws-iam-access-denied ~/.claude/skills/        # personal
cp -r databricks-aws-skills/skills/databricks-* your-repo/.claude/skills/         # per project
```
On claude.ai, zip a skill folder and upload it under Settings → Capabilities → Skills.

Claude loads a skill automatically when your request matches its description — e.g. *"our nightly Databricks job went from 20 to 90 minutes"* or *"Lambda gets AccessDenied on s3:PutObject"*.

## Requirements
- Databricks skills assume Unity Catalog and access to system tables, plus the [Databricks CLI](https://docs.databricks.com/dev-tools/cli/) for bundles/UCX.
- AWS skills use the AWS CLI v2 and `jq`, with read-only credentials for investigation.

## Validate
```bash
python3 scripts/validate_skills.py
```

## Notes
Databricks and AWS change quickly. Commands and table names were checked against public docs in December 2026; verify against current docs before running anything in production. Contributions welcome.

## License
MIT
