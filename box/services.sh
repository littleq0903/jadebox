#!/usr/bin/env bash
# Services on boxes without systemd (instabox's gVisor GPU boxes, e.g. RTX PRO 6000, L4, T4, A100), as root.
# Each service is /etc/jadebox/services/<name>: shell variables RUN_AS (user, default root), RESTART (yes|no),
# MEMLOCK (yes|no) and CMD (a bash command line). Output goes to ~/.jadebox/logs/<name>.log of the box user.
# At every start instabox runs /usr/local/lib/instabox/data-init.d/zz-jadebox, which runs `services.sh boot`.
#   services.sh boot | start NAME | stop NAME | restart NAME | status [NAME]
set -uo pipefail

CONF=/etc/jadebox/services
RUN=/run/jadebox
mkdir -p "$RUN"

user_home() { getent passwd "$1" | cut -d: -f6; }
box_user() { getent passwd 1000 | cut -d: -f1; }

logfile() { # name
    local d; d="$(user_home "$(box_user)")/.jadebox/logs"
    mkdir -p "$d" && chown "$(box_user):" "$d" "$(dirname "$d")" 2>/dev/null
    echo "$d/$1.log"
}

running() { # name
    local pid; pid=$(cat "$RUN/$1.pid" 2>/dev/null) || return 1
    kill -0 "$pid" 2>/dev/null
}

start() { # name
    local name=$1 f=$CONF/$1
    [ -f "$f" ] || { echo "no service $name" >&2; return 1; }
    running "$name" && return 0
    local RUN_AS=root RESTART=yes MEMLOCK=no CMD=
    # shellcheck source=/dev/null
    . "$f"
    local log; log=$(logfile "$name")
    local as=(bash -c "$CMD")
    if [ "$RUN_AS" != root ]; then
        local home; home=$(user_home "$RUN_AS")
        as=(setpriv --reuid="$(id -u "$RUN_AS")" --regid="$(id -g "$RUN_AS")" --init-groups
            env -i HOME="$home" USER="$RUN_AS" LOGNAME="$RUN_AS" SHELL=/bin/bash
            PATH="$home/.local/bin:/usr/local/bin:/usr/bin:/bin:/usr/local/sbin:/usr/sbin:/sbin"
            bash -c "cd ~ && $CMD")
    fi
    # The loop keeps the service up (RESTART=yes); its pid is the process group to stop.
    # shellcheck disable=SC2016
    setsid bash -c '
        [ "$1" = yes ] && ulimit -l unlimited
        shift
        restart=$1; log=$2; shift 2
        while :; do
            printf "=== start %s\n" "$(date -u +%FT%TZ)" >>"$log"
            "$@" >>"$log" 2>&1
            rc=$?
            printf "=== exit %s %s\n" "$rc" "$(date -u +%FT%TZ)" >>"$log"
            [ "$restart" = yes ] || break
            sleep 5
        done' _ "$MEMLOCK" "$RESTART" "$log" "${as[@]}" </dev/null >/dev/null 2>&1 &
    echo $! >"$RUN/$name.pid"
}

stop() { # name
    local pid; pid=$(cat "$RUN/$1.pid" 2>/dev/null) || return 0
    kill -TERM -- "-$pid" 2>/dev/null
    for _ in $(seq 1 20); do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
    kill -KILL -- "-$pid" 2>/dev/null
    rm -f "$RUN/$1.pid"
}

status() { # [name]
    local f n
    for f in "$CONF"/${1:-*}; do
        [ -f "$f" ] || continue
        n=$(basename "$f")
        if running "$n"; then echo "$n running (pid $(cat "$RUN/$n.pid"))"; else echo "$n stopped"; fi
    done
}

case "${1:-}" in
    boot) # tailscaled first: the others publish through it
        [ -f "$CONF/tailscaled" ] && start tailscaled
        for f in "$CONF"/*; do [ -f "$f" ] && start "$(basename "$f")"; done ;;
    start) start "$2" ;;
    stop) stop "$2" ;;
    restart) stop "$2"; start "$2" ;;
    status) status "${2:-}" ;;
    *) echo "usage: $0 boot | start NAME | stop NAME | restart NAME | status [NAME]" >&2; exit 2 ;;
esac
