#!/bin/bash
# Runs inside the sandbox as the agent user (login shell: proxy env set).
set -euo pipefail
if [[ -n ${ABOX_AGENT_UPDATE:-} ]] || ! command -v claude >/dev/null; then
  curl -fsSL https://claude.ai/install.sh | bash
fi
# Skip the first-run wizard (theme, login): it appears even when a token is set
# with `abox secret set`. Without a token, use /login inside claude.
cfg=$HOME/.claude.json
[[ -s $cfg ]] || (umask 077; echo '{}' > "$cfg")
if [[ $(jq -r '.hasCompletedOnboarding' "$cfg") != true ]]; then
  (umask 077; jq '.hasCompletedOnboarding = true' "$cfg" > "$cfg.new") && mv "$cfg.new" "$cfg"
fi
