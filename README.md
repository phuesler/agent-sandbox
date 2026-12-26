# agent-sandbox (`abox`)

[![test](https://github.com/phuesler/agent-sandbox/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/phuesler/agent-sandbox/actions/workflows/test.yml)

Run coding agents (**Claude Code, Codex, opencode, Gemini CLI, Mistral Vibe, pi, omp**, or any agent you add) inside Incus **system containers** or **VMs**, by default in each agent's own automatic permission mode. Each sandbox:

- sees **only one project directory** from the host, mounted at `/work`
- is the agent's own OS: passwordless root, Docker, Compose, `tc`/netns. The agent can install or tune anything, and snapshots let you roll it back
- runs Ubuntu 24.04 LTS by default. NixOS is available as an experiment
- reaches the internet **only through an allowlisting proxy**, with a per-sandbox, time-limited "open" toggle
- can have several agents installed side by side. One of them is the project's default

```
host (Ubuntu 24.04)
├── incus ── aboxbr0 10.88.0.0/24 ──┬── sandbox A (container)  /work ← ~/code/proj-a   agents: claude, codex
│                                  └── sandbox B (VM)         /work ← ~/code/proj-b   agents: opencode
│                                        └── dockerd → compose networks, netem, ...
├── abox egress filter  10.88.0.1:3128-3130  hostname allowlist (explicit proxy + transparent HTTPS/HTTP), logs denials
└── nftables table inet abox forward: drop everything except per-IP "open" set
                            input:   only DNS, DHCP, proxy from the bridge
```

## Install (once)

```bash
make install                    # builds bin/abox (Go 1.24, see .tool-versions) and links ~/.local/bin/abox
                                # no Go? make docker-build link
sudo abox host install          # Incus from Zabbly (or --distro-incus), egress filter + firewall
newgrp incus-admin              # or log out/in
abox doctor
```

`abox` is a single static binary with no runtime dependencies. Everything it needs is built in: the agent plugins, Incus profiles, egress and systemd templates, and default settings. Copy it anywhere; the repo is only needed to build it.

`sudo abox host install` installs Incus and nftables, creates the storage pool and the `aboxbr0` bridge, and sets up the egress layer. It also writes the settings to `/etc/abox/config.env`. That file is root-owned, so nothing in a sandbox can change it. After editing it, or after rebuilding with a changed allowlist or new agents, run `sudo abox host apply`.

Host Docker keeps running untouched. The only change is two `DOCKER-USER` accept rules for `aboxbr0`. Docker's `FORWARD DROP` policy would otherwise break Incus networking.

## Daily use: `abox`

Run it from any project directory, or any subdirectory of one:

```bash
cd ~/code/myproj
abox                      # 1st time: asks name/type/image/agents, creates the sandbox, runs the default agent
abox                      # later: starts the sandbox if stopped, runs the default agent in the same subdir
abox codex                # run a specific agent (offers to enable it for this project)
abox claude -- --resume   # arguments after -- go to the agent
abox agents               # available agents, which this project uses, how each one logs in
abox agent add opencode   # enable + install more agents; agent rm / default / update
abox secret set OPENAI_API_KEY ~/.secrets/openai      # env var in the sandbox (value stays in the host file)
abox ls                   # all projects: agents, state, IP, egress (open/allowlist), snapshots
abox addon add browser    # headless Chrome the agents can drive (see "Web apps" below)
abox image ls             # base image new sandboxes are cloned from (see below)
abox port 3000            # http://localhost:3000 on this machine -> port 3000 in the sandbox
abox port tailscale0:3000 # same app on your tailnet/VPN (any interface or IP, like docker -p)
abox shell | root         # shell in the sandbox (same subdir) | root shell
abox exec -- make test    # one-off command in the sandbox
abox net open 20          # unrestricted internet for this project for 20 min (net close / net log)
abox snap pre-upgrade ; abox restore pre-upgrade      # restore without label = 'clean'
abox set memory=16GiB cpus=8                          # applied live
abox set type=vm && abox rebuild                      # type/image/disk need a rebuild
abox down --all ; abox up --all
abox rm                   # delete sandbox + unregister (project files untouched)
abox doctor               # check host setup, services, registry
abox -p other-proj shell  # target another project by name or path
eval "$(abox completion)" # bash completion (put in ~/.bashrc)
```

Projects are recorded in `~/.config/abox/projects.toml` (`abox edit`), with defaults for type, image and agents under `[defaults]`. If no agent default is set there, `ABOX_DEFAULT_AGENTS` from `/etc/abox/config.env` applies. The registry lives on the host on purpose: nothing inside a sandbox can change its own resources, agents, secrets or egress.

The registry is the source of truth. If a sandbox is missing an agent or secret the registry lists, `abox` installs it. That happens after `abox agent add`, and after restoring an older snapshot. If an agent fails to install, the failure is a warning, unless you're trying to run that agent or asked for it with `up` or `agent`. `abox net open` never installs anything, so you can always open egress to fix a blocked download.

Sandboxes are ordinary Incus instances (`incus list user.abox=true`). If you created or changed them outside `abox`, `abox import` registers them.

### Permission modes

Each project has a mode that decides how the agent is started. Set it with `abox set mode=...`, or override it for a single run with `abox --ask`, `abox --auto` or `abox --bypass`. `abox ls` and `abox status` show it, and every run prints it.

| mode | meaning | claude | codex | gemini | opencode | vibe | pi | omp |
|---|---|---|---|---|---|---|---|---|
| `ask` | asks before edits and commands | `--permission-mode manual` | read-only sandbox, asks on request | `--approval-mode default` | edit/bash/webfetch: ask | `--approval-policy never` | abox gate extension: every non-read-only tool call asks | `--approval-mode always-ask` |
| **`auto`** (default) | the agent's own automatic mode: routine actions run, risky ones are checked or asked | `--permission-mode auto` | `--approve-for-me` (automatic review, Codex's own workspace sandbox) | `--approval-mode auto_edit` | edits and webfetch allowed, shell commands ask | `--approval-policy smart-approve` | abox gate extension: edits allowed, shell commands ask | `--approval-mode write` (reads and edits run; shell, eval and subagents ask) |
| `bypass` | no permission checks; the sandbox is the only boundary | `--dangerously-skip-permissions` | `--dangerously-bypass-approvals-and-sandbox` | `--yolo` | everything allowed | `--approval-policy auto-approve` | no gate (pi's default) | `--approval-mode yolo` |

Even in `bypass` mode the sandbox limits the damage: only the project directory is visible, only allowlisted domains are reachable, and no host credentials are present. But `/work` is your real project directory, so the agent can delete or overwrite anything in it, and it can use any API key or token you gave it. Commit often, and prefer `auto` unless you are watching.

Codex's own sandbox (used by `ask` and `auto`) needs user namespaces, which Ubuntu restricts through AppArmor. The codex plugin installs a narrow AppArmor profile inside the sandbox that allows them only for Codex's bundled `bwrap`.

### Git worktrees

Only the project directory is shared, so worktrees made in the sandbox belong inside it, e.g. `/work/.worktrees/<name>`. Anywhere else they exist only in the sandbox and are lost with it. Add `.worktrees/` to the project's `.git/info/exclude`, and tell the agent, e.g. in `CLAUDE.md`:

> When running in `/work`, create git worktrees under `/work/.worktrees/<name>`, never elsewhere, and never run `git worktree prune`.

- Git stores absolute paths in worktrees, so git commands inside these only work in the sandbox. Files, commits and branches are visible on the host as usual.
- Worktrees you have next to the project on the host aren't visible in the sandbox, and git there considers them deleted. Protect them from being pruned with `git worktree lock <path>` on the host.

### Credentials

Every agent runs as user `agent` (with your host uid) and keeps its login inside the sandbox. The host's `~/.claude`, `~/.codex`, `~/.omp`, SSH keys and Docker socket are never mounted. `abox agents` prints how each agent authenticates:

| agent | interactive login | API key (`abox secret set KEY FILE`) |
|---|---|---|
| claude | `/login` inside claude, then paste the code; or reuse the host's login (see below) | `ANTHROPIC_API_KEY` |
| codex | `codex login --device-auth` | `OPENAI_API_KEY`, then `printenv OPENAI_API_KEY \| codex login --with-api-key` |
| opencode | `opencode auth login` | provider keys, e.g. `ANTHROPIC_API_KEY`, `OPENROUTER_API_KEY` |
| gemini | browser flow can't reach the sandbox | `GEMINI_API_KEY` |
| vibe | browser flow can't reach the sandbox | `MISTRAL_API_KEY` |
| omp | `omp login <provider>` (or `/login`); if the callback can't reach the sandbox, paste the redirect URL with `/login <url>` | provider keys, e.g. `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `OPENROUTER_API_KEY` |
| pi | `/login` inside pi, then pick the provider | provider keys, e.g. `MISTRAL_API_KEY`, `ANTHROPIC_API_KEY`, `OPENAI_API_KEY` |

Secrets are exported in the sandbox's login shells from `~/.abox-env` (mode 600). The registry only stores where the value comes from: the path of a host file (absolute or `~/`), or `keyring:NAME` for the desktop keyring entry that `secret-tool lookup service NAME` finds (Secret Service, e.g. GNOME Keyring). The keyring only protects the host copy: inside the sandbox the value is plaintext, and so are copies in its snapshots. `abox secret sync` re-pushes the values after you rotate a key. For git push, create a deploy key or fine-grained token per project inside the sandbox.

#### Reuse the host's Claude login

Set this once for all projects that have the claude agent (`abox edit`):

```toml
[defaults]
claude_login = "host"   # sets CLAUDE_CODE_OAUTH_TOKEN in the sandbox from this machine's Claude login
```

Or per project: `abox set claude_login=host`. `abox set claude_login=sandbox` opts a project out, and the token is removed on the next `abox` run. A `CLAUDE_CODE_OAUTH_TOKEN` or `ANTHROPIC_API_KEY` set with `abox secret set` takes precedence.

- The token is short-lived (hours) and is pushed again on every `abox` run. The refresh token, which can renew the login, never leaves the host.
- A running session can't renew its token. When it expires, exit and run `abox claude -- --continue`. If the host's token has expired too, abox tells you to use `claude` on the host first, which renews it.
- Until it expires, anything in the sandbox can read the token and use it with the full permissions of your Claude Code login.
- For sessions that must run longer than that, use `claude_login=sandbox` and `/login` inside the sandbox.

#### Default secrets for new projects

Secrets under `[defaults.secrets]` in `~/.config/abox/projects.toml` (`abox edit`) are copied into every project you register from then on:

```toml
[defaults.secrets]
OPENROUTER_API_KEY = "keyring:openrouter"   # secret-tool store --label=OpenRouter service openrouter
```

Existing projects are not changed; use `abox secret set` there. To opt a project out, run `abox add --no-create`, then `abox secret rm KEY` before starting it. Every sandbox with a secret can read it, whichever agents it runs.

### Adding another agent

Create `agents/<name>/` with three files (see `agents/README.md`), rebuild with `make install`, then run `sudo abox host apply` so its domains are allowed. No Go code changes are needed: `abox agents` lists it, and `abox <name>` runs it.

## Fast sandbox creation: the base image

New Ubuntu sandboxes are copy-on-write clones of a local base image (`abox-base-container`, or `abox-base-vm` for VMs). The image already contains the OS packages, Docker and the agents your projects use. Creating a sandbox takes about 5 seconds instead of several minutes. The image is about 1.2 GB; clones share it copy-on-write.

- The image is built automatically by the first `abox add` (about 7 minutes, once per sandbox type). It's rebuilt automatically only when its OS setup changes (`profiles/abox-base.yaml`, the Ubuntu image or the proxy settings).
- Changing an agent or add-on installer doesn't trigger a rebuild. Every new sandbox runs the current installers of its agents, which skip what the image already has. An agent added to abox later is downloaded per sandbox until you run `abox image build`.
- `abox image ls` shows its age and status. `abox image build [--vm]` rebuilds it to pick up package and agent updates; `abox doctor` reminds you after 14 days.
- The image never contains a project, secrets or agent logins. It's built from a fresh sandbox, and per-instance state (machine ID, SSH host keys, cloud-init state, logs, caches) is reset so every clone gets its own identity.
- `ABOX_IMAGE_AGENTS` in `/etc/abox/config.env` limits which agents are preinstalled. Empty means the default agents plus those your projects use when the image is built.
- Add-on binaries are preinstalled too (`ABOX_IMAGE_ADDONS`, empty means all, `none` means none), but add-ons stay opt-in. Without `abox addon add browser`, no agent gets a browser tool. Enabling it only registers the tool, which takes a few seconds instead of minutes.
- NixOS sandboxes are still provisioned from scratch.

## Web apps: browser and port forwarding

Agents can check their own work in a real browser, and you can watch the same app from your machine:

```bash
abox addon add browser    # headless Chrome + Playwright MCP server, registered with every agent
abox port 3000            # http://localhost:3000 here -> the dev server in the sandbox
abox port 8080:3000       # different host port
abox port                 # list with URLs; abox port rm 3000 to stop
```

- **Browser add-on:** installs Google Chrome (run headless; from `dl.google.com`, the only extra allowlist entry) and the [Playwright MCP server](https://github.com/microsoft/playwright-mcp) inside the sandbox and registers it as `playwright` with Claude, Codex, Gemini, opencode, Vibe, pi and omp. That includes agents you add later. Agents can then navigate, click, fill in forms, read the page and take screenshots. The browser is headless and keeps no profile. It reaches the app under test on `localhost` directly. Every other site goes through the egress proxy, so the allowlist applies: an app that loads fonts or scripts from a CDN may need `abox net open` or extra allowlist entries.
- **Port forwarding:** see [Port forwarding](#port-forwarding-local-vpn-lan) below; forwards can also be bound to a VPN interface.
- Add-ons are not available for NixOS sandboxes yet.

## Port forwarding: local, VPN, LAN

`abox port [ADDRESS|INTERFACE:][HOSTPORT:]SANDBOXPORT` works like `docker -p`:

```bash
abox port 3000                  # local only: 127.0.0.1:3000 (VMs: the bridge address, see below)
abox port 8080:3000             # local only, host port 8080
abox port tailscale0:3000       # on the current address of an interface: tailscale0, wt0 (NetBird), zt... (ZeroTier)
abox port 100.64.1.2:8080:3000  # on a specific address ([v6addr]:... for IPv6, containers only)
abox port 0.0.0.0:3000          # all interfaces, including your LAN (abox warns)
abox port                       # list with URLs and state
abox port rm tailscale0:3000    # remove (same address + host port)
```

- Forwards are Incus proxy devices, stored with the project and restored after `restore`/`rebuild`. Interface names are resolved to their current IPv4 address each time forwards are applied, so a changed VPN address is picked up. If an interface is down, that forward is skipped with a warning.
- Who can reach a VPN-bound port is decided by that VPN: Tailscale ACLs (MagicDNS names work, e.g. `http://<host>.<tailnet>.ts.net:3000`), ZeroTier flow rules, NetBird access policies. NetBird enforces its policies with a firewall on the receiving machine, so the port must be allowed by a NetBird policy, even for connections from the host itself.
- Sandboxes still can't reach your VPNs or LAN themselves: egress blocks private, CGNAT (Tailscale/NetBird) and RFC 1918 (ZeroTier) ranges.
- **Containers** use a userspace proxy, so the app may listen on `localhost`.
- **VMs** only support NAT forwards (Incus). The app must listen on `0.0.0.0`, and abox pins the VM's current address. NAT can't serve `127.0.0.1`, so a VM's local-only forward listens on the bridge address instead (`http://10.88.0.1:3000`). The firewall keeps the sandbox subnet unreachable from other interfaces, so it stays local.

## Container or VM?

| | container (`--container`, default) | VM (`--vm`) |
|---|---|---|
| start / RAM overhead | seconds / small | ~20 s / ~0.5–1 GiB |
| kernel | host's (modules preloaded via profile) | own: any module, sysctl, eBPF, kernel version |
| isolation | unprivileged userns + nesting | hardware virtualization |
| use for | normal projects, most Compose setups | heavy network simulation, kernel-level work, untrusted code |

Both run the same Docker/Compose stack. Copy `examples/netsim` into a project and run `bash test.sh` inside the sandbox. It exercises two Compose networks, `tc netem` latency, and a network partition.

## Egress

- Sandbox HTTPS (port 443) and HTTP (port 80) is redirected by nftables to the **abox egress filter** on the host. The filter reads the hostname from the TLS handshake (SNI, nothing is decrypted) or the HTTP `Host` header, checks it against the allowlist, and connects out by that name. This also works for containers inside the sandbox and for tools that ignore proxy settings. Guests additionally get `http(s)_proxy=http://10.88.0.1:3128`, the same filter as an explicit proxy. All other direct connections are dropped.
- The filter refuses destinations that resolve to private, loopback, link-local or CGNAT addresses, even for allowlisted names, which prevents DNS rebinding into your LAN. It runs as an unprivileged system user and listens on the bridge address only; nftables additionally drops its ports on every other interface. Private (RFC 1918), link-local and CGNAT ranges are blocked even when a sandbox is open.
- The allowlist is `egress/allowlist.txt` plus `agents/*/allowlist.txt` for the agents in `ABOX_AGENTS_ENABLED` (`/etc/abox/config.env`; empty means all). `abox host apply` merges the lists and drops overlapping entries. The allowlist is global, not per sandbox: a sandbox with only Claude can still reach the OpenAI API if Codex is enabled on the host.
- Your own domains (e.g. a custom provider API like Requesty) go in `/etc/abox/allowlist.extra` on the host — one per line, same `.example.com` syntax. `sudo abox host apply` merges that file too, so adding one needs **no rebuild**: `echo ".requesty.ai" | sudo tee -a /etc/abox/allowlist.extra && sudo abox host apply`.
- `abox net log` lists blocked destinations per sandbox. Add what you need to the allowlist (extra file for personal additions, repo files for agent defaults), rebuild only if you edited repo files, then run `sudo abox host apply`. Re-applying closes any open sandboxes.
- `abox net open 20` gives the sandbox unrestricted internet for 20 minutes (the redirect is skipped and direct connections are allowed). `abox net close` ends it early.
- QUIC (HTTP/3 over UDP) and non-HTTP protocols such as git over SSH are not filtered by name and stay blocked; clients fall back to HTTPS over TCP, or use `abox net open`.
- Known residual channels: DNS queries (the bridge resolver forwards upstream), allowlisted shared hosts such as `.githubusercontent.com` and `.openai.com`, and domain fronting on CDNs that still allow it (the hostname is checked, the encrypted request inside is not).

## NixOS (experimental)

```bash
abox add ~/code/proj --image nixos [--vm] --agent claude,codex
```

`nixos/abox.nix` is installed as `/etc/nixos/abox.nix` and imported. It sets up the proxy, Docker and the `agent` user. Agents come from nixpkgs (`AGENT_NIXPKG`) through a generated `/etc/nixos/abox-agents.nix`, and `agent update` runs `nixos-rebuild switch --upgrade` there. The agent can change the OS declaratively (`sudo nixos-rebuild switch`, with `--rollback` to undo). Ask it to keep OS changes it depends on in the project repo, for example as `/work/.sandbox/*.nix`. Use Ubuntu for projects that require 24.04.

## Files

| path | purpose |
|---|---|
| `cmd/abox/` | `abox` source: CLI, registry, Incus operations (`sandbox.go`), host setup (`host.go`), egress filter (`proxy.go`) |
| `assets.go` | embeds the directories below into the binary |
| `config.env` | default settings (copied to `/etc/abox/config.env` by `host install`) |
| `agents/<name>/` | agent plugins: `agent.conf`, `install.sh`, `allowlist.txt` |
| `addons/<name>/` | add-ons (e.g. `browser`): `addon.conf`, `install.sh`, `allowlist.txt` |
| `profiles/*.yaml` | Incus profiles (reloaded whenever a sandbox is created; limit changes apply to existing sandboxes) |
| `egress/` | base allowlist, nftables template (firewall + transparent redirects), `abox-net` root helper (target of the sudo rule) |
| `systemd/` | `abox-egress.service`, `abox-proxy.service`, Docker/Incus forward fix, logrotate |
| `nixos/abox.nix` | NixOS module for `--image nixos` |
| `examples/netsim/` | Compose networking smoke test |

## Troubleshooting

- Agent install fails: run `abox net log`. Usually the agent's download host isn't in the allowlist yet, so add it, rebuild and run `sudo abox host apply`. As a one-off, `abox net open 10 && abox up && abox net close` also works.
- Provisioning fails: run `abox root` and look at `/var/log/cloud-init-output.log`.
- No network in guests: run `abox doctor`, `systemctl status abox-egress abox-proxy` and `sudo nft list table inet abox`. If ufw or firewalld is active, allow `aboxbr0`.
- Docker inside a container fails: use `--vm` for that project. It happens with exotic storage drivers or AppArmor interactions.

