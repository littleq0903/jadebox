# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/); versions follow
[Semantic Versioning](https://semver.org/). Dates are UTC commit dates.

## [Unreleased]

### Added

- Guided recovery after a failed setup (issue #14): the failing step is recorded per box
  (`failedStep`/`failedAt`), `jadebox status` reports it with a recommended action —
  `resume` for credential/tailnet/queue failures, `delete` for half-configured boxes —
  in both the JSON (`failedStep`, `recovery: {action, reason}`) and the text output;
  `jadebox resume` preflights the recorded failure (an hf-token failure with no saved
  token dies before starting the box; a delete-recommended failure warns on stderr but
  still proceeds); JadeBar shows the recommendation on the failed box row and in the
  attention notification instead of the raw setup line.
- omp providers are now per box: `jadebox omp` registers `instabox-<box>` (e.g.
  `instabox-jade-5090`) with its own baseUrl and model entry, so several boxes coexist
  as selectable models in omp instead of replacing each other. `omp off` removes only
  that box's block. The per-box state (`~/.config/instabox-llm/providers/omp.json` →
  `{"boxes": {...}}`) migrates the legacy single record on first use, and a legacy
  plain `instabox` block is adopted (renamed) only when it is exactly the current
  box's; a different box's block is never touched. `--default` points
  `modelRoles.default` at `instabox-<box>/<model>`; `off` restores it only when it is
  still ours.
- JadeBar: the omp switch's help copy matches the new registration semantics
  ("Add to omp as a selectable model" / "Registered · default unchanged"), and a
  star button next to the switch runs `jadebox omp --default` to make the
  registered model the global default — shown only while the box is registered
  but not yet the default. (issue #9)
- `jadebox omp` now registers the box's model as **selectable** in omp instead
  of overriding the global default: plain `omp`/`omp on` only write the
  `providers.instabox` block and leave `modelRoles.default` alone (`ompDefault`
  reports `false`); `jadebox omp --default` keeps the old behavior (register and
  make it the global default, `off` restores the previous one). `omp off` is
  unchanged: it removes only JadeBox's registration block. (`8efda35`, 2026-12-16)
- Tailnet hostname resolution: a box whose name collides on the tailnet joins
  under a `-1`/`-2` suffix Tailscale assigns; JadeBox now probes the box once
  for the hostname it really joined under, stores it per box (`tsHostname`),
  and points `ssh`, `status`, `delete`, `tailscale-box` and `tailscale-up` at
  that node instead of the plain box name. A stored hostname is authoritative:
  node identity is fixed when the box joins, so a restart never silently
  repoints the reads. (`b6db67b`, 2026-12-16)
- `jadebox delete --yes` now logs the box's own Tailscale node out before
  removing it when tailscaled is logged in (Running/Starting), so deleting a
  box also clears its tailnet entry; boxes that never joined are skipped. The
  logout runs inside the box, so only its own node can be affected. (`b6db67b`,
  2026-12-16)
- Model providers: per-box switches to add the box's model to **omp** (as the
  default model) and to **OpenBot** (standard app only, as a custom provider).
  `jadebox omp` / `jadebox openbot` register; `omp off` / `openbot off` remove
  only what JadeBox added, restoring the user's previous omp default when it
  still points at our value and never touching another box's registration.
  `jadebox status --json` reports each provider independently (`on`/`off`/
  `error`/`absent` plus `ompDefault`); a corrupt or externally-edited app config
  reads as `error` and never blocks status. The JadeBar panel replaces the old
  *omp default* switch with a **Model providers** row: two independent switches,
  pending toggles for boxes without an endpoint ("Waiting for endpoint"), a
  warning icon prompting a settings review when a provider errors, and no
  automatic retries. (`9bc974d`, 2026-12-15)
- Optional Hugging Face access token for Strata downloads. `jadebox set-hf-token
  --stdin` / `--clear` and `hf-token-status` save, replace and forget one token in
  the macOS Keychain (never in config, state, argv or logs). `jadebox create
  --use-hf-token` opts a Strata box in: the token is delivered over a private FIFO
  handoff and used only for the install-only model download, never for the server,
  the preset or the boot service. The Models tab grows a Hugging Face row (Add /
  Replace / Forget, inline confirmation, Keychain-unavailable retry); on Machines,
  clicking a Strata GPU row with a saved token asks for consent inline before
  creating. (`f4506c2`, 2026-12-15)
- Menu bar queue awareness: while a box waits for a GPU, the menu bar label shows
  its place in line (`#N in line`) whatever the chosen metric; a new *Queue
  Position* menu bar metric shows only that. A box entering the queued phase
  plays one chime (gated by the Sounds toggle), silent when the app launched
  with the box already queued. (`f97698e`, 2026-12-15)

### Fixed

- `jadebox diag` no longer misses the service logs on gVisor boxes (issue #12 partial):
  the in-box capture runs `sudo /usr/local/lib/jadebox/services.sh status` plus a tail of
  each `~/.jadebox/logs/*.log` when `/run/systemd/system` is absent — the per-service logs
  box/services.sh writes are the only ones a failed setup leaves on a box without systemd.
  The systemd-family capture (systemctl status, journalctl, idle-stop) is unchanged;
  bootstrap.log and the health check run on both families. (`c0ec8a2`, 2026-12-17)
- `jadebox omp` (plain, without `--default`) no longer erases the restore point an
  earlier `omp --default` recorded: re-registering the same box kept `previousDefault`,
  so `omp off` still puts the user's global default back instead of dropping the
  `modelRoles.default` key and silently destroying it. (`d93b510`, 2026-12-16)
- Strata boxes now allow their own tailnet hostname through Strata's DNS-rebinding
  Host check: `jadebox create` writes the joined hostname (`STRATA_HOST`) into
  `box.env`, and `bootstrap.sh strata` passes it to the engine as
  `STRATA_ALLOWED_HOSTS` on the first launch and bakes it into the boot service
  (systemd `Environment=` / the gVisor service command), so the endpoint no longer
  answers 403 on `/health` and `/v1/models` and a bootstrap re-run never loses
  the allowlist. (issue #7)
- JadeBar: the Hugging Face token row now updates immediately after Add and
  Forget. Previously the status cache made both post-write refreshes no-ops, so
  after Add the Machines tab still created anonymously (no consent offered) and
  after Forget it still offered consent for a dead token. (`978bb65`, 2026-12-15)

### Changed

- README title is now *JadeBox - instabox-llm*. (`0e02ab8`, 2026-12-14)
- README session GIF caption notes it is recorded at 1x speed, no speedup.
  (`ae7a130`, 2026-12-14)

### Added

- `AGENTS.md`: orientation for AI agents — layout, box bootstrap flow, systemd
  vs gVisor split, instabox CLI contract, checks, and open-source
  confidentiality rules. (`.gitignore` also excludes diag reports and coverage
  output.) (`15f08ba`, 2026-12-15)

## 0.1.0 - 2026-12-14

First public release: JadeBox (repo `instabox-llm`) — a thin open-source layer
on Instabox that serves Qwen4-35B-A3B as a private OpenAI-compatible endpoint.

### Added

- **First working version**: `jadebox` CLI (`bin/jadebox`) creates an Instabox
  RTX 5090 box, runs [jade](https://github.com/c4pt0r/jade) on it, joins it to
  the user's tailnet, and serves an OpenAI-compatible endpoint;
  `box/bootstrap.sh` provisions the box; `box/idle-stop.sh` powers an idle box
  off; the **JadeBar** macOS menu bar app controls everything. (`fedea82`)
- JadeBar: Tailscale auth key field and an **omp default** switch. (`cf41de7`)
- Tailscale join without a pasted auth key (OAuth client / browser login).
  (`7ee594d`)
- JadeBar: sound effects for box running, ready, stopped and failed, with a
  Sounds toggle. (`6044713`)
- Open-source README and MIT license. (`ce02dc8`)
- JadeBar redesign (Juice direction 3): dark panel theme, *Powered by
  Instabox* footer, dashboard link; Instabox brand assets. (`8d8ba2d`)
- Design QA renders of JadeBar states (`--snapshot`). (`bc1dd90`)
- **Several boxes at once**: GPU choice per box, queue cancel
  (`jadebox cancel`), `--gpu` selection; Machines tab groundwork. (`21b6952`)
- **Every Instabox GPU served** via [Strata](https://github.com/Niko1221/Strata)
  (RTX 4090, L4, T4, A100, H100) plus jade on RTX 5090 / PRO 6000; Machines
  tab with every box's status, uptime, cost and tailnet state. (`8eef033`)
- **Logs for debugging**: jadebox action log, box bootstrap log, `jadebox
  diag`, and a logs view in JadeBar. (`1e70329`)
- Brand: jadebox logo (Juice option 2), menu bar mark and app icon. (`e9a518f`)
- JadeBar: panel stays under the menu bar when it shrinks. (`2eefa98`)
- **Boxes without systemd** (Instabox gVisor GPU templates): `box/services.sh`
  supervisor started by the `data-init.d` hook; bootstrap detects the split.
  (`efb7170`)
- JadeBar: Tailscale Connect button and menu bar metrics (session cost, cost
  per hour, decode speed). (`d86c777`)
- JadeBar: logs drawer with a real height; panel pin follows the system's
  placement. (`2b8965c`)
- JadeBar: logs as their own page with Back. (`4baf2f4`)
- `jadebox`: reads Instabox's job list shape so a finished setup shows Ready.
  (`ec017ba`)
- Measured setup-run doc for the first jade-on-PRO-6000 run. (`c961d89`)
- **Tailscale status row** and per-box *Join tailnet* in the Machines tab;
  `jadebox tailscale`, `tailscale-box`, `tailscale-up`. (`6a467a3`)
- JadeBar: stable panel height across tabs; TopPin re-anchors on real moves.
  (`9c5c87e`)
- **Test suite and tooling**: `tests/jadebox.bats` (18 CLI tests with stubbed
  instabox), `tests/coverage.sh` (bash line coverage via `bash -x` replay),
  `JadeBarTests` (17 tests over pure logic in `Core.swift`), and an
  on-demand CI workflow (shellcheck, bats, coverage, swift build/test). Also
  fixes `cmd_ls` current-box capture and `forget_box` default re-pointing.
  (`7717359`)
- CI: swift job runs on macos-15 (macos-14 image retired). (`2750d24`)
- README: JadeBar panel screenshots (Box, Machines, Models tabs + setup
  progress), framed on rounded cards. (`49870b8`, `9157b91`)
- README: 4-step user-flow diagram (create → provision → omp → works).
  (`824f6e1`)
- README: first-time setup timeline image and gantt-style chart; corrected
  setup timings to the measured ~7 min (CUDA caveat noted). (`33a40a6`,
  `2d0304b`, `7e159de`, `662ed4c`)
- README: live omp-session GIF example (Qwen4-35B-A3B on jade-pro6000,
  RTX PRO 6000, 1M context), recorded at 1x. (`2c27952`, `ae7a130`)

### Changed

- README: user-flow rewrite; *What is InstaBox?* section; documents the Models
  tab (per-GPU default model id, `default-models.json`), the tailnet status
  row and per-box Join, and the new CLI commands. (`7ef7c6c`)
- `--snapshot` preview uses placeholder account values instead of a real one.
  (`a208112`)
- `.gitignore`: local overrides, credentials, build output, backups, local
  `.omp/` agent config. (`ddcfe9b`, `749557b`)

[Unreleased]: https://github.com/littleq0903/jadebox/compare/0.1.0...HEAD