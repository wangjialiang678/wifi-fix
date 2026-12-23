#!/bin/zsh
# Build a local ad-hoc signed beta. Distribution signing is intentionally separate.
set -eu
cd "${0:A:h}/../.."
version=$(awk -F'"' '/^VERSION=/ {print $2; exit}' bin/wifi-fix)
arch=$(uname -m)
mkdir -p build
root=$(mktemp -d "$PWD/build/package.XXXXXXXX")
app="$root/Wi-Fi Fix.app"
contents="$app/Contents"
resources="$contents/Resources"
bin="$resources/bin"
mkdir -p "$bin" "$contents/MacOS"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/build/modules}"
swiftc -Osize -swift-version 5 -target "$arch-apple-macosx14.0" apps/macos/*.swift -o "$contents/MacOS/WiFiFix"
mkdir "$root/AppIcon.iconset"
swiftc apps/macos/tools/icon.swift -o "$root/drawIcon"
"$root/drawIcon" "$root/AppIcon.iconset"
iconutil -c icns "$root/AppIcon.iconset" -o "$resources/AppIcon.icns"
install -m 755 bin/wifi-fix "$bin/"
install -m 644 bin/wifi_snapshot.zsh "$bin/"
cp LICENSE "$resources/"
cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleExecutable</key><string>WiFiFix</string>
<key>CFBundleIdentifier</key><string>org.wififix.app</string>
<key>CFBundleName</key><string>Wi-Fi Fix</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>20001</string>
<key>CFBundleShortVersionString</key><string>${version%%-*}</string>
<key>WiFiFixVersion</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -lint "$contents/Info.plist"
swiftc -Osize -swift-version 5 -target "$arch-apple-macosx14.0" native/*.swift \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker native/Info.plist \
  -o "$bin/wifi-transport"
codesign --force --sign - "$bin/wifi-transport"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
if [[ -e "build/Wi-Fi Fix.app" ]]; then
  mv "build/Wi-Fi Fix.app" "$root/previous.app.bak"
fi
mv "$app" build/
print -r -- "$PWD/build/Wi-Fi Fix.app"
