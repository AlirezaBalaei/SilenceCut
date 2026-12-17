#!/bin/zsh
# Builds SilenceCut.app in ./build and (optionally) installs it to /Applications with --install.
set -e
cd "$(dirname "$0")"
swift build -c release
APP=build/SilenceCut.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/SilenceCut "$APP/Contents/MacOS/SilenceCut"

TMP=$(mktemp -d)
swift scripts/make_icon.swift "$TMP"
iconutil -c icns "$TMP/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$TMP"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>SilenceCut</string>
  <key>CFBundleDisplayName</key><string>SilenceCut</string>
  <key>CFBundleIdentifier</key><string>local.silencecut.editor</string>
  <key>CFBundleExecutable</key><string>SilenceCut</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Movie</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.movie</string><string>public.audio</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP"
echo "Built $APP"
if [[ "$1" == "--install" ]]; then
  rm -rf /Applications/SilenceCut.app
  cp -R "$APP" /Applications/
  echo "Installed to /Applications/SilenceCut.app"
fi
