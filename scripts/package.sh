#!/bin/sh
# Builds the universal app and packs it as build/T3QuickChat.zip with a checksum,
# the two files a GitHub release carries and install.sh downloads.
set -eu

cd "$(dirname "$0")/.."
./scripts/build-app.sh --universal

cd build
rm -f T3QuickChat.zip T3QuickChat.zip.sha256
ditto -c -k --keepParent "T3 Quick Chat.app" T3QuickChat.zip
shasum -a 256 T3QuickChat.zip > T3QuickChat.zip.sha256
echo "Packed build/T3QuickChat.zip"
cat T3QuickChat.zip.sha256
