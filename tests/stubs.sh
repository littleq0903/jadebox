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
    # The stubs source this file by absolute path so they work regardless of cwd or HOME.
    local self; self=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")
    cat >"$HOME/bin/instabox" <<STUB
#!/usr/bin/env bash
# shellcheck source=/dev/null
. "$self"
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
stub_instabox() {
    case "${1:-}" in
        get)
            case "${2:-}" in
                live-*) printf '{"name":"%s","state":"running","spec":{"gpuType":"rtx4090"},"metadata":{"app":"instabox-llm"}}\n' "$2"; exit 0 ;;
                *) exit 1 ;;
            esac ;;
        ls)
            printf '[{"name":"live-1","state":"running","spec":{"gpuType":"rtx4090"},"metadata":{"app":"instabox-llm"}}]\n' ;;
        exec)
            if [ -n "${STUB_BOOTSTRAP_ARGS:-}" ]; then
                printf '%s\n' "$*" >>"$STUB_BOOTSTRAP_ARGS"
            fi
            case "$*" in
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