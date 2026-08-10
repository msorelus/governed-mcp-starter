# Security

## Reporting a vulnerability

This is a demonstration sample, not a supported Microsoft product. Do not report
issues found here through the Microsoft Security Response Center.

If you find a security problem in this sample, open a GitHub issue describing
it. If you believe you have found a vulnerability in **Azure API Management,
Azure API Center, or Microsoft Entra ID themselves**, report it to MSRC at
<https://msrc.microsoft.com/create-report> rather than here.

## What this sample is, and is not

The pattern is sound and every control described in the README was verified
against a live deployment. The *deployment* is deliberately sized for a sandbox
subscription and is not production-hardened. Before this carries production
traffic, at minimum:

- **Move off the default tier.** `Basicv2` has no availability zones and no SLA
  suitable for production. Use Standard v2 or Premium.
- **Restrict network exposure.** The gateway is public. Put it behind a private
  endpoint or a WAF, and restrict egress.
- **Review the rate limit.** The shipped per-user limit is illustrative. API
  Management rate limiting is also approximate, because its counters are
  distributed — throttling is routinely observed somewhat past the nominal
  limit. If you need a hard ceiling, enforce it elsewhere.
- **Set a token lifetime and revocation story.** This sample validates tokens
  but takes no position on lifetime, refresh, or revocation.
- **Decide who may register a server in the catalog.** Presence in API Center is
  what "approved" means in this pattern, so that write path is a security
  boundary. It has no approval gate here.
- **Review the diagnostic verbosity.** Traces record the caller's UPN and object
  id. That is the point — attribution — but it is also personal data subject to
  your retention and privacy obligations.

## Notes on what the sample does with credentials

- The caller's Entra token is **stripped at the gateway** and never forwarded to
  the third-party upstream. See `infra/policies/learn-mcp-inbound.xml`.
- The `clientId` in the client configuration is a **public identifier, not a
  secret**. Entra does not support OAuth Dynamic Client Registration, so clients
  must be given one. It is safe to commit and distribute.
- No secrets are committed to this repository. Deployment-specific values live
  in `.azure/`, which is git-ignored.
- `mcp.client` in the trace is taken from `User-Agent` and is **caller-supplied
  and trivially spoofed**. Treat it as a hint about which tool is calling, never
  as an assertion. The validated Entra claims are the trustworthy part.
