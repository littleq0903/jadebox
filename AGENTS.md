# AGENTS.md

Guidance for AI agents (omp, Claude Code, Codex, …) working in this repo.

## What this is

JadeBox (project name `instabox-llm`) is a thin open-source layer on top of
[Instabox](https://instabox.sh): it creates Instabox GPU boxes pre-configured to serve
Qwen4-35B-A3B with [jade](https://github.com/c4pt0r/jade) (RTX 5090 / RTX PRO 6000) or
[Strata](https://github.com/Niko1221/Strata) (other GPUs), joins each box privately to the
user's Tailscale network, and exposes an OpenAI-compatible endpoint. Control plane: a
`jadebox` CLI (`bin/jadebox`, bash) and a macOS menu bar app (`mac/JadeBar`, SwiftUI) that
only calls the CLI.

## This is a public open-source repo — confidentiality

- **Never add** account emails, tailnet names/domains, box hostnames, API keys, Tailscale
  auth keys or OAuth secrets, IPs, or anything from `~/.config/instabox-llm/`,
  `config.local.env`, or the macOS Keychain to tracked files.
- User-specific state lives outside the repo: local config in `config.local.env`
  (git-ignored), box state and logs in `~/.config/instabox-llm/`, secrets in Keychain.
  Keep it that way — do not "helpfully" copy such values into docs, tests, or commits.
- Before committing, skim the diff for the above. Test fixtures must use obviously fake
  names and values.

## Layout

| Path | Role |
|---|---|
| `bin/jadebox` | The CLI (bash, ~850 lines). All box logic; JadeBar only shells out to it. |
| `box/bootstrap.sh` | Runs inside the box: `base` (packages, CUDA 13, SSH key, Tailscale install), then `jade` or `strata`. Idempotent; reads `box.env` written by `jadebox`. |
| `box/services.sh` | Service supervisor for boxes **without systemd** (Instabox gVisor GPU templates: PRO 6000, L4, T4, A100); started by the Instabox `data-init.d` hook. |
| `box/idle-stop.sh` | Powers the box off after `IDLE_STOP_MINUTES` idle (token-counter delta, GPU util, logins, tailnet bytes). systemd timer on systemd boxes; services.sh path elsewhere. |
| `mac/JadeBar` | SwiftUI menu bar app (`swift build` / `swift test` inside it); `mac/build.sh` installs it. |
| `config.env` | Defaults (GPU profiles, queue timeout, idle minutes, ports). Overridden by `config.local.env`, which is git-ignored. |
| `tests/` | `jadebox.bats` (CLI tests), `coverage.sh` (bash line coverage via `bash -x` replay). |
| `docs/setup-runs/` | Dated measured setup runs; a model for perf claims. |

## How it works (the parts that bite)

- `jadebox create` = `instabox create --gpu …` → `instabox push` the `box/` scripts +
  generated `box.env` → `instabox ssh … bootstrap.sh base` → `instabox exec --background …
  bootstrap.sh jade|strata` → poll `instabox jobs` → read the endpoint from
  `~/.jadebox/endpoint` on the box. State per box: `~/.config/instabox-llm/<name>.json`.
- GPU queueing is Instabox's: `instabox create --gpu` may leave the box *stopped and queued*;
  `jadebox cancel` calls `instabox gpu queue cancel` (deletes the queued box).
- Two box families: systemd boxes (5090 metal template) run jade/Strata as systemd
  services; gVisor GPU templates have **no systemd** — `box/services.sh` +
  `/usr/local/lib/instabox/data-init.d/zz-jadebox` do the job. Anything touching services
  must handle both (see `bootstrap.sh`'s `has_systemd`).
- The endpoint is tailnet-only: servers listen on `127.0.0.1`, `tailscale serve` publishes.
  Never suggest `instabox port publish` for the inference port — that would expose it
  publicly, against the project's security model.
- The Tailscale credential reaches the box on stdin only; never in argv, files, or logs.
- Instabox CLI contract that the code relies on: exit codes (2 usage, 3 auth, 4 not found,
  5 quota, 75 retryable), `--json` on every command, `exec --background` + `jobs`,
  `--stdin` for secrets. When a command fails, branch on the exit code, not message text.

## Changelog

- After **every commit**, update `CHANGELOG.md`: add the change under
  `## [Unreleased]` (or a new dated version section once tagged), in the
  Keep a Changelog style — one line per user-visible change, grouped
  Added / Changed / Fixed / Removed, with the commit short hash. Commit the
  changelog update together with (or immediately after) the change it
  describes. Docs-only commits that change nothing user-visible may skip it.

## Checks (run before handing off a change)

```sh
shellcheck -x bin/jadebox box/*.sh mac/build.sh tests/coverage.sh   # lint; must stay clean
bats tests/jadebox.bats                                              # CLI tests
tests/coverage.sh                                                   # bash line coverage
cd mac/JadeBar && swift build && swift test                         # app (macOS only)
```

- `bin/jadebox` must stay **bash 3.2 compatible** (macOS `/bin/bash`); no associative
  arrays, no `mapfile`, etc.
- CI is workflow-dispatch only (cost); run the checks locally.
- Changing `bin/jadebox` output that tests assert: update `tests/jadebox.bats` in the
  same change.

## Conventions

- Bash: `set -uo pipefail` style as in existing scripts; `log()`-style timestamped output
  in box scripts; every bootstrap step idempotent (boxes restart often).
- Comments explain *why* (hardware quirks, Instabox behavior), not what.
- User-facing docs/README follow the repo's existing voice; new perf or timing claims get
  a dated `docs/setup-runs/` entry with sources.
- Boxes cost money while running: never create/start/delete a user's boxes as a side
  effect of testing. `tests/jadebox.bats` stubs `instabox`; keep it that way.