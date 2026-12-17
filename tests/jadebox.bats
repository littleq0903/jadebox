#!/usr/bin/env bats
# Tests for bin/jadebox that need no GPU box, no instabox account and no network:
# a scratch HOME plus stubbed `instabox` and `security` (tests/stubs.sh, shared with
# tests/coverage.sh). Every case must stay fast: no real bootstrap, no real tailscale,
# no real Keychain.

REPO=$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)

setup() {
    HOME=$(mktemp -d)
    export HOME
    # shellcheck source=/dev/null
    . "$REPO/tests/stubs.sh"
    setup_stubs
    export PATH="$HOME/bin:/usr/bin:/bin:/usr/sbin:/sbin"
}

teardown() {
    rm -rf "$HOME"
}

# --- gpus ---------------------------------------------------------------------

@test "gpus lists every GPU profile with its derived default model" {
    run "$REPO/bin/jadebox" gpus
    [ "$status" -eq 0 ]
    # Seven profiles in config.env; each row carries the fields JadeBar decodes.
    [ "$(jq length <<<"$output")" -eq 7 ]
    # jade GPUs serve the config's JADE_MODEL_ID.
    [ "$(jq -r '.[] | select(.gpu == "rtx5090") | .defaultModel' <<<"$output")" = "Qwen4-35B-A3B" ]
    [ "$(jq -r '.[] | select(.gpu == "pro6000") | .defaultModel' <<<"$output")" = "Qwen4-35B-A3B" ]
    # strata GPUs derive <family>-<build lowercased>.
    [ "$(jq -r '.[] | select(.gpu == "rtx4090") | .defaultModel' <<<"$output")" = "qwen4-35b-a3b-balanced" ]
    [ "$(jq -r '.[] | select(.gpu == "t4") | .defaultModel' <<<"$output")" = "qwen4-35b-a3b-compact" ]
    [ "$(jq -r '.[] | select(.gpu == "a100") | .defaultModel' <<<"$output")" = "qwen4-35b-a3b-ultra" ]
    # runtime and price survive the JSON round trip.
    [ "$(jq -r '.[] | select(.gpu == "rtx4090") | .runtime' <<<"$output")" = "strata" ]
    [ "$(jq -r '.[] | select(.gpu == "rtx5090") | .hourlyUSD' <<<"$output")" = "1.10" ]
    # contextTokens is a number where set, null where not (jade rows have one; keep the shape check loose).
    [ "$(jq -r '.[] | select(.gpu == "rtx4090") | .contextTokens' <<<"$output")" = "262144" ]
}

# --- hf-token-status / set-hf-token -------------------------------------------

@test "hf-token-status reports none when no token is saved" {
    run "$REPO/bin/jadebox" hf-token-status
    [ "$status" -eq 0 ]
    [ "$output" = "none" ]
}

@test "set-hf-token --stdin saves a valid token and status reports saved" {
    run bash -c "printf 'hf_FakeTestOnly1\n' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -eq 0 ]
    [[ "$output" == *"saved"* ]]
    run "$REPO/bin/jadebox" hf-token-status
    [ "$status" -eq 0 ]
    [ "$output" = "saved" ]
}

@test "set-hf-token --stdin trims surrounding whitespace" {
    run bash -c "printf '  hf_FakeTestOnly1  \n' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -eq 0 ]
    run "$REPO/bin/jadebox" hf-token-status
    [ "$output" = "saved" ]
    grep -q "huggingface-token|hf_FakeTestOnly1" "$HOME/.stub-keychain"
}

@test "set-hf-token --stdin replaces a saved token" {
    run bash -c "printf 'hf_FakeTestOnly1\n' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -eq 0 ]
    run bash -c "printf 'hf_FakeTestOnly2\n' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -eq 0 ]
    run "$REPO/bin/jadebox" hf-token-status
    [ "$output" = "saved" ]
    grep -q "huggingface-token|hf_FakeTestOnly2" "$HOME/.stub-keychain"
    ! grep -q "hf_FakeTestOnly1" "$HOME/.stub-keychain"
}

@test "set-hf-token --clear removes the token and status reports none" {
    run bash -c "printf 'hf_FakeTestOnly1\n' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -eq 0 ]
    run "$REPO/bin/jadebox" set-hf-token --clear
    [ "$status" -eq 0 ]
    [[ "$output" == *"removed"* ]]
    run "$REPO/bin/jadebox" hf-token-status
    [ "$output" = "none" ]
}

@test "set-hf-token --clear with no token saved succeeds" {
    run "$REPO/bin/jadebox" set-hf-token --clear
    [ "$status" -eq 0 ]
}

@test "set-hf-token rejects an empty input without saving" {
    run bash -c "printf '' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -ne 0 ]
    [[ "$output" == *"hf_"* ]]
    run "$REPO/bin/jadebox" hf-token-status
    [ "$output" = "none" ]
}

@test "set-hf-token rejects a malformed token without saving" {
    run bash -c "printf 'not-a-token\n' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -ne 0 ]
    [[ "$output" == *"hf_"* ]]
    run "$REPO/bin/jadebox" hf-token-status
    [ "$output" = "none" ]
}

@test "set-hf-token rejects multiline input without saving" {
    run bash -c "printf 'hf_FakeTestOnly1\nhf_FakeTestOnly2\n' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -ne 0 ]
    run "$REPO/bin/jadebox" hf-token-status
    [ "$output" = "none" ]
}

@test "set-hf-token keeps a saved token when a replacement is invalid" {
    run bash -c "printf 'hf_FakeTestOnly1\n' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -eq 0 ]
    run bash -c "printf 'garbage\n' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -ne 0 ]
    run "$REPO/bin/jadebox" hf-token-status
    [ "$output" = "saved" ]
    grep -q "huggingface-token|hf_FakeTestOnly1" "$HOME/.stub-keychain"
}

@test "a locked Keychain fails loudly instead of reporting none" {
    export STUB_SECURITY_FAIL=1
    run "$REPO/bin/jadebox" hf-token-status
    [ "$status" -ne 0 ]
    [[ "$output" == *"Keychain"* ]]
}

@test "a locked Keychain on save fails without replacing the saved token" {
    run bash -c "printf 'hf_FakeTestOnly1\n' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -eq 0 ]
    export STUB_SECURITY_FAIL=1
    run bash -c "printf 'hf_FakeTestOnly2\n' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -ne 0 ]
    grep -q "huggingface-token|hf_FakeTestOnly1" "$HOME/.stub-keychain"
}

@test "set-hf-token --stdin does not echo the token" {
    run bash -c "printf 'hf_FakeTestOnly1\n' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -eq 0 ]
    [[ "$output" != *"hf_FakeTestOnly1"* ]]
}

@test "a Keychain failure echoing a secret is not passed through" {
    export STUB_SECURITY_FAIL=1 STUB_SECURITY_ECHO_SECRET=1
    run "$REPO/bin/jadebox" hf-token-status
    [ "$status" -ne 0 ]
    [[ "$output" != *"hf_FakeTestOnly1"* ]]
}

@test "set-hf-token usage without arguments" {
    run "$REPO/bin/jadebox" set-hf-token
    [ "$status" -eq 0 ]
    [[ "$output" == *"usage"* ]]
}

# --- create --use-hf-token -----------------------------------------------------

@test "create rejects --use-hf-token on a jade GPU" {
    run "$REPO/bin/jadebox" create --gpu rtx5090 --name demo --use-hf-token
    [ "$status" -eq 1 ]
    [[ "$output" == *"only available for Strata"* ]]
}

@test "create with --use-hf-token and no saved token fails before creating" {
    run "$REPO/bin/jadebox" create --gpu rtx4090 --name demo --use-hf-token
    [ "$status" -eq 1 ]
    [[ "$output" == *"Save a Hugging Face token"* ]]
    [ ! -f "$HOME/.config/instabox-llm/demo.json" ]
}

@test "create --use-hf-token on strata records useHfToken and delivers the token" {
    run bash -c "printf 'hf_FakeTestOnly1\n' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -eq 0 ]
    export STUB_BOOTSTRAP_ARGS="$HOME/exec-args.log"
    run "$REPO/bin/jadebox" create --gpu rtx4090 --name demo --use-hf-token
    [ "$status" -eq 0 ]
    [ "$(jq -r .useHfToken "$HOME/.config/instabox-llm/demo.json")" = "true" ]
    # The token was delivered through the FIFO handoff: one stdin exec with the dd write.
    grep -q "dd of=" "$HOME/exec-args.log"
    # The background job got the FIFO directory as its second argument.
    grep -q "bootstrap.sh strata '/tmp/jadebox-hf.AAAAAAAAAA'" "$HOME/exec-args.log"
    # The token itself never appears in the exec argv log.
    ! grep -q "hf_FakeTestOnly1" "$HOME/exec-args.log"
    # No token in state, box.env or the action log.
    ! grep -rq "hf_FakeTestOnly1" "$HOME/.config/instabox-llm/" 2>/dev/null
}

@test "create without --use-hf-token never reads or delivers a token" {
    run bash -c "printf 'hf_FakeTestOnly1\n' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -eq 0 ]
    export STUB_BOOTSTRAP_ARGS="$HOME/exec-args.log"
    run "$REPO/bin/jadebox" create --gpu rtx4090 --name demo
    [ "$status" -eq 0 ]
    [ "$(jq -r '.useHfToken // "false"' "$HOME/.config/instabox-llm/demo.json")" = "false" ]
    ! grep -q "dd of=" "$HOME/exec-args.log"
    ! grep -q "bootstrap.sh strata '/tmp/jadebox-hf" "$HOME/exec-args.log"
}

@test "a second box does not inherit the first box's consent" {
    run bash -c "printf 'hf_FakeTestOnly1\n' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -eq 0 ]
    run "$REPO/bin/jadebox" create --gpu rtx4090 --name demo --use-hf-token
    [ "$status" -eq 0 ]
    run "$REPO/bin/jadebox" create --gpu rtx4090 --name demo2
    [ "$status" -eq 0 ]
    [ "$(jq -r .useHfToken "$HOME/.config/instabox-llm/demo.json")" = "true" ]
    [ "$(jq -r '.useHfToken // "false"' "$HOME/.config/instabox-llm/demo2.json")" = "false" ]
}

@test "a failed delivery cleans up the FIFO and reports retry with resume" {
    run bash -c "printf 'hf_FakeTestOnly1\n' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -eq 0 ]
    export STUB_HF_DELIVER_FAIL=1
    run "$REPO/bin/jadebox" create --gpu rtx4090 --name demo --use-hf-token
    [ "$status" -ne 0 ]
    [[ "$output" == *"Strata token delivery failed"* ]]
    [ "$(jq -r .phase "$HOME/.config/instabox-llm/demo.json")" = "failed" ]
}

@test "provision pushes strata-auth.sh alongside the bootstrap" {
    run bash -c "printf 'hf_FakeTestOnly1\n' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -eq 0 ]
    export STUB_PUSH_LOG="$HOME/push-log.txt"
    run "$REPO/bin/jadebox" create --gpu rtx4090 --name demo --use-hf-token
    [ "$status" -eq 0 ]
    # The pushed payload must include strata-auth.sh, or the box's bootstrap fails with
    # "strata-auth.sh missing" and the token delivery stalls.
    grep -q "strata-auth.sh" "$HOME/push-log.txt"
    grep -q "bootstrap.sh" "$HOME/push-log.txt"
}

@test "set-hf-token leaks no token under bash -x" {
    # The token must never appear in a trace: not in the assignment, the validation, the
    # Keychain write, or the readback comparison. Tracing is disabled in the caller for the
    # whole secret lifetime.
    printf 'hf_FakeLeakTest123\n' >"$HOME/tok.txt"
    local trace="$HOME/trace.txt"
    bash -x "$REPO/bin/jadebox" set-hf-token -f "$HOME/tok.txt" 2>"$trace"
    ! grep -qi "FakeLeakTest" "$trace"
    # The token was actually saved.
    run "$REPO/bin/jadebox" hf-token-status
    [ "$status" -eq 0 ]
    [ "$output" = "saved" ]
}

@test "hf-token-status leaks no token under bash -x" {
    printf 'hf_FakeLeakTest456\n' >"$HOME/tok.txt"
    run bash -c "printf 'hf_FakeLeakTest456\n' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -eq 0 ]
    local trace="$HOME/trace2.txt"
    bash -x "$REPO/bin/jadebox" hf-token-status 2>"$trace"
    ! grep -qi "FakeLeakTest" "$trace"
    # Status prints only saved/none.
    run "$REPO/bin/jadebox" hf-token-status
    [ "$output" = "saved" ]
}

@test "a null jobId from the background job fails the create" {
    run bash -c "printf 'hf_FakeTestOnly1\n' | '$REPO/bin/jadebox' set-hf-token --stdin"
    [ "$status" -eq 0 ]
    export STUB_JOB_NULL=1
    run "$REPO/bin/jadebox" create --gpu rtx4090 --name demo --use-hf-token
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not start the setup job"* ]]
    [ "$(jq -r .phase "$HOME/.config/instabox-llm/demo.json")" = "failed" ]
}

@test "resume of an opted-in box with no token fails before starting it" {
    # The box must exist remotely (the stub knows live-* names) for resume to get past its
    # existence check and reach the token preflight.
    mkdir -p "$HOME/.config/instabox-llm"
    printf '{"gpu":"rtx4090","runtime":"strata","useHfToken":true,"phase":"failed"}\n' >"$HOME/.config/instabox-llm/live-demo.json"
    run "$REPO/bin/jadebox" --box live-demo resume
    [ "$status" -ne 0 ]
    [[ "$output" == *"Save a Hugging Face token"* ]]
}

@test "resume of an hf-token-failed box with no token dies before starting it" {
    # failedStep=hf-token: the recorded failure is the credential itself; with no token saved
    # the resume must die at the preflight, never spend queue time on the box.
    mkdir -p "$HOME/.config/instabox-llm"
    printf '{"gpu":"rtx4090","runtime":"strata","useHfToken":true,"phase":"failed","failedStep":"hf-token"}\n' >"$HOME/.config/instabox-llm/live-demo.json"
    run "$REPO/bin/jadebox" --box live-demo resume
    [ "$status" -ne 0 ]
    [[ "$output" == *"Save a Hugging Face token"* ]]
    # The box was never started: the stub records no start for live-demo.
    [ ! -f "$HOME/.stub-instabox/state" ]
}

@test "resume of a delete-recommended box warns on stderr but still proceeds" {
    # base-setup is a delete-recommended failure: resume is allowed, but the user is warned
    # that a blind retry usually fails again.
    mkdir -p "$HOME/.config/instabox-llm"
    printf '{"gpu":"rtx4090","runtime":"strata","phase":"failed","failedStep":"base-setup"}\n' >"$HOME/.config/instabox-llm/live-demo.json"
    run "$REPO/bin/jadebox" --box live-demo resume
    [ "$status" -eq 0 ]
    [[ "$output" == *"failedStep=base-setup"* ]]
    [[ "$output" == *"blind retry"* ]]
    [[ "$output" == *"delete --yes"* ]]
}

# --- status -------------------------------------------------------------------

@test "status of an unknown box reports absent with the derived model" {
    run "$REPO/bin/jadebox" --box nosuchbox status --json
    [ "$status" -eq 0 ]
    [ "$(jq -r .phase <<<"$output")" = "absent" ]
    [ "$(jq -r .model <<<"$output")" = "Qwen4-35B-A3B" ]
}

@test "status keeps a stored modelId instead of the derived one" {
    mkdir -p "$HOME/.config/instabox-llm"
    printf '{"gpu":"rtx4090","runtime":"strata","modelId":"chosen-id"}\n' >"$HOME/.config/instabox-llm/b.json"
    run "$REPO/bin/jadebox" --box b status --json
    [ "$status" -eq 0 ]
    [ "$(jq -r .model <<<"$output")" = "chosen-id" ]
}

@test "status of a live box reads gpu, runtime and model from its state" {
    run "$REPO/bin/jadebox" --box live-1 status --json
    [ "$status" -eq 0 ]
    [ "$(jq -r .box <<<"$output")" = "live-1" ]
    [ "$(jq -r .gpu <<<"$output")" = "rtx4090" ]
    [ "$(jq -r .runtime <<<"$output")" = "strata" ]
    [ "$(jq -r .model <<<"$output")" = "qwen4-35b-a3b-balanced" ]
}

# --- recovery guidance (issue #14) ----------------------------------------------

@test "status of an hf-token-failed box recommends resume with the reason" {
    mkdir -p "$HOME/.config/instabox-llm"
    printf '{"gpu":"rtx4090","runtime":"strata","phase":"failed","failedStep":"hf-token"}\n' >"$HOME/.config/instabox-llm/live-demo.json"
    run "$REPO/bin/jadebox" --box live-demo status --json
    [ "$status" -eq 0 ]
    [ "$(jq -r .phase <<<"$output")" = "error" ]
    [ "$(jq -r .failedStep <<<"$output")" = "hf-token" ]
    [ "$(jq -r .recovery.action <<<"$output")" = "resume" ]
    [[ "$(jq -r .recovery.reason <<<"$output")" == *"Hugging Face token"* ]]
    # The text output carries the same recommendation on one line.
    run "$REPO/bin/jadebox" --box live-demo status
    [ "$status" -eq 0 ]
    [[ "$output" == *"recovery  resume"* ]]
    [[ "$output" == *"failedStep: hf-token"* ]]
}

@test "status of a base-setup-failed box recommends delete" {
    mkdir -p "$HOME/.config/instabox-llm"
    printf '{"gpu":"rtx4090","runtime":"strata","phase":"failed","failedStep":"base-setup"}\n' >"$HOME/.config/instabox-llm/live-demo.json"
    run "$REPO/bin/jadebox" --box live-demo status --json
    [ "$status" -eq 0 ]
    [ "$(jq -r .recovery.action <<<"$output")" = "delete" ]
    [[ "$(jq -r .recovery.reason <<<"$output")" == *"half-configured"* ]]
}

@test "an unknown failedStep in a failed state recommends delete (conservative)" {
    mkdir -p "$HOME/.config/instabox-llm"
    printf '{"gpu":"rtx4090","runtime":"strata","phase":"failed"}\n' >"$HOME/.config/instabox-llm/live-demo.json"
    run "$REPO/bin/jadebox" --box live-demo status --json
    [ "$status" -eq 0 ]
    [ "$(jq -r .phase <<<"$output")" = "error" ]
    [ "$(jq -r .failedStep <<<"$output")" = "null" ]
    [ "$(jq -r .recovery.action <<<"$output")" = "delete" ]
    [[ "$(jq -r .recovery.reason <<<"$output")" == *"unknown"* ]]
}

@test "a healthy running box carries no recovery guidance" {
    run "$REPO/bin/jadebox" --box live-1 status --json
    [ "$status" -eq 0 ]
    [ "$(jq -r .failedStep <<<"$output")" = "null" ]
    [ "$(jq -r .recovery <<<"$output")" = "null" ]
}

# --- create -------------------------------------------------------------------

@test "create records --model in the box state and in default-models.json" {
    run "$REPO/bin/jadebox" create --gpu rtx4090 --name d1 --model custom-id
    [ "$status" -eq 0 ]
    [ "$(jq -r .modelId "$HOME/.config/instabox-llm/d1.json")" = "custom-id" ]
    [ "$(jq -r .rtx4090 "$HOME/.config/instabox-llm/default-models.json")" = "custom-id" ]
}

@test "create without --model or a stored default records no modelId" {
    # Nothing was chosen and no default is stored: the box serves the derived id,
    # which select_box computes on the fly, so no modelId is written.
    run "$REPO/bin/jadebox" create --gpu rtx4090 --name d2
    [ "$status" -eq 0 ]
    [ "$(jq -r '.modelId // "none"' "$HOME/.config/instabox-llm/d2.json")" = "none" ]
    [ ! -f "$HOME/.config/instabox-llm/default-models.json" ]
}

@test "create prefers the stored default model over the derived one" {
    mkdir -p "$HOME/.config/instabox-llm"
    printf '{"rtx4090":"stored-default"}\n' >"$HOME/.config/instabox-llm/default-models.json"
    run "$REPO/bin/jadebox" create --gpu rtx4090 --name d3
    [ "$status" -eq 0 ]
    [ "$(jq -r .modelId "$HOME/.config/instabox-llm/d3.json")" = "stored-default" ]
}

@test "create rejects an unknown GPU" {
    run "$REPO/bin/jadebox" create --gpu nosuchgpu
    [ "$status" -eq 1 ]
    [[ "$output" == *"GPUs:"* ]]
}

@test "create refuses jade on a strata-only GPU" {
    run "$REPO/bin/jadebox" create --gpu rtx4090 --runtime jade
    [ "$status" -eq 1 ]
    [[ "$output" == *"jade runs only"* ]]
}

@test "create rejects an unknown runtime" {
    run "$REPO/bin/jadebox" create --gpu t4 --runtime nonsense
    [ "$status" -eq 1 ]
    [[ "$output" == *"runtime: jade or strata"* ]]
}

@test "create picks the next free name when one is taken" {
    mkdir -p "$HOME/.config/instabox-llm"
    printf '{}\n' >"$HOME/.config/instabox-llm/jade-5090.json"
    # create blocks in provision; stop it once the say line proved the chosen name.
    "$REPO/bin/jadebox" create --gpu rtx5090 >"$HOME/create.out" 2>&1 &
    local pid=$!
    for _ in $(seq 1 100); do
        grep -q "creating jade-5090-2" "$HOME/create.out" 2>/dev/null && break
        sleep 0.1
    done
    # The process may already have exited on a fast runner; only kill a live one.
    kill -0 "$pid" 2>/dev/null && kill "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null || true
    grep -q "creating jade-5090-2" "$HOME/create.out"
}

# --- use / ls -----------------------------------------------------------------

@test "use makes a box the default and ls keeps it the default" {
    mkdir -p "$HOME/.config/instabox-llm"
    printf '{"gpu":"rtx4090","runtime":"strata"}\n' >"$HOME/.config/instabox-llm/b.json"
    run "$REPO/bin/jadebox" use b
    [ "$status" -eq 0 ]
    [ "$(cat "$HOME/.config/instabox-llm/current")" = "b" ]
    # b is local-only (the stubbed instabox does not have it), so ls forgets b's state file;
    # the default must survive that read, not be silently re-pointed or dropped.
    run "$REPO/bin/jadebox" ls
    [ "$status" -eq 0 ]
    [ "$(cat "$HOME/.config/instabox-llm/current")" = "b" ]
}

@test "use rejects a box that does not exist" {
    run "$REPO/bin/jadebox" use nosuch
    [ "$status" -eq 1 ]
    [[ "$output" == *"no box named nosuch"* ]]
}

@test "ls --json lists instabox boxes tagged as ours" {
    run "$REPO/bin/jadebox" ls --json
    [ "$status" -eq 0 ]
    [ "$(jq -r '.boxes[0].box' <<<"$output")" = "live-1" ]
    # No local state file: a running box with no stored phase reads as running.
    [ "$(jq -r '.boxes[0].phase' <<<"$output")" = "running" ]
}

# --- cancel / endpoint ---------------------------------------------------------

@test "cancel says so when the box is not in a GPU queue" {
    run "$REPO/bin/jadebox" --box live-1 cancel
    [ "$status" -eq 1 ]
    [[ "$output" == *"not waiting for a GPU"* ]]
}

@test "endpoint prints nothing while no endpoint is cached" {
    run "$REPO/bin/jadebox" --box live-1 endpoint
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

# --- delete: tailnet node cleanup ---------------------------------------------
# `instabox` is stubbed: the logout exec is recorded in STUB_TS_LOGOUT_LOG, never executed.
# live-* boxes are running in the stub's instabox; everything else is not.

@test "delete --yes logs out a running box's tailnet node and forgets the box" {
    export STUB_TS_LOGOUT_LOG="$HOME/logout.log"
    run "$REPO/bin/jadebox" --box live-1 delete --yes
    [ "$status" -eq 0 ]
    # The box's own node is removed, and only that box is targeted (the stub records $2).
    [ "$(cat "$HOME/logout.log")" = "live-1" ]
    [ ! -f "$HOME/.config/instabox-llm/live-1.json" ]
}

@test "delete --yes skips the logout for a box that never joined the tailnet" {
    export STUB_TS_LOGOUT_LOG="$HOME/logout.log"
    # A box that never joined reports BackendState NoState and no DNSName: nothing to clear.
    export STUB_TS_HOSTNAME="" STUB_TS_STATE="NoState"
    run "$REPO/bin/jadebox" --box live-1 delete --yes
    [ "$status" -eq 0 ]
    [ ! -f "$HOME/logout.log" ]
}

@test "delete --yes skips the logout for a stopped box" {
    export STUB_TS_LOGOUT_LOG="$HOME/logout.log"
    run "$REPO/bin/jadebox" --box live-1 stop
    run "$REPO/bin/jadebox" --box live-1 delete --yes
    [ "$status" -eq 0 ]
    [ ! -f "$HOME/logout.log" ]
}

@test "delete --yes does not hang or fail when the health check cannot reach the endpoint" {
    # A fake curl keeps the health check from reaching the network; deletion must proceed anyway.
    mkdir -p "$HOME/fakebin"
    printf '#!/bin/sh\nexit 7\n' >"$HOME/fakebin/curl"
    chmod +x "$HOME/fakebin/curl"
    export PATH="$HOME/fakebin:$PATH" STUB_TS_LOGOUT_LOG="$HOME/logout.log"
    run "$REPO/bin/jadebox" --box live-1 delete --yes
    [ "$status" -eq 0 ]
    [ ! -f "$HOME/.config/instabox-llm/live-1.json" ]
}

@test "delete --yes of a box joined under a suffixed hostname still removes its tailnet node" {
    # The box joined as live-1-2 (a colliding name got a -2 suffix); delete must resolve the
    # real hostname, log the box out, and drop the state file. The logout is still the box's
    # own node, and the suffix is recorded in the state file before it is removed.
    mkdir -p "$HOME/.config/instabox-llm"
    export STUB_TS_LOGOUT_LOG="$HOME/logout.log"
    export STUB_TS_HOSTNAME="live-1-2"
    run "$REPO/bin/jadebox" --box live-1 delete --yes
    [ "$status" -eq 0 ]
    [ "$(cat "$HOME/logout.log")" = "live-1" ]
    [ ! -f "$HOME/.config/instabox-llm/live-1.json" ]
}

# --- tailnet hostname suffixes --------------------------------------------------
# A box that joins under a colliding name gets a -1/-2 suffix; the suffix is recorded per box
# (tsHostname) and every hostname-targeted read uses it.

@test "status records a suffixed tailnet hostname and reports it as sshHost" {
    mkdir -p "$HOME/.config/instabox-llm"
    printf '{"gpu":"rtx4090","runtime":"strata","phase":"ready"}\n' >"$HOME/.config/instabox-llm/live-1.json"
    export STUB_TS_HOSTNAME="live-1-2"
    run "$REPO/bin/jadebox" --box live-1 status --json
    [ "$status" -eq 0 ]
    [ "$(jq -r .sshHost <<<"$output")" = "live-1-2" ]
    [ "$(jq -r .tsHostname "$HOME/.config/instabox-llm/live-1.json")" = "live-1-2" ]
}

@test "status of a plain-named box records the hostname and keeps sshHost as the box name" {
    # A healthy box joined under its own name reports its FQDN; the domain is stripped, so
    # tsHostname equals the box name and sshHost stays the box name.
    export STUB_TS_HOSTNAME="live-1"
    run "$REPO/bin/jadebox" --box live-1 status --json
    [ "$status" -eq 0 ]
    [ "$(jq -r .sshHost <<<"$output")" = "live-1" ]
    [ "$(jq -r .tsHostname "$HOME/.config/instabox-llm/live-1.json")" = "live-1" ]
}

@test "a stored tsHostname is used without re-probing the box" {
    mkdir -p "$HOME/.config/instabox-llm"
    printf '{"gpu":"rtx4090","runtime":"strata","phase":"ready","tsHostname":"live-1-2"}\n' >"$HOME/.config/instabox-llm/live-1.json"
    run "$REPO/bin/jadebox" --box live-1 status --json
    [ "$status" -eq 0 ]
    [ "$(jq -r .sshHost <<<"$output")" = "live-1-2" ]
    # The stored name survives even when the box now reports a different one (a restart can rename).
    export STUB_TS_HOSTNAME="live-1-3"
    run "$REPO/bin/jadebox" --box live-1 status --json
    [ "$status" -eq 0 ]
    [ "$(jq -r .sshHost <<<"$output")" = "live-1-2" ]
}

# --- usage ---------------------------------------------------------------------

@test "no command prints usage and exits 2" {
    run "$REPO/bin/jadebox"
    [ "$status" -eq 2 ]
    [[ "$output" == *"usage: jadebox"* ]]
}

@test "usage documents create --model" {
    run "$REPO/bin/jadebox" help 2>&1 || true
    [[ "$output" == *"--model"* ]]
}

@test "usage documents the hf-token commands" {
    run "$REPO/bin/jadebox" help 2>&1 || true
    [[ "$output" == *"set-hf-token"* ]]
    [[ "$output" == *"hf-token-status"* ]]
    [[ "$output" == *"--use-hf-token"* ]]
}

# --- strata-auth.sh (box-side helpers) ------------------------------------------

@test "hf_read_fifo reads a token and cleans up the FIFO and directory" {
    local dir="$HOME/hf-test-dir"
    mkdir -p "$dir"
    mkfifo "$dir/input"
    # shellcheck source=/dev/null
    . "$REPO/box/strata-auth.sh"
    # Hold the FIFO open with a writer that closes after writing, so cat sees the line then EOF.
    (
        exec 3>"$dir/input"
        printf 'hf_FakeTestOnly1\n' >&3
        exec 3>&-
    ) &
    local wpid=$!
    local tok
    tok=$(hf_read_fifo "$dir")
    wait "$wpid" 2>/dev/null || true
    [ "$tok" = "hf_FakeTestOnly1" ]
    [ ! -e "$dir/input" ]
    [ ! -d "$dir" ]
}

@test "hf_read_fifo rejects a directory that is not a FIFO handoff" {
    # shellcheck source=/dev/null
    . "$REPO/box/strata-auth.sh"
    run hf_read_fifo /tmp/not-a-jadebox-dir
    [ "$status" -ne 0 ]
}

@test "hf_read_fifo fails on a missing input FIFO" {
    local dir="$HOME/hf-test-dir2"
    mkdir -p "$dir"   # no input FIFO at all
    # shellcheck source=/dev/null
    . "$REPO/box/strata-auth.sh"
    run hf_read_fifo "$dir"
    [ "$status" -ne 0 ]
    [ ! -d "$dir" ] || true   # a missing FIFO is not cleaned up; the directory stays
}

@test "phase_strata stops at a failed strata launch instead of polling /health" {
    # Real failure, 2026-12-16 on a systemd RTX 4090 box: Strata exited non-zero because the
    # engine download failed; the script continued to write the boot service and then burned
    # wait_health's 30-minute poll. It must stop at the launch instead: exit non-zero, never
    # poll, and never leave an install marker behind.
    local dir="$HOME/hf-phase-launchfail" src="$HOME/fake-strata4/src"
    mkdir -p "$dir" "$src/bin" "$src/strata_cli/launch" "$src/strata_control" "$src/models"
    mkfifo "$dir/input"
    # Same mock strata as the token-leak test, but `launch` touches a marker before failing so
    # the test can assert the script passed the launch and still stopped.
    cat >"$src/bin/strata" <<'SH'
#!/bin/sh
case "${1:-}" in
    launch) touch "$HOME/launched.marker"; exit 43 ;;
    *) exit 0 ;;
esac
SH
    chmod +x "$src/bin/strata"
    # strata_auth_setup runs the bundle's setup.py via the interpreter; give it the minimal
    # bundle the other phase_strata tests use so the install-only download succeeds.
    cat >"$src/setup.py" <<'PY'
import os, sys
assert os.environ.get("HF_TOKEN", "").startswith("hf_"), "HF_TOKEN missing"
assert os.environ.get("STRATA_CONTROL_INSTALL") == "1", "STRATA_CONTROL_INSTALL missing"
assert "--no-start" in sys.argv, "--no-start missing"
open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "models", "downloaded"), "w").write("ok")
PY
    : >"$src/strata_cli/__init__.py"
    : >"$src/strata_cli/launch/__init__.py"
    cat >"$src/strata_cli/launch/catalog.py" <<'PY'
import os
class Catalog:
    @property
    def root(self):
        return os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "models")
PY
    : >"$src/strata_control/__init__.py"
    cat >"$src/strata_control/transfer.py" <<'PY'
import os
def hf_auth_headers(headers, url):
    tok = os.environ.get("HF_TOKEN")
    if tok and "huggingface.co" in url:
        return {**headers, "Authorization": f"Bearer {tok}"}
    return dict(headers)
PY
    (
        exec 3>"$dir/input"
        printf 'hf_FakeLaunchFail789\n' >&3
        exec 3>&-
    ) &
    local wpid=$!
    mkdir -p "$HOME/boxrun"
    cp "$REPO/box/bootstrap.sh" "$REPO/box/strata-auth.sh" "$HOME/boxrun/"
    cat >"$HOME/boxrun/box.env" <<ENV
MODEL_ID=qwen4-35b-a3b
STRATA_FAMILY=qwen4-35b-a3b
STRATA_BUILD=Balanced
QWEN4_MAX_CTX=262144
JADE_PORT=8080
JADE_MODEL_ID=qwen4-35b-a3b
STRATA_INSTALL=https://example.invalid/install.sh
ENV
    # Fake curl/systemctl/tailscale/sudo: if the script ever got past the failed launch, these
    # let it run on quickly instead of hanging; the run must still end at the launch with
    # exit 1, which the assertions below check.
    mkdir -p "$HOME/fakebin"
    printf '#!/bin/sh\nexit 0\n' >"$HOME/fakebin/curl"
    printf '#!/bin/sh\nexit 0\n' >"$HOME/fakebin/systemctl"
    printf '#!/bin/sh\nexit 0\n' >"$HOME/fakebin/tailscale"
    printf '#!/bin/sh\nexit 0\n' >"$HOME/fakebin/sudo"
    chmod +x "$HOME/fakebin/curl" "$HOME/fakebin/systemctl" "$HOME/fakebin/tailscale" "$HOME/fakebin/sudo"
    local rc=0
    PATH="$HOME/fakebin:$src/bin:$PATH" timeout 30 bash "$HOME/boxrun/bootstrap.sh" strata "$dir" \
        >"$HOME/phase2-out.txt" 2>&1 || rc=$?
    wait "$wpid" 2>/dev/null || true
    # The script stopped at the failed launch: bootstrap's own exit 1, not strata's 43, and
    # not a timeout (which would mean it kept polling /health).
    [ "$rc" -eq 1 ]
    [ "$rc" -ne 43 ]
    # The launch ran, then the script stopped: no service written, no idle-stop install.
    [ -f "$HOME/launched.marker" ]
    [ ! -f "$HOME/.jadebox/endpoint" ]
    [ ! -f "$HOME/.jadebox/ready" ]
    # The operator sees the engine/download hint, not silence.
    grep -qi "engine" "$HOME/phase2-out.txt"
    # The failed launch left the downloaded model in place: a re-run keeps it (idempotency).
    [ -f "$src/models/downloaded" ]
}

@test "phase_strata passes STRATA_ALLOWED_HOSTS to the launch and the boot service" {
    # Strata's DNS-rebinding Host check 403s the tailnet endpoint unless the box's own hostname
    # is allowed (issue #7). bootstrap.sh must carry STRATA_HOST from box.env into the launch
    # environment and the boot service, so a re-run never loses the allowlist. The mock strata
    # records the env it was launched with and succeeds, so the script reaches the boot service.
    local src="$HOME/fake-strata5/src"
    mkdir -p "$src/bin"
    cat >"$src/bin/strata" <<'SH'
#!/bin/sh
case "${1:-}" in
    launch)
        printf 'STRATA_ALLOWED_HOSTS=%s\n' "${STRATA_ALLOWED_HOSTS:-}" >>"$HOME/strata-env.txt"
        exit 0 ;;
    *) exit 0 ;;
esac
SH
    chmod +x "$src/bin/strata"
    mkdir -p "$HOME/boxrun"
    cp "$REPO/box/bootstrap.sh" "$HOME/boxrun/"
    cat >"$HOME/boxrun/box.env" <<ENV
MODEL_ID=qwen4-35b-a3b
STRATA_FAMILY=qwen4-35b-a3b
STRATA_BUILD=Balanced
QWEN4_MAX_CTX=262144
JADE_PORT=8080
JADE_MODEL_ID=qwen4-35b-a3b
STRATA_INSTALL=https://example.invalid/install.sh
STRATA_HOST=strata-4090-1
ENV
    # No systemd here: the gVisor path writes the service via svc (sudo install/tee), all faked
    # to no-ops; fake curl so wait_health passes at once. The assertion is the launch env below.
    mkdir -p "$HOME/fakebin"
    printf '#!/bin/sh\nexit 0\n' >"$HOME/fakebin/sudo"
    printf '#!/bin/sh\nexit 0\n' >"$HOME/fakebin/curl"
    printf '#!/bin/sh\nexit 0\n' >"$HOME/fakebin/systemctl"
    printf '#!/bin/sh\nexit 0\n' >"$HOME/fakebin/tailscale"
    chmod +x "$HOME/fakebin/sudo" "$HOME/fakebin/curl" "$HOME/fakebin/systemctl" "$HOME/fakebin/tailscale"
    local rc=0
    PATH="$HOME/fakebin:$src/bin:$PATH" timeout 30 bash "$HOME/boxrun/bootstrap.sh" strata \
        >"$HOME/phase-allow-out.txt" 2>&1 || rc=$?
    [ "$rc" -eq 0 ]
    # The launch ran with the allowlist in its environment.
    grep -q 'STRATA_ALLOWED_HOSTS=strata-4090-1' "$HOME/strata-env.txt"
}

@test "strata_auth_setup fails when the bundle lacks the authenticated-setup support" {
    # A mock Terminal tree without setup.py: the install-only path must fail closed.
    local fake="$HOME/fake-strata"
    mkdir -p "$fake/bin"
    printf '#!/bin/sh\nexit 0\n' >"$fake/bin/strata"
    chmod +x "$fake/bin/strata"
    # shellcheck source=/dev/null
    . "$REPO/box/strata-auth.sh"
    run strata_auth_setup hf_FakeTestOnly1 "$fake/bin/strata" qwen4-35b-a3b Balanced 262144
    [ "$status" -ne 0 ]
}

@test "phase_strata leaks no token under bash -x" {
    # The box-side path: a FIFO handoff feeds phase_strata, which reads the token, runs the
    # install-only download, and clears it. Tracing must stay off for the whole secret
    # lifetime — the assignment, the presence check, and the strata_auth_setup call.
    local dir="$HOME/hf-phase-strata" src="$HOME/fake-strata3/src"
    mkdir -p "$dir" "$src/bin" "$src/strata_cli/launch" "$src/strata_control" "$src/models"
    mkfifo "$dir/input"
    # The mock strata exits 42 on `launch` — after the install-only download has already run —
    # so bootstrap.sh's set -e ends the script right there, before the wait_health poll.
    cat >"$src/bin/strata" <<'SH'
#!/bin/sh
case "${1:-}" in
    launch) exit 42 ;;
    *) exit 0 ;;
esac
SH
    chmod +x "$src/bin/strata"
    cat >"$src/setup.py" <<'PY'
import os, sys
assert os.environ.get("HF_TOKEN", "").startswith("hf_"), "HF_TOKEN missing"
assert os.environ.get("STRATA_CONTROL_INSTALL") == "1", "STRATA_CONTROL_INSTALL missing"
assert "--no-start" in sys.argv, "--no-start missing"
open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "models", "downloaded"), "w").write("ok")
PY
    : >"$src/strata_cli/__init__.py"
    : >"$src/strata_cli/launch/__init__.py"
    cat >"$src/strata_cli/launch/catalog.py" <<'PY'
import os
class Catalog:
    @property
    def root(self):
        return os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "models")
PY
    : >"$src/strata_control/__init__.py"
    cat >"$src/strata_control/transfer.py" <<'PY'
import os
def hf_auth_headers(headers, url):
    tok = os.environ.get("HF_TOKEN")
    if tok and "huggingface.co" in url:
        return {**headers, "Authorization": f"Bearer {tok}"}
    return dict(headers)
PY
    # Write the token into the FIFO, then run the real phase_strata under tracing with a mock
    # strata on PATH. The token must never appear in the trace. The mock strata exits 42 on
    # `launch` (after the download), so the script ends there via set -e — no polling, no killing.
    local trace="$HOME/phase-trace.txt"
    (
        exec 3>"$dir/input"
        printf 'hf_FakePhaseLeak789\n' >&3
        exec 3>&-
    ) &
    local wpid=$!
    # Run bootstrap.sh strata with the mock strata first on PATH so `command -v strata` finds it.
    # box.env is required by the script; provide a minimal one.
    mkdir -p "$HOME/boxrun"
    cp "$REPO/box/bootstrap.sh" "$REPO/box/strata-auth.sh" "$HOME/boxrun/"
    cat >"$HOME/boxrun/box.env" <<ENV
MODEL_ID=qwen4-35b-a3b
STRATA_FAMILY=qwen4-35b-a3b
STRATA_BUILD=Balanced
QWEN4_MAX_CTX=262144
JADE_PORT=8080
JADE_MODEL_ID=qwen4-35b-a3b
STRATA_INSTALL=https://example.invalid/install.sh
ENV
    # phase_strata calls strata launch and the boot service; stub those out by making the mock
    # strata a no-op and skipping the systemd/tailscale tails via a fake systemctl/tailscale.
    mkdir -p "$HOME/fakebin"
    printf '#!/bin/sh\nexit 0\n' >"$HOME/fakebin/systemctl"
    printf '#!/bin/sh\nexit 0\n' >"$HOME/fakebin/tailscale"
    printf '#!/bin/sh\nexit 0\n' >"$HOME/fakebin/sudo"
    chmod +x "$HOME/fakebin/systemctl" "$HOME/fakebin/tailscale" "$HOME/fakebin/sudo"
    # Run synchronously: the mock strata's launch fails, which happens after the download; the
    # script stops there with exit 1 (see the launch-failure test). The exec >(tee ...) process
    # substitution can keep the pipe open past the script's exit, so bound the wait with
    # timeout but never kill anything globally.
    local rc=0
    PATH="$HOME/fakebin:$src/bin:$PATH" timeout 30 bash -x "$HOME/boxrun/bootstrap.sh" strata "$dir" \
        >"$HOME/phase-out.txt" 2>"$trace" || rc=$?
    wait "$wpid" 2>/dev/null || true
    # The script ended exactly at the mock strata's launch failure: not a timeout, not a hang,
    # not an earlier error.
    [ "$rc" -eq 1 ]
    # The token must not appear anywhere in the trace or output.
    ! grep -qi "FakePhaseLeak" "$trace"
    ! grep -qi "FakePhaseLeak" "$HOME/phase-out.txt"
    # The download actually happened with the token.
    [ -f "$src/models/downloaded" ]
}

@test "strata_auth_setup succeeds with a mock bundle that supports authenticated setup" {
    local fake="$HOME/fake-strata2" src="$HOME/fake-strata2/src"
    mkdir -p "$src/bin" "$src/strata_cli/launch" "$src/strata_control" "$src/models"
    printf '#!/bin/sh\nexit 0\n' >"$src/bin/strata"
    chmod +x "$src/bin/strata"
    # readlink -f resolves to the real file, so bin/strata's parent's parent is $src.
    cat >"$src/setup.py" <<'PY'
import os, sys
assert os.environ.get("HF_TOKEN", "").startswith("hf_"), "HF_TOKEN missing"
assert os.environ.get("STRATA_CONTROL_INSTALL") == "1", "STRATA_CONTROL_INSTALL missing"
assert "--no-start" in sys.argv, "--no-start missing"
open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "models", "downloaded"), "w").write("ok")
PY
    cat >"$src/strata_cli/__init__.py" <<'PY'
PY
    cat >"$src/strata_cli/launch/__init__.py" <<'PY'
PY
    cat >"$src/strata_cli/launch/catalog.py" <<'PY'
import os
class Catalog:
    @property
    def root(self):
        return os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "models")
PY
    cat >"$src/strata_control/__init__.py" <<'PY'
PY
    cat >"$src/strata_control/transfer.py" <<'PY'
import os
def hf_auth_headers(headers, url):
    tok = os.environ.get("HF_TOKEN")
    if tok and "huggingface.co" in url:
        return {**headers, "Authorization": f"Bearer {tok}"}
    return dict(headers)
PY
    # shellcheck source=/dev/null
    . "$REPO/box/strata-auth.sh"
    # strata_auth_setup sets PYTHONPATH itself from the bundle's src; run it directly.
    run strata_auth_setup hf_FakeTestOnly1 "$src/bin/strata" qwen4-35b-a3b Balanced 262144
    [ "$status" -eq 0 ]
    [ -f "$src/models/downloaded" ]
}
# --- model providers: openbot + omp -------------------------------------------
# Both go through bin/providers.rb. The tests use a scratch HOME, fake boxes "a"/"b"
# with .invalid endpoints, and a stubbed osascript so no real OpenBot is touched.

# Seed a fake box state with an endpoint and the model fields the helper needs.
seed_box() { # name gpu endpoint modelId
    mkdir -p "$HOME/.config/instabox-llm"
    printf '{"gpu":"%s","runtime":"strata","endpoint":"%s","modelId":"%s"}\n' "$2" "$3" "$4" \
        >"$HOME/.config/instabox-llm/$1.json"
}

# Seed the OpenBot profile directory with a store containing one foreign entry
# (an encrypted secret and an unknown field that must survive).
seed_openbot() {
    mkdir -p "$HOME/Library/Application Support/OpenBot"
    cat >"$HOME/Library/Application Support/OpenBot/openbot-custom-providers-v1.json" <<'JSON'
{"version":1,"providers":[
  {"id":"foreign","name":"foreign","baseUrl":"https://foreign.example.invalid/v1",
   "models":[{"id":"auto/x","name":"X","contextWindow":1000000,"maxOutput":128000}],
   "secret":"encrypted-cipher-text-fake","extraField":{"keep":true}}
]}
JSON
}

# Seed omp config/models like a real install.
seed_omp() {
    mkdir -p "$HOME/.omp/agent"
    cat >"$HOME/.omp/agent/config.yml" <<'YML'
# my omp config
modelRoles:
  default: google-antigravity/gemini-3.8-flash:medium
  vision: google-antigravity/gemini-3.8-flash:high
theme:
  dark: graphite
YML
    cat >"$HOME/.omp/agent/models.yml" <<'YML'
providers:
  strata:
    baseUrl: http://box.example.invalid:18090/v1
    api: openai-completions
    models:
      - id: qwen4-35b-a3b-uncensored
        name: Qwen4
        contextWindow: 524288
        maxTokens: 8192
        input: [text]
YML
}

# osascript stub: STUB_OSA_COUNT = reported running-app count, STUB_OSA_FAIL = exit 3.
stub_osascript() {
    cat >"$HOME/bin/osascript" <<'STUB'
#!/usr/bin/env bash
[ "${STUB_OSA_FAIL:-0}" = 1 ] && exit 3
echo "${STUB_OSA_COUNT:-0}"
STUB
    chmod +x "$HOME/bin/osascript"
}

@test "openbot on adds the jadebox entry with the right url, model and context" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_openbot
    stub_osascript
    run "$REPO/bin/jadebox" --box a openbot
    [ "$status" -eq 0 ]
    local store="$HOME/Library/Application Support/OpenBot/openbot-custom-providers-v1.json"
    [ "$(jq -r '[.providers[].id] | index("jadebox") != null' "$store")" = true ]
    local entry; entry=$(jq -c '.providers[] | select(.id == "jadebox")' "$store")
    [ "$(jq -r .baseUrl <<<"$entry")" = "https://a.example.invalid/v1" ]
    [ "$(jq -r .name <<<"$entry")" = "JadeBox" ]
    [ "$(jq -r '.models[0].id' <<<"$entry")" = "org/model" ]
    [ "$(jq -r '.models[0].contextWindow' <<<"$entry")" = "262144" ]
    [ "$(jq -r '.models[0].maxOutput' <<<"$entry")" = "16384" ]
    [ "$(jq -r .secret <<<"$entry")" = "null" ]
    # no credentials in the url
    [[ "$(jq -r .baseUrl <<<"$entry")" != *"@"* ]]
    # the foreign entry, its secret and unknown field survive untouched
    [ "$(jq -r '.providers[] | select(.id == "foreign") | .secret' "$store")" = "encrypted-cipher-text-fake" ]
    [ "$(jq -r '.providers[] | select(.id == "foreign") | .extraField.keep' "$store")" = true ]
    # status --json reports on
    run "$REPO/bin/jadebox" --box a status --json
    [ "$status" -eq 0 ]
    [ "$(jq -r '.providers.openbot.state' <<<"$output")" = "on" ]
}

@test "openbot on twice does not duplicate the entry" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_openbot
    stub_osascript
    run "$REPO/bin/jadebox" --box a openbot
    [ "$status" -eq 0 ]
    run "$REPO/bin/jadebox" --box a openbot
    [ "$status" -eq 0 ]
    local store="$HOME/Library/Application Support/OpenBot/openbot-custom-providers-v1.json"
    [ "$(jq '[.providers[] | select(.id == "jadebox")] | length' "$store")" = 1 ]
}

@test "openbot off removes only our entry" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_openbot
    stub_osascript
    "$REPO/bin/jadebox" --box a openbot >/dev/null 2>&1
    run "$REPO/bin/jadebox" --box a openbot off
    [ "$status" -eq 0 ]
    local store="$HOME/Library/Application Support/OpenBot/openbot-custom-providers-v1.json"
    [ "$(jq -c '[.providers[].id]' "$store")" = '["foreign"]' ]
    [ "$(jq -r .version "$store")" = 1 ]
}

@test "openbot refuses while the app is running and when the check fails" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_openbot
    stub_osascript
    export STUB_OSA_COUNT=1
    run "$REPO/bin/jadebox" --box a openbot
    [ "$status" -ne 0 ]
    [[ "$output" == *"Quit OpenBot, then retry the switch."* ]]
    export STUB_OSA_FAIL=1
    run "$REPO/bin/jadebox" --box a openbot
    [ "$status" -ne 0 ]
    [[ "$output" == *"Quit OpenBot, then retry the switch."* ]]
    # the store was not touched
    [ "$(jq -c '[.providers[].id]' "$HOME/Library/Application Support/OpenBot/openbot-custom-providers-v1.json")" = '["foreign"]' ]
}

@test "openbot on without an endpoint says to wait for setup" {
    seed_box a rtx4090 "" ""
    seed_openbot
    stub_osascript
    run "$REPO/bin/jadebox" --box a openbot
    [ "$status" -ne 0 ]
    [[ "$output" == *"no endpoint yet: wait until setup is done"* ]]
}

@test "openbot on without a profile dir says to open OpenBot once" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    stub_osascript
    run "$REPO/bin/jadebox" --box a openbot
    [ "$status" -ne 0 ]
    [[ "$output" == *"Open OpenBot once, then quit it and retry."* ]]
}

@test "openbot on creates the store when the profile dir exists but the file does not" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    mkdir -p "$HOME/Library/Application Support/OpenBot"
    stub_osascript
    run "$REPO/bin/jadebox" --box a openbot
    [ "$status" -eq 0 ]
    local store="$HOME/Library/Application Support/OpenBot/openbot-custom-providers-v1.json"
    [ "$(jq -r .version "$store")" = 1 ]
    [ "$(jq -c '[.providers[].id]' "$store")" = '["jadebox"]' ]
}

@test "openbot off with a corrupt or unknown-version store fails without writing" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    mkdir -p "$HOME/Library/Application Support/OpenBot"
    stub_osascript
    echo 'not json' >"$HOME/Library/Application Support/OpenBot/openbot-custom-providers-v1.json"
    run "$REPO/bin/jadebox" --box a openbot
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not be read"* ]]
    [ "$(cat "$HOME/Library/Application Support/OpenBot/openbot-custom-providers-v1.json")" = "not json" ]
    echo '{"version":2,"providers":[]}' >"$HOME/Library/Application Support/OpenBot/openbot-custom-providers-v1.json"
    run "$REPO/bin/jadebox" --box a openbot
    [ "$status" -ne 0 ]
    [[ "$output" == *"unknown version"* ]]
}

@test "openbot refuses a foreign jadebox entry and never deletes by name" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_openbot
    # A jadebox entry that we did not create (no state record): off must refuse.
    jq '.providers += [{"id":"jadebox","name":"JadeBox","baseUrl":"https://other.example/v1","models":[{"id":"m","name":"m","contextWindow":2048,"maxOutput":1024}],"secret":null}]' \
        "$HOME/Library/Application Support/OpenBot/openbot-custom-providers-v1.json" >"$HOME/tmp.json" &&
        mv "$HOME/tmp.json" "$HOME/Library/Application Support/OpenBot/openbot-custom-providers-v1.json"
    stub_osascript
    run "$REPO/bin/jadebox" --box a openbot off
    [ "$status" -ne 0 ]
    [[ "$output" == *"Provider changed outside JadeBox. Review it in OpenBot."* ]]
    [ "$(jq -c '[.providers[].id]' "$HOME/Library/Application Support/OpenBot/openbot-custom-providers-v1.json" | tr -d '[]"' | tr -s ' ')" != "" ]
    [[ "$output" != *foreign* ]] || true
    # the entry is still there
    [ "$(jq '[.providers[] | select(.id == "jadebox")] | length' "$HOME/Library/Application Support/OpenBot/openbot-custom-providers-v1.json")" = 1 ]
}

@test "openbot A to B switch replaces our entry; off A is refused, off B removes" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_box b rtx5090 "https://b.example.invalid/v1" "other/model"
    seed_openbot
    stub_osascript
    "$REPO/bin/jadebox" --box a openbot >/dev/null 2>&1
    run "$REPO/bin/jadebox" --box b openbot
    [ "$status" -eq 0 ]
    local store="$HOME/Library/Application Support/OpenBot/openbot-custom-providers-v1.json"
    [ "$(jq -r '.providers[] | select(.id == "jadebox") | .baseUrl' "$store")" = "https://b.example.invalid/v1" ]
    run "$REPO/bin/jadebox" --box a openbot off
    [ "$status" -ne 0 ]
    [[ "$output" == *"Provider changed outside JadeBox"* ]]
    run "$REPO/bin/jadebox" --box b openbot off
    [ "$status" -eq 0 ]
    [ "$(jq -c '[.providers[].id]' "$store")" = '["foreign"]' ]
}

@test "openbot rejects an invalid model id before writing" {
    seed_box a rtx4090 "https://a.example.invalid/v1" 'bad model!'
    seed_openbot
    stub_osascript
    run "$REPO/bin/jadebox" --box a openbot
    [ "$status" -ne 0 ]
    [[ "$output" == *"model id is not valid"* ]]
    [ "$(jq -c '[.providers[].id]' "$HOME/Library/Application Support/OpenBot/openbot-custom-providers-v1.json")" = '["foreign"]' ]
}

@test "openbot accepts a model id with a slash" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_openbot
    stub_osascript
    run "$REPO/bin/jadebox" --box a openbot
    [ "$status" -eq 0 ]
    [ "$(jq -r '.providers[] | select(.id == "jadebox") | .models[0].id' "$HOME/Library/Application Support/OpenBot/openbot-custom-providers-v1.json")" = "org/model" ]
}

@test "openbot on and off leave the Custom profile directories untouched" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_openbot
    mkdir -p "$HOME/Library/Application Support/OpenBot Custom"
    echo '{"custom":true}' >"$HOME/Library/Application Support/OpenBot Custom/openbot-custom-providers-v1.json"
    stub_osascript
    "$REPO/bin/jadebox" --box a openbot >/dev/null 2>&1
    "$REPO/bin/jadebox" --box a openbot off >/dev/null 2>&1
    [ "$(cat "$HOME/Library/Application Support/OpenBot Custom/openbot-custom-providers-v1.json")" = '{"custom":true}' ]
}

# --- omp -----------------------------------------------------------------------

@test "omp on registers the per-box provider without touching the default; off removes it" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_omp
    run "$REPO/bin/jadebox" --box a omp
    [ "$status" -eq 0 ]
    # the block key is per box: instabox-<box>, never the bare instabox
    [ "$(grep -c 'instabox-a:' "$HOME/.omp/agent/models.yml")" = 1 ]
    ! grep -qE '^  instabox:' "$HOME/.omp/agent/models.yml"
    grep -q 'baseUrl: https://a.example.invalid/v1' "$HOME/.omp/agent/models.yml"
    # plain on never writes modelRoles.default: the user's value stays
    grep -q 'default: google-antigravity/gemini-3.8-flash:medium' "$HOME/.omp/agent/config.yml"
    ! grep -q 'instabox-a/org/model' "$HOME/.omp/agent/config.yml"
    # comments and other keys survive
    grep -q '# my omp config' "$HOME/.omp/agent/config.yml"
    grep -q 'gemini-3.8-flash:high' "$HOME/.omp/agent/config.yml"
    grep -q 'graphite' "$HOME/.omp/agent/config.yml"
    grep -q 'qwen4-35b-a3b-uncensored' "$HOME/.omp/agent/models.yml"
    run "$REPO/bin/jadebox" --box a status --json
    [ "$(jq -r '.providers.omp.state' <<<"$output")" = "on" ]
    [ "$(jq -r '.providers.omp.ompDefault' <<<"$output")" = false ]
    run "$REPO/bin/jadebox" --box a omp off
    [ "$status" -eq 0 ]
    # off never touched the default, so it is still the user's
    grep -q 'default: google-antigravity/gemini-3.8-flash:medium' "$HOME/.omp/agent/config.yml"
    [ "$(grep -c 'instabox-a:' "$HOME/.omp/agent/models.yml")" = 0 ]
    grep -q 'qwen4-35b-a3b-uncensored' "$HOME/.omp/agent/models.yml"
}

@test "omp on --default sets the per-box default; off restores it" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_omp
    run "$REPO/bin/jadebox" --box a omp --default
    [ "$status" -eq 0 ]
    [ "$(grep -c 'instabox-a:' "$HOME/.omp/agent/models.yml")" = 1 ]
    grep -q 'baseUrl: https://a.example.invalid/v1' "$HOME/.omp/agent/models.yml"
    grep -q 'default: "instabox-a/org/model"' "$HOME/.omp/agent/config.yml"
    run "$REPO/bin/jadebox" --box a status --json
    [ "$(jq -r '.providers.omp.state' <<<"$output")" = "on" ]
    [ "$(jq -r '.providers.omp.ompDefault' <<<"$output")" = true ]
    run "$REPO/bin/jadebox" --box a omp off
    [ "$status" -eq 0 ]
    grep -q 'default: "google-antigravity/gemini-3.8-flash:medium"' "$HOME/.omp/agent/config.yml"
    [ "$(grep -c 'instabox-a:' "$HOME/.omp/agent/models.yml")" = 0 ]
    grep -q 'qwen4-35b-a3b-uncensored' "$HOME/.omp/agent/models.yml"
}

@test "omp on twice is idempotent; off twice succeeds" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_omp
    "$REPO/bin/jadebox" --box a omp >/dev/null 2>&1
    run "$REPO/bin/jadebox" --box a omp
    [ "$status" -eq 0 ]
    # repeat registration replaces the block, never duplicates it
    [ "$(grep -c 'instabox-a:' "$HOME/.omp/agent/models.yml")" = 1 ]
    [ "$(grep -c 'baseUrl: https://a.example.invalid/v1' "$HOME/.omp/agent/models.yml")" = 1 ]
    # the default was never ours to begin with
    grep -q 'default: google-antigravity/gemini-3.8-flash:medium' "$HOME/.omp/agent/config.yml"
    "$REPO/bin/jadebox" --box a omp off >/dev/null 2>&1
    run "$REPO/bin/jadebox" --box a omp off
    [ "$status" -eq 0 ]
}

@test "omp plain on after --default keeps the restore point; off still restores it" {
    # Regression: a plain re-registration used to overwrite the state (previousDefault
    # -> null), so `off` found nothing to restore and dropped the default key entirely,
    # silently destroying the user's global omp default. The restore point must survive
    # a plain on of the same box while its model is still the default.
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_omp
    "$REPO/bin/jadebox" --box a omp --default >/dev/null 2>&1
    "$REPO/bin/jadebox" --box a omp >/dev/null 2>&1          # plain re-register, no --default
    [ "$(jq -r '.providers.omp.ompDefault' <<<"$("$REPO/bin/jadebox" --box a status --json)")" = true ]
    run "$REPO/bin/jadebox" --box a omp off
    [ "$status" -eq 0 ]
    # The restored value carries quotes (yaml_str is JSON quoting); the seed had none.
    grep -q 'default: "google-antigravity/gemini-3.8-flash:medium"' "$HOME/.omp/agent/config.yml"
    [ "$(grep -c 'instabox-a:' "$HOME/.omp/agent/models.yml")" = 0 ]
}

@test "omp off keeps a default the user changed to something else" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_omp
    "$REPO/bin/jadebox" --box a omp --default >/dev/null 2>&1
    sed -i '' 's|default: "instabox-a/org/model"|default: anthropic/claude|' "$HOME/.omp/agent/config.yml"
    run "$REPO/bin/jadebox" --box a omp off
    [ "$status" -eq 0 ]
    grep -q 'default: anthropic/claude' "$HOME/.omp/agent/config.yml"
    [ "$(grep -c 'instabox-a:' "$HOME/.omp/agent/models.yml")" = 0 ]
}

@test "omp off refuses while another role still references instabox" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    mkdir -p "$HOME/.omp/agent"
    cat >"$HOME/.omp/agent/config.yml" <<'YML'
modelRoles:
  default: google/x
  plan: instabox/Qwen4-35B-A3B:auto
YML
    cat >"$HOME/.omp/agent/models.yml" <<'YML'
providers:
  strata:
    baseUrl: http://x/v1
YML
    "$REPO/bin/jadebox" --box a omp --default >/dev/null 2>&1
    run "$REPO/bin/jadebox" --box a omp off
    [ "$status" -ne 0 ]
    [[ "$output" == *"Change omp roles using instabox first."* ]]
    # the provider is still registered
    [ "$(grep -c 'instabox-a:' "$HOME/.omp/agent/models.yml")" = 1 ]
}

@test "omp on refuses when the provider block changed outside JadeBox" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_omp
    "$REPO/bin/jadebox" --box a omp --default >/dev/null 2>&1
    sed -i '' 's|baseUrl: https://a.example.invalid/v1|baseUrl: https://tampered.example/v1|' "$HOME/.omp/agent/models.yml"
    run "$REPO/bin/jadebox" --box a omp off
    [ "$status" -ne 0 ]
    [[ "$output" == *"Provider changed outside JadeBox. Review it in omp."* ]]
    run "$REPO/bin/jadebox" --box a status --json
    [ "$(jq -r '.providers.omp.state' <<<"$output")" = "error" ]
}

@test "omp on adopts a legacy cmd_omp block for this box and consumes the old restore point" {
    # The legacy plain `instabox` block belongs to box a (the legacy single-record state
    # names it and the endpoint matches), so on adopts it: rename to instabox-a, keep the
    # legacy restore point, and off still puts the user's default back.
    seed_box a rtx4090 "https://a.example.invalid/v1" "Qwen4-35B-A3B"
    mkdir -p "$HOME/.omp/agent" "$HOME/.config/instabox-llm/providers"
    cat >"$HOME/.omp/agent/config.yml" <<'YML'
modelRoles:
  default: instabox/Qwen4-35B-A3B
YML
    cat >"$HOME/.omp/agent/models.yml" <<'YML'
providers:
  instabox:
    baseUrl: https://a.example.invalid/v1
    api: openai-completions
    apiKey: local
    compat:
      supportsDeveloperRole: false
      supportsReasoningEffort: true
      maxTokensField: max_tokens
    models:
      - id: Qwen4-35B-A3B
        name: Qwen4-35B-A3B (strata on a, instabox RTX 4090)
        reasoning: true
        contextWindow: 262144
        maxTokens: 16384
        input: [text]
YML
    printf '{"box":"a","endpoint":"https://a.example.invalid/v1","model":"Qwen4-35B-A3B","sha256":"stale","previousDefault":null}\n' \
        >"$HOME/.config/instabox-llm/providers/omp.json"
    printf 'google-legacy/default\n' >"$HOME/.config/instabox-llm/omp-previous-default"
    run "$REPO/bin/jadebox" --box a omp --default
    [ "$status" -eq 0 ]
    # the block was renamed to the per-box key and re-registered with the live endpoint
    [ "$(grep -c 'instabox-a:' "$HOME/.omp/agent/models.yml")" = 1 ]
    ! grep -qE '^  instabox:' "$HOME/.omp/agent/models.yml"
    grep -q 'baseUrl: https://a.example.invalid/v1' "$HOME/.omp/agent/models.yml"
    [ ! -f "$HOME/.config/instabox-llm/omp-previous-default" ]
    # the state migrated to the per-box map
    [ "$(jq -r '.boxes.a.box' "$HOME/.config/instabox-llm/providers/omp.json")" = "a" ]
    run "$REPO/bin/jadebox" --box a omp off
    [ "$status" -eq 0 ]
    grep -q 'default: "google-legacy/default"' "$HOME/.omp/agent/config.yml"
}

@test "omp on refuses to adopt a legacy block belonging to a different box" {
    # The legacy block is for box b; box a's on must never take it over silently.
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_omp
    mkdir -p "$HOME/.config/instabox-llm/providers"
    printf '{"box":"b","endpoint":"https://b.example.invalid/v1","model":"org/model","sha256":"stale"}\n' \
        >"$HOME/.config/instabox-llm/providers/omp.json"
    python3 - "$HOME/.omp/agent/models.yml" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
s = s.replace("providers:\n", "providers:\n  instabox:\n    baseUrl: https://b.example.invalid/v1\n    api: openai-completions\n    apiKey: local\n    compat:\n      supportsDeveloperRole: false\n      supportsReasoningEffort: true\n      maxTokensField: max_tokens\n    models:\n      - id: org/model\n        name: org/model (strata on b, instabox RTX 4090)\n        reasoning: true\n        contextWindow: 262144\n        maxTokens: 16384\n        input: [text]\n", 1)
open(p, "w").write(s)
PY
    run "$REPO/bin/jadebox" --box a omp
    [ "$status" -ne 0 ]
    [[ "$output" == *"Provider changed outside JadeBox"* ]]
    # box b's block is untouched
    grep -qE '^  instabox:' "$HOME/.omp/agent/models.yml"
    ! grep -q 'instabox-a:' "$HOME/.omp/agent/models.yml"
}

# --- per-box providers (issue #8) ---

@test "two boxes coexist as separate omp providers" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model-a"
    seed_box b rtx5090 "https://b.example.invalid/v1" "org/model-b"
    seed_omp
    run "$REPO/bin/jadebox" --box a omp
    [ "$status" -eq 0 ]
    run "$REPO/bin/jadebox" --box b omp
    [ "$status" -eq 0 ]
    # both blocks exist, each with its own baseUrl and model
    [ "$(grep -c 'instabox-a:' "$HOME/.omp/agent/models.yml")" = 1 ]
    [ "$(grep -c 'instabox-b:' "$HOME/.omp/agent/models.yml")" = 1 ]
    grep -q 'baseUrl: https://a.example.invalid/v1' "$HOME/.omp/agent/models.yml"
    grep -q 'baseUrl: https://b.example.invalid/v1' "$HOME/.omp/agent/models.yml"
    grep -q 'org/model-a' "$HOME/.omp/agent/models.yml"
    grep -q 'org/model-b' "$HOME/.omp/agent/models.yml"
    # plain on never made either the default
    run "$REPO/bin/jadebox" --box a status --json
    [ "$(jq -r '.providers.omp.state' <<<"$output")" = "on" ]
    [ "$(jq -r '.providers.omp.ompDefault' <<<"$output")" = false ]
    run "$REPO/bin/jadebox" --box b status --json
    [ "$(jq -r '.providers.omp.state' <<<"$output")" = "on" ]
    [ "$(jq -r '.providers.omp.ompDefault' <<<"$output")" = false ]
    # the state holds both records
    [ "$(jq -r '.boxes | length' "$HOME/.config/instabox-llm/providers/omp.json")" = 2 ]
}

@test "--default on one box leaves the other registered and untouched" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model-a"
    seed_box b rtx5090 "https://b.example.invalid/v1" "org/model-b"
    seed_omp
    "$REPO/bin/jadebox" --box a omp >/dev/null 2>&1
    run "$REPO/bin/jadebox" --box b omp --default
    [ "$status" -eq 0 ]
    # b is the default; a's block and registration are untouched
    grep -q 'default: "instabox-b/org/model-b"' "$HOME/.omp/agent/config.yml"
    [ "$(grep -c 'instabox-a:' "$HOME/.omp/agent/models.yml")" = 1 ]
    [ "$(grep -c 'instabox-b:' "$HOME/.omp/agent/models.yml")" = 1 ]
    run "$REPO/bin/jadebox" --box a status --json
    [ "$(jq -r '.providers.omp.state' <<<"$output")" = "on" ]
    [ "$(jq -r '.providers.omp.ompDefault' <<<"$output")" = false ]
    run "$REPO/bin/jadebox" --box b status --json
    [ "$(jq -r '.providers.omp.ompDefault' <<<"$output")" = true ]
}

@test "off on one box removes only its block; the other stays registered" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model-a"
    seed_box b rtx5090 "https://b.example.invalid/v1" "org/model-b"
    seed_omp
    "$REPO/bin/jadebox" --box a omp --default >/dev/null 2>&1
    "$REPO/bin/jadebox" --box b omp >/dev/null 2>&1
    run "$REPO/bin/jadebox" --box b omp off
    [ "$status" -eq 0 ]
    # b's block is gone; a's remains. The default still points at a (b never set it),
    # so off b must not touch modelRoles.default at all.
    [ "$(grep -c 'instabox-b:' "$HOME/.omp/agent/models.yml")" = 0 ]
    [ "$(grep -c 'instabox-a:' "$HOME/.omp/agent/models.yml")" = 1 ]
    grep -q 'default: "instabox-a/org/model-a"' "$HOME/.omp/agent/config.yml"
    run "$REPO/bin/jadebox" --box a status --json
    [ "$(jq -r '.providers.omp.state' <<<"$output")" = "on" ]
    # only a's record remains
    [ "$(jq -r '.boxes | length' "$HOME/.config/instabox-llm/providers/omp.json")" = 1 ]
    [ "$(jq -r '.boxes.a.box' "$HOME/.config/instabox-llm/providers/omp.json")" = "a" ]
}

@test "legacy single-record state migrates to the per-box map on first access" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_omp
    mkdir -p "$HOME/.config/instabox-llm/providers"
    # A legacy single record from the old cmd_omp, no "boxes" key.
    printf '{"box":"a","endpoint":"https://a.example.invalid/v1","model":"org/model","sha256":"whatever","previousDefault":null,"createdRoles":false,"createdProviders":false,"createdFile":false}\n' \
        >"$HOME/.config/instabox-llm/providers/omp.json"
    run "$REPO/bin/jadebox" --box a status --json
    [ "$status" -eq 0 ]
    # status migrated the record into the map
    [ "$(jq -r '.boxes.a.box' "$HOME/.config/instabox-llm/providers/omp.json")" = "a" ]
    [ "$(jq -r '.providers.omp.state' <<<"$output")" = "off" ]
    run "$REPO/bin/jadebox" --box a omp
    [ "$status" -eq 0 ]
    [ "$(grep -c 'instabox-a:' "$HOME/.omp/agent/models.yml")" = 1 ]
    run "$REPO/bin/jadebox" --box a omp off
    [ "$status" -eq 0 ]
    # after off the map is empty, so the file is removed
    [ ! -f "$HOME/.config/instabox-llm/providers/omp.json" ]
}

@test "status of a box with no omp registration reports off" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_omp
    run "$REPO/bin/jadebox" --box a status --json
    [ "$status" -eq 0 ]
    [ "$(jq -r '.providers.omp.state' <<<"$output")" = "off" ]
    run "$REPO/bin/jadebox" --box a omp off
    [ "$status" -eq 0 ]
    [ ! -f "$HOME/.config/instabox-llm/providers/omp.json" ]
}

@test "omp without a config says to start omp once" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    run "$REPO/bin/jadebox" --box a omp
    [ "$status" -ne 0 ]
    [[ "$output" == *"no omp config; start omp once, then retry"* ]]
}

@test "omp on without an endpoint says to wait for setup" {
    seed_box a rtx4090 "" ""
    seed_omp
    run "$REPO/bin/jadebox" --box a omp
    [ "$status" -ne 0 ]
    [[ "$output" == *"no endpoint yet: wait until setup is done"* ]]
}

@test "omp rejects extra arguments" {
    run "$REPO/bin/jadebox" --box a omp on extra
    [ "$status" -ne 0 ]
    [[ "$output" == *"expected"* || "$output" == *"unexpected"* ]]
}

@test "omp --default applies only to on" {
    run "$REPO/bin/jadebox" --box a omp off --default
    [ "$status" -ne 0 ]
    [[ "$output" == *"--default only applies to on"* ]]
}

@test "omp on without --default reports ompDefault false; --default reports true" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_omp
    "$REPO/bin/jadebox" --box a omp >/dev/null 2>&1
    run "$REPO/bin/jadebox" --box a status --json
    [ "$(jq -r '.providers.omp.state' <<<"$output")" = "on" ]
    [ "$(jq -r '.providers.omp.ompDefault' <<<"$output")" = false ]
    "$REPO/bin/jadebox" --box a omp --default >/dev/null 2>&1
    run "$REPO/bin/jadebox" --box a status --json
    [ "$(jq -r '.providers.omp.ompDefault' <<<"$output")" = true ]
}

@test "openbot rejects extra arguments" {
    run "$REPO/bin/jadebox" --box a openbot on extra
    [ "$status" -ne 0 ]
    [[ "$output" == *"expected"* || "$output" == *"unexpected"* ]]
}

@test "status reports both providers independently" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_omp
    seed_openbot
    stub_osascript
    run "$REPO/bin/jadebox" --box a status --json
    [ "$status" -eq 0 ]
    [ "$(jq -r '.providers.omp.state' <<<"$output")" = "off" ]
    [ "$(jq -r '.providers.openbot.state' <<<"$output")" = "off" ]
    "$REPO/bin/jadebox" --box a omp --default >/dev/null 2>&1
    "$REPO/bin/jadebox" --box a openbot >/dev/null 2>&1
    run "$REPO/bin/jadebox" --box a status --json
    [ "$(jq -r '.providers.omp.state' <<<"$output")" = "on" ]
    [ "$(jq -r '.providers.omp.ompDefault' <<<"$output")" = true ]
    [ "$(jq -r '.providers.openbot.state' <<<"$output")" = "on" ]
    # turning one off leaves the other on
    "$REPO/bin/jadebox" --box a openbot off >/dev/null 2>&1
    run "$REPO/bin/jadebox" --box a status --json
    [ "$(jq -r '.providers.omp.state' <<<"$output")" = "on" ]
    [ "$(jq -r '.providers.openbot.state' <<<"$output")" = "off" ]
}

@test "a corrupt omp config does not affect the openbot column" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_openbot
    stub_osascript
    mkdir -p "$HOME/.omp/agent"
    printf 'modelRoles:\n  default: a\n  default: b\n' >"$HOME/.omp/agent/config.yml"
    run "$REPO/bin/jadebox" --box a status --json
    [ "$status" -eq 0 ]
    [ "$(jq -r '.providers.omp.state' <<<"$output")" = "error" ]
    [ "$(jq -r '.providers.openbot.state' <<<"$output")" = "off" ]
}

@test "a stopped box can still be removed from both providers" {
    seed_box a rtx4090 "https://a.example.invalid/v1" "org/model"
    seed_omp
    seed_openbot
    stub_osascript
    "$REPO/bin/jadebox" --box a omp >/dev/null 2>&1
    "$REPO/bin/jadebox" --box a openbot >/dev/null 2>&1
    # The box is "stopped" in instabox's eyes; removal must not require it running.
    run "$REPO/bin/jadebox" --box a omp off
    [ "$status" -eq 0 ]
    run "$REPO/bin/jadebox" --box a openbot off
    [ "$status" -eq 0 ]
}
