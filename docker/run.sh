#!/usr/bin/env bash
set -euo pipefail

VAULT_DIR="${VAULT_DIR:-/vault}"
OUTPUT_DIR="${OBSIDIAN_EXPORT_PATH:-/output}"
PLUGIN_ID="webpage-html-export"
PLUGIN_DIR="$VAULT_DIR/.obsidian/plugins/$PLUGIN_ID"
VAULT_ID="94349b4f2b2e057a"
CONFIG_DIR="$HOME/.config/obsidian"
CLI_SOCKET="$HOME/.obsidian-cli.sock"
DISPLAY_NUM=":99"

export OBSIDIAN_EXPORT_PATH="$OUTPUT_DIR"

log() {
  echo "[export] $*"
}

show_logs() {
  if [ -f /tmp/obsidian.log ]; then
    log "Last Obsidian log lines:"
    tail -n 80 /tmp/obsidian.log >&2 || true
  fi
}

# Always use the plugin built into this image, preserving an existing data.json.
mkdir -p "$PLUGIN_DIR"
cp /plugin/main.js /plugin/styles.css /plugin/manifest.json "$PLUGIN_DIR/"

mkdir -p "$OUTPUT_DIR" "$CONFIG_DIR"

# Enable the official Obsidian CLI and register this vault. Settings live in
# the container's ephemeral home directory, so this is done on every run.
cat > "$CONFIG_DIR/obsidian.json" <<EOF
{
  "cli": true,
  "updateDisabled": true,
  "vaults": {
    "$VAULT_ID": {
      "path": "$VAULT_DIR",
      "ts": 0,
      "open": true
    }
  }
}
EOF

export DISPLAY="$DISPLAY_NUM"
Xvfb "$DISPLAY_NUM" -screen 0 1280x800x24 -nolisten tcp > /tmp/xvfb.log 2>&1 &
XVFB_PID=$!

cleanup() {
  set +e
  if [ -n "${OBSIDIAN_PID:-}" ] && kill -0 "$OBSIDIAN_PID" 2>/dev/null; then
    kill "$OBSIDIAN_PID" 2>/dev/null
    wait "$OBSIDIAN_PID" 2>/dev/null
  fi
  kill "$XVFB_PID" 2>/dev/null
  wait "$XVFB_PID" 2>/dev/null
}
trap cleanup EXIT

# Give Xvfb a moment to create its socket.
for _ in $(seq 1 50); do
  [ -S /tmp/.X11-unix/X99 ] && break
  sleep 0.1
done

log "Starting Obsidian..."
/opt/obsidian/obsidian \
  --no-sandbox \
  --no-xshm \
  --disable-dev-shm-usage \
  --disable-gpu \
  --disable-software-rasterizer \
  > /tmp/obsidian.log 2>&1 &
OBSIDIAN_PID=$!

run_cli() {
  # The CLI exits 0 even on command errors, so callers must inspect output.
  obsidian vault="$VAULT_ID" "$@"
}

check_cli_output() {
  local output="$1"
  if [[ "$output" == Error:* ]] || [[ "$output" == *$'\n'Error:* ]]; then
    printf '%s\n' "$output" >&2
    return 1
  fi
  return 0
}

wait_for_eval_true() {
  local code="$1"
  local timeout="${2:-90}"
  local deadline=$((SECONDS + timeout))
  local output
  while [ "$SECONDS" -lt "$deadline" ]; do
    if ! kill -0 "$OBSIDIAN_PID" 2>/dev/null; then
      log "Obsidian exited unexpectedly."
      show_logs
      exit 1
    fi
    output="$(run_cli eval code="$code" 2>&1 || true)"
    if [[ "$output" == *"=> true"* ]]; then
      return 0
    fi
    sleep 0.5
  done
  log "Timed out waiting for: $code"
  show_logs
  exit 1
}

log "Waiting for Obsidian CLI..."
deadline=$((SECONDS + 90))
while [ "$SECONDS" -lt "$deadline" ]; do
  if ! kill -0 "$OBSIDIAN_PID" 2>/dev/null; then
    log "Obsidian exited unexpectedly."
    show_logs
    exit 1
  fi
  if [ -S "$CLI_SOCKET" ]; then
    output="$(run_cli eval code="app.vault.getName()" 2>&1 || true)"
    if [[ "$output" != Error:* ]] && [[ "$output" == *"=>"* ]]; then
      log "Obsidian CLI ready."
      break
    fi
  fi
  sleep 0.5
done

if [ "$SECONDS" -ge "$deadline" ]; then
  log "Timed out waiting for Obsidian CLI."
  show_logs
  exit 1
fi

# On a fresh container Obsidian starts in restricted mode. The CLI toggles the
# trust setting in localStorage and reloads the app, so wait for it to come back.
restricted="$(run_cli plugins:restrict 2>&1 || true)"
log "Restricted mode status: $restricted"
if [ "$restricted" = "on" ]; then
  log "Disabling restricted mode..."
  run_cli plugins:restrict off >/dev/null 2>&1 || true
  sleep 1
  wait_for_eval_true "app.plugins.isEnabled()" 90
  log "Community plugins enabled."
fi

# Wait for Obsidian to finish restoring the workspace layout; creating the
# export leaf before this point can leave it detached and unable to render.
wait_for_eval_true "app.workspace.layoutReady === true" 60
log "Workspace layout ready."

# Make sure the export plugin is enabled (and loaded) before running its command.
enabled="$(run_cli eval code="app.plugins.enabledPlugins.has('$PLUGIN_ID')" 2>&1 || true)"
if [[ "$enabled" != *"=> true"* ]]; then
  log "Enabling $PLUGIN_ID..."
  enable_output="$(run_cli plugin:enable id="$PLUGIN_ID" filter=community 2>&1 || true)"
  log "$enable_output"
  check_cli_output "$enable_output" || exit 1
fi

wait_for_eval_true "!!app.plugins.getPlugin('$PLUGIN_ID')" 60
wait_for_eval_true "!!app.cli && app.cli.handlers.has('$PLUGIN_ID:export')" 60

log "Exporting vault to $OUTPUT_DIR..."
export_output="$(run_cli "$PLUGIN_ID:export" path="$OUTPUT_DIR" 2>&1 || true)"
log "$export_output"
if [[ "$export_output" == *"Error:"* ]] || [[ "$export_output" != *"Exported vault to $OUTPUT_DIR"* ]]; then
  show_logs
  exit 1
fi

log "Export complete."
