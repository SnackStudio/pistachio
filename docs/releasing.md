# Releasing

This page describes direct Developer ID distribution. Mac App Store preparation, the sandbox experiment and
full-functionality submission gates are in [App Store preparation](app-store.md). Notarization is not an
App Store upload, and the direct release script must not be used to manufacture a store package.

A release is a Developer ID-signed, notarized and stapled `Pistachio.app`, with the command-line tool inside it, in a
signed, notarized and stapled disk image.

## Once per Mac

1. **Developer ID certificate.** Xcode › Settings › Accounts › your team › **Manage Certificates** › **+** ›
   **Developer ID Application**. Only the account holder or an admin of a paid Apple Developer Program team can make
   one. `security find-identity -v -p codesigning` should list `Developer ID Application: … (TEAM)`.
2. **Notary credentials.** Make an app-specific password at appleid.apple.com › Sign-In and Security ›
   App-Specific Passwords, then save it in your keychain:

   ```bash
   xcrun notarytool store-credentials latchkey-notary --apple-id YOUR_APPLE_ID --team-id YOUR_TEAM_ID
   ```

   The script uses the profile `latchkey-notary`; set `PISTACHIO_NOTARY_PROFILE` to use another.
3. **Xcode signed in to the team.** Exporting creates the Developer ID provisioning profile that the keychain
   entitlement needs.
4. **Update signing key** (once, ever). The direct download updates itself with Sparkle, which checks each update
   against an EdDSA key. `scripts/install.sh` fetches Sparkle's tools into `build/DerivedData`; then run:

   ```bash
   build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account pistachio
   ```

   It stores the private key in your login keychain under the `pistachio` account, which `release.sh` signs with, and
   prints the public key. Put that in `SPARKLE_PUBLIC_KEY` in `App/project.yml`. While it is empty the updater doesn't
   start and builds still work. The key was made on 2026-12-19. Back the private key up with `generate_keys --account pistachio -x FILE`, and never
   commit it.

   Releases up to 0.7.1 trust Peel's update key. 0.8.0 (21 December 2026) was signed with it and carries Pistachio's
   own public key; every later release is signed with Pistachio's key only, and the script no longer uses Peel's. A
   copy that skipped 0.8.0 still updates: Sparkle accepts a new key when the update has the same Developer ID as the
   installed app (`SUUpdateValidator.m`, 2.10.1; read, not yet observed). Peel's key is Peel's own and stays in use
   there.

## Making a release

1. Set `MARKETING_VERSION` (and raise `CURRENT_PROJECT_VERSION`) in `App/project.yml`, set the same version in
   `App/Safari/Resources/manifest.json` (the script refuses a mismatch), and move the `CHANGELOG.md` entry from
   "unreleased" to the date, newest items first: the app bundles the file and shows that version's notes in its What's
   New window, and the update feed embeds them. Then run `python3 scripts/changelog-page.py` for the site's changelog
   page and its "Latest version" note.
2. Check: `swift test`, and the app built and tried with `scripts/install.sh`.
3. Build:

   ```bash
   scripts/release.sh
   ```

   It builds a universal (Apple silicon and Intel) command-line tool, archives the app, exports it with Developer
   ID, puts the tool in `Pistachio.app/Contents/Helpers/pistachio` (with `latchkey` beside it as a link) and signs both, notarizes and staples the app, then
   builds, signs, notarizes and staples `build/release/VERSION/Pistachio-VERSION.dmg` and writes its SHA-256 next to
   it. `scripts/release.sh --skip-notarize` stops before submitting anything to Apple, to check signing.

   If Sparkle's `sign_update` is found (`SPARKLE_BIN`, the folder holding it, or the package Xcode resolved) and your
   keychain has the key, it then signs the disk image and adds this version to `site/appcast.xml` through
   `scripts/update-appcast.py`: the build and version from `App/project.yml`, the GitHub release URL
   (`https://github.com/SnackStudio/pistachio/releases/download/vVERSION/Pistachio-VERSION.dmg`), length, signature,
   `minimumSystemVersion` from the deployment target, this version's notes from `CHANGELOG.md` (embedded, so the update
window shows them; the script refuses a version with no notes), and a link to the site's full changelog. Otherwise it prints why it skipped
   that step; the release itself never fails for it.

4. Upload the disk image to the GitHub release `vVERSION`, then publish `site/appcast.xml` with the site (which now
   names the new version as the latest)
   (`https://secretsinashell.com/appcast.xml`). Publish it last: running copies see the new version as soon as the
   file is live. Check that the enclosure URL downloads.
5. Check the disk image on a Mac that has never had Pistachio: open it, drag Pistachio to Applications, open it, choose
   **Install Command Line Tool…** in the app menu, and run `pst status`. Gatekeeper should open it without warnings.

## Staying out of the way

Before a release, check by hand that Pistachio still behaves like an
[unobtrusive Mac app](https://github.com/zachshallbetter/formal-project-bootstrap/blob/main/docs/unobtrusive-mac-apps.md).
Use the built app, with Pistachio quit first:

- **A request starts it quietly.** Run `pst status` in Terminal. Pistachio starts with only the menu bar icon: no
  window, no Dock icon, and Terminal stays in front.
- **It quits when idle.** Leave it alone for five minutes with nothing of it on screen, and it quits. Then open it from
  Finder: the window opens and stays.
- **Login shows only the menu bar icon.** With **Open at login** on, log out and back in. Only the menu bar icon
  appears, and it's still running later.
- **Duplicate copies.** With a direct download and a TestFlight or App Store copy both installed, `pst` uses the
  verified copy that's running, and refuses with a message when both or neither are.
- **Icons.** Check each icon choice in the Dock, the menu bar, and in light and dark appearance.
- **Updates don't take focus** (direct download). In a background run, an update a scheduled check finds appears in
  the menu bar panel as **Pistachio VERSION is available**, not as a window.

## Existing installs after the rename

The bundle, Xcode project, target and scheme are Pistachio. The bundle IDs, access group and App Group keep their
Latchkey names; since 0.7.1 the keychain services, the support folder and the written URL scheme are Pistachio's, moved
in place on first launch (see [development.md](development.md)). Releases ship `Pistachio-VERSION.dmg` and
`pistachio-cli-VERSION.zip`; earlier releases keep their Latchkey file names.

- **Sparkle (direct download).** An installed `/Applications/Latchkey.app` finds the new app in the disk image by bundle
  ID and installs it at its own path: Sparkle 2.10.1 builds with `SPARKLE_NORMALIZE_INSTALLED_APPLICATION_NAME = 0`
  (`Configurations/ConfigCommon.xcconfig` in its source), so it does not rename the bundle. From 0.7.1 the app does:
  launched as `Latchkey.app`, it moves itself to `Pistachio.app`, registers the new path with Launch Services, repoints
  `~/.local/bin` links into the old bundle and starts again (`LegacyBundleName` in `App/Pistachio/Updater.swift`).
  Observed on 2026-12-18 in a clean macOS 15.7 VM, updating Latchkey 0.5.0 with three imported items, a folder grant
  and `latchkey://` references to the signed 0.7.1 through a local copy of the feed: the update installed,
  `/Applications/Pistachio.app` (0.7.1) relaunched with no `Latchkey.app` left, the support folder moved with a
  `Latchkey` link, the items and the grant appeared in 0.7.1 (which reads only the `pistachio` services), the granted
  item was read through a `latchkey://` reference without a prompt, the Safari extension registered from the new
  bundle, and the window, menu bar and What's New said Pistachio. Chrome and Firefox native-host manifests from
  `scripts/setup-browser-connection.py` (developer setups only) still name the old path: run it again with `--refresh`.
- **Homebrew.** Observed on 2026-12-22 in a clean macOS 15.7 VM with Homebrew 7.0, from Latchkey 0.5.0 installed by
  the old `latchkey` cask with three imported items and a folder grant. Sparkle offered 0.8.0 and installed it in place:
  Pistachio 0.8.0 ran from `/Applications/Latchkey.app` (a Homebrew install keeps that name; the app checks for its
  Caskroom folder) and moved the support folder. `brew update` didn't finish the move to `snackstudio/tap`: Homebrew 7
  won't tap an untrusted tap to migrate, and prints three commands instead (`brew tap snackstudio/tap`,
  `brew trust snackstudio/tap/pistachio`, `brew migrate latchkey`). After them plain `brew upgrade` found nothing, and
  `brew upgrade --cask snackstudio/tap/pistachio` installed `Pistachio.app`, removed `Latchkey.app` and linked
  `pistachio`, `pst`, `pist`, `lk` and `latchkey`. The running copy kept the socket from its deleted bundle, so every
  command was refused until it was quit; after that the items, the grant (read without a prompt), every command name
  and the Safari extension worked from `Pistachio.app`. Since then the app hands over to its replacement and quits
  when its bundle is deleted, the cask quits the app before it's removed, and the app's notice gives the commands.
- **By hand.** Observed on 2026-12-22 in the same VM state: with Latchkey 0.5.0 running, opening a `Pistachio.app`
  copied from the 0.8.0 disk image only brought Latchkey forward (macOS: "io.snackstud.latchkey is already running").
  After quitting Latchkey, Pistachio 0.8.0 started, moved the support folder, and the items, the grant (read without a
  prompt) and the Safari extension worked from `Pistachio.app`; `Latchkey.app` 0.5.0 stayed beside it. Since then
  Pistachio puts an older `Latchkey.app` beside it in the Trash at launch, unless Homebrew installed it. Quit Latchkey
  before opening Pistachio.app.
- **`scripts/install.sh`.** Quits the app by bundle ID, waits for both process names, installs `Pistachio.app`, removes
  `/Applications/Latchkey.app` only when its bundle ID is `io.snackstud.latchkey`, re-registers with Launch Services and
  runs `scripts/setup-browser-connection.py --refresh` to point existing Chrome and Firefox manifests at the new helper.

## Homebrew

Pistachio is in Snack Studio's tap, `snackstudio/tap` ([SnackStudio/homebrew-tap](https://github.com/SnackStudio/homebrew-tap)),
beside Peel. The script writes `build/release/VERSION/pistachio.rb` from `packaging/homebrew/pistachio.rb.template`:
the app, `pistachio`, `pst`, `pist`, `latchkey` and `lk` on the PATH, and a `zap` that removes Pistachio's folder and
settings (not keychain items). The download repository and homepage default to `SnackStudio/pistachio` and
https://secretsinashell.com/ (override with `PISTACHIO_RELEASES_REPO` and `PISTACHIO_HOMEPAGE`).

After the GitHub release is published, copy it to the tap as `Casks/pistachio.rb`, add a row to the tap's README,
commit and push. Copy `build/release/VERSION/pistachio-cli.rb` to the tap as `Formula/pistachio-cli.rb` too. People
install with `brew install --cask snackstudio/tap/pistachio`.

**Moving from the old tap (once, with the first release in `snackstudio/tap`).** Installs before 0.7.0 came from
`zachshallbetter/latchkey` as the cask `latchkey` and the formula `latchkey-cli`. After `pistachio` and
`pistachio-cli` are in `snackstudio/tap`, copy `packaging/homebrew/tap_migrations.json` to the root of
[zachshallbetter/homebrew-latchkey](https://github.com/zachshallbetter/homebrew-latchkey) and push it: `brew update`
then moves existing installs to the new tap and names. Push it only after the new tap has both, or `brew upgrade`
finds nothing to move to. Done with 0.7.1 (zachshallbetter/homebrew-latchkey#4). Keep the old tap repository; don't archive or delete it, since the migration file is read
from it.

The script also packages the command-line tool on its own for people who use the Mac App Store version, which can't
install it: `pistachio-cli-VERSION.zip` (the same signed binary, notarized, with its `.sha256`) and
`build/release/VERSION/pistachio-cli.rb` from `packaging/homebrew/pistachio-cli.rb.template`. Attach the zip and its
checksum to the GitHub release, and copy the formula to the tap as `Formula/pistachio-cli.rb`. The tool is signed with
the app's Team-ID-prefixed App Group (`TEAM.io.snackstud.latchkey`) so it can reach the store app's socket in that
group's container; that group needs no provisioning profile.

## What the script checks

Before it builds anything (`scripts/release_checks.py`), each refusal saying what to run next:

- The working tree has no uncommitted changes.
- `HEAD` is the current `origin/main`, after a fetch.
- No `vVERSION` tag, here or on origin, points at another commit.
- `CHANGELOG.md` has a dated entry for the version and lists nothing under Unreleased.

`scripts/release.sh --rehearse` skips these four, to try a build from a branch. It never changes `site/appcast.xml`, and
what it makes is not for publishing.

Then, as it goes:

- A Developer ID Application certificate for `DEVELOPMENT_TEAM` exists.
- The notary profile works (unless `--skip-notarize`).
- The re-signed app still has its `keychain-access-groups` entitlement and passes `codesign --verify --deep
  --strict`.
- Apple accepted both submissions, and `spctl` accepts the app and the disk image.

The Mac App Store build has no updater: it excludes Sparkle (`App/project.appstore.yml`, checked by
`scripts/appstore-preflight.py`) and updates through the App Store.

If notarization fails, the JSON for each submission is in `build/release/VERSION/`, and `xcrun notarytool log
SUBMISSION_ID --keychain-profile latchkey-notary` shows Apple's reasons.

## Identity that must not change

The bundle ID (`PRODUCT_BUNDLE_IDENTIFIER`) and the keychain access group (`keychain-access-groups` and
`LatchkeyAccessGroup` in `App/project.yml`), together with the team ID, decide which app can read people's stored
items. Changing any of them after a release leaves existing items unreadable by the new build unless the release
also ships a migration that reads the old group.

They are `io.snackstud.latchkey` and `<TEAM>.io.snackstud.latchkey`. Development builds before 0.1.0 used
`io.latchkey.Latchkey` and `<TEAM>.io.latchkey.shared`; the app keeps the old group in its entitlements
(`LatchkeyPreviousAccessGroup`) and moves anything still there into the new one when it starts
(`StoreMigration.adopt`).
