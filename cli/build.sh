#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p build/cli
stage=$(mktemp -d "$PWD/build/cli-package.XXXXXXXX")
# Embed the exact parser and CLI from this checkout, including the MIT notice.
{
  sed 's/^/# /' LICENSE
  cat bin/wifi_snapshot.zsh
  print
  cat bin/wifi-fix
} > "$stage/cli.zsh"
zsh -n "$stage/cli.zsh"
swiftc -Osize -swift-version 5 -D STANDALONE -target "$(uname -m)-apple-macosx14.0" \
  -module-cache-path build/modules native/*.swift cli/Standalone.swift \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker native/Info.plist \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __wifi_cli -Xlinker "$stage/cli.zsh" \
  -o "$stage/wifi-fix"
codesign --force --sign - --identifier org.wififix.cli "$stage/wifi-fix"
codesign --verify --strict "$stage/wifi-fix"
if [[ -e build/cli/wifi-fix ]]; then
  mv build/cli/wifi-fix "$stage/previous.bak"
fi
mv "$stage/wifi-fix" build/cli/
print -r -- "$PWD/build/cli/wifi-fix"
