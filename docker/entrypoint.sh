#!/bin/sh
# od-entrypoint: install / refresh Claude Code on the data volume, then exec the daemon.
#
# Claude Code is proprietary and is deliberately not baked into the (public) image. It is
# installed with npm into $OD_CLAUDE_CODE_DIR (default $OD_DATA_DIR/claude-code), which lives on
# the persistent data volume and is already on PATH (see the image ENV PATH).
#   first start : install (waits up to OD_CLAUDE_CODE_INSTALL_TIMEOUT seconds)
#   later starts: refresh to the newest version
#   npm unreachable / install fails: keep the copy that is there and start anyway
# Nothing in here may stop the daemon from starting.
#
# Env: OD_CLAUDE_CODE_AUTOINSTALL=0   skip all of this
#      OD_CLAUDE_CODE_VERSION         npm version/tag to install (default: latest)
#      OD_CLAUDE_CODE_DIR             install prefix
#      OD_CLAUDE_CODE_INSTALL_TIMEOUT seconds (default 150)

log() { echo "[od-entrypoint] $*"; }

: "${OD_DATA_DIR:=/app/.od}"
: "${HOME:=$OD_DATA_DIR/home}"
export OD_DATA_DIR HOME
mkdir -p "$HOME" 2>/dev/null || log "warning: cannot create HOME=$HOME"

CLAUDE_DIR=${OD_CLAUDE_CODE_DIR:-$OD_DATA_DIR/claude-code}
CLAUDE_SPEC=${OD_CLAUDE_CODE_VERSION:-latest}
TIMEOUT=${OD_CLAUDE_CODE_INSTALL_TIMEOUT:-150}

claude_version() { "$CLAUDE_DIR/node_modules/.bin/claude" --version 2>/dev/null | head -n1; }

install_claude() {
  mkdir -p "$CLAUDE_DIR" || return 1
  [ -f "$CLAUDE_DIR/package.json" ] || echo '{"name":"od-claude-code","private":true}' > "$CLAUDE_DIR/package.json" || return 1
  before=$(claude_version || true)
  # npm reads its cache from the volume too: the image root may be read-only.
  if timeout "$TIMEOUT" npm install --prefix "$CLAUDE_DIR" --cache "$CLAUDE_DIR/.npm-cache" \
       --no-audit --no-fund --loglevel=error --fetch-retries=1 --fetch-timeout=30000 \
       "@anthropic-ai/claude-code@$CLAUDE_SPEC" >"$CLAUDE_DIR/install.log" 2>&1; then
    after=$(claude_version || true)
    if [ -n "$after" ]; then
      if [ -z "$before" ]; then log "claude-code: installed $after"
      elif [ "$before" = "$after" ]; then log "claude-code: up to date ($after)"
      else log "claude-code: refreshed $before -> $after"; fi
      return 0
    fi
    log "claude-code: npm succeeded but 'claude --version' fails (see $CLAUDE_DIR/install.log)"
    return 1
  fi
  log "claude-code: npm install failed or timed out (see $CLAUDE_DIR/install.log)"
  return 1
}

if [ "${OD_CLAUDE_CODE_AUTOINSTALL:-1}" != 0 ]; then
  if ! install_claude; then
    if existing=$(claude_version) && [ -n "$existing" ]; then
      log "claude-code: npm unreachable, using existing copy ($existing)"
    else
      log "claude-code: NOT available (install failed and no previous copy); starting without it"
    fi
  fi
else
  log "claude-code: auto-install disabled (OD_CLAUDE_CODE_AUTOINSTALL=0)"
fi

exec "$@"
