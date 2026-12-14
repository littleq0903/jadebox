# instabox-llm

[jade](https://github.com/c4pt0r/jade) (Qwen4-35B-A3B, UD-Q4_K_XL) on an [instabox](https://instabox.sh) RTX 5090,
at jade's 5090 reference setup: **1M context, K/V int8 past 256K and 4-bit past 512K**. The box joins your tailnet,
trusts your SSH key, and serves an OpenAI-compatible endpoint over Tailscale HTTPS only. **JadeBar**, a menu bar app,
shows its state and endpoint and starts, stops, creates and deletes it.

| | |
|---|---|
| Box | template `gpu-metal-inference`, `--gpu rtx5090`: 14 vCPU, 24 GiB RAM, 32 GB VRAM, 200 GiB `/data` |
| Cost | ~$1.10/h while running (GPU $0.99), nothing while stopped but storage |
| Endpoint | `https://jade-5090.<tailnet>.ts.net/v1`, model `Qwen4-35B-A3B`, any API key |
| Idle | the box powers itself off after 60 min with no requests, GPU load or SSH session |

## Requirements (Mac)

- `instabox` CLI signed in (`instabox whoami`), on a paid plan (GPU boxes)
- Tailscale running on the Mac, with MagicDNS; HTTPS certificates on for `https://` (else it falls back to `http://…:8087`)
- `jq`, `python3`, Swift toolchain (Command Line Tools are enough)

## Set up

1. Build and open the menu bar app:

   ```bash
   mac/build.sh
   ```

2. Pick how new boxes join your tailnet (JadeBar ⋯ → Tailscale Key…, or `bin/jadebox set-authkey`; kept in Keychain):
   - **Nothing saved**: Create opens a Tailscale login page in your browser; approve the box once.
   - **OAuth client secret** (`tskey-client-…`), fully automatic: admin console → Settings → OAuth clients, scope
     `auth_keys` (write), tag `tag:llm`. Add `"tag:llm": ["autogroup:admin"]` to `tagOwners` in your tailnet policy.
     Boxes join pre-approved as `tag:llm`; the secret does not expire.
   - **Auth key** (`tskey-auth-…`): reusable key from Settings → Keys. Expires after at most 90 days.

3. Click **Create** in the menu bar (or `bin/jadebox create`). It waits for a free RTX 5090, installs CUDA 13 and
   Tailscale, adds `~/.ssh/id_ed25519.pub`, then runs jade's `./setup.sh --service` in the background: build,
   ~37 GB of weights, first load. Expect tens of minutes the first time; `bin/jadebox logs` follows it.

4. When the icon turns green, point clients at the endpoint. The **omp default** switch in JadeBar makes jade omp's
   default model; switched on before setup finishes, it applies once the endpoint is up. Off restores the previous
   default. From a terminal: `bin/jadebox omp` / `bin/jadebox omp off`. Both omp files are backed up before each change.

## Daily use

```bash
bin/jadebox status          # state, endpoint, last tok/s, uptime, session cost
bin/jadebox stop            # disks and weights stay; billing stops
bin/jadebox start           # back to ready in about a minute (jade and Tailscale start at boot)
bin/jadebox ssh             # ssh over the tailnet with your key
bin/jadebox pi-config       # pi provider JSON for ~/.pi/agent/models.json
bin/jadebox delete --yes    # box, weights and tailnet node gone
```

Settings live in [config.env](config.env); put overrides in `config.local.env` (git-ignored).

## Layout

- [bin/jadebox](bin/jadebox): every action; JadeBar only calls it
- [box/bootstrap.sh](box/bootstrap.sh): runs in the box (`base`, then `jade`)
- [box/idle-stop.sh](box/idle-stop.sh): systemd timer that powers an idle box off
- [mac/JadeBar](mac/JadeBar): SwiftUI `MenuBarExtra` app; [mac/build.sh](mac/build.sh) installs it to `~/Applications`

## Notes

- The Tailscale key or OAuth secret stays in Keychain. It reaches the box on stdin (`tailscale up --auth-key=file:/dev/stdin`),
  never in arguments, files or snapshots.
- jade has no authentication; it listens on `127.0.0.1` and only `tailscale serve` exposes it, to your tailnet.
- The 5090 box has 24 GiB of RAM; jade recommends 32 GB (11.5 GB stays pinned). It meets jade's 16 GB minimum.
