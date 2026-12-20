#!/bin/zsh
# Builds a Developer ID release: a notarized, stapled Pistachio.app with the command-line tool inside it, in a
# notarized, stapled disk image.
#
#   scripts/release.sh                  build, sign, notarize, staple → build/release/<version>/Pistachio-<version>.dmg
#   scripts/release.sh --skip-notarize  build and sign only (to check signing without submitting to Apple)
#   scripts/release.sh --rehearse       build from any checkout, such as a branch; never changes site/appcast.xml.
#                                       Goes with --skip-notarize too. Never publish what it makes.
#
# Needs, once per Mac:
#   - A "Developer ID Application" certificate for DEVELOPMENT_TEAM (App/project.yml), in your login keychain.
#     Xcode › Settings › Accounts › your team › Manage Certificates › + › Developer ID Application.
#   - Xcode signed in to that team (exporting creates the Developer ID provisioning profile the keychain
#     entitlement needs).
#   - Notary credentials saved under a keychain profile (default name latchkey-notary; override with
#     PISTACHIO_NOTARY_PROFILE or LATCHKEY_NOTARY_PROFILE):
#       xcrun notarytool store-credentials latchkey-notary --apple-id YOUR_APPLE_ID --team-id TEAM
#     It asks for an app-specific password (appleid.apple.com › Sign-In and Security › App-Specific Passwords).
set -euo pipefail
cd "${0:A:h}/.."

NOTARIZE=1
REHEARSE=0
for arg in "$@"; do
  case "$arg" in
    --skip-notarize) NOTARIZE=0 ;;
    --rehearse) REHEARSE=1 ;;
    *) print -u2 "release: unknown option $arg (--skip-notarize, --rehearse)"; exit 64 ;;
  esac
done
PROFILE="${PISTACHIO_NOTARY_PROFILE:-${LATCHKEY_NOTARY_PROFILE:-latchkey-notary}}"
TEAM=$(sed -n 's/^ *DEVELOPMENT_TEAM: *"\{0,1\}\([A-Z0-9]*\)"\{0,1\} *$/\1/p' App/project.yml | head -1)
VERSION=$(sed -n 's/^ *MARKETING_VERSION: *"\{0,1\}\([0-9][0-9.]*\)"\{0,1\} *$/\1/p' App/project.yml | head -1)
OUT="build/release/$VERSION"
REG="$HOME/Projects/_worktrees/.register/reg"
build() { if [[ -x "$REG" ]]; then "$REG" build --label latchkey-release -- "$@"; else "$@"; fi }
step() { print -P "%B==> $1%b" }
die() { print -u2 "release: $1"; exit 1 }

# ---------------------------------------------------------------- preflight
[[ -n "$TEAM" ]] || die "set DEVELOPMENT_TEAM in App/project.yml"
[[ -n "$VERSION" ]] || die "set MARKETING_VERSION in App/project.yml"
SAFARI_VERSION=$(sed -n 's/.*"version": *"\([0-9.]*\)".*/\1/p' App/Safari/Resources/manifest.json | head -1)
[[ "$SAFARI_VERSION" == "$VERSION" ]] || die "App/Safari/Resources/manifest.json says $SAFARI_VERSION; set it to $VERSION"
if (( REHEARSE )); then
  step "Rehearsal from $(git rev-parse --short HEAD): not for publishing, and site/appcast.xml stays as it is"
else
  python3 scripts/release_checks.py "$VERSION" || die "nothing was built. To try a build from this checkout anyway: scripts/release.sh --rehearse"
fi
IDENTITY=$(security find-identity -v -p codesigning | awk -v t="($TEAM)\"" '/"Developer ID Application:/ && index($0, t) {print $2; exit}')
[[ -n "$IDENTITY" ]] || die "no Developer ID Application certificate for team $TEAM in your keychain (see the top of this script)"
if (( NOTARIZE )); then
  xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 \
    || die "no notary credentials under keychain profile '$PROFILE' (see the top of this script)"
fi
command -v xcodegen >/dev/null || die "xcodegen is required: brew install xcodegen"
[[ -e "$OUT" ]] && rm -rf "$OUT"
mkdir -p "$OUT"
step "Pistachio $VERSION, team $TEAM$( (( NOTARIZE )) || print ', not notarizing')"

# ---------------------------------------------------------------- build
step "Building the command-line tool (Apple silicon and Intel)"
build swift build -c release --arch arm64 --arch x86_64 --product pistachio
CLI="$(build swift build -c release --arch arm64 --arch x86_64 --show-bin-path | tail -1)/pistachio"
[[ -x "$CLI" ]] || die "the universal build didn't produce $CLI"

step "Archiving the app"
(cd App && xcodegen -q)
build xcodebuild -quiet -project App/Pistachio.xcodeproj -scheme Pistachio -configuration Release \
  -archivePath "$OUT/Pistachio.xcarchive" -destination 'generic/platform=macOS' -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$TEAM" archive

step "Exporting with Developer ID"
cat > "$OUT/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
</dict></plist>
EOF
build xcodebuild -quiet -exportArchive -archivePath "$OUT/Pistachio.xcarchive" -exportPath "$OUT/export" \
  -exportOptionsPlist "$OUT/ExportOptions.plist" -allowProvisioningUpdates
APP="$OUT/export/Pistachio.app"
[[ -d "$APP" ]] || die "export didn't produce $APP"

# ---------------------------------------------------------------- the CLI inside the app
# Settings › Install Command Line Tool links ~/.local/bin/pistachio and its other names to it. The tool's file is named
# pistachio, the name macOS shows when it asks about it; Helpers/latchkey stays as a link for links made by earlier
# versions. Adding a file changes the bundle, so the
# app is signed again afterwards with the entitlements and provisioning profile the export gave it.
step "Embedding and signing the command-line tool"
# The tool claims the app's team-prefixed App Group, so it can reach the Mac App Store version's socket in that
# group's container (macOS 15 container protection). A Team-ID-prefixed group needs no provisioning profile.
cat > "$OUT/cli.entitlements" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.application-groups</key><array><string>$TEAM.io.snackstud.latchkey</string></array>
</dict></plist>
EOF
mkdir -p "$APP/Contents/Helpers"
cp "$CLI" "$APP/Contents/Helpers/pistachio"
codesign --force --options runtime --timestamp --identifier io.snackstud.latchkey.cli --entitlements "$OUT/cli.entitlements" \
  --sign "$IDENTITY" "$APP/Contents/Helpers/pistachio"
ln -sf pistachio "$APP/Contents/Helpers/latchkey"
codesign -d --entitlements - --xml "$APP" > "$OUT/entitlements.plist" 2>/dev/null
codesign --force --options runtime --timestamp --entitlements "$OUT/entitlements.plist" --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP" 2>&1 | tail -1
grep -q "keychain-access-groups" "$OUT/entitlements.plist" || die "the signed app lost its keychain entitlement"

# ---------------------------------------------------------------- notarize
notarize() {
  xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --output-format json > "$OUT/notary-$(basename "$1").json" \
    || die "notarization failed for $1 (details: xcrun notarytool log <id> --keychain-profile $PROFILE)"
  grep -q '"status" *: *"Accepted"' "$OUT/notary-$(basename "$1").json" \
    || die "Apple didn't accept $1: $(cat "$OUT/notary-$(basename "$1").json")"
}
if (( NOTARIZE )); then
  step "Notarizing the app"
  ditto -c -k --keepParent "$APP" "$OUT/Pistachio.zip"
  notarize "$OUT/Pistachio.zip"
  xcrun stapler staple -q "$APP"
  spctl --assess --type execute --verbose=2 "$APP" 2>&1 | tail -1
fi

# ---------------------------------------------------------------- the standalone command-line tool
# For people who use the Mac App Store version, which may not install code outside its container: the same signed
# binary, notarized on its own, for the Homebrew formula and the download page.
step "Packaging the standalone command-line tool"
CLI_ZIP="$OUT/pistachio-cli-$VERSION.zip"
mkdir -p "$OUT/cli"
ditto "$APP/Contents/Helpers/pistachio" "$OUT/cli/pistachio"
# Archive all command names as relative links to the same signed executable.
for name in pst pist lk latchkey; do ln -sf pistachio "$OUT/cli/$name"; done
# No AppleDouble (._) files: unzip tools outside macOS unpack them as stray files beside the tool.
ditto -c -k --norsrc --noextattr "$OUT/cli" "$CLI_ZIP"
(( NOTARIZE )) && notarize "$CLI_ZIP"
(cd "${CLI_ZIP:h}" && shasum -a 256 "${CLI_ZIP:t}") | tee "$CLI_ZIP.sha256"

# ---------------------------------------------------------------- disk image
step "Building the disk image"
STAGE="$OUT/dmg"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Pistachio.app"
ln -s /Applications "$STAGE/Applications"
DMG="$OUT/Pistachio-$VERSION.dmg"
hdiutil create -quiet -volname "Pistachio $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO "$DMG"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"
if (( NOTARIZE )); then
  step "Notarizing the disk image"
  notarize "$DMG"
  xcrun stapler staple -q "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG" 2>&1 | tail -1
fi
# Named by file alone, so `shasum -c` works next to a downloaded copy.
(cd "${DMG:h}" && shasum -a 256 "${DMG:t}") | tee "$DMG.sha256"

# The update feed Pistachio's updater reads (published with the site). Needs Sparkle's sign_update, from the resolved
# package or SPARKLE_BIN, and the EdDSA key made by generate_keys in your login keychain; without them it's skipped.
# 0.8.0 carries Pistachio's own public key but is signed with the one shared with Peel, which installed copies trust.
step "Signing the update for the appcast"
BUILD=$(sed -n 's/^ *CURRENT_PROJECT_VERSION: *"\{0,1\}\([0-9][0-9.]*\)"\{0,1\} *$/\1/p' App/project.yml | head -1)
MIN_OS=$(sed -n 's/^ *macOS: *"\{0,1\}\([0-9][0-9.]*\)"\{0,1\} *$/\1/p' App/project.yml | head -1)
UPDATE_KEY=pistachio
[[ "$VERSION" == 0.8.0 ]] && UPDATE_KEY=latchkey
SIGN_UPDATE=""
for candidate in "${SPARKLE_BIN:+$SPARKLE_BIN/sign_update}" \
    ~/Library/Developer/Xcode/DerivedData/Pistachio-*/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update(N) \
    build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update; do
  [[ -n "$candidate" && -x "$candidate" ]] && { SIGN_UPDATE="$candidate"; break; }
done
if (( REHEARSE )); then
  print "    (no appcast: this is a rehearsal)"
elif [[ -z "$SIGN_UPDATE" ]]; then
  print "    (no appcast: sign_update not found. Set SPARKLE_BIN to Sparkle's bin folder, or build the app once so Xcode resolves the package)"
elif [[ -z "$BUILD" || -z "$MIN_OS" ]]; then
  print "    (no appcast: couldn't read CURRENT_PROJECT_VERSION and the deployment target from App/project.yml)"
elif SIGNATURE=$("$SIGN_UPDATE" --account "$UPDATE_KEY" "$DMG" 2>"$OUT/sign_update.log") && [[ "$SIGNATURE" == *edSignature=* ]]; then
  python3 scripts/update-appcast.py --appcast site/appcast.xml --version "$VERSION" --build "$BUILD" \
    --min-os "$MIN_OS" --signature "$SIGNATURE" && print "    site/appcast.xml now lists $VERSION: publish it with the site"
else
  print "    (no appcast: sign_update failed, usually because there's no Sparkle key for the $UPDATE_KEY account in your keychain; import your backup with generate_keys --account $UPDATE_KEY -f FILE. See $OUT/sign_update.log)"
fi

# The Homebrew cask, once there's a public place to download from (PISTACHIO_RELEASES_REPO or LATCHKEY_RELEASES_REPO,
# as owner/name) and a homepage (PISTACHIO_HOMEPAGE or LATCHKEY_HOMEPAGE).
LATCHKEY_RELEASES_REPO="${PISTACHIO_RELEASES_REPO:-${LATCHKEY_RELEASES_REPO:-SnackStudio/pistachio}}"
LATCHKEY_HOMEPAGE="${PISTACHIO_HOMEPAGE:-${LATCHKEY_HOMEPAGE:-https://secretsinashell.com/}}"
if [[ -n "${LATCHKEY_RELEASES_REPO:-}" && -n "${LATCHKEY_HOMEPAGE:-}" ]]; then
  step "Writing the Homebrew cask and formula"
  sed -e "s|@VERSION@|$VERSION|" -e "s|@SHA256@|$(cut -d' ' -f1 "$DMG.sha256")|" \
      -e "s|@RELEASES_REPO@|$LATCHKEY_RELEASES_REPO|" -e "s|@HOMEPAGE@|$LATCHKEY_HOMEPAGE|" \
      packaging/homebrew/pistachio.rb.template | grep -v '^#' > "$OUT/pistachio.rb"
  print "    $OUT/pistachio.rb"
  sed -e "s|@VERSION@|$VERSION|g" -e "s|@SHA256@|$(cut -d' ' -f1 "$CLI_ZIP.sha256")|" \
      -e "s|@RELEASES_REPO@|$LATCHKEY_RELEASES_REPO|" -e "s|@HOMEPAGE@|$LATCHKEY_HOMEPAGE|" \
      packaging/homebrew/pistachio-cli.rb.template | grep -v '^#' > "$OUT/pistachio-cli.rb"
  print "    $OUT/pistachio-cli.rb"
else
  print "    (no Homebrew cask: set LATCHKEY_RELEASES_REPO and LATCHKEY_HOMEPAGE to write one)"
fi
step "Done: $DMG"
