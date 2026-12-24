#!/bin/sh
# Builds "Yike Wallpaper.app" for Apple silicon and Intel into the folder given (default: build).
set -eu
cd "$(dirname "$0")"
version=1.0.0
out=${1:-build}
app="$out/Yike Wallpaper.app"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -suppress-warnings -target "$arch-apple-macos15.0" main.swift window.swift -o "$tmp/$arch" &
done
swift icon.swift "$tmp/icon.iconset"
wait
lipo -create "$tmp/arm64" "$tmp/x86_64" -output "$app/Contents/MacOS/yike-wallpaper"
iconutil -c icns "$tmp/icon.iconset" -o "$app/Contents/Resources/icon.icns"
cp LICENSE "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.leaver.yike-wallpaper</string>
  <key>CFBundleName</key><string>Yike Wallpaper</string>
  <key>CFBundleExecutable</key><string>yike-wallpaper</string>
  <key>CFBundleIconFile</key><string>icon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force --sign - "$app" 2>/dev/null
codesign --verify "$app"
echo "Built $app ($version)"
