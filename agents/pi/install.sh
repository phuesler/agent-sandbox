#!/bin/bash
# Runs inside the sandbox as the agent user (login shell: proxy env set).
set -euo pipefail
if [[ -n ${ABOX_AGENT_UPDATE:-} ]] || ! command -v pi >/dev/null; then
  sudo /usr/local/lib/abox/ensure-node
  npm install -g --prefix "$HOME/.local" --ignore-scripts @earendil-works/pi-coding-agent@latest
fi
# One agent dir per abox permission mode, selected via PI_CODING_AGENT_DIR
# (see agent.conf). auth.json is shared with the default dir so /login
# credentials carry over to every mode.
for mode in ask auto bypass; do
  dir="$HOME/.pi/abox-$mode"
  mkdir -p "$dir"
  if [[ -f $HOME/.pi/agent/auth.json ]]; then
    ln -sfn "$HOME/.pi/agent/auth.json" "$dir/auth.json"
  fi
done
# Per-tool confirmation: ask = confirm everything, auto = edits allowed but
# shell commands ask, bypass = no confirmations (plus --yolo in agent.conf).
write() { # mode bash edit write
  printf '{\n  "$schema": "https://pi.dev/schemas/settings.schema.json",\n  "tools": { "bash": { "confirm": %s }, "edit": { "confirm": %s }, "write": { "confirm": %s } }\n}\n' \
    "$2" "$3" "$4" > "$HOME/.pi/abox-$1/settings.json"
}
write ask    true  true  true
write auto   true  false false
write bypass false false false
