---
name: databricks-aws-s3-access
description: Set up and debug Databricks access to Amazon S3 — Unity Catalog storage credentials (IAM role + trust policy + external ID, self-assuming role), external locations, KMS-encrypted buckets, cross-account buckets, and legacy instance profiles. Use when Databricks returns AccessDenied / 403 / "Failed to assume role" / "credential validation failed" on S3, or when wiring a new bucket into Unity Catalog.
---

# Databricks ↔ S3 access

## How access works (Unity Catalog)
`storage credential` (wraps an IAM role) → `external location` (S3 URL + credential) → grants (`READ FILES`, `WRITE FILES`, `CREATE EXTERNAL TABLE`) → tables/volumes under that URL.
Databricks' UC master role assumes **your** IAM role using an **external ID**; your role also has to trust itself (self-assuming).

## Setup checklist
1. Create the storage credential in Catalog Explorer (or `databricks storage-credentials create`) with the IAM role ARN you intend to create. Copy the **external ID** and the trust policy it shows.
2. IAM role trust policy — use exactly what Databricks shows. It has this shape:
```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": { "AWS": [
      "<Databricks UC master role ARN shown in the UI>",
      "arn:aws:iam::<YOUR_ACCOUNT_ID>:role/<this-role-name>"
    ]},
    "Action": "sts:AssumeRole",
    "Condition": { "StringEquals": { "sts:ExternalId": "<external ID from the credential>" } }
  }]
}
```
3. Role permissions policy (scope to the bucket/prefix):
```json
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow",
      "Action": ["s3:GetObject","s3:PutObject","s3:DeleteObject","s3:ListBucket","s3:GetBucketLocation"],
      "Resource": ["arn:aws:s3:::acme-raw","arn:aws:s3:::acme-raw/*"] },
    { "Effect": "Allow", "Action": ["sts:AssumeRole"],
      "Resource": ["arn:aws:iam::<YOUR_ACCOUNT_ID>:role/<this-role-name>"] }
  ]
}
```
   Add `kms:Decrypt`, `kms:Encrypt`, `kms:GenerateDataKey*` on the key ARN if the bucket uses SSE-KMS, and allow the role in the **key policy** too. File events / notifications need extra SNS/SQS permissions (see Databricks docs for the current list).
4. Create the external location, click **Test connection** (or `databricks external-locations validate`), then grant.

## Debugging AccessDenied — work top-down

| Check | How |
|---|---|
| Which principal was used? | Error text or `system.access.audit` (action `generateTemporaryPathCredential` / `generateTemporaryTableCredential`) |
| Does the path sit under an external location? | `DESCRIBE EXTERNAL LOCATION` / `SHOW EXTERNAL LOCATIONS`; overlapping locations are not allowed |
| Does the user have the UC grant? | `SHOW GRANTS ON EXTERNAL LOCATION x` — UC denies before AWS is even called |
| Can Databricks assume the role? | "Failed to assume role" → trust policy wrong: master role ARN, external ID, or the self-assume statement missing |
| Does the role allow the S3 action? | IAM policy simulator, or `aws iam simulate-principal-policy` (see `aws-iam-access-denied`) |
| Bucket policy denies? | `aws s3api get-bucket-policy --bucket acme-raw` — look for explicit `Deny` with `aws:SourceVpce`, `aws:PrincipalOrgID`, or `aws:SecureTransport` conditions |
| KMS? | Error mentions `kms` → key policy and role policy both need the role |
| Cross-account bucket? | Bucket policy in the other account must allow the role ARN; object ownership must be `BucketOwnerEnforced`, or objects written by other accounts stay unreadable |
| VPC endpoint policy? | S3 gateway endpoint policy in the Databricks VPC may restrict buckets |
| SCP / permission boundary? | Organization SCPs can deny regardless of role policy |

CloudTrail is the source of truth: filter events for the role ARN and `errorCode = AccessDenied` to see the exact action and resource AWS rejected.

```bash
aws cloudtrail lookup-events --lookup-attributes AttributeKey=Username,AttributeValue=<role-session-or-role-name> \
  --start-time "$(date -u -d '-1 hour' +%FT%TZ)" --max-results 50 \
  --query 'Events[].CloudTrailEvent' --output text | jq -r 'select(.errorCode!=null) | [.eventName,.errorCode,.errorMessage] | @tsv'
```
(S3 object-level events appear only if data events are enabled on a trail.)

## Legacy: instance profiles
Only for non-UC workloads. The Databricks cross-account (deployment) role needs `iam:PassRole` on the instance profile's role; the profile must be registered in the admin settings. Plan to move these to external locations.

## Guardrails
- Least privilege: scope to bucket and prefix; one credential per trust boundary.
- Never put AWS keys in notebooks or Spark configs; use credentials/roles.
- Changes to IAM in production need the owner's approval; show the policy diff first.
