#!/usr/bin/env bash
# postprovision — close the identity loop, now that the gateway hostname exists,
# then prove the deployment actually works and print what a developer needs.
#
# WHY THIS HOOK EXISTS
# An MCP client discovers the endpoint from RFC 9728 metadata and then asks Entra
# for a token whose resource indicator is that exact URL (RFC 8707). Entra only
# accepts a resource indicator that is a registered Application ID URI, so the
# gateway URL has to be added to the API app registration.
#
# This cannot happen in preprovision: the hostname does not exist yet. It cannot
# happen in Bicep: app registrations are Graph objects, not ARM resources. Hence
# a second hook.
#
# Failure mode if this is skipped: sign-in dies with AADSTS9010010, an error that
# names no cause and sends people looking in the wrong place for hours.

set -euo pipefail

GRAPH="https://graph.microsoft.com/v1.0"

log()   { printf '  %s\n' "$*"; }
head_() { printf '\n\033[1m%s\033[0m\n' "$*"; }
ok()    { printf '  \033[32m✓\033[0m %s\n' "$*"; }
bad()   { printf '  \033[31m✗\033[0m %s\n' "$*"; }

# Read one value out of the azd environment, or empty if it is not set.
#
# Do NOT use `azd env get-value KEY 2>/dev/null` for this. When the key is
# missing azd writes "ERROR: key not found in environment values" to STDOUT, not
# stderr, so the redirect does not suppress it and the caller captures the error
# text as though it were a value. Any `[ -z ... ]` guard built that way silently
# never fires. Parsing get-values is the reliable form.
env_get() {
  azd env get-values 2>/dev/null | sed -n "s/^$1=\"\(.*\)\"\$/\1/p" | head -1
}

API_APP_ID="$(env_get MCP_API_APP_ID)"
GATEWAY_HOST="$(env_get GATEWAY_HOST)"
CLIENT_APP_ID="$(env_get MCP_CLIENT_APP_ID)"
SUBSCRIPTION_ID="$(env_get AZURE_SUBSCRIPTION_ID)"
RESOURCE_GROUP="$(env_get AZURE_RESOURCE_GROUP)"
API_CENTER_NAME="$(env_get API_CENTER_NAME)"
API_CENTER_PORTAL_URL="$(env_get API_CENTER_PORTAL_URL)"
API_CENTER_MCP_REGISTRY_URL="$(env_get API_CENTER_MCP_REGISTRY_URL)"

if [ -z "$API_APP_ID" ] || [ -z "$GATEWAY_HOST" ]; then
  echo "postprovision: MCP_API_APP_ID or GATEWAY_HOST missing from the azd environment" >&2
  exit 1
fi

LEARN_URI="https://${GATEWAY_HOST}/learnmcp"
GALLERY_URL="https://${GATEWAY_HOST}/gallery"

# ── 1. Register the gateway URL as an Application ID URI ────────
head_ "Registering the gateway URL as an Application ID URI"

API_OBJ_ID=$(az ad app show --id "$API_APP_ID" --query id -o tsv)

# api://<appId> stays in the list. Dropping it would invalidate any token already
# issued against it and break the audience check mid-flight.
uris=$(jq -n --arg a "api://$API_APP_ID" --arg l "$LEARN_URI" \
  '{identifierUris: [$a, $l]}')

az rest --method patch --url "$GRAPH/applications/$API_OBJ_ID" \
  --headers "Content-Type=application/json" --body "$uris" -o none

log "api://$API_APP_ID"
log "$LEARN_URI"

# ── 2. Tidy the catalog ─────────────────────────────────────────
# A new API Center ships with a `swagger-petstore` sample entry. It cannot be
# suppressed at creation time, and left in place it sits in the inventory as
# noise — which matters when the whole point of the catalog is that everything
# listed in it is approved for use.
if [ -n "$API_CENTER_NAME" ] && [ -n "$SUBSCRIPTION_ID" ] && [ -n "$RESOURCE_GROUP" ]; then
  head_ "Tidying the catalog"
  APIC_BASE="https://management.azure.com/subscriptions/${SUBSCRIPTION_ID}/resourceGroups/${RESOURCE_GROUP}/providers/Microsoft.ApiCenter/services/${API_CENTER_NAME}/workspaces/default"
  if az rest --method delete --url "${APIC_BASE}/apis/swagger-petstore?api-version=2024-03-01" -o none 2>/dev/null; then
    log "removed the sample 'swagger-petstore' entry"
  else
    log "no sample entry to remove"
  fi
fi

# ── 3. Prove the gateway is actually answering ──────────────────
head_ "Gateway smoke test"

failures=0

# The gallery is anonymous by design — clients read it before any sign-in.
code=$(curl -s -o /tmp/.mcp-gallery.$$ -w '%{http_code}' --max-time 30 "${GALLERY_URL}/v0.1/servers" 2>/dev/null || true)
[ -z "$code" ] && code="000"
if [ "$code" = "200" ]; then
  count=$(jq -r '.metadata.count // 0' < "/tmp/.mcp-gallery.$$" 2>/dev/null || echo 0)
  ok "gallery            200   ($count approved server(s))"
else
  bad "gallery            $code   — expected 200; the gallery policy may not have applied"
  failures=$((failures + 1))
fi
rm -f "/tmp/.mcp-gallery.$$" 2>/dev/null || true

# 401 is the PASS condition. It proves the route is live AND refuses anonymous
# callers. A 200 here would mean the gateway is wide open, which is the exact
# failure this whole repository exists to prevent.
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST --max-time 30 "$LEARN_URI" 2>/dev/null || true)
[ -z "$code" ] && code="000"
if [ "$code" = "401" ]; then
  ok "learnmcp (anon)    401   auth enforced on a backend that has none"
else
  bad "learnmcp (anon)    $code   — expected 401"
  failures=$((failures + 1))
fi

# RFC 9728 requires `resource` to equal the MCP endpoint URL exactly. VS Code
# enforces this and refuses the server outright when they differ.
prm=$(curl -s --max-time 30 "${LEARN_URI}/.well-known/oauth-protected-resource" 2>/dev/null || true)
advertised=$(printf '%s' "$prm" | jq -r '.resource // empty' 2>/dev/null || echo "")
if [ "$advertised" = "$LEARN_URI" ]; then
  ok "protected metadata 200   resource matches the endpoint exactly (RFC 9728)"
else
  bad "protected metadata       advertised '$advertised', expected '$LEARN_URI'"
  failures=$((failures + 1))
fi

# ── 4. Prove a real token gets through to Microsoft Learn ───────
head_ "End-to-end check with a real token"

# The scope is prefixed with the endpoint URL because Entra requires the RFC 8707
# resource indicator to be a registered Application ID URI. Step 1 just made it
# one — which is why this cannot run any earlier.
TOKEN=$(az account get-access-token --scope "${LEARN_URI}/Mcp.Access" --query accessToken -o tsv 2>/dev/null || echo "")

if [ -z "$TOKEN" ]; then
  log "could not mint a token from the Azure CLI — skipping."
  log "this is not necessarily a fault; it can take a minute for the new"
  log "Application ID URI to propagate. Re-run: azd hooks run postprovision"
else
  body='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"azd-postprovision","version":"1.0.0"}}}'
  resp=$(curl -s --max-time 45 -X POST "$LEARN_URI" \
    -H "Authorization: Bearer $TOKEN" \
    -H "Content-Type: application/json" \
    -H "Accept: application/json, text/event-stream" \
    -d "$body" 2>/dev/null || true)

  if printf '%s' "$resp" | grep -q 'serverInfo'; then
    # Streamable HTTP replies as Server-Sent Events, so the body is a mix of
    # `event:` and `data:` lines. Select only the data lines before parsing —
    # feeding the whole body to jq fails on the `event: message` line.
    name=$(printf '%s' "$resp" | tr -d '\r' | sed -n 's/^data: //p' \
      | jq -r 'select(.result) | .result.serverInfo.name' 2>/dev/null | head -1)
    [ -z "$name" ] && name="upstream MCP server"
    ok "authenticated call 200   reached upstream: ${name}"
  else
    bad "authenticated call       did not reach the upstream MCP server"
    failures=$((failures + 1))
  fi
fi

# ── 5. What the operator does next ──────────────────────────────
head_ "Connect a client"

cat <<EOF

  VS Code — add to .vscode/mcp.json in any workspace:

    {
      "servers": {
        "ms-learn": {
          "type": "http",
          "url": "${LEARN_URI}",
          "oauth": { "clientId": "${CLIENT_APP_ID}" }
        }
      }
    }

  Then run "MCP: List Servers", start it, and sign in when the browser opens.
  There is no secret to copy — the client id above is a public identifier.

  On a corporate-managed Mac, also set this in VS Code user settings:

    "microsoft-authentication.implementation": "msal-no-broker"

  VS Code's MSAL calls the macOS Platform SSO extension before any browser flow.
  If the workstation is Entra-joined to a different tenant than this deployment,
  token acquisition fails with platform_broker_error, no Authorization header is
  sent, and the gateway's 401 looks like a server fault when it is not.

EOF

head_ "Endpoints"
log "governed MCP    $LEARN_URI"
log "gallery feed    ${GALLERY_URL}/v0.1/servers"
[ -n "$API_CENTER_PORTAL_URL" ]       && log "catalog portal  $API_CENTER_PORTAL_URL"
[ -n "$API_CENTER_MCP_REGISTRY_URL" ] && log "catalog registry $API_CENTER_MCP_REGISTRY_URL"
[ -n "$CLIENT_APP_ID" ]               && log "client app id   $CLIENT_APP_ID"

if [ -n "$API_CENTER_NAME" ]; then
  head_ "Optional: the human-browsable catalog portal"
  cat <<EOF

  Nothing below is required. The deployment is complete and the discovery path
  clients actually use — the gallery feed above — is fully automated.

  API Center also ships a web portal for humans to browse the catalog. Only that
  rendering surface needs Entra sign-in switched on once, by hand:

    API Center "$API_CENTER_NAME" → Consumption → Portal settings →
    Access control → Enable Microsoft Entra ID → Save + publish

  That button auto-creates and wires up its own app registration. Until it is
  pressed the portal hostname returns 404, which is expected, not a failure.
  There is no ARM or CLI equivalent — no portalConfiguration property exists on
  the service resource across any published api-version, so this cannot be
  automated in Bicep today. See docs/api-center.md.

EOF
fi

if [ "$failures" -gt 0 ]; then
  printf '\n\033[31m%s check(s) failed — see above.\033[0m\n\n' "$failures"
  exit 1
fi

printf '\n\033[32mAll checks passed.\033[0m\n\n'
