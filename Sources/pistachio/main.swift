import AppKit
import Darwin
import Foundation
import PistachioCore

let usage = """
Pistachio: run commands with secrets from the Mac app.

pst is the short command (pist works too); pistachio is the full name.

Items are shared (ID = NAME) or belong to a project's environment (ID = project/environment/NAME).
Files refer to them as pistachio://ID.

  pst run [--env-file FILE]... [--env PROJECT/ENV]... [--file NAME=ID]... [--no-masking] [--proxy [--proxy-models A,B] [--proxy-requests N]] -- COMMAND [ARGS...]
      Start COMMAND with every pistachio://ID in its environment replaced by the real value.
      --env loads an environment's items without any file (each as its NAME), plus the shared items that
      environment's files use. --file NAME=ID (or NAME=pistachio-file://ID in an env file) gives COMMAND the
      path of a temporary file holding the value, readable only by you and deleted when COMMAND exits.
      Secret values printed by COMMAND are concealed unless --no-masking is given.
      --proxy keeps OPENAI_API_KEY and ANTHROPIC_API_KEY out of COMMAND: it gets a placeholder and a local
      OPENAI_BASE_URL / ANTHROPIC_BASE_URL, and pistachio puts the real key on requests to the provider only, and
      only for requests made by COMMAND or what it starts. --proxy-models A,B refuses any request that doesn't name
      one of those models; --proxy-requests N stops after N requests.
      --aws-session (or --aws-role ARN) gives COMMAND short-lived AWS credentials from STS instead of the long-lived
      key; --aws-for sets how long they last (default 15m, at most 12h).
  pst check [--env-file FILE]... [--env PROJECT/ENV]... [--file NAME=ID]... [NAME=pistachio://ID]... [ID,...] [--json] [-- COMMAND...]
      What `pst run` with the same options would get without asking (agent-safe or granted), what would ask, and what's missing. Asks nothing and releases nothing. Give the COMMAND to
      count grants limited to it.
  pst shell-hook zsh|bash
      Print a hook for ~/.zshrc or ~/.bashrc: eval "$(pst shell-hook zsh)". Entering a folder whose .env or
      .env.local holds pistachio:// references sets those variables in the shell, asked for once as pst run asks;
      leaving it unsets them. Unlike pst run, what commands in that shell print isn't masked.
  pst mcp                    Serve Pistachio's tools to an agent over MCP (standard input and output).
  pst list [--project P] [--json]   IDs, kinds and whether agents may read them. Never values.
  pst get ID [--username|--url]  Print one value, or a login's user name or URL (not secret; no approval).
  pst set ID [--kind token|password|key|value|login|note] [--username NAME] [--url URL] [--generate [--length N]]
             [--agent-safe] [--note TEXT] [--service NAME] [--expires YYYY-MM-DD]
      Value is read from standard input, or prompted for when run in a terminal. --generate makes a random one
      instead and doesn't print it: a 24-character password, or with --kind token a 43-character token.
      A login keeps a user name and sign-in URL with its password (--username, --url; either one makes a new item a
      login), and Safari fills it only on that URL's site. A note is secret text over several lines.
  pst rm ID[,ID...]|PATTERN...
      Delete items with one approval. PATTERN is PROJECT/* or PROJECT/ENV/*.
  pst update ID[,ID...]|PATTERN... [--agent-safe yes|no] [--kind KIND] [--service NAME] [--note TEXT]
                                          [--username NAME] [--url URL] [--fill-sites HOST,HOST... | --fill-sites ""]
                                          [--expires YYYY-MM-DD | --expires ""]
      Change settings on many items with one approval. Values are untouched. --expires records the last day a value
      works; Review warns before it passes. Saving a new value clears the date.
  pst import FILE... [--batch LIST] [--scan DIR] [--project P] [--env E | --shared] [--share-identical]
                  [--rewrite] [--replace] [--dry-run] [--only KEY,...] [--kind KIND | --kind KEY=KIND]...
                  [--agent-safe KEY,...|all] [--agent-safe-pattern PATTERN,...] [--skip PATTERN,...]
                  [--no-default-skip] [--class KEY=secret|setting|public|auto]...
      Add every KEY=VALUE in a .env file with one approval. Prints IDs, never values.
      The project defaults to the repository's folder name and the environment to what the file
      name says (.env and .env.local: development; .env.production: production). --shared
      imports them as shared items named after their keys.
      --rewrite replaces each imported value in FILE with its pistachio://ID.
      Existing items are left alone unless --replace is given.
      --scan DIR finds every .env and .env.* under DIR (not examples or templates, not in node_modules, build or
      .git folders) so all your projects come in at once; try it with --dry-run first.
      Several files (or --batch LIST, one path per line) are reviewed and approved together, each in its own
      project and environment. --share-identical makes a name that holds the same value in every file that
      has it one shared item, so rotating it is one change. Two files giving one ID different values is a
      conflict: neither is imported and both lines stay as they are.
      Skipped by default: VERCEL_OIDC_TOKEN, VERCEL_* and TURBO_* (vercel env pull writes them; they expire),
      the RAILWAY_* names Railway sets, and values that are Railway references (${{Postgres.DATABASE_URL}});
      --no-default-skip imports those names too, --skip adds patterns. --agent-safe-pattern 'NEXT_PUBLIC_*,VITE_*'
      imports matching names as plain values agents may read (they ship to browsers anyway).
      Each line is classed as a secret (saved masked), a setting such as PORT or NODE_ENV (left in the file), a
      public value such as NEXT_PUBLIC_* (saved as a plain value) or an existing reference. --dry-run shows the
      class of every line; --class KEY=secret|setting|public changes one. Anything unclear is a secret.
      --class choices are remembered for the project on this Mac (names and classes, never values) and used by its
      later imports; --class KEY=auto forgets one.
  pst env [list] | env show PROJECT/ENV [--json] | env migrate [--dry-run]
  pst env set PROJECT/ENV NAME=pistachio://ID|NAME=VALUE... | env unset PROJECT/ENV NAME... | env confirm PROJECT/ENV [NAME...]
  pst env rm PROJECT/ENV     Forget an environment's record (its items stay).
      An environment's record: which variables it has, each an item (shared items too) or a plain setting such as
      PORT=3000. Records sync with your items, so `run --env` and `export` work the same on every Mac, wherever the
      checkout is. import, set and mv keep them up to date. `env migrate` makes or completes them from your items and
      the files they were imported from (when those are on this Mac); it only adds, and marks what it found through
      old file locations as unconfirmed until `env confirm`. Plain settings that may be secret are refused.
  pst export PROJECT/ENV [--out FILE [--merge [--yes] | --replace]] [--values [--clipboard]]
      Write the environment's env file from its record: pistachio:// references and plain settings, to standard
      output or FILE. An existing FILE is left alone (and the differences shown) unless --merge or --replace; a
      symbolic link is refused. --merge updates the variables Pistachio manages and appends missing ones, and keeps
      every other byte (comments, order, other variables, line endings): it lists the names it adds and updates, and
      asks to go ahead unless --yes. --replace rewrites the whole file.
      --values writes the values themselves, in plain text, readable only by you: it asks every time, naming the
      file, and the access log records it (without the values). Agents can't use --values.
      --values --clipboard copies them as an env block instead, for a dashboard that takes a pasted one: it asks
      every time, naming the environment; the copy stays on this Mac, is hidden from clipboard managers and clears
      after 60 seconds if nothing else is copied. The log records "copied to the clipboard", never the values.
  pst project [DIR] | project link [NAME] [DIR] [--remote R] | project unlink NAME [DIR] | project list
      Which project a checkout is, from its Git remotes: so a fresh clone on another Mac finds its environments.
      link remembers the checkout's origin (or --remote R) as project NAME (default: the folder's name); a remote
      belongs to one project. A match only names the project: it never releases values or widens a grant, and a
      match through a remote other than origin (as a fork has) is flagged.
  pst mv ID[,ID...] | --from-file FILE   --to PROJECT/ENV | --shared   [--file FILE]...
      Move items into a project's environment (or back to shared) with one approval, then point
      references at the new IDs in the files each item was imported from, in --file files, and
      in the --from-file file. --from-file moves the shared items that FILE refers to.
  pst duplicates [--json]   Items holding the same value, and what to do about each group: give production its
      own key, keep one item when one environment has several names for it, combine them into one shared item, or
      mark identifiers as plain values. Values are compared inside Pistachio and never shown; it asks
      every time, and agents can't ask.
  pst combine ID[,ID...] --into NAME|ID [--file FILE]...
      Make items holding one value into one shared item NAME (new, or already holding that value) with one approval,
      or into one item of the environment they're all in (ID), when one value has several names there.
      The others go to Recently Deleted; environments and the files each was imported from (and --file files) follow.
  pst scan [DIR] [--json]    Find env files under DIR (default: here; not examples, not in node_modules, build or
      .git folders) that still hold plain values: ones that equal a stored item, and ones that look secret (known
      token prefixes, passwords, private keys, long values under names like *_TOKEN). Prints FILE:LINE and the item or
      the reason, never a value, and exits 1 when anything is found. Values are compared inside Pistachio; it asks every
      time, and agents can't ask.
  pst scan --staged          The same for lines added to env files in the Git index (what a commit would add).
  pst scan --install-hook [--force]
      Write a Git pre-commit hook that runs `pst scan --staged` and refuses the commit on findings. An existing
      hook not written by this command is left alone unless --force. Skip it once with `git commit --no-verify`.
  pst history ID             Earlier values of an item: when and by whom they were replaced. Never values.
  pst restore ID [--version N]
      Put back version N (1 = most recent) of ID, or bring back a deleted item. The current value
      is kept as a version first. Asks for approval.
  pst deleted                Items deleted in the last 30 days, which restore can bring back.
  pst forget ID[,ID...]      Delete the earlier values of items for good. Asks for approval.
  pst remote list [PROJECT/ENV]
  pst remote link PROJECT/ENV vercel|github|railway|fly|cloudflare|netlify|render|gitlab KEY=VALUE...
      Link an environment to a place that holds its values. Keys: project, environment, repo, service, app,
      branch, dir (a folder linked with `vercel link` or `railway link`), token (the item that holds the service's
      access token: pushes then go straight to the service's API, as the App Store build always does), team (Vercel
      team, with a token), worker and account (Cloudflare, always with a token), variables (GitHub: yes sends plain
      values as variables, which workflows read as vars.NAME, instead of secrets; link the same place again to change it). For example:
        pst remote link shop/vercel.preview vercel project=shop environment=preview
        pst remote link shop/production github repo=me/shop environment=production
        pst remote link shop/railway.production railway environment=production service=api dir=~/Projects/shop
        pst remote link shop/production fly app=shop-api
        pst remote link shop/production cloudflare worker=shop-api account=ACCOUNT_ID token=CLOUDFLARE_TOKEN
        pst remote link shop/production netlify project=shop.netlify.app environment=production token=NETLIFY_TOKEN
        pst remote link shop/production render service=srv-abc123 token=RENDER_API_KEY
        pst remote link shop/production gitlab project=me/shop environment=production token=GITLAB_TOKEN
        pst remote link shop/vercel.preview vercel project=shop environment=preview token=VERCEL_TOKEN
  pst remote unlink LINK
  pst remote status PROJECT/ENV   Names missing on each side and values changed since the last push.
  pst push PROJECT/ENV [--to LINK] [--only ID,...] [--dry-run]
      Send the environment's values to its links with each service's own tool, signed in as you (or, for a link
      with a token item, through the service's API). Asks every time; production needs its own confirmation in the app. Nothing is deployed: Railway, Fly,
      Cloudflare, Netlify and Render changes wait for your next deploy.
  pst push PROJECT/ENV --remove [--to LINK] [--only NAME,...] [--dry-run]
      Remove variables you've deleted or renamed here from its links. Lists them first; each link asks on its own, and
      production needs its own confirmation in the app. --only names others that are only there. Railway may redeploy.
  pst pull PROJECT/ENV [--from LINK] [--only NAME,...] [--dry-run]
      Save the variables a linked Railway service or Vercel project has and this environment doesn't. Lists them first, never shows a
      value and never overwrites an item; each link asks on its own, and production needs its own confirmation in the
      app. References such as ${{Postgres.DATABASE_URL}} stay on Railway, and Vercel never gives back sensitive values.
      Nothing changes there.
  pst grant ID[,ID...] [--folder DIR] [--for 2h] [--session] [--command CMD]... [--once]
      Let commands run from DIR (default: here) and the folders inside it read these items
      without asking, until the time is up (30m, 2h, 1d; at most 7d). Asks for approval once.
      --session ends it when the agent you run this under quits, and covers only programs it starts.
      --command limits it to `pst run` of that command ("npm test" covers "npm test -- --ci").
      --once ends it after one use.
      PROJECT/* or PROJECT/ENV/* covers a whole project or environment, including items added later.
  pst log [--limit 20] | pst log --verify
      Recent entries of the access log (never values), or a check that no entry was changed, removed or
      added since Pistachio wrote it.
  pst touched [--since 24h] [--by NAME] [--grant ID] [--json]
      Items Pistachio released in that time (to anything, to programs under NAME such as claude, or under a grant),
      with how often and to whom, from the access log.
  pst rotate IDS|PATTERN... | --touched [--since 24h] [--by NAME] [--grant ID]  [--generate] [--open] [--push]
                                  [--dry-run]
      Replace items: ends grants that cover them, shows where to make each new key (--open opens it), asks for the
      new value (the old one stays in history), then pushes to linked environments with --push. --generate makes
      each new token or password at random instead of asking, for secrets you issue yourself. --dry-run changes nothing and lists what uses
      each item: environments, linked services, plain-text exports, files and grants.
  pst sign-in SITE|URL [--account ID] [--browser safari|chrome|firefox] [--no-submit] [--wait SECONDS] [--json]
      Sign in to a site in your browser with a login saved in Pistachio, through its browser extension. Asks you
      first (or uses a sign-in grant). Never prints a value. `pst sign-in --help` lists its exit codes.
  pst accounts SITE [--json] The logins that could sign in to SITE: IDs, user names and sign-in pages. No values.
  pst grants                 Grants that are in effect.
  pst revoke ID|all
  pst status

Items not marked agent-safe need your approval (Touch ID, Apple Watch or your Mac password).
Changes always do. Values are kept in iCloud Keychain, so they follow you to your other Macs.

Exit codes: 0 done; 64 wrong usage; 66 no item with that ID (ask the owner to add it); 69 the Pistachio app
can't be reached; 73 a file couldn't be rewritten; 77 refused: not agent-safe, not approved, no grant (ask
the owner to approve or grant, don't retry); 127 the command couldn't start.
"""

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data(("pistachio: " + message + "\n").utf8))
    exit(code)
}

/// Resolve once per connection, never falling back to a less trusted broker. Every installed copy of the app is checked:
/// a copy whose signature isn't the app's from this tool's team is ignored, and its settings are never read. When both
/// an App Store or TestFlight copy and a direct download pass, the one whose broker answers with the app's signature
/// is used; both or neither is an error. Whatever is chosen, the broker is authenticated again before anything is sent.
func clientEndpoint() throws -> BrokerEndpoint {
    let environment = ProcessInfo.processInfo.environment
    var store = false
    if (Setting.value("BROKER", in: environment) ?? "auto") == "auto", let team = CodeIdentity.ownTeam {
        var verified = Set<BrokerEndpoint.InstalledKind>()
        for url in BrokerEndpoint.usableCopies(NSWorkspace.shared.urlsForApplications(withBundleIdentifier: CodeIdentity.appIdentifier))
        where CodeIdentity.application(at: url, team: team) {
            let channel = Bundle(url: url)?.object(forInfoDictionaryKey: "LatchkeyDistributionChannel") as? String
            verified.insert(channel == "app-store" || channel == "app-store-sandbox-experiment" ? .store : .direct)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        store = try BrokerEndpoint.installedKind(verified: verified) { kind in
            guard let endpoint = try? BrokerEndpoint.select(environment: [:], team: team, installedAppIsStore: kind == .store,
                                                            home: home, directPath: Paths.directSocket),
                  let fd = try? UnixSocket.connect(endpoint.path) else { return false }
            defer { close(fd) }
            return CodeIdentity.peer(fd, is: CodeIdentity.appIdentifier, team: team)
        } == .store
    }
    return try BrokerEndpoint.select(environment: environment, team: CodeIdentity.ownTeam,
        installedAppIsStore: store, home: FileManager.default.homeDirectoryForCurrentUser, directPath: Paths.directSocket)
}

func appAnswers(within seconds: Double) -> Bool {
    guard let endpoint = try? clientEndpoint() else { return false }
    let deadline = Date().addingTimeInterval(seconds)
    repeat {
        if let fd = try? UnixSocket.connect(endpoint.path) { close(fd); return true }
        usleep(150_000)
    } while Date() < deadline
    return false
}

/// Starts Pistachio hidden and waits for it to answer. False if it isn't installed or doesn't answer.
/// Launching is the last resort: a launch request that lands while the app is already starting ends that
/// launch, so first give a starting copy a moment, and never launch while one is listed as running.
/// A signed tool starts only the one installed copy whose signature is the app's from its team; with several it
/// says so and starts none. An unsigned development tool starts the copy Launch Services picks.
func launchApp() -> Bool {
    if Setting.value("NO_LAUNCH") == "1" || Paths.forwardedSocket != nil { return false }
    let bundleID = CodeIdentity.appIdentifier
    if appAnswers(within: 1.5) { return true }
    if !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
        return appAnswers(within: 10)
    }
    let found: URL?
    if let team = CodeIdentity.ownTeam {
        let verified = BrokerEndpoint.usableCopies(NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID))
            .filter { CodeIdentity.application(at: $0, team: team) }
        do { found = try BrokerEndpoint.copyToStart(verified: verified) } catch {
            FileHandle.standardError.write(Data(("pistachio: " + error.localizedDescription + "\n").utf8))
            return false
        }
    } else {
        found = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }
    guard let url = found else { return false }
    FileHandle.standardError.write(Data("pistachio: starting the Pistachio app…\n".utf8))
    let config = NSWorkspace.OpenConfiguration()
    config.activates = false
    config.hides = true
    config.addsToRecentItems = false
    config.arguments = [BackgroundLaunch.argument]
    let done = DispatchSemaphore(value: 0)
    NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in done.signal() }
    _ = done.wait(timeout: .now() + 10)
    return appAnswers(within: 10)
}

/// Sends one request to the app, starting it if it isn't running. Returns the response as is, `ok` or not.
/// Commands `pst mcp` starts for an agent carry PISTACHIO_ORIGIN=mcp (and LATCHKEY_ORIGIN=mcp), so their requests
/// say so.
func call(_ request: Request) throws -> Response {
    var request = request
    if Setting.value("ORIGIN") == "mcp" { request.origin = "mcp" }
    if Paths.forwardedSocket != nil {
        request.remote = RemoteClaim(host: ProcessInfo.processInfo.hostName, cwd: currentDirectory(),
                                     command: Redact.arguments(Array(CommandLine.arguments.dropFirst())).joined(separator: " "))
    }
    var launched = false
    var retries = 0
    while true {
        do {
            return try BrokerClient.send(request, endpoint: clientEndpoint())
        } catch let e as SocketError {
            if case .sys(let what, _) = e, what == "connect", !launched, launchApp() {
                launched = true
                continue
            }
            // A copy that is just starting or just quitting can drop the connection; give it a moment.
            if case .closed = e, retries < 3 {
                retries += 1
                usleep(500_000)
                continue
            }
            throw RunError.unreachable(Paths.forwardedSocket.map { "cannot reach Pistachio through \($0) (\(e)). Is the SSH connection forwarding it?" }
                                       ?? "cannot reach the Pistachio app (\(e)). Open Pistachio and try again.")
        } catch let error as BrokerEndpoint.ConfigurationError {
            throw RunError.unreachable(error.localizedDescription)
        } catch {
            throw RunError.failed("\(error)")
        }
    }
}

/// `call`, exiting on any failure.
func send(_ request: Request) -> Response {
    do {
        let r = try call(request)
        if !r.ok { fail(r.error ?? "the app refused the request") }
        return r
    } catch {
        failRun(error)
    }
}

/// Exits with the code and message for a RunError.
func failRun(_ error: Error) -> Never {
    switch error as? RunError {
    case .usage(let m): fail(m, code: 64)
    case .unreadable(let m): fail(m, code: 66)
    case .missing(let ids): failMissing(ids)
    case .refused(let ids): failRefused(ids)
    case .unreachable(let m): fail(m, code: 69)
    case .failed(let m): fail(m)
    case nil: fail("\(error)")
    }
}

func currentDirectory() -> String { FileManager.default.currentDirectoryPath }

/// Exit 66 with the missing IDs and what to do, worded for agents as much as people.
func failMissing(_ ids: [String]) -> Never {
    fail("no item named: \(ids.joined(separator: ", "))\n  Ask the owner to add it in Pistachio (pst set ID) or check the name. Don't retry.", code: 66)
}

/// Exit 77 with the refused IDs and what to do.
func failRefused(_ ids: [String]) -> Never {
    let folder = Broker.shellWord(currentDirectory())
    fail("refused: \(ids.joined(separator: ", ")) (not agent-safe, not approved, no grant)\n  Ask the owner to approve it in Pistachio, or to grant it: pst grant \(ids.joined(separator: ",")) --folder \(folder) --for 2h. Don't retry.", code: 77)
}

func readValue(prompt: String) -> String {
    if isatty(STDIN_FILENO) == 1 {
        guard let p = getpass(prompt) else { fail("no value given") }
        return String(cString: p)
    }
    let data = FileHandle.standardInput.readDataToEndOfFile()
    var text = String(decoding: data, as: UTF8.self)
    if text.hasSuffix("\n") { text.removeLast() }
    return text
}

// MARK: - run

nonisolated(unsafe) var childPID: pid_t = 0

func runCommand(_ input: [String]) -> Never {
    var envFiles: [String] = []
    var scopes: [String] = []
    var fileArgs: [(name: String, id: String)] = []
    var masking = true
    var proxy = false
    var proxyModels: Set<String>?
    var proxyRequests: Int?
    var aws: (role: String?, duration: TimeInterval)?
    var rest = input
    var cmd: [String] = []
    while !rest.isEmpty {
        let a = rest.removeFirst()
        if a == "--" { cmd = rest; break }
        switch a {
        case "--env-file":
            guard !rest.isEmpty else { fail("--env-file takes a path", code: 64) }
            envFiles.append(rest.removeFirst())
        case "--env":
            guard !rest.isEmpty, RemoteLink.isValidScope(rest[0]) else { fail("--env takes PROJECT/ENV, such as shop/development", code: 64) }
            scopes.append(rest.removeFirst())
        case "--file":
            guard !rest.isEmpty, let eq = rest[0].firstIndex(of: "="), Wire.isValidName(String(rest[0][rest[0].index(after: eq)...])) else {
                fail("--file takes NAME=ID, such as GOOGLE_APPLICATION_CREDENTIALS=gcp/production/SERVICE_ACCOUNT", code: 64)
            }
            let a = rest.removeFirst(), i = a.firstIndex(of: "=")!
            fileArgs.append((String(a[..<i]), String(a[a.index(after: i)...])))
        case "--no-masking": masking = false
        case "--proxy": proxy = true
        case "--proxy-models":
            let names = rest.isEmpty ? [] : rest.removeFirst().split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard !names.isEmpty, !names.contains("") else { fail("--proxy-models takes model names separated by commas, such as gpt-4o,gpt-4o-mini", code: 64) }
            proxyModels = Set(names)
        case "--proxy-requests":
            guard !rest.isEmpty, let n = Int(rest.removeFirst()), n > 0 else { fail("--proxy-requests takes a number of requests, such as 50", code: 64) }
            proxyRequests = n
        case "--aws-session": aws = (aws?.role, aws?.duration ?? AWSSTS.shortest)
        case "--aws-role":
            guard !rest.isEmpty, rest[0].hasPrefix("arn:") else { fail("--aws-role takes a role ARN, such as arn:aws:iam::123456789012:role/dev", code: 64) }
            aws = (rest.removeFirst(), aws?.duration ?? AWSSTS.shortest)
        case "--aws-for":
            guard !rest.isEmpty, let d = GrantStore.parseDuration(rest.removeFirst()) else { fail("--aws-for takes a time such as 15m or 1h", code: 64) }
            aws = (aws?.role, d)
        default:
            if a.hasPrefix("--env-file=") { envFiles.append(String(a.dropFirst(11))) }
            else if a.hasPrefix("-") { fail("unknown option \(a)", code: 64) }
            else { cmd = [a] + rest; rest = [] }
        }
    }
    guard !cmd.isEmpty else { fail("usage: pst run [--env-file FILE] [--env PROJECT/ENV] [--file NAME=ID] -- COMMAND [ARGS...]", code: 64) }

    if !proxy && (proxyModels != nil || proxyRequests != nil) { fail("--proxy-models and --proxy-requests need --proxy", code: 64) }
    do { _ = try clientEndpoint() } catch { fail(error.localizedDescription, code: 69) }
    let spec = RunSpec(envFiles: envFiles, scopes: scopes, fileArgs: fileArgs, cwd: currentDirectory(), aws: aws)
    let prepared: PreparedRun
    do {
        let planned = try plannedEnvironment(spec, base: ProcessInfo.processInfo.environment, call: call)
        prepared = try prepareRun(spec, env: planned, masking: masking, proxy: proxy, call: call)
    } catch { failRun(error) }
    var env = prepared.environment
    let secretValues = prepared.secretValues, tempDir = prepared.tempDir
    var proxies: [KeyProxy] = []
    let limits = ProxyLimits(models: proxyModels, requests: proxyRequests)
    for route in prepared.proxies {
        do {
            let p = try KeyProxy(route: route, limits: limits)
            let port = try p.start()
            env[route.provider.baseVariable] = "http://127.0.0.1:\(port)\(route.provider.basePath)"
            proxies.append(p)
        } catch {
            prepared.cleanUp()
            proxies.forEach { $0.stop() }
            fail("couldn't start the key proxy for \(route.provider.name): \(error)")
        }
    }
    if limits.isLimited { FileHandle.standardError.write(Data("pistachio: proxy limits enforced: \(limits.summary)\n".utf8)) }

    // Become the command when there's nothing to mask and nothing to clean up afterwards. Either way the command is
    // its own responsible process (CommandSpawn).
    if secretValues.isEmpty && tempDir == nil && proxies.isEmpty {
        if case .failure(let error) = CommandSpawn.start(cmd, environment: env, replacing: true) {
            fail("cannot start \(cmd[0]): \(String(cString: strerror(error.code.rawValue)))", code: 127)
        }
        fail("cannot start \(cmd[0])", code: 127)
    }

    let outPipe = Pipe(), errPipe = Pipe()

    let lock = NSLock()
    let group = DispatchGroup()
    func pump(_ pipe: Pipe, to target: FileHandle) {
        pumpMasked(pipe, secrets: secretValues, group: group) { out in lock.lock(); target.write(out); lock.unlock() }
    }

    signal(SIGTERM) { _ in if childPID > 0 { kill(childPID, SIGTERM) } }
    signal(SIGHUP) { _ in if childPID > 0 { kill(childPID, SIGHUP) } }
    signal(SIGINT) { _ in }   // the terminal already sent it to the child; wait for the child to finish

    switch CommandSpawn.start(cmd, environment: env, replacing: false, output: outPipe, errors: errPipe) {
    case .success(let pid): childPID = pid
    case .failure(let error):
        prepared.cleanUp()
        proxies.forEach { $0.stop() }
        fail("cannot start \(cmd[0]): \(String(cString: strerror(error.code.rawValue)))", code: 127)
    }
    if let began = PeerInfo.started(childPID) { proxies.forEach { $0.bind(to: ProcessStamp(pid: childPID, started: began)) } }
    pump(outPipe, to: FileHandle.standardOutput)
    pump(errPipe, to: FileHandle.standardError)
    let code = CommandSpawn.wait(childPID)
    proxies.forEach { $0.stop() }
    group.wait()
    prepared.cleanUp()
    exit(code)
}

// MARK: - check

func checkCommand(_ input: [String]) -> Never {
    var spec = RunSpec(cwd: currentDirectory())
    var ids: [String] = []
    var json = false
    var intended: [String]?
    var rest = input
    while !rest.isEmpty {
        let a = rest.removeFirst()
        if a == "--" { intended = rest; break }
        switch a {
        case "--env-file":
            guard !rest.isEmpty else { fail("--env-file takes a path", code: 64) }
            spec.envFiles.append(rest.removeFirst())
        case "--env":
            guard !rest.isEmpty, RemoteLink.isValidScope(rest[0]) else { fail("--env takes PROJECT/ENV, such as shop/development", code: 64) }
            spec.scopes.append(rest.removeFirst())
        case "--file":
            guard !rest.isEmpty, let eq = rest[0].firstIndex(of: "="), Wire.isValidName(String(rest[0][rest[0].index(after: eq)...])) else {
                fail("--file takes NAME=ID", code: 64)
            }
            let f = rest.removeFirst(), i = f.firstIndex(of: "=")!
            spec.fileArgs.append((String(f[..<i]), String(f[f.index(after: i)...])))
        case "--json": json = true
        default:
            if a.hasPrefix("-") { fail("unknown option \(a)", code: 64) }
            do { ids += try checkedIDs(a) } catch { failRun(error) }
        }
    }
    let names: [String]
    do {
        let planned = try plannedEnvironment(spec, base: ProcessInfo.processInfo.environment, call: call)
        names = Array(Set(referencedIDs(planned) + ids)).sorted()
    } catch { failRun(error) }
    guard !names.isEmpty else { fail("nothing to check: give IDs, NAME=pistachio://ID, --env-file, --env or --file", code: 64) }
    let r = send(Request(op: "check", names: names, intended: intended))
    if json {
        let report = CheckReport(r)
        let enc = Wire.encoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try! enc.encode(report), as: UTF8.self))
    } else {
        let byID = Dictionary((r.grants ?? []).flatMap { g in (r.granted ?? []).filter { g.covers($0, cwd: spec.cwd) }.map { ($0, g) } },
                              uniquingKeysWith: { a, _ in a })
        func show(_ label: String, _ list: [String]?, _ detail: (String) -> String = { _ in "" }) {
            for id in list ?? [] { print("\(label.padding(toLength: 18, withPad: " ", startingAt: 0))\(id)\(detail(id))") }
        }
        show("agent-safe", r.agentSafe)
        show("granted", r.granted) { id in byID[id].map { "  (grant \($0.id), \($0.whenItEnds()))" } ?? "" }
        show("asks", r.needsApproval)
        show("missing", r.missing)
    }
    exit((r.missing ?? []).isEmpty ? 0 : 66)
}

/// What `pst check --json` prints and the MCP check tool returns.
struct CheckReport: Encodable {
    var agentSafe: [String]
    var granted: [String]
    var remembered: [String]
    var needsApproval: [String]
    var missing: [String]
    var grants: [Grant]

    init(_ r: Response) {
        agentSafe = r.agentSafe ?? []
        granted = r.granted ?? []
        remembered = r.remembered ?? []
        needsApproval = r.needsApproval ?? []
        missing = r.missing ?? []
        grants = r.grants ?? []
    }

    /// True when `pst run` would start without asking.
    var runsWithoutAsking: Bool { needsApproval.isEmpty && missing.isEmpty }
}

// MARK: - import

func importCommand(_ input: [String]) -> Never {
    var files: [String] = []
    var shareIdentical = false
    var skip = EnvImport.defaultSkip
    var agentSafePatterns: [String] = []
    var rewrite = false, replace = false, dryRun = false
    var only: Set<String>?
    var defaultKind = ItemKind.token
    var kinds: [String: ItemKind] = [:]
    var classes: [String: ImportClass] = [:]
    var forget: Set<String> = []
    var agentSafe: Set<String> = []
    var allAgentSafe = false
    var project: String?, environment: String?, shared = false
    var rest = input
    func names(_ s: String) -> Set<String> { Set(s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }) }
    while !rest.isEmpty {
        let a = rest.removeFirst()
        switch a {
        case "--project":
            guard !rest.isEmpty, ItemID.isValidPart(rest[0]) else { fail("--project takes a name (letters, digits, _ - .)", code: 64) }
            project = rest.removeFirst()
        case "--env":
            guard !rest.isEmpty, ItemID.isValidPart(rest[0]) else { fail("--env takes a name such as development or production", code: 64) }
            environment = rest.removeFirst()
        case "--shared": shared = true
        case "--share-identical": shareIdentical = true
        case "--no-default-skip": skip.removeAll { EnvImport.defaultSkip.contains($0) }
        case "--skip":
            guard !rest.isEmpty else { fail("--skip takes patterns such as SENTRY_AUTH_TOKEN,TEMP_*", code: 64) }
            skip += names(rest.removeFirst()).sorted()
        case "--agent-safe-pattern":
            guard !rest.isEmpty else { fail("--agent-safe-pattern takes patterns such as NEXT_PUBLIC_*,VITE_*", code: 64) }
            agentSafePatterns += names(rest.removeFirst()).sorted()
        case "--batch":
            guard !rest.isEmpty else { fail("--batch takes a file listing one path per line", code: 64) }
            let list = rest.removeFirst()
            guard let text = try? String(contentsOfFile: (list as NSString).expandingTildeInPath, encoding: .utf8) else {
                fail("cannot read \(list)", code: 66)
            }
            files += text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        case "--scan":
            guard !rest.isEmpty else { fail("--scan takes a folder, such as ~/Projects", code: 64) }
            let root = URL(fileURLWithPath: (rest.removeFirst() as NSString).expandingTildeInPath)
            let found = EnvScan.files(under: root)
            if found.isEmpty { fail("no env files under \(Broker.tilde(root.path))", code: 66) }
            FileHandle.standardError.write(Data("pistachio: found \(found.count) env file\(found.count == 1 ? "" : "s") under \(Broker.tilde(root.path))\n".utf8))
            files += found
        case "--rewrite": rewrite = true
        case "--replace": replace = true
        case "--dry-run": dryRun = true
        case "--only":
            guard !rest.isEmpty else { fail("--only takes NAME,NAME", code: 64) }
            only = names(rest.removeFirst())
        case "--agent-safe":
            guard !rest.isEmpty else { fail("--agent-safe takes NAME,NAME or all", code: 64) }
            let v = rest.removeFirst()
            if v == "all" { allAgentSafe = true } else { agentSafe.formUnion(names(v)) }
        case "--class":
            let usage = "--class takes NAME=secret, NAME=setting, NAME=public or NAME=auto"
            guard !rest.isEmpty, let eq = rest[0].firstIndex(of: "=") else { fail(usage, code: 64) }
            let v = rest.removeFirst()
            let name = String(v[..<eq]), choice = String(v[v.index(after: eq)...])
            if choice == "auto" {
                forget.insert(name)
                classes[name] = nil
            } else {
                guard let c = ImportClass(rawValue: choice), ImportClass.choices.contains(c) else { fail(usage, code: 64) }
                forget.remove(name)
                classes[name] = c
            }
        case "--kind":
            guard !rest.isEmpty else { fail("--kind takes KIND or NAME=KIND", code: 64) }
            let v = rest.removeFirst()
            if let eq = v.firstIndex(of: "=") {
                guard let k = ItemKind(rawValue: String(v[v.index(after: eq)...])) else {
                    fail("--kind takes token, password, key, value, login or note", code: 64)
                }
                kinds[String(v[..<eq])] = k
            } else {
                guard let k = ItemKind(rawValue: v) else { fail("--kind takes token, password, key, value, login or note", code: 64) }
                defaultKind = k
            }
        default:
            if a.hasPrefix("-") { fail("unknown option \(a)   (see pst help)", code: 64) }
            files.append(a)
        }
    }
    guard !files.isEmpty else { fail("usage: pst import FILE... [options]   (see pst help)", code: 64) }
    if shared && (project != nil || environment != nil) { fail("--shared can't be combined with --project or --env", code: 64) }
    if files.count > 1 {
        batchImport(files, project: project, environment: environment, shared: shared, shareIdentical: shareIdentical,
                    defaultKind: defaultKind, kinds: kinds, agentSafe: agentSafe, allAgentSafe: allAgentSafe, skip: skip,
                    agentSafePatterns: agentSafePatterns, classes: classes, forget: forget, only: only, rewrite: rewrite, replace: replace, dryRun: dryRun)
    }
    let file = files[0]
    let url = URL(fileURLWithPath: file).standardizedFileURL
    let text: String
    do { text = try String(contentsOf: url, encoding: .utf8) }
    catch { fail("cannot read \(file): \(error.localizedDescription)", code: 66) }

    let linked = send(Request(op: "projects")).projects ?? []
    let placeProject = shared ? "" : (project ?? linkedProject(for: url, linked) ?? EnvImport.project(forFile: url))
    let placeEnv = shared ? "" : (environment ?? EnvImport.environment(forFile: url.lastPathComponent))
    let plan: EnvImport.Plan
    do { plan = try EnvImport.plan(text, source: url.lastPathComponent, location: url.path, project: placeProject,
                              environment: placeEnv, only: only, defaultKind: defaultKind,
                              kinds: kinds, agentSafe: agentSafe, allAgentSafe: allAgentSafe,
                              skip: skip, agentSafePatterns: agentSafePatterns, classes: classes,
                              remembered: earlierChoices(placeProject, forget)) }
    catch { fail("cannot import \(url.lastPathComponent): \(error.localizedDescription)", code: 66) }
    let items = Dictionary(uniqueKeysWithValues: plan.items.map { ($0.name, $0) })
    let ignored = plan.ignored
    if let only {
        let unknown = only.subtracting(plan.references.keys).subtracting(ignored.keys)
        if !unknown.isEmpty { fail("not in \(file): \(unknown.sorted().joined(separator: ", "))", code: 66) }
    }
    for key in Set(kinds.keys).union(agentSafe).union(classes.keys).union(forget) where plan.references[key] == nil && ignored[key] == nil {
        fail("\(key) is named in an option but is not in \(file)", code: 64)
    }
    print(placeProject.isEmpty ? "into shared items" : "into project \(placeProject), environment \(placeEnv)")
    for (key, why) in ignored.sorted(by: { $0.key < $1.key }) { print("ignore   \(key)  (\(why))") }
    let record = EnvironmentRecords.fromFile(text, references: plan.references,
                                             scope: placeProject.isEmpty ? fileScope(url, linked) : "\(placeProject)/\(placeEnv)")
    guard !items.isEmpty || (record != nil && !dryRun) else {
        print("Nothing to import.")
        if !dryRun { saveChoices(classes, forget, in: [(placeProject, Set(plan.classes.keys))]) }
        exit(0)
    }

    let recalled = Set(plan.remembered.compactMap { plan.references[$0] })
    func describe(_ i: ImportItem) -> String {
        "\(i.name)  \(i.kind == .value ? "public" : "secret"), \(i.kind!.rawValue)\(i.agentSafe == true ? ", agent-safe" : "")\(recalled.contains(i.name) ? ", as you chose before" : "")"
    }

    if dryRun {
        let existing = Set((send(Request(op: "list")).secrets ?? []).map(\.name))
        print(classSummary(Array(plan.classes.values)))
        for i in items.values.sorted(by: { $0.name < $1.name }) {
            let action = !existing.contains(i.name) ? "add     " : (replace ? "replace " : "skip    ")
            print("\(action) \(describe(i))\(action == "skip    " ? "  (exists; --replace to overwrite)" : "")")
        }
        for i in plan.settings { print("leave    \(i.name)  setting, left in the file  (--class \(ItemID(i.name)?.name ?? i.name)=public saves it)") }
        if rewrite { print("(would rewrite \(file) for the items added or replaced)") }
        exit(0)
    }

    let r = send(Request(op: "import",
                         items: items.values.sorted { $0.name < $1.name }, replace: replace, source: url.path,
                         environments: record.map { [$0] }))
    saveChoices(classes, forget, in: [(placeProject, Set(plan.classes.keys))])
    if let record { print("recorded \(record.scope): \(record.variables.keys.sorted().joined(separator: ", "))") }
    for n in r.added ?? [] { print("added    \(describe(items[n]!))") }
    for n in r.replaced ?? [] { print("replaced \(describe(items[n]!))") }
    for n in r.skipped ?? [] { print("skipped  \(n)  (exists; --replace to overwrite)") }

    let saved = Set((r.added ?? []) + (r.replaced ?? []))
    if rewrite && !saved.isEmpty {
        do {
            try EnvFile.rewriteFile(at: url, original: text, toReferences: plan.references.filter { saved.contains($0.value) })
            print("rewrote \(file): \(saved.count) value\(saved.count == 1 ? "" : "s") now references")
            print("next: pst run --env-file \(file) -- <your command>")
        } catch {
            fail("items were saved, but \(file) could not be rewritten: \(error.localizedDescription)", code: 73)
        }
    } else if !saved.isEmpty {
        print("next: replace the values in \(file) with pistachio:// references (pst import \(file) --rewrite does it), then:")
        print("  pst run --env-file \(file) -- <your command>")
    }
    exit(0)
}

/// The project's earlier choices, without the ones to forget. Unreadable ones only cost the reminder, so the import goes
/// on with the automatic classes.
func earlierChoices(_ project: String, _ forget: Set<String>) -> ImportChoices.Classes {
    do { return try ImportChoices().classes(project: project).filter { !forget.contains($0.key) } }
    catch { warnChoices("\(error.localizedDescription); using the automatic classes"); return [:] }
}

/// Remembers this import's --class choices in each project for the names its file has, and forgets the =auto ones.
func saveChoices(_ classes: ImportChoices.Classes, _ forget: Set<String>, in files: [(project: String, names: Set<String>)]) {
    let projects = Dictionary(files.filter { !$0.project.isEmpty }.map { ($0.project, $0.names) }, uniquingKeysWith: { $0.union($1) })
    var remembered = Set<String>()
    for (project, names) in projects {
        var changes: [String: ImportClass?] = [:]
        for name in names {
            if let c = classes[name] { changes.updateValue(c, forKey: name); remembered.insert(name) }
            else if forget.contains(name) { changes.updateValue(nil, forKey: name) }
        }
        do { try ImportChoices().save(changes, project: project) }
        catch { warnChoices("couldn't remember your --class choices: \(error.localizedDescription)"); return }
    }
    if !remembered.isEmpty { print("remembered for later imports: \(remembered.sorted().joined(separator: ", "))") }
}

func warnChoices(_ message: String) { FileHandle.standardError.write(Data("pistachio: \(message)\n".utf8)) }

/// "classes: 3 secret, 1 public, 2 setting (left in the file), 1 reference". Counts only.
func classSummary(_ all: [ImportClass]) -> String {
    let parts = ImportClass.allCases.compactMap { c -> String? in
        let n = all.filter { $0 == c }.count
        guard n > 0 else { return nil }
        return "\(n) \(c.rawValue)\(c == .setting ? " (left in the file)" : "")"
    }
    return "classes: " + (parts.isEmpty ? "none" : parts.joined(separator: ", "))
}

// MARK: - several files

func batchImport(_ paths: [String], project: String?, environment: String?, shared: Bool, shareIdentical: Bool,
                 defaultKind: ItemKind, kinds: [String: ItemKind], agentSafe: Set<String>, allAgentSafe: Bool,
                 skip: [String], agentSafePatterns: [String], classes: [String: ImportClass], forget: Set<String>, only: Set<String>?,
                 rewrite: Bool, replace: Bool, dryRun: Bool) -> Never {
    if only != nil { fail("--only works with one file", code: 64) }
    var files: [(url: URL, text: String)] = []
    var seen = Set<String>()
    for p in paths {
        let url = URL(fileURLWithPath: (p as NSString).expandingTildeInPath).standardizedFileURL
        guard seen.insert(url.path).inserted else { continue }
        do { files.append((url, try String(contentsOf: url, encoding: .utf8))) }
        catch { fail("cannot read \(p): \(error.localizedDescription)", code: 66) }
    }
    let linked = send(Request(op: "projects")).projects ?? []
    let plan: EnvImport.BatchPlan
    do { plan = try EnvImport.batch(files, project: project, environment: environment, shared: shared, shareIdentical: shareIdentical,
                               defaultKind: defaultKind, kinds: kinds, agentSafe: agentSafe, allAgentSafe: allAgentSafe,
                               skip: skip, agentSafePatterns: agentSafePatterns, classes: classes,
                               projectFor: { linkedProject(for: $0, linked) },
                               rememberedFor: { earlierChoices($0, forget) }) }
    catch { fail("cannot import: \(error.localizedDescription)", code: 66) }
    let existing = Set((send(Request(op: "list")).secrets ?? []).map(\.name))

    // The review: per file, then what's shared, skipped and in conflict. Names and counts only.
    for f in plan.files {
        let place = f.project.isEmpty ? "shared" : "\(f.project)/\(f.environment)"
        let sharedHere = f.references.values.filter { !$0.contains("/") }.count
        let skipped = f.ignored.values.filter { $0.hasPrefix("skipped") }.count
        let settings = f.ignored.values.filter { $0.hasPrefix("setting") }.count
        let conflicts = f.ignored.values.filter { $0.hasPrefix("conflict") }.count
        var parts = ["\(f.references.count) to import"]
        if sharedHere > 0 && !f.project.isEmpty { parts.append("\(sharedHere) shared") }
        if settings > 0 { parts.append("\(settings) settings left in the file") }
        if skipped > 0 { parts.append("\(skipped) skipped") }
        if conflicts > 0 { parts.append("\(conflicts) in conflict") }
        print("\(Broker.tilde(f.url.path))  →  \(place): \(parts.joined(separator: ", "))")
    }
    print("")
    let newItems = plan.items.filter { !existing.contains($0.name) }
    let existingItems = plan.items.filter { existing.contains($0.name) }
    print("\(plan.items.count) items from \(plan.files.count) files: \(newItems.count) new, \(existingItems.count) already exist\(existingItems.isEmpty ? "" : (replace ? " (will be overwritten)" : " (left alone; --replace overwrites)"))")
    if !plan.shared.isEmpty {
        print("shared (same value everywhere): " + plan.shared.sorted { $0.key < $1.key }.map { "\($0.key) ×\($0.value)" }.joined(separator: ", "))
    }
    let skippedNames = Set(plan.files.flatMap { f in f.ignored.filter { $0.value.hasPrefix("skipped") }.keys })
    if !skippedNames.isEmpty { print("skipped: \(skippedNames.sorted().joined(separator: ", "))") }
    for (id, where_) in plan.conflicts.sorted(by: { $0.key < $1.key }) {
        print("conflict: \(id) differs between \(where_.map { Broker.tilde($0) }.joined(separator: " and ")); not imported")
    }
    let publicCount = plan.items.filter { $0.kind == .value }.count
    if publicCount > 0 { print("\(publicCount) public values saved as plain values\(plan.items.contains { $0.kind == .value && $0.agentSafe == true } ? " (agent-safe where --agent-safe-pattern matches)" : "")") }
    if dryRun {
        print(classSummary(plan.files.flatMap { $0.classes.values }))
    }
    let recalled = Set(plan.files.flatMap(\.remembered))
    if !recalled.isEmpty { print("classed as you chose before: \(recalled.sorted().joined(separator: ", "))") }
    let chosenIn = plan.files.map { ($0.project, Set($0.classes.keys)) }

    let toSend = replace ? plan.items : newItems
    let records = plan.files.compactMap { f in
        EnvironmentRecords.fromFile(f.text, references: f.references,
                                    scope: f.project.isEmpty ? fileScope(f.url, linked) : "\(f.project)/\(f.environment)")
    }
    if dryRun {
        print(rewrite ? "Nothing sent. Without --dry-run: one approval, then each file's imported values become references." : "Nothing sent.")
        exit(0)
    }
    guard !toSend.isEmpty || !records.isEmpty else {
        print("Nothing new to import.")
        saveChoices(classes, forget, in: chosenIn)
        exit(0)
    }

    let r = send(Request(op: "import",
                         items: toSend, replace: replace, source: "\(plan.files.count) files", environments: records))
    saveChoices(classes, forget, in: chosenIn)
    if !records.isEmpty { print("recorded \(Set(records.map(\.scope)).sorted().joined(separator: ", "))") }
    let saved = Set((r.added ?? []) + (r.replaced ?? []))
    print("imported \(r.added?.count ?? 0) new\((r.replaced?.count ?? 0) > 0 ? ", replaced \(r.replaced!.count)" : "")\((r.skipped?.count ?? 0) > 0 ? ", left \(r.skipped!.count) that already existed" : "")")
    guard rewrite else { exit(0) }
    var failed = 0
    for f in plan.files {
        let refs = f.references.filter { saved.contains($0.value) }
        guard !refs.isEmpty else { continue }
        do {
            try EnvFile.rewriteFile(at: f.url, original: f.text, toReferences: refs)
            let left = f.references.count - refs.count
            print("rewrote \(Broker.tilde(f.url.path)): \(refs.count) now references\(left > 0 ? ", \(left) left as they were" : "")")
        } catch {
            failed += 1
            print("couldn't rewrite \(Broker.tilde(f.url.path)): \(error.localizedDescription)")
        }
    }
    if failed == 0, !saved.isEmpty {
        print("next: run each project through Pistachio, from its folder:")
        print("  pst run --env-file <its env file> -- <your command>")
    }
    exit(failed == 0 ? 0 : 73)
}

// MARK: - grants

func printGrants(_ grants: [Grant]) {
    guard !grants.isEmpty else { print("No grants in effect."); return }
    for g in grants {
        let limits = g.limits.isEmpty ? "" : ", \(g.limits)"
        print("\(g.id)  \(g.place)  \(g.shownNames.joined(separator: ", "))  (\(g.whenItEnds())\(limits))")
    }
}

func grantCommand(_ input: [String]) -> Never {
    var names: [String] = []
    var folder: String?
    var duration: TimeInterval = 3600
    var json = false
    var session = false
    var commands: [[String]] = []
    var uses: Int?
    var rest = input
    while !rest.isEmpty {
        let a = rest.removeFirst()
        switch a {
        case "--json": json = true
        case "--session": session = true
        case "--once": uses = 1
        case "--command":
            guard !rest.isEmpty else { fail("--command takes a command, such as \"npm test\"", code: 64) }
            let words = rest.removeFirst().split(separator: " ").map(String.init)
            guard !words.isEmpty else { fail("--command takes a command, such as \"npm test\"", code: 64) }
            commands.append(words)
        case "--folder":
            guard !rest.isEmpty else { fail("--folder takes a path", code: 64) }
            // The broker sees where commands really run (symbolic links resolved), so grant that folder.
            folder = URL(fileURLWithPath: rest.removeFirst()).resolvingSymlinksInPath().standardizedFileURL.path
        case "--for":
            guard !rest.isEmpty, let d = GrantStore.parseDuration(rest.removeFirst()) else {
                fail("--for takes a time such as 30m, 2h or 1d, or always", code: 64)
            }
            duration = d
        default:
            if a.hasPrefix("-") { fail("unknown option \(a)", code: 64) }
            names += a.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }
    guard !names.isEmpty, names.allSatisfy({ Wire.isValidName($0) || Grant.isPattern($0) }) else {
        fail("usage: pst grant ID[,ID...] [--folder DIR] [--for 2h] [--session] [--command CMD]... [--once]   (or PROJECT/* or PROJECT/ENV/*)", code: 64)
    }
    let r: Response
    do {
        r = try call(Request(op: "grant", names: names, folder: folder ?? currentDirectory(), duration: duration,
                             session: session ? true : nil, commands: commands.isEmpty ? nil : commands, uses: uses))
    } catch { failRun(error) }
    if let m = r.missing, !m.isEmpty { failMissing(m) }
    guard r.ok else { fail(r.error ?? "the app refused the request") }
    if json, let g = r.grants?.first {
        let enc = Wire.encoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try! enc.encode(g), as: UTF8.self))
        exit(0)
    }
    for g in r.grants ?? [] {
        print("granted \(g.id): \(g.names.joined(separator: ", ")) readable from \(Broker.tilde(g.folder)) \(GrantStore.span(duration))\(g.limits.isEmpty ? "" : ", \(g.limits)")")
    }
    exit(0)
}

// MARK: - remote locations

func printLinks(_ links: [RemoteLink]) {
    guard !links.isEmpty else { print("No links. Add one with `pst remote link PROJECT/ENV SERVICE KEY=VALUE...`."); return }
    var scope: String?
    for l in links.sorted(by: { ($0.scope, $0.target.label) < ($1.scope, $1.target.label) }) {
        if l.scope != scope { if scope != nil { print("") }; print(l.scope); scope = l.scope }
        let last = l.pushed.values.max().map { "last pushed \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "never pushed"
        print("  \(l.id)  \(l.target.label)\(l.target.isProduction ? "  [production]" : "")  (\(last))\(l.target.tokenItem.map { "  token: \($0)" } ?? "")\(l.target.plainAsVariables == true ? "  plain values as variables" : "")")
    }
}

func remoteCommand(_ args: [String]) -> Never {
    guard let sub = args.first else { fail("usage: pst remote list|link|unlink|status ... (see pst help)", code: 64) }
    let rest = Array(args.dropFirst())
    switch sub {
    case "list":
        printLinks(send(Request(op: "links", names: rest.first.map { [$0] })).links ?? [])
    case "link":
        guard rest.count >= 2, RemoteLink.isValidScope(rest[0]), let service = RemoteTarget.Service(rawValue: rest[1]) else {
            fail("usage: pst remote link PROJECT/ENV vercel|github|railway|fly|cloudflare|netlify|render|gitlab|ssh KEY=VALUE...", code: 64)
        }
        var t = RemoteTarget(service: service)
        for pair in rest.dropFirst(2) {
            guard let eq = pair.firstIndex(of: "=") else { fail("\(pair) isn't KEY=VALUE", code: 64) }
            let key = String(pair[..<eq]), value = String(pair[pair.index(after: eq)...])
            switch key {
            case "project": t.project = value
            case "environment", "env": t.environment = value
            case "repo": t.repo = value
            case "service": t.serviceName = value
            case "app", "worker": t.app = value
            case "account": t.account = value
            case "branch": t.branch = value
            case "token": t.tokenItem = value
            case "team": t.team = value
            case "host": t.host = value
            case "script": t.script = value
            case "variables":
                guard ["yes", "no"].contains(value) else { fail("variables takes yes or no", code: 64) }
                t.plainAsVariables = value == "yes" ? true : nil
            case "dir": t.directory = URL(fileURLWithPath: (value as NSString).expandingTildeInPath).standardizedFileURL.path
            default: fail("unknown key \(key) (project, environment, repo, service, app, worker, account, branch, dir, token, team, host, script, variables)", code: 64)
            }
        }
        if let problem = t.problem { fail(problem, code: 64) }
        let r = send(Request(op: "link", names: [rest[0]], target: t))
        if let l = r.links?.first {
            print("linked \(l.scope) → \(l.target.label) (\(l.id))")
            if l.target.plainAsVariables == true { print("plain values go as variables: workflows read them as vars.NAME, and the rest as secrets.NAME") }
        }
        // An SSH credential script takes its own names (ADAPTER.ACCOUNT), so a per-service environment doesn't apply.
        if t.service != .ssh, ItemID(rest[0] + "/X")?.environment.contains(".") == false, rest[0].split(separator: "/").last.map(String.init) != t.suggestedEnvironment {
            print("tip: values that differ by service can live in their own environment, e.g. \(rest[0].split(separator: "/")[0])/\(t.suggestedEnvironment)")
        }
    case "unlink":
        guard let id = rest.first else { fail("usage: pst remote unlink LINK", code: 64) }
        let r = send(Request(op: "unlink", names: [id]))
        if let m = r.missing, !m.isEmpty { fail("no link \(id)", code: 66) }
        print("unlinked \(id)")
    case "status":
        guard let scope = rest.first, RemoteLink.isValidScope(scope) else { fail("usage: pst remote status PROJECT/ENV", code: 64) }
        let statuses = send(Request(op: "remote-status", names: [scope])).remoteStatus ?? []
        if statuses.isEmpty { print("\(scope) isn't linked anywhere.") }
        for s in statuses {
            print(s.label)
            if let e = s.error { print("  couldn't check: \(e)") }
            if !s.missing.isEmpty { print("  not there:  \(s.missing.joined(separator: ", "))") }
            if !s.outOfDate.isEmpty { print("  changed since last push: \(s.outOfDate.joined(separator: ", "))") }
            if !s.extra.isEmpty { print("  only there: \(s.extra.joined(separator: ", "))") }
            if let old = s.removable, !old.isEmpty { print("  pushed from here before, since deleted or renamed: \(old.joined(separator: ", "))  (pst push \(scope) --remove)") }
            if let old = s.misplaced { print("  sent as a secret or variable, with an old copy as the other: \(old.joined(separator: ", "))  (pst push \(scope) --remove --only NAME, once workflows don't read it)") }
            if s.error == nil && s.missing.isEmpty && s.outOfDate.isEmpty && s.extra.isEmpty && s.misplaced == nil { print("  in step") }
        }
    default:
        fail("unknown: remote \(sub)", code: 64)
    }
    exit(0)
}

/// `pst push --remove`: lists what each link still holds from before, then asks once per link.
func removeRemoteCommand(_ scope: String, link: String?, only: [String]?, dryRun: Bool) -> Never {
    let links = (send(Request(op: "links", names: [scope])).links ?? []).filter { link == nil || $0.id == link }
    if links.isEmpty { fail(link == nil ? "\(scope) isn't linked anywhere" : "no such link for \(scope)", code: 66) }
    let statuses = send(Request(op: "remote-status", names: [scope])).remoteStatus ?? []
    var failed = false, offered = false
    for l in links {
        let heading = l.target.label + (l.target.isProduction ? "  [production: confirm in the app]" : "")
        guard l.target.canList else { print("\(heading)\n  can't list what it holds; remove credentials on the host"); continue }
        guard let s = statuses.first(where: { $0.link == l.id }) else { continue }
        print(heading)
        if let e = s.error { print("  couldn't check: \(e)"); failed = true; continue }
        let wanted = only.map { $0.map(l.target.canonical) }
        let names = wanted.map { w in (s.extra + (s.misplaced ?? [])).filter(w.contains) } ?? s.removable ?? []
        let others = s.extra.filter { !names.contains($0) }
        for n in names { print("  remove \(n)") }
        if names.isEmpty { print("  nothing to remove") }
        if !others.isEmpty { print("  also only there, kept: \(others.joined(separator: ", "))  (--only NAME removes one)") }
        if names.isEmpty { continue }
        offered = true
        print("  \(l.target.removalEffect)")
        if dryRun { continue }
        let r: Response
        do { r = try BrokerClient.send(Request(op: "push-remove", names: [scope], link: l.id, only: names), endpoint: clientEndpoint()) }
        catch { fail("cannot reach the Pistachio app (\(error))", code: 69) }
        for p in r.pushResults ?? [] {
            print("  \(p.ok ? "removed" : "FAILED ") \(ItemID(p.item)?.name ?? p.item)\(p.error.map { "  \($0)" } ?? "")")
        }
        if !r.ok { failed = true; if r.pushResults == nil { print("  \(r.error ?? "not removed")") } }
    }
    if let only {
        let there = Set(statuses.filter { s in links.contains { $0.id == s.link } }.flatMap { $0.extra + ($0.misplaced ?? []) }.map { $0.uppercased() })
        let absent = only.filter { !there.contains($0.uppercased()) }
        if !absent.isEmpty { fail("not only there, so not removed: \(absent.joined(separator: ", ")) (still in \(scope), sent by another environment, or not at the service)", code: 66) }
    }
    if dryRun && offered { print("Nothing removed. Run without --dry-run to remove; the app asks first.") }
    if failed { fail("not everything was removed") }
    exit(0)
}

func pushCommand(_ args: [String]) -> Never {
    guard let scope = args.first, RemoteLink.isValidScope(scope) else { fail("usage: pst push PROJECT/ENV [--remove] [--to LINK] [--only ID,...] [--dry-run]", code: 64) }
    var link: String?, names: String?, dryRun = false, removing = false
    var rest = Array(args.dropFirst())
    while !rest.isEmpty {
        let a = rest.removeFirst()
        switch a {
        case "--to": guard !rest.isEmpty else { fail("--to takes a link id", code: 64) }; link = rest.removeFirst()
        case "--only": guard !rest.isEmpty else { fail("--only takes item IDs, or variable names with --remove", code: 64) }; names = rest.removeFirst()
        case "--dry-run": dryRun = true
        case "--remove": removing = true
        default: fail("unknown option \(a)", code: 64)
        }
    }
    if removing {
        let only = names.map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
        if let only, only.isEmpty || !only.allSatisfy(EnvironmentRecord.isValidVariable) { fail("--only takes variable names with --remove, such as OLD_KEY,OTHER_KEY", code: 64) }
        removeRemoteCommand(scope, link: link, only: only, dryRun: dryRun)
    }
    let only = names.map { expandIDs([$0]) }
    if dryRun {
        let links = (send(Request(op: "links", names: [scope])).links ?? []).filter { link == nil || $0.id == link }
        let items = (send(Request(op: "list")).secrets ?? []).filter { $0.name.hasPrefix(scope + "/") && (only == nil || only!.contains($0.name)) }
        if links.isEmpty { fail("\(scope) isn't linked anywhere", code: 66) }
        for l in links {
            print("\(l.target.label)\(l.target.isProduction ? "  [production: confirm in the app]" : "")")
            for i in items { print("  \(i.ref.name)\(l.target.sendsAsVariable(secret: i.kind.isSecret) ? "  (as a variable)" : "")") }
        }
        print("Nothing sent. Run without --dry-run to push; the app asks first.")
        exit(0)
    }
    let r: Response
    do { r = try BrokerClient.send(Request(op: "push", names: [scope], link: link, only: only), endpoint: clientEndpoint()) }
    catch { fail("cannot reach the Pistachio app (\(error))", code: 69) }
    for p in (r.pushResults ?? []).sorted(by: { ($0.link, $0.item) < ($1.link, $1.item) }) {
        print("\(p.ok ? "pushed " : "FAILED ") \(ItemID(p.item)?.name ?? p.item)  → \(p.link)\(p.error.map { "  \($0)" } ?? "")")
    }
    if let note = EnvImport.buildNote((r.pushResults ?? []).filter(\.ok).map { ItemID($0.item)?.name ?? $0.item }) { print(note) }
    if !r.ok { fail(r.error ?? "push failed") }
    exit(0)
}

/// `pst pull`: lists what each link has that the environment doesn't, then asks once per link.
func pullCommand(_ args: [String]) -> Never {
    let usage = "usage: pst pull PROJECT/ENV [--from LINK] [--only NAME,...] [--dry-run]"
    guard let scope = args.first, RemoteLink.isValidScope(scope) else { fail(usage, code: 64) }
    var link: String?, only: [String]?, dryRun = false
    var rest = Array(args.dropFirst())
    while !rest.isEmpty {
        let a = rest.removeFirst()
        switch a {
        case "--from": guard !rest.isEmpty else { fail("--from takes a link id", code: 64) }; link = rest.removeFirst()
        case "--only":
            guard !rest.isEmpty else { fail("--only takes variable names", code: 64) }
            only = rest.removeFirst().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        case "--dry-run": dryRun = true
        default: fail("unknown option \(a)\n\(usage)", code: 64)
        }
    }
    if let only, only.isEmpty || !only.allSatisfy(EnvironmentRecord.isValidVariable) { fail("--only takes variable names, such as API_KEY,DATABASE_URL", code: 64) }
    let all = (send(Request(op: "links", names: [scope])).links ?? []).filter { link == nil || $0.id == link }
    if all.isEmpty { fail(link == nil ? "\(scope) isn't linked anywhere" : "no such link for \(scope)", code: 66) }
    let links = all.filter(\.target.canPull)
    if links.isEmpty { fail("values can only be brought in from Railway and Vercel, and \(link == nil ? "\(scope) isn't linked to either" : "that link is to \(all[0].target.service.label)")", code: 66) }
    func ask(_ l: RemoteLink, dryRun: Bool, only: [String]?) -> Response {
        do { return try BrokerClient.send(Request(op: "pull", names: [scope], link: l.id, only: only, dryRun: dryRun ? true : nil), endpoint: clientEndpoint()) }
        catch { fail("cannot reach the Pistachio app (\(error))", code: 69) }
    }
    var failed = false, offered = false
    for l in links {
        print(l.target.label + (l.target.isProduction ? "  [production: confirm in the app]" : ""))
        let there = ask(l, dryRun: true, only: only)
        guard there.ok else { print("  \(there.error ?? "couldn't check")"); failed = true; continue }
        let new = there.secrets ?? []
        for i in new { print("  \(dryRun ? "add" : "new")   \(i.ref.name)  \(i.kind == .value ? "plain value" : i.kind.rawValue)") }
        for n in there.skipped ?? [] where only == nil { print("  have  \(n)") }
        for (n, why) in (there.ignored ?? [:]).sorted(by: { $0.key < $1.key }) where only == nil { print("  leave \(n)  (\(why))") }
        if new.isEmpty { print("  nothing to bring in"); continue }
        offered = true
        if dryRun { continue }
        // Only the names just listed, so a variable added there meanwhile isn't saved unseen.
        let r = ask(l, dryRun: false, only: new.map(\.ref.name))
        for i in r.secrets ?? [] { print("  added \(i.name)") }
        if !r.ok { failed = true; print("  \(r.error ?? "not saved")") }
    }
    if dryRun && offered { print("Nothing saved. Run without --dry-run to save them; the app asks first.") }
    if failed { fail("not everything was brought in") }
    exit(0)
}

// MARK: - several items

/// IDs from arguments: comma-separated IDs, or PROJECT/* and PROJECT/ENV/* patterns matched against the items
/// that exist now. Fails on anything else, or on a pattern that matches nothing.
func expandIDs(_ args: [String]) -> [String] {
    let words = args.flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }.filter { !$0.isEmpty }
    guard !words.isEmpty else { fail("give one or more item IDs, or a pattern such as shop/* or shop/production/*", code: 64) }
    var all: [String]?
    var out: [String] = []
    for w in words {
        if Grant.isPattern(w) {
            if all == nil { all = (send(Request(op: "list")).secrets ?? []).map(\.name) }
            let matched = all!.filter { Grant.entry(w, matches: $0) }
            if matched.isEmpty { fail("no items match \(w)", code: 66) }
            out += matched
        } else if Wire.isValidName(w) {
            out.append(w)
        } else {
            fail("not an item ID or pattern: \(w)", code: 64)
        }
    }
    var seen = Set<String>()
    return out.filter { seen.insert($0).inserted }
}

// MARK: - move

func moveCommand(_ input: [String]) -> Never {
    var ids: [String] = []
    var fromFile: URL?
    var files: [URL] = []
    var target: (project: String, environment: String)?
    var rest = input
    while !rest.isEmpty {
        let a = rest.removeFirst()
        switch a {
        case "--to":
            guard !rest.isEmpty else { fail("--to takes PROJECT/ENV", code: 64) }
            let parts = rest.removeFirst().split(separator: "/").map(String.init)
            guard parts.count == 2, parts.allSatisfy(ItemID.isValidPart) else { fail("--to takes PROJECT/ENV, such as site/production", code: 64) }
            target = (parts[0], parts[1])
        case "--shared": target = ("", "")
        case "--file":
            guard !rest.isEmpty else { fail("--file takes a path", code: 64) }
            files.append(URL(fileURLWithPath: rest.removeFirst()).standardizedFileURL)
        case "--from-file":
            guard !rest.isEmpty else { fail("--from-file takes a path", code: 64) }
            fromFile = URL(fileURLWithPath: rest.removeFirst()).standardizedFileURL
        default:
            if a.hasPrefix("-") { fail("unknown option \(a)", code: 64) }
            ids += a.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }
    guard let target else { fail("usage: pst mv ID[,ID...] | --from-file FILE  --to PROJECT/ENV | --shared  [--file FILE]...", code: 64) }
    let existing = send(Request(op: "list")).secrets ?? []
    if let fromFile {
        let refs: [String]
        do { refs = References.names(in: Dictionary(try EnvFile.load(fromFile.path).map { ($0.key, $0.value) }) { $1 }) }
        catch { fail("cannot read \(fromFile.path): \(error.localizedDescription)", code: 66) }
        let sharedIDs = Set(existing.filter { $0.ref.isShared }.map(\.name))
        ids += refs.filter { sharedIDs.contains($0) }
        files.append(fromFile)
        if ids.isEmpty { print("\(fromFile.lastPathComponent) refers to no shared items; nothing to move."); exit(0) }
    }
    guard !ids.isEmpty, ids.allSatisfy(Wire.isValidName) else { fail("no valid item IDs given", code: 64) }
    let usedIn = existing.filter { ids.contains($0.name) }.flatMap { $0.usedIn ?? [] }

    let r = send(Request(op: "move", names: ids,
                         project: target.project, environment: target.environment))
    if let m = r.missing, !m.isEmpty { fail("no item named: \(m.joined(separator: ", "))", code: 66) }
    let moved = r.moved ?? [:]
    for (old, new) in moved.sorted(by: { $0.key < $1.key }) { print("moved    \(old) → \(new)") }
    if moved.isEmpty { print("Nothing to move: already there."); exit(0) }
    renameReferences(in: files + usedIn.map { URL(fileURLWithPath: $0) }, moved)
    exit(0)
}

/// Points references at new IDs in each file, once per file, saying what happened to each.
func renameReferences(in files: [URL], _ moved: [String: String]) {
    var seen = Set<String>()
    for url in files where seen.insert(url.path).inserted {
        guard FileManager.default.fileExists(atPath: url.path) else { print("missing  \(Broker.tilde(url.path)) (not updated)"); continue }
        do {
            if try EnvFile.renameReferences(in: url, moved) { print("updated  \(Broker.tilde(url.path))") }
        } catch {
            print("failed   \(Broker.tilde(url.path)): \(error.localizedDescription)")
        }
    }
}

// MARK: - duplicates

/// Groups of items holding the same value, with what to do about each. The values are compared inside Pistachio.
func duplicatesCommand(_ input: [String]) -> Never {
    let json = input.contains("--json")
    if let other = input.first(where: { $0 != "--json" }) { fail("unknown option \(other)", code: 64) }
    let r = send(Request(op: "duplicates"))
    guard r.ok, let groups = r.groups else { fail(r.error ?? "finding duplicates failed", code: 1) }
    let shared = Set((send(Request(op: "list")).secrets ?? []).filter { $0.ref.isShared }.map(\.name))
    let advice = Duplicates.advice(for: groups, identifiers: Set(r.identifiers ?? []), existing: shared)
    if json {
        let rows: [[String: Any]] = zip(groups, advice).map { g, a in
            var row: [String: Any] = ["items": g, "advice": a.code, "summary": a.summary]
            if let into = a.into { row["into"] = into }
            return row
        }
        let data = try! JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        exit(0)
    }
    guard !groups.isEmpty else { print("No two items hold the same value."); exit(0) }
    let counts = Dictionary(advice.map { ($0.code, 1) }, uniquingKeysWith: +)
    let order: [(String, String)] = [("separate-production", "production shared with another environment"), ("alias", "names for one value in one environment"),
                                     ("use-shared", "already shared"), ("share", "same name across projects"), ("share-renamed", "different names across projects"),
                                     ("plain", "identifiers, not secrets")]
    print("\(groups.count) groups of items hold the same value: " + order.compactMap { code, label in counts[code].map { "\($0) \(label)" } }.joined(separator: ", ") + ".")
    for (code, _) in order {
        for (g, a) in zip(groups, advice) where a.code == code {
            print("")
            print("\(g.count) items hold the same value:")
            for id in g { print("  \(id)") }
            print(a.summary)
            if a == .plain { print("  pst update \(g.joined(separator: ",")) --kind value") }
            if let into = a.into { print("  pst combine \(g.filter { $0 != into }.joined(separator: ",")) --into \(into)") }
        }
    }
    exit(0)
}

// MARK: - scan

/// Runs git in `folder`; nil unless it exits 0.
func git(_ arguments: [String], in folder: String) -> Data? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", folder] + arguments
    let out = Pipe()
    process.standardOutput = out
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? data : nil
}

/// Finds plain values in env files: those equal to a stored item (compared inside Pistachio, which returns only item IDs)
/// and those that look secret. Prints positions and reasons, never values.
func scanCommand(_ input: [String]) -> Never {
    var dir: String?, staged = false, install = false, force = false, json = false
    for arg in input {
        switch arg {
        case "--staged": staged = true
        case "--install-hook": install = true
        case "--force": force = true
        case "--json": json = true
        default:
            guard !arg.hasPrefix("-") else { fail("unknown option \(arg)", code: 64) }
            guard dir == nil else { fail("scan takes one folder", code: 64) }
            dir = arg
        }
    }
    if staged && install { fail("--staged and --install-hook don't go together", code: 64) }
    if force && !install { fail("--force goes with --install-hook", code: 64) }
    let root = URL(fileURLWithPath: ((dir ?? ".") as NSString).expandingTildeInPath).standardizedFileURL
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else { fail("no folder \(dir ?? ".")", code: 66) }

    if install {
        guard let hooks = git(["rev-parse", "--path-format=absolute", "--git-path", "hooks"], in: root.path).map({ String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }),
              !hooks.isEmpty else { fail("\(Broker.tilde(root.path)) isn't in a Git repository", code: 66) }
        // Git takes the hooks folder from the repository's own settings (core.hooksPath), which can name any folder.
        // Write only inside the repository's .git folder; anywhere else is the owner's call, made by hand.
        let real = URL(fileURLWithPath: hooks).resolvingSymlinksInPath().path
        guard let common = Repo.commonDir(for: root.path), real.hasPrefix(common + "/") else {
            fail("this repository's hooks folder is \(Broker.tilde(hooks)), outside its .git folder (core.hooksPath); install the hook there yourself: pst scan --staged in a pre-commit hook", code: 1)
        }
        let path = hooks + "/pre-commit"
        if let existing = try? String(contentsOfFile: path, encoding: .utf8), !Scan.hookMarkers.contains(where: existing.contains), !force {
            fail("\(Broker.tilde(path)) already exists and isn't Pistachio's; --force replaces it", code: 1)
        }
        do {
            try FileManager.default.createDirectory(atPath: hooks, withIntermediateDirectories: true)
            try EnvFile.writeAtomically(Scan.hook, to: path, mode: 0o755, replace: true)
        } catch { fail("couldn't write \(Broker.tilde(path)): \(error.localizedDescription)", code: 73) }
        print("installed \(Broker.tilde(path)): commits that add plain values to env files are refused (git commit --no-verify skips it once)")
        exit(0)
    }

    var candidates: [Scan.Candidate] = []
    if staged {
        guard let top = git(["rev-parse", "--show-toplevel"], in: root.path).map({ String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }),
              let diff = git(["diff", "--cached", "--unified=0", "--diff-filter=ACM", "--no-color", "--no-ext-diff", "--no-renames"], in: top) else {
            fail("\(Broker.tilde(root.path)) isn't in a Git repository", code: 66)
        }
        for (path, lines) in Scan.addedLines(inDiff: String(decoding: diff, as: UTF8.self)).sorted(by: { $0.key < $1.key })
        where Scan.isScannable((path as NSString).lastPathComponent) {
            guard let blob = git(["show", ":" + path], in: top), let text = String(data: blob, encoding: .utf8) else { continue }
            candidates += Scan.candidates(in: text, path: path, only: lines)
        }
    } else {
        for path in EnvScan.files(under: root, depth: 8, matching: Scan.isScannable) {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            let shown = path.hasPrefix(root.path + "/") ? String(path.dropFirst(root.path.count + 1)) : path
            candidates += Scan.candidates(in: text, path: shown)
        }
    }

    var matches: [String: [String]] = [:]
    var note: String?
    if !candidates.isEmpty {
        let items = candidates.indices.map { ImportItem(name: String($0), value: candidates[$0].value) }
        do {
            let r = try call(Request(op: "scan", items: items))
            if r.ok { matches = r.matches ?? [:] } else { note = r.error ?? "the app refused the request" }
        } catch { note = "\(error)" }
    }

    struct Finding { var place: String, key: String, reason: String, items: [String] }
    var findings: [Finding] = []
    for (i, c) in candidates.enumerated() {
        let place = "\(c.path):\(c.line)"
        if let ids = matches[String(i)] {
            findings.append(Finding(place: place, key: c.key, reason: "stored", items: ids))
        } else if Scan.looksSecret(key: c.key, value: c.value) {
            findings.append(Finding(place: place, key: c.key, reason: "looks-secret", items: []))
        }
    }
    if json {
        let rows: [[String: Any]] = findings.map { ["place": $0.place, "key": $0.key, "reason": $0.reason, "items": $0.items] }
        print(String(decoding: try! JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self))
    } else {
        for f in findings {
            print("\(f.place)  \(f.key)  " + (f.reason == "stored" ? "holds the value of \(f.items.joined(separator: ", "))" : "looks like a secret"))
        }
        if findings.isEmpty && note == nil { print(candidates.isEmpty ? "No plain values in env files." : "No plain values that match a stored item or look secret.") }
        else if !findings.isEmpty { print("\(findings.count) plain value\(findings.count == 1 ? "" : "s") in env files. `pst import --rewrite FILE` moves them into Pistachio.") }
    }
    if let note {
        FileHandle.standardError.write(Data("pistachio: couldn't compare with stored items (\(note)); only values that look secret were checked\n".utf8))
        exit(1)
    }
    exit(findings.isEmpty ? 0 : 1)
}

/// Makes items holding one value into one shared item, then points references at it in the files each was imported
/// from and in --file files.
func combineCommand(_ input: [String]) -> Never {
    var ids: [String] = []
    var into: String?
    var files: [URL] = []
    var rest = input
    while !rest.isEmpty {
        let a = rest.removeFirst()
        switch a {
        case "--into":
            guard !rest.isEmpty else { fail("--into takes a shared item name", code: 64) }
            into = rest.removeFirst()
        case "--file":
            guard !rest.isEmpty else { fail("--file takes a path", code: 64) }
            files.append(URL(fileURLWithPath: rest.removeFirst()).standardizedFileURL)
        default:
            if a.hasPrefix("-") { fail("unknown option \(a)", code: 64) }
            ids += a.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }
    guard let into, !ids.isEmpty else { fail("usage: pst combine ID[,ID...] --into NAME|ID [--file FILE]...", code: 64) }
    guard ids.allSatisfy(Wire.isValidName) else { fail("no valid item IDs given", code: 64) }
    let existing = send(Request(op: "list")).secrets ?? []
    let usedIn = existing.filter { ids.contains($0.name) }.flatMap { $0.usedIn ?? [] }
    let r = send(Request(op: "combine", names: ids, into: into))
    if let m = r.missing, !m.isEmpty { fail("no item named: \(m.joined(separator: ", "))", code: 66) }
    guard r.ok else { fail(r.error ?? "combining failed", code: 1) }
    let moved = r.moved ?? [:]
    for old in moved.keys.sorted() { print("combined \(old) → \(into)") }
    renameReferences(in: files + usedIn.map { URL(fileURLWithPath: $0) }, moved)
    print("The originals are in Recently Deleted for 30 days (pst deleted).")
    exit(0)
}

// MARK: - commands

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else {
    print(usage)
    exit(0)
}
args.removeFirst()
// `pst COMMAND --help` shows the usage; without this, `pst set --help` took "--help" for an item's name.
// sign-in has its own.
if command != "sign-in", let a = args.first, a == "--help" || a == "-h" {
    print(usage)
    exit(0)
}

switch command {
case "help", "--help", "-h":
    print(usage)

case "status":
    let r = send(Request(op: "status"))
    var info = r.info ?? [:]
    info["app"] = Paths.forwardedSocket != nil ? "not checked (forwarded over SSH from \(Paths.forwardedSocket!))"
        : CodeIdentity.ownTeam == nil ? "not checked (this tool is unsigned)" : "the Pistachio app (signature checked)"
    for (k, v) in info.sorted(by: { $0.key < $1.key }) { print("\(k): \(v)") }

case "list":
    var only: String?
    if let i = args.firstIndex(of: "--project") {
        guard i + 1 < args.count else { fail("--project takes a name", code: 64) }
        only = args[i + 1]
    }
    let r = send(Request(op: "list"))
    let items = (r.secrets ?? []).filter { only == nil || $0.ref.project == only }.sorted { $0.ref < $1.ref }
    if args.contains("--json") {
        let enc = Wire.encoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try! enc.encode(items), as: UTF8.self))
    } else if items.isEmpty {
        print(only.map { "No items in project \($0)." } ?? "No items yet. Add one in the app or with `pst set NAME`.")
    } else {
        // One heading per project and environment, then the items' names under it.
        let width = max(4, items.map(\.ref.name.count).max() ?? 4)
        var heading: String?
        for i in items {
            let h = i.ref.isShared ? "shared" : "\(i.ref.project)/\(i.ref.environment)"
            if h != heading {
                if heading != nil { print("") }
                print(h)
                heading = h
            }
            let name = i.ref.name.padding(toLength: width, withPad: " ", startingAt: 0)
            let kind = i.kind.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0)
            let svc = (i.service ?? "").padding(toLength: 12, withPad: " ", startingAt: 0)
            let expiry = i.expires.map { "\(ItemExpiry.daysLeft($0).map { $0 < 0 } ?? false ? "expired" : "expires") \($0)  " } ?? ""
            print("  \(name)  \(kind)  \(svc)  \(i.agentSafe ? "agents: yes" : "agents: no ")  \(expiry)\(i.note)")
        }
    }

case "get":
    guard let name = args.first, Wire.isValidName(name) else { fail("usage: pst get ID [--username | --url]", code: 64) }
    if let field = args.dropFirst().first {
        // A login's user name and URL aren't secret: they come from the list, without asking.
        guard args.count == 2, ["--username", "--url"].contains(field) else { fail("usage: pst get ID [--username | --url]", code: 64) }
        guard let info = (send(Request(op: "list")).secrets ?? []).first(where: { $0.name == name }) else { failMissing([name]) }
        guard info.kind == .login, let v = field == "--username" ? info.username : info.url else {
            fail("\(name) has no \(field == "--username" ? "user name" : "URL")", code: 66)
        }
        print(v)
        exit(0)
    }
    let r = send(Request(op: "get", names: [name]))
    if let m = r.missing, !m.isEmpty { failMissing(m) }
    if let d = r.denied, !d.isEmpty { failRefused(d) }
    guard let v = r.values?[name] else { fail("no value returned") }
    print(v)

case "set":
    guard let name = args.first, Wire.isValidName(name) else {
        fail("usage: pst set NAME [--kind KIND] [--username NAME] [--url URL] [--generate [--length N]] [--agent-safe] [--note TEXT] [--expires YYYY-MM-DD]   (letters, digits, _ - . only)", code: 64)
    }
    var kind: ItemKind? = nil
    var agentSafe: Bool? = nil
    var note: String? = nil
    var service: String? = nil
    var generate = false
    var length: Int? = nil
    var username: String? = nil
    var url: String? = nil
    var expires: String? = nil
    var i = 1
    while i < args.count {
        switch args[i] {
        case "--agent-safe": agentSafe = true
        case "--generate": generate = true
        case "--username", "--url":
            i += 1
            guard i < args.count else { fail("\(args[i - 1]) takes text (\"\" clears it)", code: 64) }
            if args[i - 1] == "--username" { username = args[i] } else { url = args[i] }
        case "--length":
            i += 1
            guard i < args.count, let n = Int(args[i]) else { fail("--length takes a number of characters", code: 64) }
            length = n
        case "--kind":
            i += 1
            guard i < args.count, let k = ItemKind(rawValue: args[i]) else { fail("--kind takes token, password, key, value, login or note", code: 64) }
            kind = k
        case "--note":
            i += 1
            guard i < args.count else { fail("--note takes text", code: 64) }
            note = args[i]
        case "--service":
            i += 1
            guard i < args.count else { fail("--service takes a name, such as Stripe", code: 64) }
            service = args[i]
        case "--expires":
            i += 1
            expires = expiryArgument(i < args.count ? args[i] : nil)
        default: fail("unknown option \(args[i])", code: 64)
        }
        i += 1
    }
    if length != nil && !generate { fail("--length goes with --generate", code: 64) }
    let value: String
    if generate {
        // An existing item keeps its kind unless --kind changes it; a new one is a password unless --kind says token.
        let current = (send(Request(op: "list")).secrets ?? []).first { $0.name == name }?.kind
        let k = kind ?? current ?? (username != nil || url != nil ? .login : .password)
        do { value = try Generate.value(k, length: length) } catch { fail("\(error)", code: 64) }
        if kind == nil && current == nil { kind = k }
    } else {
        let current = isatty(STDIN_FILENO) == 1 ? (send(Request(op: "list")).secrets ?? []).first { $0.name == name } : nil
        let isLogin = (kind ?? current?.kind ?? (username != nil || url != nil ? .login : .token)) == .login
        value = readValue(prompt: isLogin ? SignIn.passwordPrompt(item: name, username: username ?? current?.username, url: url ?? current?.url)
                                          : "Value for \(name) (hidden as you type): ")
    }
    guard !value.isEmpty else { fail("empty value; nothing saved") }
    if (username != nil || url != nil) && kind == nil {
        // A user name or URL makes a new item a login; an existing one must already be one or be changed with --kind.
        let current = (send(Request(op: "list")).secrets ?? []).first { $0.name == name }?.kind
        if current == nil { kind = .login } else if current != .login { fail("--username and --url are for logins; add --kind login", code: 64) }
    } else if (username != nil || url != nil) && kind != .login {
        fail("--username and --url are for logins; use --kind login", code: 64)
    }
    let hadExpiry = expires == nil && expiryDate(of: name) != nil
    _ = send(Request(op: "set", names: [name], value: value, kind: kind, agentSafe: agentSafe, note: note,
                     service: service, username: username, url: url, expires: expires))
    print(generate ? "saved \(name) with a generated value (not shown; pst get \(name) reads it)" : "saved \(name)")
    if hadExpiry, expiryDate(of: name) == nil { print(expiryCleared(name)) }
    let saved = (send(Request(op: "list")).secrets ?? []).first { $0.name == name }
    switch saved?.kind {
    case .login:
        if let site = SignIn.site(of: saved?.url) { print("next: sign in with it in your browser:\n  pst sign-in \(site)") }
    case .note: break
    default:
        print("next: put \(ItemID(name)?.name ?? name)=pistachio://\(name) in your env file, then run your command through Pistachio:")
        print("  pst run --env-file .env -- <your command>")
    }

case "rm":
    let ids = expandIDs(args)
    let r = send(Request(op: "rm", names: ids))
    if let m = r.missing, !m.isEmpty { fail("no item named \(m.joined(separator: ", "))", code: 66) }
    for id in ids { print("removed \(id)") }

case "update":
    var targets: [String] = []
    var agentSafe: Bool?, kind: ItemKind?, service: String?, note: String?, fillSites: [String]?
    var username: String?, url: String?, expires: String?
    var rest = args
    while !rest.isEmpty {
        let a = rest.removeFirst()
        switch a {
        case "--agent-safe":
            guard let v = rest.first, ["yes", "no"].contains(v) else { fail("--agent-safe takes yes or no", code: 64) }
            agentSafe = rest.removeFirst() == "yes"
        case "--kind":
            guard let v = rest.first, let k = ItemKind(rawValue: v) else { fail("--kind takes token, password, key, value, login or note", code: 64) }
            _ = rest.removeFirst(); kind = k
        case "--service":
            guard !rest.isEmpty else { fail("--service takes a name (\"\" clears it)", code: 64) }
            service = rest.removeFirst()
        case "--note":
            guard !rest.isEmpty else { fail("--note takes text", code: 64) }
            note = rest.removeFirst()
        case "--username", "--url":
            guard !rest.isEmpty else { fail("\(a) takes text (\"\" clears it)", code: 64) }
            if a == "--username" { username = rest.removeFirst() } else { url = rest.removeFirst() }
        case "--expires":
            expires = expiryArgument(rest.isEmpty ? nil : rest.removeFirst())
        case "--fill-sites":
            guard !rest.isEmpty else { fail("--fill-sites takes host names separated by commas (\"\" goes back to the default)", code: 64) }
            fillSites = rest.removeFirst().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        default:
            if a.hasPrefix("-") { fail("unknown option \(a)", code: 64) }
            targets.append(a)
        }
    }
    let ids = expandIDs(targets)
    let r = send(Request(op: "update", names: ids, kind: kind, agentSafe: agentSafe, note: note,
                         service: service, fillSites: fillSites, username: username, url: url, expires: expires))
    if let m = r.missing, !m.isEmpty { fail("no item named \(m.joined(separator: ", "))", code: 66) }
    print("updated \(ids.count) item\(ids.count == 1 ? "" : "s")")

case "run":
    runCommand(args)

case "check":
    checkCommand(args)

case "shell-hook":
    shellHookCommand(args)

case "shell-env":
    shellEnvCommand(args)

case "log":
    if args.contains("--verify") {
        let info = send(Request(op: "verify-log")).info ?? [:]
        if info["result"] == "intact" {
            print("intact: \(info["signed"] ?? "0") signed entries\(info["unsigned"].flatMap { $0 == "0" ? nil : ", \($0) older unsigned ones" } ?? "")")
            exit(0)
        }
        fail("the access log was changed: line \(info["line"] ?? "?"), \(info["reason"] ?? "unknown")", code: 1)
    }
    var limit = 20
    if let i = args.firstIndex(of: "--limit") {
        guard i + 1 < args.count, let n = Int(args[i + 1]), (0...1000).contains(n) else {
            fail("--limit takes a number between 0 and 1000", code: 64)
        }
        limit = n
    }
    for e in send(Request(op: "log", logLimit: limit)).logEntries ?? [] {
        let who = e.program ?? e.chain.prefix(3).joined(separator: " › ")
        print("\(e.time.formatted(date: .abbreviated, time: .standard))  \(e.op)  \(e.decision)  \(e.names.joined(separator: ", "))  \(who)  \(Broker.tilde(e.cwd))\(e.command.map { "  $ \($0)" } ?? "")")
    }

case "touched":
    touchedCommand(args)

case "rotate":
    rotateCommand(args)

case "mcp":
    MCPServer().serve()

case "import":
    importCommand(args)

case "grant":
    grantCommand(args)

case "remote":
    remoteCommand(args)


case "push":
    pushCommand(args)

case "pull":
    pullCommand(args)

case "mv":
    moveCommand(args)

case "duplicates":
    duplicatesCommand(args)

case "combine":
    combineCommand(args)

case "scan":
    scanCommand(args)

case "env":
    envCommand(args)

case "export":
    exportCommand(args)

case "clipboard-clear":
    clipboardClearCommand(args)

case "project":
    projectCommand(args)

case "history":
    guard let name = args.first, Wire.isValidName(name) else { fail("usage: pst history ID", code: 64) }
    let versions = send(Request(op: "history", names: [name])).versions ?? []
    if versions.isEmpty { print("No earlier values of \(name).") }
    for (n, v) in versions.enumerated() {
        let when = v.savedAt.formatted(date: .abbreviated, time: .shortened)
        print("\(String(n + 1).padding(toLength: 3, withPad: " ", startingAt: 0)) \(when)  \(v.reason.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0))  by \(v.by)")
    }
    if !versions.isEmpty { print("Kept: the last \(Versions.keep) per item. `pst restore \(name) --version N` puts one back.") }

case "restore":
    guard let name = args.first, Wire.isValidName(name) else { fail("usage: pst restore ID [--version N]", code: 64) }
    var n = 1
    if let i = args.firstIndex(of: "--version") {
        guard i + 1 < args.count, let v = Int(args[i + 1]), v >= 1 else { fail("--version takes a number from `pst history`", code: 64) }
        n = v
    }
    let versions = send(Request(op: "history", names: [name])).versions ?? []
    guard n <= versions.count else { fail(versions.isEmpty ? "no earlier values of \(name)" : "\(name) has \(versions.count) version(s)", code: 66) }
    let v = versions[n - 1]
    _ = send(Request(op: "restore", version: v.id))
    print("restored \(name) to its value from \(v.savedAt.formatted(date: .abbreviated, time: .shortened))")

case "deleted":
    let gone = send(Request(op: "deleted")).versions ?? []
    if gone.isEmpty { print("Nothing deleted in the last 30 days.") }
    for v in gone {
        let left = max(0, Int((Versions.deletedFor - Date().timeIntervalSince(v.savedAt)) / 86400))
        print("\(v.item)  deleted \(v.savedAt.formatted(date: .abbreviated, time: .shortened)) by \(v.by)  (\(left) day\(left == 1 ? "" : "s") left)")
    }

case "forget":
    let ids = expandIDs(args)
    let r = send(Request(op: "forget", names: ids))
    if let m = r.missing, !m.isEmpty { print("No earlier values of \(m.joined(separator: ", ")).") } else { print("forgot the earlier values of \(ids.count) item\(ids.count == 1 ? "" : "s")") }

case "sign-in":
    signInCommand(args)

case "accounts":
    accountsCommand(args)

case "grants":
    printGrants(send(Request(op: "grants")).grants ?? [])

case "revoke":
    guard let id = args.first else { fail("usage: pst revoke ID|all", code: 64) }
    let r = send(Request(op: "revoke", names: [id]))
    if let m = r.missing, !m.isEmpty { fail("no grant \(id)", code: 66) }
    print("revoked \(r.info?["revoked"] ?? "0") grant(s)")

default:
    fail("unknown command \(command). Try `pst help`.", code: 64)
}
