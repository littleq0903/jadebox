#!/usr/bin/env bash
# Runs inside the instabox box. Idempotent: every step skips what is already done.
#   bootstrap.sh base     packages, CUDA 13 toolkit (jade only), SSH key, Tailscale install (no login)
#   bootstrap.sh jade     clone + ./setup.sh --service, context drop-in, tailscale serve, idle stop
#   bootstrap.sh strata [DIR]  Strata Terminal + strata launch (Qwen4 build), boot service, tailscale serve, idle stop
#                             DIR: a private directory holding `input`, a FIFO with a Hugging Face
#                             token for the authenticated download (jadebox creates it per box)
# Settings come from box.env next to this script (written by bin/jadebox).
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=/dev/null
. "$HERE/box.env"
# shellcheck source=/dev/null
[ -f "$HERE/strata-auth.sh" ] && . "$HERE/strata-auth.sh"
STATE_DIR=$HOME/.jadebox
mkdir -p "$STATE_DIR"

# Every run is kept in ~/.jadebox/bootstrap.log (jadebox diag reads it), as well as printed.
exec > >(tee -a "$STATE_DIR/bootstrap.log") 2>&1
printf '\n=== bootstrap.sh %s  %s\n' "${1:-}" "$(date -u +%FT%TZ)"
log_exit() { local rc=$?; printf '=== exit %s  %s\n' "$rc" "$(date -u +%FT%TZ)"; }
trap log_exit EXIT

log() { printf '==> %s %s\n' "$(date -u +%T)" "$*"; }

# instabox's gVisor GPU boxes (RTX PRO 6000, L4, T4, A100) have no systemd: there box/services.sh runs the
# services, started at every boot by an instabox data-init.d hook.
has_systemd() { [ -d /run/systemd/system ]; }

# svc NAME RUN_AS RESTART MEMLOCK CMD: define a service for services.sh and (re)start it.
svc() {
    sudo install -d /etc/jadebox/services /usr/local/lib/jadebox
    sudo install -m 755 "$HERE/services.sh" /usr/local/lib/jadebox/services.sh
    printf 'RUN_AS=%q\nRESTART=%q\nMEMLOCK=%q\nCMD=%q\n' "$2" "$3" "$4" "$5" |
        sudo tee "/etc/jadebox/services/$1" >/dev/null
    printf '#!/bin/sh\n# jadebox: start its services at boot (box/services.sh)\nsetsid /usr/local/lib/jadebox/services.sh boot </dev/null >/dev/null 2>&1 &\nexit 0\n' |
        sudo tee /usr/local/lib/instabox/data-init.d/zz-jadebox >/dev/null
    sudo chmod 755 /usr/local/lib/instabox/data-init.d/zz-jadebox
    sudo /usr/local/lib/jadebox/services.sh restart "$1"
}

apt_install() {
    local missing=()
    for p in "$@"; do dpkg -s "$p" >/dev/null 2>&1 || missing+=("$p"); done
    [ ${#missing[@]} -eq 0 ] && return 0
    sudo DEBIAN_FRONTEND=noninteractive apt-get update -q
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q "${missing[@]}"
}

find_nvcc13() {
    local d
    # shellcheck disable=SC2012
    for d in $(ls -d /usr/local/cuda-13* 2>/dev/null | sort -rV) /usr/local/cuda; do
        [ -x "$d/bin/nvcc" ] || continue
        "$d/bin/nvcc" --version | grep -q 'release 1[3-9]' && { echo "$d"; return 0; }
    done
    return 1
}

install_cuda13() {
    if d=$(find_nvcc13); then log "CUDA toolkit: $d"; return; fi
    log "Installing the CUDA 13 toolkit from NVIDIA's apt repo"
    # shellcheck source=/dev/null
    . /etc/os-release
    local repo
    for repo in "debian${VERSION_ID%%.*}" debian12; do
        if curl -fsSLo /tmp/cuda-keyring.deb \
            "https://developer.download.nvidia.com/compute/cuda/repos/$repo/x86_64/cuda-keyring_1.1-1_all.deb"; then
            sudo dpkg -i /tmp/cuda-keyring.deb
            break
        fi
    done
    sudo apt-get update -q
    local pkg
    pkg=$(apt-cache pkgnames cuda-toolkit-13- | sort -V | tail -1)
    [ -n "$pkg" ] || { echo "no cuda-toolkit-13-* package found" >&2; exit 1; }
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q "$pkg"
    find_nvcc13 >/dev/null || { echo "CUDA 13 nvcc still missing after installing $pkg" >&2; exit 1; }
}

phase_base() {
    log "GPU"
    nvidia-smi --query-gpu=name,driver_version,memory.total --format=csv,noheader
    apt_install build-essential curl git python3 python3-venv jq
    [ "${RUNTIME:-jade}" = jade ] && install_cuda13

    log "SSH key"
    mkdir -p ~/.ssh && chmod 700 ~/.ssh
    touch ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys
    if [ -s "$HERE/authorized_key.pub" ]; then
        grep -qxF "$(cat "$HERE/authorized_key.pub")" ~/.ssh/authorized_keys ||
            cat "$HERE/authorized_key.pub" >>~/.ssh/authorized_keys
    fi

    log "Tailscale"
    command -v tailscale >/dev/null || curl -fsSL https://tailscale.com/install.sh | sh
    if has_systemd; then
        sudo systemctl enable --now tailscaled
    else
        # gVisor: userspace networking (no kernel TUN); incoming tailnet connections still reach local ports.
        svc tailscaled root yes no \
            "mkdir -p /var/lib/tailscale /run/tailscale && exec /usr/sbin/tailscaled --tun=userspace-networking --state=/var/lib/tailscale/tailscaled.state --socket=/run/tailscale/tailscaled.sock"
        for _ in $(seq 1 30); do sudo tailscale status >/dev/null 2>&1 && break; [ -S /run/tailscale/tailscaled.sock ] && break; sleep 1; done
    fi
    # Login happens next, from the Mac, with the auth key on stdin (never written to disk here).
}

wait_health() { # service
    for _ in $(seq 1 180); do # up to 30 min: the first start converts part of the weights
        curl -fsS -o /dev/null "http://127.0.0.1:${JADE_PORT}/health" && return 0
        if has_systemd; then
            systemctl is-failed -q "$1" && { journalctl -u "$1" -n 50 --no-pager; return 1; }
        fi
        sleep 10
    done
    return 1
}

# Strata's DNS-rebinding Host check (0.1.38+) answers 403 to any request whose Host header is not
# localhost/an IP/a name in allowed_hosts — which is exactly what the tailnet endpoint's Host is, so
# a box that never allowed its own hostname serves 403 on /health and /v1/models while the engine is
# fine. The tailnet hostname is only known after tailscale up (box.env carries it as STRATA_HOST).
# STRATA_ALLOWED_HOSTS is read by the server from its environment (serve/server_parts/http_api.py:
# allowed_hosts_of merges the config key and this comma-separated env), and the boot service below
# carries it in its own environment, so a re-run of bootstrap.sh strata never loses it — unlike the
# run config, which `strata launch` re-derives and rewrites on every start (launch/<name>.json).
# strata_prefix STRATA_ARGS...: run a strata command with the allowlist in its environment (empty
# when STRATA_HOST is unset, so a box that never joined keeps the plain command).
strata_prefix() {
    if [ -n "${STRATA_HOST:-}" ]; then
        env "STRATA_ALLOWED_HOSTS=$STRATA_HOST" "$@"
    else
        "$@"
    fi
}

phase_jade() {
    log "jade source"
    if [ -d ~/jade/.git ]; then
        # Best-effort update to the pinned ref; any failure is fine, the clone below is the fallback.
        # shellcheck disable=SC2015
        git -C ~/jade fetch -q origin && git -C ~/jade checkout -q "$JADE_REF" && git -C ~/jade pull -q --ff-only 2>/dev/null || true
    else
        git clone -q "$JADE_REPO" ~/jade && git -C ~/jade checkout -q "$JADE_REF"
    fi

    cd ~/jade
    if ! has_systemd; then
        log "jade setup (build, weights ~37 GB)"
        CUDA=$(find_nvcc13) ./setup.sh
        log "jade service"
        svc jade "$(id -un)" yes yes "cd ~/jade/server && exec env CUDA_VISIBLE_DEVICES=0 JADE_PORT=${JADE_PORT} JADE_MODEL_ID=${JADE_MODEL_ID} JADE_DATA=\$HOME/jade-data QWEN4_MAX_CTX=${QWEN4_MAX_CTX} JADE_ENGINE_CMD=\"env CUDA_VISIBLE_DEVICES=0 \$HOME/jade/jade --serve\" flock /tmp/minillm-gpu.lock ./run.sh"
        log "Waiting for jade /health (first start converts weights: several minutes)"
        wait_health jade || { echo "jade did not become healthy" >&2; tail -n 60 "$STATE_DIR/logs/jade.log" >&2; exit 1; }
        publish
        return
    fi
    log "jade setup (build, weights ~37 GB, systemd service)"
    CUDA=$(find_nvcc13) ./setup.sh --service

    log "1M context drop-in"
    sudo mkdir -p /etc/systemd/system/jade.service.d
    sudo tee /etc/systemd/system/jade.service.d/instabox-llm.conf >/dev/null <<EOF
[Service]
Environment=QWEN4_MAX_CTX=${QWEN4_MAX_CTX} JADE_MODEL_ID=${JADE_MODEL_ID} JADE_PORT=${JADE_PORT}
EOF
    sudo systemctl daemon-reload
    sudo systemctl restart jade

    log "Waiting for jade /health (first start converts weights: several minutes)"
    wait_health jade || { echo "jade did not become healthy" >&2; exit 1; }
    publish
}

phase_strata() {
    # DIR (optional): a private FIFO handoff from jadebox. The token is read before any slow step
    # and stays a non-exported local; it must never reach the installer, the preset or the service.
    # Tracing is disabled in the caller before any token assignment and stays off until the token
    # is cleared: a subshell's set +x is too late (the parent's assignment trace fires first), and
    # re-enabling it while hftoken holds the secret would trace the token in later tests. The
    # presence check below uses hftoken_set, never the secret itself.
    local hfdir=${1:-} hftoken="" hftoken_set=0 xon=0
    case $- in *x*) xon=1 ;; esac
    if [ -n "$hfdir" ]; then
        # Unset any inherited HF credential so the token below is the only one Strata sees.
        unset HF_TOKEN HUGGING_FACE_HUB_TOKEN HF_ENDPOINT
        if command -v hf_read_fifo >/dev/null 2>&1; then
            set +x
            hftoken=$(hf_read_fifo "$hfdir") || { echo "Strata token delivery failed. Retry with jadebox resume." >&2; exit 1; }
            hftoken_set=1
        else
            [ $xon = 1 ] && set -x
            echo "strata-auth.sh missing: cannot deliver the Hugging Face token" >&2; exit 1
        fi
    fi

    export PATH="$HOME/.local/bin:$PATH"
    if ! command -v strata >/dev/null; then
        log "Strata Terminal"
        curl -fsSL --connect-timeout 15 --max-time 120 "$STRATA_INSTALL" -o /tmp/strata-install.sh
        sh /tmp/strata-install.sh
    fi
    local strata; strata=$(command -v strata) || { echo "strata not installed" >&2; exit 1; }
    "$strata" --version

    # An opted-in box downloads its model with the token first (install-only), so the launch below
    # serves an already-downloaded bundle without ever seeing the credential.
    if [ "$hftoken_set" = 1 ]; then
        log "Downloading Strata model with Hugging Face authentication"
        if ! strata_auth_setup "$hftoken" "$strata" "$STRATA_FAMILY" "$STRATA_BUILD" "$QWEN4_MAX_CTX"; then
            hftoken=""
            hftoken_set=0
            [ $xon = 1 ] && set -x
            echo "Strata download failed. Check token access and retry with jadebox resume." >&2
            exit 1
        fi
        hftoken=""
        hftoken_set=0
        [ $xon = 1 ] && set -x
    fi

    log "Strata: ${MODEL_ID:-$STRATA_FAMILY-$STRATA_BUILD}, ${QWEN4_MAX_CTX} ctx (download + first load)"
    if ! strata_prefix "$strata" launch --family "$STRATA_FAMILY" --model "$STRATA_BUILD" --context "$QWEN4_MAX_CTX" \
        --access local --port "$JADE_PORT" --no-api-key --save-preset instabox --yes --no-tui; then
        # Strata exit 0 = serving: a failed engine download leaves the model on disk but no
        # engine, and a re-run keeps that cached bundle (idempotency). Under set -e this used
        # to end the script silently; a failed launch means the boot service below would never
        # reach /health, so stop here instead of burning wait_health's 30-minute poll.
        echo "Strata launch failed (usually a missing or failed engine download). The model may be downloaded; check the log above and retry with jadebox resume." >&2
        exit 1
    fi

    log "Boot service"
    # The allowlist must ride on every start, including the boot service's: put it in the service's
    # own environment so it survives bootstrap re-runs and reboots.
    local boot_cmd="$strata launch --preset instabox --yes --no-tui"
    if ! has_systemd; then
        # services.sh runs CMD under `env -i` for a non-root user, so the allowlist has to be part
        # of the command line itself, not the caller's environment.
        [ -n "${STRATA_HOST:-}" ] && boot_cmd="STRATA_ALLOWED_HOSTS=$(printf '%q' "$STRATA_HOST") $boot_cmd"
        svc strata-instabox "$(id -un)" no no "$boot_cmd"
    else
    sudo tee /etc/systemd/system/strata-instabox.service >/dev/null <<EOF
[Unit]
Description=Strata serving ${MODEL_ID:-$STRATA_FAMILY} on 127.0.0.1:${JADE_PORT}
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
User=$(id -un)
Environment=HOME=$HOME PATH=$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin
${STRATA_HOST:+Environment=STRATA_ALLOWED_HOSTS=$STRATA_HOST}
ExecStart=$strata launch --preset instabox --yes --no-tui
ExecStop=$strata launch --stop
TimeoutStartSec=1800

[Install]
WantedBy=multi-user.target
EOF
    sudo systemctl daemon-reload
    sudo systemctl enable strata-instabox.service # serving already; from the next boot on, systemd starts it
    fi

    log "Waiting for Strata /health"
    wait_health strata-instabox || {
        echo "Strata did not become healthy" >&2
        "$strata" launch --status >&2
        find ~ -maxdepth 7 -type f -name '*.log' -path '*strata*' -mmin -120 2>/dev/null | head -6 |
            while read -r f; do echo "--- $f" >&2; tail -n 40 "$f" >&2; done
        exit 1
    }
    "$strata" launch --status || true
    publish
}

# tailscale serve, idle stop, ready marker: the same for both runtimes
publish() {
    log "Tailnet endpoint"
    local dns endpoint
    if sudo tailscale serve --bg --https=443 "http://127.0.0.1:${JADE_PORT}" >/dev/null 2>&1; then
        dns=$(tailscale status --json | jq -r '.Self.DNSName | rtrimstr(".")')
        endpoint="https://$dns/v1"
    else
        # HTTPS certificates are off in this tailnet: plain HTTP over WireGuard instead.
        sudo tailscale serve --bg --http="${JADE_PORT}" "http://127.0.0.1:${JADE_PORT}" >/dev/null
        dns=$(tailscale status --json | jq -r '.Self.DNSName | rtrimstr(".")')
        endpoint="http://$dns:${JADE_PORT}/v1"
    fi
    echo "$endpoint" >"$STATE_DIR/endpoint"

    if ! has_systemd; then
        # No way to power off from inside a gVisor box: jadebox create set instabox's idle pause instead.
        date -u +%FT%TZ >"$STATE_DIR/ready"
        log "Ready: $endpoint (model ${JADE_MODEL_ID})"
        return
    fi
    log "Idle stop (${IDLE_STOP_MINUTES} min)"
    sudo install -m 755 "$HERE/idle-stop.sh" /usr/local/bin/jadebox-idle-stop
    printf 'IDLE_STOP_MINUTES=%s\nJADE_PORT=%s\n' "$IDLE_STOP_MINUTES" "$JADE_PORT" |
        sudo tee /etc/default/jadebox-idle-stop >/dev/null
    sudo tee /etc/systemd/system/jadebox-idle-stop.service >/dev/null <<'EOF'
[Unit]
Description=Power the box off when jade has been idle

[Service]
Type=oneshot
EnvironmentFile=/etc/default/jadebox-idle-stop
ExecStart=/usr/local/bin/jadebox-idle-stop
EOF
    sudo tee /etc/systemd/system/jadebox-idle-stop.timer >/dev/null <<'EOF'
[Unit]
Description=Check jade idleness every minute

[Timer]
OnBootSec=2min
OnUnitActiveSec=1min

[Install]
WantedBy=timers.target
EOF
    sudo systemctl daemon-reload
    sudo systemctl enable --now jadebox-idle-stop.timer

    date -u +%FT%TZ >"$STATE_DIR/ready"
    log "Ready: $endpoint (model ${JADE_MODEL_ID})"
}

case "${1:-}" in
    base) phase_base ;;
    jade) phase_jade ;;
    strata) phase_strata ${2:+$2} ;;
    *) echo "usage: $0 base|jade|strata [DIR]" >&2; exit 2 ;;
esac
