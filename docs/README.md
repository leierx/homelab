# Operating the homelab

Operating guide for `loft01` and its GitOps platform. For the `/fleet` GitOps
controller design, addon format, dependency waves, and multi-source
composition, see [fleet/README.md](../fleet/README.md). For metrics, logs
and alerts, see [monitoring.md](monitoring.md).

## Overview

`loft01` is a single-node NixOS + k3s cluster and
the **production** cluster: it holds real data (Immich photo library, OpenCloud
files, Paperless documents, OpenBao secrets). `nixos/backup.nix` backs up the k3s state and every
PVC except disposable ones (`tank/ephemeral`) to rsync.net nightly with restic,
but restoring is manual and loses up to a day. Treat deleting PVCs or stateful
CRs as data loss; they carry
`argocd.argoproj.io/sync-options: Delete=false,Prune=false` for that reason.

Git (`main`) is the single source of truth:

- `nixos/` defines the host OS, disk layout (`disko`), k3s, and host-level
  secrets (`nixos/secrets.nix`, from the host-only `/var/lib/secrets.yaml`).
- `fleet/` is the GitOps fleet controller. `loft01` runs its own Argo CD,
  bootstrapped in 3 manual steps (the `admission` policies and `cilium`,
  `argocd`, and the in-cluster Secret plus root `ApplicationSet`), after which
  Argo CD deploys and updates all enabled addons in dependency wave order.

To trigger an immediate git refresh without waiting for Argo CD's 3-minute poll:

```sh
kubectl -n argocd annotate app fleet-loft01 argocd.argoproj.io/refresh=normal --overwrite
kubectl -n argocd annotate app loft01-<addon> argocd.argoproj.io/refresh=normal --overwrite
```

## Secrets (OpenBao & External Secrets)

- **OpenBao** runs in `openbao`, stores its data in the CloudNativePG cluster
  `openbao-db`, and auto-unseals using the static key in
  `Secret/openbao-seal-key` (provisioned by `nixos/k3s.nix` through k3s's
  auto-deploy manifests, from the host-only `/var/lib/secrets.yaml`).
- On first startup against empty storage, OpenBao initializes the `kv` v2
  mount, Kubernetes auth, the `openbao-client` and `openbao-client-push` roles
  and policies, and the `admin` role from `fleet/addons/openbao/values.yaml`.
  Those blocks never run again, so a later policy change also needs a one-off
  `just bao` write on the running OpenBao.
- **External Secrets Operator** provides `ClusterSecretStore/openbao` (read)
  and `ClusterSecretStore/openbao-push` (write). Both log in as the
  `openbao-client` ServiceAccount of the ExternalSecret's or PushSecret's own
  namespace, so a namespace needs that ServiceAccount, and it sees only its own
  `kv/homelab/<namespace>/**` plus what another namespace shares with it under
  `kv/homelab/<writer>/for/<namespace>/**` (e.g. Keycloak's OIDC client secrets
  at `kv/homelab/keycloak/for/<namespace>/<client>`); it writes only its own
  subtree. Paths are `kv/homelab/<namespace>/<name>`.
- Random application secrets (OIDC client secrets, Grafana admin password, initial
  Keycloak credentials) are generated once via ESO `Password` generators and
  pushed with `PushSecret` (`updatePolicy: IfNotExists`).
- **CNPG application passwords** (`<cluster>-app`) are rewritten every 30 days by
  an ESO `Password` generator. The `cnpg.io/reload` label makes CNPG apply the
  new password, and Reloader rolls the workload that consumes it. OpenBao's own
  database password uses the same pattern from the scoped
  `clusters/loft01/openbao-db-rotation` addon.
- **Alertmanager SMTP password** (`smtp_password`, e.g. a Resend API key for
  `smtp.resend.com:587`) is set by hand:

  ```sh
  printf %s "$SMTP_PASSWORD" | just bao kv put kv/homelab/monitoring/alertmanager smtp_password=-
  ```

- **Renovate GitHub App credentials** (`app_id`, `installation_id`,
  `private_key`) are set by hand:

  ```sh
  printf %s "$APP_ID" | just bao kv put kv/homelab/renovate/renovate app_id=-
  printf %s "$INSTALLATION_ID" | just bao kv patch kv/homelab/renovate/renovate installation_id=-
  just bao kv patch kv/homelab/renovate/renovate private_key=- < path/to/private-key.pem
  ```

- Use `just bao <args>` to run the `bao` CLI as admin via a short-lived
  `openbao-admin` token.
- **Recovery keys:** self-initialization creates none, and they are the only
  way in when Kubernetes auth fails (Break-Glass). Generate them once per
  cluster and keep the 3 shares offline, apart from each other (any 2 recover):

  ```sh
  just bao write -format=json sys/rotate/recovery/init secret_shares=3 secret_threshold=2
  ```

- **Seal key:** the nightly backup holds OpenBao's storage and, in the k3s
  state, `Secret/openbao-seal-key` with the k3s key that decrypts it, so
  off-site the restic password alone protects OpenBao's data. To rotate the key:
  1. In `/var/lib/secrets.yaml`, copy `openbao/seal_key` to
     `openbao/seal_key_previous` and give `openbao/seal_key` a new value in the
     same format. Add `previous: ${config.secrets.placeholder."openbao/seal_key_previous"}`
     to the Secret in `nixos/k3s.nix` and the new secret to
     `secrets.secrets`, then rebuild.
  2. In `fleet/addons/openbao/values.yaml`, set the old `current_key_id` as
     `previous_key_id` with `previous_key = "file:///openbao/seal/previous"`,
     and a new `current_key_id` (today's date). OpenBao restarts and rewraps
     its keys with the new one.
  3. Once it is unsealed, remove the `previous` key from both places. Keep the
     old key until the last backup made with it has expired.

### Private app-of-apps repo

Addons that should not be public live in `leierx/homelab-private`, rendered by
`Application/loft01-private`. Its Applications live in `fleet/apps`; only its
repository credential belongs in this repository.

Argo CD's repository credential is the host-only `argocd/private_repo_pat`
string in `/var/lib/secrets.yaml` (a fine-grained PAT with `Contents: Read`).
`nixos/k3s.nix` templates it into the repository `Secret` at
`/var/lib/rancher/k3s/server/manifests/argocd-private-repo.yaml`; k3s applies
it and picks up a rotation within 15 s. Private `wg` Gateway hostnames go in
`network/extra_hosts` in `/var/lib/secrets.yaml`, which `nixos/network.nix`
appends to `/etc/hosts`.

## Access & Identity

- **Keycloak** (`https://auth.skinke.net`, realm `homelab`) is the SSO provider.
  The realm is reconciled from `tofu/keycloak/` on every sync (a PostSync
  `Job`) and hourly (`CronJob/keycloak-realm`), which reverts changes
  made by hand.
- **Groups:** one per app and role, named after the app's own roles
  (`immich-admin`, `immich-user`, `opencloud-user-light`, ...; the list is
  `app_groups` in `tofu/keycloak/groups.tf`). Each grants its app's
  `<app>-access` realm role, which the browser flow requires for that app's
  clients, so a user reaches only the apps they have a group in, and a client
  role on the app's client, so its tokens carry that app's groups only (in
  `groups`, or Immich's `immich_role` and OpenCloud's `opencloud_role`). Envoy's login
  (client `edge`) lets in members of the apps behind it. To give someone an app,
  add the group to their entry in `TF_VAR_extra_users` (see Users below) or to
  `keycloak_user_groups.leier` in `tofu/keycloak/users.tf`. Every login requires
  WebAuthn/passkey or TOTP.
- **Public endpoints:** `auth.skinke.net` serves only what a login needs, for
  every realm except master
  (`fleet/clusters/loft01/keycloak/manifests/listener.yaml`). The master realm
  and the account console are closed, so manage
  your own credentials with an application-initiated action: open
  `https://auth.skinke.net/realms/homelab/protocol/openid-connect/auth?client_id=edge&response_type=code&scope=openid&redirect_uri=https://metrics.skinke.net/_envoy/callback&kc_action=<action>`
  with `UPDATE_PASSWORD`, `webauthn-register`, `CONFIGURE_TOTP`, or
  `delete_credential:<id>` (the ID is under the user's Credentials in the admin
  console); use an app client the user has access to (e.g. `client_id=immich`
  and `redirect_uri=https://immich.skinke.net/auth/login` for an Immich-only
  user). The action is saved before the final redirect.
- **Gateways:**
  - `edge` (public via NodePort 30080/30443): Keycloak login endpoints, Immich
    (`immich.skinke.net`), Miniflux (`rss.skinke.net`), OpenCloud
    (`opencloud.skinke.net`), Grafana (`metrics.skinke.net`), and Jellyfin
    (`jellyfin.skinke.net`, from the private repo).
  - `wg` (WireGuard `10.0.0.1` only): Alerta (`alerta.skinke.net`), Argo CD
    (`argocd.skinke.net`), Paperless-ngx
    (`paperless.skinke.net`), and the Keycloak
    admin console (`https://keycloak.skinke.net/admin/homelab/console/`).
    `auth.skinke.net` stays public for WireGuard peers too, so an app's page and
    Keycloak are never split between a public and a private address (browsers ask
    for a Local Network Access permission when they are).
  - Both `edge` and `wg` attach `SecurityPolicy/oidc` and
    `ClientTrafficPolicy/default` at the `Gateway` level, so every HTTPS route
    (other than Keycloak, Immich, OpenCloud, Alerta, and routes with their own
    `SecurityPolicy`, such as Jellyfin's) is gated by Envoy's OIDC login (`/_envoy/callback`)
    and receives standard security headers automatically. New web apps only need
    their `Certificate`, `ListenerSet`, `HTTPRoute`, and `https://<host>/_envoy/callback`
    in `keycloak_openid_client.edge.valid_redirect_uris` (`tofu/keycloak/clients.tf`).
  - Private apps attach their own `SecurityPolicy` against a Keycloak client;
    their hostnames reach tofu as `private_wg_hosts` through a
    `keycloak-tofu-vars` ConfigMap the private repo ships, so they never appear
    here.
  - `edge` drops clients listed in Spamhaus DROP and EmergingThreats:
    `edge-blocklist.timer` (`nixos/k3s.nix`) refreshes them every 6 h into
    `CiliumClusterwideNetworkPolicy/edge-blocklist` through k3s's auto-deploy
    manifests. A failed refresh keeps the last list and trips `SystemdUnitFailed`.
    Cilium's NodePort program runs before netfilter, so nftables on the host
    can't block edge traffic.
- **First login after a fresh cluster build:**
  1. Fetch `leier`'s initial password:
     `just bao kv get -field=leier_password kv/homelab/keycloak/keycloak`
  2. Sign in to any app (e.g. `https://metrics.skinke.net`); Keycloak makes you
     set a permanent password and register a passkey.
  3. Refresh workstation kubeconfig: `just kubeconfig`.

### Users

`leier` is defined in `tofu/keycloak/users.tf`. Non-owner users live in
`leierx/homelab-private` (`fleet/manifests/keycloak.yaml`) so personal details
stay out of the public repository: `ConfigMap/keycloak-tofu-vars` passes
`TF_VAR_extra_users`, and `ExternalSecret/keycloak-tofu-vars` passes
`TF_VAR_extra_user_passwords` from OpenBao `kv/homelab/keycloak/users` into
`tofu/keycloak` as write-only values (never stored in OpenTofu state).

**Add a user:**

1. In `homelab-private/fleet/manifests/keycloak.yaml`, add the user to
   `TF_VAR_extra_users` in `ConfigMap/keycloak-tofu-vars` (`first_name`,
   `last_name`, `email`, `groups` from `app_groups` in
   `tofu/keycloak/groups.tf`, e.g. `["immich-user"]`, and `immich_quota_gib`
   for Immich users — `-1` unlimited, omitted defaults to `0` GiB), and add a
   `PushSecret/user-<username>` using `Password/user-password` (`IfNotExists`)
   targeting `homelab/keycloak/users` property `<username>`.
2. Push to `homelab-private`, wait for Argo CD to sync `PushSecret` and
   `ExternalSecret/keycloak-tofu-vars`, then reconcile Keycloak without waiting
   for the hourly CronJob:
   ```sh
   kubectl -n keycloak create job --from=cronjob/keycloak-realm keycloak-realm-now
   ```
3. Read the one-time password and send them the app URL, username and password
   out-of-band:
   ```sh
   just bao kv get -field=<username> kv/homelab/keycloak/users
   ```
4. On first login (e.g. `https://immich.skinke.net`, web or mobile app),
   Keycloak forces a permanent password (≥16 chars) and WebAuthn/passkey
   registration, and the app creates their account from OIDC claims (Immich
   syncs `immich_quota_gib` on registration and every subsequent login).

**Change access:** edit `groups` in `TF_VAR_extra_users`, push, and run the
reconcile Job (or wait for the hourly CronJob).

**Reset a password:** write a new temporary password in OpenBao
(`just bao kv patch kv/homelab/keycloak/users <username>=...`), force-sync
`ExternalSecret/keycloak-tofu-vars`, bump `initial_password_version` on the
user in `TF_VAR_extra_users`, and reconcile.

**Disable or remove a user:** set `"enabled": false` in `TF_VAR_extra_users` to
lock them out while keeping app data, or drop their entry and `PushSecret` and
remove their key from OpenBao and any in-app account data.

## Backup & Restore

Each PVC is a dataset `tank/<pv>`, or `tank/ephemeral/<pv>` if disposable.
zrepl keeps local snapshots (24 hourly, 14 daily, 3 monthly);
`offsite-backup.service` copies a snapshot of every volume plus the k3s state
to rsync.net nightly at 04:30 (restic: 7 daily, 4 weekly, 6 monthly).
Disposable volumes (Mimir, Loki, Alertmanager, the Renovate cache, Immich's
model cache and the private apps' volumes) live under `tank/ephemeral`, from
the `zfs-ephemeral` StorageClasses: zrepl skips them and the off-site backup
drops their snapshot at once, so deleting their data frees space at once. Example: Immich
originals live in claim `immich/library` under `library/`. Run everything as
root on `loft01` (`doas -s`).

**From a local snapshot** (last 3 months, instant):

```sh
pv=$(kubectl -n immich get pvc library -o jsonpath='{.spec.volumeName}')
zfs list -t snapshot -o name,creation tank/$pv
mkdir -p /mnt/snap && mount -t zfs -o ro tank/$pv@<snapshot> /mnt/snap
cp -a /mnt/snap/library/<path> /var/tmp/restore/
umount /mnt/snap
```

**From rsync.net** (older, or if the pool is gone):

```sh
nix shell nixpkgs#restic
target=$(cat /run/secrets/restic/host)
export RESTIC_REPOSITORY="sftp:$target:homelab-restic" RESTIC_PASSWORD_COMMAND="cat /run/secrets/restic/password"
r() { restic -o "sftp.command=ssh -i /run/secrets/restic/ssh_key -o HostKeyAlias=rsync.net $target -s sftp" "$@"; }
r snapshots
r find 'IMG_1234*'                     # locate a file across snapshots
r restore latest:/run/offsite-backup/volumes/immich/library/library --target /var/tmp/restore
```

Other volumes are under `/run/offsite-backup/volumes/<namespace>/<claim>`,
the k3s state under `/run/offsite-backup/k3s`. Add `--include <path>` to
restore part of a volume, and `--sparse` for dodde's `disk.img`. Postgres
volumes are crash-consistent and recover like after a power cut.

Copy the result to a workstation and clean up:

```sh
chown -R leier /var/tmp/restore                        # on loft01
rsync -a --info=progress2 loft01:/var/tmp/restore/ ~/restore/   # on the workstation
rm -rf /var/tmp/restore                                # on loft01
```

## Break-Glass

- **Host & Kubernetes admin:** `ssh loft01` over WireGuard; `/etc/rancher/k3s/k3s.yaml`
  has `system:masters` access.
- **Argo CD CLI without SSO:**
  ```sh
  kubectl config set-context --current --namespace=argocd
  argocd login --core
  ```
- **Keycloak admin CLI (`kcadm.sh`):** with a temporary master-realm admin, so
  its use alerts (`KeycloakMasterRealmLogin`, `KeycloakAdminEvent`); delete it
  when done. The master admin console can't sign in (its login goes to
  `auth.skinke.net/realms/master`, which the Gateway denies), so use `kcadm.sh`.
  ```sh
  kubectl -n keycloak exec -it keycloak-0 -- bash
  /opt/keycloak/bin/kc.sh bootstrap-admin user --username break-glass --http-management-port 9001
  kcadm() { /opt/keycloak/bin/kcadm.sh "$@" --config /tmp/kcadm.config; }
  kcadm config credentials --server http://localhost:8080 --realm master --user break-glass
  # ...
  kcadm delete users/$(kcadm get users -r master -q exact=true -q username=break-glass --fields id --format csv --noquotes) -r master
  ```
- **OpenBao root token,** when `just bao` fails (e.g. Kubernetes auth is
  broken): add `disable_unauthed_generate_root_endpoints = false` to the
  `[::]:8200` listener in `fleet/addons/openbao/values.yaml` and push. Then
  `just bao-root` asks for 2 recovery key shares and prints a root token
  (`OpenBaoRootToken` alerts). Use it in the pod, revoke it, and revert the
  listener change:
  ```sh
  kubectl -n openbao exec -it openbao-0 -c openbao -- sh
  read -rs BAO_TOKEN && export BAO_TOKEN
  # ...
  bao token revoke -self
  ```
- **Paperless-ngx:** `manage.py` in the pod needs no login. For the API as
  `admin`, enable it (the next restart disables it again) and use the password
  from `just bao kv get -field=admin_password kv/homelab/paperless/paperless`:
  ```sh
  kubectl -n paperless exec -it paperless-0 -c paperless -- python3 manage.py shell \
    -c "from django.contrib.auth.models import User; User.objects.filter(username='admin').update(is_active=True)"
  ```
- **Tetragon policies outliving the agent:** with `keep-sensors-on-exit`, an
  enforcing policy stays pinned in BPF after the agent stops, the addon
  included. With the agent gone, `rm -rf /sys/fs/bpf/tetragon*` as root on
  `loft01` (or a reboot) unloads it.
