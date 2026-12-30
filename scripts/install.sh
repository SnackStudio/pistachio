#!/bin/zsh
# Builds Pistachio and installs it:
#   app → /Applications/Pistachio.app      CLI → ~/.local/bin/pistachio, with pst, pist, lk and latchkey  (override with PISTACHIO_BIN_DIR or LATCHKEY_BIN_DIR)
#
# With DEVELOPMENT_TEAM set in App/project.yml the app is signed with your team and keeps values in
# iCloud Keychain. Without it, the app is signed ad hoc and keeps values in this Mac's login keychain.
set -euo pipefail
cd "${0:A:h}/.."

BIN_DIR="${PISTACHIO_BIN_DIR:-${LATCHKEY_BIN_DIR:-$HOME/.local/bin}}"
# On machines with a shared build register, builds wait for a slot there. Only the builds: the register
# cleans up what runs under it, which would take the freshly opened app with it.
REG="$HOME/Projects/_worktrees/.register/reg"
build() { if [[ -x "$REG" ]]; then "$REG" build --label latchkey -- "$@"; else "$@"; fi }
DERIVED=build/DerivedData
TEAM=$(sed -n 's/^ *DEVELOPMENT_TEAM: *"\{0,1\}\([A-Z0-9]*\)"\{0,1\} *$/\1/p' App/project.yml | head -1)

echo "==> Building the command-line tool"
build swift build -c release --product pistachio

echo "==> Building the app"
command -v xcodegen >/dev/null || { echo "xcodegen is required: brew install xcodegen" >&2; exit 1; }
(cd App && xcodegen -q)
if [[ -n "$TEAM" ]]; then
  echo "    signing with team $TEAM (iCloud Keychain)"
  # No get-task-allow: a development build would otherwise let any debugger attach to the app holding the keychain.
  SIGN=(-allowProvisioningUpdates CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO)
else
  echo "    no DEVELOPMENT_TEAM in App/project.yml: signing ad hoc (login keychain, this Mac only)"
  # The keychain-access-groups entitlement needs a real team; an ad hoc app that claims it will not launch.
  SIGN=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual CODE_SIGN_ENTITLEMENTS= DEVELOPMENT_TEAM=)
fi
build xcodebuild -quiet -project App/Pistachio.xcodeproj -scheme Pistachio -configuration Release \
  -derivedDataPath "$DERIVED" "${SIGN[@]}" build

echo "==> Installing"
if pgrep -f '/pistachio-broker$' >/dev/null; then
  echo "pistachio-broker is running and answers on the same socket; stop it, then run this again." >&2
  exit 1
fi
osascript -e 'tell application id "io.snackstud.latchkey" to quit' >/dev/null 2>&1 || true
# Wait for the old copy to be gone, or `open` below just wakes the one that is quitting. Before the rename the
# executable was Latchkey, so an older install may still be running under that name.
for _ in {1..20}; do pgrep -x Pistachio >/dev/null || pgrep -x Latchkey >/dev/null || break; sleep 0.5; done
if pgrep -x Pistachio >/dev/null || pgrep -x Latchkey >/dev/null; then
  echo "Pistachio didn't quit (an approval may be waiting); quit it, then run this again." >&2
  exit 1
fi
rm -rf /Applications/Pistachio.app
ditto "$DERIVED/Build/Products/Release/Pistachio.app" /Applications/Pistachio.app
# An install from before the rename is /Applications/Latchkey.app. Remove it only if it is this app (same bundle ID);
# items, settings and the support folder are keyed by the bundle ID and stay as they are.
OLD_APP=/Applications/Latchkey.app
if [[ -d "$OLD_APP" ]]; then
  old_id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$OLD_APP/Contents/Info.plist" 2>/dev/null || true)
  if [[ "$old_id" == io.snackstud.latchkey ]]; then
    pluginkit -r "$OLD_APP/Contents/PlugIns/PistachioSafari.appex" 2>/dev/null || true
    rm -rf "$OLD_APP"
    OLD_APP_REMOVED=1
    echo "    removed the old /Applications/Latchkey.app (now Pistachio.app)"
  else
    echo "    left /Applications/Latchkey.app alone: its bundle ID is '${old_id:-unknown}', not io.snackstud.latchkey" >&2
  fi
fi
mkdir -p "$BIN_DIR"
# The tool is installed as `pistachio`, the name macOS shows when it asks about the tool (privacy prompts, Activity
# Monitor). Earlier installs made `pistachio` a link to `latchkey`; replace the link, never write through it.
[[ -L "$BIN_DIR/pistachio" ]] && rm -f "$BIN_DIR/pistachio"
install -m 0755 .build/release/pistachio "$BIN_DIR/pistachio"
# `pst` for short; keep `lk` and `latchkey` for existing scripts and agent settings. A `latchkey` left by an earlier
# install is this tool (its signing identifier says so) and becomes a link too. Leave any other file alone.
# Read the whole signature first: with pipefail, `codesign | grep -q` fails when grep stops reading early.
ours() { local sig; sig=$(codesign -dv "$1" 2>&1) || true; grep -qE '^Identifier=(io\.snackstud\.latchkey\.cli|latchkey)$' <<<"$sig"; }
for name in pst pist lk latchkey; do
  target="$BIN_DIR/$name"
  if [[ -L "$target" || ! -e "$target" ]] || { [[ "$name" == latchkey && -f "$target" ]] && ours "$target"; }; then
    ln -sf "$BIN_DIR/pistachio" "$target"
  fi
done
# The app tells its own tool from any other program on its socket by this signature, and the tool checks the app's.
if [[ -n "$TEAM" ]]; then
  IDENTITY=$(security find-identity -v -p codesigning | awk -v t="($TEAM)\"" '/"(Apple Development|Developer ID Application):/ && index($0, t) {print $2; exit}')
  if [[ -n "$IDENTITY" ]]; then
    codesign --force --options runtime --timestamp=none --identifier io.snackstud.latchkey.cli --sign "$IDENTITY" "$BIN_DIR/pistachio"
  else
    echo "    no signing certificate for team $TEAM: the command-line tool stays unsigned, and approvals will say so" >&2
  fi
fi

# Only the installed copy should offer Latchkey's Safari extension. macOS registers every copy it sees (this build
# folder, other worktrees' builds, Xcode archives), and with several registered Safari may resolve the extension to
# one of them, so the app's "Turn On in Safari…" fails with SFErrorDomain error 1. Forget every other copy; the
# files stay where they are.
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
{ "$LSREGISTER" -dump 2>/dev/null || true; } | sed -nE 's/^path: +(.*\/(Latchkey|Pistachio)\.app) \(0x[0-9a-f]+\)$/\1/p' | sort -u |
  while IFS= read -r built; do
    [[ "$built" == /Applications/Pistachio.app ]] && continue
    if [[ -d "$built" ]]; then
      id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$built/Contents/Info.plist" 2>/dev/null || true)
      [[ "$id" == io.snackstud.latchkey ]] || continue
      pluginkit -r "$built/Contents/PlugIns/PistachioSafari.appex" 2>/dev/null || true
    fi
    "$LSREGISTER" -u "$built" 2>/dev/null || true
  done
"$LSREGISTER" -f /Applications/Pistachio.app

# Native-host manifests written for Chrome or Firefox hold the helper's path inside the app. Point any that exist at the
# new location (the extension IDs are read from them); nothing is created for a browser that was never set up.
if (( ${OLD_APP_REMOVED:-0} )) && ! python3 scripts/setup-browser-connection.py --refresh; then
  echo "note: browser connections still point at the old app; run scripts/setup-browser-connection.py (docs/chrome-extension.md)" >&2
fi

# As the Dock would: `open` hands the app this shell's environment, which can hold a coding agent's settings and tokens.
env -i HOME="$HOME" USER="$USER" LOGNAME="${LOGNAME:-$USER}" SHELL="${SHELL:-/bin/zsh}" TMPDIR="${TMPDIR:-/tmp}" \
  PATH=/usr/bin:/bin:/usr/sbin:/sbin ${SSH_AUTH_SOCK:+SSH_AUTH_SOCK="$SSH_AUTH_SOCK"} open /Applications/Pistachio.app
for _ in {1..20}; do
  "$BIN_DIR/pistachio" status >/dev/null 2>&1 && break
  sleep 0.5
done

echo
echo "Installed /Applications/Pistachio.app and $BIN_DIR/pistachio"
"$BIN_DIR/pistachio" status
case ":$PATH:" in *":$BIN_DIR:"*) ;; *) echo "note: $BIN_DIR is not on your PATH" ;; esac
