#!/usr/bin/env bash
# Line coverage for bin/jadebox under the bats suite.
#
# Method: run the suite once normally (so the tests see real stdout/stderr and pass), recording every
# `bin/jadebox` invocation's argv. Then replay those argvs under `bash -x` with a PS4 that carries
# the source file and line number, producing a precise trace of which lines of bin/jadebox executed.
# The report is the share of executable lines that ran.
#
# The replay runs against a *copy* of bin/jadebox in a scratch repo with a distinct scratch HOME,
# stdin /dev/null, and the shared stubs (tests/stubs.sh) — never the real Keychain or account.
# stdin behaviour (set-hf-token --stdin, the FIFO handoff) is tested by the Bats suite itself, not
# by this replay.
#
# Uses only bash -x and awk, so it works on bash 3.2 (macOS /bin/bash) and 5.x (Linux CI) alike.
#
#   tests/coverage.sh              # prints a summary
#   BASH_COVERAGE=1 tests/coverage.sh   # also writes coverage/jadebox.uncovered
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TARGET="$ROOT/bin/jadebox"
WORK=$(mktemp -d)
TRACE="$WORK/trace"
ARGV="$WORK/argv"
REPLAY_HOME="$WORK/replay-home"
trap 'rm -rf "$WORK"' EXIT

# A wrapper the suite calls instead of the real script: it records the argv (for replay) and then
# execs a copied bin/jadebox from the scratch repo, so stdout/stderr pass through untouched and
# the tests behave normally. The copy carries the stub setup (tests/stubs.sh) with a distinct
# scratch HOME, so replay never touches the real Keychain or account.
mkdir -p "$WORK/repo/bin" "$WORK/repo/tests" "$WORK/repo/box" "$WORK/repo/mac"
cat >"$WORK/repo/bin/jadebox" <<WRAP
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$ARGV"
exec "$WORK/repo/bin/jadebox-copy" "\$@"
WRAP
chmod +x "$WORK/repo/bin/jadebox"
cp "$TARGET" "$WORK/repo/bin/jadebox-copy"
cp "$ROOT/bin/providers.rb" "$WORK/repo/bin/providers.rb"
ln -s "$ROOT/config.env" "$WORK/repo/config.env"
[ -e "$ROOT/config.local.env" ] && ln -s "$ROOT/config.local.env" "$WORK/repo/config.local.env"
cp -R "$ROOT/tests/." "$WORK/repo/tests/"
cp -R "$ROOT/box/." "$WORK/repo/box/"
cp "$ROOT/mac/build.sh" "$WORK/repo/mac/"

# Pass 1: run the suite normally; the wrapper records every argv.
if ! bats "$WORK/repo/tests/jadebox.bats" >/dev/null 2>&1; then
    echo "tests/jadebox.bats failed; coverage is not meaningful" >&2
    exit 1
fi

# Pass 2: replay each recorded argv under xtrace with a PS4 that names the source file and line,
# against the copied script in the scratch repo with a distinct scratch HOME and no stdin.
mkdir -p "$REPLAY_HOME/bin" "$REPLAY_HOME/.ssh"
ssh-keygen -t ed25519 -N "" -f "$REPLAY_HOME/.ssh/id_ed25519" -q
# The stubs source tests/stubs.sh by absolute path; place it where the stubs look for it.
cp "$ROOT/tests/stubs.sh" "$REPLAY_HOME/stubs.sh"
cat >"$REPLAY_HOME/bin/instabox" <<'STUB'
#!/usr/bin/env bash
# shellcheck source=/dev/null
. "$REPLAY_HOME/stubs.sh"
stub_instabox "$@"
STUB
cat >"$REPLAY_HOME/bin/security" <<'STUB'
#!/usr/bin/env bash
# shellcheck source=/dev/null
. "$REPLAY_HOME/stubs.sh"
stub_security "$@"
STUB
chmod +x "$REPLAY_HOME/bin/instabox" "$REPLAY_HOME/bin/security"
# `timeout` is a GNU coreutils name on Linux; macOS has no binary of that name.
if ! command -v timeout >/dev/null 2>&1; then
    if command -v gtimeout >/dev/null 2>&1; then
        printf '#!/bin/sh\nexec gtimeout "$@"\n' >"$REPLAY_HOME/bin/timeout"
    else
        printf '#!/bin/sh\nshift\nexec "$@"\n' >"$REPLAY_HOME/bin/timeout"
    fi
    chmod +x "$REPLAY_HOME/bin/timeout"
fi
: >"$TRACE"
while IFS= read -r cmd; do
    [ -n "$cmd" ] || continue
    # shellcheck disable=SC2086
    HOME="$REPLAY_HOME" PATH="$REPLAY_HOME/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
        PS4='+${BASH_SOURCE}:${LINENO}: ' bash -x "$WORK/repo/bin/jadebox-copy" $cmd </dev/null >/dev/null 2>>"$TRACE" || true
done <"$ARGV"
[ -n "${BASH_COVERAGE_KEEP:-}" ] && { echo "KEEPING WORK at $WORK"; }

# Report: executable lines of bin/jadebox, marked covered if the trace names that line.
# The replay runs a *copy* (jadebox-copy) at the same relative path, so the trace file ends in
# /bin/jadebox-copy; match both the original and the copy.
awk -v target="$TARGET" -v trace="$TRACE" -v uncovered="$WORK/jadebox.uncovered" '
    BEGIN {
        while ((getline l < trace) > 0) {
            # Trace lines look like: +/path/to/bin/jadebox:42: some command
            # (plus deeper nesting with ++, +++, and other files such as config.env).
            if (match(l, /\+[+]*\/[^:]+:[0-9]+:/)) {
                seg = substr(l, RSTART, RLENGTH)
                sub(/^\++/, "", seg)                 # strip leading + signs
                n = split(seg, p, ":")
                file = p[1]
                line = p[2]
                if (file ~ /bin\/jadebox(-copy)?$/) hit[line] = 1
            }
        }
        close(trace)
    }
    /^[[:space:]]*$/ { next }
    /^[[:space:]]*#/ { next }
    {
        total++
        if (NR in hit) coveredLines++
        else if (length(ENVIRON["BASH_COVERAGE"])) print NR": "$0 >> uncovered
    }
    END {
        if (total == 0) { print "no executable lines found"; exit 1 }
        printf "bin/jadebox line coverage: %d/%d (%.1f%%)\n", coveredLines, total, coveredLines * 100 / total
    }
' "$TARGET"