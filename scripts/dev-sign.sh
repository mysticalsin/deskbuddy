#!/usr/bin/env zsh
# Signs a local Debug build with a stable, self-signed "Deskbuddy Local Dev"
# identity, so macOS keeps the app's privacy grants (Screen Recording,
# Accessibility, Microphone) across rebuilds. Ad-hoc signing gives every build a
# new code hash, and TCC ties grants to it, so each install used to lose them.
# With one certificate, the designated requirement (identifier + certificate
# leaf) stays the same from build to build.
#
#   zsh scripts/dev-sign.sh --create-identity   # once: makes the identity in the login keychain
#   zsh scripts/dev-sign.sh <path/to/Deskbuddy.app>
#
# Local development only. Releases are signed by scripts/release.sh.
set -euo pipefail

identity_name="${DESKBUDDY_DEV_SIGNING_IDENTITY:-Deskbuddy Local Dev}"
login_keychain="$HOME/Library/Keychains/login.keychain-db"

identity_hash() {
  # A self-signed identity is not "valid" for policy checks (it is not trusted),
  # so list every code-signing identity, not only the valid ones.
  security find-identity -p codesigning "$login_keychain" | awk -v name="\"$identity_name\"" '$0 ~ name { print $2; exit }'
}

if [[ "${1:-}" == "--create-identity" ]]; then
  if [[ -n "$(identity_hash)" ]]; then
    echo "Identity \"$identity_name\" already exists: $(identity_hash)"
    exit 0
  fi
  work_directory="$(mktemp -d)"
  trap 'rm -rf "$work_directory"' EXIT
  # A throwaway passphrase only protects the .p12 between openssl and the import.
  # /usr/bin/openssl (LibreSSL) on purpose: an OpenSSL 3 .p12 uses a MAC that
  # `security import` cannot read ("MAC verification failed").
  transfer_passphrase="$(/usr/bin/openssl rand -hex 16)"
  cat > "$work_directory/openssl.cnf" <<CNF
[req]
distinguished_name = subject
x509_extensions = code_signing
prompt = no
[subject]
CN = $identity_name
[code_signing]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$work_directory/openssl.cnf" \
    -keyout "$work_directory/key.pem" -out "$work_directory/cert.pem" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$work_directory/key.pem" -in "$work_directory/cert.pem" \
    -name "$identity_name" -passout "pass:$transfer_passphrase" -out "$work_directory/identity.p12" 2>/dev/null
  # -T lets codesign use the private key without a keychain prompt on every build.
  security import "$work_directory/identity.p12" -k "$login_keychain" -P "$transfer_passphrase" -T /usr/bin/codesign >/dev/null
  echo "Created identity \"$identity_name\": $(identity_hash)"
  exit 0
fi

app_path="${1:?usage: dev-sign.sh <Deskbuddy.app> | --create-identity}"
signing_hash="$(identity_hash)"
if [[ -z "$signing_hash" ]]; then
  echo "No \"$identity_name\" identity. Run: zsh scripts/dev-sign.sh --create-identity" >&2
  exit 1
fi
# Keep the entitlements and flags Xcode put in the ad-hoc signature.
codesign --force --deep --sign "$signing_hash" --preserve-metadata=entitlements,flags,runtime "$app_path"
codesign --verify --deep "$app_path"
codesign -d -r- "$app_path" 2>&1 | grep "designated"
