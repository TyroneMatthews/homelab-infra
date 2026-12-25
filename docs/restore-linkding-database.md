# Restore runbook: linkding database

Test run on 2026-12-24: restored from Backblaze in under 80 seconds; bookmarks (8),
users (2), tags (0), tables (21) and migrations (76) matched the live database.

Source: `s3://tmatt-backups/linkding/`, server name `linkding-postgres`.
Backups run Mon/Wed/Fri 20:00 UTC, kept 30 days, with WAL archived in between.

## Test a restore (does not touch the live database)

### 1. Check there is a completed backup

```sh
kubectl get backups.postgresql.cnpg.io -n linkding
kubectl get cluster linkding-postgres -n linkding
```

Use the full name `backups.postgresql.cnpg.io`; plain `backup` shows Longhorn's.

### 2. Create the temporary cluster

Never add a `plugins` section to this cluster: it would archive into the live backup.

```sh
cat > /tmp/restore-cluster.yaml <<'YAML'
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: linkding-restore
  namespace: linkding
spec:
  instances: 1
  imageName: ghcr.io/cloudnative-pg/postgresql:18.6-system-trixie
  bootstrap:
    recovery:
      source: b2-backup
      database: linkding
      owner: linkding
      secret:
        name: linkding-postgres-app
  # Read-only source. No "plugins" section, so nothing is archived back to the bucket.
  externalClusters:
    - name: b2-backup
      plugin:
        name: barman-cloud.cloudnative-pg.io
        parameters:
          barmanObjectName: linkding-b2
          serverName: linkding-postgres
  storage:
    size: 2Gi
    storageClass: longhorn-db-local
  resources:
    requests:
      memory: "256Mi"
      cpu: "100m"
    limits:
      memory: "512Mi"
YAML
kubectl apply -f /tmp/restore-cluster.yaml
kubectl wait --for=condition=Ready cluster/linkding-restore -n linkding --timeout=480s
```

### 3. Compare live and restored

Prints counts and dates only. No exec and no passwords shown.

```sh
cat > /tmp/restore-check.yaml <<'YAML'
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: restore-check
  namespace: linkding
spec:
  endpointSelector:
    matchLabels:
      job-name: restore-check
  egress:
    - toEndpoints:
        - matchExpressions:
            - key: cnpg.io/cluster
              operator: Exists
      toPorts:
        - ports:
            - {port: "5432", protocol: TCP}
---
apiVersion: batch/v1
kind: Job
metadata:
  name: restore-check
  namespace: linkding
spec:
  backoffLimit: 2
  template:
    spec:
      restartPolicy: Never
      automountServiceAccountToken: false
      securityContext:
        runAsNonRoot: true
        runAsUser: 26
        seccompProfile: {type: RuntimeDefault}
      containers:
        - name: psql
          image: ghcr.io/cloudnative-pg/postgresql:18.6-system-trixie
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities: {drop: [ALL]}
          env:
            - name: PGUSER
              valueFrom: {secretKeyRef: {name: linkding-postgres-app, key: username}}
            - name: PGPASSWORD
              valueFrom: {secretKeyRef: {name: linkding-postgres-app, key: password}}
            - {name: PGDATABASE, value: linkding}
            - {name: PGOPTIONS, value: "-c default_transaction_read_only=on"}
          command: ["/bin/bash", "-ec"]
          args:
            - |
              q="select 'bookmarks', count(*), max(date_added)::text from bookmarks_bookmark
                 union all select 'tags', count(*), null from bookmarks_tag
                 union all select 'users', count(*), null from auth_user
                 union all select 'tables', count(*), null from information_schema.tables where table_schema='public'
                 union all select 'migrations', count(*), max(applied)::text from django_migrations"
              for h in linkding-postgres-rw linkding-restore-rw; do
                echo "== $h"
                psql -h "$h" -At -F ' | ' -c "$q"
              done
YAML
kubectl apply -f /tmp/restore-check.yaml
kubectl wait --for=condition=Complete job/restore-check -n linkding --timeout=150s
kubectl logs job/restore-check -n linkding
```

The two blocks should match. Changes made in the last few minutes may not be archived yet.

To check that changes made after a backup are recovered too (not yet tested): add a
bookmark, wait about 10 minutes, then run steps 2 and 3.

### 4. Clean up

```sh
kubectl delete -f /tmp/restore-check.yaml -f /tmp/restore-cluster.yaml
kubectl get cluster,pods,pvc -n linkding    # no linkding-restore left
```

## If something fails

```sh
kubectl describe cluster linkding-restore -n linkding
kubectl get pods -n linkding
kubectl logs -n linkding -l cnpg.io/cluster=linkding-restore --all-containers --tail=50
hubble observe -P --verdict DROPPED --namespace linkding
```

## Real recovery (outline, NOT tested)

For when the live database is lost or damaged. It replaces the database, so read it all first.

1. You need your SOPS age key if the cluster itself is gone.
2. Run the test above first to confirm the backup is good.
3. In `apps/production/linkding/postgres-cluster.yaml`:
   - replace `bootstrap.initdb` with the `bootstrap.recovery` block from step 2, and add `externalClusters`;
   - change the archiver's `serverName` under `plugins` to a new name such as `linkding-postgres-v2`.
     CNPG will not archive into a folder that already holds another cluster's backups.
     Keep `externalClusters` pointing at the old name.
4. Merge to `main`. Bootstrap settings only apply to a new cluster, so the old one has to be
   deleted (`kubectl delete cluster linkding-postgres -n linkding`). **This deletes its volumes.**
   Flux then recreates it from the backup.
5. Take a new backup straight away and confirm `ContinuousArchiving=True`.

To recover to a point before a mistake, add `recoveryTarget.targetTime` under `bootstrap.recovery`.
