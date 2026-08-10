#!/usr/bin/env bash
# preprovision — create the two Entra app registrations.
#
# Entra objects are Microsoft Graph, not ARM, so Bicep cannot declare them. This
# runs first because the gateway policies need the API app's client GUID as their
# token audience, and that GUID does not exist until the app does.
#
# Only api://<appId> is set here. The https://<gateway-host>/learnmcp Application
# ID URI cannot exist yet — the gateway does not exist yet — so postprovision.sh
# adds it. That two-pass split is the entire reason these hooks exist.
#
# WHAT GETS CREATED
#   <env>-mcp-api             the resource. Tokens are audienced to this app, and
#                             it exposes the Mcp.Access delegated scope.
#   <env>-mcp-vscode-client   a PUBLIC client. Entra does not support OAuth
#                             Dynamic Client Registration, so an MCP client
#                             cannot register itself and must be handed a client
#                             id. It is a public identifier, not a secret.
#
# Idempotent: re-running finds the existing apps by display name and reuses them.

set -euo pipefail

ENV_NAME="${AZURE_ENV_NAME:?AZURE_ENV_NAME not set — run this through azd}"

API_APP_NAME="${ENV_NAME}-mcp-api"
CLIENT_APP_NAME="${ENV_NAME}-mcp-vscode-client"

# Stable within an app registration; they only have to be unique per app.
SCOPE_ID="0e3f4b8a-1c2d-4e5f-9a7b-3c8d5e6f7a80"

# First-party clients that must be able to request a token for our API without
# throwing a consent prompt at every developer.
VSCODE_FIRST_PARTY="aebc6443-996d-45c2-90f0-388ff96faa56"
AZURE_CLI="04b07795-8ddb-461a-bbee-02f9e1bf7b46"

GRAPH="https://graph.microsoft.com/v1.0"

log()   { printf '  %s\n' "$*"; }
head_() { printf '\n\033[1m%s\033[0m\n' "$*"; }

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

for tool in az jq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "preprovision: '$tool' is required but not on PATH" >&2; exit 1; }
done

head_ "Entra app registrations"

find_app() {
  az ad app list --filter "displayName eq '$1'" --query "[0].{appId:appId,id:id}" -o json 2>/dev/null
}

# ── 1. The API app: what tokens are audienced to ────────────────
existing=$(find_app "$API_APP_NAME")
if [ "$(echo "$existing" | jq -r '.appId // empty')" != "" ]; then
  API_APP_ID=$(echo "$existing" | jq -r '.appId')
  API_OBJ_ID=$(echo "$existing" | jq -r '.id')
  log "reusing $API_APP_NAME ($API_APP_ID)"
else
  created=$(az ad app create --display-name "$API_APP_NAME" --sign-in-audience AzureADMyOrg -o json)
  API_APP_ID=$(echo "$created" | jq -r '.appId')
  API_OBJ_ID=$(echo "$created" | jq -r '.id')
  log "created $API_APP_NAME ($API_APP_ID)"
  # Entra needs a moment before the new object is patchable.
  sleep 15
fi

# ── 2. The client app ───────────────────────────────────────────
existing=$(find_app "$CLIENT_APP_NAME")
if [ "$(echo "$existing" | jq -r '.appId // empty')" != "" ]; then
  CLIENT_APP_ID=$(echo "$existing" | jq -r '.appId')
  CLIENT_OBJ_ID=$(echo "$existing" | jq -r '.id')
  log "reusing $CLIENT_APP_NAME ($CLIENT_APP_ID)"
else
  created=$(az ad app create --display-name "$CLIENT_APP_NAME" --sign-in-audience AzureADMyOrg -o json)
  CLIENT_APP_ID=$(echo "$created" | jq -r '.appId')
  CLIENT_OBJ_ID=$(echo "$created" | jq -r '.id')
  log "created $CLIENT_APP_NAME ($CLIENT_APP_ID)"
  sleep 15
fi

# ── 3. Shape the API app: scope first, pre-authorisation second ─
# This is deliberately two PATCHes. Entra validates preAuthorizedApplications
# against the scopes that ALREADY exist on the app, so naming a scope in the
# same request that creates it fails with:
#
#   Property api.preAuthorizedApplications.delegatedPermissionIds has a
#   Permission Id that cannot be found in the AppPermissions sets.
#
# The scope has to land first, then be referenced.
#
# Note that pass two re-sends oauth2PermissionScopes. Graph PATCH replaces the
# whole `api` object rather than merging into it, so omitting the scopes the
# second time would silently delete them.
scope_block='[{
  "id": "SCOPE_ID_PLACEHOLDER",
  "value": "Mcp.Access",
  "type": "User",
  "isEnabled": true,
  "adminConsentDisplayName": "Access governed MCP servers",
  "adminConsentDescription": "Allows the app to call governed MCP servers as the signed-in user.",
  "userConsentDisplayName": "Access governed MCP servers",
  "userConsentDescription": "Allows the app to call governed MCP servers on your behalf."
}]'
scope_block="${scope_block//SCOPE_ID_PLACEHOLDER/$SCOPE_ID}"

api_scope_patch=$(jq -n \
  --arg appId "$API_APP_ID" \
  --argjson scopes "$scope_block" \
  '{
    identifierUris: ["api://\($appId)"],
    api: {
      requestedAccessTokenVersion: 2,
      oauth2PermissionScopes: $scopes
    }
  }')

az rest --method patch --url "$GRAPH/applications/$API_OBJ_ID" \
  --headers "Content-Type=application/json" --body "$api_scope_patch" -o none
log "exposed the Mcp.Access scope"

sleep 10

api_preauth_patch=$(jq -n \
  --argjson scopes "$scope_block" \
  --arg scopeId "$SCOPE_ID" \
  --arg vscode "$VSCODE_FIRST_PARTY" \
  --arg cli "$AZURE_CLI" \
  --arg client "$CLIENT_APP_ID" \
  '{
    api: {
      requestedAccessTokenVersion: 2,
      oauth2PermissionScopes: $scopes,
      preAuthorizedApplications: [
        { appId: $client, delegatedPermissionIds: [$scopeId] },
        { appId: $vscode, delegatedPermissionIds: [$scopeId] },
        { appId: $cli,    delegatedPermissionIds: [$scopeId] }
      ]
    }
  }')

# Retried because Entra's read model lags its write model: the scope can be
# accepted above and still not be visible to this validation for a few seconds.
for attempt in 1 2 3 4 5; do
  if az rest --method patch --url "$GRAPH/applications/$API_OBJ_ID" \
       --headers "Content-Type=application/json" --body "$api_preauth_patch" -o none 2>/dev/null; then
    log "pre-authorised VS Code, the Azure CLI and the client app"
    break
  fi
  [ "$attempt" = "5" ] && { echo "preprovision: could not pre-authorise clients after 5 attempts" >&2; exit 1; }
  sleep 10
done

# ── 4. Shape the client app ─────────────────────────────────────
# Public client, not confidential: an MCP client holds no secret. Loopback plus
# the vscode.dev redirects cover both desktop and web.
#
# Deliberately NOT a SPA platform and deliberately no
# ms-appx-web://Microsoft.AAD.BrokerPlugin/ redirect. That redirect is Windows
# WAM-specific and makes macOS VS Code fail with MSAL platform_broker_error.
client_patch=$(jq -n \
  --arg apiAppId "$API_APP_ID" \
  --arg scopeId "$SCOPE_ID" \
  '{
    publicClient: {
      redirectUris: [
        "https://vscode.dev/redirect",
        "https://insiders.vscode.dev/redirect",
        "http://localhost",
        "http://127.0.0.1"
      ]
    },
    isFallbackPublicClient: true,
    requiredResourceAccess: [{
      resourceAppId: $apiAppId,
      resourceAccess: [{ id: $scopeId, type: "Scope" }]
    }]
  }')

az rest --method patch --url "$GRAPH/applications/$CLIENT_OBJ_ID" \
  --headers "Content-Type=application/json" --body "$client_patch" -o none
log "configured redirect URIs and the Mcp.Access reference on the client app"

# ── 5. Service principals ───────────────────────────────────────
# Without these the apps cannot be consented to or assigned roles.
for app_id in "$API_APP_ID" "$CLIENT_APP_ID"; do
  if [ -z "$(az ad sp list --filter "appId eq '$app_id'" --query "[0].id" -o tsv 2>/dev/null)" ]; then
    az ad sp create --id "$app_id" -o none 2>/dev/null || true
  fi
done
log "service principals present"

# ── 6. Contact details, if the operator did not supply them ─────
# APIM requires a publisher email, and the API Center catalog records an owner
# against every entry. Defaulting both to the deploying user means `azd up`
# never stops to ask, while an operator who cares can set them beforehand:
#
#   azd env set APIM_PUBLISHER_EMAIL platform-eng@yourcompany.com
#   azd env set CATALOG_OWNER_NAME "Platform Engineering"
upn=$(az ad signed-in-user show --query userPrincipalName -o tsv 2>/dev/null || echo "")

if [ -z "$(env_get APIM_PUBLISHER_EMAIL)" ]; then
  [ -z "$upn" ] && upn="admin@example.com"
  azd env set APIM_PUBLISHER_EMAIL "$upn"
  log "APIM_PUBLISHER_EMAIL defaulted to $upn"
fi

if [ -z "$(env_get CATALOG_OWNER_EMAIL)" ] && [ -n "$upn" ]; then
  azd env set CATALOG_OWNER_EMAIL "$upn"
  log "CATALOG_OWNER_EMAIL defaulted to $upn"
fi

azd env set MCP_API_APP_ID "$API_APP_ID"
azd env set MCP_CLIENT_APP_ID "$CLIENT_APP_ID"

head_ "Identity ready"
log "API app    $API_APP_ID   (token audience, owns Mcp.Access)"
log "client app $CLIENT_APP_ID   (public client id for MCP clients)"
