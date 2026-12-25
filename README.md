# 🏡 Home Infrastructure & GitOps Cluster

A declarative home-lab Kubernetes environment managed with GitOps.

---

## 🎯 Purpose

This repo is both my running infrastructure and my learning environment for running a production-style Kubernetes platform at home.

I use it to get hands-on with:

* Kubernetes administration and troubleshooting
* GitOps and declarative infrastructure
* Kubernetes networking and Gateway API
* Infrastructure automation
* Secret management and encryption
* Persistent storage and PostgreSQL
* Backup and disaster recovery
* Security and access control
* Running self-hosted apps

The point isn't just to have apps running. It's to actually understand what's happening underneath: how the pieces talk to each other, how to change infra without breaking it, and how to recover when something inevitably does break. Everything here aims to be declarative, reproducible, secure, and recoverable.

Infra, apps, and config all live in Git so changes can be reviewed, reproduced, and rolled back.

---

## 🧭 Architecture

![Homelab Network Architecture](docs/architecture/network-design.drawio.svg)

### Gateway Routing

![Gateway Routing](docs/architecture/gateway.drawio.svg)

```text
┌─────────────────────────────────────┐
│            Applications             │
│  Vaultwarden · Authentik · etc.     │
├─────────────────────────────────────┤
│          Traffic & Access           │
│  Cilium Gateway API · Cloudflare    │
├─────────────────────────────────────┤
│          Infrastructure             │
│  Flux · cert-manager · CNPG · DNS   │
├─────────────────────────────────────┤
│          Kubernetes Platform        │
│             Talos Linux             │
└─────────────────────────────────────┘
```

Flux watches this repo (Git is the source of truth) and reconciles it against the cluster, applying infrastructure first, then apps.

Internal traffic goes through the internal Cilium Gateway. External traffic comes in over Cloudflare Tunnel to a separate public Cilium Gateway, and only the apps with a public route are reachable that way. Admin pages that sit on port 8443 are limited to the home network. Traefik is also deployed, with its dashboard restricted to the home network. Service IPs are advertised internally over BGP.

Secrets are encrypted using SOPS and age prior to commit, with Flux decrypting them at reconcile time. No plaintext secrets ever hit the repository. Gitleaks validates that no unencrypted secrets enter the repo before anything is committed.

The domain, gateway addresses, and home subnet are written as placeholders such as `${DOMAIN}`, which Flux fills in from an encrypted `cluster-vars` Secret. A cluster needs that Secret before it can reconcile: `DOMAIN`, `TRAEFIK_IP`, `INTERNAL_GW_IP`, `PUBLIC_GW_IP`, `HOME_SUBNET`, `LB_POOL_START`, and `LB_POOL_STOP`.

---

## 🛠️ Technology Stack

### Kubernetes Platform

| Technology  | Role                                              |
| :---------- | :------------------------------------------------ |
| Talos Linux | Immutable, API-driven Kubernetes operating system |
| Kubernetes  | Container orchestration platform                  |
| FluxCD      | GitOps continuous delivery and reconciliation     |
| Kustomize   | Declarative Kubernetes configuration and overlays |

### Networking & Ingress

| Technology         | Role                                                   |
| :----------------- | :----------------------------------------------------- |
| Cilium             | CNI, eBPF networking, network policy, LB IPAM, and BGP |
| Cilium Gateway API | Internal and public application gateways               |
| Traefik            | Secondary gateway / ingress controller                 |
| Gateway API        | Kubernetes-native HTTP routing                         |
| Cloudflare Tunnel  | Secure external access without direct inbound exposure |

### TLS & DNS

| Technology     | Role                                       |
| :------------- | :----------------------------------------- |
| cert-manager   | Automated certificate issuance and renewal |
| Let's Encrypt  | Public certificate authority               |
| Cloudflare DNS | DNS-01 challenge provider                  |
| ExternalDNS    | Automated DNS record management            |
| Technitium DNS | Internal / split-horizon DNS               |

### Identity & Security

| Technology           | Role                                                |
| :------------------- | :-------------------------------------------------- |
| Authentik            | Single sign-on (OIDC)                               |
| SOPS + age           | Secret encryption                                   |
| Network policies     | Per-app traffic restrictions, shared as components  |
| Gitleaks             | Secret scanning, pre-commit and in CI               |
| Trivy                | Configuration scanning in CI                        |
| Kustomize + kubeconform | Manifest build and schema validation in CI       |
| Renovate             | Dependency update pull requests                     |

### Observability

| Technology            | Role                             |
| :-------------------- | :------------------------------- |
| kube-prometheus-stack | Metrics, alerting, and Grafana   |
| Hubble UI             | Network flow visibility          |
| metrics-server        | Resource usage metrics           |

### Storage

| Technology             | Role                                                    |
| :--------------------- | :------------------------------------------------------ |
| Longhorn               | Replicated block storage for app and database volumes   |
| NFS Client Provisioner | Dynamic PV provisioning on the NAS                      |
| NAS                    | NFS storage and Longhorn volume backup target           |
| Backblaze B2           | Off-site object storage for database backups            |

### Databases & Disaster Recovery

| Technology          | Role                                |
| :------------------ | :---------------------------------- |
| PostgreSQL          | Application database                |
| CloudNativePG       | Kubernetes PostgreSQL operator      |
| Barman Cloud Plugin | PostgreSQL backup to object storage |
| Longhorn backups    | App volume backups to the NAS       |

The Authentik, Investments, Linkding, Mealie, and Vaultwarden databases have scheduled backups to Backblaze B2 (Monday, Wednesday, and Friday), and I test restores using the manifests. App volumes in the `nas-backup` group are backed up to the NAS afterwards.

### Applications

| Application | Purpose                        | Public access |
| :---------- | :----------------------------- | :-----------: |
| Authentik   | Identity provider / SSO        |      Yes      |
| Vaultwarden | Self-hosted password manager   |      Yes      |
| Linkding    | Self-hosted bookmark manager   |      Yes      |
| Mealie      | Recipe manager and meal planner |     Yes      |
| Investments | My own investment tracking app |      No       |
| Firefly III | Personal finance management    |      No       |

---

## 📂 Repository Structure

```text
.
├── apps
│   ├── base              # shared manifests: authentik, cloudflare-tunnel, linkding
│   ├── components        # reusable network policies (baseline, cnpg)
│   ├── production        # one folder per app, plus monitoring routes
│   └── stage             # empty, kept for a future staging cluster
├── clusters
│   ├── production        # Flux entrypoints: apps.yaml, infrastructure.yaml, flux-system
│   └── stage
├── infrastructure
│   ├── crds/gateway-api
│   ├── controllers
│   │   ├── base          # cert-manager, cnpg, external-dns, metrics-server, nfs-client, traefik
│   │   └── addons        # longhorn, monitoring, local-path-provisioner
│   ├── configs/base      # cert-manager, cilium-gateway, traefik
│   ├── production        # controller and config overlays
│   ├── stage
│   └── secrets           # SOPS-encrypted, per environment
├── docs                  # architecture diagrams and runbooks
├── scripts               # manifest validation used by CI
└── Templates             # HTTPRoute and IngressRoute starting points
```

Flux applies these in order: CRDs and secrets, then controllers, then configs, then apps.

---

## 📚 Documentation

Architecture diagrams are in [`docs/architecture/`](docs/architecture/).

* [Restore the Linkding database](docs/restore-linkding-database.md)
* [Troubleshooting commands](docs/troubleshooting.md)
* [Vaultwarden database recovery](apps/production/vaultwarden/README.md)
