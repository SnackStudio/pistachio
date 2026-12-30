# Remote locations

Link an environment to the places that hold its values outside your Mac, then check and push from Pistachio instead
of pasting into each dashboard.

| Service | Target | Tool used |
|---|---|---|
| Vercel | a project's development, preview or production (optionally one preview Git branch) | `vercel` |
| GitHub Actions | a repository's secrets, or a GitHub environment's | `gh` |
| Railway | a service in an environment | `railway` |
| Fly | an app's secrets | `flyctl` |
| Cloudflare | a Worker's secrets | none: always its API, with a token item |
| Netlify | a project's production, Deploy Previews or branch deploys (optionally one branch) | none: always its API, with a token item |
| Render | a service's own variables | none: always its API, with a token item |
| GitLab | a gitlab.com project's CI/CD variables, for one environment or all | none: always its API, with a token item |
| SSH | a credential script on a Linux host, one credential per item (direct download only) | `ssh` |

Pistachio reaches each service one of two ways:

- **Its command-line tool**, signed in as you (the default in the direct download). Pistachio stores no service tokens.
  Install and sign in to the tools you use (`vercel login`, `gh auth login`, `railway login`, `flyctl auth login`).
- **Its API, with an access token you keep as an ordinary Pistachio item.** The link names that item. This is the only
  way in the Mac App Store version, whose sandbox can't run those tools, and you can choose it per link in the direct
  download. See [Pushing through an API](#pushing-through-an-api).

## Linking

```bash
pst remote link shop/vercel.preview vercel project=shop environment=preview
pst remote link shop/production github repo=me/shop environment=production
pst remote link shop/ci github repo=me/shop variables=yes
pst remote link shop/railway.production railway environment=production service=api dir=~/Projects/shop
pst remote link shop/production fly app=shop-api
pst remote link shop/production cloudflare worker=shop-api account=ACCOUNT_ID token=CLOUDFLARE_TOKEN
pst remote link shop/production netlify project=shop.netlify.app environment=production token=NETLIFY_TOKEN
pst remote link shop/production render service=srv-abc123 token=RENDER_API_KEY
pst remote link shop/production gitlab project=me/shop environment=production token=GITLAB_TOKEN
pst remote link distribution/production ssh host=titan script=/ai/projects/distribution-mcp/current/deploy/titan/add-credential.sh
```

| Key | Used by | Meaning |
|---|---|---|
| `project` | Vercel, Railway, Netlify, GitLab | Vercel project name or ID; Railway project ID; Netlify address (`shop.netlify.app`) or Project ID; GitLab path (`group/project`) or number |
| `environment` | Vercel, GitHub, Railway, Netlify, GitLab | Vercel: development, preview or production. GitHub: a GitHub environment (leave out for repository secrets). Railway: the environment. Netlify: production, deploy-preview or branch-deploy. GitLab: the environment that can use the variables (leave out for all) |
| `repo` | GitHub | `owner/repo` |
| `service` | Railway, Render | Railway: the service. Render: the service's ID (`srv-…`, or `crn-…` for a cron job) |
| `app` | Fly | The app |
| `worker` | Cloudflare | The Worker. A Wrangler environment is its own Worker, such as `shop-api-staging` |
| `account` | Cloudflare | The account's ID, shown in the dashboard under Workers |
| `branch` | Vercel preview, Netlify branch-deploy | One Git branch |
| `dir` | Vercel, Railway | A folder linked with `vercel link` or `railway link`, instead of `project`. Tools only |
| `token` | all but SSH; Cloudflare, Netlify, Render and GitLab need it | The item that holds the service's access token. Pushes and status then use the service's API |
| `team` | Vercel, with `token` | The team's slug, or its ID (`team_…`), when the project belongs to a team |
| `variables` | GitHub | `yes` sends plain values as Actions variables. See [GitHub variables](#github-variables) |
| `host` | SSH | The host as named in your SSH config (letters, digits, `.`, `_`, `-`) |
| `script` | SSH | The absolute path of the credential script on the host |

Linking asks for approval. A link covers the whole environment, including items added later. In the app: open an
item's **Edit › Remote Locations…** (or its Remote card) › **Add a Location…**. The sheet asks for the service's
details, says whether its command-line tool is installed (with a link to install it), and enables **Add Location** once
the details are complete. It never asks for a service token: it asks which item holds one (or, in the direct download,
lets you leave that blank and use the tool, signed in as you).

When a service needs different values from your laptop, give it its own environment (`shop/vercel.preview` beside
`shop/preview`) and link that.

## Checking

```bash
pst remote status shop/production
```

For each link: names missing there, names only there (leaving out any another environment linked to the same place
sends, and the names Railway sets itself), the ones of those pushed from here before, and items whose value changed since they were last pushed.
Status reads names only. (Railway's listing includes values; Pistachio keeps the names and discards the rest.) An SSH
credential script can't list what it holds, so its status comes from Pistachio's own record: items never pushed there,
and items changed since they were.

## Pushing

```bash
pst push shop/production --dry-run
pst push shop/production
pst push shop/production --to <link> --only shop/production/DATABASE_URL
```

- Every push asks, every time. No grant covers a push.
- Production targets (Vercel or Netlify production, a GitHub, Railway or GitLab environment named like production, a GitLab link for every environment, Fly apps and Cloudflare Workers unless
  their name says staging, preview or dev, every Render service, whose ID doesn't say what it's for, and every SSH credential script, which restarts the service reading it) need **I mean to change production** ticked in the panel before you can
  approve.
- Pushes run only in the app.
- Values go to each tool on standard input, never as command arguments:

  | Service | Command |
  |---|---|
  | Vercel | `vercel env add NAME --environment ENV --force --yes` (secret kinds are stored as Sensitive outside development) |
  | GitHub | `gh secret set NAME --repo OWNER/REPO [--env ENV]`, or `gh variable set …` for a [variable](#github-variables) |
  | Railway | `railway variable set NAME --stdin --skip-deploys` |
  | Fly | `flyctl secrets import --stage --app APP` (one line per value; multi-line values aren't supported) |
  | SSH | `ssh -T -o BatchMode=yes -- HOST sudo -n bash SCRIPT ADAPTER ACCOUNT --stdin` (see [SSH credential scripts](#ssh-credential-scripts)) |

- **Nothing is deployed.** Railway and Fly would deploy by default, so those flags turn it off (the API calls below
  do the same), Cloudflare gets a new version that isn't deployed, and Netlify and Render apply changes on your next deploy. New values take effect
  on the service's next deploy, which you start.
- **What's sent:** with an [environment record](cli.md#environments), its variables. Shared items go under the
  variable's name, and plain settings such as `PORT` go as non-secret values. Unconfirmed variables are listed but
  not sent until `pst env confirm`. Until `env migrate` has checked the environment, its own items the record doesn't
  name yet are sent too. Without a record, the environment's own items are sent, each named after the last part of
  its ID (`shop/production/DATABASE_URL` is pushed as `DATABASE_URL`). `remote status` compares the same list.
- **What isn't sent:** names the service sets itself (`VERCEL_ENV`, Netlify's `URL` and `SITE_ID`, `VERCEL_OIDC_TOKEN`, `RAILWAY_PROJECT_ID` and so on),
  which are reported so you can take them out of the environment; and a Railway reference such as
  `${{Postgres.DATABASE_URL}}` to anywhere but Railway.
- **Values read at build time** (`NEXT_PUBLIC_*`, `VITE_*` and similar) are copied into the site when it's built, so
  after pushing one, Pistachio reminds you to redeploy with a new build.
- Error messages from the tools are shortened, and any value in them is replaced with `<value>`.

### SSH credential scripts

For a service on a Linux host that reads its credentials from files, such as a systemd unit with `LoadCredential=`.
Pistachio runs the host's own script once per item, over your ssh connection, with your SSH keys; it stores no SSH
credentials and the service never talks to Pistachio.

- **Item names are credential names:** `ADAPTER.ACCOUNT`, split at the first dot.
  `distribution/production/bluesky.someone.bsky.social` is sent as adapter `bluesky`, account
  `someone.bsky.social`. Both parts start with a letter or digit and use letters, digits, `_` and `-` (the account
  also `.`). A name that doesn't fit stops the push before anything runs.
- **The script contract:** `sudo -n bash SCRIPT ADAPTER ACCOUNT --stdin`, the value on standard input followed by one
  newline (which the script strips), at most 64 KiB in all. It prints `stored ADAPTER.ACCOUNT` when it has stored
  the value; anything else counts as a failure even if it exits 0. Empty values aren't sent.
- **sudo can't ask for a password.** The push has no terminal, so the host needs a sudoers rule letting your account
  run that one script without a password; otherwise the push fails with sudo's message.
- **Nothing a link holds reaches the remote shell as code.** ssh joins everything after the host into one command
  line, so the host, script path and both name parts are limited to characters a shell reads literally, and a link
  synced from another Mac is checked again before each push.
- **Status is Pistachio's record** (see Checking), and unlinking doesn't remove anything from the host.

### Pushing through an API

```bash
pst set VERCEL_TOKEN --kind token   # a shared item holding a Vercel access token (the value is prompted for)
pst remote link shop/vercel.preview vercel project=shop environment=preview token=VERCEL_TOKEN
pst remote link shop/production fly app=shop-api token=FLY_TOKEN
```

A link with `token=ITEM` is pushed with direct HTTPS requests, not a tool. In the Mac App Store version every link must
have one, and GitHub links can't be pushed there: GitHub needs secrets in a sealed box, which that version leaves out
so it uses only the system's encryption.

- **The token** is read inside the app for the push (and for `remote status`) and goes only to that service's API host,
  as a bearer token. It is never returned, logged or put in a URL. The item must exist, and can't be inside the
  environment it pushes (it would be pushed too). Use a token limited to what you push, and replace it like any item.
- **The push approval names the token item**, beside the target (`Vercel shop · production (token: VERCEL_TOKEN)`).
  Production confirmation works as above. Linking a token item asks for approval and names it too.
- **Where it connects**, and nowhere else:

  | Service | Host | Request |
  |---|---|---|
  | Vercel | `api.vercel.com` | `POST /v10/projects/{project}/env?upsert=true` per variable, with the environment as `target` (and `gitBranch`); secret kinds are `sensitive` outside development. Status: `GET /v10/projects/{project}/env` |
  | GitHub | `api.github.com` | `GET …/secrets/public-key`, then `PUT …/secrets/{NAME}` per secret, sealed to the key with libsodium's sealed box (`crypto_box_seal`), for the repository (`/repos/{owner}/{repo}/actions`) or the GitHub environment (`/repos/{owner}/{repo}/environments/{env}`). Status: `GET …/secrets`. With `variables=yes`: `PATCH …/variables/{NAME}`, or `POST …/variables` when there's none, and `GET …/variables` |
  | Railway | `backboard.railway.com` | GraphQL: look up the project's environment and service IDs, then `variableUpsert` per variable with `skipDeploys: true`. Status: `variables`. Account or workspace tokens (not project tokens) |
  | Fly | `api.machines.dev` | `POST /v1/apps/{app}/secrets` with every value at once (staged: running Machines don't see them until your next deploy). Status: `GET /v1/apps/{app}/secrets` |
  | Cloudflare | `api.cloudflare.com` | `PATCH /client/v4/accounts/{account}/workers/workers/{worker}/versions/latest` with every value at once, as `secret_text`. Status: `GET` of the same |
  | Netlify | `api.netlify.com` | `GET /api/v1/sites/{project}` for the project and account IDs, `GET /api/v1/accounts/{account}/env?site_id={id}` for what's there, then per variable `PATCH …/env/{NAME}` with the one context's value, or `POST …/env` when there's none. Status: the two `GET`s |
  | Render | `api.render.com` | `PUT /v1/services/{service}/env-vars/{NAME}` per variable. Status: `GET /v1/services/{service}/env-vars`, 100 at a time |
  | GitLab | `gitlab.com` | `GET /api/v4/projects/{project}/variables` for the names that are there, then per variable `PUT …/variables/{NAME}?filter[environment_scope]={environment}`, or `POST …/variables` when there's none. Status: the `GET` |

- **What it needs from the link:** a Vercel project name or ID and a Railway project ID (a linked `dir` can't be read
  through an API), a GitHub `owner/repo`, a Fly app, a Cloudflare Worker and account ID, a Netlify address or Project ID, a Render service ID, a GitLab project path or number. Railway names its environment and service by name or ID; a name that
  matches two is refused.
- **Checks:** requests have a 30 second timeout, answers over 1 MB are refused, redirects aren't followed, and a push
  is reported as done only when the status and the body are what the service documents. The only retries are up to two
  more after a rate limit (429, waiting as the service says, at most 5 seconds) or a 502, 503 or 504. Errors say what
  went wrong in words and a status, never the service's message, a value or the token. Variable names must be letters,
  digits and underscores (GitHub also refuses `GITHUB_…`).
- **Link records:** `token` and `team` are optional fields added to the link; links made before them are unchanged and
  keep using the tool.

## Cloudflare Workers

```bash
pst set CLOUDFLARE_TOKEN --kind token   # an API token with the Workers Scripts: Edit permission
pst remote link shop/production cloudflare worker=shop-api account=ACCOUNT_ID token=CLOUDFLARE_TOKEN
pst push shop/production
```

- **A push adds one new version of the Worker and doesn't deploy it.** It takes effect with your next `wrangler deploy`,
  which keeps the secrets of the latest version, or with `wrangler versions deploy`.
- **The new version is made from the latest upload,** deployed or not. If that holds code you aren't ready to ship,
  `wrangler versions deploy` would ship it too.
- **Until you deploy, `wrangler secret put` refuses to run,** because it would deploy the waiting version.
- **Everything goes as a secret,** plain settings too. A `wrangler deploy` replaces a Worker's plain variables with the
  ones in its config, and keeps its secrets. Don't also list a pushed name under `vars` in the config: that variable
  would replace the secret.
- **Status compares secrets only,** in the latest version. Plain variables and other bindings aren't listed or touched.
- **The Worker has to exist** with at least one version, so deploy it once first. One value can be at most 5 KB.
- **Wrangler isn't used.** Its command for a waiting version's secrets reads them from a list that Cloudflare's API
  reference doesn't say includes them, so status couldn't rely on it.
- Pages projects aren't supported.
- A Mac running an earlier Pistachio doesn't show a Cloudflare link, and leaves it alone.

## Netlify

```bash
pst set NETLIFY_TOKEN --kind token   # a personal access token
pst remote link shop/production netlify project=shop.netlify.app environment=production token=NETLIFY_TOKEN
pst push shop/production
```

- **If your Netlify team uses single sign-on,** give the token access to that team when you create it.
- **A link covers one deploy context:** production, deploy-preview or branch-deploy (with `branch=`, one branch's own
  values). A push sets that context's value and leaves the variable's other contexts alone.
- **Local development (`dev`) isn't a target.** Netlify shows those values even for a secret variable. Use `pst run`.
- **Nothing is deployed.** Netlify applies a changed variable on your next build and deploy.
- **A secret that's new to Netlify is marked secret there** (its "Contains secret values" setting): nobody can read the value
  back, and Netlify can't undo the mark. Plain values aren't marked. **A variable that's already there keeps its own
  setting,** so mark older ones secret on Netlify yourself.
- **Only the project's own variables** are compared or changed, not ones your team shares with every project. Variables in
  `netlify.toml` override the ones pushed here.
- **One value for every context** counts as present in each. A push sets the link's context, as `netlify env:set
  --context` does. Removing one is refused, because it would go from every context.
- **What isn't sent:** names Netlify sets itself, such as `URL`, `BRANCH` and `SITE_ID`; names that start with `_`; and
  values over 5,000 characters.
- **The `netlify` tool isn't used.** It takes a value as a command argument, which other processes on your Mac can read.
- A Mac running an earlier Pistachio doesn't show a Netlify link, and leaves it alone.

## Render

```bash
pst set RENDER_API_KEY --kind token   # an API key with Read & write access to environment variables
pst remote link shop/production render service=srv-abc123 token=RENDER_API_KEY
pst push shop/production
```

- **The service ID** is in the address of the service's page in the Render dashboard. It starts with `srv-`, or `crn-` for a
  cron job. It doesn't say what the service is for, so every Render push counts as production.
- **Nothing is deployed.** Render saves the values, and the service uses them after its next deploy.
- **Only the service's own variables** are compared or changed. Environment groups aren't supported, because changing one
  deploys every linked service that has autodeploy on. A service's own value is used over a group's of the same name.
- **Render has no secret mark.** Anyone with access to the service's environment variables there can read the values.
- **Render allows about 30 changes a minute.** When it refuses one, Pistachio stops and lists what wasn't sent. Push those
  again a minute later with `--only`.
- **What isn't sent:** names Render sets itself, such as `RENDER_SERVICE_ID` and `IS_PULL_REQUEST`.
- A Mac running an earlier Pistachio doesn't show a Render link, and leaves it alone.

## GitLab

```bash
pst set GITLAB_TOKEN --kind token   # an access token with the api scope and the Maintainer role
pst remote link shop/production gitlab project=me/shop environment=production token=GITLAB_TOKEN
pst push shop/production
```

- **gitlab.com only.** Self-hosted GitLab isn't supported: Pistachio sends tokens only to hosts fixed in its code. A project
  access token reaches just the one project.
- **A link covers one environment,** or all of them when you leave `environment` out. GitLab can hold the same name once per
  environment; status, pushes and removal touch only the link's own. A link for all counts as production.
- **Secrets are masked in job logs.** New ones are also hidden in the project's settings. GitLab can only hide a variable when
  it's created, so one that's already there is masked but stays readable in the settings. To hide it, remove it and push again.
- **A secret GitLab can't mask isn't sent.** It has to be one line with no spaces and at least 8 characters, so a multi-line
  private key doesn't go. Everything else in the push does.
- **Plain values aren't masked,** so they can show in job logs. One whose variable is already masked stays masked.
- **A `$` in a value stays as it is:** pushes turn off GitLab's variable expansion.
- **Protected variables stay protected,** and file variables stay files. New ones are neither.
- **What isn't sent:** names GitLab sets for each job, such as `CI_JOB_TOKEN` and `CI_COMMIT_SHA`.
- The `glab` tool isn't used.
- A Mac running an earlier Pistachio doesn't show a GitLab link, and leaves it alone.

## GitHub variables

GitHub keeps secrets, which nobody can read back, apart from Actions variables, which show in the repository's settings.
Pistachio sends everything as a secret unless a link says otherwise:

```bash
pst remote link shop/ci github repo=me/shop variables=yes
```

In the app: **Plain values › Send as variables** when you add the location, or **Send Plain Values as Variables** in an
existing link's menu. Linking the same place again with `variables=yes` or `variables=no` changes the link and keeps its
history. Either way it asks first.

- **Only plain values go as variables:** items of kind `value`, and plain settings in the environment's record. Every
  other kind stays a secret, agent-safe or not.
- **Variables aren't hidden.** GitHub shows their values and doesn't mask them in workflow logs. Each push approval
  names the ones it sends this way.
- **Workflows have to change:** they read a variable as `${{ vars.NAME }}`, not `${{ secrets.NAME }}`.
- **Old copies stay.** A secret pushed before you switched is still there, and a workflow that still reads
  `secrets.NAME` gets its old value. `pst remote status` lists these, and `pst push PROJECT/ENV --remove --only NAME`
  (or **Remove…**) deletes one, after the new copy has been pushed. The same goes for a value whose kind you change: if
  a plain value becomes a secret kind, push it, then remove the variable.
- **After `variables=no`,** Pistachio stops checking variables, so remove any you don't want first.
- With an [access token](#pushing-through-an-api), a fine-grained one needs write access to **Variables** too.
- A Mac running an earlier Pistachio ignores this setting and pushes everything as secrets.

## Removing what you've deleted or renamed

A push only adds and updates. A variable you delete in Pistachio, or the old name after a rename, stays at the service
until you remove it:

```bash
pst push shop/production --remove --dry-run
pst push shop/production --remove
pst push shop/production --remove --to <link> --only OLD_KEY,OTHER_KEY
```

In the app: **Remote Locations… › Check Status**, then **Remove…** beside "Only there".

- **What's offered:** variables that are at the service, were pushed there from this environment, and are no longer in
  it. Anything else that's only there (set in the service's dashboard, say) is listed and kept unless you name it. So is
  the old name of a shared item, or of an item a record sends under another name, because Pistachio's push record
  doesn't hold the name it was sent as.
- **What's refused:** a variable still in the environment, or one that another environment linked to the same place
  sends. If any name is refused, nothing is removed.
- **It asks for itself,** once per link, naming every variable and the place. No grant covers it, a recent Touch ID
  doesn't stand for it, and production needs **I mean to remove from production** ticked. Like pushes, it runs only in
  the app. The service is asked again what it holds after you approve, and a change means a new question.
- **Pistachio can't undo it.** It has no copy of a value it didn't store. An item you deleted is in Recently Deleted
  for 30 days, and restoring and pushing it puts the variable back.
- **Vercel, GitHub, Fly, Cloudflare, Netlify, Render and GitLab don't deploy.** What's running keeps the variable until the next deploy. **Railway may
  redeploy the service at once:** its delete has no way to skip that, and the approval says so.

| Service | With its tool | With a token item |
|---|---|---|
| Vercel | `vercel env remove NAME --environment ENV --yes` | `DELETE /v9/projects/{project}/env/{id}`; a variable shared with another Vercel environment is refused, because deleting it would remove it from both |
| GitHub | `gh secret delete NAME --repo OWNER/REPO [--env ENV]` (`gh variable delete` for a variable) | `DELETE …/secrets/{NAME}` or `…/variables/{NAME}` |
| Railway | `railway variable delete NAME` | `variableDelete` |
| Fly | `flyctl secrets unset NAME --stage --app APP` | `DELETE /v1/apps/{app}/secrets/{NAME}` |
| Cloudflare | not available | the same `PATCH`, with every name set to `null` |
| Netlify | not available | `DELETE …/env/{NAME}/value/{id}`, the one context's value; a value shared by every context is refused |
| Render | not available | `DELETE /v1/services/{service}/env-vars/{NAME}` |
| GitLab | not available | `DELETE …/variables/{NAME}?filter[environment_scope]={environment}` |
| SSH | not available: a credential script can't list or remove | |

## Bringing in what's already there

A project set up in Railway's or Vercel's dashboard has values Pistachio doesn't. Link its environment, then bring them in:

```bash
pst pull shop/production --dry-run
pst pull shop/production
pst pull shop/production --from <link> --only API_KEY,DB_PASSWORD
```

In the app: **Remote Locations…**, then **Bring In…** in the link's menu, or beside "Only there" after **Check Status**.

- **Railway and Vercel, for now.** GitHub's secrets and Fly's can't be read back by anyone. For the rest, save an env file
  from the service and [import it](cli.md).
- **What's saved:** variables the environment doesn't have, as its own items. Passwords and connection strings, tokens
  and plain settings such as `PORT` are told apart the way an import does it, and nothing is made agent-safe. If the
  environment has a record, the new items join it.
- **What's never touched:** an item or variable you already have, even when the service's value differs, and anything at the service.
- **What's left at Railway,** each with its reason: references such as `${{Postgres.DATABASE_URL}}` or
  `${{shared.API_KEY}}`, which Railway fills in; the names it sets itself; and empty values. A variable sealed in Railway
  can't be read by anyone, so it isn't listed.
- **What's left at Vercel:** sensitive variables, which Vercel never gives back; ones it fills in itself; and empty values.
  Get a sensitive value from where it was made. The link's environment and branch decide what's there: a variable for one
  branch comes in only through a link to that branch.
- **It asks for itself,** once per link, naming every variable and the place. No grant covers it, a recent Touch ID
  doesn't stand for it, and production needs **I mean to bring in production values** ticked. It runs only in the app.
  The service is asked again after you approve, and a new variable there means a new question.
- **Values stay in the app.** They go from the service to the keychain; `pst pull` prints names and kinds.
- **It isn't a push,** so the new items show as never pushed until you push them.
- **How it reads Railway:** `railway api` with the tool, or `backboard.railway.com` with a token item: the `variables` query with
  `unrendered: true`. `railway variable list` isn't used, because it fills references in. An older Railway tool without
  `railway api` needs `railway upgrade`.
- **How it reads Vercel:** `vercel api` with the tool (version 51 or later), or `api.vercel.com` with a token item: the list
  of variables, then each value it could save by its ID, and only one Vercel says is decrypted. `vercel env ls --json`
  isn't used, because it gives encrypted text, nor `vercel env pull`, which writes values to a file. A linked folder needs
  `.vercel/project.json`; in a monorepo linked as a whole, link with `project=NAME`.

## After a push

After a push, Pistachio records when each item was pushed to each link. An item changed since then shows an orange badge
in the list and "Changed since last push" in its detail.

## Unlinking

```bash
pst remote unlink <link>
```

Values already at the service stay there; Pistachio stops tracking and pushing. To clear them too, remove them before
you unlink. Unlinking doesn't ask.
