# POC Helper: Retrieve a Secret from CyberArk Conjur Cloud using SWA (JWT-SVID)

This helper shows the **workload-side** steps to use **Secure Workload Access (SWA)** to retrieve a secret from **CyberArk Conjur Cloud** using the **JWT Authenticator** (OIDC/JWKS trust).

If you still need to configure Conjur Cloud to trust SWA-issued JWTs, start with:
- `docs/integrations/Conjur.md` (repo doc)

---

## What you are doing (high-level flow)

1. **SWA Agent** issues a **JWT-SVID** (a signed JWT) for your workload identity.
2. The workload sends that JWT to **Conjur Cloud JWT Authenticator** (`authn-jwt/<service-id>`).
3. Conjur returns a short-lived **Conjur access token**.
4. The workload uses the token to call **Conjur secrets API** and retrieve a secret.

---

## Prerequisites

- SWA Agent is installed and running on the workload host.
- Conjur Cloud **JWT Authenticator** is configured and enabled to trust SWA’s issuer + JWKS.
- Your workload identity (e.g., SPIFFE ID claim) is created in Conjur and permitted to read the target secret.

You will need:
- Conjur Cloud tenant URL (e.g., `https://<tenant>.secretsmgr.cyberark.cloud`)
- Conjur **account** (often `conjur`, but confirm for your tenant)
- Conjur JWT authenticator **service id** (example in repo docs: `secureWorkloadAccess`)
- A secret variable id/path to retrieve (example: `data/swa/secrets/myapp/api-key`)

---

## Step 1 — Validate SWA agent socket + fetch a JWT

On the host where SWA Agent runs, verify which socket exists (deployments can vary):

```bash
ls -la /run/swa-agent/api.sock /var/lib/swa-agent/public/api.sock 2>/dev/null
```

### Option A (CLI): Fetch JWT via `spire-agent` (recommended for quick testing)

If you have the `spire-agent` binary available:

```bash
spire-agent api fetch jwt \
  -audience conjur \
  -socketPath /run/swa-agent/api.sock \
  -format json | jq -r '.[].svids[]?.svid'
```

Save it into an environment variable:

```bash
export JWT_TOKEN="$(spire-agent api fetch jwt \
  -audience conjur \
  -socketPath /run/swa-agent/api.sock \
  -format json | jq -r '.[].svids[]?.svid')"
```

Sanity check:

```bash
test -n "$JWT_TOKEN" && echo "JWT captured" || echo "JWT missing"
```

> Notes:
> - The `audience` must match what Conjur JWT authenticator expects (commonly `conjur`, but use your configured value).
> - If your socket is `/var/lib/swa-agent/public/api.sock`, use that in `-socketPath` instead.

---

## Step 2 — Exchange the JWT for a Conjur access token

Set these variables (examples shown):

```bash
export CONJUR_TENANT_HOST="<tenant>.secretsmgr.cyberark.cloud"
export CONJUR_ACCOUNT="conjur"
export CONJUR_AUTHN_JWT_SERVICE_ID="secureWorkloadAccess"
```

Call Conjur’s JWT authenticate endpoint. Conjur returns a token body that should be **base64-encoded** for use in the Authorization header:

```bash
export CONJUR_ACCESS_TOKEN="$(
  curl -sS -X POST \
    "https://${CONJUR_TENANT_HOST}/api/authn-jwt/${CONJUR_AUTHN_JWT_SERVICE_ID}/${CONJUR_ACCOUNT}/authenticate" \
    -H "Content-Type: application/x-www-form-urlencoded" \
    --data-urlencode "jwt=${JWT_TOKEN}" \
  | base64 | tr -d '\n'
)"
```

Sanity check:

```bash
test -n "$CONJUR_ACCESS_TOKEN" && echo "Conjur token captured" || echo "Conjur token missing"
```

If the output is empty, check Conjur audit logs and the JWT authenticator configuration (issuer/audience/JWKS URI/claim mapping).

---

## Step 3 — Retrieve a secret from Conjur Cloud

Set the secret variable id (example):

```bash
export CONJUR_SECRET_ID="data/swa/secrets/myapp/api-key"
```

Fetch it:

```bash
curl -sS \
  -H "Authorization: Token token=\"${CONJUR_ACCESS_TOKEN}\"" \
  "https://${CONJUR_TENANT_HOST}/api/secrets/${CONJUR_ACCOUNT}/variable/${CONJUR_SECRET_ID}"
```

Expected result: the secret value (plain text) returned in the HTTP response.

---

## Step 4 (optional) — Use the Python example from this repo

This repo includes an async Python example at `examples/Conjur/main.py`.

### Run it on the SWA Agent host

Copy `examples/Conjur` onto the SWA Agent host (or run it directly there), then:

```bash
cd examples/Conjur
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
```

Set environment variables (adjust values to match your tenant/config):

```bash
export SPIFFE_ENDPOINT_SOCKET="unix:/var/lib/swa-agent/public/api.sock"
export CONJUR_ACCOUNT="conjur"
export CONJUR_APPLIANCE_URL="https://<tenant>.secretsmgr.cyberark.cloud/api"
export AUTHENTICATOR_ID="secureWorkloadAccess"
export APP_SECRET_ID="data/swa/secrets/myapp/api-key"
```

Run:

```bash
python main.py
```

> If your SPIFFE/SWA socket is `/run/swa-agent/api.sock` rather than `/var/lib/swa-agent/public/api.sock`, set `SPIFFE_ENDPOINT_SOCKET` accordingly (the exact value depends on how the SWA agent exposes the Workload API on your host).

---

## Common troubleshooting checks

- **JWT exchange returns empty response**
  - Confirm Conjur authenticator is enabled: `authn-jwt/<service-id>`
  - Confirm Conjur variables: `jwks-uri`, `issuer`, `audience`, `token-app-property`, `identity-path`
  - Confirm Conjur host identity annotation matches the JWT claim (commonly `sub` = SPIFFE ID)
  - Confirm JWKS and `.well-known/openid-configuration` are publicly reachable by Conjur Cloud

- **Secret fetch returns 403/401**
  - The Conjur identity authenticated but lacks `read`/`execute` on the secret variable
  - Verify `!permit` grants in policy for the specific host identity

- **Can’t fetch JWT from SWA**
  - Confirm `swa-agent` is running and socket exists
  - Check logs: `sudo journalctl -u swa-agent -n 100 --no-pager`

---

## Related repo docs

- `docs/integrations/Conjur.md` (full Conjur Cloud setup, policies, and examples)
- `docs/jwt.md` (JWT signing algorithm compatibility notes)
- `docs/oidc.md` (publishing OIDC/JWKS endpoints)



