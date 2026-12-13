- [ ] Rotate Secrets.
- [ ] Database passwords: replace the ESO/Reloader rotation with CNPG `DatabaseRole.password` once 1.31 ships; use dedicated roles, not the bootstrap owner.
- [ ] CNPG major PostgreSQL upgrades (e.g. `immich-db` 18→19 once vchord ships a PG 19 build): exempt `/controller/old/` in Tetragon's `tripwire-exec` (`fleet/addons/tetragon/manifests/tracing-policies.yaml`) before running `pg_upgrade`, which copies old PostgreSQL binaries into that emptyDir.
- [ ] Alerting: verify skinke.net in Resend (its DKIM, MX and SPF records at 1984 Hosting) so critical alerts actually mail; until then Alerta is the only channel.
- [ ] k3s 1.37: https://github.com/leierx/homelab/issues/270, plan in docs/k3s-1.37-upgrade.md (waits on Cilium 1.21, cert-manager 1.22, CloudNativePG 1.31).
- [ ] Images: get images onto the node without a registry at boot (e.g. k3s airgap images after a k3s bump), and decide which to keep and which to prune.
- [ ] Backups: manual restore drill of one volume plus a short runbook in docs/.
- [ ] Paperless-ngx AI: try its optional AI features (suggestions, document chat) with a small local model; slow is fine, heavy is not.
- [ ] OpenBao: switch to the distroless image once the chart can run it without a shell (openbao/openbao-helm#205, #248). `just bao` and the break-glass steps in docs/README.md run `sh` in the pod; move them to a port-forward and a local `bao`.

## Upstream

Suggest these upstream; file nothing automatically.

- [ ] Tetragon: `matchWorkloads` can't load in the `imaHash` variant of the `bprm_check_security` program (`populating map failed as map 'workloads_map' was not found`, `bpf_generic_lsm_ima_bprm_v61.o`, 1.8.0), so `tripwire-exec-paperless` is a whole copy of `tripwire-exec` instead of one scoped selector.
- [ ] Grafana chart: `templates/clusterrole.yaml` grants `configmaps` and `secrets` whenever any sidecar is enabled, regardless of `sidecar.*.resource`; we ship our own `grafana-dashboards` ClusterRole through `rbac.useExistingClusterRole` instead.
- [ ] nixpkgs `system.autoUpgrade`: `allowReboot` only compares the booted kernel, initrd and modules, not `kernel-params`, so a parameter-only change (e.g. `ima_hash=sha256`) waits for the next kernel bump or a manual reboot.
- [ ] Immich: v3.4.2 (`immich-app/immich#33450`) defaults telemetry `host` to `'::'`, which makes `@opentelemetry/exporter-prometheus` build an unbracketed `http://:::8081/` base URL and return `400 Bad Request` on every `/metrics` scrape; we pin `IMMICH_HOST: "0.0.0.0"` in `fleet/addons/immich/values.yaml`.
- [ ] Immich chart (`immich-charts`): `values.schema.json` uses a remote `$ref` (`raw.githubusercontent.com`), which Helm 4.3.3+ rejects; we set `skipSchemaValidation: true` in `fleet/addons/immich/addon.yaml`.
- [ ] Tetragon: `fieldFilters` only filters inside the `event` oneof and cannot exclude top-level `GetEventsResponse.node_labels` (`pkg/fieldfilters/fields.go`, 1.8.0), so we strip `node_labels` in `alloy-logs` (`fleet/addons/alloy-logs/manifests/config.yaml`).
