import Foundation
import Security

/// A place outside this Mac that holds an environment's values: a Vercel project's environment, a GitHub
/// repository's (or GitHub environment's) Actions secrets, a Railway service, a Fly app, a Cloudflare Worker, a
/// Netlify site, a Render service, a GitLab
/// project's CI/CD variables, or a credential script on a Linux host reached over ssh.
public struct RemoteTarget: Codable, Hashable, Sendable {
    public enum Service: String, Codable, CaseIterable, Sendable {
        case vercel, github, railway, fly, cloudflare, netlify, render, gitlab, ssh

        public var label: String {
            switch self {
            case .vercel: return "Vercel"
            case .github: return "GitHub Actions"
            case .railway: return "Railway"
            case .fly: return "Fly"
            case .cloudflare: return "Cloudflare"
            case .netlify: return "Netlify"
            case .render: return "Render"
            case .gitlab: return "GitLab"
            case .ssh: return "SSH"
            }
        }

        /// The command-line tool that talks to it, signed in as you.
        public var tool: String {
            switch self {
            case .vercel: return "vercel"
            case .github: return "gh"
            case .railway: return "railway"
            case .fly: return "flyctl"
            case .cloudflare: return "wrangler"   // never run: `needsToken`
            case .netlify: return "netlify"   // never run: `needsToken`
            case .render: return "render"   // never run: `needsToken`
            case .gitlab: return "glab"   // never run: `needsToken`
            case .ssh: return "ssh"
            }
        }

        /// Reached only through its API, so a link has to name a token item. `wrangler` isn't used: to
        /// list an undeployed version's secrets it reads bindings that the API reference doesn't promise (4.176.0).
        /// `netlify env:set` takes the value as an argument, which other processes can read.
        public var needsToken: Bool { [.cloudflare, .netlify, .render, .gitlab].contains(self) }
    }

    public var service: Service
    /// Vercel project name or ID; Railway project ID. Optional when `directory` is linked to one. Netlify: the
    /// project's ID, or its address (`shop.netlify.app`). GitLab: the project's path (`group/project`) or its number.
    public var project: String?
    /// Vercel: development, preview or production. GitHub: a GitHub environment (none means repository
    /// secrets). Railway: the environment. Netlify: the deploy context (production, deploy-preview or branch-deploy).
    /// GitLab: the variable's environment scope (none means `*`, every environment).
    public var environment: String?
    /// GitHub: owner/repo.
    public var repo: String?
    /// Railway: the service. Render: the service's ID (`srv-…`, or `crn-…` for a cron job).
    public var serviceName: String?
    /// Fly: the app. Cloudflare: the Worker.
    public var app: String?
    /// Vercel preview, Netlify branch-deploy: one Git branch.
    public var branch: String?
    /// Where to run the tool, for tools that read a linked project from the folder (`vercel link`, `railway link`).
    public var directory: String?
    /// The Latchkey item that holds this service's access token. With one, pushes and status go straight to the
    /// service's API with that token; without one, to the service's command-line tool. (Added later: links saved
    /// before it have none and decode unchanged.)
    public var tokenItem: String?
    /// Vercel, with a token: the team (a slug, or an ID starting `team_`) that owns the project. Leave out for a
    /// personal project. (Added with `tokenItem`; older links have none.)
    public var team: String?
    /// SSH: the host, as named in your SSH config. (Added with `.ssh`; older links have none.)
    public var host: String?
    /// SSH: the absolute path of the script on the host that stores one credential. It's run as
    /// `sudo -n bash SCRIPT ADAPTER ACCOUNT --stdin` with the value on standard input. (Added with `.ssh`.)
    public var script: String?
    /// GitHub: send plain values as Actions variables, which can be read there, instead of secrets. Nil means no.
    /// (Added later; older links have none.)
    public var plainAsVariables: Bool?
    /// Cloudflare: the ID of the account that has the Worker. (Added with `.cloudflare`; older links have none.)
    public var account: String?

    public init(service: Service, project: String? = nil, environment: String? = nil, repo: String? = nil,
                serviceName: String? = nil, app: String? = nil, branch: String? = nil, directory: String? = nil,
                tokenItem: String? = nil, team: String? = nil, host: String? = nil, script: String? = nil, plainAsVariables: Bool? = nil, account: String? = nil) {
        self.service = service
        self.project = project
        self.environment = environment
        self.repo = repo
        self.serviceName = serviceName
        self.app = app
        self.branch = branch
        self.directory = directory
        self.tokenItem = tokenItem
        self.team = team
        self.host = host
        self.script = script
        self.plainAsVariables = plainAsVariables
        self.account = account
    }

    /// "Vercel shop · production", "GitHub Actions owner/repo", "Fly shop-api".
    public var label: String {
        var parts: [String] = []
        switch service {
        case .vercel: parts = [project ?? directory.map { ($0 as NSString).lastPathComponent } ?? "linked project", environment ?? ""]
        case .github: parts = [repo ?? "", environment.map { "environment \($0)" } ?? ""]
        case .railway: parts = [serviceName ?? project ?? "linked project", environment ?? ""]
        case .fly, .cloudflare: parts = [app ?? ""]
        case .netlify: parts = [project ?? "", environment ?? ""]
        case .render: parts = [serviceName ?? ""]
        case .gitlab: parts = [project ?? "", gitlabScope == "*" ? "every environment" : "environment \(gitlabScope)"]
        case .ssh: parts = [host ?? ""]
        }
        if let b = branch, !b.isEmpty { parts.append("branch \(b)") }
        return service.label + " " + parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The label plus every field that decides where values go and the label leaves out: a Railway project ID when a
    /// service name is shown, a Vercel team, and the folder the service's tool runs in (whose own link file can pick
    /// the project). Link and push approvals show this, so two different destinations never read the same.
    public var approvalLabel: String {
        var extra: [String] = []
        if service == .railway, serviceName != nil, let p = project, !p.isEmpty { extra.append("project \(p)") }
        if let d = directory, !d.isEmpty { extra.append("folder \(Broker.tilde(d))") }
        if let t = team, !t.isEmpty { extra.append("team \(t)") }
        if let a = account, !a.isEmpty { extra.append("account \(a)") }
        if let s = script, !s.isEmpty { extra.append("script \(s)") }
        if plainAsVariables == true { extra.append("plain values as variables") }
        return extra.isEmpty ? label : label + " (" + extra.joined(separator: ", ") + ")"
    }

    /// Production gets an extra confirmation on every push. Fly secrets apply to the running app, so a Fly app
    /// counts as production unless its name says otherwise, and so does a Cloudflare Worker. An SSH credential script
    /// restarts the service that reads it, so it always counts. A Render service's ID doesn't say what it's for, so it
    /// always counts too. A GitLab variable for every environment reaches production.
    public var isProduction: Bool {
        let env = (environment ?? "").lowercased()
        switch service {
        case .vercel, .netlify: return env == "production"
        case .github, .railway: return env.contains("prod")
        case .fly, .cloudflare:
            let a = (app ?? "").lowercased()
            return !(a.contains("staging") || a.contains("preview") || a.contains("dev"))
        case .gitlab: return gitlabScope == "*" || env.contains("prod")
        case .render, .ssh: return true
        }
    }

    /// What's missing for this target to be usable, or nil.
    public var problem: String? {
        func set(_ s: String?) -> Bool { !(s ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
        switch service {
        case .vercel:
            guard let e = environment, ["development", "preview", "production"].contains(e) else {
                return "Vercel needs an environment: development, preview or production"
            }
            if !set(project) && !set(directory) { return "Vercel needs a project, or a folder linked with `vercel link`" }
            if set(branch) && e != "preview" { return "A Git branch only applies to Vercel preview" }
        case .github:
            guard let r = repo, r.split(separator: "/").count == 2 else { return "GitHub needs a repository as owner/repo" }
        case .railway:
            if !set(project) && !set(directory) { return "Railway needs a project ID, or a folder linked with `railway link`" }
            if !set(environment) { return "Railway needs an environment" }
            if !set(serviceName) { return "Railway needs a service" }
        case .fly:
            if !set(app) { return "Fly needs an app" }
        case .cloudflare:
            guard let w = app, Self.isValidWorker(w) else { return "Cloudflare needs a Worker's name (letters, digits, - and _)" }
            guard let a = account, Self.isValidAccount(a) else { return "Cloudflare needs the account ID (32 letters and digits, in the dashboard under Workers)" }
            if !set(tokenItem) { return "Cloudflare needs an item that holds an API token" }
            if set(directory) || set(project) || set(environment) || set(repo) || set(serviceName) || set(branch) {
                return "Cloudflare takes only a Worker, an account and a token (a Wrangler environment is its own Worker, such as shop-staging)"
            }
        case .netlify:
            guard let p = project, Self.isValidSite(p) else { return "Netlify needs the project's ID, or its address such as shop.netlify.app" }
            guard let e = environment, Self.netlifyContexts.contains(e) else { return "Netlify needs an environment: production, deploy-preview or branch-deploy" }
            if set(branch) && e != "branch-deploy" { return "A Git branch only applies to Netlify branch-deploy" }
            if !set(tokenItem) { return "Netlify needs an item that holds an access token" }
            if set(directory) || set(repo) || set(serviceName) || set(app) || set(team) { return "Netlify takes only a project, an environment, a branch and a token" }
        case .render:
            guard let s = serviceName, Self.isValidRenderService(s) else { return "Render needs the service's ID, such as srv-abc123 (in the address of its dashboard page)" }
            if !set(tokenItem) { return "Render needs an item that holds an API key" }
            if set(directory) || set(project) || set(environment) || set(repo) || set(app) || set(branch) || set(team) { return "Render takes only a service and a token" }
        case .gitlab:
            guard let p = project, Self.isValidGitLabProject(p) else { return "GitLab needs the project's path, such as group/project, or its number" }
            guard Self.isValidGitLabScope(gitlabScope) else { return "A GitLab environment takes letters, digits, spaces and - _ / . * { } $" }
            if !set(tokenItem) { return "GitLab needs an item that holds an access token" }
            if set(directory) || set(repo) || set(serviceName) || set(app) || set(branch) || set(team) { return "GitLab takes only a project, an environment and a token" }
        case .ssh:
            guard let h = host, Self.isValidHost(h) else { return "SSH needs a host from your SSH config (letters, digits, ., _ and -)" }
            guard let s = script, Self.isValidScript(s) else { return "SSH needs the script's absolute path on the host (letters, digits, ., _, - and /)" }
            if set(tokenItem) { return "An access token doesn't apply to SSH; it uses your SSH keys" }
            if set(directory) || set(project) || set(environment) || set(repo) || set(serviceName) || set(app) || set(branch) || set(team) {
                return "SSH takes only a host and a script"
            }
        }
        if plainAsVariables == true && service != .github { return "Only GitHub takes plain values as variables" }
        if service != .cloudflare && set(account) { return "An account only applies to Cloudflare" }
        if service != .ssh && (set(host) || set(script)) { return "A host and script only apply to SSH" }
        return nil
    }

    /// What's missing for a push through the service's API, which has no linked folder to read a project from.
    public var nativeProblem: String? {
        if let p = problem { return p }
        func set(_ s: String?) -> Bool { !(s ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
        switch service {
        case .vercel: if !set(project) { return "Vercel needs a project name or ID to push with a token (a linked folder can't be read)" }
        case .railway: if !set(project) { return "Railway needs a project ID to push with a token (a linked folder can't be read)" }
        case .github, .fly, .cloudflare, .netlify, .render, .gitlab: break
        case .ssh: return "An access token doesn't apply to SSH; it uses your SSH keys"
        }
        if set(team) && service != .vercel { return "A team only applies to Vercel" }
        return nil
    }

    /// The environment name Latchkey suggests for values that go here: `vercel.preview`, `railway.production`.
    public var suggestedEnvironment: String {
        switch service {
        case .fly, .cloudflare, .render, .ssh: return service.rawValue
        case .github: return environment.map { "github.\($0)" } ?? "github"
        case .gitlab: return gitlabScope.contains(where: { "*/{}$ ".contains($0) }) ? "gitlab" : "gitlab.\(gitlabScope)"
        default: return "\(service.rawValue).\(environment ?? "")"
        }
    }

    // MARK: Cloudflare

    /// The most one Worker variable holds. https://developers.cloudflare.com/workers/platform/limits/ (checked 2026-12-19)
    public static let workerValueLimit = 5 * 1024

    public static func isValidWorker(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first, s.utf8.count <= 255, alnum(first) else { return false }
        return s.unicodeScalars.allSatisfy { alnum($0) || "-_".unicodeScalars.contains($0) }
    }

    public static func isValidAccount(_ s: String) -> Bool { s.utf8.count == 32 && s.unicodeScalars.allSatisfy(alnum) }

    // MARK: Netlify

    /// The deploy contexts a link can name. `dev` is left out: its values are for `netlify dev` on your own computer, and
    /// Netlify shows them even when the variable is secret.
    public static let netlifyContexts = ["production", "deploy-preview", "branch-deploy"]

    /// The most characters one variable holds. https://docs.netlify.com/build/environment-variables/overview/ (checked 2026-12-19)
    public static let netlifyValueLimit = 5000

    /// A project's ID, or a domain it answers on: Netlify's API takes either.
    public static func isValidSite(_ s: String) -> Bool {
        UUID(uuidString: s) != nil || (s.contains(".") && !s.contains("..") && !s.contains("_") && isValidHost(s))
    }

    // MARK: Render

    /// A service's ID, or a cron job's. Other IDs, such as an environment group's (`evg-`), are refused: changing a group
    /// deploys every service linked to it.
    public static func isValidRenderService(_ s: String) -> Bool {
        s.utf8.count <= 64 && ["srv-", "crn-"].contains { s.hasPrefix($0) } && s.count > 4 && s.dropFirst(4).unicodeScalars.allSatisfy(alnum)
    }

    // MARK: GitLab

    /// The environments a variable is for, as GitLab's `environment_scope`.
    var gitlabScope: String {
        let e = (environment ?? "").trimmingCharacters(in: .whitespaces)
        return e.isEmpty ? "*" : e
    }

    /// A project's number, or its path on gitlab.com: at least a group (or user) and a project.
    public static func isValidGitLabProject(_ s: String) -> Bool {
        if !s.isEmpty, s.utf8.count <= 20, s.utf8.allSatisfy({ (48...57).contains($0) }) { return true }
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        return s.utf8.count <= 255 && parts.count >= 2 && parts.allSatisfy { p in
            !p.isEmpty && p != "." && p != ".." && p.unicodeScalars.allSatisfy { alnum($0) || "._-".unicodeScalars.contains($0) }
        }
    }

    static func isValidGitLabScope(_ s: String) -> Bool {
        s.utf8.count <= 255 && s.unicodeScalars.allSatisfy { alnum($0) || "-_/.*{}$ ".unicodeScalars.contains($0) }
    }

    /// Whether GitLab can hide a value in job logs, with variable expansion off: one line, no spaces, at least 8 characters.
    /// https://docs.gitlab.com/ci/variables/#mask-a-cicd-variable (checked 2026-12-19)
    public static func gitlabCanMask(_ value: String) -> Bool {
        value.unicodeScalars.count >= 8 && !value.unicodeScalars.contains { $0 == " " || $0 == "\0" || ("\t"..."\r").contains($0) }
    }

    // MARK: SSH credential scripts

    /// The most a credential script reads from standard input, counting the newline Latchkey adds.
    public static let sshValueLimit = 64 * 1024

    /// An SSH config host name. It's passed to ssh after `--` and joined into the remote command line, so only
    /// characters with no meaning to ssh or a shell are allowed, and it can't start with `-`.
    public static func isValidHost(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first, s.utf8.count <= 253, alnum(first) else { return false }
        return s.unicodeScalars.allSatisfy { alnum($0) || "._-".unicodeScalars.contains($0) }
    }

    /// An absolute script path, made only of characters a remote shell reads literally, with no `..` part.
    public static func isValidScript(_ s: String) -> Bool {
        guard s.hasPrefix("/"), s.utf8.count <= 512, !s.contains("//"),
              !s.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { return false }
        return s.unicodeScalars.allSatisfy { alnum($0) || "._-/".unicodeScalars.contains($0) }
    }

    /// A credential name, `ADAPTER.ACCOUNT` (`bluesky.someone.bsky.social`), split at the first dot. Both parts start
    /// with a letter or digit, so neither can pass for an option to the script, and use only letters, digits, `_` and
    /// `-` (the account also `.`).
    public static func credential(_ name: String) -> (adapter: String, account: String)? {
        guard let dot = name.firstIndex(of: "."), name.utf8.count <= 128 else { return nil }
        let adapter = String(name[..<dot]), account = String(name[name.index(after: dot)...])
        guard let a = adapter.unicodeScalars.first, let b = account.unicodeScalars.first, alnum(a), alnum(b) else { return nil }
        return adapter.unicodeScalars.allSatisfy({ alnum($0) || "_-".unicodeScalars.contains($0) })
            && account.unicodeScalars.allSatisfy({ alnum($0) || "._-".unicodeScalars.contains($0) }) ? (adapter, account) : nil
    }

    private static func alnum(_ c: Unicode.Scalar) -> Bool { (c >= "A" && c <= "Z") || (c >= "a" && c <= "z") || (c >= "0" && c <= "9") }

    /// Whether a name can be sent here: a credential name for SSH, an environment variable name everywhere else.
    public func accepts(_ name: String) -> Bool {
        service == .ssh ? Self.credential(name) != nil : EnvironmentRecord.isValidVariable(name)
    }

    /// How the service compares names: GitHub keeps secret and variable names in capitals whatever was sent, so `api_key` there is
    /// `API_KEY`. Comparing them as typed would report a secret in use as one that's only there.
    public func canonical(_ name: String) -> String { service == .github ? name.uppercased() : name }

    /// Names each service sets itself, as patterns. Railway also has `RAILWAY_…` settings you make, such as
    /// `RAILWAY_RUN_UID`, so these are listed one by one.
    /// https://docs.railway.com/variables/reference, https://vercel.com/docs/environment-variables/system-environment-variables
    /// (checked 2026-12-19)
    static let railwayProvided = ["ENVIRONMENT", "ENVIRONMENT_ID", "ENVIRONMENT_NAME", "PROJECT_ID", "PROJECT_NAME", "SERVICE_ID", "SERVICE_NAME",
                                  "SERVICE_*_URL", "DEPLOYMENT_ID", "REPLICA_ID", "REPLICA_REGION", "SNAPSHOT_ID", "PUBLIC_DOMAIN", "PRIVATE_DOMAIN",
                                  "STATIC_URL", "TCP_PROXY_DOMAIN", "TCP_PROXY_PORT", "TCP_APPLICATION_PORT", "VOLUME_NAME", "VOLUME_MOUNT_PATH",
                                  "GIT_*"].map { "RAILWAY_" + $0 }
    static let vercelProvided = ["VERCEL"] + ["ENV", "TARGET_ENV", "URL", "BRANCH_URL", "PROJECT_PRODUCTION_URL", "REGION", "DEPLOYMENT_ID",
                                              "PROJECT_ID", "SKEW_PROTECTION_ENABLED", "AUTOMATION_BYPASS_SECRET", "OIDC_TOKEN", "GIT_*"].map { "VERCEL_" + $0 }

    /// https://docs.netlify.com/build/configure-builds/environment-variables/#read-only-variables (checked 2026-12-19)
    static let netlifyProvided = ["NETLIFY", "BUILD_ID", "CONTEXT", "NETLIFY_PREVIEW_SERVER", "REPOSITORY_URL", "BRANCH", "HEAD", "COMMIT_REF",
                                  "CACHED_COMMIT_REF", "PULL_REQUEST", "REVIEW_ID", "URL", "DEPLOY_URL", "DEPLOY_PRIME_URL", "DEPLOY_ID",
                                  "SITE_NAME", "SITE_ID", "ACCOUNT_ID", "INCOMING_HOOK_TITLE", "INCOMING_HOOK_URL", "INCOMING_HOOK_BODY"]

    /// https://render.com/docs/environment-variables (checked 2026-12-19). `WEB_CONCURRENCY` and the runtimes' own are defaults you can change.
    static let renderProvided = ["IS_PULL_REQUEST", "RENDER"] + ["CPU_COUNT", "DISCOVERY_SERVICE", "EXTERNAL_HOSTNAME", "EXTERNAL_URL", "GIT_BRANCH", "GIT_COMMIT",
                                  "GIT_REPO_SLUG", "INSTANCE_ID", "SERVICE_ID", "SERVICE_NAME", "SERVICE_TYPE", "WEB_CONCURRENCY"].map { "RENDER_" + $0 }

    /// What GitLab says about the job, as patterns. The `CI_…` settings you can make, such as `CI_DEBUG_TRACE` and
    /// `CI_REGISTRY_USER`, aren't here. https://docs.gitlab.com/ci/variables/predefined_variables/ (checked 2026-12-19)
    static let gitlabProvided = ["CI", "GITLAB_CI", "GITLAB_FEATURES", "GITLAB_USER_*", "CI_JOB_*", "CI_PIPELINE_*", "CI_COMMIT_*", "CI_PROJECT_*", "CI_MERGE_REQUEST_*",
                                 "CI_EXTERNAL_PULL_REQUEST_*", "CI_ENVIRONMENT_*", "CI_RUNNER_*", "CI_SERVER", "CI_SERVER_*", "CI_API_*"]

    /// Whether the service sets this name itself, so a value sent under it would fight with its own.
    public func isProvided(_ name: String) -> Bool {
        switch service {
        case .railway: return EnvImport.matches(name, Self.railwayProvided)
        case .vercel: return EnvImport.matches(name, Self.vercelProvided)
        case .netlify: return Self.netlifyProvided.contains(name)
        case .render: return Self.renderProvided.contains(name)
        case .gitlab: return EnvImport.matches(name, Self.gitlabProvided)
        case .github, .fly, .cloudflare, .ssh: return false
        }
    }

    /// Why a value isn't sent here, or nil. `${{Postgres.DATABASE_URL}}` means something only on Railway.
    func refusal(_ name: String, value: String) -> String? {
        if isProvided(name) { return "not sent: \(service.label) sets this itself; take it out of the environment" }
        if service == .netlify, name.hasPrefix("_") { return "not sent: a Netlify variable's name starts with a letter" }
        if service != .railway, EnvImport.isPlatformReference(value) { return "not sent: its value is a Railway reference, which only Railway fills in" }
        return nil
    }

    /// Whether a value goes here as a GitHub variable rather than a secret. Only plain values do, and only when asked.
    public func sendsAsVariable(secret: Bool) -> Bool { service == .github && plainAsVariables == true && !secret }

    /// What a variable is, for approvals.
    public static let variablesNote = "GitHub shows variables' values and doesn't hide them in workflow logs."

    /// Whether two links could hold the same place's variables. A linked folder's project can't be read here, and a
    /// name can't be matched to an ID, so either counts as the same: it's used to avoid removing what another
    /// environment sends.
    public func mayBeSamePlace(as other: RemoteTarget) -> Bool {
        func isID(_ s: String) -> Bool { s.hasPrefix("prj_") || UUID(uuidString: s) != nil }
        func same(_ a: String?, _ b: String?) -> Bool {
            guard let a, let b, !a.isEmpty, !b.isEmpty else { return true }
            return a.lowercased() == b.lowercased() || isID(a) != isID(b)
        }
        guard service == other.service else { return false }
        switch service {
        case .vercel: return environment == other.environment && (branch ?? "") == (other.branch ?? "") && same(project, other.project)
        case .github: return repo?.lowercased() == other.repo?.lowercased() && (environment ?? "").lowercased() == (other.environment ?? "").lowercased()
        case .railway: return same(project, other.project) && same(environment, other.environment) && same(serviceName, other.serviceName)
        case .fly, .cloudflare: return app?.lowercased() == other.app?.lowercased() && account?.lowercased() == other.account?.lowercased()
        case .netlify:
            // A project's ID and its domains can't be matched here; two IDs or two netlify.app addresses can.
            func comparable(_ a: String, _ b: String) -> Bool { (isID(a) && isID(b)) || (a.hasSuffix(".netlify.app") && b.hasSuffix(".netlify.app")) }
            let a = (project ?? "").lowercased(), b = (other.project ?? "").lowercased()
            return environment == other.environment && (branch ?? "") == (other.branch ?? "") && (a == b || !comparable(a, b))
        case .render: return serviceName == other.serviceName
        case .gitlab:
            // A project's number and its path can't be matched here, so they count as the same.
            func number(_ t: RemoteTarget) -> Bool { !(t.project ?? "").contains("/") }
            return gitlabScope == other.gitlabScope && (project?.lowercased() == other.project?.lowercased() || number(self) != number(other))
        case .ssh: return host == other.host && script == other.script
        }
    }

    /// What a removal does to what's running, for the approval. Railway's delete has no way to skip the deploy.
    public var removalEffect: String {
        service == .railway ? "Railway may redeploy the service as soon as a variable is removed."
            : "Nothing is deployed; what's running keeps them until the next deploy."
    }

    /// Whether a push command that exited 0 did what was asked. A credential script says `stored NAME`; the services'
    /// tools are taken at their exit status.
    public func confirms(_ stdout: String, storing names: [String]) -> Bool {
        guard service == .ssh else { return true }
        let lines = stdout.split(whereSeparator: \.isNewline)
        return names.allSatisfy { n in lines.contains { $0.hasPrefix("stored \(n)") } }
    }

    /// Whether its variables can be brought in (`Broker.pull`). GitHub's secrets and Fly's can't be read back by anyone;
    /// the others could be added.
    public var canPull: Bool { service == .railway || service == .vercel }

    /// Whether the place can be asked what it holds. A credential script can't list what it stored.
    public var canList: Bool { service != .ssh }
}

/// One command to run: a tool, its arguments, and what to write to its standard input. Values only ever travel
/// on standard input, never in arguments, so they don't show in a process listing.
public struct RemoteCommand: Equatable, Sendable {
    public var tool: String
    public var args: [String]
    public var stdin: String?
    public var directory: String?
}

extension RemoteTarget {
    private var vercelScope: [String] {
        var a: [String] = []
        if let p = project, !p.isEmpty { a += ["--project", p] }
        return a
    }

    private var railwayScope: [String] {
        var a: [String] = []
        if let p = project, !p.isEmpty { a += ["--project", p] }
        if let e = environment, !e.isEmpty { a += ["--environment", e] }
        if let s = serviceName, !s.isEmpty { a += ["--service", s] }
        return a
    }

    /// Commands that set these values. One per item, except Fly, which takes them all at once (staged, so
    /// nothing redeploys until you deploy).
    public func pushCommands(_ values: [(name: String, value: String, secret: Bool)]) -> [RemoteCommand] {
        switch service {
        case .vercel:
            return values.map { v in
                var a = ["env", "add", v.name, "--environment", environment ?? "", "--force", "--yes"]
                if let b = branch, !b.isEmpty { a += ["--git-branch", b] }
                // Sensitive values can't be read back from Vercel; development doesn't allow them.
                a.append(v.secret && environment != "development" ? "--sensitive" : "--no-sensitive")
                return RemoteCommand(tool: service.tool, args: a + vercelScope, stdin: v.value, directory: directory)
            }
        case .github:
            return values.map { v in
                var a = [sendsAsVariable(secret: v.secret) ? "variable" : "secret", "set", v.name, "--repo", repo ?? ""]
                if let e = environment, !e.isEmpty { a += ["--env", e] }
                return RemoteCommand(tool: service.tool, args: a, stdin: v.value, directory: directory)
            }
        case .railway:
            // --skip-deploys: setting a variable on Railway starts a deploy otherwise.
            return values.map { v in
                RemoteCommand(tool: service.tool, args: ["variable", "set", v.name, "--stdin", "--skip-deploys"] + railwayScope,
                              stdin: v.value, directory: directory)
            }
        case .fly:
            let lines = values.map { "\($0.name)=\($0.value)" }.joined(separator: "\n") + "\n"
            return [RemoteCommand(tool: service.tool, args: ["secrets", "import", "--stage", "--app", app ?? ""], stdin: lines, directory: directory)]
        case .cloudflare, .netlify, .render, .gitlab: return []   // `needsToken`: pushes go through NativeRemote
        case .ssh:
            // ssh joins everything after the host into one remote command line; every part is checked to hold
            // nothing a shell would read (`problem`, `credential`). The script strips one trailing newline, so one is
            // added and the value arrives exactly. `sudo -n` fails instead of waiting for a password nobody can type.
            return values.map { v in
                let c = Self.credential(v.name) ?? (adapter: "", account: "")
                return RemoteCommand(tool: service.tool,
                                     args: ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=15", "--", host ?? "",
                                            "sudo", "-n", "bash", script ?? "", c.adapter, c.account, "--stdin"],
                                     stdin: v.value + "\n", directory: nil)
            }
        }
    }

    /// The command that removes one variable here, and only from this environment. Only for a name `accepts` allows, so
    /// one read from the service can't pass for an option. `variable`: GitHub's variable of that name, not its secret.
    public func removeCommand(_ name: String, variable: Bool = false) -> RemoteCommand? {
        guard canList, accepts(name) else { return nil }
        var a: [String]
        switch service {
        case .vercel:
            // Without --environment, Vercel removes it from every environment.
            a = ["env", "remove", name, "--environment", environment ?? "", "--yes"]
            if let b = branch, !b.isEmpty { a += ["--git-branch", b] }
            a += vercelScope
        case .github:
            a = [variable ? "variable" : "secret", "delete", name, "--repo", repo ?? ""]
            if let e = environment, !e.isEmpty { a += ["--env", e] }
        case .railway: a = ["variable", "delete", name] + railwayScope
        case .fly: a = ["secrets", "unset", name, "--stage", "--app", app ?? ""]
        case .cloudflare, .netlify, .render, .gitlab, .ssh: return nil
        }
        return RemoteCommand(tool: service.tool, args: a, stdin: nil, directory: directory)
    }

    /// A command that lists what's there. Its output can include values (Railway's does); only names are kept.
    public var listCommand: RemoteCommand { listCommand(variables: false) }

    /// `variables`: GitHub's variables, not its secrets. `--json name` leaves their values out.
    func listCommand(variables: Bool) -> RemoteCommand {
        switch service {
        case .vercel:
            var a = ["env", "ls", "--environment", environment ?? "", "--json"]
            if let b = branch, !b.isEmpty { a += ["--git-branch", b] }
            return RemoteCommand(tool: service.tool, args: a + vercelScope, stdin: nil, directory: directory)
        case .github:
            var a = [variables ? "variable" : "secret", "list", "--repo", repo ?? "", "--json", "name"]
            if let e = environment, !e.isEmpty { a += ["--env", e] }
            return RemoteCommand(tool: service.tool, args: a, stdin: nil, directory: directory)
        case .railway:
            return RemoteCommand(tool: service.tool, args: ["variable", "list", "--json"] + railwayScope, stdin: nil, directory: directory)
        case .fly:
            return RemoteCommand(tool: service.tool, args: ["secrets", "list", "--app", app ?? "", "--json"], stdin: nil, directory: directory)
        case .cloudflare, .netlify, .render, .gitlab, .ssh:
            // Never run: all but SSH are asked through NativeRemote, and for SSH `canList` is false, so status reports from
            // Latchkey's own push record instead.
            return RemoteCommand(tool: service.tool, args: [], stdin: nil, directory: nil)
        }
    }

    /// Variable names from a list command's JSON output, or nil if it can't be read. Values are discarded here.
    public func names(fromListOutput output: String) -> [String]? {
        guard let data = output.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        var out: [String] = []
        switch service {
        case .railway:
            // An object of NAME: value.
            guard let obj = json as? [String: Any] else { return nil }
            out = Array(obj.keys)
        case .vercel:
            // Objects with a "key" field, wherever they are in the response.
            func walk(_ x: Any) {
                if let d = x as? [String: Any] {
                    // One Git branch's variable isn't the whole of preview's.
                    let otherBranch = (d["gitBranch"] as? String).map { !$0.isEmpty && $0 != branch } ?? false
                    if let k = d["key"] as? String, !otherBranch { out.append(k) }
                    d.values.forEach(walk)
                } else if let a = x as? [Any] { a.forEach(walk) }
            }
            walk(json)
        case .cloudflare, .netlify, .render, .gitlab, .ssh:
            return nil
        case .github, .fly:
            guard let rows = json as? [[String: Any]] else { return nil }
            out = rows.compactMap { ($0["name"] ?? $0["Name"]) as? String }
        }
        return Array(Set(out)).sorted()
    }
}

/// One name a service holds. GitHub keeps secrets and variables apart, so it can hold the same name as both.
struct RemoteCopy: Hashable {
    var name: String
    var variable = false
}

/// An environment of a project linked to a remote target. Every item in the environment belongs to it,
/// including items added later.
public struct RemoteLink: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    /// `project/environment`.
    public var scope: String
    public var target: RemoteTarget
    public var created: Date
    /// When each item was last pushed here.
    public var pushed: [String: Date]

    public init(id: String = Grant.newID(), scope: String, target: RemoteTarget, created: Date = Date(), pushed: [String: Date] = [:]) {
        self.id = id
        self.scope = scope
        self.target = target
        self.created = created
        self.pushed = pushed
    }

    public static func isValidScope(_ scope: String) -> Bool {
        let parts = scope.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return parts.count == 2 && parts.allSatisfy(ItemID.isValidPart)
    }

    public func covers(_ item: String) -> Bool { item.hasPrefix(scope + "/") && ItemID(item)?.isShared == false }

    /// Whether this link's state matters for an item: it's the environment's own, or it has been pushed here (a shared
    /// item the environment's record names, say).
    public func tracks(_ item: String) -> Bool { covers(item) || pushed[item] != nil }
}

/// How an item stands against one link.
public enum RemoteState: String, Codable, Sendable {
    case notPushed, current, outOfDate
}

extension RemoteLink {
    /// `valueChangedAt`: when the item's current value was set, if known (from its newest version).
    public func state(of item: String, valueChangedAt: Date?) -> RemoteState {
        guard let at = pushed[item] else { return .notPushed }
        if let changed = valueChangedAt, changed > at { return .outOfDate }
        return .current
    }
}

/// What a status check found for one link. Names only.
public struct RemoteStatus: Codable, Sendable, Identifiable {
    public var link: String
    public var label: String
    public var error: String?
    /// In Latchkey but not there.
    public var missing: [String]
    /// There but not in Pistachio: neither this environment nor another linked to the same place sends it.
    public var extra: [String]
    /// The names in `extra` that Pistachio pushed there from this environment, since deleted or renamed here.
    public var removable: [String]?
    /// GitHub, with plain values as variables: names this environment sends as one of secret and variable, whose copy
    /// as the other is still there.
    public var misplaced: [String]?
    /// There, but Latchkey's value changed since it was pushed.
    public var outOfDate: [String]
    public var id: String { link }

    public init(link: String, label: String, error: String? = nil, missing: [String] = [], extra: [String] = [], removable: [String]? = nil, misplaced: [String]? = nil, outOfDate: [String] = []) {
        self.link = link
        self.label = label
        self.error = error
        self.missing = missing
        self.extra = extra
        self.removable = removable
        self.misplaced = misplaced
        self.outOfDate = outOfDate
    }
}

/// The outcome of pushing one item to one link, or of removing one variable there (`item` is then
/// `project/environment/NAME`).
public struct PushResult: Codable, Sendable, Hashable {
    public var link: String
    public var item: String
    public var ok: Bool
    public var error: String?

    public init(link: String, item: String, ok: Bool, error: String? = nil) {
        self.link = link
        self.item = item
        self.ok = ok
        self.error = error
    }
}

// MARK: - running tools

/// Runs a remote command. The app uses `ProcessRunner`; tests use a fake.
public protocol RemoteRunner: Sendable {
    func run(_ command: RemoteCommand, timeout: TimeInterval) -> (status: Int32, stdout: String, stderr: String)
}

/// A runner for builds that can't run the services' tools (the sandboxed App Store build): nothing starts.
public struct UnavailableRunner: RemoteRunner {
    public init() {}
    public func run(_ command: RemoteCommand, timeout: TimeInterval) -> (status: Int32, stdout: String, stderr: String) {
        (126, "", "\(command.tool) can't be run in this build; link with an access token item instead")
    }
}

/// Runs the real tools as you, with their own sign-ins. Finds them where Homebrew, mise and the usual installers
/// put them, since an app doesn't get your shell's PATH.
public struct ProcessRunner: RemoteRunner {
    public init() {}

    static var searchPath: [String] {
        let home = NSHomeDirectory()
        let fromEnv = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/share/mise/shims",
                "\(home)/.fly/bin", "\(home)/.npm-global/bin", "/usr/bin", "/bin"] + fromEnv
    }

    /// What a coding agent sets for the programs it starts. An app opened from one inherits them, and a tool that sees
    /// them answers for the agent: Vercel's prints instructions in place of data. Some also carry the agent's own tokens.
    static let agentMarkers = ["AI_AGENT", "CLAUDE*", "CODEX_*", "CURSOR_*", "GEMINI_CLI*", "ANTIGRAVITY*", "OPENCODE*", "COPILOT_*", "AUGMENT_*"]

    /// The environment a tool runs with, from the app's own.
    static func environment(_ own: [String: String]) -> [String: String] {
        var env = own.filter { !EnvImport.matches($0.key, agentMarkers) }
        env["PATH"] = searchPath.joined(separator: ":")
        env["NO_COLOR"] = "1"
        return env
    }

    public static func locate(_ tool: String) -> String? {
        searchPath.map { "\($0)/\(tool)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public func run(_ command: RemoteCommand, timeout: TimeInterval) -> (status: Int32, stdout: String, stderr: String) {
        guard let path = Self.locate(command.tool) else {
            return (127, "", "\(command.tool) isn't installed (looked in \(Self.searchPath.prefix(5).joined(separator: ", ")))")
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = command.args
        p.environment = Self.environment(ProcessInfo.processInfo.environment)
        if let d = command.directory { p.currentDirectoryURL = URL(fileURLWithPath: (d as NSString).expandingTildeInPath) }
        let input = Pipe(), output = Pipe(), errors = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = errors
        do { try p.run() } catch { return (126, "", "couldn't start \(command.tool): \(error.localizedDescription)") }
        if let s = command.stdin { input.fileHandleForWriting.write(Data(s.utf8)) }
        try? input.fileHandleForWriting.close()
        // Read both pipes while waiting, so a chatty tool can't fill a pipe and stall.
        nonisolated(unsafe) var out = Data(), err = Data()
        let group = DispatchGroup()
        group.enter(); DispatchQueue.global().async { out = output.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter(); DispatchQueue.global().async { err = errors.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        let deadline = DispatchTime.now() + timeout
        while p.isRunning && DispatchTime.now() < deadline { usleep(50_000) }
        if p.isRunning { p.terminate(); _ = group.wait(timeout: .now() + 2); return (124, "", "\(command.tool) took longer than \(Int(timeout)) seconds") }
        _ = group.wait(timeout: .now() + 2)
        return (p.terminationStatus, String(decoding: out, as: UTF8.self), String(decoding: err, as: UTF8.self))
    }
}

// MARK: - storage

/// Links, kept as keychain items (no secret in them) so they sync with your items, or in memory for tests.
public protocol RemoteStore: AnyObject, Sendable {
    func all() throws -> [RemoteLink]
    func save(_ link: RemoteLink) throws
    func remove(_ id: String) throws
}

public final class KeychainRemoteStore: RemoteStore, @unchecked Sendable {
    public static let service = "pistachio.remote"
    let items: KeychainStore

    public init(mode: KeychainStore.Mode) { items = KeychainStore(mode: mode) }

    public func all() throws -> [RemoteLink] {
        var q = items.query(nil, service: Self.service)
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        q[kSecReturnAttributes as String] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw StoreError.keychain("list links", status) }
        let dec = Wire.decoder()
        return (out as? [[String: Any]] ?? []).compactMap { row in
            (row[kSecAttrGeneric as String] as? Data).flatMap { try? dec.decode(RemoteLink.self, from: $0) }
        }.sorted { ($0.scope, $0.target.label) < ($1.scope, $1.target.label) }
    }

    public func save(_ link: RemoteLink) throws {
        let data = try Wire.encoder().encode(link)
        let q = items.query(link.id, service: Self.service)
        let update: [String: Any] = [kSecAttrGeneric as String: data, kSecAttrLabel as String: "Pistachio link: \(link.scope) → \(link.target.label)"]
        var status = SecItemUpdate(q as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = q.merging(update) { $1 }
            add[kSecValueData as String] = Data()
            if case .iCloud = items.mode {
                add[kSecAttrSynchronizable as String] = true
                add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            }
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw StoreError.keychain("save link", status) }
    }

    public func remove(_ id: String) throws {
        let status = SecItemDelete(items.query(id, service: Self.service) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StoreError.keychain("delete link", status) }
    }
}

public final class MemoryRemoteStore: RemoteStore, @unchecked Sendable {
    private var links: [String: RemoteLink] = [:]
    private let lock = NSLock()
    public init() {}
    public func all() throws -> [RemoteLink] { lock.withLock { links.values.sorted { $0.id < $1.id } } }
    public func save(_ link: RemoteLink) throws { lock.withLock { links[link.id] = link } }
    public func remove(_ id: String) throws { _ = lock.withLock { links.removeValue(forKey: id) } }
}
