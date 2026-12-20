# Concepts

## Items and IDs

An **item** is one value with a name and a few settings. Its **ID** says where it belongs:

| ID | Kind of item |
|---|---|
| `GEMINI_API_KEY` | **Shared**: one value, usable from any project |
| `shop/production/DATABASE_URL` | Belongs to the `production` environment of the `shop` project |

Each part uses letters, digits, `_`, `-` and `.`, up to 64 characters. The ID is the only place the project and
environment are stored, so grouping always matches what files refer to.

## References

Files and environment variables refer to items with `pistachio://` followed by the ID:

```
DATABASE_URL=pistachio://shop/production/DATABASE_URL
GEMINI_API_KEY=pistachio://GEMINI_API_KEY
REDIS_URL=redis://default:pistachio://shop/production/REDIS_PASSWORD@cache.example.com:6379
```

A reference can be the whole value or part of one. `pst run` fills them in when the command starts. A value of
the form `pistachio-file://ID` is different: the command gets the path of a temporary file holding the value (see
[key files](#key-files)).

`pistachio://ID` is the form Pistachio writes, and `pistachio-file://ID` the file form. `pist://ID` and `pist-file://ID`
are read too, as are `latchkey://ID` and `latchkey-file://ID` in older env files, so files never need rewriting.

## Projects, environments and services

- A **project** is usually a repository. Import names it after the repository's folder (a worktree counts as its
  main checkout).
- An **environment** is one set of values for a project: `development`, `preview`, `production`, or any name you
  like (`pr-123`, `eu-west`). development, preview, staging, production and test get their own colours and sort
  first.
- When a service needs different values from your laptop, give it its own environment: `shop/vercel.preview` beside
  `shop/preview`. The app shows `vercel.preview` as "Vercel · preview".
- A **service** is who issued a value: Neon, Stripe, GitHub. It's a label, not part of the ID, so changing it never
  breaks a reference. Import fills it in where it can tell.

## Environment records

An environment's **record** says which variables it has: each one points at an item, shared or the environment's
own, or holds a plain, non-secret setting such as `PORT=3000`. It syncs with your items, so `pst run --env` and
`pst export` give the same variables on every Mac, wherever the checkout is. The files an item was imported from
are kept as history, not used to decide what an environment has.

A **project link** remembers which Git remote a project's checkouts use, so a fresh clone on another Mac can find its
project (`pst project`) and write its env file (`pst export`). Finding a project grants nothing: values
still need agent-safe, a grant or your approval.

## Kinds

| Kind | For | Shown in command output |
|---|---|---|
| Token | API keys and access tokens | Hidden |
| Password | Passwords and connection strings | Hidden |
| Key file | SSH, GPG, `.p8`, `.pem` | Hidden |
| Plain value | Host names, regions, account IDs | Shown |

## Approvals

Reading an item asks you, unless it's agent-safe or covered by a grant. The approval panel shows:

- the items,
- the program asking and its parents (for example `zsh › claude`),
- the folder it's running in,
- the command it's about to start.

Choose **Deny**, or allow once, or tick **Allow from this folder** for a time or until the agent quits, then touch
the sensor: Touch ID listens inside the panel, from whatever app you're in. **Use Password…** opens the system sheet
for your Mac password or an Apple Watch. Requests you make in the Pistachio window use the same panel.

Requests from the same agent in the same folder that arrive while the panel is up join it as rows, and one touch
answers them all; each row can be denied on its own. A request nobody answers is denied after two minutes. **Allow
Once** authorizes one read request.
Approvals are not cached; repeated access needs an explicit grant or an item set to allow reads without approval.

Changes (saving, deleting, moving, importing) always ask, in the same panel.

## Agent-safe items

The app calls this **No Approval**; the CLI option and protocol field remain `--agent-safe` and `agentSafe`.
Any program in your Mac account can request these values without approval. Use it for values that aren't
really secret or that end up public anyway: a public API URL, a `NEXT_PUBLIC_*` key that ships in a browser bundle.
Everything else should ask.

## Grants

A **grant** lets commands run from one folder read some items without asking, until it ends:

- It covers the folder, the folders inside it, and that repository's git worktrees wherever they live. A worktree
  counts only when git's own back-link confirms it; a `.git` file or symlink pointing at another checkout doesn't.
- It names items, or a whole environment (`shop/development/*`) or project (`shop/*`), including items added later.
- It lasts as long as you choose: a time (30 minutes, 8 hours, 7 days, any length), until the agent quits, or until
  you revoke it, with no end date. Revocation stops future reads through that grant immediately; another grant or
  a No Approval setting may still permit access. Revocation cannot recall values a process already received.
- It's kept on this Mac only.

Make one from the approval panel (**Allow from this folder for…**), from **Grants** in the app, or with
`pst grant`. Grants are how you leave an agent working without being at your Mac.

## History

When a value changes, the old one is kept as a version, with when and by whom. Each item keeps its last 10
versions. Deleting an item keeps its value in **Recently Deleted** for 30 days. Showing an earlier value or restoring
one always asks; grants and agent-safe don't cover history.

## Remote locations

An environment can be linked to the places that hold its values outside your Mac: a Vercel project's environment,
a repository's GitHub Actions secrets, a Railway service, a Fly app, a Cloudflare Worker, a Netlify project, a Render service, a GitLab project's CI/CD variables. Pistachio can compare names with them and push
values to them. See [Remote locations](remote.md).

## Key files

Some tools want a file, not a value: App Store Connect `.p8` keys, a gcloud service-account JSON. `pst run --file
NAME=ID` (or `NAME=pistachio-file://ID` in an env file) writes the value to a temporary file only you can read, sets
`NAME` to its path, and deletes the file when the command exits.

## Where things live

| What | Where |
|---|---|
| Values, versions, links | iCloud Keychain (in Pistachio's own access group), synced to your Macs |
| Kind, agent-safe, service, expiry date, note, the files an item was imported from | With the item, synced |
| Grants | A keychain item only Pistachio can change ("Pistachio grants"), this Mac only |
| Activity log (never values) | `~/Library/Application Support/Pistachio/access.jsonl`, this Mac only |
| Classes you chose when importing (names, never values) | `~/Library/Application Support/Pistachio/import-choices.json`, this Mac only |
| The connection between the command-line tool and the app | `~/Library/Application Support/Pistachio/broker.sock` |

Pistachio's items don't appear in the Passwords app, and it can't read the Passwords app's entries; see
[Apple Passwords and passkeys](apple-passwords-and-passkeys.md).
