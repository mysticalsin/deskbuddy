#!/bin/zsh
# Compiles tools/lesson-preview/main.swift with the app sources it needs (cached by source mtime)
# and runs it. See the usage line at the top of main.swift. Needs the window server (do not run in a sandbox).
set -euo pipefail
REPO_ROOT="${0:A:h:h:h}"
LESSONS="$REPO_ROOT/leanring-buddy/Lessons"
BUILD_DIRECTORY="${TMPDIR:-/tmp}/lesson-preview-build"
mkdir -p "$BUILD_DIRECTORY/module-cache"
SOURCES=(
  "$LESSONS/LessonWebViewController.swift" "$LESSONS/LessonContract.swift" "$LESSONS/LessonNavigationPolicy.swift"
  "$LESSONS/LiveLessonAuthor.swift" "$LESSONS/LiveLessonProviders.swift" "$LESSONS/LiveLessonSSEDecoder.swift"
  "$LESSONS/LiveLessonFixtureStream.swift"
)
BINARY="$BUILD_DIRECTORY/lesson-preview"
# Rebuild only when a Swift source (this tool or an app file it uses) is newer than the binary;
# edits to lesson-live.js need no rebuild because the page is read from the worktree at run time.
if [[ ! -x "$BINARY" ]] || [[ -n "$(find "$REPO_ROOT/tools/lesson-preview/main.swift" "${SOURCES[@]}" -newer "$BINARY" 2>/dev/null)" ]]; then
  xcrun swiftc -swift-version 5 -module-cache-path "$BUILD_DIRECTORY/module-cache" -o "$BINARY" "$REPO_ROOT/tools/lesson-preview/main.swift" "${SOURCES[@]}"
fi
# caffeinate keeps the display awake: a sleeping display stops requestAnimationFrame and the frame metrics read zero.
exec caffeinate -d -i "$BINARY" "$@"
