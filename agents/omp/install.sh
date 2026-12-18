#!/bin/bash
# Runs inside the sandbox as the agent user (login shell: proxy env set).
# The official installer (omp.sh redirects to raw.githubusercontent.com) fetches
# the signed prebuilt binary from build.stencil.so / dl.stencil.so, verifies it
# with openssl and installs it as ~/.local/bin/omp.
set -euo pipefail
if [[ -n ${ABOX_AGENT_UPDATE:-} ]] || ! command -v omp >/dev/null; then
  curl -fsSL https://omp.sh/install | sh -s -- --binary
fi
