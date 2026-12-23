#!/bin/bash
# rime-sync.sh — two-way Rime user dictionary sync over SSH.
#
# Flow: pull foreign device snapshots -> let the running Squirrel merge them and
# write this device's snapshot -> push only this device's directory back.
# Each machine writes exclusively into sync/<installation_id>/, so rsync --delete
# on push is safe and foreign snapshots survive.
#
# Configuration lives in ~/Library/Rime/rime-sync.env (not committed):
#   RIME_SYNC_SSH="user@host"          # required; SSH also usable by rsync
#   RIME_SYNC_PORT="22"                # optional
#   RIME_SYNC_JUMP="user@host:port"    # optional ProxyJump fallback if direct fails
#   RIME_SYNC_REMOTE="/abs/path"       # required; inside the filebrowser storage root
#   RIME_SYNC_AT="21:00"               # optional; daily run time used by `install`
#
# Usage: rime-sync.sh [once|install|uninstall|status]

set -euo pipefail

RIME_DIR="$HOME/Library/Rime"
SYNC_DIR="$RIME_DIR/sync"
ENV_FILE="$RIME_DIR/rime-sync.env"
SQUIRREL="/Library/Input Methods/Squirrel.app/Contents/MacOS/Squirrel"
LABEL="local.rime-sync"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

[ -f "$ENV_FILE" ] && . "$ENV_FILE"
RIME_SYNC_SSH="${RIME_SYNC_SSH:-}"
RIME_SYNC_PORT="${RIME_SYNC_PORT:-22}"
RIME_SYNC_JUMP="${RIME_SYNC_JUMP:-}"
RIME_SYNC_REMOTE="${RIME_SYNC_REMOTE:-}"
RIME_SYNC_AT="${RIME_SYNC_AT:-21:00}"

die() { echo "rime-sync: $*" >&2; exit 1; }
info() { echo "rime-sync: $*"; }

installation_id() {
  /usr/bin/sed -n 's/^installation_id: *"\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$RIME_DIR/installation.yaml" | tr -d '[:space:]'
}

# Prints the ssh option string for uploads/downloads: direct first, jump fallback.
ssh_transport() {
  local base=(-o BatchMode=yes -o ConnectTimeout=8 -p "$RIME_SYNC_PORT")
  if ssh "${base[@]}" "$RIME_SYNC_SSH" true 2>/dev/null; then
    printf '%s\n' "${base[*]}"
  elif [ -n "$RIME_SYNC_JUMP" ] && ssh "${base[@]}" -J "$RIME_SYNC_JUMP" "$RIME_SYNC_SSH" true 2>/dev/null; then
    printf '%s\n' "${base[*]} -J $RIME_SYNC_JUMP"
  else
    return 1
  fi
}

cmd_once() {
  [ -n "$RIME_SYNC_SSH" ] && [ -n "$RIME_SYNC_REMOTE" ] ||
    die "set RIME_SYNC_SSH and RIME_SYNC_REMOTE in $ENV_FILE"
  local id ssh_args
  id=$(installation_id)
  [ -n "$id" ] || die "no installation_id in $RIME_DIR/installation.yaml"
  ssh_args=$(ssh_transport) || die "cannot reach $RIME_SYNC_SSH (direct or via jump)"
  info "transport: ssh $ssh_args"

  # Pull foreign device snapshots. Exclude own dir; no deletion so remote
  # keeps history for machines not yet seen locally.
  mkdir -p "$SYNC_DIR"
  # shellcheck disable=SC2086
  ssh $ssh_args "$RIME_SYNC_SSH" "cd '$RIME_SYNC_REMOTE/sync' 2>/dev/null && tar -cf - ." |
    tar -xf - -C "$SYNC_DIR" --exclude "./$id" 2>/dev/null || true

  # Ask the running Squirrel to merge foreign snapshots and write ours.
  local marker="$SYNC_DIR/.sync-marker-$id"
  touch -t 198001010000 "$marker"
  if [ -x "$SQUIRREL" ]; then
    "$SQUIRREL" --sync || true
    for _ in $(seq 1 20); do
      sleep 0.5
      [ -f "$SYNC_DIR/$id/installation.yaml" ] && [ "$SYNC_DIR/$id" -nt "$marker" ] && break
    done
    if [ ! -f "$SYNC_DIR/$id/installation.yaml" ]; then
      info "warning: no snapshot under $SYNC_DIR/$id — is Squirrel running?"
    fi
  else
    info "warning: $SQUIRREL not found; pushing existing snapshot only"
  fi

  # Push ONLY this device's directory — authoritative for this machine.
  # shellcheck disable=SC2086
  ssh $ssh_args "$RIME_SYNC_SSH" "rm -rf '$RIME_SYNC_REMOTE/sync/$id' && mkdir -p '$RIME_SYNC_REMOTE/sync/$id'"
  # shellcheck disable=SC2086
  tar -cf - -C "$SYNC_DIR/$id" . | ssh $ssh_args "$RIME_SYNC_SSH" "tar -xf - -C '$RIME_SYNC_REMOTE/sync/$id'"
  info "done: synced $SYNC_DIR/$id -> $RIME_SYNC_SSH:$RIME_SYNC_REMOTE/sync/$id"
}

cmd_install() {
  local script at hour minute
  script=$(cd "$(dirname "$0")" && pwd)/$(basename "$0")
  at="${RIME_SYNC_AT:-21:00}"
  hour=${at%%:*}
  minute=${at##*:}
  case "$hour" in (*[!0-9]*|'') die "bad RIME_SYNC_AT \"$at\" (want HH:MM)" ;; esac
  case "$minute" in (*[!0-9]*|'') die "bad RIME_SYNC_AT \"$at\" (want HH:MM)" ;; esac
  mkdir -p "$HOME/Library/LaunchAgents"
  cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$script</string><string>once</string></array>
  <key>StartCalendarInterval</key><dict>
    <key>Hour</key><integer>$((10#$hour))</integer>
    <key>Minute</key><integer>$((10#$minute))</integer>
  </dict>
  <key>StandardOutPath</key><string>$HOME/Library/Logs/rime-sync.log</string>
  <key>StandardErrorPath</key><string>$HOME/Library/Logs/rime-sync.log</string>
</dict></plist>
EOF
  launchctl unload "$PLIST" 2>/dev/null || true
  launchctl load "$PLIST"
  info "installed $PLIST (daily at $at, log: ~/Library/Logs/rime-sync.log)"
}

cmd_uninstall() {
  launchctl unload "$PLIST" 2>/dev/null || true
  rm -f "$PLIST"
  info "removed $PLIST"
}

case "${1:-once}" in
  once) cmd_once ;;
  install) cmd_install ;;
  uninstall) cmd_uninstall ;;
  status) launchctl list "$LABEL" 2>/dev/null || die "not loaded"; [ -f "$PLIST" ] && info "plist: $PLIST" ;;
  *) echo "usage: $0 [once|install|uninstall|status]" >&2; exit 64 ;;
esac
