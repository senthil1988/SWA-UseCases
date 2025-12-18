# POC Quick Reference - AWS S3 Authentication with SWA

## Quick Command Reference

### 1. Verify SWA Deployment

```bash
# Check Server
ssh user@swa-server-ip
sudo systemctl status swa-server
curl -s http://localhost:8080/.well-known/openid-configuration | jq

# Check Agent
ssh user@swa-agent-ip
sudo systemctl status swa-agent
ls -la /run/swa-agent/api.sock
```

### 2. Fetch JWT Token

```bash
# Using spire-agent
spire-agent api fetch jwt \
  -audience sts.amazonaws.com \
  -socketPath /run/swa-agent/api.sock \
  -format json | jq -r '.[].svids[].svid'

# Using Python
export SPIFFE_ENDPOINT_SOCKET="unix:/run/swa-agent/api.sock"
python3 -c "from spiffe import WorkloadApiClient; \
  client = WorkloadApiClient(); \
  jwt = client.fetch_jwt_svid(audience=['sts.amazonaws.com']); \
  print(jwt.token)"
```

### 3. Decode JWT to Get SPIFFE ID

```bash
JWT_TOKEN="<your-jwt-token>"
echo $JWT_TOKEN | cut -d'.' -f2 | base64 -d | jq -r '.sub'
```

### 4. Create JWKS Bucket (One-time Setup)

```bash
export JWKS_BUCKET_NAME="swa-jwks-$(date +%s)"
export AWS_REGION="us-east-1"

# Create bucket
aws s3 mb s3://$JWKS_BUCKET_NAME --region $AWS_REGION

# Make public
aws s3api put-bucket-policy --bucket $JWKS_BUCKET_NAME \
  --policy '{"Version":"2012-10-17","Statement":[{"Sid":"PublicRead","Effect":"Allow","Principal":"*","Action":"s3:GetObject","Resource":"arn:aws:s3:::'$JWKS_BUCKET_NAME'/*"}]}'
aws s3api delete-public-access-block --bucket $JWKS_BUCKET_NAME
```

### 5. Upload JWKS Files

```bash
# On SWA Server
curl -s http://localhost:8080/keys.json > keys.json
curl -s http://localhost:8080/.well-known/openid-configuration > openid-configuration.json

# Upload to S3
aws s3 cp keys.json s3://$JWKS_BUCKET_NAME/keys.json --content-type "application/json"
aws s3 cp openid-configuration.json s3://$JWKS_BUCKET_NAME/.well-known/openid-configuration --content-type "application/json"

# Verify
curl -s https://$JWKS_BUCKET_NAME.s3.$AWS_REGION.amazonaws.com/keys.json | jq
```

### 6. Create OIDC Provider

```bash
export OIDC_URL="https://$JWKS_BUCKET_NAME.s3.$AWS_REGION.amazonaws.com"
export OIDC_DOMAIN=$(echo $OIDC_URL | sed 's|https://||')

aws iam create-open-id-connect-provider \
  --url "$OIDC_URL" \
  --thumbprint-list "9e99a48a9960b14926bb7f3b02e22da2b0ab7280" \
  --client-id-list "sts.amazonaws.com"
```

### 7. Create IAM Role

```bash
export AWS_ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
export SPIFFE_ID="spiffe://example.org/nodegroup/workloads/ubuntu"  # Your SPIFFE ID

# Create trust policy
cat > trust-policy.json << EOF
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": {
      "Federated": "arn:aws:iam::${AWS_ACCOUNT_ID}:oidc-provider/${OIDC_DOMAIN}"
    },
    "Action": "sts:AssumeRoleWithWebIdentity",
    "Condition": {
      "StringEquals": {
        "${OIDC_DOMAIN}:aud": "sts.amazonaws.com",
        "${OIDC_DOMAIN}:sub": "${SPIFFE_ID}"
      }
    }
  }]
}
EOF

# Create role
aws iam create-role \
  --role-name "swa-s3-access-role" \
  --assume-role-policy-document file://trust-policy.json

# Attach policy
aws iam attach-role-policy \
  --role-name "swa-s3-access-role" \
  --policy-arn "arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess"

# Get role ARN
aws iam get-role --role-name "swa-s3-access-role" --query 'Role.Arn' --output text
```

### 8. Exchange JWT for AWS Credentials

```bash
export ROLE_ARN="arn:aws:iam::ACCOUNT-ID:role/swa-s3-access-role"
export JWT_TOKEN="<your-jwt-token>"

# Exchange
CREDENTIALS=$(aws sts assume-role-with-web-identity \
  --role-arn "$ROLE_ARN" \
  --role-session-name "swa-session-$(date +%s)" \
  --web-identity-token "$JWT_TOKEN")

# Export credentials
export AWS_ACCESS_KEY_ID=$(echo $CREDENTIALS | jq -r '.Credentials.AccessKeyId')
export AWS_SECRET_ACCESS_KEY=$(echo $CREDENTIALS | jq -r '.Credentials.SecretAccessKey')
export AWS_SESSION_TOKEN=$(echo $CREDENTIALS | jq -r '.Credentials.SessionToken')

# Verify
aws sts get-caller-identity
```

### 9. Test S3 Access

```bash
# List buckets
aws s3 ls

# List objects in bucket
aws s3 ls s3://your-bucket-name/

# Get object
aws s3 cp s3://your-bucket-name/file.txt ./

# Using Python script
python3 examples/AWS/main.py \
  --role-arn "$ROLE_ARN" \
  --bucket-name "your-bucket-name"
```

## Troubleshooting Commands

### Check JWT Token

```bash
# Decode JWT header
echo $JWT_TOKEN | cut -d'.' -f1 | base64 -d | jq

# Decode JWT payload
echo $JWT_TOKEN | cut -d'.' -f2 | base64 -d | jq

# Get SPIFFE ID from JWT
echo $JWT_TOKEN | cut -d'.' -f2 | base64 -d | jq -r '.sub'
```

### Verify OIDC Configuration

```bash
# Check OIDC provider
aws iam list-open-id-connect-providers

# Get provider details
aws iam get-open-id-connect-provider \
  --open-id-connect-provider-arn "$OIDC_PROVIDER_ARN"

# Test JWKS endpoint
curl -s https://$JWKS_BUCKET_NAME.s3.$AWS_REGION.amazonaws.com/keys.json | jq
```

### Verify IAM Role

```bash
# Check role trust policy
aws iam get-role --role-name "swa-s3-access-role" \
  --query 'Role.AssumeRolePolicyDocument' | jq

# List attached policies
aws iam list-attached-role-policies --role-name "swa-s3-access-role"

# Get policy document
aws iam get-policy --policy-arn "arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess" \
  --query 'Policy.DefaultVersionId' --output text
```

### Check SWA Agent Logs

```bash
# Recent logs
sudo journalctl -u swa-agent -n 50 --no-pager

# Follow logs
sudo journalctl -u swa-agent -f

# Check socket
ls -la /run/swa-agent/api.sock
```

### Check SWA Server Logs

```bash
# Recent logs
sudo journalctl -u swa-server -n 50 --no-pager

# Follow logs
sudo journalctl -u swa-server -f

# Check ports
sudo netstat -tlnp | grep -E '8080|8081'
```

## Common Error Messages and Solutions

| Error | Solution |
|-------|----------|
| `InvalidIdentityToken` | Verify JWT token is valid, check SPIFFE ID matches trust policy |
| `AccessDenied` | Check IAM role trust policy, verify SPIFFE ID constraint |
| `No such file or directory: /run/swa-agent/api.sock` | Check agent service is running, verify socket path |
| `InvalidParameter: Thumbprint` | Use standard AWS thumbprint: `9e99a48a9960b14926bb7f3b02e22da2b0ab7280` |
| `403 Forbidden` on JWKS | Verify bucket policy allows public read, check public access block |

## Environment Variables Reference

```bash
# SWA Configuration
export SPIFFE_ENDPOINT_SOCKET="unix:/run/swa-agent/api.sock"
export SWA_TRUST_DOMAIN="example.org"

# AWS Configuration
export AWS_REGION="us-east-1"
export JWKS_BUCKET_NAME="swa-jwks-1234567890"
export OIDC_URL="https://$JWKS_BUCKET_NAME.s3.$AWS_REGION.amazonaws.com"
export ROLE_ARN="arn:aws:iam::ACCOUNT-ID:role/swa-s3-access-role"
export SPIFFE_ID="spiffe://example.org/nodegroup/workloads/ubuntu"

# AWS Credentials (after token exchange)
export AWS_ACCESS_KEY_ID="..."
export AWS_SECRET_ACCESS_KEY="..."
export AWS_SESSION_TOKEN="..."
```

## Key File Locations

- **SWA Agent Socket**: `/run/swa-agent/api.sock`
- **SWA Server Config**: `/etc/swa-server/config.yaml` (or Ansible configured)
- **SWA Agent Service**: `/etc/systemd/system/swa-agent.service`
- **SWA Server Service**: `/etc/systemd/system/swa-server.service`
- **Trust Policy**: `trust-policy.json` (local)
- **JWKS Files**: `keys.json`, `openid-configuration.json` (local)

## Python Dependencies

```bash
pip3 install spiffe boto3 jq  # jq is optional, for JSON parsing
```

## One-Liner Test Flow

```bash
# Complete test flow (assumes all setup is done)
JWT=$(spire-agent api fetch jwt -audience sts.amazonaws.com \
  -socketPath /run/swa-agent/api.sock -format json | jq -r '.[].svids[].svid') && \
CREDS=$(aws sts assume-role-with-web-identity --role-arn "$ROLE_ARN" \
  --role-session-name "test-$(date +%s)" --web-identity-token "$JWT") && \
export AWS_ACCESS_KEY_ID=$(echo $CREDS | jq -r '.Credentials.AccessKeyId') && \
export AWS_SECRET_ACCESS_KEY=$(echo $CREDS | jq -r '.Credentials.SecretAccessKey') && \
export AWS_SESSION_TOKEN=$(echo $CREDS | jq -r '.Credentials.SessionToken') && \
aws sts get-caller-identity && \
aws s3 ls
```



