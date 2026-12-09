#!/bin/sh
# Idempotent — runs on every deploy via the hermes-webapp-init service.
# webapp.* has no env var equivalent (HERMES_WEBAPP_* doesn't exist, and
# ${VAR} port expansion has a known bug — NousResearch/hermes-agent#160418),
# so it's set directly in config.yaml on the shared volume instead.
set -eu

hermes config set webapp.enabled true
hermes config set webapp.host 0.0.0.0
hermes config set webapp.port 9120

if [ -n "${HERMES_WEBAPP_PUBLIC_URL:-}" ]; then
  hermes config set webapp.public_url "$HERMES_WEBAPP_PUBLIC_URL"
fi
