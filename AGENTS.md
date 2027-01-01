# AGENTS.md

Instructions for coding agents working in this repository. Follow
[DESIGN_PRINCIPLES.md](DESIGN_PRINCIPLES.md), and keep this file concise.
[TODO.md](TODO.md) is human-owned: add to it only when asked to.

## Repository Overview

- `fleet/` — GitOps fleet controller rendered by Argo CD with Helm (no scripts
  or CI in the rendering path). Read `fleet/README.md` before modifying
  anything in `fleet/`.
- `packages/` — First-party packages and images built with Nix via `flake.nix`
  (`capi-argo-bridge`, `tessdata`).
- `nixos/` — Declarative NixOS configuration for `loft01` (disko, k3s, host
  secrets, WireGuard, zrepl local snapshots, restic off-site backup).
- `.github/workflows/` — CI: Argo CD diff preview and Nix checks on PRs,
  `capi-argo-bridge` and `tessdata` image builds, and Renovate config validation.
- `renovate.json5` and `renovate/` — Renovate presets (charts, images,
  `flake.lock`, Go modules in `packages/`).
- `justfile` — Workstation helpers (`kubeconfig`, `bao`, `bao-root`, `silence`,
  `unsilence`, `silences`).
- `docs/` — Operational runbook (`docs/README.md`), monitoring stack
  (`docs/monitoring.md`), and incident write-ups (`docs/postmortem/` — read
  before changing what they cover).

`loft01` is production: it holds real data (Immich photo library, OpenCloud
files, Paperless documents, OpenBao secrets). `nixos/backup.nix` backs up k3s
state and every non-ephemeral PVC (`tank/`, excluding `tank/ephemeral`) to
rsync.net nightly with restic, but restores are manual and lose up to a day.
Do not tear it down, and delete nothing stateful without explicit instruction.

Known and accepted (do not report as findings): no out-of-cluster dead man's
switch yet (owner tracks it), wildcard public DNS (`*.skinke.net`), and the
USB installer copying `secrets.yaml` into the build machine's Nix store and
onto the ISO (`nixos/installer.nix`).

## Private Repository

`leierx/homelab-private` (checked out at `../homelab-private`) holds the
Keycloak realm OpenTofu config (`tofu/keycloak/`, `keycloak-realm`) and the
apps behind the `private` scoped addon. Every task (reviews, audits, changes)
covers both repos; when a change here affects it (Gateways, network policies,
Keycloak, OpenBao paths, Renovate, conventions), update it in the same task
and commit in each repo separately. If the checkout is missing, say so instead
of skipping it.

This repository is public. Never name or describe the private apps here
(names, hostnames, namespaces, images, OpenBao paths, commit messages, PRs);
call them "private apps". Jellyfin is the exception: it is public.

## Verification

Before committing changes to `fleet/`, verify the fleet chart renders:

```sh
helm template fleet fleet --set argo=loft01,cluster=loft01 \
  --set server=https://kubernetes.default.svc \
  --set repoURL=https://github.com/leierx/homelab.git,targetRevision=main > /dev/null
```

For local chart addons (`fleet/addons/<name>/Chart.yaml`), also render the
chart directly (run `helm dependency build` first if `Chart.yaml` has
`dependencies`):

```sh
helm template <name> fleet/addons/<name> -n <namespace> \
  -f fleet/addons/<name>/values.yaml \
  -f fleet/clusters/loft01/<name>/values.yaml > /dev/null
```

For `nixos/` or `packages/`, verify formatting and build (matching CI):

```sh
nix fmt -- --ci
nix flake check
nix build --no-link .#nixosConfigurations.loft01.config.system.build.toplevel
```

## Silencing Alerts During Agent Work

Check active alerts and silence expected alerts in Alertmanager **before**
running any live operation that will fire or resolve them (cluster maintenance,
pod restarts, `nixos-rebuild switch`, reboots, Keycloak realm changes,
`just bao`, `kubectl exec`/`port-forward`, break-glass, or fixing workloads
with already-firing alerts), so routine agent work does not fire alert or
`[RESOLVED]` emails or clutter active Alertmanager groups. Use `just` over the
Kubernetes API proxy (`services/proxy`, which does not itself trigger
`PodEnteredByPerson`):

```sh
# Check currently firing alerts first (silence them too before fixing if they would mail [RESOLVED])
kubectl get --raw /api/v1/namespaces/monitoring/services/alertmanager:9093/proxy/api/v2/alerts | jq '.[].labels.alertname'

# Create a narrowly scoped, time-bounded silence (prints silence ID)
id=$(just silence 30m "reason for change" alertname=KeycloakAdminEvent)

# List active silences
just silences

# Expire early once work is done and alerts have cleared
just unsilence "$id"
```

Rules for agent silences:

- **Never skip before live fixes:** Even when fixing an already-firing critical
  alert (e.g. restarting a stuck pod), silence those active `alertname`s first
  so recovery does not send a burst of `[RESOLVED]` emails.

- **Scope narrowly:** Always match specific `alertname` (exact or regex like
  `alertname=~"PodEnteredByPerson|OpenBaoAdminLogin"`), and add `namespace` or
  `instance` whenever the change targets one workload. Never create blanket
  silences (`severity=~".*"`, `alertname=~".*"`).
- **Keep durations short:** Set the shortest realistic window (typically
  `15m`–`60m`), never multi-day.
- **State why:** Pass a concise comment naming the task/PR; `createdBy` defaults
  to `agent`.
- **Clean up properly:** Expire the silence with `just unsilence <id>` once the
  affected workload is healthy and no longer firing. For `kind: event` rules
  (e.g. `KeycloakAdminEvent`, `PodEnteredByPerson`, `OpenBaoAdminLogin`,
  `AdminKubeconfigUsed`), either let a short silence expire naturally or wait
  past the rule's `5m` lookback window before deleting it, otherwise
  Alertmanager will fire immediately on expiry.
- **Know what silences do:** Alertmanager silences suppress emails and active
  Alertmanager notifications; Mimir's `ALERTS` series (Grafana Alert History)
  still records the firing event for auditability.

## Conventions & Guardrails

- **Pure GitOps rendering:** Everything in `fleet/` must render purely via
  Argo CD's Helm and Kustomize/directory sources (never Kustomize's Helm
  inflation generator, scripts, or CI). Enable addons only in `cluster.yaml`
  and put per-cluster overrides in `clusters/<cluster>/<addon>/`.
- **Dependencies:** Declare real cross-addon ordering with `dependencies: []`
  in `addon.yaml` rather than relying on wave numbers. `_helpers.tpl` computes
  sync waves and marks leaf addons `fleet.io/non-blocking`, so later waves only
  wait on declared dependencies.
- **Network policies:** Each addon owns its pods' `CiliumNetworkPolicy` in
  `manifests/network-policy.yaml` (or `templates/` for local charts). Open
  flows on both ends, and open each probe port to `fromEntities: [host]`. Under
  default-deny, policies must land no later than their pods: give hook Jobs'
  policies `argocd.argoproj.io/hook: PreSync` in an earlier `sync-wave`, and
  early-wave resources' policies the same wave (e.g. CNPG `Cluster` and its
  `postgres` policy in wave `-1`). Pin known internet destinations with
  `toFQDNs` plus kube-dns `rules.dns`; keep `0.0.0.0/0` only for workloads
  reaching arbitrary hosts (feeds, Renovate, VMs).
- **Pod security:** Set `pod-security.kubernetes.io/{enforce,warn,audit}` under
  `managedNamespaceMetadata.labels` in `addon.yaml`; addons sharing a namespace
  must match (if upstream ships the `Namespace`, label it in manifests instead;
  the `private` addon deploys only Applications into `argocd` and its apps set
  their own levels).
- **Stateful vs disposable data:** Keep
  `argocd.argoproj.io/sync-options: Delete=false,Prune=false` on PVCs, CNPG
  `Cluster`/`Database` CRs, and persistent namespaces. Put disposable volumes
  (metrics, logs, caches, private apps' data) on `zfs-ephemeral` (or another
  StorageClass using `poolname: tank/ephemeral`) so zrepl and restic skip them;
  never list claim names in `nixos/backup.nix`.
- **Secrets:** Never commit plaintext or encrypted Kubernetes Secrets. Use
  `ExternalSecret`/`PushSecret` against `openbao`/`openbao-push`
  (`kv/homelab/<namespace>/<name>`, requiring an `openbao-client`
  ServiceAccount; cross-namespace shares go to
  `kv/homelab/<writer>/for/<reader>/`). Host-only bootstrap secrets (e.g.
  `openbao/seal_key`, `argocd/private_repo_pat`, restic/WireGuard keys) live in
  `/var/lib/secrets.yaml` (`nixos/secrets.nix`).
- **Renovate:** Non-major automerge and `timestamp-optional` soaking (GHCR/Quay
  omit timestamps) are intentional. Review gates live in `renovate/review.json5`
  (plus `renovate/go.json5` and `renovate/nix.json5`). Drop temporary
  `allowedVersions` holds in `renovate/holds.json5` once upstream ships the fix.
- **Alert rules:** Every `PrometheusRule` alert sets `labels.severity`
  (`informational` | `warning` | `critical`), `labels.instance`, a short static
  `labels.summary` (no `{{ $value }}`, for Mimir's `ALERTS` series / Alert
  History), `labels.kind: event` on pulse/windowed rules, and
  `annotations.summary` for detailed email/Alertmanager text.
- **Commits:** Conventional Commits with DCO sign-off (`git commit -s`). Never
  credit Claude or any AI tool (no `Co-Authored-By` or "Generated with" lines in
  commits or PRs).
