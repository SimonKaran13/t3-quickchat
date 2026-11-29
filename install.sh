#!/bin/sh
# Installs T3 Quick Chat into ~/Applications and launches it.
#
#   curl -fsSL https://raw.githubusercontent.com/SimonKaran13/t3-quickchat/main/install.sh | sh
#
# Run it again to update. To remove the app:
#
#   curl -fsSL https://raw.githubusercontent.com/SimonKaran13/t3-quickchat/main/install.sh | sh -s -- --uninstall
#
# Environment:
#   T3QC_VERSION      install this release (for example 0.1.0) instead of the latest
#   T3QC_INSTALL_DIR  install here instead of ~/Applications
#   T3QC_BASE_URL     download the zip and checksum from here (a mirror, or file:// for testing)
set -eu

REPO="SimonKaran13/t3-quickchat"
APP_NAME="T3 Quick Chat"
PROCESS="T3QuickChat"
ASSET="T3QuickChat.zip"

say() { printf '%s\n' "$*"; }
fail() { printf 'error: %s\n' "$*" >&2; exit 1; }

# Everything runs from main, called on the last line, so a download that breaks off
# halfway can't run part of the script.
main() {
  DEST="${T3QC_INSTALL_DIR:-$HOME/Applications}"
  APP="$DEST/$APP_NAME.app"

  [ "$(uname -s)" = "Darwin" ] || fail "T3 Quick Chat is a macOS app."

  if [ "${1:-}" = "--uninstall" ]; then
    pkill -x "$PROCESS" 2>/dev/null || true
    rm -rf "$APP"
    say "Removed $APP"
    say "Your settings are still in ~/.config/t3-quickchat. Delete that folder to remove them too."
    exit 0
  fi

  major="$(sw_vers -productVersion | cut -d. -f1)"
  [ "$major" -ge 14 ] || fail "T3 Quick Chat needs macOS 14 or later (this Mac runs $(sw_vers -productVersion))."

  if [ -n "${T3QC_BASE_URL:-}" ]; then
    base="${T3QC_BASE_URL%/}"
  elif [ -n "${T3QC_VERSION:-}" ]; then
    base="https://github.com/$REPO/releases/download/v${T3QC_VERSION#v}"
  else
    # Ask the API which release is newest. GitHub's /releases/latest/download link can keep
    # pointing at the previous release for a while after a new one is published.
    tag="$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" 2>/dev/null \
      | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -n 1)" || tag=""
    if [ -n "$tag" ]; then
      base="https://github.com/$REPO/releases/download/$tag"
    else
      base="https://github.com/$REPO/releases/latest/download"
    fi
  fi

  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT

  say "Downloading T3 Quick Chat…"
  curl -fsSL "$base/$ASSET" -o "$tmp/$ASSET" || fail "Couldn't download $base/$ASSET"
  curl -fsSL "$base/$ASSET.sha256" -o "$tmp/$ASSET.sha256" || fail "Couldn't download the checksum."
  (cd "$tmp" && shasum -a 256 -c "$ASSET.sha256" >/dev/null) || fail "The download doesn't match its checksum."

  ditto -x -k "$tmp/$ASSET" "$tmp/unpacked"
  [ -d "$tmp/unpacked/$APP_NAME.app" ] || fail "The download didn't contain $APP_NAME.app."

  pkill -x "$PROCESS" 2>/dev/null || true
  mkdir -p "$DEST"
  rm -rf "$APP"
  mv "$tmp/unpacked/$APP_NAME.app" "$APP"
  xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true

  version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null || echo "?")"
  open "$APP"

  say ""
  say "Installed T3 Quick Chat $version in $DEST"
  say "  Press Option+Space to open the bar (or the shortcut you set earlier)."
  say "  If nothing happens, another app owns that shortcut: pick a different one"
  say "  from the menu bar icon, under Shortcut."
  if [ ! -x "$HOME/.t3/bin/t3" ]; then
    say ""
    say "T3 Code doesn't seem to be installed (no ~/.t3/bin/t3)."
    say "Get it from https://t3.codes, open it once, and the bar will connect."
  fi
}

main "$@"
