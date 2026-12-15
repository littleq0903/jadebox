#!/usr/bin/env bats
# Tests for bin/jadebox that need no GPU box, no instabox account and no network:
# a scratch HOME plus stubbed `instabox` (and `security`, where a command would otherwise
# touch the real Keychain). Every case must stay fast: no real bootstrap, no real tailscale.

REPO=$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)

setup() {
    HOME=$(mktemp -d)
    export HOME
    mkdir -p "$HOME/bin" "$HOME/.ssh"
    # An SSH key so `create` gets past its SSH_PUBKEY check.
    ssh-keygen -t ed25519 -N "" -f "$HOME/.ssh/id_ed25519" -q

    cat >"$HOME/bin/instabox" <<'STUB'
#!/usr/bin/env bash
# Stub for the instabox CLI. Behaviours the tests rely on:
#   get NAME   -> JSON for names starting with "live" (a box instabox has), else exit 1
#   ls         -> the "live" boxes
#   exec       -> "Running" for the in-box tailscale probe, empty otherwise
#   gpu queue  -> an empty queue
#   everything else -> success, nothing
case "${1:-}" in
    get)
        case "${2:-}" in
            live-*) printf '{"name":"%s","state":"running","spec":{"gpuType":"rtx4090"},"metadata":{"app":"instabox-llm"}}\n' "$2"; exit 0 ;;
            *) exit 1 ;;
        esac ;;
    ls)
        printf '[{"name":"live-1","state":"running","spec":{"gpuType":"rtx4090"},"metadata":{"app":"instabox-llm"}}]\n' ;;
    exec)
        case "$*" in
            *BackendState*) printf 'Running\n' ;;
            *) exit 0 ;;
        esac ;;
    gpu) printf '{"entries":[]}\n' ;;
    *) exit 0 ;;
esac
STUB
    chmod +x "$HOME/bin/instabox"
    # `security` must never reach the real Keychain in tests.
    cat >"$HOME/bin/security" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB
    chmod +x "$HOME/bin/security"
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
    kill "$pid" 2>/dev/null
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
