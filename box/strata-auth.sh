#!/usr/bin/env bash
# Hugging Face token handling for the box's Strata setup. Sourced by bootstrap.sh (phase_strata) and
# copied alongside it by bin/jadebox's provision. The functions are factored out so the Bats suite can
# exercise them with a mock Terminal tree, no GPU box and no real credential.

# Read the token from the private FIFO a provisioned box allocated (DIR/input), bounded by timeout.
# The reader is a command substitution, so its output cannot leak into the caller's output or log;
# the FIFO and DIR are removed even on failure. The token is printed to the caller's stdout: only
# capture it into a local variable, never export it. Tracing is off around the read.
hf_read_fifo() { # dir
    local dir=$1 token xon=0
    case $- in *x*) xon=1 ;; esac
    set +x
    # The directory must be a private one this script can clean up; the strict jadebox-hf name
    # pattern is validated by the caller (bin/jadebox) before the path ever reaches here.
    case "$dir" in
        /tmp/*|"$HOME"/*) ;;
        *) echo "hf_read_fifo: refusing to touch $dir" >&2; [ $xon = 1 ] && set -x; return 1 ;;
    esac
    [ -p "$dir/input" ] || { echo "hf_read_fifo: no input FIFO in $dir" >&2; [ $xon = 1 ] && set -x; return 1; }
    # Bounded read: a missing or stalled writer fails here, not in the bootstrap's critical path.
    local tmo=()
    command -v timeout >/dev/null 2>&1 && tmo=(timeout 60)
    command -v gtimeout >/dev/null 2>&1 && [ ${#tmo[@]} -eq 0 ] && tmo=(gtimeout 60)
    token=$("${tmo[@]+"${tmo[@]}"}" cat "$dir/input" 2>/dev/null)
    local rc=$?
    rm -f "$dir/input" 2>/dev/null
    rmdir "$dir" 2>/dev/null || true
    [ $xon = 1 ] && set -x
    [ $rc -eq 0 ] || { echo "hf_read_fifo: could not read the token from $dir" >&2; return 1; }
    # One nonempty line; nothing else. Trailing newline is allowed and stripped.
    case "$token" in
        *$'\n'*) echo "hf_read_fifo: expected a single line" >&2; return 1 ;;
    esac
    token=${token%$'\n'}
    [ -n "$token" ] || { echo "hf_read_fifo: empty token" >&2; return 1; }
    printf '%s' "$token"
}

# Install-only Strata setup with the token for authenticated downloads (Strata Terminal >= 0.1.78:
# setup.py reads HF_TOKEN, strata_control.transfer.hf_auth_headers uses it for huggingface.co hosts).
# Runs before the unchanged `strata launch`: the launch stays unauthenticated, and the token never
# reaches the server, the installer, the preset or the service definitions.
strata_auth_setup() { # token strataPath family build ctx
    local token=$1 strata=$2 family=$3 build=$4 ctx=$5 xon=0
    case $- in *x*) xon=1 ;; esac
    set +x
    local src py
    src=$(dirname "$(dirname "$(readlink -f "$strata")")") || return 1
    py=$src/python/bin/python3
    [ -x "$py" ] || py=$(command -v python3) || return 1
    [ -f "$src/setup.py" ] || return 1
    # The install must come from the bundle's own code, not a stray module on the default path.
    unset PYTHONHOME VIRTUAL_ENV STRATA_NO_ACQUIRE
    export PYTHONNOUSERSITE=1 PYTHONPATH=$src
    local root
    root=$(cd "$src" && "$py" -c 'from strata_cli.launch.catalog import Catalog; print(Catalog().root)') || return 1
    [ -n "$root" ] && [ -d "$root" ] || return 1
    # Require the installed bundle to know how to authenticate, checked with a synthetic env,
    # never the real credential: the token must reach huggingface.co hosts and nowhere else.
    local synth=hf_FakeTestOnly0
    ( unset HF_TOKEN HUGGING_FACE_HUB_TOKEN HF_ENDPOINT
      HF_TOKEN="$synth" "$py" -c '
import os
from strata_cli.launch.catalog import Catalog
import strata_control.transfer as t
root = Catalog().root
assert os.path.isdir(root)
h = t.hf_auth_headers({}, "https://huggingface.co")
assert h.get("Authorization") == "Bearer hf_FakeTestOnly0"
h2 = t.hf_auth_headers({}, "https://example.com")
assert "Authorization" not in h2
' ) >/dev/null 2>&1 || return 1
    # Install only: the models land on disk, the server is not started, so the launch below keeps
    # the existing preset, port and flags untouched. Output is suppressed; bootstrap tee's nothing.
    # STRATA_CONTROL_INSTALL/STRATA_NEED_ENGINE are read by Strata's setup, not by this shell.
    local rc=0
    ( unset HF_TOKEN HUGGING_FACE_HUB_TOKEN HF_ENDPOINT
      export STRATA_CONTROL_INSTALL=1 STRATA_NEED_ENGINE=1
      cd "$src" || exit 1
      HF_TOKEN="$token" "$py" setup.py --yes --no-start --family "$family" --model "$build" --context "$ctx" ) \
        >/dev/null 2>&1 || rc=$?
    [ $xon = 1 ] && set -x
    return $rc
}