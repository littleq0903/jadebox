#!/usr/bin/env bash
# Shared stub setup for the jadebox test suite: scratch HOME, fake `instabox` and fake `security`,
# used by tests/jadebox.bats and by tests/coverage.sh's argv replay so both run against the same
# stubs. Sourced, not executed. Callers set HOME first; this populates $HOME/bin.

# Write the fake `instabox` and `security` into $HOME/bin and an SSH key into $HOME/.ssh.
setup_stubs() {
    mkdir -p "$HOME/bin" "$HOME/.ssh"
    # An SSH key so `create` gets past its SSH_PUBKEY check.
    ssh-keygen -t ed25519 -N "" -f "$HOME/.ssh/id_ed25519" -q

    # --- fake instabox CLI ------------------------------------------------------
    # Behaviours the tests rely on:
    #   get NAME   -> JSON for names starting with "live" (a box instabox has), else exit 1
    #   ls         -> the "live" boxes
    #   exec       -> "Running" for the in-box tailscale probe, empty otherwise
    #   gpu queue  -> an empty queue
    #   everything else -> success, nothing
    # Test-only behaviours, gated on env vars the tests set:
    #   STUB_HF_ALLOC_FAIL=1   -> the token-FIFO allocation exec fails (no directory is printed)
    #   STUB_HF_DELIVER_FAIL=1 -> the FIFO write exec fails after the allocation succeeded
    #   STUB_JOB_NULL=1        -> the background job returns {"jobId":null} (malformed response)
    #   STUB_BOOTSTRAP_ARGS    -> when set, every exec appends its argv to this file (assertions)
    #   STUB_PUSH_LOG          -> when set, `push` appends the payload's file names to this file
    #   STUB_TS_HOSTNAME       -> the hostname the in-box tailscale probe reports (ts_sync_hostname);
    #                              reported as an FQDN "<name>.ts.net", as tailscale's DNSName really is
    #   STUB_TS_STATE           -> the in-box tailscaled BackendState (default: Running)
    #   STUB_TS_LOGOUT_LOG     -> when set, a `sudo tailscale logout` exec appends its name to this file
    # Stateful box lifecycle, tracked in $HOME/.stub-instabox/state:
    #   stop NAME              -> records the box as stopped (later `get` reports state "stopped")
    #   rm NAME                -> records the box as gone (later `get` exits 1, as instabox does)
    # The stubs source this file by absolute path so they work regardless of cwd or HOME.
    local self; self=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")
    cat >"$HOME/bin/instabox" <<STUB
#!/usr/bin/env bash
# shellcheck source=/dev/null
. "$self"
STUB_STATE_DIR="$HOME/.stub-instabox"
mkdir -p "\$STUB_STATE_DIR"
stub_instabox "\$@"
STUB
    # --- fake security (Keychain) ----------------------------------------------
    # Emulates the Keychain as a per-HOME file of "service|account|value" lines, so a test can
    # assert the token never reaches anywhere else. STUB_SECURITY_FAIL=1 simulates a locked or
    # unreadable Keychain (the denial must surface as an error, never as "none").
    cat >"$HOME/bin/security" <<STUB
#!/usr/bin/env bash
# shellcheck source=/dev/null
. "$self"
stub_security "\$@"
STUB
    chmod +x "$HOME/bin/instabox" "$HOME/bin/security"
    # `timeout` is a GNU coreutils name on Linux; macOS has no binary of that name.
    if ! command -v timeout >/dev/null 2>&1; then
        if command -v gtimeout >/dev/null 2>&1; then
            printf '#!/bin/sh\nexec gtimeout "$@"\n' >"$HOME/bin/timeout"
        else
            printf '#!/bin/sh\nshift\nexec "$@"\n' >"$HOME/bin/timeout"
        fi
        chmod +x "$HOME/bin/timeout"
    fi
}

# The fake instabox CLI body (sourced by the $HOME/bin/instabox stub).
# Box lifecycle state lives in $STUB_STATE_DIR/state (set by the stub wrapper) so stop/rm are
# observable by a later `get` within the same test.
stub_box_state() { [ -f "$STUB_STATE_DIR/state" ] && cat "$STUB_STATE_DIR/state" 2>/dev/null; }
stub_set_box_state() { printf '%s\n' "$2" >"$STUB_STATE_DIR/state"; }

stub_instabox() {
    case "${1:-}" in
        get)
            case "${2:-}" in
                live-*)
                    case "$(stub_box_state)" in
                        gone) exit 1 ;;
                        stopped) printf '{"name":"%s","state":"stopped","spec":{"gpuType":"rtx4090"},"metadata":{"app":"instabox-llm"}}\n' "$2"; exit 0 ;;
                    esac
                    printf '{"name":"%s","state":"running","spec":{"gpuType":"rtx4090"},"metadata":{"app":"instabox-llm"}}\n' "$2"; exit 0 ;;
                *) exit 1 ;;
            esac ;;
        stop) stub_set_box_state "${2:-}" stopped; exit 0 ;;
        rm)
            # jadebox calls `instabox rm --yes NAME`: take the last argument as the box name.
            stub_set_box_state "${@: -1}" gone; exit 0 ;;
        ls)
            printf '[{"name":"live-1","state":"running","spec":{"gpuType":"rtx4090"},"metadata":{"app":"instabox-llm"}}]\n' ;;
        exec)
            if [ -n "${STUB_BOOTSTRAP_ARGS:-}" ]; then
                printf '%s\n' "$*" >>"$STUB_BOOTSTRAP_ARGS"
            fi
            case "$*" in
                *DNSName*)
                    # The in-box tailscale probe (ts_sync_hostname): a JSON array [DNSName, BackendState]
                    # (pure ASCII, no separators to mangle). STUB_TS_HOSTNAME / STUB_TS_STATE override
                    # what the box reports; an empty STUB_TS_HOSTNAME means "no tailscale state at all".
                    # tailscale's Self.DNSName is an FQDN ("<host>.<tailnet>.ts.net"), so the stub reports
                    # "<name>.ts.net" — jadebox strips the domain to recover the hostname.
                    # Must come before the BackendState case: the probe's argv mentions BackendState too.
                    stub_dns=""
                    [ -n "${STUB_TS_HOSTNAME-}" ] && stub_dns="${STUB_TS_HOSTNAME}.ts.net"
                    printf '%s\n' "$(jq -cn --arg d "$stub_dns" --arg s "${STUB_TS_STATE:-Running}" '[$d, $s]')" ;;
                *BackendState*) printf 'Running\n' ;;
                *mktemp*)
                    [ "${STUB_HF_ALLOC_FAIL:-0}" = 1 ] && exit 1
                    printf '%s\n' "/tmp/jadebox-hf.AAAAAAAAAA" ;;
                *"dd of="*)
                    [ "${STUB_HF_DELIVER_FAIL:-0}" = 1 ] && exit 1
                    # Consume stdin like the real dd (harmless here); record nothing: the token
                    # must never appear in a log, a file, or an argv.
                    cat >/dev/null 2>&1 || true ;;
                *--background*)
                    if [ "${STUB_JOB_NULL:-0}" = 1 ]; then
                        printf '{"jobId":null}\n'
                    else
                        printf '{"jobId":"stub-job-1"}\n'
                    fi ;;
                *"tailscale logout"*)
                    # Record which box the logout targeted (the exec arg carries the box name).
                    [ -n "${STUB_TS_LOGOUT_LOG:-}" ] && printf '%s\n' "$2" >>"$STUB_TS_LOGOUT_LOG"
                    exit 0 ;;
                *) exit 0 ;;
            esac ;;
        gpu) printf '{"entries":[]}\n' ;;
        push)
            # instabox push NAME PAYLOAD_DIR REMOTE: $3 is the payload directory.
            if [ -n "${STUB_PUSH_LOG:-}" ]; then
                [ -d "${3:-}" ] && (cd "$3" && ls) >>"$STUB_PUSH_LOG"
            fi
            exit 0 ;;
        *) exit 0 ;;
    esac
}

# The fake security (Keychain) body (sourced by the $HOME/bin/security stub).
stub_security() {
    local kc="$HOME/.stub-keychain"
    case "${1:-}" in
        find-generic-password)
            [ "${STUB_SECURITY_FAIL:-0}" = 1 ] && { echo "security: SecKeychainCopySettings failed (-25300)" >&2; exit 1; }
            local svc="" acct="" want=0
            while [ $# -gt 0 ]; do
                case "$1" in
                    -s) svc=$2; shift 2 ;;
                    -a) acct=$2; shift 2 ;;
                    -w) want=1; shift ;;
                    *) shift ;;
                esac
            done
            local line found=""
            while IFS= read -r line; do
                case "$line" in
                    "$svc|$acct|"*) found=1; [ $want = 1 ] && printf '%s\n' "${line#"$svc|$acct|"}"; exit 0 ;;
                esac
            done <"$kc" 2>/dev/null
            # Not found: exit 44 (errSecItemNotFound), as the real security does.
            echo "security: SecItemCopyMatching failed (-25300) the item could not be found" >&2
            exit 44 ;;
        add-generic-password)
            [ "${STUB_SECURITY_FAIL:-0}" = 1 ] && { echo "security: could not write" >&2; exit 1; }
            local svc="" acct="" val=""
            while [ $# -gt 0 ]; do
                case "$1" in
                    -s) svc=$2; shift 2 ;;
                    -a) acct=$2; shift 2 ;;
                    -U) shift ;;
                    -w) val=$3; shift 3 ;;
                    *) shift ;;
                esac
            done
            [ -n "$val" ] || { echo "security: add-generic-password without -w value" >&2; exit 1; }
            # Replace any existing entry for this service/account.
            local tmp="$kc.tmp.$$"
            [ -f "$kc" ] && grep -v "^$svc|$acct|" "$kc" >"$tmp" 2>/dev/null || true
            printf '%s|%s|%s\n' "$svc" "$acct" "$val" >>"$tmp"
            mv "$tmp" "$kc"
            exit 0 ;;
        delete-generic-password)
            [ "${STUB_SECURITY_FAIL:-0}" = 1 ] && { echo "security: could not delete" >&2; exit 1; }
            local svc="" acct=""
            while [ $# -gt 0 ]; do
                case "$1" in
                    -s) svc=$2; shift 2 ;;
                    -a) acct=$2; shift 2 ;;
                    *) shift ;;
                esac
            done
            local tmp="$kc.tmp.$$" found=0 line
            if [ -f "$kc" ]; then
                while IFS= read -r line; do
                    case "$line" in
                        "$svc|$acct|"*) found=1; continue ;;
                    esac
                    printf '%s\n' "$line"
                done <"$kc" >"$tmp"
            fi
            mv "$tmp" "$kc"
            [ $found = 1 ] || exit 44
            exit 0 ;;
        -i)
            # add-generic-password -U ... piped on stdin, as jadebox does to keep the value out of argv.
            [ "${STUB_SECURITY_FAIL:-0}" = 1 ] && { echo "security: could not write" >&2; exit 1; }
            local line svc="" acct="" val=""
            while IFS= read -r line; do
                case "$line" in
                    add-generic-password*)
                        # The piped command is one line: drop the command name, then parse options.
                        # Word splitting is intended here: $line is a command with arguments.
                        # shellcheck disable=SC2086
                        set -- $line
                        shift   # drop "add-generic-password"
                        while [ $# -gt 0 ]; do
                            case "$1" in
                                -s) svc=$2; shift 2 ;;
                                -a) acct=$2; shift 2 ;;
                                -U) shift ;;
                                -w) val=$2; shift 2 ;;
                                *) shift ;;
                            esac
                        done ;;
                esac
            done
            [ -n "$val" ] || { echo "security: no add-generic-password on stdin" >&2; exit 1; }
            local tmp="$kc.tmp.$$"
            [ -f "$kc" ] && grep -v "^$svc|$acct|" "$kc" >"$tmp" 2>/dev/null || true
            printf '%s|%s|%s\n' "$svc" "$acct" "$val" >>"$tmp"
            mv "$tmp" "$kc"
            exit 0 ;;
        *) exit 1 ;;
    esac
}