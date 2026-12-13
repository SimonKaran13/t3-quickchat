#!/bin/sh
# The regular installer and the optional web build have separate archives.
set -eu

cd "$(dirname "$0")/.."
case "${1:-}" in
  "") app="T3 Quick Chat"; archive="T3QuickChat.zip" ;;
  --web) app="T3 Quick Chat Web"; archive="T3QuickChatWeb.zip" ;;
  *) echo "Usage: $0 [--web]" >&2; exit 1 ;;
esac
./scripts/build-app.sh --universal "$@"

cd build
rm -f "$archive" "$archive.sha256"
ditto -c -k --keepParent "$app.app" "$archive"
shasum -a 256 "$archive" > "$archive.sha256"
echo "Packed build/$archive"
cat "$archive.sha256"
