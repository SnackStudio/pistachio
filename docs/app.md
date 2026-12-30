# The app

Pistachio is a regular Mac app with a window and a menu bar icon. It also answers the command-line tool, so it needs
to be running for `pst run` to work (the tool starts it if it isn't). Only one copy runs at a time.

## The window

### Sidebar

Arranged the way 1Password arranges vaults and tags:

- **All Items**, **Review** (with how many findings) and **Activity**.
- **Projects** (and **Shared**), like vaults: choose one to see only its items. Right-click for actions on all of
  them. A project shows its own site icon when its checkout has one (a favicon or app icon under `public/`, `app/`,
  `src/app/` or `static/`), found from the folders its env files are in; otherwise a folder.
- **Services**, like tags: the services items name, each with its site's icon. The icons ship with the app, so
  nothing is fetched.
- **Grants** and **Recently Deleted**.
- Projects and Services fold away. With more than a dozen projects, a **Filter projects** field narrows the list as
  you type.
- At the bottom, where values are kept: **iCloud Keychain** or **This Mac only**. Hover for what that means.

### The list

The list's header names what's shown and how many (items, projects and services), with a **New Item** button and a
search field (⌘F). Under the search field, **Type**, **Environment**, **Project** and **Service** dropdowns narrow the
list and show what they're set to, and the button after them holds the grouping, sort order, access,
**Clear Filters**, **Import .env File…** and **Move Selected to a Project…**.

Items are listed in sections. Each section's heading is a row like the sidebar's: the project's icon (or the
environment's colour, the service's logo), its name and how many items, with a chevron that opens or folds it. Up to
eight sections start open; more start folded, so the list reads as a table of contents, and a search opens them all. **Group By** chooses
the sections: **Automatic** (environments in a project's view, projects everywhere else, Shared first), **Project**,
**Environment**, **Service**, **Type** or **None**. Within a section items are listed by name in two lines: an icon for
its type (token, API key, database, URL, password, key file, plain value; hover for its name) beside the name, and
under it what the section and view don't already say (project, environment, service), with the environment as a
badge on the right. Long names are shortened in the middle, with
the full ID on hover, and hovering a row shows a button that copies its `pistachio://` reference.

Badges on an item: a green shield for agent-safe, an orange arrow when its value changed since it was last pushed to a
remote location, a crossed-out cloud when it hasn't been pushed there yet.

Right-click a project in the sidebar to act on all its items: select all, require approval or let agents read, grant
access, move, delete. An environment's **Remote Locations…** opens from the Remote card of any of its items.

**Variables…** (an environment's menu in the list, **Environment Variables…** in an item's or a project's) shows what an
environment contains: each variable and the item or plain value it's set to, with missing items and unconfirmed
variables marked. Add, change, remove and confirm there, then **Save** asks once for all of it, as `pst env set`, `unset`
and `confirm` do. **Forget Record…** is `pst env rm`. **Link Checkout…** remembers a checkout's Git remote for the
project, as `pst project link` does.

### Review, Activity, Recently Deleted and Grants

Each is a list with the selected entry's detail on the right.

- **Review** lists findings, filtered by **Access**, **Duplicates**, **Changes**, **Environment**, **Grants** or **Health**: items
  any program can read without approval (passwords, logins and production credentials in a finding of their own, going by
  an item's kind and environment, not its value), values changed since a push or not pushed yet, environment variables
  `pst env migrate` found that nobody has confirmed, and grants ending within a day. A finding's detail lists what it's
  about and the recommended action (**Require Approval…**, **Push…**, **Confirm All…**).
- **Health** (Review) checks credentials on this Mac, from your items, their expiry dates, environments and access log; nothing is sent
  anywhere. It flags secrets nothing has read, filled, exported or pushed in 90 days (only once the access log goes
  back that far), items past the expiry date you entered or within 14 days of it, secrets unchanged for 12 months, items no environment uses (where environments are set up), and
  environments that name items that no longer exist. **Settings › Privacy › Review** changes the periods or turns each
  check off.
- **Find Duplicates…** (Review) compares every secret's value inside Pistachio, with one Touch ID, and adds a finding
  for each group holding the same key, with the same advice as `pst duplicates`. A production key used elsewhere is
  flagged to be replaced; several names for one value in one environment offer **Keep One Item…**; identifiers saved
  as secrets offer **Mark as Plain Values…**; the rest offer **Combine into Shared…**, which names the shared item.
  Environments and the files they were imported from follow, and the originals go to Recently Deleted. Groups are kept in memory until the
  app quits; no value is shown.
- **Activity** has search and filters by event and project, grouped by day. An entry's detail shows the action, the
  items, the decision, who asked through which programs, the folder and the command, and for a request for values a short timeline above them: who asked, the decision and how
  many items were released. Values are never logged.
- **Recently Deleted** has search; an item's detail shows when and by whom it was deleted, its ID, service and last
  value (shown only with approval), with **Restore Item** and **Permanently Delete…**.
- **Grants** is a table of item, folder, limits, status and end; a grant's detail has **Revoke Grant** and **Show
  Folder**.

### Selecting several items

⌘-click or ⇧-click to select several, ⇧↑ and ⇧↓ to extend the selection, and ⌘A to select every row shown. The
detail pane becomes a summary with actions for all of them: copy their references, require approval or let agents
read, set the kind or service, move, grant access, delete. Each change asks for Touch ID once.

The **Item** menu and the right-click menu act on the selected rows that are shown, with these shortcuts while the list
has focus:

| Action | Shortcut |
| --- | --- |
| Copy Value (one item) | ⌥⌘C |
| Copy Reference, or every selected item's reference, one per line | ⇧⌘C |
| Copy as Env File Lines (`NAME=pistachio://ID`) | ⇧⌘E |
| Require Approval, or Let Agents Read Without Asking | ⌥⌘A |
| Move to a Project… | ⇧⌘M |
| Grant Access… | ⇧⌘G |
| Delete… | ⌘⌫ or Delete |

Deleting always asks first. Kind has no shortcut; it's in both menus.

### An item's detail

- **Value**: hidden. The eye shows it for 30 seconds (Settings › Privacy changes this); the copy button
  copies it to this Mac's clipboard only (not to your other devices through Universal Clipboard), marks it so clipboard
  managers skip it, and clears it after the chosen delay, 60 seconds unless changed. Both ask unless the item is
  agent-safe.
- **Reference**: the `pistachio://` text to paste into a file.
- The header shows the item's name, its type (Database URL, API Key…) underneath, and its project, environment and
  service. **Edit** offers **Change Value…**, **Edit
  Details…** (kind, access, service, expiry date, note and Safari fill sites, saved together with one Touch ID), **Move…**,
  **Remote Locations…**, **Export Environment…**, **Copy Environment as .env…**, **Copy Reference** and **Delete…**
  (the item moves to Recently Deleted for 30 days).
- **Change Value…** shows what a new value has to reach: the environments that use the item, the services it's linked to,
  and the files it was exported to in plain text, which keep the old value.
- **Type** (hover for how it's stored and whether it's masked), **Access** (a menu: **Ask first**, or **No approval** to let any
  program read it without approval), **Service** (with a link to make a new key there), **Expires** when it has a date, **Project**, **Environment**, **Note**, and
  **Location**: the files it was imported from; click to list them. Under them, **Storage** says
  **iCloud Keychain** or **This Mac only**, as the sidebar does.
- Grants that cover it, with **Revoke**.
- **Remote**, when its environment is linked: where the item stands; click to manage the locations.
- **Recent Activity**, then **History**: click for the current value and each earlier one as cards, masked, with show
  and restore on the earlier ones, and the item's reference below (files keep it when the value changes); **Forget
  History…** deletes them for good.

### Exporting an environment

**Export Environment…** (in an item's **Edit** menu, and under **Export Environment** in a project's right-click menu)
writes the environment's env file from its record, as `pst export` does and with the same checks. Choose references or
values and a file. If the file exists, **Merge** updates the variables Pistachio manages, adds the missing ones and
keeps everything else in the file as it is, listing the names it adds and updates before you press **Merge**;
**Replace the file** rewrites it. Values are written in plain text, readable only by you, after an approval that
names the file; the sheet refuses a file Git tracks or doesn't ignore, and warns about a folder that syncs to a cloud
service.

**Copy Environment as .env…** puts the environment on the clipboard as an env block for a dashboard that takes a pasted
one (Vercel, Railway, Netlify, Render). It asks every time, naming the environment and that the values go to the
clipboard, and when it clears. The copy stays on this Mac, is marked so clipboard managers skip it, and clears after
the chosen delay (60 seconds unless changed) if nothing else is copied. The access log says "copied to the
clipboard", never the values. Agents can't do this.

### Adding and importing

- **New Item** in the list's header, or **File › New Item…** (⌘N).
- **File › Import .env File…** (⇧⌘I), or drop a file on the window. The sheet proposes the project and environment,
  lists each variable with an Action (Save to Keychain or Keep in file), marks keys that already exist, previews the file after import, and lists lines it leaves alone
  (empty, already references, or expiring Vercel and Turbo tokens). Import asks once. **Replace values in the file
  with pistachio:// references** rewrites the file afterwards. Actions you change are remembered for the project's next import and marked **as you chose
  before** (see [Remembered choices](import.md#remembered-choices)).

### Moving

**Move to a Project…** (item menu, **Edit › Move…**, or the list's **…** menu): pick items, a project and environment (or Shared), and the
files whose references should follow. Items keep their values, settings and history.

### Grants

What each grant covers and when it ends. **New Grant…** makes one ahead of time; **Revoke** and **Revoke All** end
them.

### Recently Deleted

Items deleted in the last 30 days, with how long each has left. **Restore** brings an item back with its settings;
**Forget for Good…** deletes it and its history.

### Remote Locations

Right-click an environment › **Remote Locations…**: its links, **Check Status** (names only; **Remove…** beside "Only there" deletes
variables left at the service, and **Bring In…** saves the ones a Railway or Vercel link has that you don't), **Push** to one or all,
and **Add a Location…**. See [Remote locations](remote.md).

## The approval panel

Every approval is one small panel titled like "Claude wants to use 2 items", with who and where under it ("Claude in
~/Projects/shop"), every item it covers, and the Touch ID fingerprint with what a touch does ("Touch ID to allow
once"). **Details** opens the process chain, the folder and the command that receives the values.

The panel appears over whatever app you're in, without bringing Pistachio's window forward, and Touch ID listens as
soon as it appears: touch the sensor, with no click first. The fingerprint is grey until there's something to allow
(a production push waits for its box) and turns red while it reads. **Use Password…** brings up the macOS sheet for
your password or an Apple Watch; a Mac without Touch ID shows **Allow…**, which does the same. For a few minutes
after you use Touch ID or your password (5 by default; **Ask for Touch ID again after** in Settings › Privacy), the
panel says so and **Allow** needs only a click. Production, pushes, requests over SSH and programs that aren't
Pistachio's tool still ask for Touch ID.

- **Releasing values to a command:** allow once, or tick **Allow from this folder** (for a time, until the agent
  quits, until revoked, or only for this command). Whether it starts ticked, and for how long, comes from Settings ›
  Privacy › **Allow from This Folder**. Earlier values, grants asked for ahead of time and changes (add, change, delete,
  import, move, restore, link) show the same panel. A change that lets agents read an item without approval, or makes
  it a plain value, says so.
- **Several requests at once:** requests from the same agent in the same folder that come in while the panel is up
  join it as rows, titled like "Claude is asking for 3 things", so one touch answers them all. Each row names every
  item it covers (its command is under **Details**), and its ⓧ denies that one alone. A request joining starts Touch
  ID over, so a touch can't allow one that just appeared. Requests from anyone else wait for the next panel.
- **Asked on their own:** pushes and removals at a linked service, where production needs its box ticked first; requests
  from another computer over SSH, from a program that isn't Pistachio's command-line tool (both with a warning), and
  from Pistachio for Safari.
- A request that waits two minutes without an answer, on the panel or behind another, is denied. A request whose
  items change while it waits (another change was approved meanwhile) asks again instead of using the answer.
See [Concepts](concepts.md#approvals).

## Locking

Pistachio locks as Passwords does: when it opens, after a time in the background (5 minutes by default; 1, 5, 15 or
60 in **Settings › Privacy**), and when the Mac sleeps or the screen locks. **Lock Pistachio** (⌃⌘L), **Lock Now** in
Settings and **Lock** in the menu bar panel lock it by hand, even with automatic locking turned off.

- **What it covers:** the window and Settings show only the lock screen, the menu bar panel lists nothing, and revealed
  values are hidden. Nothing behind the lock screen is drawn.
- **Unlocking:** Touch ID inside the lock screen, with no system sheet; it listens while the window is in front, and
  lets go when an approval panel takes over, so a touch meant for the approval isn't taken by the lock screen. The
  locked menu bar panel unlocks too: it shows Touch ID as soon as it opens ("Touch ID to unlock"), and your items
  appear in place. **Use Password…** (or a Mac without Touch ID) opens the system sheet for your password or an
  Apple Watch.
- **What it doesn't cover:** requests from commands, agents and Pistachio for Safari still show the approval panel,
  locked or not. The lock keeps the window private; approvals decide what's released.

After an import or a new item, Pistachio shows what to do next: the reference to put in your env file and the
`pst run` command for that folder, ready to copy.

## The menu bar

Click the icon to open the main window. Option-click it for the quick panel: **Open Pistachio**, search your items
(Return opens the first match in the window), copy an item's reference or value, end a grant, and see the last three
things that happened, with **Lock**, **Settings…** and **Quit** at the bottom. Right-click it (or Control-click) for a
short menu: **Open Pistachio**, **Show Quick Panel**, **New Item…**, **Lock**, **Settings…** and **Quit Pistachio**.

**Pistachio › Check for Updates…** (direct download only; the App Store updates it) looks for a newer version now. By default the direct download also checks on a schedule, downloads a found update in the background and installs it when Pistachio quits, so after a background run quits the next start is already the new version. Both are switches in **Settings › General**.

Closing the window leaves Pistachio in the menu bar without a Dock icon, so the command-line tool and agents keep
working; so does quitting from the Dock or with **⌘Q** while **Keep running in the menu bar when I quit** is on (the
default in the direct download). **Open Pistachio** in the panel or the menu, or opening the app again from Finder,
Spotlight or Launchpad, brings the window and the Dock icon back. To quit for real, use **Quit** in the menu bar panel.

Before moving Pistachio to the Trash, **Settings › General › Remove Pistachio's Files…** (direct download) undoes what setup changed outside the app, after listing it and asking: it turns off Open at login, removes the `pst` links that point at this app, and removes Pistachio's server entry and skill from each agent (other servers and settings stay, and the `.before-pistachio` copy of each original is kept). Your items, their history and the access log stay in your keychain.

Pistachio doesn't have to be left running. When the command-line tool, an agent or the browser helper needs it and it
isn't running, it starts in the background: no window and no Dock icon, just the menu bar icon, and approvals appear
as usual. A run started that way quits after five minutes with no requests and nothing of it on screen. Opening the
app yourself (the menu bar's **Open Pistachio**, the Dock, Finder, Spotlight or Launchpad) makes it an ordinary run
that stays until you quit it. **Open at login** still helps scheduled jobs that run before anything else has started
it; a run started at login also shows only the menu bar icon, and stays running. While a background run has nothing in progress, macOS may end it at once when you log out or shut down; it never does that while a request or approval is being handled.

In the direct download, an update that a scheduled check finds while Pistachio is running in the background shows in
the menu bar panel as **Pistachio VERSION is available**, with **Update…**, instead of a window taking focus.

## The Help menu

**Help** has **Pistachio Help** (the support page), **Privacy Policy**, **Terms of Use** and **Report a Security
Issue**, which opens a message to the support address with the subject "Security". The first three open
Snack Studio in your browser.

## Settings

On a new Mac, Pistachio opens a welcome window over the item list. Its pages:

- **Make it yours:** the icon (Pistachio or Key) and the palette (pistachio green, blue, plum or graphite), chosen
  separately. The Dock icon, the menu bar symbol and the welcome's colours change as you choose. The palette is the
  app's accent: selections, highlights and buttons in every window. Until a palette is picked it follows the icon:
  green with the pistachio, blue with the key. Both are also in Settings › General › Appearance.
- **When you quit Pistachio…:** stay in the menu bar (the default) or quit completely, and whether to open at login.
- **Save keys from your browser:** each of Safari, Chrome, Brave and Firefox that's installed, with the default
  browser marked. Safari's extension comes with the app and opens Safari's settings to turn it on. Chrome and Firefox
  say their extensions aren't published yet; Brave says it isn't supported, because the browser helper checks which
  browser is connecting and hasn't been reviewed for Brave.
- **Connect your agents:** installs the command-line tool, then lists Claude Code, Claude Desktop, Codex, Cursor and
  Gemini CLI where each has been used on this Mac. **Add** (or **Add to All**) registers `pst mcp` in that agent's
  user configuration and, for Claude Code and Codex, copies the Pistachio skill (see [agents](agents.md#skills-and-plugins)).
  The App Store version links to the setup guide instead.

Every choice is also in Settings, and closing the window early counts as finished. A Mac where Pistachio already has
items, or has recorded a version, never sees it. **Show Welcome Again…** in Settings › About reopens it.

**What's New in Pistachio…** in the app menu (and **What's New in This Version…** in Settings › About) shows the
current version's notes from the changelog bundled with the app, with earlier versions folded below. It opens once
by itself after Pistachio updates. In the direct download, the update notice shows the same notes before you install.

Settings has its own window, with a tab for each section: press **⌘,**, choose **Settings…** at the bottom of the
sidebar, or use **Pistachio › Settings…** or the menu bar panel's **Settings…**. The tabs are:

- **General**: follow macOS appearance or choose Light/Dark, open at login, and choose whether quitting from the
  Dock or with ⌘Q keeps Pistachio running in the menu bar. Quit in the menu bar panel always exits.
- **Privacy**: lock Pistachio automatically (on by default) and after how long in the background: 1, 5, 15 or 60
  minutes (see [Locking](#locking)). Clear copied values after 15, 30, 60 or 120 seconds; hide revealed values after
  10, 30 or 60 seconds; hide revealed values when the app loses focus; or hide them immediately. Timer changes apply on
  the next copy or reveal. Closing the window also hides values. Clipboard clearing preserves anything copied
  afterward; values stay on this Mac and retain the clipboard-manager concealment markers. This section also
  explains approval and links to active grants, and sets how long a Touch ID lasts for later approvals. **Allow from
  This Folder** sets what an approval starts with: ticked or not and for how long, for everything, a project, one of
  its environments, or an environment in every project (the most specific wins). No preference bypasses
  authorization.
- **Storage**: Keychain location, legacy-item migration, and remembered file/folder permissions in
  the App Store build. File permission and secret-release approval remain separate. macOS may retain access to
  an opened file for the rest of the process even after its bookmark is removed.
- **Developer**: install the CLI bundled in a released direct download, or show where it's installed when this copy
  has none inside (`scripts/install.sh` and Homebrew install it separately), setup help, the Safari extension (whether it's
  on, and **Turn On in Safari…**, which opens Safari's Extensions settings with Pistachio selected), activity, and the
  access log.
- **Membership**: the current plan, one-time Pro ownership and purchase date, localized App Store pricing,
  availability checks, purchase and restore actions, and purchase support/policy links. The direct build identifies
  itself and links to the plans page; it does not claim to verify App Store purchases. Pro is a non-consumable
  purchase, with no recurring subscription or renewal. All current features remain free; planned additions are
  described as planned. No purchase state is stored as an editable preference.
- **About**: app version and build, distribution, direct-build automatic updates and manual update checks, the
  copyright and licence (Functional Source License 1.1), the website, help, privacy policy, terms and security
  reporting. The App Store build gets updates through the App Store.

Preferences are saved on this Mac. Clipboard clearing defaults to 60 seconds, revealed values to 30 seconds,
hiding on loss of focus to on, locking to on after 5 minutes away, and keeping the app running after a Dock quit to on.

## Pistachio for Safari

Pistachio comes with a Safari extension that spots a new key on the page where you made it and saves it when you say
so. It recognizes the formats of about twenty providers (Stripe, OpenAI, Anthropic, GitHub, GitLab, Slack, Google,
npm, Hugging Face and others), private keys, database URLs with a password, and long random values labelled as a
secret or token. It skips what isn't secret or isn't a real key: masked values, examples, publishable keys, commit
hashes. Certificates are public, so they're never marked on the page; the toolbar panel lists them, and saving one
makes a plain (unmasked) item.

To turn it on, choose **Settings › Developer › Turn On in Safari…**: Safari opens its Extensions settings with
Pistachio selected. Tick it, then allow it on the sites you use.

- When a page shows a new key and says it won't show it again, the save panel opens from its button on its own, once;
  press **Save to Pistachio** (or Return) to save it, or **Not now**.
- For stronger matches, a **Save to Pistachio** button sits on the box that holds the key: inside a one-line field at
  its right end, or on the top edge of a larger box. The panel opens from it, beside the box rather than over the
  key. Press it, choose where it goes (shared, or a
  project's environment; a live or test key is matched to production or development when it can be) and its name,
  then **Save to Pistachio**.
- Less certain finds aren't marked on the page: the toolbar button shows how many it spotted, and its panel lists them
  (a short preview, never the value) so you can open the save panel for one.
- For anything it missed, select the text, Control-click, and choose **Save Selection to Pistachio**.
- It also notes fields that expect a key, token, secret, private key, certificate or connection string, the way a
  password manager spots password fields: by label, placeholder, name and autocomplete hint, never by what's in them.
  Sign-in passwords, one-time codes and email fields aren't counted. The toolbar panel lists them.
- **Fill from Pistachio:** click into one of those fields and a Pistachio badge appears in it. The badge lists the items
  that may be filled on this site, most like the field first; choose one and approve with Touch ID, and the value goes
  into that field. An item may be filled only on its service's own key page host (a Stripe key on dashboard.stripe.com)
  and on the dashboards where deployments keep environment variables and secrets: Vercel, GitHub, Railway, Fly,
  Netlify, Render, Cloudflare, Supabase, Heroku, and the AWS and Google Cloud consoles. Never on a site a platform
  hosts for its customers (railway.app, vercel.app, netlify.app, onrender.com, fly.dev, herokuapp.com). To choose instead, set **Fill in Safari on** in the item's
  details (host names separated by commas, each covering its subdomains): the item is then filled only on those
  sites. Leave it empty for the default. The app decides this, over https only, and asks every time; no folder grant
  or agent-safe setting stands in. Fill never reaches a frame inside the page.
- **Always fill on a site:** when you approve filling a login, tick **Always fill on HOST** (for a time, or until
  revoked). From then on, a sign-in form on exactly that host gets the user name and password as the page opens, with
  nothing asked; you check it and submit. It's a fill grant, listed in Grants with the site in place of a folder, and
  revoking it ends it. It applies only to logins, only when that login is the one granted for the site, and never to a
  form you've already started typing in.

- **Save a sign-in from its page:** when an agent asks for a site Pistachio has no login for, click the notification (or
  open that site's sign-in page yourself), and a panel offers **Save this sign-in?** Press **Save**, sign in as usual (Passwords can fill the form), and approve in
  Pistachio. The panel shows for a day after the agent asked; if the site refused the saved password, it offers **Update**
  instead. It also shows on sites you add in Settings › Developer › Save Sign-ins until a login is saved, and nowhere else. **Not now**
  closes it and **Never here** stops it for the site. When the site remembers your account and shows only a password box,
  the panel takes the user name from the page, or asks you for it if the page hides part of it. The password box is read only after you press the button: at once if it's filled in, otherwise when it is. It
  never shows for one-time codes or passkeys, in a frame, on a form with several password boxes, or in a private window.

The app asks you to approve, showing the page's site, and the item's note says where it came from. Saving over an
existing item keeps the old value in its history. After a save, the panel shows the reference to use, ready to copy.

Spotting happens in the page: nothing leaves it until you press Save, and then the value goes only to the app.

Turn it on in Safari › Settings › Extensions; Safari asks you to allow it on each site, or on all of them. Its toolbar
button says whether it can reach Pistachio and lists what it found on the page. If Pistachio isn't listed
there with a development build, turn on Safari › Settings › Advanced › **Show features for web developers**, then
Develop › **Allow Unsigned Extensions**; a notarized release doesn't need this.

The extension can't read stored values; the one exception is fill, which releases one item into the field you chose
after you approve it. It reaches the app through its own socket, which admits only Pistachio's signed extension and only
for listing item names, saving a value and filling one item.

