#!/bin/zsh
# Runs the worker on http://localhost:8787 for local development and points the app at it.
#
# API keys are read from the macOS Keychain by name (generic passwords, one account per key name)
# at start-up, never from the repo. Set DESKBUDDY_KEYCHAIN_SERVICE to the Keychain service your keys
# live under (default: deskbuddy). Add a key with:
#   security add-generic-password -U -s <service> -a ANTHROPIC_API_KEY -w
#
# What it does:
#   1. Creates a local APP_TOKEN in the Keychain the first time (DESKBUDDY_APP_TOKEN), shared by worker and app.
#   2. Writes worker/.dev.vars (0600, gitignored) for wrangler and deletes it again when the worker stops.
#   3. Points the app at the local worker (UserDefaults for com.deskbuddy.app), and picks Apple Speech
#      for transcription when there is no AssemblyAI key.
#   4. Starts `wrangler dev` in the foreground. Ctrl+C stops it.
#
# Usage: zsh scripts/dev-local.sh            (start the worker)
#        zsh scripts/dev-local.sh --check    (only report which keys are present, start nothing)
set -euo pipefail

REPOSITORY_ROOT=${0:A:h:h}
WORKER_DIRECTORY="$REPOSITORY_ROOT/worker"
DEV_VARS_PATH="$WORKER_DIRECTORY/.dev.vars"
KEYCHAIN_SERVICE=${DESKBUDDY_KEYCHAIN_SERVICE:-deskbuddy}
APP_BUNDLE_IDENTIFIER=com.deskbuddy.app
LOCAL_WORKER_URL=http://localhost:8787

REQUIRED_KEY_NAMES=(ANTHROPIC_API_KEY)
# Each optional key unlocks one feature; the worker answers that route with an error without it.
OPTIONAL_KEY_NAMES=(
  ELEVENLABS_API_KEY      # spoken replies (classic voice)
  ASSEMBLYAI_API_KEY      # streaming transcription (else Apple Speech)
  OPENAI_API_KEY          # realtime voice engine, gpt-* agent models
  COMPOSIO_API_KEY        # connected apps (Gmail, Slack, ...)
  BRAVE_API_KEY           # picture cards and photo() (else keyless Wikimedia Commons)
  SUPABASE_JWT_SECRET     # signed-in accounts (HS256 tokens)
  STRIPE_SECRET_KEY       # billing checkout and portal
  STRIPE_WEBHOOK_SECRET   # billing webhook
)

read_keychain_value() {
  local key_name=$1
  security find-generic-password -s "$KEYCHAIN_SERVICE" -a "$key_name" -w 2>/dev/null || true
}

typeset -A key_values
missing_required_key_names=()
missing_optional_key_names=()
for key_name in $REQUIRED_KEY_NAMES; do
  key_values[$key_name]=$(read_keychain_value $key_name)
  [[ -n ${key_values[$key_name]} ]] || missing_required_key_names+=$key_name
done
for key_name in $OPTIONAL_KEY_NAMES; do
  key_values[$key_name]=$(read_keychain_value $key_name)
  [[ -n ${key_values[$key_name]} ]] || missing_optional_key_names+=$key_name
done

echo "Keychain service: $KEYCHAIN_SERVICE"
for key_name in $REQUIRED_KEY_NAMES $OPTIONAL_KEY_NAMES; do
  if [[ -n ${key_values[$key_name]} ]]; then echo "  present  $key_name"; else echo "  missing  $key_name"; fi
done

if (( ${#missing_required_key_names} > 0 )); then
  echo "Missing required key(s): ${missing_required_key_names[*]}. Add them to the Keychain service '$KEYCHAIN_SERVICE' first." >&2
  exit 1
fi
if [[ ${1:-} == --check ]]; then exit 0; fi

# 1. The local app token: generated once, kept in the Keychain, never printed.
app_token=$(read_keychain_value DESKBUDDY_APP_TOKEN)
if [[ -z $app_token ]]; then
  app_token=$(openssl rand -hex 32)
  security add-generic-password -U -s "$KEYCHAIN_SERVICE" -a DESKBUDDY_APP_TOKEN -w "$app_token"
  echo "Created a local app token in the Keychain (DESKBUDDY_APP_TOKEN)."
fi

# 2. worker/.dev.vars exists only while the worker runs.
remove_dev_vars() { rm -f "$DEV_VARS_PATH"; }
trap remove_dev_vars EXIT INT TERM
(
  umask 077
  {
    echo "APP_TOKEN=$app_token"
    for key_name in $REQUIRED_KEY_NAMES $OPTIONAL_KEY_NAMES; do
      if [[ -n ${key_values[$key_name]} ]]; then echo "$key_name=${key_values[$key_name]}"; fi
    done
  } > "$DEV_VARS_PATH"
)

# 3. Point the app at the local worker.
defaults write $APP_BUNDLE_IDENTIFIER WorkerBaseURL $LOCAL_WORKER_URL
defaults write $APP_BUNDLE_IDENTIFIER WorkerAppToken "$app_token"
if [[ -z ${key_values[ASSEMBLYAI_API_KEY]} ]]; then
  defaults write $APP_BUNDLE_IDENTIFIER VoiceTranscriptionProvider apple
  echo "No AssemblyAI key: the app will transcribe with Apple Speech."
else
  defaults delete $APP_BUNDLE_IDENTIFIER VoiceTranscriptionProvider 2>/dev/null || true
fi
echo "App points at $LOCAL_WORKER_URL. Launch it from Xcode (Cmd+R) once the worker is up."

# 4. Start the worker.
cd "$WORKER_DIRECTORY"
[[ -x node_modules/.bin/wrangler ]] || npm install --no-fund --no-audit
npx wrangler dev --port 8787
