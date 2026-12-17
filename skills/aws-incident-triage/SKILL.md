---
name: aws-incident-triage
description: Triage a production incident on AWS fast — establish impact and start time, check AWS Health, correlate CloudWatch metrics and alarms, query logs with CloudWatch Logs Insights, find recent changes in CloudTrail/deploys, and drill into the usual suspects (ALB 5xx, Lambda errors/throttles, ECS task restarts, RDS connections/CPU, SQS backlog, API Gateway). Ends with mitigation options and a short postmortem draft. Use when "the site is down", error rates spike, latency jumps, an alarm fires, or a queue backs up.
---

# AWS incident triage

Mitigate first, root-cause second. Keep a timestamped log of what you checked and did; it becomes the postmortem.

## 1. Frame (first 5 minutes)
- What is broken, for whom, since when (UTC)? Error rate / latency numbers, not adjectives.
- Region(s) and account(s).
- **What changed?** Deploys, config, IaC applies, feature flags, traffic, upstream dependencies.

```bash
# AWS-side problems first
aws health describe-events --region us-east-1 --filter eventStatusCodes=open   # needs Business/Enterprise support; else check the AWS Health Dashboard
aws cloudwatch describe-alarms --state-value ALARM --query 'MetricAlarms[].[AlarmName,StateUpdatedTimestamp,StateReason]' --output table
```

## 2. Recent changes (CloudTrail)
```bash
aws cloudtrail lookup-events --start-time "$(date -u -d '-3 hours' +%FT%TZ)" --max-results 50 \
  --lookup-attributes AttributeKey=ReadOnly,AttributeValue=false \
  --query 'Events[].[EventTime,EventName,Username,Resources[0].ResourceName]' --output table
```
Look for: `UpdateService`, `UpdateFunctionCode`, `UpdateFunctionConfiguration`, `ModifyDBInstance`, `AuthorizeSecurityGroup*`/`Revoke*`, `PutBucketPolicy`, `CreateDeployment`, `UpdateStack`, IAM policy changes. A change shortly before the start time is suspect #1 → rollback is usually the fastest mitigation.

## 3. Logs Insights queries
```bash
aws logs start-query --log-group-names /aws/lambda/orders-api \
  --start-time $(date -d '-1 hour' +%s) --end-time $(date +%s) \
  --query-string 'fields @timestamp, @message | filter @message like /(?i)(error|exception|timeout)/ | stats count() by bin(5m)'
aws logs get-query-results --query-id <id>
```
Useful queries:
```
# Top error messages
filter @message like /(?i)error/ | stats count() as n by @message | sort n desc | limit 20

# Lambda: duration, cold starts, timeouts
filter @type = "REPORT"
| stats avg(@duration), max(@duration), pct(@duration, 99), sum(strcontains(@message, "Init Duration")) as coldStarts by bin(5m)

# ALB access logs in Athena instead if enabled: group by elb_status_code, target_status_code, request_url
```

## 4. Usual suspects

| Component | Metrics (CloudWatch) | Typical causes |
|---|---|---|
| ALB | `HTTPCode_ELB_5XX_Count` vs `HTTPCode_Target_5XX_Count`, `TargetResponseTime`, `UnHealthyHostCount` | ELB 502/503 = no healthy targets / target closed connection; 504 = target timeout. Target 5xx = app errors |
| ECS | `RunningTaskCount`, CPU/Memory utilization; `aws ecs describe-services` events; stopped task `stoppedReason` | OOM (exit 137), failing health check, image pull errors, bad secret/env |
| Lambda | `Errors`, `Throttles`, `Duration`, `ConcurrentExecutions` | Timeout, concurrency limit (account or reserved), downstream slow, bad deploy |
| RDS/Aurora | `DatabaseConnections`, `CPUUtilization`, `FreeableMemory`, `ReadLatency`, `FreeStorageSpace` | Connection exhaustion (use RDS Proxy), slow query (Performance Insights), storage full |
| SQS | `ApproximateNumberOfMessagesVisible`, `ApproximateAgeOfOldestMessage`, DLQ depth | Consumer failing or too slow; poison messages |
| API Gateway | `5XXError`, `4XXError`, `IntegrationLatency`, `Latency` | Integration timeouts (29 s default limit for REST), throttling |
| DynamoDB | `ThrottledRequests`, `SystemErrors` | Hot partition, provisioned capacity too low |

```bash
aws cloudwatch get-metric-statistics --namespace AWS/ApplicationELB --metric-name HTTPCode_Target_5XX_Count \
  --dimensions Name=LoadBalancer,Value=app/my-alb/abc123 --statistics Sum --period 60 \
  --start-time "$(date -u -d '-2 hours' +%FT%TZ)" --end-time "$(date -u +%FT%TZ)"
aws ecs describe-services --cluster prod --services api --query 'services[0].events[:10]'
aws ecs describe-tasks --cluster prod \
  --tasks $(aws ecs list-tasks --cluster prod --service-name api --desired-status STOPPED --query 'taskArns[:5]' --output text) \
  --query 'tasks[].{reason:stoppedReason,containers:containers[].{n:name,exit:exitCode,r:reason}}'
```

## 5. Mitigation options (propose, owner decides)
- Roll back the last deploy (ECS previous task definition, Lambda alias to previous version, CodeDeploy rollback).
- Scale out / raise concurrency limits temporarily.
- Fail over (Aurora failover, Route 53 to secondary).
- Shed load: WAF rate rules, feature flag off, pause a noisy consumer.
- Redrive DLQ only after the bug is fixed.

## 6. Postmortem draft
Timeline (UTC) · Impact (users, duration, error %) · Root cause · Trigger · Detection (how/when) · Mitigation · What went well / badly · Action items with owners (alerting gaps, runbook updates, tests).

## Guardrails
- Read-only commands by default. Any rollback, scaling, failover or config change needs the owner's explicit go-ahead during the incident.
- Never paste secrets from task definitions or env vars into the incident channel.
