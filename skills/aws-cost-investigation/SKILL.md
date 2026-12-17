---
name: aws-cost-investigation
description: Explain and reduce an AWS bill — find which service, account, region, usage type and resource drove a cost increase using Cost Explorer (aws ce) and the Cost and Usage Report (CUR/Data Exports) in Athena; spot classic waste (NAT Gateway data processing, cross-AZ traffic, idle EC2/RDS, unattached EBS, old snapshots, S3 without lifecycle, CloudWatch Logs ingestion) and recommend Savings Plans / rightsizing. Use for "why did our AWS bill jump", monthly cost reviews, or tagging/chargeback.
---

# AWS cost investigation

## 1. Find the change (Cost Explorer CLI)
Use **unblended** cost for investigation, **amortized** when Savings Plans/RIs are in play. Cost Explorer API calls are billed (~$0.01 each) — keep the number of calls small.

```bash
# Month-over-month by service
aws ce get-cost-and-usage \
  --time-period Start=2026-10-01,End=2026-12-01 --granularity MONTHLY \
  --metrics UnblendedCost --group-by Type=DIMENSION,Key=SERVICE \
  --query 'ResultsByTime[].{m:TimePeriod.Start,g:Groups[?Metrics.UnblendedCost.Amount>`50`].[Keys[0],Metrics.UnblendedCost.Amount]}'

# Daily, for one service, by usage type -> shows WHAT kind of usage
aws ce get-cost-and-usage \
  --time-period Start=2026-11-15,End=2026-12-15 --granularity DAILY --metrics UnblendedCost \
  --filter '{"Dimensions":{"Key":"SERVICE","Values":["Amazon Elastic Compute Cloud - Compute"]}}' \
  --group-by Type=DIMENSION,Key=USAGE_TYPE

# Also useful: Key=LINKED_ACCOUNT, Key=REGION, Type=TAG,Key=team
aws ce get-anomalies --date-interval StartDate=2026-11-15,EndDate=2026-12-15
```

Read the **usage type** carefully — it usually names the cause:

| Usage type contains | Meaning |
|---|---|
| `NatGateway-Bytes` | Data processed through NAT gateways |
| `DataTransfer-Regional-Bytes` | Cross-AZ traffic |
| `DataTransfer-Out-Bytes` | Internet egress |
| `BoxUsage:<type>` | EC2 on-demand hours of that instance type |
| `EBS:VolumeUsage.gp2` / `SnapshotUsage` | Volumes / snapshots |
| `TimedStorage-ByteHrs` | S3 storage |
| `Requests-Tier1/2` | S3 PUT/LIST / GET requests |
| `DataProcessing-Bytes` (CloudWatch) | Logs ingestion |

## 2. Find the resource (CUR in Athena)
If CUR 2.0 / Data Exports to S3 + Athena exists, resource IDs are available:
```sql
SELECT line_item_product_code, line_item_usage_type, line_item_resource_id,
       SUM(line_item_unblended_cost) AS cost
FROM cur_db.cur_table
WHERE billing_period = '2026-12'
  AND line_item_line_item_type = 'Usage'
GROUP BY 1,2,3
ORDER BY cost DESC
LIMIT 50;
```
Column names differ between legacy CUR and CUR 2.0 — check the table schema first.

## 3. Common causes and fixes

| Cause | Check | Fix |
|---|---|---|
| NAT Gateway processing S3/DynamoDB/ECR traffic | VPC Flow Logs or usage type `NatGateway-Bytes` | **S3 and DynamoDB gateway endpoints** (free); interface endpoints for ECR/STS/etc. when cheaper than NAT |
| Cross-AZ chatter (e.g. Spark/Databricks, Kafka, DB replicas) | `DataTransfer-Regional-Bytes` | Keep clusters in one AZ where HA allows; zone-aware routing |
| Idle / oversized EC2, RDS | `aws compute-optimizer get-ec2-instance-recommendations`; CloudWatch CPU < 10% for 14 days | Stop, rightsize, schedule dev off-hours, Graviton |
| Unattached EBS volumes | `aws ec2 describe-volumes --filters Name=status,Values=available` | Snapshot (if needed) then delete |
| gp2 volumes | `describe-volumes --filters Name=volume-type,Values=gp2` | Migrate to gp3 (cheaper, live change) |
| Old snapshots / AMIs | `describe-snapshots --owner-ids self` sorted by StartTime | Lifecycle with Data Lifecycle Manager |
| S3 growth | S3 Storage Lens; versioned buckets without noncurrent-version expiry; incomplete multipart uploads | Lifecycle rules, Intelligent-Tiering |
| CloudWatch Logs | `DataProcessing-Bytes`; `aws logs describe-log-groups` (storedBytes, retention) | Reduce log level, set retention, Infrequent Access log class |
| Unused Elastic IPs / idle load balancers | `describe-addresses`, ELB with no targets | Release / delete |
| Steady on-demand baseline | Cost Explorer Savings Plans recommendations | Compute Savings Plan for the stable baseline only |

## 4. Report
Give the user: what increased (service → usage type → resource), since when, monthly impact, root cause, and a ranked list of fixes with estimated monthly saving and risk. Separate "safe now" (gp3, endpoints, lifecycle) from "needs owner decision" (deletes, commitments).

## Guardrails
- Read-only by default. Deleting volumes/snapshots, stopping instances, or buying Savings Plans needs explicit owner approval per item.
- Savings Plans are 1–3 year commitments: base them on the minimum steady usage, not the average.
