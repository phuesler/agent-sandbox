#!/bin/bash
# Runs inside the sandbox as the agent user (login shell: proxy env set).
# The official installer fetches uv (astral.sh, binary from github.com) and
# installs the `vibe` binary into ~/.local/bin via uv.
set -euo pipefail
if [[ -n ${ABOX_AGENT_UPDATE:-} ]] || ! command -v vibe >/dev/null; then
  curl -fsSL https://mistral.ai/vibe/install.sh | bash
fi
