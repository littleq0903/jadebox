# instabox-llm

**Your own OpenAI-compatible API on demand.** Spin up Qwen4-35B-A3B on a cloud RTX 5090 in one click, reach it
privately over your tailnet, and shut it down when you are done.

When your OpenAI or Claude subscription runs out mid-session, you should not have to stop working. instabox-llm
borrows an RTX 5090 from [instabox](https://instabox.sh), runs [jade](https://github.com/c4pt0r/jade), a fast
single-user inference engine for Qwen4-35B-A3B, and serves it as an OpenAI-compatible endpoint that only your devices
can see. Point your coding agent at it, keep going, and stop the box when your quota is back. You pay by the second,
only while it runs.

<sub>Powered by Instabox</sub>

## Features

- **One-click GPU**: creates, starts, stops and deletes instabox GPU boxes, an RTX 5090 ($1.10/h) or an RTX PRO 6000
  ($3.19/h); waits in line when none is free, and can leave the line. Several boxes at once, each remembered by name.
- **Fast and long**: jade's 5090 reference setup, ~500–1200 tokens/s decode, tens of thousands of prompt tokens/s,
  **1M-token context** (K/V int8 past 256K, 4-bit past 512K).
- **OpenAI-compatible**: `/v1/chat/completions` with streaming, tool calls and `reasoning_effort`; works with the
  OpenAI SDKs, pi, omp and other OpenAI-compatible clients.
- **Private by default**: the API is reachable only inside your Tailscale network, over HTTPS. Nothing is published
  to the internet.
- **Menu bar control**: **JadeBar** shows state, endpoint, speed and session cost, and starts, stops, creates and
  deletes the box. Sounds and a notification when it is ready.
- **Cost guard**: the box powers itself off after 60 idle minutes (no requests, no GPU load, no SSH session).
- **Agent hand-off**: one switch makes it the default model in [omp](https://github.com/can1357/oh-my-pi); one
  command prints a [pi](https://github.com/badlogic/pi) provider block.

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
`./setup.sh --service` (build, ~37 GB of pinned, checksummed weights), and publishes the server to your tailnet.
jade and Tailscale start at boot, so later starts are back in about a minute with the weights already on disk.

## Requirements

- macOS 14+ with Swift (Command Line Tools are enough), `jq`, `python3`
- An [instabox](https://instabox.sh) account on a paid plan (GPU boxes), signed in with the `instabox` CLI
- [Tailscale](https://tailscale.com) on the Mac, with MagicDNS; turn on HTTPS certificates for `https://` endpoints
  (otherwise it falls back to `http://…:8087`, still only inside the tailnet)

## Quick start

```bash
git clone <this repo> instabox-llm && cd instabox-llm
mac/build.sh                  # builds JadeBar into ~/Applications and opens it
```

1. **Tailscale access** (JadeBar ⋯ → Tailscale Key…, or `bin/jadebox set-authkey`; stored in macOS Keychain):
   - **Nothing saved**: Create opens a Tailscale login page in your browser; approve the box once.
   - **OAuth client secret** (`tskey-client-…`), fully automatic: admin console → Settings → OAuth clients, scope
     `auth_keys` (write), tag `tag:llm`, and `"tag:llm": ["autogroup:admin"]` under `tagOwners` in your tailnet
     policy. Boxes join pre-approved; the secret does not expire.
   - **Auth key** (`tskey-auth-…`): a reusable key from Settings → Keys (expires after at most 90 days).
2. Click **Create**. The first setup takes roughly 20–40 minutes once a GPU is assigned; `bin/jadebox logs` follows it.
3. When the icon turns green, copy the endpoint, or flip **omp default**.

```bash
curl https://jade-5090.<tailnet>.ts.net/v1/chat/completions -H 'Content-Type: application/json' -d '{
  "model": "Qwen4-35B-A3B",
  "messages": [{"role": "user", "content": "Write a haiku about GPUs."}]
}'
```

## CLI

Everything JadeBar does goes through `bin/jadebox`:

```bash
bin/jadebox create [--gpu G]  # new box (rtx5090 or pro6000), full setup (background), joins your tailnet
bin/jadebox ls                # boxes this Mac knows; * marks the default
bin/jadebox use NAME          # make NAME the default box (or pass --box NAME to any command)
bin/jadebox cancel            # stop waiting in line for a GPU (a queued create is deleted)
bin/jadebox resume            # finish a create that was interrupted
bin/jadebox start | stop      # boot / shut down; disks and weights stay
bin/jadebox status [--json]   # state, endpoint, last tok/s, uptime, session cost
bin/jadebox logs              # follow setup, else jade's journal
bin/jadebox ssh               # SSH over the tailnet with your key
bin/jadebox endpoint          # print the base URL
bin/jadebox omp [off]         # make jade omp's default model, or restore the previous one
bin/jadebox pi-config         # pi provider JSON
bin/jadebox delete --yes      # remove the box, its weights and its tailnet node
```

## Configuration

Defaults live in [config.env](config.env). Put your own values in `config.local.env` (git-ignored).

| Setting | Default | |
|---|---|---|
| `GPU_PROFILES` | RTX 5090, RTX PRO 6000 | GPUs jade runs on: instabox type, template, $/h, title, VRAM |
| `DEFAULT_GPU` | `rtx5090` | GPU for `create` without `--gpu`; boxes are named `jade-5090`, `jade-pro6000`, then `-2`, ... |
| `GPU_QUEUE_TIMEOUT` | `30m` | how long to wait in line for a free GPU (up to 24h) |
| `QWEN4_MAX_CTX` | `1048576` | context length (jade default 262144, max 2096128) |
| `IDLE_STOP_MINUTES` | `60` | power off after this long idle; `0` never |
| `SSH_PUBKEY` | `~/.ssh/id_ed25519.pub` | key added to the box |
| `TS_TAGS`, `TS_OAUTH_TAG` | –, `tag:llm` | tailnet tags for the node |

## Cost

instabox bills by the second, only while the box runs: about **$1.10/hour** for the RTX 5090 box (GPU $0.99 +
14 vCPU + 24 GiB). A stopped box costs only its 200 GiB disk, which a Pro plan's included storage covers. See
[instabox pricing](https://instabox.sh/docs/pricing.md) for current numbers.

## Security

- The Tailscale key or OAuth secret stays in macOS Keychain and reaches the box on stdin; it is never written to
  arguments, files, logs or snapshots.
- jade has no authentication. It listens on `127.0.0.1` in the box and only `tailscale serve` exposes it, to your
  tailnet. Anyone on your tailnet can use it: restrict that with your tailnet policy if needed.

## Limitations

- One model (Qwen4-35B-A3B, unsloth UD-Q4_K_XL) and one request at a time: jade is built for a single user.
- The RTX 5090 box has 24 GiB of RAM; jade recommends 32 GB (11.5 GB stays pinned). It meets jade's 16 GB minimum.
- JadeBar is macOS only; the CLI needs macOS too (Keychain).
- GPU availability depends on instabox capacity; create and start wait in line when none is free.

## Project layout

- [bin/jadebox](bin/jadebox): the CLI; JadeBar only calls it
- [box/bootstrap.sh](box/bootstrap.sh): runs in the box (`base`, then `jade`)
- [box/idle-stop.sh](box/idle-stop.sh): systemd timer that powers an idle box off
- [mac/JadeBar](mac/JadeBar): SwiftUI menu bar app; [mac/build.sh](mac/build.sh) installs it

## Contributing

Issues and pull requests are welcome. Run `shellcheck -x bin/jadebox box/*.sh mac/build.sh` and
`swift build` in `mac/JadeBar` before sending a change.

## Acknowledgements

- [jade](https://github.com/c4pt0r/jade) for the inference engine and its RTX 5090 tuning
- [Qwen](https://huggingface.co/Qwen) for Qwen4-35B-A3B, and [unsloth](https://huggingface.co/unsloth) for the GGUF
- [instabox](https://instabox.sh) for the GPU boxes, and [Tailscale](https://tailscale.com) for the private network

## License

[MIT](LICENSE) © 2026 Colin Su
