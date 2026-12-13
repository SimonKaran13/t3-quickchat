#!/bin/sh
# Builds "T3 Quick Chat.app" into ./build.
#   --web         build the isolated WebKit prototype alongside the native app
#   --install     copy it to ~/Applications and (re)launch it
#   --universal   build for Apple Silicon and Intel (needs Xcode, not just the command line tools)
set -eu

cd "$(dirname "$0")/.."
APP_NAME="T3 Quick Chat"
BUNDLE_ID="io.github.simonkaran13.t3quickchat"
VERSION="$(cat VERSION)"
EXECUTABLE=T3QuickChat

INSTALL=0
ARCHS=""
for arg in "$@"; do
  case "$arg" in
    --web)
      APP_NAME="T3 Quick Chat Web"
      BUNDLE_ID="$BUNDLE_ID.web"
      EXECUTABLE=T3QuickChatWeb
      ;;
    --install) INSTALL=1 ;;
    --universal) ARCHS="--arch arm64 --arch x86_64" ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

APP="build/$APP_NAME.app"

if [ -n "$ARCHS" ] && ! xcode-select -p | grep -q "Xcode"; then
  # A universal build needs Xcode's build system.
  if [ -d /Applications/Xcode.app ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  else
    echo "--universal needs Xcode installed." >&2; exit 1
  fi
fi

# shellcheck disable=SC2086
swift build -c release $ARCHS
# shellcheck disable=SC2086
BIN="$(swift build -c release $ARCHS --show-bin-path)/T3QuickChat"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$EXECUTABLE"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$EXECUTABLE</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null
echo "Built $APP ($VERSION)"

if [ "$INSTALL" = 1 ]; then
  DEST="$HOME/Applications"
  mkdir -p "$DEST"
  pkill -x "$EXECUTABLE" 2>/dev/null || true
  rm -rf "$DEST/$APP_NAME.app"
  cp -R "$APP" "$DEST/"
  open "$DEST/$APP_NAME.app"
  echo "Installed and launched $DEST/$APP_NAME.app"
fi
