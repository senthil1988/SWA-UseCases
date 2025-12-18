# Formatting JWK for jwt.io

## The Problem

jwt.io expects a **single JWK object**, not the full JWKS array. When you paste the entire JWKS structure, jwt.io can't find the `kty` member because it's looking for it in the wrong place.

## Solution: Extract Single Key Object

### Your JWKS (from server):
```json
{
  "keys": [
    {
      "alg": "ES256",
      "crv": "P-256",
      "kid": "98a27ca6-88fa-45ee-b11f-53272f268fe5",
      "kty": "EC",
      "use": "sig",
      "x": "axSJyQhkCZwUHED0VFkh6WgmEYtFRKE2f-wZhnKXAt0",
      "y": "ixyKSgt2Knfh9bsOaelEsmatY-0khhiySJl0Ze9H62g"
    }
  ]
}
```

### What jwt.io Needs (single key object):
```json
{
  "alg": "ES256",
  "crv": "P-256",
  "kid": "98a27ca6-88fa-45ee-b11f-53272f268fe5",
  "kty": "EC",
  "use": "sig",
  "x": "axSJyQhkCZwUHED0VFkh6WgmEYtFRKE2f-wZhnKXAt0",
  "y": "ixyKSgt2Knfh9bsOaelEsmatY-0khhiySJl0Ze9H62g"
}
```

## Quick Extraction Methods

### Method 1: Using jq

```bash
# If you have the JWKS in a file
jq '.keys[0]' jwks.json

# Or directly from curl
curl -s http://localhost:8080/keys.json | jq '.keys[0]'
```

### Method 2: Manual Copy

1. Copy your JWKS JSON
2. Extract just the key object inside the `keys` array
3. Remove the outer `keys` array wrapper
4. Paste only the single key object

### Method 3: Using the Script

```bash
./format-key-for-jwtio.sh
```

## Step-by-Step for jwt.io

1. **Go to https://jwt.io**

2. **Paste your JWT token** in the "Encoded" section

3. **In "Verify Signature" section:**
   - Make sure "Public Key" tab is selected (not "Secret")
   - **Paste ONLY the single key object** (not the full JWKS):
   
   ```json
   {
     "alg": "ES256",
     "crv": "P-256",
     "kid": "98a27ca6-88fa-45ee-b11f-53272f268fe5",
     "kty": "EC",
     "use": "sig",
     "x": "axSJyQhkCZwUHED0VFkh6WgmEYtFRKE2f-wZhnKXAt0",
     "y": "ixyKSgt2Knfh9bsOaelEsmatY-0khhiySJl0Ze9H62g"
   }
   ```

4. **Check the result:**
   - ✅ Should now recognize `kty` member
   - ⚠️ May still show "Invalid Signature" (jwt.io ES256 limitation)

## Common Mistakes

### ❌ Wrong: Pasting Full JWKS
```json
{
  "keys": [
    {
      "kty": "EC",
      ...
    }
  ]
}
```
**Problem**: jwt.io looks for `kty` at the root level, but it's nested inside `keys[0]`

### ✅ Correct: Pasting Single Key Object
```json
{
  "kty": "EC",
  "alg": "ES256",
  ...
}
```
**Solution**: Extract just the key object from the array

## Complete Example

### Step 1: Get JWKS
```bash
curl -s http://localhost:8080/keys.json > jwks.json
```

### Step 2: Extract Single Key
```bash
jq '.keys[0]' jwks.json > single-key.json
cat single-key.json
```

### Step 3: Copy to jwt.io
Copy the contents of `single-key.json` and paste in jwt.io's "Public Key" field.

## Alternative: Compact Format

jwt.io also accepts compact (one-line) format:

```bash
# Get compact format
curl -s http://localhost:8080/keys.json | jq -c '.keys[0]'
```

Output:
```json
{"alg":"ES256","crv":"P-256","kid":"98a27ca6-88fa-45ee-b11f-53272f268fe5","kty":"EC","use":"sig","x":"axSJyQhkCZwUHED0VFkh6WgmEYtFRKE2f-wZhnKXAt0","y":"ixyKSgt2Knfh9bsOaelEsmatY-0khhiySJl0Ze9H62g"}
```

Paste this compact format in jwt.io - it should work!

## Verification

After pasting the correct format, jwt.io should:
1. ✅ Recognize the `kty` member
2. ✅ Show "Valid JWT" (structure)
3. ⚠️ May still show "Invalid Signature" (ES256 limitation)

## If jwt.io Still Shows Issues

Even with correct formatting, jwt.io has known limitations with ES256. Use these alternatives:

1. **Python Script**: `python3 verify-jwt.py <token>`
2. **Conjur Authentication**: Best for production
3. **Manual Verification**: Check claims manually

## Quick Reference

```bash
# Extract single key for jwt.io
curl -s http://localhost:8080/keys.json | jq '.keys[0]' | jq -c '.'

# Or pretty format
curl -s http://localhost:8080/keys.json | jq '.keys[0]'
```

Copy the output and paste in jwt.io!


