#!/bin/sh
# Installs Yike Wallpaper.app into ~/Applications, with a yike-wallpaper command in ~/.local/bin, and starts it now and
# at every login. Run from the source folder it builds the app; otherwise it downloads the latest release.
# "remove" as the argument stops it and takes the app away; photos and settings stay.
set -eu
main() {
  id=com.leaver.yike-wallpaper
  repo=https://github.com/imleaver
  bin="$HOME/.local/bin/yike-wallpaper"
  app="$HOME/Applications/Yike Wallpaper.app"
  plist="$HOME/Library/LaunchAgents/$id.plist"
  support="$HOME/Library/Application Support/yike-wallpaper"
  here=$(dirname "$0")

  if [ "${1:-}" = remove ]; then
    stop
    rm -f "$plist" "$bin"; rm -rf "$app"
    echo "Removed. Choose another wallpaper in System Settings."
    return
  fi
  [ "$(uname -s)" = Darwin ] && [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 15 ] || { echo "Yike Wallpaper needs macOS 15 or later." >&2; exit 1; }
  # Not uname -m, which says x86_64 in a Terminal running under Rosetta.
  [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ] || { echo "Yike Wallpaper needs a Mac with Apple silicon (M1 or later)." >&2; exit 1; }

  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  if [ "$(basename "$0")" = install.sh ] && [ -f "$here/build.sh" ]; then
    command -v swiftc >/dev/null || { echo "Install Apple's command line tools first: xcode-select --install" >&2; exit 1; }
    sh "$here/build.sh" "$tmp/x"
  else
    base=$repo/yike-wallpaper/releases/latest/download
    curl -fsSL "$base/Yike-Wallpaper.zip" -o "$tmp/Yike-Wallpaper.zip"
    curl -fsSL "$base/SHA256SUMS" -o "$tmp/SHA256SUMS"
    (cd "$tmp" && shasum -a 256 -c SHA256SUMS >/dev/null) || { echo "Checksum mismatch; nothing was installed." >&2; exit 1; }
    ditto -xk "$tmp/Yike-Wallpaper.zip" "$tmp/x"
    codesign --verify "$tmp/x/Yike Wallpaper.app"
  fi
  if [ ! -x "$HOME/.local/bin/yike" ]; then
    echo "Installing the yike command, which fetches the photos..."
    curl -fsSL "$repo/yike-cli/releases/latest/download/install.sh" | YIKE_BIN_DIR="$HOME/.local/bin" sh
  fi

  stop
  mkdir -p "$HOME/.local/bin" "$HOME/Applications" "$HOME/Library/LaunchAgents" "$support"
  rm -rf "$app"
  mv "$tmp/x/Yike Wallpaper.app" "$app"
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
  launchctl bootstrap "gui/$(id -u)" "$plist"
  echo "Installed. Open Yike Wallpaper from Spotlight."
  [ -f "${YIKE_HOME:-$HOME/.config/yike}/session.cookies" ] || echo "First log in to 一刻相册:  ~/.local/bin/yike login"
}
stop() {
  launchctl bootout "gui/$(id -u)/$id" 2>/dev/null || true
  # A copy opened by hand is not stopped by launchctl; wait for either to finish.
  pkill -f "MacOS/yike-wallpaper" 2>/dev/null || true
  for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "MacOS/yike-wallpaper" >/dev/null || break; sleep 0.5; done
  sleep 1
}
main "$@"
