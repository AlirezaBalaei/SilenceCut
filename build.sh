#!/bin/zsh
# Builds SilenceCut.app and the `silencecut` command-line tool (universal: Apple Silicon + Intel) in ./build.
#   ./build.sh                 build only
#   ./build.sh --install       also copy SilenceCut.app to /Applications
#   ./build.sh --install-cli   also copy `silencecut` to /usr/local/bin (or ~/.local/bin if that isn't writable)
set -e
cd "$(dirname "$0")"
ARCHS=(--arch arm64 --arch x86_64)
swift build -c release "${ARCHS[@]}"
BIN="$(swift build -c release "${ARCHS[@]}" --show-bin-path)/SilenceCut"
APP=build/SilenceCut.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/SilenceCut"

# The same binary is the command-line tool when it is called `silencecut`.
cp "$BIN" build/silencecut
codesign --force --sign - build/silencecut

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
  <key>CFBundleShortVersionString</key><string>1.2.0</string>
  <key>CFBundleVersion</key><string>3</string>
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
      <key>LSItemContentTypes</key><array><string>public.movie</string><string>public.audio</string><string>org.matroska.mkv</string><string>org.matroska.mka</string><string>org.webmproject.webm</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP"
echo "Built $APP and build/silencecut"
for arg in "$@"; do
  case "$arg" in
    --install)
      rm -rf /Applications/SilenceCut.app
      cp -R "$APP" /Applications/
      echo "Installed /Applications/SilenceCut.app"
      ;;
    --install-cli)
      DEST=/usr/local/bin
      [[ -w "$DEST" ]] || { DEST="$HOME/.local/bin"; mkdir -p "$DEST"; }
      cp build/silencecut "$DEST/silencecut"
      echo "Installed $DEST/silencecut"
      [[ ":$PATH:" == *":$DEST:"* ]] || echo "Note: add $DEST to your PATH"
      ;;
  esac
done
