# Troubleshooting log

Problems found in the homelab, newest first, with the commands that found each cause. Dead ends are left out.

## 2026-12-26: Authentik can't reach Google when adding it as a sign-in source

**Symptom:** Saving the source showed `Oidc well known url: ... Failed to establish a new connection: [Errno 101] Network is unreachable`.

**Cause:** Authentik's network policy allowed no internet traffic. The "unreachable" wording is probably from the IPv6 attempt, as the cluster is IPv4 only.

**Commands that found it:**

1. Look for dropped traffic from Authentik.

   ```sh
   hubble observe -P --since 1h --from-namespace authentik --verdict DROPPED
   ```

   Showed `Policy denied` to internet addresses on port 443.

2. Check which IP families the cluster has.

   ```sh
   kubectl get cm -n kube-system cilium-config -o jsonpath='ipv4={.data.enable-ipv4} ipv6={.data.enable-ipv6}{"\n"}'
   ```

**Fix:** Allowed Google's sign-in hosts on port 443 in `apps/production/authentik/network-policy.yaml`. Not yet confirmed.

## 2026-12-24: Longhorn can't connect to the NAS for backups

**Symptom:** The backup target showed `available=false`.

**Cause:** The NAS refused the SMB login (`mount error(13): Permission denied`). The network path works.

**Commands that found it:**

1. Read the backup target's error.

   ```sh
   kubectl get backuptargets.longhorn.io default -n longhorn-system -o jsonpath='{.status.conditions[0].message}' | grep -i 'mount error'
   ```

**Fix:** Check the NAS user's password and share permission. Confirmed: the backup target became available.

## 2026-12-24: linkding database backup fails, and its new secret file was empty

**Symptom:** A manual backup of `linkding-postgres` showed `failed`. While adding backups, `backblaze-creds.yaml` came out empty.

**Cause:** The cluster had no backup plugin configured. The empty file was most likely the decrypt step failing because `SOPS_AGE_KEY_FILE` wasn't set in that terminal.

**Commands that found it:**

1. Read the backup's error.

   ```sh
   kubectl get backups.postgresql.cnpg.io -n linkding -o custom-columns=NAME:.metadata.name,PHASE:.status.phase,ERROR:.status.error
   ```

2. Check the new secret has encrypted values (should be 2 or more).

   ```sh
   grep -c 'ENC\[' apps/production/linkding/backblaze-creds.yaml
   ```

**Fix:** Added the plugin, store and schedule (branch `linkding-backup`), and set `SOPS_AGE_KEY_FILE` before creating the secret. Confirmed: a backup completed on 2026-12-24.

## 2026-12-24: Mealie can't import a recipe from a URL

**Symptom:** "Looks Like We Couldn't Find Anything" when importing from a recipe site (`example.com`).

**Likely cause:** The site refuses automated requests (`406`). Not a network policy problem: nothing from Mealie was dropped.

**Commands that found it:**

1. Look for blocked traffic.

   ```sh
   hubble observe -P --since 20m --from-namespace mealie --verdict DROPPED
   ```

2. Request the page as a script would.

   ```sh
   curl -s -o /dev/null -w '%{http_code}\n' https://example.com/some-recipe/
   ```

**Fix:** None for this site: importing its HTML also failed, while a large recipe site imports fine. Most likely the page has no structured recipe data. Paste the recipe as schema.org JSON, or enter it by hand. Confirmed: pasting it as JSON works.

## 2026-12-23: Authentik "Redirect URI Error" signing in to Mealie

**Symptom:** Authentik answered Mealie's sign-in request with `400`.

**Cause:** `redirect_uri_no_match`: the `mealie` provider's redirect URI doesn't match what Mealie sends.

**Commands that found it:**

1. See what Mealie sends.

   ```sh
   curl -s -o /dev/null -w '%{redirect_url}\n' https://mealie.example.com/api/auth/oauth
   ```

2. Read Authentik's reason.

   ```sh
   kubectl logs -n authentik deploy/authentik-server --since=2m | grep redirect_uri_no_match
   ```

**Fix:** Set the provider's redirect URI to `https://mealie.example.com/login` (strict). Confirmed: sign-in works.

## 2026-12-23: investments loads in a private window without asking to sign in

**Symptom:** After putting investments behind Authentik, the app opened without a login page.

**Cause:** The browser window already had an Authentik session. The protection was working.

**Commands that found it:**

1. Request the app with no cookies.

   ```sh
   curl -s -o /dev/null -w '%{http_code}\n' https://investments.example.com/api/accounts
   ```

   Returned `302` to the sign-in start page.

2. Look at what the browser sent.

   ```sh
   kubectl logs -n authentik deploy/authentik-server --since=15m | grep -E '/application/o/authorize|/if/flow|outpost.goauthentik.io'
   ```

   The browser went from `authorize` straight to `callback`, with no login flow.

**Fix:** Sign out at `/outpost.goauthentik.io/sign_out` and `https://authentik.example.com/if/flow/default-invalidation-flow/`. Confirmed.

## 2026-12-23: Authentik "Redirect URI Error" signing in to linkding

**Symptom:** Authentik answered the sign-in request with `400`, "Redirect URI Error".

**Cause:** The `linkding` provider has no redirect URI matching the one linkding sends.

**Commands that found it:**

1. See what linkding sends, and what Authentik answers.

   ```sh
   u=$(curl -s -o /dev/null -w '%{redirect_url}' https://linkding.example.com/oidc/authenticate/); echo "$u"; curl -s -o /dev/null -w '%{http_code}\n' "$u"
   ```

2. Read the reason.

   ```sh
   kubectl logs -n authentik deploy/authentik-server --since=2m | grep -i redirect
   ```

**Fix:** Add `https://linkding.example.com/oidc/callback/` (strict) to the provider's redirect URIs. Confirmed: sign-in works.

## 2026-12-23: linkding OIDC sign-in with Authentik not working

**Symptom:** A `linkding` provider existed in Authentik, but linkding had no working sign-in.

**Cause:** Several missing pieces: no Authentik application or redirect URI, no `OIDC_*` settings on linkding, a network policy that blocked Authentik, and no email on the linkding account.

**Commands that found it:**

1. Request the discovery URL from the linkding pod.

   ```sh
   kubectl exec -n linkding deploy/linkding -c linkding -- python -c "import urllib.request as u; print(u.urlopen('https://authentik.example.com/application/o/linkding/.well-known/openid-configuration', timeout=6).status)"
   ```

   Returned `403`.

2. Confirm it was a policy drop.

   ```sh
   hubble observe -P --since 5m --from-namespace linkding --verdict DROPPED
   ```

3. Check what linkding is configured with.

   ```sh
   kubectl get deploy linkding -n linkding -o jsonpath='{range .spec.template.spec.containers[0].env[*]}{.name}{"\n"}{end}'
   ```

**Fix:** Added the settings, secret and policy rule (branch `linkding-oidc`). Confirmed: sign-in works.

## 2026-12-22: Vaultwarden website icons don't download

**Symptom:** Logs showed `Unable to download icon`.

**Cause:** Vaultwarden's network policy doesn't allow web access. Icons for LAN addresses are also refused by Vaultwarden itself (`is not a global IP`).

**Commands that found it:**

1. Try a web request from the Vaultwarden pod.

   ```sh
   kubectl exec -n vaultwarden deploy/vaultwarden -- curl -sS -m 8 -o /dev/null -w '%{http_code}\n' https://github.com/favicon.ico
   ```

   Timed out.

2. Read the icon messages.

   ```sh
   kubectl logs -n vaultwarden deploy/vaultwarden --since=24h | grep -i icon
   ```

**Fix:** Not applied, by choice (icons are cosmetic). If wanted, set `iconService: "bitwarden"` in `apps/production/vaultwarden/vaultwarden-helmrelease.yaml`. Vaultwarden then needs no web access, and Bitwarden's icon service sees the domain names.

## 2026-12-22: Bitwarden extension shows "404 page not found" after the Vaultwarden cutover

**Symptom:** Logging in from the browser extension failed with `404 page not found`.

**Likely cause:** The browser was still reaching the old Traefik address, `<traefik-ip>`, which no longer has a Vaultwarden route. DNS already returned `<internal-gateway-ip>`.

**Commands that found it:**

1. Ask both addresses for the same page.

   ```sh
   for ip in <traefik-ip> <internal-gateway-ip>; do curl -s -w " [%{http_code}]\n" --resolve vaultwarden.example.com:443:$ip https://vaultwarden.example.com/api/config | head -c 100; done
   ```

   The Traefik address returned `404 page not found`; the internal gateway returned the Vaultwarden config.

2. Check whether the computer still connects to Traefik (use its IP).

   ```sh
   hubble observe -P --since 10m --from-ip <your-pc-ip> | grep traefik/
   ```

   Showed connections to Traefik after the cutover. This doesn't show the hostname.

**Fix:** Flush the computer's DNS cache and restart the browser. Confirmed: login from the extension works.

## 2026-12-22: Vaultwarden `/admin` reachable through the Cilium gateways

**Symptom:** `<internal-gateway-ip>:443/admin` served the admin page to a pod outside `<home-subnet>`, and `//admin` got past the redirect on the public gateway. The Traefik route was not affected.

**Cause:** Two problems. Cilium only applies a redirect with `scheme: https` to requests that are not already HTTPS. The gateway also doesn't merge double slashes, while Vaultwarden does.

**Commands that found it:**

1. Request the admin paths from a pod, which is outside the allowed subnet.

   ```sh
   kubectl run probe -n default --image=curlimages/curl:8.11.1 --restart=Never --rm -i --command -- sh -c 'for p in /admin //admin; do curl -s --path-as-is -o /dev/null -w "$p %{http_code}\n" --resolve vaultwarden.example.com:443:<internal-gateway-ip> https://vaultwarden.example.com$p; done'
   ```

   Showed `200` for both.

2. Look at the match rules Cilium generated.

   ```sh
   kubectl get ciliumenvoyconfig cilium-gateway-internal-gateway -n gateway-system -o yaml | grep -B8 -A8 'pathSeparatedPrefix: /admin'
   ```

   Showed the redirect only matches when `X-Forwarded-Proto` is not `https`.

**Fix:** Remove `scheme` from the redirect and also match `/{2,}admin` (PR #193). Confirmed: from a pod, no variation of `/admin` returned the admin page on `<internal-gateway-ip>:443` or `<public-gateway-ip>:443`, and port 8443 returned 403.

## 2026-12-22: CI failed at "SOPS encryption marker check"

**Symptom:** The `security` workflow failed on the `netpol-apps` branch. The last lines were `SOPS encryption marker check` and `Process completed with exit code 1`.

**Cause:** Not SOPS. Commit `24000b4` deleted the folders inside `apps/stage`, but `apps/stage/kustomization.yaml` still lists them, so it no longer builds. The script runs every section before exiting, so the last section printed isn't always the one that failed.

**Commands that found it:**

1. Run the same script as CI and look for the section that failed.

   ```sh
   ./scripts/validate-manifests.sh 2>&1 | grep -A2 -E 'FAILED|Invalid: [1-9]|UNENCRYPTED|PLAINTEXT|Could not parse'
   ```

   Showed `kustomize build FAILED for apps/stage` and the missing `vaultwarden` folder.

2. See what the latest commit deleted.

   ```sh
   git show --stat 24000b4
   ```

   Showed the three `apps/stage` app folders being removed.

3. Check what still points to them.

   ```sh
   cat apps/stage/kustomization.yaml
   ```

   Showed `vaultwarden`, `cloudflare-tunnel` and `firefly` still listed.

**Fix:** Set `resources: []` in `apps/stage/kustomization.yaml`. The staging folders stay for future use. Confirmed: CI passed on commit `8e35b7b` (PR #191).

## 2026-12-22: "Access denied" on test-linkding.example.com

**Symptom:** The page showed only the text `Access denied` when opened through the Cloudflare tunnel.

**Cause:** The egress policy in the `cloudflared` namespace didn't allow the tunnel pods to reach linkding. At a gateway, Cilium checks the sending pod's policy against the app's pod and port, not the gateway IP.

**Commands that found it:**

1. Look for dropped requests from the tunnel. Load the page first, because Hubble only keeps recent traffic.

   ```sh
   hubble observe -P --namespace cloudflared --verdict DROPPED --last 25
   ```

   Showed `cf-general` requests to `public-gateway:443` as `http-request DROPPED`.

2. Check what the tunnel pods are allowed to reach.

   ```sh
   kubectl get cnp allow-cloudflared-tunnel-egress -n cloudflared -o jsonpath='{.spec.egress}'
   ```

   Showed no rule for linkding.

3. Check which destination Cilium compares the policy with.

   ```sh
   curl -sSf https://raw.githubusercontent.com/cilium/proxy/main/cilium/l7policy.cc | sed -n 214,290p
   ```

   Showed that it uses the backend's address and port. The line numbers may move as the file changes.

**Fix:** Added `allow-public-gateway-backends`, which lets `cf-general` reach linkding on port 9090 (PR #189). Every other app published through `public-gateway` needs its own entry in that policy.

## 2026-12-22: linkding test route not deployed

**Symptom:** The new public gateway and linkding test route weren't working.

**Cause:** The commit was only on the `denardm1` branch. Flux deploys from `main`.

**Commands that found it:**

1. Check which branch Flux deploys.

   ```sh
   cat clusters/production/flux-system/gotk-sync.yaml
   ```

   Showed `branch: main`.

2. Check whether the commit is in `main`.

   ```sh
   git fetch origin
   git merge-base --is-ancestor 9dd28ff origin/main && echo "in main" || echo "not in main"
   ```

   Showed `not in main`.

**Fix:** Merged `denardm1` into `main` (PR #187).

## 2026-12-24: manifest validation failed downloading a schema

**Symptom:** The manifest check reported `failed downloading schema` for every `Namespace`, ending in `Valid: 0, Invalid: 0, Errors: 5`.

**Cause:** `kubeconform` couldn't download the schema from GitHub. The manifests were fine.

**Commands that found it:**

1. Check whether the schema URL responds.

   ```sh
   curl -sS -o /dev/null -w '%{http_code}\n' https://raw.githubusercontent.com/yannh/kubernetes-json-schema/master/master-standalone-strict/namespace-v1.json
   ```

   Showed `200`.

2. Run the check again on the same commit.

   ```sh
   ./scripts/validate-manifests.sh
   ```

   Passed with no errors.

**Fix:** Nothing to change. Run the check again.
