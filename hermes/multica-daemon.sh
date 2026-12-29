#!/bin/sh
# Multica daemon setup for the hermes container, then exec the real command.
#
# Usage (hermes service command, bind-mounted by docker-compose.yml):
#   sh /opt/hq/multica-daemon.sh hermes gateway run
#
# Runs as the hermes user (the image's main-wrapper drops privileges before
# exec'ing the command), with HOME=/opt/data on the hermes-data volume.
#
#   1. Installs the Multica CLI into /opt/data/.local/bin (once; persists on
#      the volume), points it at the self-hosted server and logs in with
#      MULTICA_TOKEN. Login state lives in /opt/data/.multica, so the
#      daemon keeps a stable runtime ID across redeploys.
#   2. Registers `multica daemon` as an s6 service in the image's
#      hermes-owned dynamic scandir (/run/hermes-service, the same tree that
#      supervises per-profile gateways). s6 restarts it if it crashes and its
#      output goes to the container logs. Hermes only manages `gateway-*`
#      entries there, so it leaves this one alone. /run is tmpfs, so the
#      service is registered again on every container start.
#   3. Execs the given command (the Hermes gateway).
#
# Any Multica problem (empty vars, bad token, server down) is logged, never
# fatal: the gateway always starts.
set -eu

BIN_DIR=/opt/data/.local/bin
SCANDIR=/run/hermes-service
SVC=multica-daemon
export PATH="$BIN_DIR:$PATH"

log() { echo "multica-daemon.sh: $*" >&2; }

setup_multica() {
    for v in MULTICA_SERVER_URL MULTICA_APP_URL MULTICA_TOKEN; do
        if [ -z "$(printenv "$v" || true)" ]; then
            log "$v is empty, set it on the Coolify resource and redeploy"
            return 1
        fi
    done

    if ! command -v multica >/dev/null 2>&1; then
        log "installing Multica CLI into $BIN_DIR"
        curl -fsSL https://raw.githubusercontent.com/multica-ai/multica/main/scripts/install.sh \
            | MULTICA_BIN_DIR="$BIN_DIR" bash || return 1
    fi

    multica config set server_url "$MULTICA_SERVER_URL" || return 1
    multica config set app_url "$MULTICA_APP_URL" || return 1

    # `multica auth status` exits 0 even when logged out, so it can't gate
    # this; log in on every start (idempotent). The token goes in on stdin
    # (`--token` with no value prompts for it) so it never shows up in the
    # process list.
    # A failed login (bad token, server briefly down) is not fatal: the
    # daemon is still registered and uses any login already saved on the
    # volume, or waits if there is none (see the run script below).
    printf '%s\n' "$MULTICA_TOKEN" | multica login --token \
        || log "login failed, the daemon will use any saved login"
}

register_daemon() {
    if [ ! -d "$SCANDIR" ]; then
        log "$SCANDIR missing (not running under the image's s6 /init?)"
        return 1
    fi
    tmp="$SCANDIR/.$SVC.tmp"   # dot-prefixed: s6-svscan ignores it
    rm -rf "$tmp"
    mkdir -p "$tmp"
    # No secrets in here: the daemon uses the login saved in /opt/data/.multica.
    cat > "$tmp/run" <<EOF
#!/bin/sh
export HOME=/opt/data HERMES_HOME=/opt/data
export PATH=$BIN_DIR:/opt/hermes/bin:/opt/hermes/.venv/bin:/usr/local/bin:/usr/bin:/bin
exec 2>&1
cd /opt/data
# \`multica auth status\` exits 0 even when logged out, so match its text:
# every logged-out message ("Not authenticated...", "Token is invalid or
# expired...") tells you to run \`multica login\`. Without a login, wait
# instead of crash-looping; s6 reruns this afterwards.
if multica auth status 2>&1 | grep -qi 'multica login'; then
    echo "multica-daemon: not logged in, check MULTICA_TOKEN on the Coolify resource and redeploy (retrying in 10m)"
    exec sleep 600
fi
exec multica daemon start --foreground
EOF
    chmod 0755 "$tmp/run"
    rm -rf "${SCANDIR:?}/$SVC"
    mv "$tmp" "$SCANDIR/$SVC"
    /command/s6-svscanctl -a "$SCANDIR" || true
    log "daemon registered with s6 ($SCANDIR/$SVC)"
}

if setup_multica; then
    register_daemon || log "could not register the daemon"
else
    log "Multica setup skipped/failed, starting without the daemon"
fi

exec "$@"
