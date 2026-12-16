<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/brand/jadebox-mark.png">
    <img src="design/brand/jadebox-mark-light.png" width="140" alt="jadebox">
  </picture>
</p>

# JadeBox - instabox-llm

**Your own OpenAI-compatible API on demand.** Spin up Qwen4-35B-A3B on a cloud RTX 5090 in one click, reach it
privately over your tailnet, and shut it down when you are done.

When your OpenAI or Claude subscription runs out mid-session, you should not have to stop working. instabox-llm
borrows a GPU box from [Instabox](#what-is-instabox), runs [jade](https://github.com/c4pt0r/jade), a fast
single-user inference engine for Qwen4-35B-A3B, and serves it as an OpenAI-compatible endpoint that only your
devices can see. Point your coding agent at it, keep going, and stop the box when your quota is back. You pay by
the second, only while it runs.

<sub>Powered by Instabox</sub>

## What is InstaBox?

[Instabox](https://instabox.sh) is a cloud GPU platform: rent an NVIDIA GPU box (RTX 5090, RTX PRO 6000, RTX 4090,
L4, T4, A100, H100) by the second, with your choice of template, and reach it over SSH or the instabox CLI. Boxes
are billed while they run and cost nothing while stopped except their disk.

instabox-llm is a thin layer on top of Instabox. It does not replace it: you still need an Instabox account and
the `instabox` CLI signed in. What instabox-llm adds is the *model serving* part — creating a box pre-configured
to serve Qwen4-35B-A3B, joining it privately to your Tailscale network, and giving you one menu bar app (or one
CLI) to create, watch, use and delete those boxes.

## Screenshots

<table>
  <tr>
    <td width="33%" align="center"><img src="design/jadebar-panel-ready.png" alt="JadeBar box tab: a running box with endpoint, speed and cost"><br><sub><b>Box tab</b> — state, endpoint, speed, session cost</sub></td>
    <td width="33%" align="center"><img src="design/jadebar-panel-machines.png" alt="JadeBar Machines tab: several boxes with status, uptime and cost"><br><sub><b>Machines tab</b> — every box's status, uptime, cost, tailnet state</sub></td>
    <td width="33%" align="center"><img src="design/jadebar-panel-models.png" alt="JadeBar Models tab: per-GPU default model selection"><br><sub><b>Models tab</b> — the default model each new box serves</sub></td>
  </tr>
</table>

## Features

- **Any Instabox GPU**: [jade](https://github.com/c4pt0r/jade) on an RTX 5090 or RTX PRO 6000, and
  [Strata](https://github.com/Niko1221/Strata) on the others (RTX 4090, L4, T4, A100, H100), from $0.57/h.
  Creates, starts, stops and deletes boxes; waits in line when no GPU is free, and can leave the line.
  Several boxes at once, each remembered by name.
- **Fast and long**: jade's 5090 reference setup, ~500–1200 tokens/s decode, tens of thousands of prompt tokens/s,
  **1M-token context** (K/V int8 past 256K, 4-bit past 512K).
- **OpenAI-compatible**: `/v1/chat/completions` with streaming, tool calls and `reasoning_effort`; works with the
  OpenAI SDKs, pi, omp and other OpenAI-compatible clients.
- **Private by default**: the API is reachable only inside your Tailscale network, over HTTPS. Nothing is published
  to the internet.
- **Menu bar control**: **JadeBar** has a Machines tab with every box's status, uptime, cost and tailnet state, a
  Models tab that sets the default model each new box serves, and a box tab that shows state, endpoint, speed and
  session cost, and starts, stops, creates and deletes the box. Sounds and a notification when it is ready.
- **Cost guard**: the box powers itself off after 60 idle minutes (no requests, no GPU load, no SSH session).
- **Agent hand-off**: one command adds it as a model in [omp](https://github.com/can1357/oh-my-pi) (`--default`
  makes it the global default); one command prints a [pi](https://github.com/badlogic/pi) provider block.

## Your flow, step by step

This is the whole experience, from nothing installed to an API you can call. Everything works from the JadeBar
menu bar app or from the `jadebox` CLI; the app is the friendly path.

### 1. Install

```bash
git clone <this repo> instabox-llm && cd instabox-llm
mac/build.sh                  # builds JadeBar into ~/Applications and opens it
```

You need an [Instabox](https://instabox.sh) account on a paid plan, the `instabox` CLI signed in, and
[Tailscale](https://tailscale.com) on your Mac (MagicDNS on; HTTPS certificates on for `https://` endpoints).

### 2. Let boxes join your tailnet (once)

New boxes must join your private network so only your devices can reach them. JadeBar's Machines tab shows which
credential it will use:

- **OAuth client** (recommended, set up once): click **Connect**. It opens the Instabox admin console's OAuth
  clients page: add `"tag:llm": ["autogroup:admin"]` under `tagOwners` in your tailnet policy first, then generate
  a client with the `auth_keys` (write) scope and tag `tag:llm`, and paste its secret (`tskey-client-…`) into
  JadeBar. From then on every box joins on its own, pre-approved; the secret does not expire.
  (CLI: `bin/jadebox set-authkey`.)
- **Nothing saved**: each Create opens a Tailscale login page in your browser; approve each new box once.
- **Auth key** (`tskey-auth-…`): a reusable key from Settings → Keys (expires after at most 90 days).

The Machines tab also shows your tailnet account and, per box, whether it is on the tailnet — with a **Join**
button for a running box that is not.

### 3. Create a box

```mermaid
flowchart LR
    A["1 · jadebox create<br/><i>box up in ~4 s<br/>(no wait for a GPU)</i>"] --> B["2 · first-time setup<br/><i>~7 min: tailnet, build jade,<br/>36 GB weights + drafter</i>"]
    B --> C["3 · jadebox omp<br/><i>becomes a model your agent<br/>can select (--default: its default)</i>"]
    C --> D["4 · omp just works<br/><i>no base URL, no key,<br/>no config to touch</i>"]
```

Click **Create** (or `bin/jadebox create`). Pick the GPU; the Models tab sets which model id new boxes serve
(default: the one the GPU's runtime derives). The box is up in seconds; the first-time setup then takes about
7 minutes: it uploads the setup files and base setup, joins your tailnet (including a one-time browser
approval), builds jade, downloads ~36 GB of pinned, checksummed weights plus a drafter model, converts the
weights on first start, and publishes the server to your tailnet. `bin/jadebox logs` follows it. If no GPU is
free, the box waits in line — and you can leave the line (`jadebox cancel`).

These numbers are one no-queue run on a jade GPU that already had CUDA 13.2; on a box without it, setup also
installs the CUDA 13 toolkit first (`box/bootstrap.sh`), which adds a few minutes.

<p align="center"><img src="design/jadebar-setup-gantt.png" width="720" alt="First-time setup as a timeline chart on a 0–7 minute axis: create box 4 s, upload setup files 6 s, join tailnet 11 s, build jade 1 min 30 s, download 36 GB weights plus drafter 4 min, first start converts weights 1 min 10 s, health check and publish 10 s. Build jade and downloading the weights together are 79% of the 7 minutes."><br><sub>The whole first-time setup on one axis: about 7 minutes from create to a serving box — and building jade plus downloading the weights are 79% of it.</sub></p>

Later starts are back in about a minute: the weights are already on disk and jade and Tailscale start at boot.

<p align="center"><img src="design/jadebar-panel-setup.png" width="340" alt="JadeBar box tab during setup: downloading weights progress"><br><sub>Setup progress while the box installs and downloads weights.</sub></p>

### 4. Use it

When the menu bar icon turns green, the box is ready. Copy the endpoint from the box tab, or flip **omp**
to add the box as a model your agent can select (`jadebox omp --default` makes it the global default).
Then call it like any OpenAI API:

```bash
curl https://jade-5090.<tailnet>.ts.net/v1/chat/completions -H 'Content-Type: application/json' -d '{
  "model": "Qwen4-35B-A3B",
  "messages": [{"role": "user", "content": "Write a haiku about GPUs."}]
}'
```

Point any OpenAI-compatible client (SDKs, pi, omp, …) at that base URL. The box answers as the model id you chose
in the Models tab.

<p align="center"><img src="design/jadebar-omp-session.gif" width="720" alt="An oh-my-pi coding session running on this repo's own box: the status bar reads Qwen4-35B-A3B (jade on jade-pro6000, instabox RTX PRO 6000) — 1M context, session cost $1.96 over 47 minutes. Recorded at 1x, no speedup."><br><sub>Live example: an <a href="https://github.com/can1357/oh-my-pi">omp</a> coding session served by this project's own box —
<b>Qwen4-35B-A3B</b> (jade on <b>jade-pro6000</b>, instabox <b>RTX PRO 6000</b>, 96 GB, 1M-token context,
$3.19/h). One box, a few dollars, and the agent keeps working. Recorded at <b>1× speed</b> — no speedup, what you see is
what the session actually took.</sub></p>

### 5. Stop and clean up

Stop the box when you are done (`jadebox stop`, or the box tab) — you keep the disks and weights, and pay nothing
while it is stopped. Delete it (`jadebox delete --yes`) to remove the box, its weights and its tailnet node
entirely. The box also powers itself off after 60 idle minutes on its own.

## How it works

```
Mac (JadeBar → bin/jadebox → instabox CLI)
        │ create / start / stop / delete
        ▼
instabox RTX 5090 box ── jade (127.0.0.1:8087) ── tailscale serve ──► https://jade-5090.<tailnet>.ts.net/v1
                                                                          ▲
                                     your laptop, agents, other tailnet devices
```

On create, the box installs the CUDA 13 toolkit and Tailscale, trusts your SSH public key, runs jade's own
`./setup.sh --service` (build, ~36 GB of pinned, checksummed weights), and publishes the server to your tailnet.
jade and Tailscale start at boot, so later starts are back in about a minute with the weights already on disk.
Boxes without systemd (instabox's gVisor GPU templates) use `box/services.sh` instead, started by an instabox
data-init hook.

## Requirements

- macOS 14+ with Swift (Command Line Tools are enough), `jq`, `python3`
- An [Instabox](https://instabox.sh) account on a paid plan (GPU boxes), signed in with the `instabox` CLI
- [Tailscale](https://tailscale.com) on the Mac, with MagicDNS; turn on HTTPS certificates for `https://` endpoints
  (otherwise it falls back to `http://…:8087`, still only inside the tailnet)

## CLI

Everything JadeBar does goes through `bin/jadebox`:

```bash
bin/jadebox gpus              # GPUs, runtime (jade or strata), price, default model id
bin/jadebox create [--gpu G] [--runtime R] [--model M]  # new box; M is the served model id (default: derived)
bin/jadebox ls                # boxes this Mac knows; * marks the default
bin/jadebox use NAME          # make NAME the default box (or pass --box NAME to any command)
bin/jadebox cancel            # stop waiting in line for a GPU (a queued create is deleted)
bin/jadebox resume            # finish a create that was interrupted
bin/jadebox start | stop      # boot / shut down; disks and weights stay
bin/jadebox status [--json]   # state, endpoint, last tok/s, uptime, session cost
bin/jadebox cost [--json]     # bill pivot: rate, this run's uptime and cost, day/month projection
bin/jadebox logs              # follow setup, else the server's journal
bin/jadebox ssh               # SSH over the tailnet with your key
bin/jadebox endpoint          # print the base URL
bin/jadebox tailscale         # this Mac's tailnet account and the credential new boxes will use
bin/jadebox tailscale-box     # this box's tailnet state and how it joined
bin/jadebox tailscale-up      # join this box to the tailnet now
bin/jadebox omp [off] [--default]  # add this box's model to omp (provider "instabox"); --default also makes it omp's global default
bin/jadebox pi-config         # pi provider JSON
bin/jadebox diag              # one debug report: Mac action log, instabox console/operations, box logs
bin/jadebox delete --yes      # remove the box, its weights and its tailnet node
```

## Configuration

Defaults live in [config.env](config.env). Put your own values in `config.local.env` (git-ignored).

| Setting | Default | |
|---|---|---|
| `GPU_PROFILES` | all instabox GPUs | per GPU: instabox type, template, $/h, title, VRAM, runtime, Strata build, context |
| `DEFAULT_GPU` | `rtx5090` | GPU for `create` without `--gpu`; boxes are named `<runtime>-<gpu>` (`jade-5090`, `strata-4090`), then `-2`, ... |
| `STRATA_DEFAULT_BUILD` | `Ultra` | Strata build for `--runtime strata` on a jade GPU (Compact 12–16 GB, Balanced 24 GB, Ultra 32 GB+) |
| `GPU_QUEUE_TIMEOUT` | `30m` | how long to wait in line for a free GPU (up to 24h) |
| `QWEN4_MAX_CTX` | `1048576` | context length when a profile names none (jade default 262144, max 2096128) |
| `IDLE_STOP_MINUTES` | `60` | power off after this long idle; `0` never |
| `SSH_PUBKEY` | `~/.ssh/id_ed25519.pub` | key added to the box |
| `TS_TAGS`, `TS_OAUTH_TAG` | –, `tag:llm` | tailnet tags for the node |

Default model ids chosen in JadeBar's Models tab (or `create --model`) are stored per GPU in
`~/.config/instabox-llm/default-models.json`; every later create on that GPU serves that id.

## Cost

Instabox bills by the second, only while the box runs (GPU plus the box's fixed vCPU and memory):

| GPU | VRAM | Runtime | Per hour |
| - | - | - | - |
| T4 | 16 GB | Strata Compact, 128K ctx | $0.57 |
| RTX 4090 | 24 GB | Strata Balanced, 256K ctx | $0.69 |
| L4 | 24 GB | Strata Balanced, 256K ctx | $0.77 |
| RTX 5090 | 32 GB | jade, 1M ctx | $1.10 |
| A100 | 40 GB | Strata Ultra, 1M ctx | $2.29 |
| RTX PRO 6000 | 96 GB | jade, 1M ctx | $3.19 |
| H100 | 80 GB | Strata Ultra, 1M ctx | $3.68 |

A stopped box costs only its 200 GiB disk, which a Pro plan's included storage covers. See
[Instabox pricing](https://instabox.sh/docs/pricing.md) for current numbers.

## Security

- The Tailscale key or OAuth secret stays in macOS Keychain and reaches the box on stdin; it is never written to
  arguments, files, logs or snapshots.
- jade has no authentication, and Strata runs with `--access local --no-api-key`. It listens on `127.0.0.1` in the box and only
  `tailscale serve` exposes it, to your
  tailnet. Anyone on your tailnet can use it: restrict that with your tailnet policy if needed.

## Limitations

- One model (Qwen4-35B-A3B, unsloth UD-Q4_K_XL) and one request at a time: jade is built for a single user. The
  served model *id* can be changed per box, but the weights, quant and context are fixed.
- The RTX 5090 box has 24 GiB of RAM; jade recommends 32 GB (11.5 GB stays pinned). It meets jade's 16 GB minimum.
- JadeBar is macOS only; the CLI needs macOS too (Keychain).
- Strata on the A100 and H100 is untested: Strata lists RTX 20–50 cards (the T4 is Turing, the L4 Ada).
  Strata's `/metrics` may name things differently from jade's, so its speed figures can stay empty.
- GPU availability depends on Instabox capacity; create and start wait in line when none is free.

## Project layout

- [bin/jadebox](bin/jadebox): the CLI; JadeBar only calls it
- [box/bootstrap.sh](box/bootstrap.sh): runs in the box (`base`, then `jade` or `strata`)
- [box/idle-stop.sh](box/idle-stop.sh): systemd timer that powers an idle box off
- [mac/JadeBar](mac/JadeBar): SwiftUI menu bar app; [mac/build.sh](mac/build.sh) installs it

## Contributing

Issues and pull requests are welcome. Before sending a change:

```sh
shellcheck -x bin/jadebox box/*.sh mac/build.sh tests/coverage.sh   # lint
bats tests/jadebox.bats                                              # CLI tests (brew install bats-core)
tests/coverage.sh                                                   # bash line coverage for bin/jadebox
cd mac/JadeBar && swift build && swift test                         # app build + tests
```

CI runs the same checks on every push and pull request (`.github/workflows/ci.yml`).

## Acknowledgements

- [jade](https://github.com/c4pt0r/jade) for the inference engine and its RTX 5090 tuning
- [Strata](https://github.com/Niko1221/Strata) for the engine on every other GPU
- [Qwen](https://huggingface.co/Qwen) for Qwen4-35B-A3B, and [unsloth](https://huggingface.co/unsloth) for the GGUF
- [Instabox](https://instabox.sh) for the GPU boxes, and [Tailscale](https://tailscale.com) for the private network

## License

[MIT](LICENSE) © 2026 Colin Su# CI smoke test
