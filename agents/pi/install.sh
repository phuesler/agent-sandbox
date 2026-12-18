#!/bin/bash
# Runs inside the sandbox as the agent user (login shell: proxy env set).
set -euo pipefail
if [[ -n ${ABOX_AGENT_UPDATE:-} ]] || ! command -v pi >/dev/null; then
  sudo /usr/local/lib/abox/ensure-node
  npm install -g --prefix "$HOME/.local" --ignore-scripts @earendil-works/pi-coding-agent@latest
fi
# pi never asks before tool calls and has no permission flags. Modes ask and
# auto load this gate extension with -e (see agent.conf); it lives outside
# ~/.pi/agent/extensions so it is not auto-loaded in bypass mode.
mkdir -p "$HOME/.pi/abox" "$HOME/.pi/agent"
cat > "$HOME/.pi/abox/permission-gate.ts" <<'EOF'
// abox permission gate for pi. pi itself never asks before tool calls, so abox
// loads this extension (pi -e, see agent.conf) in modes ask and auto.
// ABOX_PI_MODE=ask:  confirm every tool call except read-only built-ins
// ABOX_PI_MODE=auto: confirm shell commands only (edits and writes run)
// Without a UI (print/json mode) calls that would need confirmation are blocked.
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const READ_ONLY = new Set(["read", "grep", "find", "ls", "tool_search"]);
const SHELL = new Set(["bash", "powershell"]);

export default function (pi: ExtensionAPI) {
	const mode = process.env.ABOX_PI_MODE === "ask" ? "ask" : "auto";

	pi.on("tool_call", async (event, ctx) => {
		const name = event.toolName;
		// codemode only orchestrates; the tools it calls are gated individually.
		if (name === "codemode") return undefined;
		const needs = mode === "ask" ? !READ_ONLY.has(name) : SHELL.has(name);
		if (!needs) return undefined;

		const input = event.input as Record<string, unknown>;
		const detail =
			typeof input.command === "string"
				? input.command
				: typeof input.path === "string"
					? input.path
					: JSON.stringify(input).slice(0, 500);

		if (!ctx.hasUI) {
			return { block: true, reason: `abox ${mode} mode: ${name} needs confirmation, but there is no UI` };
		}
		const ok = await ctx.ui.confirm(`Allow ${name}? (abox ${mode} mode)`, detail);
		return ok ? undefined : { block: true, reason: "Denied by the user" };
	});
}
EOF
# Migrate a login from the old per-mode agent dirs (~/.pi/abox-<mode>).
if [[ ! -e $HOME/.pi/agent/auth.json ]]; then
  for mode in auto ask bypass; do
    old=$HOME/.pi/abox-$mode/auth.json
    if [[ -f $old && ! -L $old ]]; then
      install -m 600 "$old" "$HOME/.pi/agent/auth.json"
      break
    fi
  done
fi
