# kubeconfig context loft01: Keycloak login (kubectl oidc-login), API through `ssh -fN loft01`
kubeconfig:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p ~/.kube
    new=$(mktemp ~/.kube/loft01.XXXXXX)
    merged=$(mktemp ~/.kube/config.XXXXXX)
    ca=$(mktemp)
    trap 'rm -f "$new" "$merged" "$ca"' EXIT
    # loft01's kubectl wrapper goes through doas, which needs a tty for its password prompt
    remote=$(ssh -o ClearAllForwardings=yes loft01 mktemp)
    ssh -t -o ClearAllForwardings=yes loft01 "kubectl config view --raw \
      -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' > $remote"
    ssh -o ClearAllForwardings=yes loft01 "cat $remote; rm -f $remote" | base64 -d > "$ca"
    export KUBECONFIG="$new"
    kubectl config set-cluster loft01 --server=https://127.0.0.1:6443 --certificate-authority="$ca" --embed-certs > /dev/null
    kubectl config set-credentials loft01 --exec-api-version=client.authentication.k8s.io/v1 \
      --exec-interactive-mode=IfAvailable --exec-command=kubectl --exec-arg=oidc-login --exec-arg=get-token \
      --exec-arg=--oidc-issuer-url=https://auth.skinke.net/realms/homelab \
      --exec-arg=--oidc-client-id=kubernetes \
      --exec-arg=--oidc-extra-scope=profile --exec-arg=--oidc-extra-scope=email > /dev/null
    kubectl config set-context loft01 --cluster=loft01 --user=loft01 > /dev/null
    unset KUBECONFIG
    current=$(kubectl config current-context --kubeconfig ~/.kube/config 2>/dev/null || true)
    # the first file wins on name clashes, so the fresh loft01 entries replace stale ones
    KUBECONFIG="$new:$HOME/.kube/config" kubectl config view --flatten > "$merged"
    [ -z "$current" ] || kubectl config use-context "$current" --kubeconfig "$merged" > /dev/null
    mv "$merged" ~/.kube/config

# bao CLI as OpenBao admin via a short-lived openbao-admin token, e.g. `just bao kv get kv/homelab/monitoring/grafana`
[positional-arguments]
bao *args:
    #!/usr/bin/env bash
    set -euo pipefail
    jwt=$(kubectl -n openbao create token openbao-admin --audience openbao --duration=10m)
    kubectl -n openbao exec -i openbao-0 -c openbao -- sh -c \
      'set -e; BAO_TOKEN=$(bao write -field=token auth/kubernetes/login role=admin jwt="$0"); export BAO_TOKEN; exec bao "$@"' \
      "$jwt" "$@"

# break-glass root token from the recovery key shares; needs disable_unauthed_generate_root_endpoints = false on the API listener
bao-root:
    #!/usr/bin/env bash
    set -euo pipefail
    x() { kubectl -n openbao exec -i openbao-0 -c openbao -- bao "$@"; }
    attempt=$(x write -format=json -f sys/generate-root/attempt </dev/null)
    nonce=$(jq -r .data.nonce <<<"$attempt") otp=$(jq -r .data.otp <<<"$attempt")
    for ((i = 1; i <= $(jq -r .data.required <<<"$attempt"); i++)); do
      read -rsp "Recovery key share $i: " share; echo >&2
      enc=$(printf %s "$share" | x write -field=encoded_token sys/generate-root/update nonce="$nonce" key=-)
    done
    # `bao operator generate-root -decode` needs a token, so undo the OTP's XOR here
    while (( ${#enc} % 4 )); do enc+="="; done
    mapfile -t e < <(base64 -d <<<"$enc" | od -An -v -tu1 | xargs -n1)
    for ((i = 0; i < ${#e[@]}; i++)); do printf "\\$(printf %03o $(( e[i] ^ $(printf %d "'${otp:i:1}") )))"; done; echo

# create an Alertmanager silence via services/proxy, e.g. `just silence 30m "reason" alertname=KeycloakAdminEvent`
[positional-arguments]
silence duration comment +matchers:
    #!/usr/bin/env bash
    set -euo pipefail
    duration=$1 comment=$2; shift 2
    [ -n "$comment" ] || { echo "comment must not be empty" >&2; exit 1; }
    if [[ $duration =~ ^([0-9]+)([smh])$ ]] && (( BASH_REMATCH[1] > 0 )); then
      n=${BASH_REMATCH[1]}
      case ${BASH_REMATCH[2]} in
        s) secs=$n ;;
        m) secs=$((n * 60)) ;;
        h) secs=$((n * 3600)) ;;
      esac
    else
      echo "duration must be <N>s, <N>m, or <N>h (e.g. 30m, 1h)" >&2
      exit 1
    fi
    now=$(date -u +%s)
    starts=$(date -u -d "@$now" +%Y-%m-%dT%H:%M:%SZ)
    ends=$(date -u -d "@$((now + secs))" +%Y-%m-%dT%H:%M:%SZ)
    payload=$(jq -cn \
      --arg startsAt "$starts" \
      --arg endsAt "$ends" \
      --arg createdBy "${SILENCE_BY:-agent}" \
      --arg comment "$comment" \
      '{
        matchers: ($ARGS.positional | map(
          if test("^[a-zA-Z_][a-zA-Z0-9_]*(=~|!~|!=|=).+$") then
            capture("^(?<name>[a-zA-Z_][a-zA-Z0-9_]*)(?<op>=~|!~|!=|=)(?<value>.+)$")
            | {name, value, isEqual: (.op == "=" or .op == "=~"), isRegex: (.op == "=~" or .op == "!~")}
          else
            error("invalid matcher (expected name[=|!=|=~|!~]value): \(.)")
          end
        )),
        startsAt: $startsAt,
        endsAt: $endsAt,
        createdBy: $createdBy,
        comment: $comment
      }' --args "$@")
    # kubectl create --raw hardcodes application/octet-stream, which Alertmanager v2 rejects with 415
    log=$(mktemp)
    kubectl proxy --port=0 >"$log" 2>&1 &
    pid=$!
    trap 'kill "$pid" 2>/dev/null || true; rm -f "$log"' EXIT
    port=
    for _ in $(seq 1 50); do
      port=$(sed -n 's/.*127\.0\.0\.1:\([0-9]*\).*/\1/p' "$log" | head -n1)
      [ -n "$port" ] && break
      sleep 0.1
    done
    [ -n "$port" ] || { cat "$log" >&2; exit 1; }
    curl -fsS -H 'Content-Type: application/json' -d "$payload" \
      "http://127.0.0.1:$port/api/v1/namespaces/monitoring/services/alertmanager:9093/proxy/api/v2/silences" \
      | jq -r .silenceID

# expire an Alertmanager silence by ID
[positional-arguments]
unsilence id:
    @kubectl delete --raw "/api/v1/namespaces/monitoring/services/alertmanager:9093/proxy/api/v2/silence/$1"

# list active Alertmanager silences
silences:
    @kubectl get --raw "/api/v1/namespaces/monitoring/services/alertmanager:9093/proxy/api/v2/silences" \
      | jq -r '.[] | select(.status.state == "active") | "\(.id)\t\(.endsAt)\t\(.createdBy)\t\(.matchers | map("\(.name)\(if .isEqual then (if .isRegex then "=~" else "=" end) else (if .isRegex then "!~" else "!=" end) end)\(.value)") | join(","))\t\(.comment)"'
