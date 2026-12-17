---
name: aws-iam-access-denied
description: Systematically debug AWS AccessDenied / UnauthorizedOperation / "not authorized to perform" errors — identify the real principal, read the error's policy-type hint, walk the IAM policy evaluation chain (SCPs, RCPs, resource policies, permission boundaries, session policies, identity policies, KMS key policies, VPC endpoint policies), reproduce with the policy simulator and CloudTrail, and write a least-privilege fix. Use when any AWS call, Lambda, ECS task, EC2 role, CI pipeline or cross-account access fails with a permissions error.
---

# AWS AccessDenied debugging

## 1. Who is calling?
Run as the failing identity (or inspect its config):
```bash
aws sts get-caller-identity
```
Common surprise: the code runs as a different role than expected (instance profile vs ECS task role vs Lambda execution role; `AWS_PROFILE` or env vars overriding; an assumed-role session from CI).

## 2. Read the error message
Modern AWS errors often say which policy type denied, e.g.
`... is not authorized to perform: s3:GetObject on resource: arn:... because no identity-based policy allows the s3:GetObject action`
or `... with an explicit deny in a service control policy`.

| Phrase | Look at |
|---|---|
| "no identity-based policy allows" | Role/user policies (step 4) |
| "explicit deny in an identity-based policy" | A `Deny` statement attached to the principal |
| "explicit deny in a resource-based policy" | Bucket policy / key policy / queue policy |
| "service control policy" | AWS Organizations SCP |
| "resource control policy" | Organizations RCP |
| "permissions boundary" | Boundary on the role/user |
| "session policy" | Policy passed at AssumeRole / federation |
| `Encoded authorization failure message` (EC2) | `aws sts decode-authorization-message --encoded-message <msg>` |

## 3. Evaluation order (remember the rules)
1. Explicit **Deny** anywhere wins.
2. SCPs / RCPs must allow (they never grant, only limit).
3. Same account: identity policy **or** resource policy allows → allowed (subject to boundaries/session policies).
4. **Cross-account:** both the identity policy in the caller's account **and** the resource policy in the owner's account must allow.
5. Permission boundary and session policy must both allow too.
6. KMS: the **key policy** must allow (directly or by delegating to IAM); IAM alone is not enough.

## 4. Find the failing call precisely (CloudTrail)
```bash
aws cloudtrail lookup-events \
  --lookup-attributes AttributeKey=EventName,AttributeValue=<EventName> \
  --start-time "$(date -u -d '-30 min' +%FT%TZ)" --max-results 20 \
  --query 'Events[].CloudTrailEvent' --output text \
 | jq -r 'select(.errorCode!=null) | [.eventTime,.userIdentity.arn,.eventName,.errorCode,.errorMessage] | @tsv'
```
CloudTrail shows the exact action, resource and principal. S3 object-level and Lambda invoke events need data events enabled. Some services require additional actions the docs don't make obvious (e.g. `kms:GenerateDataKey` for SSE-KMS writes, `iam:PassRole` when creating resources with a role, `s3:ListBucket` to get 403 instead of 404).

## 5. Reproduce with the simulator
```bash
aws iam simulate-principal-policy \
  --policy-source-arn arn:aws:iam::123456789012:role/app-role \
  --action-names s3:GetObject kms:Decrypt \
  --resource-arns arn:aws:s3:::acme-data/reports/2026.csv \
  --query 'EvaluationResults[].{a:EvalActionName,d:EvalDecision,by:MatchedStatements[].SourcePolicyId}'
```
The simulator covers identity policies, boundaries and (optionally) a resource policy you pass with `--resource-policy`; it does **not** fully model SCPs, RCPs, VPC endpoint policies or KMS key policies — check those by reading them:
```bash
aws s3api get-bucket-policy --bucket acme-data
aws kms get-key-policy --key-id <key> --policy-name default
aws organizations list-policies-for-target --target-id <account-id> --filter SERVICE_CONTROL_POLICY
aws ec2 describe-vpc-endpoints --query 'VpcEndpoints[].{id:VpcEndpointId,svc:ServiceName,policy:PolicyDocument}'
aws iam get-role --role-name app-role --query 'Role.{boundary:PermissionsBoundary,trust:AssumeRolePolicyDocument}'
```

## 6. AssumeRole failures
"not authorized to perform: sts:AssumeRole" → check **both** sides:
- Caller's identity policy allows `sts:AssumeRole` on the target role ARN.
- Target role's **trust policy** names the caller (exact ARN or account), and conditions match (`sts:ExternalId`, `aws:PrincipalOrgID`, OIDC `sub`/`aud` for GitHub Actions: `token.actions.githubusercontent.com:sub` like `repo:org/repo:ref:refs/heads/main` or `repo:org/repo:environment:prod`).

## 7. Write the fix
- Smallest statement that allows the exact actions on the exact resources from CloudTrail. No `"*"` actions; avoid `"Resource": "*"` unless the action doesn't support resource-level permissions.
- Validate: `aws accessanalyzer validate-policy --policy-type IDENTITY_POLICY --policy-document file://policy.json`.
- Re-run the simulator, then the real call.
- Consider IAM Access Analyzer's policy generation from CloudTrail activity for roles that need many permissions.

## Guardrails
- Never "fix" by attaching `AdministratorAccess` or wildcards, even temporarily, without the owner's explicit approval.
- Show the policy diff before applying changes in production accounts.
- Do not paste access keys or session tokens into chats or files.
