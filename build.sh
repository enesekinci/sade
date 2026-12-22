#!/bin/bash
# Sade'yi derler ve ~/Applications altına kurar. Yalnızca derlemek için: ./build.sh --no-install
set -e
cd "$(dirname "$0")"

# ./build.sh --test  → ayrı kimlikli deneme kopyası (build/SadeTest.app); açık olan Sade'ye karışmaz
NAME=Sade; ID=com.local.sade
if [ "$1" = "--test" ]; then NAME=SadeTest; ID=com.local.sade.test; fi
APP=build/$NAME.app
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swift icon.swift build/Sade.iconset && iconutil -c icns build/Sade.iconset -o "$APP/Contents/Resources/Sade.icns"

swiftc -O -swift-version 5 main.swift App.swift Player.swift Extras.swift Converter.swift Tests.swift -o "$APP/Contents/MacOS/Sade" \
  -framework Cocoa -framework AVKit -framework AVFoundation -framework VideoToolbox

# LSHandlerRank=Alternate: "Birlikte Aç" menüsünde görünür, varsayılan oynatıcıyı değiştirmez.
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleIconFile</key><string>Sade</string>
  <key>CFBundleExecutable</key><string>Sade</string>
  <key>CFBundleDevelopmentRegion</key><string>tr</string>
  <key>CFBundleLocalizations</key><array><string>tr</string></array>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.2.1</string>
  <key>CFBundleVersion</key><string>6</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDocumentTypes</key>
  <array><dict>
    <key>CFBundleTypeName</key><string>Video</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key>
    <array>
      <string>public.mpeg-4</string>
      <string>com.apple.quicktime-movie</string>
      <string>com.apple.m4v-video</string>
      <string>public.avi</string>
      <string>public.mpeg-2-transport-stream</string>
      <string>org.matroska.mkv</string>
      <string>org.webmproject.webm</string>
      <string>public.movie</string>
    </array>
  </dict></array>
</dict>
</plist>
EOF

codesign --force --sign - "$APP" 2>/dev/null

if [ -z "$1" ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Sade.app"
  cp -R "$APP" "$HOME/Applications/"
  echo "Sade kuruldu: ~/Applications/Sade.app"
fi
