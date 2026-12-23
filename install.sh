#!/bin/zsh
set -eu
umask 077
ROOT_DIR="${0:A:h}"
INSTALL_DIR="${WIFI_FIX_INSTALL_DIR:-$HOME/.local/bin}"
DATA_DIR="${WIFI_FIX_DATA_DIR:-$HOME/.local/share/wifi-fix}"
BACKUP_DIR="$DATA_DIR/command-backups"
# Replace the launcher last, keeping the previous files together for rollback.
if [[ "$#" == 1 && "$1" == --app ]]; then
  files=(wifi-fix)
  ROOT_DIR="$HOME/Applications/Wi-Fi Fix.app/Contents/Resources"
  [[ -x "$ROOT_DIR/bin/wifi-fix" ]] || ROOT_DIR="/Applications/Wi-Fi Fix.app/Contents/Resources"
  [[ -x "$ROOT_DIR/bin/wifi-transport" && -f "$ROOT_DIR/bin/wifi_snapshot.zsh" ]] || {
    print -u2 "Install Wi-Fi Fix.app in Applications first."
    exit 1
  }
elif (( $# )); then
  print -u2 "Usage: ./install.sh [--app]"
  exit 1
else
  files=(wifi_transport.py wifi_snapshot.zsh wifi-fix)
fi
for name in "${files[@]}"; do
  [[ -f "$ROOT_DIR/bin/$name" ]] || { print -u2 "Missing bin/$name"; exit 1; }
done
mkdir -p "$INSTALL_DIR" "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"
stage="$(mktemp -d "$INSTALL_DIR/.wifi-fix.XXXXXXXX")"
backup=""
for name in "${files[@]}"; do
  if [[ -e "$INSTALL_DIR/$name" || -L "$INSTALL_DIR/$name" ]]; then
    if [[ -z "$backup" ]]; then
      backup="$(mktemp -d "$BACKUP_DIR/$(date +%Y%m%d-%H%M%S).XXXXXXXX")"
      print -r -- "Previous version: $backup"
    fi
    cp -pP "$INSTALL_DIR/$name" "$backup/$name"
  fi
  if [[ "${1:-}" == --app ]]; then
    ln -s "$ROOT_DIR/bin/$name" "$stage/$name"
    continue
  fi
  mode=0644
  [[ "$name" != wifi-fix ]] || mode=0755
  install -m "$mode" "$ROOT_DIR/bin/$name" "$stage/$name"
done
"$stage/wifi-fix" --version
for name in "${files[@]}"; do
  mv -f "$stage/$name" "$INSTALL_DIR/$name"
done
rmdir "$stage"
print -r -- "Installed: $INSTALL_DIR/wifi-fix"
case ":$PATH:" in
  *":$INSTALL_DIR:"*) ;;
  *) print -r -- "Add to ~/.zshrc: export PATH=\"$INSTALL_DIR:\$PATH\"" ;;
esac
