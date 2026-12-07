# Vaultwarden database recovery and Flux notes

This note records the Vaultwarden outage, the recovery that restored service,
and the GitOps changes needed to keep the fix. No credentials or decrypted
secret values are included.

## What failed

Vaultwarden reported connection refusals to
`vaultwarden-postgresql-rw.vaultwarden.svc.cluster.local:5432`. This was a
database outage, not an HTTP probe or Vaultwarden port problem: Cloud Native
PostgreSQL (CNPG) had no ready PostgreSQL instance behind the service.

The original `vaultwarden-postgresql` Cluster was in
`Cluster is unrecoverable and needs manual intervention`. Its
`vaultwarden-postgresql-1-full-recovery` Job exhausted its retries
(`BackoffLimitExceeded`), leaving its PVC bound and initializing. By the time
the cluster could be inspected, the failed Vaultwarden recovery pods had been
removed, so their detailed logs were unavailable. The exact error from that
first restore attempt could not be established.

## What the archive inspection showed

The configured source in the original production manifest pointed at the B2
prefix `vaultwarden-postgresql-p2s`. The completed, newer backups we verified
were under the separate `vaultwarden-postgresql` prefix. For example,
`backup-20261127200000` was marked `DONE`; Barman's live catalog also reported
the Dec 6 backup `backup-20261206192605` as complete, even though an earlier
downloaded `backup.info` snapshot showed `STARTED`.

The Dec 6 backup began at `00000004000000020000009C`. During recovery, Barman
downloaded the catalog and selected that backup from
`vaultwarden-postgresql`. PostgreSQL restored WAL through
`00000004000000020000009E`; the next requested segment,
`00000004000000020000009F`, was not present. PostgreSQL nevertheless promoted
and CNPG reported the recovered cluster healthy. The exact final replay
position/time was not captured, so transactions beyond the latest available
WAL may be missing.

Separately, a retained Firefly recovery pod showed the Barman plugin rejecting
a recovery destination with `Expected empty archive`. That was evidence of a
shared plugin failure mode, not proof of the specific cause of Vaultwarden's
first failed attempt. The successful Vaultwarden recovery used a fresh,
dedicated destination prefix to avoid reusing an existing archive.

## Recovery performed

To avoid risking the failed cluster's PVC, recovery was performed as a separate
CNPG Cluster:

- New cluster: `vaultwarden-postgresql-restore`
- Recovery source prefix: `vaultwarden-postgresql`
- Output WAL archive prefix: `vaultwarden-postgresql-restore-20261207`
- PostgreSQL image: `ghcr.io/cloudnative-pg/postgresql:18.4-system-trixie`
- Storage: a new 10 GiB `longhorn-db` PVC; the old cluster and PVC were left
  intact

The production HelmRelease now points to
`vaultwarden-postgresql-restore-rw.vaultwarden.svc.cluster.local`. Verification
showed the recovered database owned by `vaultwarden`, the `vaultwarden` role
present, 29 tables in the `public` schema, and `pg_is_in_recovery() = false`.
CNPG reported the restore cluster healthy, and Vaultwarden reached 1/1 Ready.

The recovery cluster now has two instances: the primary and an asynchronous
streaming standby on a separate node. CNPG reports both instances ready and
healthy. The original failed cluster is no longer part of the production
Kustomization. Its Cluster and PVC are scheduled for removal after Flux
reconciles this manifest change; the underlying Longhorn PV uses `Retain` and
the B2 archives are being kept.

## ScheduledBackup immutability

CNPG treats `ScheduledBackup.spec.cluster` as immutable. Updating the existing
`vaultwarden-b2-backup` resource from `vaultwarden-postgresql` to
`vaultwarden-postgresql-restore` caused Flux server-side dry-run to fail with:

```text
spec.cluster: Invalid value: cluster reference is immutable after creation
```

The desired manifest uses a new resource name,
`vaultwarden-b2-backup-restore`, targeting the restored cluster. Once this
change is reconciled, Flux can create the new schedule and prune the old
resource instead of trying to mutate its immutable cluster reference. The
replacement schedule is enabled; the duplicate legacy schedule is suspended.

## Cloudflare Tunnel in production Flux

The production `cloudflared` Deployment existed in the repository but was not
included by `apps/production/kustomization.yaml`. Its required
`cloudflared-token` Secret was also omitted from the production secrets
Kustomization, and the `cloudflared` Namespace was not declared there.

The Flux configuration now:

1. Includes `apps/production/cloudflare` in the production apps Kustomization.
2. Adds a Kustomization for the Cloudflare Deployment.
3. Includes the existing SOPS-encrypted `cloudflare-token.yaml` in
   `infrastructure/secrets/production`.
4. Creates the `cloudflared` Namespace through that secrets Kustomization,
   which runs before the apps Kustomization.
5. Places `restartPolicy: Always` at the pod-spec level.

The token remains encrypted in Git. Do not copy decrypted token values into
logs, documentation, or command output.

## Why Traefik and Cloudflare stopped working after the cluster wipe

The Vaultwarden Service and IngressRoute were healthy, and both
`cloudflared` replicas connected to Cloudflare. The Tunnel's remote
configuration routed `vaultwarden.tmatthews.casa` to
`https://traefik.traefik.svc.cluster.local:443`, with origin certificate
verification enabled.

The cluster wipe removed the in-cluster Let's Encrypt ClusterIssuer and TLS
Secret. Production Flux had not been applying the existing cert-manager
manifests: `infrastructure/production/configs/kustomization.yaml` included the
Traefik and Cilium base configurations, but omitted
`infrastructure/configs/base/cert-manager`. As a result:

- Traefik reported the route's `vaultwarden/wildcard-tmatthews-casa-tls`
  Secret was missing.
- Traefik served its generated default certificate, whose name did not match
  `vaultwarden.tmatthews.casa`.
- `cloudflared` rejected that certificate with an `x509` hostname mismatch.
- Local HTTPS verification failed too; using `curl -k` hid the certificate
  failure and made the route appear healthy.

The fix includes the cert-manager base in the production infrastructure
Kustomization and declares a wildcard Certificate in the `vaultwarden`
namespace. A namespace-local Secret is required because the Vaultwarden
IngressRoute is also in `vaultwarden`. The existing ClusterIssuer uses the
SOPS-managed Cloudflare DNS API token for DNS-01 issuance. TLS verification
remains enabled; it is not bypassed.

After applying the issuer and Certificates, cert-manager issued a Let's
Encrypt certificate whose SANs include `*.tmatthews.casa` and
`tmatthews.casa`. Normal certificate-verified HTTPS to the internal Traefik
origin returned HTTP 200, and a request forced through Cloudflare's public
edge also returned HTTP 200 from Vaultwarden.

## GitOps state and follow-up

The commits containing the recovery and Cloudflare changes are on branch
`denardm1`. Production Flux watches `main` at `./apps/production`, so these
changes must be merged to `main` before Flux can apply them. At the last
inspection, the recovery and Cloudflare app changes had reached `main`, and
the application was running. The certificate issuer and Certificates were
applied directly to the cluster to restore service; the new production
infrastructure Kustomize inclusion still needs to reach `main` so Flux can own
and preserve those resources. The production apps Kustomization can also
report unhealthy because the separate Firefly HelmRelease is failing.

After merging, reconcile and verify the source, production secrets, and apps:

```sh
flux reconcile source git flux-system -n flux-system
flux reconcile kustomization production-infra-secrets -n flux-system
flux reconcile kustomization production-infra-configs -n flux-system
flux reconcile kustomization apps -n flux-system

kubectl get cluster vaultwarden-postgresql-restore -n vaultwarden
kubectl get pods -n vaultwarden
kubectl get scheduledbackup -n vaultwarden
kubectl get namespace cloudflared
kubectl get secret cloudflared-token -n cloudflared
kubectl get deployment cloudflared -n cloudflared
```

Check `vaultwarden-b2-backup-restore` is unsuspended and targets
`vaultwarden-postgresql-restore`. Confirm a new backup completes before
considering cleanup of the old cluster or PVC.
