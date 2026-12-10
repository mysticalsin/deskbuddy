#!/usr/bin/env bash
# Builds the Deskbuddy native-messaging host (the program Chrome launches for
# the Deskbuddy extension) from the SwiftPM package in host/:
#   host/dist/deskbuddy-browser-host
#
# Usage:
#   scripts/build-browser-host.sh            # build only
#   scripts/build-browser-host.sh --install  # build, then copy to
#                                            # ~/Library/Application Support/Deskbuddy/bin/deskbuddy-browser-host
#
# The app's BrowserHostInstaller writes each browser's native-messaging
# manifest pointing at the installed copy.
set -euo pipefail

REPOSITORY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST_PACKAGE_DIRECTORY="$REPOSITORY_ROOT/host"
OUTPUT_BINARY_PATH="$HOST_PACKAGE_DIRECTORY/dist/deskbuddy-browser-host"
INSTALL_DIRECTORY="$HOME/Library/Application Support/Deskbuddy/bin"

SHOULD_INSTALL=false
for argument in "$@"; do
  case "$argument" in
    --install) SHOULD_INSTALL=true ;;
    *) echo "Unknown argument: $argument (expected --install)" >&2; exit 64 ;;
  esac
done

swift build -c release --package-path "$HOST_PACKAGE_DIRECTORY"
RELEASE_BINARY_DIRECTORY="$(swift build -c release --package-path "$HOST_PACKAGE_DIRECTORY" --show-bin-path)"

mkdir -p "$HOST_PACKAGE_DIRECTORY/dist"
cp "$RELEASE_BINARY_DIRECTORY/deskbuddy-browser-host" "$OUTPUT_BINARY_PATH"
chmod 755 "$OUTPUT_BINARY_PATH"
# Ad hoc signature so Gatekeeper/AMFI accept the copied binary when Chrome
# launches it; release builds re-sign it with the Developer ID.
codesign --force --sign - "$OUTPUT_BINARY_PATH"
codesign --verify "$OUTPUT_BINARY_PATH"
echo "Built $OUTPUT_BINARY_PATH ($(du -h "$OUTPUT_BINARY_PATH" | cut -f1))"

if [ "$SHOULD_INSTALL" = true ]; then
  mkdir -p "$INSTALL_DIRECTORY"
  # Copy to a temp name, then rename, so a browser launching the host never
  # sees a half-written binary.
  cp "$OUTPUT_BINARY_PATH" "$INSTALL_DIRECTORY/deskbuddy-browser-host.tmp"
  mv -f "$INSTALL_DIRECTORY/deskbuddy-browser-host.tmp" "$INSTALL_DIRECTORY/deskbuddy-browser-host"
  echo "Installed $INSTALL_DIRECTORY/deskbuddy-browser-host"
fi
