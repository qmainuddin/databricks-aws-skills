---
name: databricks-asset-bundles-cicd
description: Put Databricks jobs, pipelines and notebooks under version control and deploy them through CI/CD with Databricks Asset Bundles (databricks.yml, targets dev/staging/prod, variables, `databricks bundle validate|deploy|run`) and GitHub Actions using OIDC/service principals. Use when someone wants to stop editing jobs in the UI, promote code between environments, set up a deployment pipeline, or fix a failing `bundle deploy`.
---

# Databricks Asset Bundles + CI/CD

## Layout
```
my-pipeline/
├── databricks.yml
├── resources/
│   └── orders_job.yml
├── src/
│   ├── ingest.py
│   └── transform.sql
├── tests/
└── .github/workflows/deploy.yml
```
Start from a template if there is no existing project: `databricks bundle init default-python`.
To adopt a job that already exists in the UI: `databricks bundle generate job --existing-job-id <id>` then `databricks bundle deployment bind`.

## databricks.yml (minimal, three targets)
```yaml
bundle:
  name: orders

include:
  - resources/*.yml

variables:
  catalog:
    description: Target catalog
  notify:
    default: data-alerts@example.com

targets:
  dev:
    mode: development          # prefixes resources with [dev <user>], pauses schedules
    default: true
    workspace:
      host: https://dbc-xxxx.cloud.databricks.com
    variables:
      catalog: dev
  staging:
    workspace:
      host: https://dbc-xxxx.cloud.databricks.com
      root_path: /Workspace/Shared/.bundle/${bundle.name}/${bundle.target}
    variables:
      catalog: staging
    run_as:
      service_principal_name: <staging-sp-application-id>
  prod:
    mode: production
    workspace:
      host: https://dbc-yyyy.cloud.databricks.com
      root_path: /Workspace/Shared/.bundle/${bundle.name}/${bundle.target}
    variables:
      catalog: prod
    run_as:
      service_principal_name: <prod-sp-application-id>
```

## resources/orders_job.yml
```yaml
resources:
  jobs:
    orders:
      name: orders-${bundle.target}
      schedule:
        quartz_cron_expression: "0 0 2 * * ?"
        timezone_id: UTC
      email_notifications:
        on_failure: [${var.notify}]
      tasks:
        - task_key: ingest
          notebook_task:
            notebook_path: ../src/ingest.py
            base_parameters: { catalog: "${var.catalog}" }
          environment_key: default   # serverless; or job_cluster_key for classic
          max_retries: 1
        - task_key: transform
          depends_on: [{ task_key: ingest }]
          sql_task:
            file: { path: ../src/transform.sql }
            warehouse_id: ${var.warehouse_id}
      environments:
        - environment_key: default
          spec: { client: "2" }
```
(Declare `warehouse_id` under `variables` too, or use a `lookup` variable by warehouse name.)

## Local loop
```bash
databricks bundle validate -t dev
databricks bundle deploy   -t dev
databricks bundle run      -t dev orders
databricks bundle destroy  -t dev      # clean up dev copies
```

## GitHub Actions (OIDC, no long-lived tokens)
Create a service principal per environment, add a **federation policy** for your GitHub repo/environment, and grant it `CAN_MANAGE` on the bundle root path and needed UC privileges.
```yaml
name: deploy
on:
  pull_request:
  push:
    branches: [main]
permissions:
  id-token: write
  contents: read
jobs:
  validate:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: databricks/setup-cli@main
      - run: databricks bundle validate -t staging
        env:
          DATABRICKS_HOST: ${{ vars.DATABRICKS_HOST }}
          DATABRICKS_AUTH_TYPE: github-oidc
          DATABRICKS_CLIENT_ID: ${{ vars.STAGING_SP_CLIENT_ID }}
  deploy-prod:
    if: github.ref == 'refs/heads/main'
    needs: validate
    runs-on: ubuntu-latest
    environment: prod            # GitHub environment with required reviewers
    steps:
      - uses: actions/checkout@v4
      - uses: databricks/setup-cli@main
      - run: databricks bundle deploy -t prod
        env:
          DATABRICKS_HOST: ${{ vars.DATABRICKS_PROD_HOST }}
          DATABRICKS_AUTH_TYPE: github-oidc
          DATABRICKS_CLIENT_ID: ${{ vars.PROD_SP_CLIENT_ID }}
```
If OIDC federation isn't available, fall back to an OAuth M2M secret for the service principal (`DATABRICKS_CLIENT_SECRET` in GitHub secrets). Never use personal access tokens of a human.

## Common deploy failures

| Error | Fix |
|---|---|
| `cannot resolve variable` | Variable missing for that target; add it or a default |
| Permission denied on root_path | Grant the SP `CAN_MANAGE` on the folder, or use its own default root |
| Job edited in UI got overwritten | Expected: the bundle is the source of truth. Lock prod jobs (only the SP can edit) |
| `mode: production` complains about run_as / paths | Production mode requires a non-user root_path and recommends a service principal run_as |
| Notebook path not found | Paths in resource files are relative to that YAML file |

## Guardrails
- Prod deploys only from `main` through a protected GitHub environment with an approval.
- Run `bundle validate` on every PR; add unit tests (`pytest` with local Spark or Databricks Connect).
- Never commit tokens or `.databrickscfg`.
