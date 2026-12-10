#!/usr/bin/env bash
# Builds the Deskbuddy agent runner into one standalone binary:
#   harness/dist/deskbuddy-harness
#
# Usage:
#   scripts/build-harness.sh            # build only
#   scripts/build-harness.sh --install  # build, then copy to
#                                       # ~/Library/Application Support/Deskbuddy/bin/deskbuddy-harness
#                                       # and mirror the repo's skills/ (if present) to
#                                       # ~/Library/Application Support/Deskbuddy/skills/
set -euo pipefail

REPOSITORY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HARNESS_DIRECTORY="$REPOSITORY_ROOT/harness"
OUTPUT_BINARY_PATH="$HARNESS_DIRECTORY/dist/deskbuddy-harness"
INSTALL_DIRECTORY="$HOME/Library/Application Support/Deskbuddy/bin"
SKILLS_SOURCE_DIRECTORY="$REPOSITORY_ROOT/skills"
# Bundled skills only; user skills live next to it in user-skills/ and are never touched here.
SKILLS_INSTALL_DIRECTORY="$HOME/Library/Application Support/Deskbuddy/skills"

SHOULD_INSTALL=false
for argument in "$@"; do
  case "$argument" in
    --install) SHOULD_INSTALL=true ;;
    *) echo "Unknown argument: $argument (expected --install)" >&2; exit 64 ;;
  esac
done

if command -v bun >/dev/null 2>&1; then
  BUN_EXECUTABLE="$(command -v bun)"
elif [ -x "$HOME/.bun/bin/bun" ]; then
  BUN_EXECUTABLE="$HOME/.bun/bin/bun"
else
  echo "bun not found; install it from https://bun.sh" >&2
  exit 1
fi

mkdir -p "$HARNESS_DIRECTORY/dist"
cd "$HARNESS_DIRECTORY"
"$BUN_EXECUTABLE" build --compile --minify --sourcemap=none src/main.ts --outfile "$OUTPUT_BINARY_PATH"
chmod 755 "$OUTPUT_BINARY_PATH"
# `bun build --compile` appends the bundle after the linker's ad hoc signature, which leaves
# the signature invalid and macOS kills the binary at launch (exit 137). Re-sign ad hoc here;
# release builds re-sign it with the Developer ID when it is embedded in the app.
codesign --force --sign - "$OUTPUT_BINARY_PATH"
codesign --verify "$OUTPUT_BINARY_PATH"
echo "Built $OUTPUT_BINARY_PATH ($(du -h "$OUTPUT_BINARY_PATH" | cut -f1))"

if [ "$SHOULD_INSTALL" = true ]; then
  mkdir -p "$INSTALL_DIRECTORY"
  # Copy to a temp name, then rename, so a running app never sees a half-written binary.
  cp "$OUTPUT_BINARY_PATH" "$INSTALL_DIRECTORY/deskbuddy-harness.tmp"
  mv -f "$INSTALL_DIRECTORY/deskbuddy-harness.tmp" "$INSTALL_DIRECTORY/deskbuddy-harness"
  echo "Installed $INSTALL_DIRECTORY/deskbuddy-harness"

  if [ -d "$SKILLS_SOURCE_DIRECTORY" ]; then
    mkdir -p "$SKILLS_INSTALL_DIRECTORY"
    # Mirror exactly, so a skill removed from the repo disappears from the install too.
    rsync -a --delete "$SKILLS_SOURCE_DIRECTORY/" "$SKILLS_INSTALL_DIRECTORY/"
    echo "Installed skills to $SKILLS_INSTALL_DIRECTORY"
  fi
fi
