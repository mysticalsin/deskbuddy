#!/bin/zsh
# Runs every pure-logic test suite under tools/logic-tests/<suite>/:
#   - Swift suites: main.swift (top-level test script) plus sources.txt (or
#     app-sources.txt), which lists the app files under test relative to the repo root. They are
#     compiled as a plain top-level script with `xcrun swiftc` (Swift 5 mode,
#     like the app). Those app files must not need AppKit or AVFoundation, so
#     no Xcode build (and no TCC reset) is involved.
#   - JS suites: test.ts, run with `bun test`.
# Exits non-zero if any suite fails to compile or has a failing check.
#
#   zsh tools/logic-tests/run.sh            # all suites, in parallel, cached
#   zsh tools/logic-tests/run.sh --all      # ignore the cache
#   zsh tools/logic-tests/run.sh lessons    # only the named suites (cached too)
#
# Suites run in parallel (one per CPU core) and their output is printed in suite
# order once each finishes. A Swift suite that passed is skipped while its
# inputs are unchanged: the hash covers its main.swift, the sources it lists,
# every non-Swift file under leanring-buddy/ and skills/ (suites read bundled
# resources at runtime) and the compiler version. Bun suites always run, because
# their imports are not listed anywhere.
set -u
SCRIPT_DIRECTORY=${0:A:h}
REPO_ROOT=${SCRIPT_DIRECTORY:h:h}
BUILD_DIRECTORY=${TMPDIR:-/tmp}/deskbuddy-logic-tests
BUN_EXECUTABLE=${BUN_EXECUTABLE:-$HOME/.bun/bin/bun}
CACHE_DIRECTORY="$BUILD_DIRECTORY/passed"
mkdir -p "$BUILD_DIRECTORY" "$CACHE_DIRECTORY"

# One suite, run by a worker process: its output goes to <suite>.log and its
# result (passed / cached / failed) to <suite>.result.
run_one_suite() {
  local suite_directory=$1 suite_name=${1:t}
  local suite_log="$BUILD_DIRECTORY/$suite_name.log" suite_result="$BUILD_DIRECTORY/$suite_name.result"
  local suite_exit_code=0 cache_marker=""
  {
    if [[ -f "$suite_directory/main.swift" ]]; then
      local app_sources=() source_list_file relative_source_path
      for source_list_file in "$suite_directory/sources.txt" "$suite_directory/app-sources.txt"; do
        [[ -f "$source_list_file" ]] || continue
        while IFS= read -r relative_source_path || [[ -n "$relative_source_path" ]]; do
          [[ -n "$relative_source_path" ]] && app_sources+=("$REPO_ROOT/$relative_source_path")
        done < "$source_list_file"
      done

      local input_hash=$( { print -r -- "$LOGIC_TESTS_SHARED_INPUT_HASH"; cat "$suite_directory"/*(.) "${app_sources[@]}" 2>&1; } | shasum | cut -c1-16)
      cache_marker="$CACHE_DIRECTORY/$suite_name.$input_hash"
      if [[ "$LOGIC_TESTS_USE_CACHE" == 1 && -f "$cache_marker" ]]; then
        echo "== $suite_name (swift): unchanged since its last pass, skipped"
        print cached > "$suite_result"
        return 0
      fi

      echo "== $suite_name (swift)"
      local suite_binary="$BUILD_DIRECTORY/$suite_name-tests"
      if ! xcrun swiftc -swift-version 5 \
          -module-cache-path "$BUILD_DIRECTORY/module-cache" \
          -o "$suite_binary" "$suite_directory/main.swift" "${app_sources[@]}"; then
        echo "== $suite_name: COMPILE FAILED"
        suite_exit_code=1
      else
        "$suite_binary" || suite_exit_code=1
      fi
    fi

    if [[ -f "$suite_directory/test.ts" ]]; then
      echo "== $suite_name (bun)"
      (cd "$REPO_ROOT" && "$BUN_EXECUTABLE" test "./${suite_directory#$REPO_ROOT/}/test.ts") || suite_exit_code=1
    fi
  } > "$suite_log" 2>&1

  if (( suite_exit_code == 0 )); then
    # (N): no older marker is not an error.
    [[ -n "$cache_marker" ]] && rm -f "$CACHE_DIRECTORY/$suite_name".*(N) && : > "$cache_marker"
    print passed > "$suite_result"
  else
    print failed > "$suite_result"
  fi
}

if [[ "${1:-}" == "--one" ]]; then
  run_one_suite "$2"
  exit 0
fi

export LOGIC_TESTS_USE_CACHE=1
requested_suite_names=()
for argument in "$@"; do
  case "$argument" in
    --all) LOGIC_TESTS_USE_CACHE=0 ;;
    *) requested_suite_names+=("$argument") ;;
  esac
done

suite_directories=()
if (( ${#requested_suite_names} )); then
  for suite_name in "${requested_suite_names[@]}"; do suite_directories+=("$SCRIPT_DIRECTORY/$suite_name"); done
else
  suite_directories=("$SCRIPT_DIRECTORY"/*(/))
fi

# Inputs every Swift suite may read: bundled resources and skills, plus the compiler.
export LOGIC_TESTS_SHARED_INPUT_HASH=$( {
  xcrun swiftc --version 2>&1
  find "$REPO_ROOT/leanring-buddy" "$REPO_ROOT/skills" -type f ! -name '*.swift' -print0 2>/dev/null | sort -z | xargs -0 shasum
} | shasum | cut -c1-16)

for suite_directory in "${suite_directories[@]}"; do rm -f "$BUILD_DIRECTORY/${suite_directory:t}".{log,result}; done
print -rl -- "${suite_directories[@]}" | xargs -P "$(sysctl -n hw.ncpu)" -I{} zsh "$0" --one {}

overall_exit_code=0
for suite_directory in "${suite_directories[@]}"; do
  suite_name=${suite_directory:t}
  cat "$BUILD_DIRECTORY/$suite_name.log" 2>/dev/null
  [[ "$(cat "$BUILD_DIRECTORY/$suite_name.result" 2>/dev/null)" == failed || ! -f "$BUILD_DIRECTORY/$suite_name.result" ]] && overall_exit_code=1
done

echo "logic-tests-exit=$overall_exit_code"
exit $overall_exit_code
