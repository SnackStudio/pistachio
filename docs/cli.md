# Command line

`pst` is the short command for Pistachio; `pistachio` is the full command. Both run the same tool.
Installers, Homebrew and standalone releases provide these names. Source builds support `swift run pst`
and `swift run pistachio`.

The tool talks to the app, starting it in the background if needed. `pst get` prints a value, so agents must not
use it. Child output uses exact-value masking, which transformed secrets can bypass. `pst help` prints a summary.
Generated pre-commit hooks find an installed command on your PATH.

| Surface | Name |
|---|---|
| Shell command | `pst` or `pistachio` |
| Environment configuration | `PISTACHIO_*` |
| Credential references | `pistachio://`, `pistachio-file://` |
| MCP tool names | `pistachio_*` |

`pst` abbreviates the shell command only.

IDs are `NAME` (shared) or `project/environment/NAME`. Where a command takes several, separate them with commas, and
where it says PATTERN you can use `project/*` or `project/environment/*`.

## Running commands

### `pst run [options] -- COMMAND [ARGS...]`

Starts COMMAND with every `pistachio://ID` in its environment replaced by the item's value.

| Option | |
|---|---|
| `--env-file FILE` | Load `KEY=VALUE` lines from FILE first. Repeatable. |
| `--env PROJECT/ENV` | Set the environment's variables from its record (see [Environments](#environments)). Without a record, or before `env migrate` has run, it also loads what the older lookup finds: each item in the environment as its name, plus the shared items in the same checkout as its files (as recorded on import), and says so. Repeatable. |
| `--file NAME=ID` | Set NAME to the path of a temporary file holding the value. `NAME=pistachio-file://ID` in an env file does the same. The file is readable only by you and deleted when COMMAND exits. |
| `--no-masking` | Don't hide values in COMMAND's output, and start it directly. |
| `--proxy` | Keep `OPENAI_API_KEY` and `ANTHROPIC_API_KEY` out of COMMAND entirely (see below). |
| `--proxy-models A,B` | With `--proxy`: refuse requests that don't name one of these models in their JSON body. |
| `--proxy-requests N` | With `--proxy`: refuse requests after N have been forwarded. |
| `--aws-session`, `--aws-role ARN`, `--aws-for TIME` | Give COMMAND short-lived AWS credentials instead of the long-lived key (see below). |

Items that aren't agent-safe or covered by a grant ask for approval first. Values of secret kinds that are 6
characters or longer are replaced with a concealment marker in COMMAND's output, including values split across
two chunks of output; multi-line values are hidden line by line.

COMMAND's exit status becomes `pst run`'s. If COMMAND is killed by a signal, the status is 128 plus the signal.

### Docker Compose

`pst run --env-file .env -- docker compose up` gives the values to Compose, not to your containers. Compose passes on
only what its file names:

```yaml
services:
  api:
    environment:
      DATABASE_URL:                        # no value: taken from the environment Compose runs in
      API_URL: https://${API_HOST}/v1      # filled in from the same place
```

Don't list a file of references under `env_file:`. Compose reads that file from disk itself, so the container gets the
text `pistachio://shop/development/DATABASE_URL` instead of the value. Name each variable under `environment:` as above.
A value given to a container is visible to anyone who can run `docker inspect` on it.

### `pst check [--env-file FILE]... [--env PROJECT/ENV]... [--file NAME=ID]... [NAME=pistachio://ID]... [IDS] [--json]`

What `pst run` with the same options would get without asking (agent-safe or covered by a grant), what would ask you, and what's missing. Asks nothing and releases nothing. Exits 66 if an
item is missing, otherwise 0.

References set in front of a command count too. Give them either way: `DB=pistachio://shop/development/DB pst check` or
`pst check DB=pistachio://shop/development/DB`.

### `pst shell-hook zsh|bash`

Prints a hook for your shell's startup file, so a project's secrets are in the terminal as soon as you `cd` into it:

```sh
eval "$(pst shell-hook zsh)"   # in ~/.zshrc; bash: eval "$(pst shell-hook bash)" in ~/.bashrc
```

After each change of folder the hook runs `pst shell-env`. Entering a folder whose `.env` or `.env.local` (or a
parent's, up to your home folder) holds `pistachio://` references sets those variables to their values, `.env.local`
over `.env`. They're asked for once, as `pst run` asks, so **Allow from this folder** covers later visits. Moving
around inside the folder asks nothing more; leaving it unsets them. Variables without a reference aren't touched, and
`pistachio-file://` references are left to `pst run`. Commands in that shell get the values directly: unlike `pst run`,
their output isn't masked. `pst shell-env` refuses to print to a terminal; only the hook reads it.

### `pst mcp`

Serves Pistachio's tools to an agent over MCP, on standard input and output. See
[Pistachio's MCP server](agents.md#pistachios-mcp-server).

### Keys that never reach the command (`--proxy`)

With `--proxy`, a variable that is exactly a reference to an OpenAI or Anthropic key gets a placeholder instead, and
`OPENAI_BASE_URL` or `ANTHROPIC_BASE_URL` points at a port on this Mac that `pst run` listens on. Requests there
that carry the placeholder go to `api.openai.com` or `api.anthropic.com` with the real key in its place; anything
else is refused. The real key stays in `pst run`, so COMMAND can use it but can't read, print or send it
anywhere else.

```bash
pst run --proxy --env shop/development -- npm test
```

It works with programs that use the OpenAI or Anthropic SDKs (or read those base URL variables). Proxy mode
refuses to start if a supported key is not a whole reference, its base URL is already set, or the key would also
be delivered through another variable or key file. Unset custom base URLs before running. At least one supported
key reference is required. Other credentials are delivered normally and are not protected by this proxy.

Only COMMAND and the processes it starts can use the proxy: a request from any other program, even one that knows
the placeholder, gets a 403, and the proxy stops when COMMAND exits. A process that detaches from COMMAND (so
launchd adopts it) is refused too. `--proxy-models` and `--proxy-requests` narrow what COMMAND may do with the key;
with `--proxy-models`, only requests with a JSON body naming a listed model are forwarded (so `GET /v1/models`,
multipart uploads and compressed bodies are refused). When either is set, `pst run` prints
a proxy-limits notice on standard error. Both need `--proxy`. See [Security](security.md) for
what this does and doesn't protect.

### Short-lived AWS credentials

With `--aws-session`, `pst run` signs a request to AWS STS with your long-lived access key (`AWS_ACCESS_KEY_ID`
and `AWS_SECRET_ACCESS_KEY`, both `pistachio://` references) and gives COMMAND the temporary credentials STS returns:
`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` and `AWS_CREDENTIAL_EXPIRATION`. `--aws-role ARN`
assumes that role instead. They last 15 minutes unless `--aws-for` says otherwise (at most 12 hours), so a leaked
value soon stops working. The long-lived key never reaches COMMAND. No AWS CLI is needed. MFA isn't supported yet.

```bash
pst run --aws-role arn:aws:iam::123456789012:role/dev --aws-for 1h --env shop/development -- terraform plan
```

### `pst get ID [--username | --url]`

Prints one value. Asks unless the item is agent-safe or covered by a grant. `--username` and `--url` print a login's
user name or sign-in URL instead; they aren't secret, so they come from the item list without asking.

## Items

### `pst list [--project P] [--json]`

IDs grouped by project and environment, with kind, service, whether agents may read them, the expiry date if it has one, and the note. `--json` prints
the same as JSON. Never values.

### `pst set ID [--kind KIND] [--username NAME] [--url URL] [--generate [--length N]] [--agent-safe] [--note TEXT] [--service NAME] [--expires YYYY-MM-DD]`

Adds or changes an item. The value is read from standard input, or prompted for (hidden) in a terminal. Kinds:
`token`, `password`, `key`, `value`, `login`, `note`. Asks for approval. Replacing a value keeps the old one as a
version.

A `login` is a sign-in: its value is the password, and `--username` and `--url` keep the user name and sign-in page
with it (either one makes a new item a login). They aren't secret: `pst list --json` shows them, and `pst get ID
--username` prints one. Pistachio for Safari fills a login only on its sign-in URL's site, and fills the user name too.
In an env file, reference the password as `pistachio://ID` and write the user name as a plain setting. A `note` is
secret text over several lines, such as recovery codes; pipe it in on standard input.

```bash
pst set shop/production/ADMIN --username admin@example.com --url https://shop.example.com/login --generate
```

`--generate` makes a random value instead, for secrets you create yourself (a database password, a webhook or session
signing secret), and doesn't print it; read it later with `pst get` or reference it with `pistachio://ID`. A password
is 24 characters (a login's too) with at least one upper-case letter, lower-case letter, digit and symbol; a token
(`--kind token`) is 43 base64url characters. `--length` sets 8 to 128 characters. Symbols leave out anything a shell, an env file or a URL
would need quoted, so a generated password can go into a connection string as is. Keys, notes and plain values can't be
generated. A new item is a password unless `--kind` says otherwise; an existing one keeps its kind.

### `pst update IDS|PATTERN... [--agent-safe yes|no] [--kind KIND] [--service NAME] [--note TEXT] [--username NAME] [--url URL] [--fill-sites HOSTS] [--expires YYYY-MM-DD]`

Changes settings on many items with one approval. Values are untouched. `--service ""` clears the service; so do
`--username ""` and `--url ""` for a login's user name and sign-in URL.
`--fill-sites vercel.com,app.netlify.com` sets the only sites Pistachio for Safari may fill the items on (each covers
its subdomains; up to 20); `--fill-sites ""` goes back to the default: for a login, its sign-in URL's host; otherwise
the item's service's own key page host and the deployment platforms' dashboards.

`--expires 2027-01-31` records the last day the value works, as the service that issued it says; `--expires ""` clears
it. Pistachio doesn't look it up. Review warns before the date and after it passes, `pst list` shows it, and the item is
still released either way. The date belongs to the value, so saving a different value clears it (give the new one's with
`pst set ID --expires`), and restoring an earlier value brings its date back. The date
syncs with the item; a Mac running a Pistachio from before expiry dates drops it when it changes that item.

### `pst rm IDS|PATTERN...`

Deletes items with one approval. They go to Recently Deleted for 30 days. If any named item doesn't exist, nothing
is deleted.

### `pst mv IDS | --from-file FILE  --to PROJECT/ENV | --shared  [--file FILE]...`

Moves items into a project's environment, or back to shared, with one approval. Values, settings and history move with
them. References are then updated in the files the items were imported from, in each `--file`, and in the
`--from-file` file. `--from-file FILE` moves every shared item FILE refers to. If any target ID already exists,
nothing moves.

### `pst duplicates [--json]`

Lists groups of items holding the same value, counted by kind at the top, and what to do about each, with the
command to run:

- production shares a value with another environment: give production its own key;
- several names for one value in one environment (`PGHOST` and `POSTGRES_HOST`): keep one item there;
- a shared item already holds it: point the rest at it;
- the same key across projects: combine into one shared item. A suggested name that another group also suggests, or
  that a shared item already has, gets the first project as a prefix (`MANAGER_DATABASE_URL`);
- identifiers rather than secrets (IDs, hosts, public keys, web addresses without credentials): mark them plain values.

Values are compared inside Pistachio and never shown; plain values and values shorter than 8 characters are left out.
It asks for approval every time (grants and agent-safe settings don't stand in), and agents can't ask. `--json` gives
`items`, `advice`, `summary` and `into` for each group.

### `pst scan [DIR] [--json]` | `scan --staged` | `scan --install-hook [--force]`

Finds env files under DIR (default: the current folder; `.env`, `.env.*` and `*.env`, not examples, templates or
backups, not in `node_modules`, build or `.git` folders) that still hold plain values, and prints each as
`FILE:LINE  NAME` with the reason, never a value:

- the value equals a stored item: the line names the item(s). The values are compared inside Pistachio, which receives
  the values found in the files and returns only item IDs. Like `duplicates`, it asks every time (grants and
  agent-safe settings don't stand in), and agents can't ask. Plain items and values shorter than 8 characters are
  left out;
- the value looks secret: a private key, a password or a connection string with credentials, a token with a known
  prefix (`sk_live_`, `ghp_`, `AKIA`...), or a long value under a name such as `*_TOKEN`, `*_SECRET` or `*_API_KEY`.
  Identifiers (IDs, hosts, public addresses) and `pistachio://` references are not findings. This check is local.

Exits 1 when anything is found, so it works in scripts; if Pistachio can't compare (not approved, not running), the
values that look secret are still reported, and it exits 1. `--json` gives `place`, `key`, `reason` (`stored` or
`looks-secret`) and `items` for each finding.

`--staged` scans only the lines a commit would add, from the Git index, in env files that are staged.

`--install-hook` writes a Git pre-commit hook (in the repository's `.git` hooks folder, shared by its worktrees) that runs
`pst scan --staged` and refuses the commit on findings. A hook that isn't Pistachio's is left alone unless
`--force`. A repository whose `core.hooksPath` points outside its `.git` folder gets no hook written; the message
names that folder so you can add `pst scan --staged` to a hook there yourself. If neither `pst` nor `pistachio` is on the PATH, the hook says so and lets the commit through. Skip it for one
commit with `git commit --no-verify`.

### `pst combine IDS --into NAME|ID [--file FILE]...`

Makes items holding one value into one shared item NAME, or into one item ID of the environment they're all in, with
one approval. NAME is created from them (agent-safe only
if every one was; the service if they agree; where they were used, combined), or must already hold the same value.
The others go to Recently Deleted, environment records point at NAME, and references are updated in the files the
items were imported from and in each `--file`. If the values differ, nothing changes. Agents can't combine.

## Environments

Each environment has a record: its variables, each pointing at an item (shared items too) or holding a plain setting
such as `PORT=3000`. Records sync with your items, so an environment works the same on every Mac, wherever its
checkout is. Import, `set` and `mv` keep them current; an item's `usedIn` paths are kept only as history.

### `pst env [list]`, `pst env show PROJECT/ENV [--json]`

Records, and one record's variables. Unconfirmed variables are marked.

### `pst env migrate [--dry-run]`

Makes or completes records from what Pistachio already knows: each environment's own items, the shared items the older
lookup would load, and, from the files its items were imported from (when they're on this Mac), the references and
plain settings those files hold. It only adds: a stored variable is never changed, and running it again is safe.
What it found through file locations is unconfirmed until `env confirm`. It reports instead of choosing: two
sources that disagree, a reference to an item that doesn't exist, a file that isn't on this Mac, and a plain value
that may be secret. Only numbers up to six digits and `true`/`false` are recorded from files without asking you.
One approval.

### `pst env set PROJECT/ENV NAME=pistachio://ID|NAME=VALUE...`, `env unset PROJECT/ENV NAME...`, `env confirm PROJECT/ENV [NAME...]`

Change one record with one approval. `NAME=pistachio://ID` points a variable at an item (it must exist);
`NAME=VALUE` is a plain setting. A plain setting that looks secret (by its name or value) is refused: save it as an
item and point the variable at it. `env confirm` with no names confirms everything unconfirmed.

### `pst env rm PROJECT/ENV`

Forgets an environment's record, with one approval. Its items stay, and `run --env` goes back to finding them by ID
until a record is made again.

### `pst export PROJECT/ENV [--out FILE [--merge [--yes] | --replace]] [--values [--clipboard]]`

Writes the environment's env file from its record: `pistachio://` references and plain settings, sorted by name, to
standard output or FILE.

- An existing FILE is left alone, and the variables that would change are named, unless `--merge` or `--replace`. A
  symbolic link or anything but a regular file is refused. The file is written beside its destination and renamed into
  place, so it's never half-written.
- `--merge` updates the variables the record has, appends the ones missing, and leaves every other byte of the file as
  it is: comments, blank lines, order, variables Pistachio doesn't manage, line endings, a last line without one. A
  variable already holding the value is left as written; an updated line keeps its indentation and `export` and loses
  an inline comment. It lists the names it will `add` and `update`, then asks to go ahead (`--yes` skips that; without
  a terminal `--yes` is required). The file must be UTF-8 `KEY=VALUE` lines, and it's refused if it changes while
  waiting. Nothing to change writes nothing. A file that doesn't exist yet is created, as without `--merge`.
  With `--values`, a variable already in the file is listed as an update before its value is known, and a merged file
  becomes readable only by you.
- `--replace` rewrites the whole file, losing its comments and other variables.
- `--values` writes the values themselves, in plain text. It needs `--out` (or `--clipboard`), asks every time with
  the file named (no grant, agent-safe setting or earlier approval stands in), writes the file readable only by you,
  and the access log records which items went to which file, never the values. Agents can't use it. Inside a Git
  checkout the file must be ignored and not tracked, or nothing is asked or written; a file in a folder that syncs to
  iCloud Drive, Dropbox, Google Drive or OneDrive gets a warning, since the values would leave the Mac.
- `--values --clipboard` copies the environment as an env block (no header comment) for a dashboard that takes a
  pasted one, instead of writing a file. It asks every time, naming the environment and that the values go to the
  clipboard. The copy is for this Mac only (not Universal Clipboard), marked concealed and transient so clipboard
  managers skip it, and cleared after 60 seconds if nothing else was copied meanwhile (a detached `pistachio
  clipboard-clear` does it, so the command can exit). Agents and Safari can't copy, nor can a request forwarded over
  SSH (the clipboard would be on the other computer). The log records "copied to the clipboard", never the values;
  unlike a file, a copy can't be traced afterwards.
- Unconfirmed variables and references to missing items are noted on standard error.

### `pst project [DIR]`, `project link [NAME] [DIR] [--remote R]`, `project unlink NAME [DIR]`, `project list`

Which project a checkout is, from its Git remotes (read from git's config, normalized to `host/owner/repo`, never
with credentials). `project` shows the matching project and its environments, and the `export` command to run.
`link` remembers the checkout's `origin` (or `--remote R`, or its only remote) as project NAME, by default the folder's
name; it asks. A remote belongs to one project; unlinking a project's last remote forgets the project. Import names items after a linked project when the checkout's origin
matches exactly one, so a clone under another folder name keeps its project. A match only names the project: it
never releases a value or widens a grant. A match through a remote other than `origin`, as a fork has, is flagged
and never taken as the project.

### A references file for fresh clones

An env file of references holds no secrets, so it can be committed. Name it `.env.pistachio`, so it isn't confused with
the gitignored `.env.local`:

```bash
pst export shop/development --out .env.pistachio
pst run --env-file .env.pistachio -- npm run dev
```

A new clone then runs without an export step, on any Mac that has the items, and each value is still approved there.
After changing the environment, run the export again with `--merge`.

- Export without `--values`; a file with values must not be committed. `pst scan` finds one.
- The file shows the item IDs and the environment's plain settings, such as `PORT`. Leave it out of a public repository
  if those names say too much.
- If `.gitignore` covers `.env*`, add `!.env.pistachio` after that line.

## Importing

### `pst import FILE... [options]`

| Option | |
|---|---|
| `--batch LIST` | Also import the files listed in LIST, one path per line (`#` comments allowed). |
| `--scan DIR` | Also import every `.env` and `.env.*` under DIR, skipping examples, templates, backups, and dependency, build and `.git` folders. |
| `--project P`, `--env E` | Place items here instead of what the repository and file name imply. |
| `--shared` | Import as shared items named after their keys. |
| `--share-identical` | With several files, make a name with the same value in every file one shared item. |
| `--rewrite` | Replace each imported value in its file with its reference. |
| `--replace` | Overwrite items that already exist (old values are kept as versions). |
| `--dry-run` | Show what would happen; send nothing. |
| `--only KEY,...` | Import only these keys (one file only). |
| `--kind KIND`, `--kind KEY=KIND` | Kind for all keys, or one. |
| `--class KEY=secret\|setting\|public\|auto` | Class one line. [Remembered](import.md#remembered-choices) for the project's later imports; `auto` forgets the choice. |
| `--agent-safe KEY,...` or `all` | Mark keys agent-safe. |
| `--agent-safe-pattern PATTERN,...` | Import matching names as agent-safe plain values. |
| `--skip PATTERN,...` | Leave matching names alone. |
| `--no-default-skip` | Import `VERCEL_OIDC_TOKEN`, `VERCEL_*`, `TURBO_*` and the names Railway sets itself too. |

See [Importing](import.md) for how projects and environments are chosen, and how conflicts are handled.

## History

| Command | |
|---|---|
| `pst history ID` | Earlier values: when, why (replaced, deleted, replaced by a restore) and by whom. Never values. |
| `pst restore ID [--version N]` | Put back version N (1 is the most recent), or bring back a deleted item with its settings. Restoring an item that still exists changes only its value; its agent-safe, kind and fill-site settings stay as they are now. The current value is kept as a version first. Asks. |
| `pst deleted` | Items deleted in the last 30 days, with days left. |
| `pst forget IDS` | Delete earlier values for good. Asks. |

## Signing in to websites

| Command | |
|---|---|
| `pst sign-in SITE\|URL [--account ID] [--browser safari\|chrome\|firefox] [--no-submit] [--wait SECONDS] [--json]` | Sign in to a site in your browser with a login saved in Pistachio, through its browser extension. Asks you first, or uses a sign-in grant. Prints the status, never a value, and follows the sign-in for `--wait` seconds (default 45). |
| `pst sign-in --id ID [--wait SECONDS] [--json]` | Follow a sign-in that's still going or waiting on you. |
| `pst accounts SITE [--json]` | The logins that can sign in to SITE: item IDs, user names and sign-in pages. No values. |

`pst sign-in` exits 0 when signed in (or already), 66 with no login for the site or several to choose from
(`--account`), 75 while it's still going or waiting for you to finish a step (a code, a passkey; `--wait` keeps
following while you do, and after five minutes it ends as `needs_you` with reason `timed_out`), 77 when refused or blocked, 64 when two browsers have the site
open (`--browser`), 69 when no browser with the extension answered, and 1 when the site rejected the sign-in. See
[Signing in to websites](agents.md#signing-in-to-websites).

## Grants

| Command | |
|---|---|
| `pst grant IDS [--folder DIR] [--for TIME] [--session] [--command CMD]... [--once]` | Let commands run from DIR (default: here), the folders inside it and that repository's worktrees read these items without asking. TIME is like `30m`, `2h`, `1d`, or `always` for a grant that lasts until revoked; default 1 hour, no maximum. IDS can include `project/*` and `project/environment/*`. Asks once. |
| `pst grants` | Grants in effect, with time left and any limits. A sign-in grant shows as "sign in to SITE as ID". |
| `pst revoke ID` or `all` | End a grant, or all of them. Doesn't ask. |

Narrow a grant further with any of:

- `--session`: it ends when the agent you run `pst grant` under quits (the nearest program that isn't a shell,
  such as `claude`), and covers only programs started under it.
- `--command CMD`: only `pst run` of that command. `--command "npm test"` covers `npm test -- --ci`, not
  `npm run dev`. Repeat it for several commands. Only Pistachio's own signed tool can use it, since the app reads the
  command from its command line.
- `--once`: it ends after one request.

The approval panel offers the same: **until claude quits** in the list, and **Only for …** for the command being run.

## Rotating

| Command | |
|---|---|
| `pst touched [--since 24h] [--by NAME] [--grant ID] [--json]` | Items Pistachio released in that time: to anything, to programs under NAME (such as `claude`), or under one grant. From the access log; never values. |
| `pst rotate IDS\|PATTERN... \| --touched [...] [--generate] [--open] [--push] [--dry-run]` | Replace items one by one: ends grants that cover them, shows where to make each new key (`--open` opens the page), asks for the new value (the old one stays in history), then lists the files the items were exported to in plain text, which still hold the old value, and pushes to every linked environment that uses them, shared items included, with `--push`. `--generate` makes each new token or password at random instead of asking, for secrets you issue yourself. `--dry-run` changes nothing and lists what each item reaches. |

After an agent session:

```bash
pst touched --since 4h --by claude
pst rotate --touched --since 4h --by claude --open --push
```

To see what a new value has to reach before you replace it:

```bash
pst rotate shop/production/STRIPE_SECRET_KEY --dry-run
```

It lists the environments that use the item and under which variable, the linked services and when each was last pushed,
the files it was exported to in plain text, the files that reference it (these need no change) and the grants that
release it. This comes from what Pistachio has recorded. It can't see copies made elsewhere, and other items holding the
same value are found by `pst duplicates`.

Pistachio can't make the new key for you: Stripe, GitHub, OpenAI and most services only issue keys in their
dashboards. It takes you to the page, saves what you paste, and puts it everywhere it's linked.

## Remote locations

| Command | |
|---|---|
| `pst remote list [PROJECT/ENV]` | Links, with when each was last pushed. |
| `pst remote link PROJECT/ENV SERVICE KEY=VALUE...` | Link an environment. SERVICE is `vercel`, `github`, `railway`, `fly` or `ssh`. Asks. |
| `pst remote unlink LINK` | Remove a link. Doesn't ask. |
| `pst remote status PROJECT/ENV` | Names missing on each side, and values changed since the last push. |
| `pst push PROJECT/ENV [--to LINK] [--only IDS] [--dry-run]` | Push values. Asks every time; production needs its own confirmation in the app. |
| `pst push PROJECT/ENV --remove [--to LINK] [--only NAMES] [--dry-run]` | Remove variables deleted or renamed here from its links ([details](remote.md#removing-what-youve-deleted-or-renamed)). Asks once per link. |
| `pst pull PROJECT/ENV [--from LINK] [--only NAMES] [--dry-run]` | Save variables a linked Railway service or Vercel project has and this environment doesn't ([details](remote.md#bringing-in-whats-already-there)). Asks once per link. |

See [Remote locations](remote.md) for the keys each service takes.

## The log

| Command | |
|---|---|
| `pistachio log [--limit 20]` | Recent access log entries: time, what, decision, items, who, folder and command. Never values. |
| `pistachio log --verify` | Checks the log's chain: exits 0 if every entry is as Pistachio wrote it, 1 with the first line that isn't. |

## Status

### `pst status`

Where values are kept, how you approve, how many items and grants, and the socket path.

## Environment variables

| Variable | |
|---|---|
| `PISTACHIO_NO_LAUNCH=1` | Don't start the app if it isn't running; fail with exit 69 instead. |
| `PISTACHIO_SOCKET=PATH` | Connect to a socket forwarded over SSH from the Mac running Pistachio (see [From another Mac over SSH](agents.md#from-another-mac-over-ssh)). |

Use the `PISTACHIO_` variables to configure the tool on this Mac.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Done |
| 64 | Wrong usage |
| 66 | No item with that ID |
| 69 | The Pistachio app can't be reached |
| 73 | A file couldn't be rewritten |
| 77 | Refused: not agent-safe, not approved, no grant |
| 127 | The command couldn't start |

`pst sign-in` adds 75 (still going, or waiting on you) and 1 (the site rejected the sign-in).

On 66 and 77, Pistachio prints the item IDs and what to do, including the `pst grant` command that would allow
the refused items.

## Choosing the broker

The direct download and experimental App Store build use the same terminal CLI. Commands execute in that CLI's
terminal context; the app supplies approved credentials and never launches those commands on the CLI's behalf.
The store integration currently requires a separately signed CLI; its final distribution and review are pending.

`PISTACHIO_BROKER=auto` (the default) checks every installed copy of the Pistachio app and ignores any whose
signature isn't the app's from the CLI's developer team: signed with the team's own certificate, or re-signed by Apple
for the App Store or TestFlight with the team's application identifier. It also ignores any copy in a Trash or on a read-only, removable or ejectable volume (a mounted disk image, a USB drive). Only a copy that passes is asked whether it's
an App Store build. With both an App Store or TestFlight copy and a direct download installed, the CLI uses the one
whose broker answers with the app's signature; if both or neither answer, it stops and says so. `direct` explicitly selects
the existing Application Support socket; `app-store` selects the dedicated `cli.sock` in Pistachio's App Group.
There is no fallback to another broker after a connection or authentication failure.

When the app isn't running, a signed `pst` starts it only if exactly one installed copy passes that check; with
several (a direct download beside a TestFlight build, a mounted disk image, an Xcode build) it starts none and asks
you to open the one you use. The browser helper follows the same rule.

`PISTACHIO_LOCAL_SOCKET=/absolute/path` overrides a **local** endpoint for development and diagnostics while retaining
its signature checks. It cannot be combined with `PISTACHIO_SOCKET`, which explicitly selects SSH forwarding.
Forwarding to the App Store endpoint is not yet supported: its listener admits only the same-team signed CLI,
not an SSH process. Existing forwarding to the direct broker remains available with `PISTACHIO_BROKER=direct`.

`pistachio log` reads the selected broker's log through this connection, including when the broker uses a sandbox
container or is forwarded over SSH. It requires an updated broker. `--limit` accepts 0 through 1000 entries.
