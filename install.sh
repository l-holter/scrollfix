#!/bin/zsh
# Build ScrollFix.app and start it at every login.
set -e
cd "${0:A:h}"

APP="$HOME/Applications/ScrollFix.app"
PLIST="$HOME/Library/LaunchAgents/local.scrollfix.plist"

launchctl bootout "gui/$(id -u)/local.scrollfix" 2>/dev/null || true
# A copy macOS relaunched itself ("Quit & Reopen") isn't launchd's; stop that one too,
# or the new build sees it running and exits.
pkill -x scrollfix 2>/dev/null || true
rm -rf "$HOME/Library/Application Support/scrollfix"   # old, bundle-less location

# macOS only lets apps with a bundle identifier get the permission it needs.
mkdir -p "$APP/Contents/MacOS"
swiftc -O main.swift -o "$APP/Contents/MacOS/scrollfix"
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.scrollfix</string>
  <key>CFBundleName</key><string>ScrollFix</string>
  <key>CFBundleExecutable</key><string>scrollfix</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleIconFile</key><string>AppIcon</string>
</dict>
</plist>
EOF

# App icon, drawn by make-icon.swift.
TMP=$(mktemp -d)
swift make-icon.swift "$TMP/icon.png"
mkdir "$TMP/AppIcon.iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
mkdir -p "$APP/Contents/Resources"
iconutil -c icns "$TMP/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$TMP"

codesign --force --sign - --identifier local.scrollfix "$APP"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>local.scrollfix</string>
  <key>ProgramArguments</key><array><string>$APP/Contents/MacOS/scrollfix</string></array>
  <key>AssociatedBundleIdentifiers</key><string>local.scrollfix</string>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>10</integer>
</dict>
</plist>
EOF

launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "Installed $APP"
