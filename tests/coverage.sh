#!/usr/bin/env bash
# Line coverage for bin/jadebox under the bats suite.
#
# Method: run the suite once normally (so the tests see real stdout/stderr and pass), recording every
# `bin/jadebox` invocation's argv. Then replay those argvs under `bash -x` with a PS4 that carries
# the source file and line number, producing a precise trace of which lines of bin/jadebox executed.
# The report is the share of executable lines that ran.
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
trap 'rm -rf "$WORK"' EXIT

# A wrapper the suite calls instead of the real script: it records the argv (for replay) and then
# execs the real script, so stdout/stderr pass through untouched and the tests behave normally.
mkdir -p "$WORK/repo/bin" "$WORK/repo/tests" "$WORK/repo/box" "$WORK/repo/mac"
cat >"$WORK/repo/bin/jadebox" <<WRAP
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$ARGV"
exec "$TARGET" "\$@"
WRAP
chmod +x "$WORK/repo/bin/jadebox"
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

# Pass 2: replay each recorded argv under xtrace with a PS4 that names the source file and line.
# Each trace line then reads "+<file>:<line>: <command>", so we can mark executed lines exactly.
: >"$TRACE"
while IFS= read -r cmd; do
    [ -n "$cmd" ] || continue
    # shellcheck disable=SC2086
    PS4='+${BASH_SOURCE}:${LINENO}: ' bash -x "$TARGET" $cmd >/dev/null 2>>"$TRACE" || true
done <"$ARGV"
[ -n "${BASH_COVERAGE_KEEP:-}" ] && { echo "KEEPING WORK at $WORK"; }

# Report: executable lines of bin/jadebox, marked covered if the trace names that line.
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
                if (file ~ /bin\/jadebox$/) hit[line] = 1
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
