#!/usr/bin/env bash
# Run every minute by jadebox-idle-stop.timer (as root). Powers the box off once jade has served nothing,
# the GPU has been quiet and nobody has been logged in for IDLE_STOP_MINUTES. instabox keeps the disks;
# `jadebox start` (or the menu bar) boots it again.
set -uo pipefail

IDLE_STOP_MINUTES=${IDLE_STOP_MINUTES:-60}
JADE_PORT=${JADE_PORT:-8087}
STATE=/var/lib/jadebox/idle
[ "$IDLE_STOP_MINUTES" -gt 0 ] 2>/dev/null || exit 0
mkdir -p "$(dirname "$STATE")"

now=$(date +%s)
metrics=$(curl -fsS --max-time 5 "http://127.0.0.1:${JADE_PORT}/metrics" 2>/dev/null || true)
# token counters (jade's names; any server's *_prompt/_completion_tokens_total) plus tailnet bytes, so a server
# whose /metrics differs still counts as busy while requests come in
sig=$(printf '%s\n' "$metrics" |
    awk '/^[a-z]+_(prompt|completion)_tokens_total /{s+=$2} /^[a-z]+_queue_waiting /{q=$2} END{print s+0 "/" q+0}')
net=$(awk '$1 == "tailscale0:" {print $2 + $10}' /proc/net/dev 2>/dev/null)
last_net=0
gpu=$(nvidia-smi --query-gpu=utilization.gpu --format=csv,noheader,nounits 2>/dev/null | head -1 | tr -d ' ')
users=$(who | wc -l)

last_sig="" last_active=$now
# shellcheck source=/dev/null
[ -f "$STATE" ] && . "$STATE"

# more than 256 KiB over the tailnet in a minute: someone is using it (tailscale's own chatter is far less)
if [ "$sig" != "$last_sig" ] || [ "${sig#*/}" != 0 ] || [ "${gpu:-0}" -gt 10 ] || [ "$users" -gt 0 ] ||
    [ $((${net:-0} - last_net)) -gt 262144 ]; then
    last_active=$now
fi
printf 'last_sig=%q\nlast_active=%s\nlast_net=%s\n' "$sig" "$last_active" "${net:-0}" >"$STATE"

if [ $((now - last_active)) -ge $((IDLE_STOP_MINUTES * 60)) ]; then
    logger -t jadebox "idle for ${IDLE_STOP_MINUTES} min: powering off"
    rm -f "$STATE"
    systemctl poweroff
fi
