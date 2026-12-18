#!/bin/bash
# Runs inside the sandbox as the agent user (login shell: proxy env set).
# Installs Google Chrome (used headless) + the Playwright MCP server and registers the
# server ("playwright") with every installed agent. Re-run by abox whenever an
# agent is added, so keep it idempotent and quick when nothing changed.
set -euo pipefail
MCP_PKG=@playwright/mcp
CHROME_DEB=https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb
log=/tmp/abox-browser-install.log

if [[ -n ${ABOX_AGENT_UPDATE:-} ]] || ! command -v playwright-mcp >/dev/null; then
  echo "browser: installing Playwright MCP server"
  sudo /usr/local/lib/abox/ensure-node
  npm install -g --prefix "$HOME/.local" "$MCP_PKG@latest"
fi
# Google Chrome stable from dl.google.com (Playwright's Chromium builds are served
# from storage.googleapis.com, which would open all of Google Cloud Storage to
# every sandbox). The package also adds Google's apt repo for updates.
if [[ -n ${ABOX_AGENT_UPDATE:-} ]] || ! command -v google-chrome >/dev/null; then
  echo "browser: downloading Google Chrome"
  if ! curl -fsSL -o /tmp/google-chrome.deb "$CHROME_DEB" 2>"$log"; then
    cat "$log" >&2; echo "Chrome download failed. Blocked hosts: abox net log" >&2; exit 1
  fi
  echo "browser: installing Chrome and ~110 system libraries (takes a while, longest in VMs)"
  sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y /tmp/google-chrome.deb >>"$log" 2>&1 \
    || { tail -5 "$log" >&2; exit 1; }
  rm -f /tmp/google-chrome.deb
fi

# The base image build only preinstalls the binaries; registering the MCP server
# with the agents happens per project (abox addon add browser).
[[ ${ABOX_ADDON_PHASE:-} == binaries ]] && exit 0

# Headless, in-memory profile; external pages go through the egress proxy
# (allowlist applies), the app under test on localhost is reached directly.
args=(--headless --isolated --browser chrome --output-dir /tmp/playwright-mcp)
if [[ -n ${https_proxy:-} ]]; then
  args+=(--proxy-server "$https_proxy" --proxy-bypass "localhost,127.0.0.1,::1")
fi
cmd=("$HOME/.local/bin/playwright-mcp" "${args[@]}")

if command -v claude >/dev/null; then
  claude mcp remove -s user playwright >/dev/null 2>&1 || true
  claude mcp add -s user playwright -- "${cmd[@]}" >/dev/null && echo "registered playwright MCP with claude"
fi
if command -v codex >/dev/null; then
  codex mcp remove playwright >/dev/null 2>&1 || true
  codex mcp add playwright -- "${cmd[@]}" >/dev/null && echo "registered playwright MCP with codex"
fi
if command -v gemini >/dev/null; then
  gemini mcp remove -s user playwright >/dev/null 2>&1 || true
  gemini mcp add -s user playwright "${cmd[@]}" >/dev/null && echo "registered playwright MCP with gemini"
fi
if command -v opencode >/dev/null; then
  # global config, merged with the per-mode abox-*.json files
  cfg=$HOME/.config/opencode/opencode.json
  mkdir -p "$(dirname "$cfg")"
  [[ -s $cfg ]] || echo '{"$schema": "https://opencode.ai/config.json"}' > "$cfg"
  jq --argjson c "$(printf '%s\n' "${cmd[@]}" | jq -R . | jq -s .)" \
     '.mcp.playwright = {type: "local", command: $c, enabled: true}' "$cfg" > "$cfg.new" && mv "$cfg.new" "$cfg"
  echo "registered playwright MCP with opencode"
fi
if command -v vibe >/dev/null; then
  vibe mcp remove playwright >/dev/null 2>&1 || true
  vibe_args=()
  for a in "${cmd[@]:1}"; do vibe_args+=(--arg "$a"); done
  vibe mcp add playwright --transport stdio --command "${cmd[0]}" "${vibe_args[@]}" >/dev/null \
    && echo "registered playwright MCP with vibe"
fi
if command -v omp >/dev/null; then
  # user-level MCP config of omp's default profile
  cfg=$HOME/.omp/agent/mcp.json
  mkdir -p "$(dirname "$cfg")"
  [[ -s $cfg ]] || echo '{}' > "$cfg"
  jq --arg c "${cmd[0]}" --argjson a "$(printf '%s\n' "${cmd[@]:1}" | jq -R . | jq -s .)" \
     '.mcpServers.playwright = {type: "stdio", command: $c, args: $a}' "$cfg" > "$cfg.new" && mv "$cfg.new" "$cfg"
  echo "registered playwright MCP with omp"
fi
if command -v pi >/dev/null; then
  # pi reads mcp.json from its agent dir; abox runs pi with one dir per
  # permission mode (PI_CODING_AGENT_DIR, see agents/pi), so register in all.
  for dir in "$HOME/.pi/agent" "$HOME/.pi/abox-ask" "$HOME/.pi/abox-auto" "$HOME/.pi/abox-bypass"; do
    [[ -d $dir ]] || continue
    cfg=$dir/mcp.json
    [[ -s $cfg ]] || echo '{"mcpServers":{}}' > "$cfg"
    jq --arg cmd0 "${cmd[0]}" --argjson args "$(printf '%s\n' "${cmd[@]:1}" | jq -R . | jq -s .)" \
       '.mcpServers.playwright = {command: $cmd0, args: $args}' "$cfg" > "$cfg.new" && mv "$cfg.new" "$cfg"
  done
  echo "registered playwright MCP with pi"
fi
