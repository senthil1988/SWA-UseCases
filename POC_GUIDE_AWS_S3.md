# POC Guide: Authenticating to AWS S3 Using SWA SVID

This guide provides detailed steps for testing Secure Workload Access (SWA) authentication to AWS S3 buckets using SPIFFE Verifiable Identity Documents (SVIDs).

## Prerequisites Checklist

Before starting, ensure you have:

- ✅ **SWA Server** deployed and running on Azure VM
- ✅ **SWA Agent** deployed and running on Azure VM (can be same or different VM)
- ✅ **AWS Account** with appropriate permissions to:
  - Create OIDC Identity Providers
  - Create IAM Roles
  - Create S3 Buckets
  - Attach IAM Policies
- ✅ **AWS CLI** installed and configured
- ✅ **SSH Access** to your Azure VMs
- ✅ **Python 3.6+** installed on the agent VM (for example script)
- ✅ **Public Internet Access** from SWA Server (for OIDC endpoint hosting)

## Architecture Overview

```
┌─────────────────┐     ┌─────────────────┐     ┌─────────────────┐
│   SWA Agent     │────▶│   SWA Server    │     │   AWS S3        │
│  (Azure VM)     │     │  (Azure VM)     │     │   Bucket        │
│                 │     │                 │     │                 │
│  - Fetches JWT  │     │  - Issues JWT   │     │  - Stores data  │
│  - Exchanges    │     │  - OIDC Endpoint│     │  - Validates    │
│    for AWS creds│     │                 │     │    credentials  │
└─────────────────┘     └─────────────────┘     └─────────────────┘
         │                       │                       ▲
         │                       │                       │
         │                       ▼                       │
         │              ┌─────────────────┐              │
         │              │   Public S3     │              │
         │              │   (JWKS Host)   │              │
         │              └─────────────────┘              │
         │                       │                       │
         └───────────────────────┴───────────────────────┘
                    AWS STS AssumeRoleWithWebIdentity
```

## Step-by-Step POC Implementation

### Step 1: Verify SWA Deployment

First, verify that your SWA Server and Agent are running correctly.

#### 1.1 Check SWA Server Status

```bash
# SSH to your SWA Server VM
ssh <user>@<swa-server-ip>

# Check service status
sudo systemctl status swa-server

# Check logs for any errors
sudo journalctl -u swa-server -n 50 --no-pager

# Verify server is listening on port 8081 (agent communication)
sudo netstat -tlnp | grep 8081

# Verify OIDC endpoint is accessible locally (port 8080)
curl -s http://localhost:8080/.well-known/openid-configuration | jq
```

**Expected Output:**
- Service should be `active (running)`
- Port 8081 should be listening
- OIDC configuration should return JSON with issuer, jwks_uri, etc.

#### 1.2 Check SWA Agent Status

```bash
# SSH to your SWA Agent VM
ssh <user>@<swa-agent-ip>

# Check service status
sudo systemctl status swa-agent

# Check logs for any errors
sudo journalctl -u swa-agent -n 50 --no-pager

# Verify agent socket exists
ls -la /run/swa-agent/api.sock

# Test fetching a JWT token (requires spire-agent binary)
# Download spire-agent if not already available
# wget https://github.com/spiffe/spire/releases/download/v1.8.0/spire-1.8.0-linux-x86_64-glibc.tar.gz
# tar -xzf spire-1.8.0-linux-x86_64-glibc.tar.gz
# sudo cp spire-1.8.0/bin/spire-agent /usr/local/bin/

# Test JWT fetch
spire-agent api fetch jwt \
  -audience sts.amazonaws.com \
  -socketPath /run/swa-agent/api.sock \
  -format json | jq
```

**Expected Output:**
- Service should be `active (running)`
- Socket file should exist at `/run/swa-agent/api.sock`
- JWT fetch should return a valid JWT token

**Note:** If you don't have `spire-agent` binary, you can also test using Python (see Step 5).

### Step 2: Configure OIDC Endpoint (Public Access)

Since SWA Server exposes OIDC endpoints locally, you need to make them publicly accessible. The recommended approach is to host the JWKS endpoint on a public S3 bucket.

#### 2.1 Create Public S3 Bucket for JWKS

```bash
# Set variables (replace with your values)
export JWKS_BUCKET_NAME="swa-jwks-$(date +%s)"
export AWS_REGION="us-east-1"  # Choose your preferred region

# Create the bucket
aws s3 mb s3://$JWKS_BUCKET_NAME --region $AWS_REGION

# Verify bucket creation
aws s3 ls | grep $JWKS_BUCKET_NAME
```

#### 2.2 Configure Bucket for Public Access

```bash
# Create bucket policy for public read access
cat > public-access-policy.json << EOF
{
    "Version": "2012-10-17",
    "Statement": [
        {
            "Sid": "PublicReadGetObject",
            "Effect": "Allow",
            "Principal": "*",
            "Action": "s3:GetObject",
            "Resource": "arn:aws:s3:::$JWKS_BUCKET_NAME/*"
        }
    ]
}
EOF

# Apply the bucket policy
aws s3api put-bucket-policy --bucket $JWKS_BUCKET_NAME --policy file://public-access-policy.json

# Remove public access block
aws s3api delete-public-access-block --bucket $JWKS_BUCKET_NAME

# Verify configuration
aws s3api get-bucket-policy --bucket $JWKS_BUCKET_NAME
```

#### 2.3 Retrieve JWKS from SWA Server

```bash
# On SWA Server VM, retrieve JWKS content
ssh <user>@<swa-server-ip>

# Retrieve JWKS keys
curl -s http://localhost:8080/keys.json > keys.json

# Retrieve OpenID Connect configuration
curl -s http://localhost:8080/.well-known/openid-configuration > openid-configuration.json

# Verify content
cat keys.json | jq
cat openid-configuration.json | jq

# Copy files to your local machine (from your local terminal)
# scp <user>@<swa-server-ip>:~/keys.json ./
# scp <user>@<swa-server-ip>:~/openid-configuration.json ./
```

#### 2.4 Upload JWKS to Public S3 Bucket

```bash
# From your local machine (or any machine with AWS CLI access)
# Upload JWKS file
aws s3 cp keys.json s3://$JWKS_BUCKET_NAME/keys.json \
  --content-type "application/json" \
  --cache-control "no-cache"

# Upload OpenID Connect configuration
aws s3 cp openid-configuration.json s3://$JWKS_BUCKET_NAME/.well-known/openid-configuration \
  --content-type "application/json" \
  --cache-control "no-cache"

# Verify uploads
aws s3 ls s3://$JWKS_BUCKET_NAME
aws s3 ls s3://$JWKS_BUCKET_NAME/.well-known/

# Test public access
curl -s https://$JWKS_BUCKET_NAME.s3.$AWS_REGION.amazonaws.com/keys.json | jq
curl -s https://$JWKS_BUCKET_NAME.s3.$AWS_REGION.amazonaws.com/.well-known/openid-configuration | jq
```

#### 2.5 Configure SWA Server with OIDC Issuer URL

**Important:** You need to configure the SWA Server to use the public S3 bucket URL as the issuer.

```bash
# Edit Ansible variables (if using Ansible)
# File: ansible/group_vars/swa_servers.yml

# Add or update:
swa_server_jwt_issuer: "https://$JWKS_BUCKET_NAME.s3.$AWS_REGION.amazonaws.com"

# Redeploy SWA Server
cd /path/to/swa-design-partners/ansible
ansible-playbook -i inventory/hosts.yml deploy-swa.yml --tags server

# OR manually update server configuration and restart
# SSH to server and edit the server config file
# Then restart: sudo systemctl restart swa-server
```

**Note:** The OIDC issuer URL format should be: `https://<bucket-name>.s3.<region>.amazonaws.com`

### Step 3: Create AWS OIDC Identity Provider

Now configure AWS to trust JWTs issued by your SWA Server.

#### 3.1 Get Certificate Thumbprint

```bash
# Get the thumbprint of your OIDC server's certificate
# Replace with your actual OIDC URL
OIDC_URL="https://$JWKS_BUCKET_NAME.s3.$AWS_REGION.amazonaws.com"

# Extract domain from URL
OIDC_DOMAIN=$(echo $OIDC_URL | sed 's|https://||' | sed 's|/.*||')

# Get thumbprint (for S3, we'll use the S3 endpoint)
THUMBPRINT=$(echo | openssl s_client -connect s3.$AWS_REGION.amazonaws.com:443 -servername s3.$AWS_REGION.amazonaws.com 2>/dev/null | openssl x509 -fingerprint -noout -in /dev/stdin | cut -d'=' -f2 | tr -d ':')

# For S3 buckets, AWS uses a standard thumbprint
# Use the standard AWS OIDC thumbprint
THUMBPRINT="9e99a48a9960b14926bb7f3b02e22da2b0ab7280"

echo "OIDC URL: $OIDC_URL"
echo "Thumbprint: $THUMBPRINT"
```

**Note:** For S3-hosted OIDC endpoints, AWS typically uses a standard thumbprint. However, you can also retrieve it from the S3 endpoint certificate.

#### 3.2 Create OIDC Identity Provider

**Using AWS Console:**

1. Navigate to [AWS IAM Console](https://console.aws.amazon.com/iam/)
2. Click **Identity providers** in the left navigation
3. Click **Add provider**
4. Select **OpenID Connect**
5. Fill in:
   - **Provider URL**: `https://$JWKS_BUCKET_NAME.s3.$AWS_REGION.amazonaws.com`
   - **Audience**: `sts.amazonaws.com`
6. Click **Get thumbprint** (or manually enter: `9e99a48a9960b14926bb7f3b02e22da2b0ab7280`)
7. Click **Add provider**
8. **Note the Provider ARN** from the output (format: `arn:aws:iam::ACCOUNT-ID:oidc-provider/...`)

**Using AWS CLI:**

```bash
# Get your AWS account ID
AWS_ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)

# Create OIDC identity provider
aws iam create-open-id-connect-provider \
  --url "$OIDC_URL" \
  --thumbprint-list "9e99a48a9960b14926bb7f3b02e22da2b0ab7280" \
  --client-id-list "sts.amazonaws.com"

# Note the ARN from the output
# Format: arn:aws:iam::ACCOUNT-ID:oidc-provider/BUCKET-NAME.s3.REGION.amazonaws.com
```

**Save the Provider ARN** - you'll need it in the next step.

### Step 4: Create IAM Role for S3 Access

Create an IAM role that can be assumed by workloads authenticated via SWA.

#### 4.1 Determine Your SPIFFE ID

First, you need to know what SPIFFE ID your workload will have. Check your SWA Agent configuration:

```bash
# On SWA Agent VM, check the workload ID template
# The default template is usually:
# spiffe://<trust-domain>/<nodegroup>/workloads/<unix-user>

# Check your trust domain (from Ansible vars or server config)
# Common format: spiffe://example.org/nodegroup/workloads/ubuntu

# For testing, you can fetch a JWT and decode it to see the SPIFFE ID:
spire-agent api fetch jwt \
  -audience sts.amazonaws.com \
  -socketPath /run/swa-agent/api.sock \
  -format json | jq -r '.[].svids[].svid' | cut -d'.' -f2 | base64 -d | jq -r '.sub'
```

**Example SPIFFE ID:** `spiffe://example.org/nodegroup/workloads/ubuntu`

#### 4.2 Create Trust Policy

```bash
# Set variables
AWS_ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
OIDC_PROVIDER_URL="$JWKS_BUCKET_NAME.s3.$AWS_REGION.amazonaws.com"
SPIFFE_ID="spiffe://example.org/nodegroup/workloads/ubuntu"  # Replace with your actual SPIFFE ID

# Create trust policy file
cat > trust-policy.json << EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Federated": "arn:aws:iam::${AWS_ACCOUNT_ID}:oidc-provider/${OIDC_PROVIDER_URL}"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "${OIDC_PROVIDER_URL}:aud": "sts.amazonaws.com",
          "${OIDC_PROVIDER_URL}:sub": "${SPIFFE_ID}"
        }
      }
    }
  ]
}
EOF

cat trust-policy.json | jq
```

#### 4.3 Create IAM Role

```bash
# Create the IAM role
aws iam create-role \
  --role-name "swa-s3-access-role" \
  --assume-role-policy-document file://trust-policy.json \
  --description "Role for SWA workloads to access S3"

# Attach S3 read-only policy (for testing)
aws iam attach-role-policy \
  --role-name "swa-s3-access-role" \
  --policy-arn "arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess"

# OR create a custom policy for specific bucket access
cat > s3-bucket-policy.json << EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "s3:GetObject",
        "s3:ListBucket"
      ],
      "Resource": [
        "arn:aws:s3:::YOUR-TEST-BUCKET-NAME",
        "arn:aws:s3:::YOUR-TEST-BUCKET-NAME/*"
      ]
    }
  ]
}
EOF

# Create and attach custom policy
aws iam create-policy \
  --policy-name "swa-s3-bucket-access" \
  --policy-document file://s3-bucket-policy.json

POLICY_ARN=$(aws iam list-policies --query "Policies[?PolicyName=='swa-s3-bucket-access'].Arn" --output text)

aws iam attach-role-policy \
  --role-name "swa-s3-access-role" \
  --policy-arn "$POLICY_ARN"

# Get the role ARN
ROLE_ARN=$(aws iam get-role --role-name "swa-s3-access-role" --query 'Role.Arn' --output text)
echo "Role ARN: $ROLE_ARN"
```

**Save the Role ARN** - you'll need it for testing.

### Step 5: Test JWT Token Fetch and Exchange

#### 5.1 Fetch JWT Token from SWA Agent

**Option A: Using spire-agent binary**

```bash
# On SWA Agent VM
spire-agent api fetch jwt \
  -audience sts.amazonaws.com \
  -socketPath /run/swa-agent/api.sock \
  -format json | jq

# Extract just the JWT token
JWT_TOKEN=$(spire-agent api fetch jwt \
  -audience sts.amazonaws.com \
  -socketPath /run/swa-agent/api.sock \
  -format json | jq -r '.[].svids[].svid')

echo "JWT Token: $JWT_TOKEN"
```

**Option B: Using Python SPIFFE library**

```bash
# Install Python SPIFFE library
pip3 install spiffe

# Create test script
cat > test_jwt_fetch.py << 'EOF'
from spiffe import WorkloadApiClient

with WorkloadApiClient() as client:
    jwt_svid = client.fetch_jwt_svid(
        audience=["sts.amazonaws.com"],
    )
    print("JWT Token:")
    print(jwt_svid.token)
    print("\nSPIFFE ID:")
    print(jwt_svid.spiffe_id)
EOF

# Run script (ensure SPIFFE_ENDPOINT_SOCKET is set)
export SPIFFE_ENDPOINT_SOCKET="unix:/run/swa-agent/api.sock"
python3 test_jwt_fetch.py
```

#### 5.2 Decode JWT to Verify SPIFFE ID

```bash
# Decode JWT payload (without verification)
echo $JWT_TOKEN | cut -d'.' -f2 | base64 -d | jq

# Check the 'sub' claim - this should match your SPIFFE ID
echo $JWT_TOKEN | cut -d'.' -f2 | base64 -d | jq -r '.sub'
```

#### 5.3 Exchange JWT for AWS Credentials

```bash
# Set variables
ROLE_ARN="arn:aws:iam::ACCOUNT-ID:role/swa-s3-access-role"  # Replace with your role ARN
JWT_TOKEN="<your-jwt-token>"  # From previous step

# Exchange JWT for AWS temporary credentials
CREDENTIALS=$(aws sts assume-role-with-web-identity \
  --role-arn "$ROLE_ARN" \
  --role-session-name "swa-test-session-$(date +%s)" \
  --web-identity-token "$JWT_TOKEN")

# Check if successful
echo $CREDENTIALS | jq

# Extract credentials
export AWS_ACCESS_KEY_ID=$(echo $CREDENTIALS | jq -r '.Credentials.AccessKeyId')
export AWS_SECRET_ACCESS_KEY=$(echo $CREDENTIALS | jq -r '.Credentials.SecretAccessKey')
export AWS_SESSION_TOKEN=$(echo $CREDENTIALS | jq -r '.Credentials.SessionToken')

# Verify credentials
aws sts get-caller-identity
```

**Expected Output:**
- Should show the assumed role ARN
- UserId should contain the session name
- Account should match your AWS account

### Step 6: Test S3 Access

#### 6.1 Create Test S3 Bucket (if needed)

```bash
# Create a test bucket
TEST_BUCKET="swa-test-bucket-$(date +%s)"
aws s3 mb s3://$TEST_BUCKET

# Upload a test file
echo "Hello from SWA!" > test.txt
aws s3 cp test.txt s3://$TEST_BUCKET/

# Verify upload
aws s3 ls s3://$TEST_BUCKET/
```

#### 6.2 List S3 Buckets and Objects

```bash
# List all buckets (if you have permission)
aws s3 ls

# List objects in your test bucket
aws s3 ls s3://$TEST_BUCKET/

# Get object
aws s3 cp s3://$TEST_BUCKET/test.txt ./downloaded-test.txt
cat downloaded-test.txt
```

#### 6.3 Use Python Example Script

The repository includes a Python example that automates the entire flow:

```bash
# On SWA Agent VM, install dependencies
pip3 install spiffe boto3

# Copy the example script (or use the one from the repo)
# The script is at: examples/AWS/main.py

# Run the script
export SPIFFE_ENDPOINT_SOCKET="unix:/run/swa-agent/api.sock"
python3 examples/AWS/main.py \
  --role-arn "$ROLE_ARN" \
  --bucket-name "$TEST_BUCKET"
```

**Expected Output:**
- Should successfully connect to AWS
- Should list objects in the S3 bucket
- Should show object details (size, last modified, etc.)

### Step 7: Troubleshooting Common Issues

#### Issue 1: JWT Token Fetch Fails

**Symptoms:**
- `spire-agent` command fails
- Socket not found errors

**Solutions:**
```bash
# Check agent service status
sudo systemctl status swa-agent

# Check socket permissions
ls -la /run/swa-agent/api.sock

# Check agent logs
sudo journalctl -u swa-agent -n 100 --no-pager

# Verify SPIFFE_ENDPOINT_SOCKET environment variable
echo $SPIFFE_ENDPOINT_SOCKET
# Should be: unix:/run/swa-agent/api.sock
```

#### Issue 2: AWS STS AssumeRole Fails

**Symptoms:**
- `InvalidIdentityToken` error
- `AccessDenied` error

**Solutions:**
```bash
# Verify JWT token is valid
echo $JWT_TOKEN | cut -d'.' -f2 | base64 -d | jq

# Check SPIFFE ID matches trust policy
SPIFFE_ID=$(echo $JWT_TOKEN | cut -d'.' -f2 | base64 -d | jq -r '.sub')
echo "SPIFFE ID in JWT: $SPIFFE_ID"

# Verify trust policy SPIFFE ID matches
aws iam get-role --role-name swa-s3-access-role --query 'Role.AssumeRolePolicyDocument' | jq

# Check OIDC provider URL matches
aws iam list-open-id-connect-providers
```

#### Issue 3: S3 Access Denied

**Symptoms:**
- Can assume role but S3 operations fail
- `AccessDenied` when listing buckets

**Solutions:**
```bash
# Verify role has correct policies attached
aws iam list-attached-role-policies --role-name swa-s3-access-role
aws iam list-role-policies --role-name swa-s3-access-role

# Check inline policies
aws iam get-role-policy \
  --role-name swa-s3-access-role \
  --policy-name <policy-name> | jq -r '.PolicyDocument' | jq

# Test with minimal permissions first (S3 read-only)
```

#### Issue 4: OIDC Provider Not Found

**Symptoms:**
- AWS can't find OIDC provider
- Thumbprint errors

**Solutions:**
```bash
# List all OIDC providers
aws iam list-open-id-connect-providers

# Verify provider URL is accessible
curl -s https://$JWKS_BUCKET_NAME.s3.$AWS_REGION.amazonaws.com/.well-known/openid-configuration | jq

# Check JWKS endpoint
curl -s https://$JWKS_BUCKET_NAME.s3.$AWS_REGION.amazonaws.com/keys.json | jq
```

### Step 8: Verification Checklist

Use this checklist to verify your POC is working correctly:

- [ ] SWA Server is running and accessible
- [ ] SWA Agent is running and socket exists
- [ ] Can fetch JWT token from agent
- [ ] JWT token contains correct SPIFFE ID
- [ ] JWKS endpoint is publicly accessible
- [ ] OIDC Identity Provider created in AWS
- [ ] IAM Role created with correct trust policy
- [ ] Trust policy SPIFFE ID matches JWT subject
- [ ] Can exchange JWT for AWS credentials
- [ ] AWS credentials are valid (can call get-caller-identity)
- [ ] Can list S3 buckets/objects using assumed role
- [ ] Python example script works end-to-end

## Next Steps

Once your POC is working:

1. **Test with Different Workloads**: Try different SPIFFE IDs and verify role-based access control
2. **Implement Least Privilege**: Create specific IAM policies for different workloads
3. **Monitor Access**: Set up CloudTrail logging to monitor role assumptions
4. **Automate JWKS Updates**: Set up a cron job to periodically update JWKS in S3 when keys rotate
5. **Test Key Rotation**: Verify that key rotation doesn't break authentication

## Additional Resources

- [SWA Quickstart Guide](docs/quickstart.md)
- [AWS Integration Documentation](docs/integrations/AWS.md)
- [OIDC Configuration Guide](docs/oidc.md)
- [JWT Algorithm Compatibility](docs/jwt.md)
- [Troubleshooting Guide](docs/troubleshooting.md)

## Security Considerations

1. **JWKS Bucket**: The JWKS bucket is public - this is acceptable for OIDC discovery endpoints
2. **SPIFFE ID Constraints**: Always use specific SPIFFE IDs in trust policies, avoid wildcards
3. **IAM Policies**: Apply least privilege - only grant necessary S3 permissions
4. **Key Rotation**: Monitor and update JWKS when SWA Server rotates keys
5. **Audit Logging**: Enable CloudTrail to monitor all role assumptions

## Support

If you encounter issues not covered in this guide:
- Check the [Troubleshooting Guide](docs/troubleshooting.md)
- Review SWA Server and Agent logs
- Verify AWS IAM policies and trust relationships
- Ensure network connectivity between components



