#!/usr/bin/env bash
# Runs inside the instabox box. Idempotent: every step skips what is already done.
#   bootstrap.sh base   packages, CUDA 13 toolkit, SSH key, Tailscale install (no login)
#   bootstrap.sh jade   clone + ./setup.sh --service, 1M-context drop-in, tailscale serve, idle stop
# Settings come from box.env next to this script (written by bin/jadebox).
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=/dev/null
. "$HERE/box.env"
STATE_DIR=$HOME/.jadebox
mkdir -p "$STATE_DIR"

log() { printf '==> %s\n' "$*"; }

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
    install_cuda13

    log "SSH key"
    mkdir -p ~/.ssh && chmod 700 ~/.ssh
    touch ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys
    if [ -s "$HERE/authorized_key.pub" ]; then
        grep -qxF "$(cat "$HERE/authorized_key.pub")" ~/.ssh/authorized_keys ||
            cat "$HERE/authorized_key.pub" >>~/.ssh/authorized_keys
    fi

    log "Tailscale"
    command -v tailscale >/dev/null || curl -fsSL https://tailscale.com/install.sh | sh
    sudo systemctl enable --now tailscaled
    # Login happens next, from the Mac, with the auth key on stdin (never written to disk here).
}

wait_health() {
    for _ in $(seq 1 180); do # up to 30 min: the first start converts part of the weights
        curl -fsS -o /dev/null "http://127.0.0.1:${JADE_PORT}/health" && return 0
        systemctl is-failed -q jade && { journalctl -u jade -n 50 --no-pager; return 1; }
        sleep 10
    done
    return 1
}

phase_jade() {
    log "jade source"
    if [ -d ~/jade/.git ]; then
        git -C ~/jade fetch -q origin && git -C ~/jade checkout -q "$JADE_REF" && git -C ~/jade pull -q --ff-only || true
    else
        git clone -q "$JADE_REPO" ~/jade && git -C ~/jade checkout -q "$JADE_REF"
    fi

    log "jade setup (build, weights ~37 GB, systemd service)"
    cd ~/jade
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
    wait_health || { echo "jade did not become healthy" >&2; exit 1; }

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
    *) echo "usage: $0 base|jade" >&2; exit 2 ;;
esac
