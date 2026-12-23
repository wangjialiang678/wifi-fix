#!/bin/zsh
set -eu

ROOT_DIR="${0:A:h}"
SOURCE="$ROOT_DIR/bin/wifi-fix"
TRANSPORT="$ROOT_DIR/bin/wifi_transport.py"
INSTALL_DIR="${WIFI_FIX_INSTALL_DIR:-$HOME/.local/bin}"
DATA_DIR="${WIFI_FIX_DATA_DIR:-$HOME/.local/share/wifi-fix}"
TARGET="$INSTALL_DIR/wifi-fix"
BACKUP_DIR="$DATA_DIR/command-backups"

[[ -f "$SOURCE" && -f "$TRANSPORT" ]] || {
  print -u2 -- "wifi-fix source not found: $SOURCE"
  exit 1
}

mkdir -p "$INSTALL_DIR" "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR" 2>/dev/null || true

if [[ -e "$TARGET" ]]; then
  backup="$BACKUP_DIR/wifi-fix.$(date '+%Y%m%d-%H%M%S').bak"
  cp -p "$TARGET" "$backup"
  print -- "Backed up the previous command to: $backup"
fi

if [[ -e "$INSTALL_DIR/wifi_transport.py" ]]; then
  cp -p "$INSTALL_DIR/wifi_transport.py" "$BACKUP_DIR/wifi_transport.py.$(date '+%Y%m%d-%H%M%S').bak"
fi
install -m 0644 "$TRANSPORT" "$INSTALL_DIR/wifi_transport.py"
install -m 0755 "$SOURCE" "$TARGET"
print -- "Installed: $TARGET"

case ":$PATH:" in
  *":$INSTALL_DIR:"*) ;;
  *) print -- "Add this line to ~/.zshrc, then open a new terminal: export PATH=\"$INSTALL_DIR:\$PATH\"" ;;
esac

