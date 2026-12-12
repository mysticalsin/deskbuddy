# Releasing Deskbuddy

Deskbuddy ships as a Developer ID–signed, notarized app that updates itself with [Sparkle 2](https://sparkle-project.org). `scripts/release.sh` does the build, notarization and appcast. A person runs it on a release Mac; it uploads nothing.

> Do not run `xcodebuild` (and so `release.sh --run`) on the Mac you develop and test with: it resets the dev build's TCC grants (screen recording, accessibility, microphone).

## How updates work in the app

- `UpdateController` (`leanring-buddy/Updates/`) starts Sparkle only when the bundle has both:
  - `SUFeedURL`: an https appcast URL (a UserDefaults override is allowed for testing a staging feed: `defaults write com.deskbuddy.app SUFeedURL https://…`)
  - `SUPublicEDKey`: the base64 EdDSA public key (bundle only, never UserDefaults)
- Both are empty in the repo's `Info.plist`, so developer builds show "Automatic updates are off in this build" in Settings → General → Updates and never contact a feed.
- Sparkle compares `CFBundleVersion` (`CURRENT_PROJECT_VERSION`), so raise it with every release. `CFBundleShortVersionString` (`MARKETING_VERSION`) is the version people see.

## One-time setup (owner)

1. **Developer ID certificate.** In the Apple Developer account, create a "Developer ID Application" certificate and install it in the release Mac's login keychain. Note the team ID.
2. **Notarization key.** In App Store Connect → Users and Access → Integrations → App Store Connect API, create a key with the Developer role. Download the `.p8` once and keep it outside the repo. Note the key ID and the issuer ID.
3. **Sparkle EdDSA keys.** After opening the project in Xcode once (so the Sparkle package resolves), run Sparkle's `generate_keys` from DerivedData (`…/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys`). It stores the private key in your keychain and prints the public key.
   - Put the public key in `leanring-buddy/Info.plist` → `SUPublicEDKey`. It is public, so committing it is fine.
   - Export the private key to a file for the release script: `generate_keys -x ~/secure/deskbuddy-sparkle-private.key`. Back it up somewhere safe. If you lose it, installed copies can never verify another update.
4. **Feed hosting.** Choose an https location for `appcast.xml` and the release zips (GitHub Releases plus a static page, Cloudflare R2 or Pages, S3…). Put the appcast URL in `Info.plist` → `SUFeedURL`.

## Environment for `release.sh`

| Variable | What |
|---|---|
| `DESKBUDDY_TEAM_ID` | Apple Developer team ID |
| `NOTARY_KEY_PATH` | path to the App Store Connect `.p8` key |
| `NOTARY_KEY_ID` | that key's ID |
| `NOTARY_ISSUER_ID` | that key's issuer UUID |
| `SPARKLE_PRIVATE_KEY_PATH` | path to the exported Sparkle private key file |
| `DESKBUDDY_DOWNLOAD_URL_PREFIX` | https URL the zips are served from (e.g. `https://downloads.example.com/deskbuddy/`) |
| `SPARKLE_BIN_DIR` (optional) | folder with `generate_appcast`; found in DerivedData by default |
| `RELEASE_OUTPUT_DIR` (optional) | default `build/release` |

The script stops before doing anything if a required variable is missing, a key file does not exist, or `generate_appcast` cannot be found. Keep the values in your shell session or a password manager, never in the repo.

## Cutting a release

1. Raise `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` for the app target in Xcode and commit.
2. Dry run: `scripts/release.sh`. It checks the environment and prints every command.
3. Real run: `scripts/release.sh --run`. Steps:
   1. `xcodebuild archive` (Release, your team) → `build/release/Deskbuddy.xcarchive`
   2. `xcodebuild -exportArchive` with `method = developer-id` → `build/release/export/Deskbuddy.app`
   3. Checks that the exported app has a non-empty `SUFeedURL` and `SUPublicEDKey`
   4. `notarytool submit --wait`, then `stapler staple` and `validate`, then `spctl --assess`
   5. Zips the stapled app into `build/release/updates/Deskbuddy-<version>.zip` and runs `generate_appcast --ed-key-file … --download-url-prefix …`, which signs the zip and writes `appcast.xml`
4. Upload the new zip to the download prefix and `appcast.xml` to the `SUFeedURL` location.
5. Keep `build/release/updates/` between releases (or restore it from the host first) so the appcast keeps older entries and Sparkle can build delta updates.
6. Check the update path: install the previous version, then use Settings → General → Updates → Check for updates.

## Release notes

`generate_appcast` picks up release notes placed next to each zip with the same base name (`Deskbuddy-1.2.0.html` or `.md`). Add one before running the appcast step if you want notes in the update window.
