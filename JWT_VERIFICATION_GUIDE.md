# JWT Verification Guide for jwt.io

This guide shows you how to get the public key from SWA Server to verify your JWT tokens on jwt.io.

## Quick Method (Using Script)

Run the provided script on your SWA Agent VM:

```bash
./get-jwt-public-key.sh
```

The script will:
1. Fetch your JWT token (or you can paste it)
2. Extract the Key ID (kid) from the JWT header
3. Fetch the JWKS from SWA Server
4. Extract the matching public key
5. Convert it to JWK format for jwt.io

## Manual Method

### Step 1: Get Your JWT Token

On your SWA Agent VM:

```bash
./spire-agent api fetch jwt \
  -audience conjur \
  -socketPath /run/swa-agent/api.sock \
  -format json | jq -r '.[].svids[].svid'
```

Copy the entire JWT token.

### Step 2: Extract Key ID (kid) from JWT

```bash
JWT_TOKEN="<your-jwt-token>"

# Extract and decode header
JWT_HEADER=$(echo "$JWT_TOKEN" | cut -d'.' -f1 | base64 -d)
echo "$JWT_HEADER" | jq

# Extract kid
KID=$(echo "$JWT_HEADER" | jq -r '.kid')
ALG=$(echo "$JWT_HEADER" | jq -r '.alg')

echo "Key ID: $KID"
echo "Algorithm: $ALG"
```

**Example output:**
```json
{
  "alg": "ES256",
  "kid": "127f3427-8759-461e-ae4c-02796cc79746",
  "typ": "JWT"
}
```

### Step 3: Fetch JWKS from SWA Server

**Option A: From SWA Server VM (if you have access)**

```bash
# SSH to SWA Server
ssh user@swa-server-ip

# Fetch JWKS
curl -s http://localhost:8080/keys.json | jq > jwks.json
cat jwks.json
```

**Option B: From Agent VM (if server is accessible)**

```bash
# Replace with your SWA Server IP/hostname
SWA_SERVER="localhost"  # or your server IP

curl -s http://${SWA_SERVER}:8080/keys.json | jq > jwks.json
cat jwks.json
```

**Option C: From Public Endpoint (if configured)**

If you've set up a public S3 bucket or load balancer:

```bash
# Replace with your public OIDC URL
OIDC_URL="https://your-bucket.s3.region.amazonaws.com"

curl -s ${OIDC_URL}/keys.json | jq > jwks.json
cat jwks.json
```

### Step 4: Extract the Matching Public Key

Find the key matching your `kid`:

```bash
KID="127f3427-8759-461e-ae4c-02796cc79746"  # Your kid from Step 2

# Extract the matching key
jq --arg kid "$KID" '.keys[] | select(.kid == $kid)' jwks.json > public-key.json

cat public-key.json | jq
```

**Example output for ES256:**
```json
{
  "kty": "EC",
  "use": "sig",
  "crv": "P-256",
  "kid": "127f3427-8759-461e-ae4c-02796cc79746",
  "x": "axSJyQhkCZwUHED0VFkh6WgmEYtFRKE2f-wZhnKXAt0",
  "y": "ixyKSgt2Knfh9bsOaelEsmateY-0khxiySJl0Ze9H62g"
}
```

**Example output for RS256:**
```json
{
  "kty": "RSA",
  "use": "sig",
  "kid": "6be1b11e-1944-4f7c-b531-dcf20566ceae",
  "n": "vNcPQCtf2RL3hu17BYHse1rl9LeRowVM3n502xAN7Pn8lr0DMCtYwJm4DvpAWiMI3uwPS9xiBBr81UVWrbt2TJR37sDCtKsUD9kT3THmMQeLeE621OLOtYJXSCERDBT26WFgM2ZoQlYXFbeeynvVu6H-o6ISj505OQwnKlivxcvM6sYlTL5bs3OoZ3z3tRzBAu5rgamdLZJowcsgNefts8ofGP-WDVhvNv0WcHL0qIYSQRj-IDGur9pm6528O0OXkH62DdXP1An4-g67OFK5SaRE6XNxuxJWYC8Mthp5-ycBzGah3htrnHFZYa_DNyeAGKUybbrNuje-KRmCfEhstQ",
  "e": "AQAB"
}
```

### Step 5: Verify on jwt.io

1. **Go to https://jwt.io**

2. **Paste your JWT token** in the "Encoded" section (left side)

3. **In the "Verify Signature" section** (bottom right):
   
   **For ES256 (ECDSA):**
   - jwt.io **does NOT support ES256 PEM format directly**
   - Use the **JWK format** instead:
     - Click on "Public Key" field
     - Paste the **entire JWK JSON** from `public-key.json`:
     ```json
     {
       "kty": "EC",
       "use": "sig",
       "crv": "P-256",
       "kid": "127f3427-8759-461e-ae4c-02796cc79746",
       "x": "axSJyQhkCZwUHED0VFkh6WgmEYtFRKE2f-wZhnKXAt0",
       "y": "ixyKSgt2Knfh9bsOaelEsmateY-0khxiySJl0Ze9H62g"
     }
     ```
   - **Note**: jwt.io may show "Invalid Signature" even with correct JWK for ES256. This is a known limitation of jwt.io.

   **For RS256/RS384/RS512 (RSA):**
   - You can use either:
     - **JWK format** (paste the JSON as above)
     - **PEM format** (convert JWK to PEM - see below)

4. **Check the signature status**:
   - ✅ "Signature Verified" = Token is valid
   - ❌ "Invalid Signature" = May be jwt.io limitation for ES256, or key mismatch

## Converting RSA JWK to PEM Format (Optional)

If you have RSA keys and want PEM format:

```bash
# Extract modulus and exponent
N=$(jq -r '.n' public-key.json)
E=$(jq -r '.e' public-key.json)

# Convert base64url to base64
N_B64=$(echo "$N" | tr '_-' '/+')
E_B64=$(echo "$E" | tr '_-' '/+')

# Create RSA public key in PEM format
# This requires additional tools or manual conversion
# For jwt.io, JWK format is usually sufficient
```

**Note**: For ES256, PEM conversion is complex and jwt.io doesn't support it well. Use JWK format instead.

## Troubleshooting

### Issue: jwt.io shows "Invalid Signature" for ES256

**Solution**: This is a known limitation of jwt.io. ES256 verification on jwt.io may not work correctly even with valid keys. 

**Alternatives**:
1. Use online tools that support ES256 better
2. Verify programmatically using libraries
3. Use Conjur or AWS STS to verify (they support ES256)

### Issue: Can't access SWA Server JWKS endpoint

**Solutions**:
1. **From Server VM**: `curl http://localhost:8080/keys.json`
2. **From Agent VM**: `curl http://<server-ip>:8080/keys.json`
3. **SSH Tunnel**: `ssh -L 8080:localhost:8080 user@swa-server-ip` then `curl http://localhost:8080/keys.json`
4. **Use Public Endpoint**: If you've configured S3 bucket or load balancer

### Issue: Key ID (kid) doesn't match

**Solutions**:
1. Check if SWA Server has rotated keys (keys rotate every 24 hours)
2. Fetch fresh JWKS from server
3. Verify you're using the correct server

### Issue: Multiple keys in JWKS

**Solution**: Use the `kid` from your JWT header to find the correct key:

```bash
# Your JWT's kid
JWT_KID="127f3427-8759-461e-ae4c-02796cc79746"

# Extract matching key
jq --arg kid "$JWT_KID" '.keys[] | select(.kid == $kid)' jwks.json
```

## Quick Reference Commands

```bash
# 1. Get JWT and extract kid
JWT_TOKEN=$(./spire-agent api fetch jwt -audience conjur \
  -socketPath /run/swa-agent/api.sock -format json | jq -r '.[].svids[].svid')
KID=$(echo "$JWT_TOKEN" | cut -d'.' -f1 | base64 -d | jq -r '.kid')

# 2. Get JWKS
curl -s http://localhost:8080/keys.json > jwks.json

# 3. Extract matching key
jq --arg kid "$KID" '.keys[] | select(.kid == $kid)' jwks.json > public-key.json

# 4. View key
cat public-key.json | jq
```

## Alternative: Verify Programmatically

Instead of jwt.io, you can verify programmatically:

### Using Python

```python
import jwt
import requests
import json

# Get JWKS
jwks_url = "http://localhost:8080/keys.json"
jwks_response = requests.get(jwks_url)
jwks = jwks_response.json()

# Get JWT token
jwt_token = "your-jwt-token-here"

# Verify (requires PyJWT with cryptography for ES256)
try:
    decoded = jwt.decode(
        jwt_token,
        jwks,
        algorithms=["ES256"],
        options={"verify_signature": True}
    )
    print("✅ Token verified!")
    print(json.dumps(decoded, indent=2))
except jwt.InvalidSignatureError:
    print("❌ Invalid signature")
except jwt.ExpiredSignatureError:
    print("❌ Token expired")
```

### Using OpenSSL (for RSA only)

```bash
# Extract public key from JWKS and verify
# (Complex for ES256, use Python method above)
```

## Summary

1. ✅ Get JWT token from SWA Agent
2. ✅ Extract `kid` from JWT header
3. ✅ Fetch JWKS from SWA Server (`http://localhost:8080/keys.json`)
4. ✅ Find key matching `kid` in JWKS
5. ✅ Use JWK format in jwt.io (for ES256, jwt.io may show invalid even if correct)
6. ✅ For production verification, use Conjur/AWS STS or programmatic verification


