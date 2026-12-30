# Importing

`pst import` moves values from `.env` files into Pistachio. It prints IDs and counts, never values.

## One file

```bash
pst import .env.local --dry-run
pst import .env.local --rewrite
```

- **Project**: the repository's folder name (from a worktree, the main checkout's), lowercased, with anything other
  than letters, digits, `_`, `-` and `.` turned into `-`. Override with `--project NAME`.
- **Environment**, from the file name (override with `--env NAME`):

  | File | Environment |
  |---|---|
  | `.env`, `.env.local` | development |
  | `.env.development`, `.env.dev` (and `.local`) | development |
  | `.env.production`, `.env.prod` (and `.local`) | production |
  | `.env.staging`, `.env.stage` | staging |
  | `.env.preview` | preview |
  | `.env.test`, `.env.testing` | test |
  | `.env.qa` and other names | the name itself (`qa`) |

- `--shared` imports every key as a shared item named after the key, with no project.
- `--rewrite` replaces each imported value in the file with its `pistachio://` reference. Comments, order, blank lines,
  `export`, indentation and line endings on untouched lines are kept, as are file permissions. Replaced assignments
  lose their inline comments. A quoted multiline value is replaced in full.

Import also records the file's variables in its environment's record (see [Environments](cli.md#environments)):
each imported key, and lines that already hold a `pistachio://` reference. A record that doesn't exist yet starts with
the environment's items. The whole import asks for approval once. Quoted multiline values are supported; double quotes decode `\n`,
`\r`, `\t`, `\"` and `\\`, while single quotes keep escapes literally. Values are literal: no shell
interpolation or command substitution runs. Malformed syntax refuses the entire plan before values are saved.
If a file changes while approval is pending, its saved values remain in Pistachio, but rewriting stops so your
new edits are preserved; review and import the file again.

## What's left alone

- Empty values, and values that are already `pistachio://` references.
- `VERCEL_OIDC_TOKEN`, `VERCEL_*` and `TURBO_*`, which `vercel env pull` writes and which expire. `--no-default-skip`
  imports them; `--skip PATTERN,...` adds your own patterns.
- The names Railway sets itself (`RAILWAY_PROJECT_ID`, `RAILWAY_PRIVATE_DOMAIN`, `RAILWAY_GIT_…` and so on), also
  turned back on by `--no-default-skip`. Railway settings you make, such as `RAILWAY_RUN_UID`, are imported.
- Values that are Railway references, such as `${{Postgres.DATABASE_URL}}`: Railway fills them in when it deploys.
  `--kind KEY=...` or `--class KEY=...` imports one anyway.
- Items that already exist, unless you pass `--replace` (the old value is kept as a version).

## Classes

Each line is classed before anything is saved:

| Class | Examples | What import does |
|---|---|---|
| Secret | tokens, passwords, connection strings with credentials, key blocks | Saved masked |
| Setting | `PORT`, `NODE_ENV`, `LOG_LEVEL`, `RUST_LOG`, `CORS_ALLOWED_ORIGINS`, `*_ENABLED`, `*_PORT`, `true`/`false` values | Left in the file |
| Public | `NEXT_PUBLIC_*`, `VITE_*`, `PUBLIC_*`, `EXPO_PUBLIC_*`, `REACT_APP_*`, publishable and public keys, IDs and hosts, web addresses with no credentials | Saved as a plain value (not masked, not agent-safe unless you say so) |
| Reference | `pistachio://...` | Left alone |

A value that carries credentials (a key block, a URL with a user or password) is a secret whatever its name says,
and anything unclear is a secret. `--dry-run` prints a count per class and each setting it would leave. Change a line
with `--class KEY=secret|setting|public` (or `--kind KEY=...`, which also decides the class); in the app, each line's Action
(Save to Keychain or Keep in file) does the same: secrets start as Save to Keychain, settings and public values as Keep in file. Settings stay in the file, so `--rewrite` doesn't touch them.

### Remembered choices

When you change a line's class, Pistachio remembers it for that project and starts the project's later imports from it,
in any of its environments. The review marks those lines "as you chose before".

- **What counts:** `--class KEY=secret|setting|public`, and in the app, changing a line's Action. They're saved once the
  import goes through, not on a dry run. `--kind` and the agent-safe options apply to one import only, and win over an
  earlier choice.
- **What's saved:** the project, the variable's name and its class, never a value, in
  `~/Library/Application Support/Pistachio/import-choices.json` on this Mac. It doesn't sync.
- **Recognizable credentials stay secrets.** If you marked `API_KEY` as public and the next file holds a Stripe secret key
  there, it's imported as a secret. This covers key blocks, web addresses with credentials and known token prefixes;
  a password with no such mark follows your earlier choice, so check the review.
- **To change one,** choose again. To forget one, import with `--class KEY=auto`; to forget them all, delete the file.
- Shared items have no project, so nothing is remembered for them. A renamed project starts without choices.
- The App Store edition keeps its own file, inside its sandbox.

## Kinds, services and agent-safe

- **Kind** (for secrets; public values and settings are plain values) is guessed where it's obvious: a PEM block is a key file; names ending in `PASSWORD`, `_PASS` or `PASSWD`
  are passwords, and so are URL and DSN names whose value carries credentials. Everything else defaults to token.
  Set them with `--kind KIND` (all) or `--kind KEY=KIND` (one).
- **Service** is guessed from token prefixes (`sk_live_` is Stripe, `ghp_` is GitHub), hosts in connection strings
  (`neon.tech` is Neon) and key names (`STRIPE_`). Edit it later in the app or with `pst update`.
- **Agent-safe**: nothing is, unless you say so. `--agent-safe KEY,...` (or `all`) marks keys; `--agent-safe-pattern
  'NEXT_PUBLIC_*,VITE_*,PUBLIC_*,EXPO_PUBLIC_*'` imports matching names as agent-safe plain values, since they ship
  to browsers anyway.

## Many files at once

```bash
pst import --scan ~/Projects --share-identical --agent-safe-pattern 'NEXT_PUBLIC_*,VITE_*' --dry-run
pst import --scan ~/Projects --share-identical --agent-safe-pattern 'NEXT_PUBLIC_*,VITE_*' --rewrite
```

`--scan` finds every `.env` and `.env.*` under the folder, four levels deep, and skips examples and templates
(`.env.example`, `.sample`, `.template`), backups (`.bak`, `.old`, `.orig`, even with a date after them), and
`node_modules`, `.git`, build and other dependency folders. It doesn't follow symbolic links. Read the dry run first:
folders inside one repository that use the same environment show up as conflicts, and nothing conflicting is
imported; give those files their own `--project` in separate imports.

To choose the files yourself, list them (`pst import a/.env b/.env.local`) or put them in a file, one per line,
and pass `--batch envs.txt`.

- Each file goes into its own project and environment.
- The dry run shows, per file, where it goes and how many items, shared values, skips and conflicts; then the totals.
- One approval imports everything; `--rewrite` then updates each file for the values that were saved.
- `--share-identical`: a name with the same value in every file that has it (two files or more), such as
  `GEMINI_API_KEY`, becomes one shared item every file refers to. Rotating it is then one change. Names whose values
  differ stay per project.
- **Conflicts**: if two files give one ID different values (`.env` and `.env.local` in the same repository, say),
  neither is imported and both lines stay as they are. The dry run lists them.

## In the app

**File › Import .env File…** or drop a file on the window. The sheet does the same as a single-file import, with the
project and environment editable and an Action per variable (Save to Keychain or Keep in file). It previews the file as it will be
after import, with values masked except for settings and public values. Kinds and agent access take the defaults above and
are editable on the item afterwards.

## If something goes wrong

- A rewritten file holds only references. If you then delete those items, the values are in **Recently Deleted** for
  30 days: restore them there.
- An import that was interrupted can be run again: items that already exist are skipped, and only saved values are
  rewritten.
- To undo an import, delete the items (they go to Recently Deleted) and put the file back from your editor or version
  control. Pistachio doesn't keep a copy of the file.
