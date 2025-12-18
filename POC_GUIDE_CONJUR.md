# POC Guide: Conjur Integration with SWA SVID

This guide provides detailed steps for configuring Conjur Cloud to authenticate workloads using SWA-issued JWT tokens and retrieve secrets.

## Your Current Configuration

Based on your JWT token, here are your details:

- **SPIFFE ID**: `spiffe://proseclabs.com/nodegroup/workloads/SWAAgentAdmin`
- **Trust Domain**: `proseclabs.com`
- **Node Group**: `nodegroup`
- **Workload User**: `SWAAgentAdmin`
- **JWT Algorithm**: `ES256` (ECDSA P-256)
- **Audience**: `conjur`

**Note**: Your issuer is currently `http://localhost:8080`. You'll need to configure a public OIDC endpoint for Conjur to validate the JWT tokens.

## Prerequisites Checklist

- ✅ SWA Agent running and accessible
- ✅ JWT token successfully fetched with audience `conjur`
- ⚠️ **Conjur Cloud tenant** with administrator access
- ⚠️ **Conjur CLI** installed and configured
- ⚠️ **Public OIDC endpoint** configured (see Step 1)

## Step-by-Step Configuration

### Step 1: Configure Public OIDC Endpoint

Conjur needs to access your JWKS endpoint to validate JWT tokens. Since your issuer is `http://localhost:8080`, you need to expose it publicly.

**Option A: Use Public S3 Bucket (Recommended)**

Follow the same process as AWS integration:

```bash
# Create public S3 bucket for JWKS
export JWKS_BUCKET_NAME="swa-jwks-conjur-$(date +%s)"
export AWS_REGION="us-east-1"

aws s3 mb s3://$JWKS_BUCKET_NAME --region $AWS_REGION

# Make it public
cat > public-access-policy.json << EOF
{
    "Version": "2012-10-17",
    "Statement": [{
        "Sid": "PublicReadGetObject",
        "Effect": "Allow",
        "Principal": "*",
        "Action": "s3:GetObject",
        "Resource": "arn:aws:s3:::$JWKS_BUCKET_NAME/*"
    }]
}
EOF

aws s3api put-bucket-policy --bucket $JWKS_BUCKET_NAME --policy file://public-access-policy.json
aws s3api delete-public-access-block --bucket $JWKS_BUCKET_NAME

# Retrieve JWKS from SWA Server
ssh user@swa-server-ip
curl -s http://localhost:8080/keys.json > keys.json
curl -s http://localhost:8080/.well-known/openid-configuration > openid-configuration.json

# Upload to S3
aws s3 cp keys.json s3://$JWKS_BUCKET_NAME/keys.json --content-type "application/json"
aws s3 cp openid-configuration.json s3://$JWKS_BUCKET_NAME/.well-known/openid-configuration --content-type "application/json"

# Your OIDC URL will be:
export OIDC_URL="https://$JWKS_BUCKET_NAME.s3.$AWS_REGION.amazonaws.com"
```

**Option B: Use Load Balancer/Reverse Proxy**

If you have a load balancer or reverse proxy, expose port 8080 publicly and use that URL.

**Update SWA Server Configuration**

After setting up public OIDC endpoint, configure SWA Server to use it:

```bash
# Edit Ansible variables or server config
# Set: swa_server_jwt_issuer: "https://your-public-oidc-url.com"
# Then restart SWA Server
sudo systemctl restart swa-server
```

### Step 2: Verify JWT Token Details

Let's decode your JWT to verify all claims:

```bash
# On SWA Agent VM
JWT_TOKEN=$(./spire-agent api fetch jwt \
  -audience conjur \
  -socketPath /run/swa-agent/api.sock \
  -format json | jq -r '.[].svids[].svid')

# Decode JWT header
echo $JWT_TOKEN | cut -d'.' -f1 | base64 -d | jq

# Decode JWT payload
echo $JWT_TOKEN | cut -d'.' -f2 | base64 -d | jq

# Extract SPIFFE ID (subject claim)
SPIFFE_ID=$(echo $JWT_TOKEN | cut -d'.' -f2 | base64 -d | jq -r '.sub')
echo "SPIFFE ID: $SPIFFE_ID"
```

**Expected Output:**
- `sub`: `spiffe://proseclabs.com/nodegroup/workloads/SWAAgentAdmin`
- `aud`: `["conjur"]`
- `iss`: Your issuer URL (should match OIDC endpoint)

### Step 3: Configure Conjur JWT Authenticator

#### 3.1 Create JWT Authenticator Policy

Create a policy file to enable the JWT authenticator:

```bash
cat > jwt-authenticator.yaml << 'EOF'
- !policy
  id: secureWorkloadAccess
  body:
  - !webservice
    annotations:
      description: JWT authenticator for Secure Workload Access

  - !variable
    id: jwks-uri
    annotations:
      description: JWKS URI for SWA server

  - !variable
    id: token-app-property
    annotations:
      description: JWT claim to use as application identity

  - !variable
    id: identity-path
    annotations:
      description: Path where identities will be created

  - !variable
    id: issuer
    annotations:
      description: Expected JWT issuer

  - !variable
    id: audience
    annotations:
      description: Expected audience from JWT token

  - !group
    id: apps
    annotations:
      description: Group for JWT authenticated apps

  - !permit
    role: !group apps
    privilege: [ read, authenticate ]
    resource: !webservice

  - !webservice status

  - !group
    id: operators
    annotations:
      description: Group for JWT authenticated operators

  - !permit
    role: !group operators
    privilege: [ read ]
    resource: !webservice status
EOF
```

Load the policy:

```bash
conjur policy load -b conjur/authn-jwt -f jwt-authenticator.yaml
```

#### 3.2 Configure JWT Authenticator Variables

Set the required variables (replace with your actual values):

```bash
# Set your Conjur account name (usually "conjur" or your tenant name)
CONJUR_ACCOUNT="conjur"  # Replace with your actual account

# Set your OIDC URL (from Step 1)
OIDC_URL="https://your-jwks-bucket.s3.us-east-1.amazonaws.com"  # Replace with your actual URL

# Set JWKS URI (pointing to your public JWKS endpoint)
conjur variable set -i conjur/authn-jwt/secureWorkloadAccess/jwks-uri \
  -v "$OIDC_URL/keys.json"

# Set token app property (use 'sub' claim which contains SPIFFE ID)
conjur variable set -i conjur/authn-jwt/secureWorkloadAccess/token-app-property \
  -v "sub"

# Set identity path (where Conjur will look for host identities)
conjur variable set -i conjur/authn-jwt/secureWorkloadAccess/identity-path \
  -v "data/swa/workloads"

# Set expected issuer (must match JWT issuer claim)
conjur variable set -i conjur/authn-jwt/secureWorkloadAccess/issuer \
  -v "$OIDC_URL"

# Set expected audience (must match JWT audience claim)
conjur variable set -i conjur/authn-jwt/secureWorkloadAccess/audience \
  -v "conjur"
```

**Verify variables are set:**

```bash
conjur variable value conjur/authn-jwt/secureWorkloadAccess/jwks-uri
conjur variable value conjur/authn-jwt/secureWorkloadAccess/token-app-property
conjur variable value conjur/authn-jwt/secureWorkloadAccess/identity-path
conjur variable value conjur/authn-jwt/secureWorkloadAccess/issuer
conjur variable value conjur/authn-jwt/secureWorkloadAccess/audience
```

#### 3.3 Enable the JWT Authenticator

**Using Conjur CLI:**

```bash
conjur authenticator enable --id authn-jwt/secureWorkloadAccess
```

**Using Conjur Cloud UI:**

1. Log into your Conjur Cloud tenant
2. Navigate to **Configuration** → **Authenticators**
3. Find **JWT** authenticator
4. Enable it with service ID: `secureWorkloadAccess`
5. The authenticator will be available as: `authn-jwt/secureWorkloadAccess`

### Step 4: Create Conjur Data Tree

Create the data tree structure that matches your `identity-path`:

```bash
cat > policy-tree.yaml << 'EOF'
- !policy
  id: swa/workloads
EOF

conjur policy load -f policy-tree.yaml -b data
```

### Step 5: Create Conjur Host Identity for Your SPIFFE ID

Create a host identity that matches your SPIFFE ID. **Important**: The host ID must match your SPIFFE ID exactly.

```bash
cat > workload-identities.yaml << 'EOF'
- !policy
  id: swa/workloads
  body:
    - !group
    
    # Create host with SPIFFE ID as the host ID
    - !host
      id: spiffe://proseclabs.com/nodegroup/workloads/SWAAgentAdmin
      annotations:
        description: SWA Agent Admin workload
        authn-jwt/secureWorkloadAccess/sub: spiffe://proseclabs.com/nodegroup/workloads/SWAAgentAdmin
  
    # Grant the host to the group
    - !grant 
        role: !group
        members: !host spiffe://proseclabs.com/nodegroup/workloads/SWAAgentAdmin
EOF

conjur policy load -b data -f workload-identities.yaml
```

**Note**: The host ID `spiffe://proseclabs.com/nodegroup/workloads/SWAAgentAdmin` must match exactly the `sub` claim in your JWT token.

### Step 6: Grant Host Access to Authenticator

Grant your workload group access to authenticate through the JWT authenticator:

```bash
cat > authn-jwt-grant.yaml << 'EOF'
- !grant
  role: !group apps
  member: !group /data/swa/workloads
EOF

conjur policy load -f authn-jwt-grant.yaml -b conjur/authn-jwt/secureWorkloadAccess
```

### Step 7: Test Authentication

Test the complete authentication flow:

```bash
# On SWA Agent VM, get JWT token
JWT_TOKEN=$(./spire-agent api fetch jwt \
  -audience conjur \
  -socketPath /run/swa-agent/api.sock \
  -format json | jq -r '.[].svids[].svid')

# Set your Conjur tenant URL (replace with your actual tenant)
CONJUR_TENANT="your-tenant"  # e.g., "mycompany"
CONJUR_URL="https://${CONJUR_TENANT}.secretsmgr.cyberark.cloud"

# Test authentication
CONJUR_ACCESS_TOKEN=$(curl -s -X POST \
  "${CONJUR_URL}/api/authn-jwt/secureWorkloadAccess/conjur/authenticate" \
  -H "Content-Type: application/x-www-form-urlencoded" \
  -d "jwt=$JWT_TOKEN")

# Check if authentication succeeded
if [ -z "$CONJUR_ACCESS_TOKEN" ]; then
    echo "❌ Authentication failed - check Conjur audit logs"
else
    echo "✅ Authentication successful!"
    echo "Access Token: ${CONJUR_ACCESS_TOKEN:0:50}..."
fi
```

**If authentication fails**, check:
1. Conjur audit logs in the UI
2. JWT token is valid: `echo $JWT_TOKEN | cut -d'.' -f2 | base64 -d | jq`
3. SPIFFE ID matches host ID exactly
4. JWKS endpoint is publicly accessible
5. Issuer and audience match configured values

### Step 8: Create Secrets and Grant Permissions

#### 8.1 Create Secrets Policy

```bash
cat > secrets-and-permissions.yaml << 'EOF'
- !policy
  id: swa/secrets
  body:
  - !policy
    id: myapp
    body:
    - !variable
      id: database/password
      annotations:
        description: Database password for myapp

    - !variable
      id: api-key
      annotations:
        description: External API key for myapp

    # Grant SWAAgentAdmin host read access to secrets
    - !permit
      role: !host /data/swa/workloads/spiffe://proseclabs.com/nodegroup/workloads/SWAAgentAdmin
      privilege: [ read, execute ]
      resource: !variable database/password

    - !permit
      role: !host /data/swa/workloads/spiffe://proseclabs.com/nodegroup/workloads/SWAAgentAdmin
      privilege: [ read, execute ]
      resource: !variable api-key
EOF

conjur policy load -b data -f secrets-and-permissions.yaml
```

#### 8.2 Set Secret Values

```bash
# Set database password
conjur variable set -i data/swa/secrets/myapp/database/password \
  -v "super-secure-password-123"

# Set API key
conjur variable set -i data/swa/secrets/myapp/api-key \
  -v "sk-1234567890abcdef"
```

### Step 9: Retrieve Secrets Using JWT Authentication

#### Option A: Using curl (Bash)

```bash
# On SWA Agent VM
# 1. Get JWT token
JWT_TOKEN=$(./spire-agent api fetch jwt \
  -audience conjur \
  -socketPath /run/swa-agent/api.sock \
  -format json | jq -r '.[].svids[].svid')

# 2. Authenticate with Conjur Cloud using JWT
CONJUR_TENANT="your-tenant"  # Replace with your tenant
CONJUR_URL="https://${CONJUR_TENANT}.secretsmgr.cyberark.cloud"

CONJUR_ACCESS_TOKEN=$(curl -s -X POST \
  "${CONJUR_URL}/api/authn-jwt/secureWorkloadAccess/conjur/authenticate" \
  -H "Content-Type: application/x-www-form-urlencoded" \
  -d "jwt=$JWT_TOKEN")

# 3. Retrieve a secret from Conjur Cloud
SECRET_VALUE=$(curl -s \
  -H "Authorization: Token token=\"$CONJUR_ACCESS_TOKEN\"" \
  "${CONJUR_URL}/api/secrets/conjur/variable/data/swa/secrets/myapp/api-key")

echo "Retrieved secret: $SECRET_VALUE"
```

#### Option B: Using Python Script

```bash
# On SWA Agent VM, install dependencies
pip3 install spiffe conjur-api

# Set environment variables
export SPIFFE_ENDPOINT_SOCKET="unix:/run/swa-agent/api.sock"
export CONJUR_ACCOUNT="conjur"  # Replace with your account
export CONJUR_APPLIANCE_URL="https://your-tenant.secretsmgr.cyberark.cloud/api"
export APP_SECRET_ID="data/swa/secrets/myapp/api-key"
export AUTHENTICATOR_ID="secureWorkloadAccess"

# Run the example script
python3 examples/Conjur/main.py
```

**Or create a custom script:**

```bash
cat > retrieve_secret.py << 'EOF'
import os
import sys
from spiffe import WorkloadApiClient
from conjur_api import Client
from conjur_api.models import ConjurConnectionInfo, SslVerificationMode
from conjur_api.providers import JWTAuthenticationStrategy
import asyncio

async def main():
    # Get environment variables
    conjur_url = os.getenv("CONJUR_APPLIANCE_URL", "https://your-tenant.secretsmgr.cyberark.cloud/api")
    conjur_account = os.getenv("CONJUR_ACCOUNT", "conjur")
    authenticator_id = os.getenv("AUTHENTICATOR_ID", "secureWorkloadAccess")
    secret_id = os.getenv("APP_SECRET_ID", "data/swa/secrets/myapp/api-key")
    
    print(f"🔑 Fetching JWT token from SWA Agent...")
    
    # Get JWT token from SPIFFE Workload API
    with WorkloadApiClient() as client:
        jwt_svid = client.fetch_jwt_svid(audience=["conjur"])
        jwt_token = jwt_svid.token
        print(f"✅ JWT token obtained")
        print(f"   SPIFFE ID: {jwt_svid.spiffe_id}")
    
    # Build connection info
    connection_info = ConjurConnectionInfo(
        conjur_url=conjur_url,
        account=conjur_account,
        service_id=authenticator_id,
        cert_file=None
    )
    
    # Use JWT auth strategy
    jwt_strategy = JWTAuthenticationStrategy(jwt_token)
    
    # Create the Client
    client = Client(
        connection_info=connection_info,
        authn_strategy=jwt_strategy,
        ssl_verification_mode=SslVerificationMode.TRUST_STORE
    )
    
    print(f"🔐 Authenticating to Conjur...")
    await client.authenticate()
    print(f"✅ Authenticated successfully")
    
    print(f"📥 Fetching secret: {secret_id}...")
    secret_bytes = await client.get(secret_id)
    secret = secret_bytes.decode("utf-8")
    print(f"✅ Retrieved secret: {secret}")

if __name__ == "__main__":
    asyncio.run(main())
EOF

# Run the script
export SPIFFE_ENDPOINT_SOCKET="unix:/run/swa-agent/api.sock"
python3 retrieve_secret.py
```

## Troubleshooting

### Issue 1: Authentication Fails with Empty Response

**Symptoms:**
- `curl` returns empty response
- No access token received

**Solutions:**

```bash
# 1. Verify JWT token is valid
echo $JWT_TOKEN | cut -d'.' -f2 | base64 -d | jq

# 2. Check SPIFFE ID matches host ID exactly
SPIFFE_ID=$(echo $JWT_TOKEN | cut -d'.' -f2 | base64 -d | jq -r '.sub')
echo "SPIFFE ID in JWT: $SPIFFE_ID"
echo "Expected host ID: spiffe://proseclabs.com/nodegroup/workloads/SWAAgentAdmin"

# 3. Verify JWKS endpoint is accessible
curl -s "$OIDC_URL/keys.json" | jq

# 4. Check Conjur audit logs in UI
# Navigate to: Audit → Authentication Events
```

### Issue 2: "Host not found" Error

**Symptoms:**
- Conjur can't find the host identity

**Solutions:**

```bash
# Verify host exists
conjur resource show data/swa/workloads/spiffe://proseclabs.com/nodegroup/workloads/SWAAgentAdmin

# Check host ID matches exactly (including case)
# The host ID must be: spiffe://proseclabs.com/nodegroup/workloads/SWAAgentAdmin
```

### Issue 3: JWKS Endpoint Not Accessible

**Symptoms:**
- Conjur can't fetch JWKS keys
- 403 or 404 errors

**Solutions:**

```bash
# Test JWKS endpoint accessibility
curl -v "$OIDC_URL/keys.json"

# Verify public access
curl -v "$OIDC_URL/.well-known/openid-configuration"

# Check S3 bucket policy
aws s3api get-bucket-policy --bucket $JWKS_BUCKET_NAME
```

### Issue 4: JWT Algorithm Mismatch

**Symptoms:**
- Conjur rejects JWT token
- Algorithm not supported error

**Solutions:**

```bash
# Check JWT algorithm
echo $JWT_TOKEN | cut -d'.' -f1 | base64 -d | jq -r '.alg'

# Your token uses ES256, which Conjur supports
# If you need RS256, reconfigure SWA Server (see jwt.md)
```

## Verification Checklist

Use this checklist to verify your Conjur integration:

- [ ] Public OIDC endpoint configured and accessible
- [ ] SWA Server configured with public OIDC issuer URL
- [ ] JWT token fetched successfully with audience `conjur`
- [ ] SPIFFE ID verified: `spiffe://proseclabs.com/nodegroup/workloads/SWAAgentAdmin`
- [ ] JWT authenticator policy loaded in Conjur
- [ ] Authenticator variables configured correctly
- [ ] JWT authenticator enabled in Conjur
- [ ] Data tree created: `data/swa/workloads`
- [ ] Host identity created with matching SPIFFE ID
- [ ] Host granted access to authenticator
- [ ] Authentication test successful
- [ ] Secrets created and permissions granted
- [ ] Secret retrieval successful

## Quick Reference Commands

```bash
# Get JWT token
JWT_TOKEN=$(./spire-agent api fetch jwt -audience conjur \
  -socketPath /run/swa-agent/api.sock -format json | jq -r '.[].svids[].svid')

# Authenticate
CONJUR_ACCESS_TOKEN=$(curl -s -X POST \
  "${CONJUR_URL}/api/authn-jwt/secureWorkloadAccess/conjur/authenticate" \
  -H "Content-Type: application/x-www-form-urlencoded" \
  -d "jwt=$JWT_TOKEN")

# Retrieve secret
curl -s -H "Authorization: Token token=\"$CONJUR_ACCESS_TOKEN\"" \
  "${CONJUR_URL}/api/secrets/conjur/variable/data/swa/secrets/myapp/api-key"
```

## Next Steps

1. **Test with Multiple Secrets**: Create additional secrets and test retrieval
2. **Implement Least Privilege**: Grant specific permissions per workload
3. **Monitor Access**: Review Conjur audit logs regularly
4. **Automate Secret Rotation**: Set up automated secret rotation policies
5. **Scale to More Workloads**: Create additional host identities for other workloads

## Security Best Practices

1. **Least Privilege**: Grant only necessary permissions to each workload
2. **Separate Environments**: Use different SPIFFE IDs for dev/staging/prod
3. **Regular Audits**: Review Conjur audit logs for unauthorized access
4. **Secret Rotation**: Implement regular secret rotation policies
5. **JWKS Updates**: Keep JWKS endpoint updated when keys rotate

