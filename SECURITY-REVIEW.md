# Security review

Review date: 2026-12-20

This read-only review identified the following actionable findings:

| # | Severity | Finding | Confidence |
|---|----------|---------|------------|
| 1 | Medium | Longhorn UI is routed without authentication. | 8/10 |
| 2 | Medium | Traefik dashboard and API are routed without active authentication. | 8/10 |

## 1. Unauthenticated Longhorn UI

The [Longhorn HTTPRoute](infrastructure/controllers/addons/longhorn/httproute.yaml#L11-L22) forwards requests to the Longhorn frontend without an authentication layer. The [Longhorn values](infrastructure/controllers/addons/longhorn/longhorn.yaml#L56-L57) enable the UI. The route is attached to the internal Gateway, which accepts routes from all namespaces. A client able to reach that Gateway can access Longhorn's storage-management interface.

**Recommendation:** Put the UI behind an authenticated proxy and restrict Gateway or network access to administrators.

## 2. Unauthenticated Traefik dashboard and API

The [production dashboard route](infrastructure/production/configs/traefik/dashboard-ingress.yaml#L7-L16) exposes `api@internal` without an active authentication middleware. The [Traefik values patch](infrastructure/production/controllers/traefik-values-patch.yaml#L12-L18) assigns the service an internal address. Clients that can reach that address can inspect Traefik configuration and routes.

**Recommendation:** Require authentication for the dashboard route or limit access to a trusted administrator network.
