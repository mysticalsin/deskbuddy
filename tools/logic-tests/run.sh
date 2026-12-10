#!/bin/zsh
# Runs every pure-logic test suite under tools/logic-tests/<suite>/:
#   - Swift suites: main.swift (top-level test script) plus sources.txt (or
#     app-sources.txt), which lists the app files under test relative to the repo root. They are
#     compiled as a plain top-level script with `xcrun swiftc` (Swift 5 mode,
#     like the app). Those app files must not need AppKit or AVFoundation, so
#     no Xcode build (and no TCC reset) is involved.
#   - JS suites: test.ts, run with `bun test`.
# Exits non-zero if any suite fails to compile or has a failing check.
set -u
SCRIPT_DIRECTORY=${0:A:h}
REPO_ROOT=${SCRIPT_DIRECTORY:h:h}
BUILD_DIRECTORY=${TMPDIR:-/tmp}/deskbuddy-logic-tests
BUN_EXECUTABLE=${BUN_EXECUTABLE:-$HOME/.bun/bin/bun}
mkdir -p "$BUILD_DIRECTORY"

overall_exit_code=0
for suite_directory in "$SCRIPT_DIRECTORY"/*(/); do
  suite_name=${suite_directory:t}

  if [[ -f "$suite_directory/main.swift" ]]; then
    app_sources=()
    for source_list_file in "$suite_directory/sources.txt" "$suite_directory/app-sources.txt"; do
      [[ -f "$source_list_file" ]] || continue
      while IFS= read -r relative_source_path || [[ -n "$relative_source_path" ]]; do
        [[ -n "$relative_source_path" ]] && app_sources+=("$REPO_ROOT/$relative_source_path")
      done < "$source_list_file"
    done

    echo "== $suite_name (swift)"
    suite_binary="$BUILD_DIRECTORY/$suite_name-tests"
    if ! xcrun swiftc -swift-version 5 \
        -module-cache-path "$BUILD_DIRECTORY/module-cache" \
        -o "$suite_binary" "$suite_directory/main.swift" "${app_sources[@]}"; then
      echo "== $suite_name: COMPILE FAILED"
      overall_exit_code=1
    else
      "$suite_binary" || overall_exit_code=1
    fi
  fi

  if [[ -f "$suite_directory/test.ts" ]]; then
    echo "== $suite_name (bun)"
    (cd "$REPO_ROOT" && "$BUN_EXECUTABLE" test "./${suite_directory#$REPO_ROOT/}/test.ts") || overall_exit_code=1
  fi
done

echo "logic-tests-exit=$overall_exit_code"
exit $overall_exit_code
