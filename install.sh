#!/bin/sh
# Builds Yike Wallpaper.app into ~/Applications (with a yike-wallpaper command in ~/.local/bin) and starts it now and at every login.
# "./install.sh remove" stops it and takes the login item away; photos and settings stay.
set -eu
cd "$(dirname "$0")"
command -v swiftc >/dev/null || { echo "Install Apple's command line tools first: xcode-select --install" >&2; exit 1; }
[ "${1:-}" = remove ] || [ -x "$HOME/.local/bin/yike" ] || { echo "Install the yike command first: https://github.com/imleaver/yike-cli" >&2; exit 1; }
id=com.leaver.yike-wallpaper
bin="$HOME/.local/bin/yike-wallpaper"
app="$HOME/Applications/Yike Wallpaper.app"
plist="$HOME/Library/LaunchAgents/$id.plist"
support="$HOME/Library/Application Support/yike-wallpaper"
launchctl bootout "gui/$(id -u)/$id" 2>/dev/null || true
# A copy opened by hand is not stopped by launchctl; wait for either to finish before starting the new one.
pkill -f "MacOS/yike-wallpaper" 2>/dev/null || true
for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "MacOS/yike-wallpaper" >/dev/null || break; sleep 0.5; done
if [ "${1:-}" = remove ]; then rm -f "$plist" "$bin"; rm -rf "$app"; echo "Stopped. Choose another wallpaper in System Settings."; exit 0; fi
mkdir -p "$HOME/.local/bin" "$support"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
new="$tmp/Yike Wallpaper.app"
mkdir -p "$new/Contents/MacOS" "$new/Contents/Resources" "$HOME/Applications"
swiftc -O -swift-version 5 main.swift window.swift -o "$new/Contents/MacOS/yike-wallpaper"
swift icon.swift "$tmp/icon.iconset" && iconutil -c icns "$tmp/icon.iconset" -o "$new/Contents/Resources/icon.icns"
cat > "$new/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$id</string>
  <key>CFBundleName</key><string>Yike Wallpaper</string>
  <key>CFBundleExecutable</key><string>yike-wallpaper</string>
  <key>CFBundleIconFile</key><string>icon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.1</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force --sign - "$new"
rm -rf "$app"; mv "$new" "$app"
ln -sf "$app/Contents/MacOS/yike-wallpaper" "$bin"
cat > "$plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$id</string>
  <key>ProgramArguments</key><array><string>$app/Contents/MacOS/yike-wallpaper</string><string>agent</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>StandardOutPath</key><string>$support/log.txt</string>
  <key>StandardErrorPath</key><string>$support/log.txt</string>
</dict></plist>
P
plutil -lint -s "$plist"
sleep 1
launchctl bootstrap "gui/$(id -u)" "$plist"
echo "Installed. Open Yike Wallpaper from Spotlight, or use the photo icon in the menu bar."
