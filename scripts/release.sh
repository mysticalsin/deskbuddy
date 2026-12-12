#!/usr/bin/env bash
# Builds a signed, notarized Deskbuddy release and its Sparkle appcast.
#
#   scripts/release.sh          dry run: checks the environment, prints every step
#   scripts/release.sh --run    really archives, exports, notarizes, staples, signs
#
# Run by a human on a release Mac (xcodebuild resets TCC grants for the dev
# build, so never from an agent session). Nothing is uploaded: the script
# ends by printing what to publish. See docs/RELEASING.md.
#
# Every credential comes from the environment; the script stops before any
# step if one is missing:
#   DESKBUDDY_TEAM_ID              Apple Developer team ID (10 characters)
#   NOTARY_KEY_PATH                App Store Connect API key file (.p8) for notarytool
#   NOTARY_KEY_ID                  that key's ID
#   NOTARY_ISSUER_ID               that key's issuer UUID
#   SPARKLE_PRIVATE_KEY_PATH       file holding the Sparkle EdDSA private key
#                                  (export once with `generate_keys -x <file>`)
#   DESKBUDDY_DOWNLOAD_URL_PREFIX  https URL the release zips are served from
# Optional:
#   SPARKLE_BIN_DIR                folder with generate_appcast (default: found in
#                                  Xcode's DerivedData Sparkle artifact)
#   RELEASE_OUTPUT_DIR             default: build/release

set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PROJECT_PATH="$REPO_ROOT/leanring-buddy.xcodeproj"
SCHEME_NAME="leanring-buddy"
APP_NAME="Deskbuddy"
RELEASE_OUTPUT_DIR=${RELEASE_OUTPUT_DIR:-"$REPO_ROOT/build/release"}
ARCHIVE_PATH="$RELEASE_OUTPUT_DIR/$APP_NAME.xcarchive"
EXPORT_DIRECTORY="$RELEASE_OUTPUT_DIR/export"
EXPORT_OPTIONS_PLIST="$RELEASE_OUTPUT_DIR/ExportOptions.plist"
NOTARIZATION_ZIP="$RELEASE_OUTPUT_DIR/$APP_NAME-notarization.zip"
UPDATES_DIRECTORY="$RELEASE_OUTPUT_DIR/updates"
EXPORTED_APP_PATH="$EXPORT_DIRECTORY/$APP_NAME.app"

is_dry_run=true
case "${1:-}" in
  --run) is_dry_run=false ;;
  ""|--dry-run) is_dry_run=true ;;
  -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
  *) echo "Unknown option: $1 (use --run, --dry-run or --help)" >&2; exit 2 ;;
esac

log_step() { printf '\n==> %s\n' "$*"; }

# Prints the command in a dry run, runs it otherwise. Arguments are quoted
# with printf %q so the printed line can be pasted into a shell.
run_command() {
  if $is_dry_run; then
    printf '    [dry run]'
    printf ' %q' "$@"
    printf '\n'
  else
    "$@"
  fi
}

# --- 1. Credentials and tools (fail fast) -------------------------------------
required_environment_variables=(
  DESKBUDDY_TEAM_ID
  NOTARY_KEY_PATH
  NOTARY_KEY_ID
  NOTARY_ISSUER_ID
  SPARKLE_PRIVATE_KEY_PATH
  DESKBUDDY_DOWNLOAD_URL_PREFIX
)
missing_environment_variables=()
for variable_name in "${required_environment_variables[@]}"; do
  if [[ -z "${!variable_name:-}" ]]; then
    missing_environment_variables+=("$variable_name")
  fi
done
if (( ${#missing_environment_variables[@]} > 0 )); then
  echo "Missing required environment variables: ${missing_environment_variables[*]}" >&2
  echo "See docs/RELEASING.md for what each one is." >&2
  exit 1
fi
for key_file_variable in NOTARY_KEY_PATH SPARKLE_PRIVATE_KEY_PATH; do
  if [[ ! -f "${!key_file_variable}" ]]; then
    echo "$key_file_variable points to a missing file: ${!key_file_variable}" >&2
    exit 1
  fi
done
if [[ "$DESKBUDDY_DOWNLOAD_URL_PREFIX" != https://* ]]; then
  echo "DESKBUDDY_DOWNLOAD_URL_PREFIX must be an https URL." >&2
  exit 1
fi
DOWNLOAD_URL_PREFIX="${DESKBUDDY_DOWNLOAD_URL_PREFIX%/}/"

if [[ -z "${SPARKLE_BIN_DIR:-}" ]]; then
  # Xcode unpacks the Sparkle SPM artifact (with its command line tools)
  # into DerivedData once the project has been opened and resolved.
  SPARKLE_BIN_DIR=$(find "$HOME/Library/Developer/Xcode/DerivedData" -type d -path '*/artifacts/sparkle/Sparkle/bin' 2>/dev/null | head -n 1 || true)
fi
GENERATE_APPCAST="${SPARKLE_BIN_DIR:-}/generate_appcast"
if [[ ! -x "$GENERATE_APPCAST" ]]; then
  echo "generate_appcast not found. Open the project in Xcode once (to resolve Sparkle) or set SPARKLE_BIN_DIR." >&2
  exit 1
fi
for required_tool in xcodebuild xcrun ditto /usr/libexec/PlistBuddy; do
  command -v "$required_tool" >/dev/null 2>&1 || { echo "Missing tool: $required_tool" >&2; exit 1; }
done

if $is_dry_run; then
  echo "Dry run: nothing is built, signed or submitted. Re-run with --run to release."
fi
echo "Output: $RELEASE_OUTPUT_DIR"

# --- 2. Archive -----------------------------------------------------------------
log_step "Archive (Release, Developer ID signing, team $DESKBUDDY_TEAM_ID)"
# The updates folder is kept: generate_appcast reads earlier releases from it.
run_command rm -rf "$ARCHIVE_PATH" "$EXPORT_DIRECTORY" "$NOTARIZATION_ZIP"
run_command mkdir -p "$RELEASE_OUTPUT_DIR" "$UPDATES_DIRECTORY"
run_command xcodebuild archive \
  -project "$PROJECT_PATH" \
  -scheme "$SCHEME_NAME" \
  -configuration Release \
  -destination "generic/platform=macOS" \
  -archivePath "$ARCHIVE_PATH" \
  DEVELOPMENT_TEAM="$DESKBUDDY_TEAM_ID"

# --- 3. Export ------------------------------------------------------------------
log_step "Export the Developer ID app"
if $is_dry_run; then
  echo "    [dry run] write $EXPORT_OPTIONS_PLIST (method developer-id, team $DESKBUDDY_TEAM_ID)"
else
  cat > "$EXPORT_OPTIONS_PLIST" <<EXPORT_OPTIONS
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>developer-id</string>
	<key>teamID</key>
	<string>$DESKBUDDY_TEAM_ID</string>
	<key>signingStyle</key>
	<string>automatic</string>
</dict>
</plist>
EXPORT_OPTIONS
fi
run_command xcodebuild -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportPath "$EXPORT_DIRECTORY" \
  -exportOptionsPlist "$EXPORT_OPTIONS_PLIST"

# --- 4. Check the update keys made it into the app -------------------------------
log_step "Check SUFeedURL, SUPublicEDKey and the version in the exported app"
if $is_dry_run; then
  echo "    [dry run] read SUFeedURL / SUPublicEDKey / CFBundleShortVersionString / CFBundleVersion from $EXPORTED_APP_PATH/Contents/Info.plist"
  release_version="<version>"
  release_build="<build>"
else
  exported_info_plist="$EXPORTED_APP_PATH/Contents/Info.plist"
  read_info_value() { /usr/libexec/PlistBuddy -c "Print :$1" "$exported_info_plist" 2>/dev/null || true; }
  if [[ -z "$(read_info_value SUFeedURL)" || -z "$(read_info_value SUPublicEDKey)" ]]; then
    echo "The exported app has an empty SUFeedURL or SUPublicEDKey, so it could never update." >&2
    echo "Set both in leanring-buddy/Info.plist (see docs/RELEASING.md) and run again." >&2
    exit 1
  fi
  release_version=$(read_info_value CFBundleShortVersionString)
  release_build=$(read_info_value CFBundleVersion)
  echo "    $APP_NAME $release_version ($release_build)"
fi
RELEASE_ZIP="$UPDATES_DIRECTORY/$APP_NAME-$release_version.zip"

# --- 5. Notarize and staple -------------------------------------------------------
log_step "Notarize (notarytool, App Store Connect API key) and staple"
run_command ditto -c -k --sequesterRsrc --keepParent "$EXPORTED_APP_PATH" "$NOTARIZATION_ZIP"
run_command xcrun notarytool submit "$NOTARIZATION_ZIP" \
  --key "$NOTARY_KEY_PATH" \
  --key-id "$NOTARY_KEY_ID" \
  --issuer "$NOTARY_ISSUER_ID" \
  --wait
run_command xcrun stapler staple "$EXPORTED_APP_PATH"
run_command xcrun stapler validate "$EXPORTED_APP_PATH"
run_command spctl --assess --type execute --verbose "$EXPORTED_APP_PATH"

# --- 6. Sparkle archive and appcast ----------------------------------------------
log_step "Zip the stapled app and generate the signed appcast"
run_command ditto -c -k --sequesterRsrc --keepParent "$EXPORTED_APP_PATH" "$RELEASE_ZIP"
run_command "$GENERATE_APPCAST" \
  --ed-key-file "$SPARKLE_PRIVATE_KEY_PATH" \
  --download-url-prefix "$DOWNLOAD_URL_PREFIX" \
  "$UPDATES_DIRECTORY"

# --- 7. Publish (manual) ----------------------------------------------------------
log_step "Publish by hand"
cat <<NEXT_STEPS
    Upload $UPDATES_DIRECTORY/$APP_NAME-$release_version.zip to ${DOWNLOAD_URL_PREFIX}
    Upload $UPDATES_DIRECTORY/appcast.xml to the URL in SUFeedURL
    Keep $UPDATES_DIRECTORY between releases so generate_appcast keeps older
    entries (and can build delta updates).
    Release: $APP_NAME $release_version ($release_build)
NEXT_STEPS
