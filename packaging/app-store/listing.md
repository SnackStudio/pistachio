# App Store listing

What goes into App Store Connect for the Mac App Store version (free, no in-app purchase). The first version went
out with 0.5; this is the text for the next one. Claims follow
`docs/`. Apple's limits: name and subtitle 30 characters, promotional text 170, description 4000, keywords 100 bytes,
review notes 4000 bytes; `scripts/appstore-preflight.py` checks them.

## App information

- **Name:** Pistachio: Secrets in a Shell
  (the app itself is called Pistachio.)
- **Subtitle:** Less copying. More building.
- **Bundle ID:** io.snackstud.latchkey (extension io.snackstud.latchkey.safari). **SKU:** latchkey-mac (set when the record was created; App Store Connect can't change it)
- **Primary category:** Developer Tools. **Secondary:** Productivity
- **Primary language:** English (U.S.)
- **Content rights:** the app contains no third-party content that needs rights.
- **Copyright:** 2026 Snack Studio
- **Support URL:** https://secretsinashell.com/support.html
- **Marketing URL:** https://secretsinashell.com/
- **Privacy policy URL:** https://secretsinashell.com/privacy.html
- **Price:** Free in all 175 countries and regions. No in-app purchases in this version. Released manually after approval.

## Promotional text

Your secrets. In a shell. API keys live in Keychain, not your .env files, and a command or agent gets one only when you approve it or grant its folder.

## Description

Your secrets. In a shell.

Pistachio keeps API keys in iCloud Keychain and out of your .env files. Your files hold references. Pistachio holds the values, and asks you before anything uses one, unless you've allowed it ahead of time.

IMPORT ONCE
Import a .env file. Secrets move to Keychain; settings stay put. The file keeps a reference in place of each value.

APPROVE WITH TOUCH ID
See which agent is asking, from which folder, for which keys. Allow once or deny.

GRANT A FOLDER TIME
Let one project read the keys you pick for a set time, like two hours. Then it asks again.

SEE WHAT WAS USED
Activity lists every request and every key released. Never the value.

ROTATE WITHOUT EDITING FILES
Change a key and every reference keeps working. Old values stay in History.

SAVE FROM SAFARI
A new key on a dashboard? Save it to Pistachio before you close the tab.

PRIVATE AND FREE
With iCloud Keychain on, values are end-to-end encrypted and synced to your Macs. No account, no server, no subscription, no data collected.

Works with the free Pistachio command-line tool and coding agents (separate download at secretsinashell.com). Requires macOS 15 or later.

## Keywords

secrets,api key,env,dotenv,keychain,developer,token,credentials,agent,vault,password,safari

## What's New

Agents can sign you in to websites. When a site asks an agent to sign in, it asks Pistachio instead of asking you for a password. You approve once, and Pistachio for Safari fills the form and signs in. The agent hears whether it worked, never the password. A one-time code or passkey stays with you and Apple Passwords.

Save a sign-in where you use it. With no login saved, press Save in Pistachio's panel on the site's sign-in form, then sign in. Signing in with Google, Apple or a passkey works too, and saves nothing.

Always fill: let one site's sign-in form fill as it opens, with nothing asked.

Logins and notes: a login keeps its user name and sign-in URL with the password. A note is secret text over several lines.

Push to Cloudflare Workers, Netlify, Render and GitLab, and remove variables you've deleted from the services you link.

Variables in the app: see and change an environment's variables with one approval.

Expiry dates: Review warns before a key expires.

Fewer prompts: after Touch ID, approvals in the next few minutes need only a click. Production and pushes still ask.

## Screenshots

`packaging/app-store/screenshots/` holds the ten designed 1440 × 900 JPEGs (no transparency) uploaded to App Store
Connect, in this order. Each shows fictional projects, masked values and the generic requester "Agent"; their UI matches
the app's own views.

| File | Headline |
| --- | --- |
| 01-spill | Your secrets. In a shell. |
| 02-hero | Your secrets. In a shell. (the main window) |
| 03-your-keys | Your keys. Apple's Keychain. No subscription. |
| 04-import | Move secrets to Keychain. |
| 05-safari | Save a new key where you made it. |
| 06-approve | Approve access with Touch ID. |
| 07-grant | Give a folder two hours of access. |
| 08-activity | See what the agent used. |
| 09-rotate | Rotate the key. Keep the reference. |
| 10-fresh-checkout | A fresh checkout. A familiar environment. |

## App Review information

- **Sign-in required:** No.
- **Contact:** Owner fills in name, phone (+ international format) and email (info@snackstud.io) in App Store
  Connect.
- **Notes:**

Pistachio needs no account, sign-in or developer environment to review. Everything is stored on the Mac and in iCloud Keychain; there is no server.

To exercise the app:
1. Open Pistachio and choose New Item. Enter a name such as demo/development/API_KEY and any test value, and save. Approve the macOS prompt (Touch ID or the Mac's password).
2. Choose File > Import .env File and pick a text file with lines like API_KEY=test123. Each line gets an action, Save to Keychain or Keep in file, and the sheet previews the file after import; choose Import. A sample file: put these four example lines (no real credentials) in a text file named sample.env inside a folder named shop, and import it. DATABASE_URL and API_KEY default to Save to Keychain, LOG_LEVEL and NEXT_PUBLIC_SITE_URL to Keep in file:
DATABASE_URL=postgres://demo:demo@localhost:5432/shop
API_KEY=test_not_a_real_key_123456
LOG_LEVEL=info
NEXT_PUBLIC_SITE_URL=https://example.com
3. Control-click a project in the sidebar and choose Export Environment or Copy Environment as .env. Files are written only where you choose in the system file picker.
4. Review lists findings such as duplicates; Activity logs every read and change (never values); Recently Deleted restores items.
5. Safari: enable Pistachio for Safari in Safari Settings > Extensions. On any page, select text, Control-click and choose Save Selection to Pistachio; the app asks before saving.
6. Sign-ins: in Settings > Developer > Save Sign-ins, add a site you have an account on. Open its sign-in page in Safari, press Save in Pistachio's panel, sign in, and approve; the login appears in Pistachio. Sign out and open the page again: clicking into the user name box shows a Pistachio badge in it, and choosing the login there fills it after approval.
7. Settings (Command-comma) has every option; the Help menu opens support, privacy policy and terms.

Approvals appear in Pistachio's panel: Touch ID, or Use Password for the standard macOS sheet (which also accepts Apple Watch), so a Mac without Touch ID works. A request left unanswered for two minutes is denied. Items marked safe for agents, and items covered by a folder grant the person created, are released without a prompt and still logged in Activity.

Safari extension access: its content script runs on all sites because API keys are shown on many dashboards. It looks for key-shaped text in the page locally and sends nothing anywhere until the person clicks Save; fills happen only on the item's own service site and deployment dashboards, after approval. On a sign-in form it shows Save only on sites the person listed or a sign-in the person started, and reads the password box only after Save is pressed. When the command-line tool or an agent asks to sign in, the app asks the person first; the extension then fills and submits that login's form on its own site, and the requester gets a status, never the password.

Command-line tool: optional and separate (free download, secretsinashell.com/cli.html, signed with the same team's Developer ID). The app never installs or launches it. It connects over a Unix socket in the app's App Group container, which checks the tool's code signature, and every value it asks for is approved in the app. The key proxy and AWS session features run in that tool, not in the app.

Background behavior: launching at login is off unless the person turns it on in Settings. Closing the window leaves Pistachio in the menu bar; Quit (menu bar or app menu) quits it, and quitting from the Dock quits unless the person chose otherwise in Settings.

Network: only requests the person asks for, to the provider APIs they link (Vercel, Railway, Fly, Cloudflare, Netlify, Render, GitLab). No analytics, advertising or tracking.

## App Privacy

- **Data collection:** "No, we do not collect data from this app." Nothing is sent to Snack Studio or any party it
  chooses; values sync through the person's own iCloud Keychain, and pushes go to providers the person links with
  their own token.
- **Tracking:** none.

## Age rating

Answer **None / No** to every question (no mature themes, no user-generated content shared with others, no web
browsing, no social features, no chance-based activities). Expected rating: 4+.

## Export compliance

`ITSAppUsesNonExemptEncryption` is NO in the store build: it uses only Apple's encryption (Keychain, HTTPS). The
sealed box GitHub's API requires (X25519 and XSalsa20-Poly1305) is in the `PistachioSeal` library, which the store
build doesn't link, so this version has no GitHub pushes. App Store Connect asks no export questions and needs no
documents. This is not legal advice.

## EU Digital Services Act

Snack Studio declares trader status in App Store Connect (Business > Agreements > Compliance); its address, phone and
email then appear on the EU product page.
