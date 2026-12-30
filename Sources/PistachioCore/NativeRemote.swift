import Foundation

// Pushing straight to each service's HTTPS API with an access token the user keeps as an ordinary Latchkey item,
// for the sandboxed App Store build (which can't run `vercel`, `gh`, `railway` or `flyctl`) and for anyone who
// links a token item in the direct build.
//
// APIs relied on (checked 2026-11-13):
//   Vercel   https://vercel.com/docs/rest-api/reference/endpoints/projects/create-one-or-more-environment-variables
//            https://vercel.com/docs/rest-api/reference/endpoints/projects/retrieve-the-environment-variables-of-a-project-by-id-or-name
//            DELETE /v9/projects/{project}/env/{id}   https://openapi.vercel.sh (checked 2026-12-19)
//            GET /v1/projects/{project}/env/{id} is the only read that decrypts a value (checked 2026-12-30)
//   GitHub   https://docs.github.com/en/rest/actions/secrets
//            https://docs.github.com/en/rest/actions/variables   (checked 2026-12-19)
//            https://docs.github.com/en/rest/guides/encrypting-secrets-for-the-rest-api   (libsodium sealed box, base64)
//   Railway  https://docs.railway.com/integrations/api/manage-variables
//            https://docs.railway.com/integrations/api/manage-projects   (project → environments, services)
//            https://docs.railway.com/reference/public-api               (endpoint, Bearer token)
//            `variables(unrendered: true)` returns references as written (checked 2026-12-29)
//   Fly      https://docs.fly.io/api/machines/openapi.json   (Machines API: /v1/apps/{app}/secrets)
//   Cloudflare  https://developers.cloudflare.com/api/resources/workers/   (checked 2026-12-19)
//            GET, PATCH /client/v4/accounts/{account}/workers/workers/{worker}/versions/latest
//   Netlify  https://open-api.netlify.com   (checked 2026-12-19; getSite, getEnvVars, createEnvVars, setEnvVarValue, deleteEnvVarValue)
//   Render   https://api-docs.render.com/reference   (checked 2026-12-19)
//            GET /v1/services/{service}/env-vars; PUT, DELETE /v1/services/{service}/env-vars/{name}
//   GitLab   https://docs.gitlab.com/api/project_level_variables/   (checked 2026-12-19)

/// Why a native request didn't succeed. Messages never contain a token, a value or a response body.
public enum NativeRemoteError: Error, Equatable, Sendable {
    case invalidTarget(String)
    case invalidName(String)
    case badToken
    case hostNotAllowed
    case unauthorized
    case notFound
    case rateLimited
    case unavailable(Int)
    case rejected(status: Int, code: String?)
    case timedOut
    case network
    case tooLarge
    case badResponse(String)

    public var message: String {
        switch self {
        case .invalidTarget(let why): return why
        case .invalidName(let name): return "\(name) can't be used as a variable name here (letters, digits and underscores)"
        case .badToken: return "the token item is empty or isn't a single line"
        case .hostNotAllowed: return "refused: not this service's API host"
        case .unauthorized: return "the service refused the token (expired, wrong service, or without access to this target)"
        case .notFound: return "the service didn't find this target (check the names and the token's access)"
        case .rateLimited: return "the service is rate limiting requests; try again shortly"
        case .unavailable(let s): return "the service is unavailable right now (HTTP \(s))"
        case .rejected(let s, let code): return "the service rejected the request (HTTP \(s)\(code.map { ", \($0)" } ?? ""))"
        case .timedOut: return "the service didn't answer in time"
        case .network: return "couldn't reach the service"
        case .tooLarge: return "the service's response was larger than Pistachio accepts"
        case .badResponse(let why): return "the service's response wasn't what was expected (\(why))"
        }
    }
}

public struct NativeResponse: Sendable {
    public var status: Int
    public var body: Data
    public var retryAfter: TimeInterval?

    public init(status: Int, body: Data, retryAfter: TimeInterval? = nil) {
        self.status = status
        self.body = body
        self.retryAfter = retryAfter
    }
}

/// Sends one request. Throws `.timedOut`, `.network` or `.tooLarge`; HTTP statuses come back as a response.
public protocol NativeTransport: Sendable {
    func send(_ request: URLRequest, maxBytes: Int, timeout: TimeInterval) throws -> NativeResponse
}

/// `URLSession` with a fresh ephemeral session per request: no cookies, no cache, no redirects (a redirect could carry
/// the token to another host), and the body is dropped once it passes the size cap.
public final class URLSessionTransport: NativeTransport, @unchecked Sendable {
    private let configuration: URLSessionConfiguration

    /// Tests pass a configuration whose `protocolClasses` answer instead of the network.
    public init(configuration: URLSessionConfiguration = .ephemeral) { self.configuration = configuration }

    private final class Collector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let maxBytes: Int
        var data = Data()
        var response: HTTPURLResponse?
        var tooLarge = false
        var failure: Error?
        let done = DispatchSemaphore(value: 0)
        init(maxBytes: Int) { self.maxBytes = maxBytes }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            self.response = response as? HTTPURLResponse
            if response.expectedContentLength > Int64(maxBytes) { tooLarge = true; completionHandler(.cancel) } else { completionHandler(.allow) }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            self.data.append(data)
            if self.data.count > maxBytes { tooLarge = true; self.data = Data(); dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            failure = error
            done.signal()
        }
    }

    public func send(_ request: URLRequest, maxBytes: Int, timeout: TimeInterval) throws -> NativeResponse {
        let config = configuration.copy() as! URLSessionConfiguration
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let collector = Collector(maxBytes: maxBytes)
        let session = URLSession(configuration: config, delegate: collector, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = request
        request.timeoutInterval = timeout
        session.dataTask(with: request).resume()
        guard collector.done.wait(timeout: .now() + timeout + 5) == .success else { throw NativeRemoteError.timedOut }
        if collector.tooLarge { throw NativeRemoteError.tooLarge }
        if let error = collector.failure {
            throw (error as? URLError)?.code == .timedOut ? NativeRemoteError.timedOut : NativeRemoteError.network
        }
        guard let response = collector.response else { throw NativeRemoteError.network }
        return NativeResponse(status: response.statusCode, body: collector.data,
                              retryAfter: response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init))
    }
}

/// What a service holds, for bringing in.
struct RemoteValues {
    /// Every variable there, read or not.
    var names: Set<String>
    var values: [String: String] = [:]
    /// Why a value couldn't be read, by name.
    var unreadable: [String: String] = [:]

    init(names: Set<String> = []) { self.names = names }
    init(_ values: [String: String]) { names = Set(values.keys); self.values = values }
}

/// What a push needs to say about one variable.
public typealias NativeValue = (name: String, value: String, secret: Bool)

public struct NativeRemote: Sendable {
    /// Encrypts a value to GitHub's public key (`PistachioSeal`'s `SealedBox.seal`). Without it, GitHub pushes are
    /// refused: the App Store build leaves the sealed box out so it uses only the operating system's encryption.
    public typealias Seal = @Sendable (_ message: [UInt8], _ recipient: [UInt8]) throws -> [UInt8]

    let transport: NativeTransport
    let pause: @Sendable (TimeInterval) -> Void
    let seal: Seal?

    /// Answers larger than this are refused.
    public static let maxResponseBytes = 1_000_000
    public static let timeout: TimeInterval = 30
    /// Total tries for a request: one, plus up to two more after a rate limit or a 502/503/504.
    public static let maxAttempts = 3
    static let maxPause: TimeInterval = 5

    public init(seal: Seal?, transport: NativeTransport = URLSessionTransport(), pause: @escaping @Sendable (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        self.seal = seal
        self.transport = transport
        self.pause = pause
    }

    /// Why GitHub pushes are refused in a build without the sealed box.
    public static let githubUnavailable = "GitHub pushes aren't available in this version of Pistachio"

    // MARK: public operations

    /// Sets each value at the target. One result per value, in order.
    public func push(_ target: RemoteTarget, token rawToken: String, values: [NativeValue]) -> [Result<Void, NativeRemoteError>] {
        func all(_ e: NativeRemoteError) -> [Result<Void, NativeRemoteError>] { values.map { _ in .failure(e) } }
        let token: String
        do { token = try Self.checked(token: rawToken); try Self.check(target) } catch { return all(error as? NativeRemoteError ?? .network) }
        if let bad = values.first(where: { !Self.isVariableName($0.name) }) { return all(.invalidName(bad.name)) }
        switch target.service {
        case .vercel: return pushVercel(target, token, values)
        case .github: return pushGitHub(target, token, values)
        case .railway: return pushRailway(target, token, values)
        case .fly: return pushFly(target, token, values)
        case .cloudflare: return pushCloudflare(target, token, values)
        case .netlify: return pushNetlify(target, token, values)
        case .render: return pushRender(target, token, values)
        case .gitlab: return pushGitLab(target, token, values)
        case .ssh: return all(.invalidTarget("SSH has no API route"))   // `check` already refuses it
        }
    }

    /// Names at the target. Values that come back with them are dropped here. `variables`: GitHub's variables, not its
    /// secrets.
    public func names(_ target: RemoteTarget, token rawToken: String, variables: Bool = false) throws -> [String] {
        let token = try Self.checked(token: rawToken)
        try Self.check(target)
        switch target.service {
        case .vercel: return try namesVercel(target, token)
        case .github: return try namesGitHub(target, token, variables ? "variables" : "secrets")
        case .railway: return try namesRailway(target, token)
        case .fly: return try namesFly(target, token)
        case .cloudflare: return try namesCloudflare(target, token)
        case .netlify: return try namesNetlify(target, token)
        case .render: return try namesRender(target, token)
        case .gitlab: return try namesGitLab(target, token)
        case .ssh: throw NativeRemoteError.invalidTarget("SSH has no API route")   // `check` already refuses it
        }
    }

    /// The target's variables with their values, for `Broker.pull` only. Railway's come back as they're written there: a
    /// reference such as `${{Postgres.DATABASE_URL}}` is itself. `wanted` says which values are worth reading, where
    /// each one takes a request.
    func values(_ target: RemoteTarget, token rawToken: String, wanted: (String) -> Bool) throws -> RemoteValues {
        let token = try Self.checked(token: rawToken)
        try Self.check(target)
        switch target.service {
        case .railway: return RemoteValues(try Self.railwayValues(target) { try self.graphQL(token, $0, $1) })
        case .vercel:
            return try Self.vercelValues(target, wanted: wanted) { try Self.object(self.call(.vercel, self.url(.vercel, $0, query: $1), method: "GET", token: token).body) }
        case .github, .fly, .cloudflare, .netlify, .render, .gitlab, .ssh: throw NativeRemoteError.invalidTarget("\(target.service.label)'s values can't be brought in")
        }
    }

    /// The same read through the service's own tool, signed in as you.
    static func values(_ target: RemoteTarget, runner: RemoteRunner, wanted: (String) -> Bool) throws -> RemoteValues {
        switch target.service {
        case .railway: return RemoteValues(try railwayValues(target, runner: runner))
        case .vercel: return try vercelValues(target, runner: runner, wanted: wanted)
        case .github, .fly, .cloudflare, .netlify, .render, .gitlab, .ssh: throw NativeRemoteError.invalidTarget("\(target.service.label)'s values can't be brought in")
        }
    }

    /// Removes each name at the target, from its environment only. One result per name, in order. `variables`: GitHub's
    /// variables of those names, not its secrets.
    public func remove(_ target: RemoteTarget, token rawToken: String, names: [String], variables: Bool = false) -> [Result<Void, NativeRemoteError>] {
        func all(_ e: Error) -> [Result<Void, NativeRemoteError>] { names.map { _ in .failure(e as? NativeRemoteError ?? .network) } }
        do {
            let token = try Self.checked(token: rawToken)
            try Self.check(target)
            if let bad = names.first(where: { !Self.isVariableName($0) }) { throw NativeRemoteError.invalidName(bad) }
            let removal: (String) throws -> Void
            switch target.service {
            case .vercel: removal = try removalVercel(target, token)
            case .github: removal = try removalGitHub(target, token, variables ? "variables" : "secrets")
            case .railway: removal = try removalRailway(target, token)
            case .fly: removal = { try self.removeFly(target, token, $0) }
            case .netlify: removal = try removalNetlify(target, token)
            case .gitlab: removal = { _ = try self.call(.gitlab, try self.gitlabVariable(target, $0), method: "DELETE", token: token) }
            case .render: return untilRateLimited(names) { _ = try call(.render, try renderVariable(target, $0), method: "DELETE", token: token) }
            case .cloudflare:
                // One request, so one new version, whatever the number of names.
                try patchCloudflare(target, token, Dictionary(names.map { ($0, nil) }, uniquingKeysWith: { a, _ in a }))
                return names.map { _ in .success(()) }
            case .ssh: throw NativeRemoteError.invalidTarget("SSH has no API route")   // `check` already refuses it
            }
            return names.map { n in
                do { try removal(n); return .success(()) } catch { return .failure(error as? NativeRemoteError ?? .network) }
            }
        } catch { return all(error) }
    }

    // MARK: checks

    /// Each service's API host. Nothing else is contacted, whatever a link says.
    public static func host(_ service: RemoteTarget.Service) -> String {
        switch service {
        case .vercel: return "api.vercel.com"
        case .github: return "api.github.com"
        case .railway: return "backboard.railway.com"
        case .fly: return "api.machines.dev"
        case .cloudflare: return "api.cloudflare.com"
        case .netlify: return "api.netlify.com"
        case .render: return "api.render.com"
        case .gitlab: return "gitlab.com"
        // No API: a reserved name that never resolves, so nothing could be contacted even if a request were built.
        case .ssh: return "invalid.invalid"
        }
    }

    static func check(_ target: RemoteTarget) throws {
        if let problem = target.nativeProblem { throw NativeRemoteError.invalidTarget(problem) }
    }

    /// A header value can't carry a line break, so a token with one is refused rather than sent.
    static func checked(token: String) throws -> String {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0 == " " }) else { throw NativeRemoteError.badToken }
        return t
    }

    static func isVariableName(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first, !s.isEmpty, s.utf8.count <= 255 else { return false }
        func word(_ c: Unicode.Scalar) -> Bool { (c.value < 128) && (c == "_" || CharacterSet.alphanumerics.contains(c)) }
        return !CharacterSet.decimalDigits.contains(first) && s.unicodeScalars.allSatisfy(word)
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func encode(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "" }

    /// One path segment, percent-encoded; never empty, `.` or `..`.
    static func segment(_ s: String) throws -> String {
        guard !s.isEmpty, s != ".", s != "..", s.utf8.count <= 255 else { throw NativeRemoteError.invalidTarget("\"\(s.prefix(40))\" isn't a valid name here") }
        return encode(s)
    }

    func url(_ service: RemoteTarget.Service, _ segments: [String], query: [(String, String)] = []) throws -> URL {
        var s = "https://\(Self.host(service))/" + (try segments.map(Self.segment)).joined(separator: "/")
        if !query.isEmpty { s += "?" + query.map { "\(Self.encode($0.0))=\(Self.encode($0.1))" }.joined(separator: "&") }
        guard let url = URL(string: s) else { throw NativeRemoteError.invalidTarget("couldn't form the request") }
        return url
    }

    // MARK: sending

    /// One request with the token, checked against the allowlist, retried (at most `maxAttempts` tries) only after a
    /// rate limit or a 502/503/504. Returns the successful (2xx) response.
    func call(_ service: RemoteTarget.Service, _ url: URL, method: String, token: String, headers: [String: String] = [:],
              body: Data? = nil, sending values: [String] = []) throws -> NativeResponse {
        guard url.scheme == "https", url.host == Self.host(service), url.port == nil, url.user == nil else { throw NativeRemoteError.hostNotAllowed }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Pistachio", forHTTPHeaderField: "User-Agent")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }

        var attempt = 1
        while true {
            let response = try transport.send(request, maxBytes: Self.maxResponseBytes, timeout: Self.timeout)
            let failure: NativeRemoteError
            switch response.status {
            case 200..<300: return response
            case 401, 403: throw NativeRemoteError.unauthorized
            case 404: throw NativeRemoteError.notFound
            case 429: failure = .rateLimited
            case 502, 503, 504: failure = .unavailable(response.status)
            default: throw NativeRemoteError.rejected(status: response.status, code: Self.errorCode(response.body, excluding: values + [token]))
            }
            guard attempt < Self.maxAttempts else { throw failure }
            pause(min(response.retryAfter ?? Double(attempt), Self.maxPause))
            attempt += 1
        }
    }

    /// The service's short error code (Vercel's `error.code`, the number in Cloudflare's `errors` or Netlify's `code`,
    /// Render's `code`), only when it
    /// looks like one and isn't something that was sent (a service could echo a value as its "code"). Messages are never kept: they can echo what was sent.
    static func errorCode(_ body: Data, excluding sent: [String]) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        let number = ((json["errors"] as? [[String: Any]])?.first?["code"] as? Int ?? json["code"] as? Int).map(String.init)
        return ((json["error"] as? [String: Any])?["code"] as? String ?? json["code"] as? String ?? number).flatMap { safeCode($0, excluding: sent) }
    }

    static func safeCode(_ code: String, excluding sent: [String]) -> String? {
        guard (1...64).contains(code.count), code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-.".contains($0)) }) else { return nil }
        // Sent text of any length: a short value that happens to be inside a code is still caught by the broker's redaction.
        return sent.contains(where: { !$0.isEmpty && code.contains($0) }) ? nil : code
    }

    static func object(_ data: Data) throws -> [String: Any] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw NativeRemoteError.badResponse("not a JSON object") }
        return json
    }

    static func jsonBody(_ object: [String: Any]) throws -> Data {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { throw NativeRemoteError.badResponse("couldn't encode the request") }
        return data
    }

    /// Runs `body` for each item, four at a time, and returns the results in order. Throws the first item's error, and
    /// starts no more after one fails.
    private static func inParallel<T: Sendable, R: Sendable>(_ items: [T], _ body: @Sendable (T) throws -> R) throws -> [R] {
        let lock = NSLock()
        nonisolated(unsafe) var next = 0, results = [Result<R, Error>?](repeating: nil, count: items.count), failed = false
        DispatchQueue.concurrentPerform(iterations: min(4, items.count)) { _ in
            while let i = lock.withLock({ () -> Int? in
                guard next < items.count, !failed else { return nil }
                defer { next += 1 }
                return next
            }) {
                let r = Result { try body(items[i]) }
                lock.withLock { results[i] = r; if case .failure = r { failed = true } }
            }
        }
        for case .failure(let e)? in results { throw e }
        return try results.map { guard let r = $0 else { throw NativeRemoteError.network }; return try r.get() }
    }

    /// Runs `body` for each value, or reports one failure for all of them.
    private func each(_ values: [NativeValue], _ body: (NativeValue) throws -> Void) -> [Result<Void, NativeRemoteError>] {
        values.map { v in
            do { try body(v); return .success(()) } catch { return .failure(error as? NativeRemoteError ?? .network) }
        }
    }

    // MARK: Vercel

    private static func vercelQuery(_ t: RemoteTarget, upsert: Bool) -> [(String, String)] {
        var q: [(String, String)] = []
        if upsert { q.append(("upsert", "true")) }
        if let team = t.team, !team.isEmpty { q.append((team.hasPrefix("team_") ? "teamId" : "slug", team)) }
        return q
    }

    private func pushVercel(_ t: RemoteTarget, _ token: String, _ values: [NativeValue]) -> [Result<Void, NativeRemoteError>] {
        each(values) { v in
            let env = t.environment ?? ""
            // Sensitive values can't be read back from Vercel; development doesn't allow them.
            let type = !v.secret ? "plain" : (env == "development" ? "encrypted" : "sensitive")
            var body: [String: Any] = ["key": v.name, "value": v.value, "type": type, "target": [env]]
            if let b = t.branch, !b.isEmpty { body["gitBranch"] = b }
            let r = try call(.vercel, try url(.vercel, ["v10", "projects", t.project ?? "", "env"], query: Self.vercelQuery(t, upsert: true)),
                             method: "POST", token: token, body: try Self.jsonBody(body), sending: [v.value])
            guard r.status == 200 || r.status == 201 else { throw NativeRemoteError.badResponse("HTTP \(r.status)") }
            let json = try Self.object(r.body)
            guard let failed = json["failed"] as? [Any] else { throw NativeRemoteError.badResponse("no failed list") }
            if let first = failed.first {
                let code = ((first as? [String: Any])?["error"] as? [String: Any])?["code"] as? String
                throw NativeRemoteError.rejected(status: r.status, code: code.flatMap { Self.safeCode($0, excluding: [v.value, token]) })
            }
        }
    }

    private func namesVercel(_ t: RemoteTarget, _ token: String) throws -> [String] {
        Array(Set(try entriesVercel(t, token).map(\.key))).sorted()
    }

    /// Deleting a variable's record removes it from every environment it covers, so one that also covers another is
    /// left for its owner to split.
    private func removalVercel(_ t: RemoteTarget, _ token: String) throws -> (String) throws -> Void {
        let entries = try entriesVercel(t, token)
        return { name in
            let found = entries.filter { $0.key == name }
            guard let entry = found.first else { throw NativeRemoteError.notFound }
            guard found.count == 1, let id = entry.id, !id.isEmpty else { throw NativeRemoteError.badResponse("no single variable with that name") }
            guard entry.others.isEmpty else {
                throw NativeRemoteError.invalidTarget("on Vercel it's one variable shared with \(entry.others.joined(separator: ", ")); change it there")
            }
            let r = try call(.vercel, try url(.vercel, ["v9", "projects", t.project ?? "", "env", id], query: Self.vercelQuery(t, upsert: false)),
                             method: "DELETE", token: token)
            guard r.status == 200 else { throw NativeRemoteError.badResponse("HTTP \(r.status)") }
        }
    }

    private struct VercelEntry {
        var key: String
        var id: String?
        var type: String?
        var value: String?
        /// The other environments it covers.
        var others: [String]
    }

    private func entriesVercel(_ t: RemoteTarget, _ token: String) throws -> [VercelEntry] {
        let r = try call(.vercel, try url(.vercel, ["v10", "projects", t.project ?? "", "env"], query: Self.vercelListQuery(t)), method: "GET", token: token)
        return try Self.entriesVercel(t, try Self.object(r.body))
    }

    private static func vercelListQuery(_ t: RemoteTarget) -> [(String, String)] {
        vercelQuery(t, upsert: false) + ((t.branch ?? "").isEmpty ? [] : [("gitBranch", t.branch ?? "")])
    }

    /// The variables of the link's environment and branch.
    private static func entriesVercel(_ t: RemoteTarget, _ json: [String: Any]) throws -> [VercelEntry] {
        guard let envs = json["envs"] as? [[String: Any]] else { throw NativeRemoteError.badResponse("no envs list") }
        if let next = (json["pagination"] as? [String: Any])?["next"], !(next is NSNull) { throw NativeRemoteError.badResponse("more than one page of variables") }
        let env = t.environment ?? ""
        var out: [VercelEntry] = []
        for e in envs {
            guard let key = e["key"] as? String else { throw NativeRemoteError.badResponse("a variable without a key") }
            let targets = (e["target"] as? [String]) ?? (e["target"] as? String).map { [$0] } ?? []
            guard targets.contains(env) else { continue }
            // A branch link sees that branch's variables; without one, the ones that apply to every branch.
            if ((e["gitBranch"] as? String) ?? "") == (t.branch ?? "") {
                let custom = (e["customEnvironmentIds"] as? [String]) ?? []
                let known = ["development", "preview", "production"]
                out.append(VercelEntry(key: key, id: e["id"] as? String, type: e["type"] as? String, value: e["value"] as? String,
                                       others: targets.filter { $0 != env }.map { known.contains($0) ? $0 : "another environment" }
                                           + (custom.isEmpty ? [] : ["a custom environment"])))
            }
        }
        return out
    }

    /// Sends a GET to Vercel's API (path segments, query) and returns the JSON object.
    typealias VercelGet = @Sendable (_ path: [String], _ query: [(String, String)]) throws -> [String: Any]

    /// The list gives a value that Vercel encrypts as ciphertext, not as itself, so each of those is asked for by its ID
    /// and kept only when Vercel says it's decrypted.
    private static func vercelValues(_ t: RemoteTarget, wanted: (String) -> Bool, _ get: VercelGet) throws -> RemoteValues {
        let project = ["projects", t.project ?? "", "env"]
        let json = try get(["v10"] + project, vercelListQuery(t))
        let entries = try entriesVercel(t, json)
        var out = RemoteValues(names: Set(entries.map(\.key))), encrypted: [(name: String, id: String)] = []
        let sensitive = "sensitive: Vercel never gives it back"
        for (name, found) in Dictionary(grouping: entries, by: \.key).sorted(by: { $0.key < $1.key }) where wanted(name) {
            guard found.count == 1, let e = found.first else { out.unreadable[name] = "Vercel has more than one with this name"; continue }
            switch e.type {
            case "sensitive": out.unreadable[name] = sensitive
            case "system": out.unreadable[name] = "Vercel fills this in"
            case "secret": out.unreadable[name] = "an old Vercel secret, which can't be read back"
            case "plain":
                guard let v = e.value else { throw NativeRemoteError.badResponse("a plain variable without a value") }
                out.values[name] = v
            case "encrypted":
                guard let id = e.id, !id.isEmpty else { throw NativeRemoteError.badResponse("a variable without an ID") }
                encrypted.append((name, id))
            default: throw NativeRemoteError.badResponse("a variable of an unknown type")
            }
        }
        // Nil: it was made sensitive since the list.
        let read = try inParallel(encrypted) { name, id -> String? in
            let one = try get(["v1"] + project + [id], vercelQuery(t, upsert: false))
            guard one["key"] as? String == name else { throw NativeRemoteError.badResponse("another variable than the one asked for") }
            if one["type"] as? String == "sensitive" { return nil }
            guard one["decrypted"] as? Bool == true, let v = one["value"] as? String else { throw NativeRemoteError.badResponse("a value that isn't decrypted") }
            return v
        }
        for (e, v) in zip(encrypted, read) { if let v { out.values[e.name] = v } else { out.unreadable[e.name] = sensitive } }
        if t.environment == "production", let hidden = json["hiddenProductionEnvCount"] as? Int, hidden > 0 {
            out.names.insert("(\(hidden) more)")
            out.unreadable["(\(hidden) more)"] = "Vercel hides them from your role"
        }
        return out
    }

    /// `vercel api` came in 50.5. A tool without it would take `api` for a folder to deploy, so its version is checked first.
    static let vercelToolMajor = 51

    /// The same read through Vercel's own tool. `vercel env ls --json` can't be used: it gives ciphertext. `vercel env pull`
    /// would write the values to a file.
    private static func vercelValues(_ target: RemoteTarget, runner: RemoteRunner, wanted: (String) -> Bool) throws -> RemoteValues {
        var t = target
        func run(_ args: [String]) throws -> String {
            let r = runner.run(RemoteCommand(tool: "vercel", args: args, stdin: nil, directory: t.directory), timeout: 60)
            guard r.stdout.utf8.count <= maxResponseBytes else { throw NativeRemoteError.tooLarge }
            // Standard output can hold values, so an error only ever quotes standard error.
            guard r.status == 0 else { throw NativeRemoteError.invalidTarget(Broker.toolError(r, target, quotingOutput: false)) }
            return r.stdout
        }
        let version = try run(["--version"]).split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
        guard let major = version.split(separator: ".").first.flatMap({ Int($0) }), major >= vercelToolMajor else {
            throw NativeRemoteError.invalidTarget("this needs Vercel's tool at version \(vercelToolMajor) or later (vercel upgrade), or a link with a token item")
        }
        if (t.project ?? "").isEmpty {
            // The folder decides, so the project it's linked to is read from the file `vercel link` made.
            let file = URL(fileURLWithPath: ((t.directory ?? "") as NSString).expandingTildeInPath).appendingPathComponent(".vercel/project.json")
            guard let json = (try? Data(contentsOf: file)).flatMap({ try? object($0) }), let id = json["projectId"] as? String, id.hasPrefix("prj_") else {
                throw NativeRemoteError.invalidTarget("couldn't tell which project the linked folder is for; link again with project=NAME")
            }
            t.project = id
            if let org = json["orgId"] as? String, org.hasPrefix("team_") { t.team = org }
        }
        return try vercelValues(t, wanted: wanted) { path, query in
            var p = "/" + (try path.map(segment)).joined(separator: "/")
            if !query.isEmpty { p += "?" + query.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&") }
            return try object(Data(run(["api", p, "--raw"]).utf8))
        }
    }

    // MARK: GitHub Actions

    private static let githubHeaders = ["Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2026-03-10"]

    /// `/repos/{owner}/{repo}/actions` or `/repos/{owner}/{repo}/environments/{env}`, as path segments.
    private func githubBase(_ t: RemoteTarget) throws -> [String] {
        let parts = (t.repo ?? "").split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { throw NativeRemoteError.invalidTarget("GitHub needs a repository as owner/repo") }
        for p in parts where p.isEmpty || !p.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }) {
            throw NativeRemoteError.invalidTarget("\"\(p.prefix(40))\" isn't a valid owner or repository name")
        }
        var base = ["repos", parts[0], parts[1]]
        if let e = t.environment, !e.isEmpty { base += ["environments", e] } else { base.append("actions") }
        return base
    }

    static func isGitHubSecretName(_ s: String) -> Bool { isVariableName(s) && !s.uppercased().hasPrefix("GITHUB_") }

    private func pushGitHub(_ t: RemoteTarget, _ token: String, _ values: [NativeValue]) -> [Result<Void, NativeRemoteError>] {
        guard let seal else { return values.map { _ in .failure(.invalidTarget(Self.githubUnavailable)) } }
        let base: [String]
        do {
            base = try githubBase(t)
            if let bad = values.first(where: { !Self.isGitHubSecretName($0.name) }) { throw NativeRemoteError.invalidName(bad.name) }
        } catch { return values.map { _ in .failure(error as? NativeRemoteError ?? .network) } }
        let secrets = values.filter { !t.sendsAsVariable(secret: $0.secret) }
        var sealed = (secrets.isEmpty ? [] : pushGitHubSecrets(base, token, secrets, seal)).makeIterator()
        return values.map { v in
            t.sendsAsVariable(secret: v.secret) ? each([v]) { try setGitHubVariable(base, token, $0) }[0] : sealed.next()!
        }
    }

    /// Updates a variable, or creates it when there's none: GitHub has no one call for both.
    private func setGitHubVariable(_ base: [String], _ token: String, _ v: NativeValue) throws {
        let body = try Self.jsonBody(["name": v.name, "value": v.value])
        do {
            let r = try call(.github, try url(.github, base + ["variables", v.name]), method: "PATCH", token: token, headers: Self.githubHeaders, body: body, sending: [v.value])
            guard r.status == 204 else { throw NativeRemoteError.badResponse("HTTP \(r.status)") }
        } catch NativeRemoteError.notFound {
            let r = try call(.github, try url(.github, base + ["variables"]), method: "POST", token: token, headers: Self.githubHeaders, body: body, sending: [v.value])
            guard r.status == 201 else { throw NativeRemoteError.badResponse("HTTP \(r.status)") }
        }
    }

    private func pushGitHubSecrets(_ base: [String], _ token: String, _ values: [NativeValue], _ seal: Seal) -> [Result<Void, NativeRemoteError>] {
        let keyID: String, publicKey: [UInt8]
        do {
            let r = try call(.github, try url(.github, base + ["secrets", "public-key"]), method: "GET", token: token, headers: Self.githubHeaders)
            let json = try Self.object(r.body)
            guard let id = json["key_id"] as? String, !id.isEmpty, let key = json["key"] as? String,
                  let raw = Data(base64Encoded: key), raw.count == 32 else { throw NativeRemoteError.badResponse("no usable public key") }
            keyID = id
            publicKey = Array(raw)
        } catch { return values.map { _ in .failure(error as? NativeRemoteError ?? .network) } }
        return each(values) { v in
            let sealed: [UInt8]
            do { sealed = try seal(Array(v.value.utf8), publicKey) } catch { throw NativeRemoteError.badResponse("unusable public key") }
            let body = try Self.jsonBody(["encrypted_value": Data(sealed).base64EncodedString(), "key_id": keyID])
            let r = try call(.github, try url(.github, base + ["secrets", v.name]), method: "PUT", token: token, headers: Self.githubHeaders, body: body, sending: [v.value])
            guard r.status == 201 || r.status == 204 else { throw NativeRemoteError.badResponse("HTTP \(r.status)") }
        }
    }

    /// `store`: `secrets` or `variables`.
    private func removalGitHub(_ t: RemoteTarget, _ token: String, _ store: String) throws -> (String) throws -> Void {
        let base = try githubBase(t)
        return { name in
            let r = try call(.github, try url(.github, base + [store, name]), method: "DELETE", token: token, headers: Self.githubHeaders)
            guard r.status == 204 else { throw NativeRemoteError.badResponse("HTTP \(r.status)") }
        }
    }

    /// `store`: `secrets` or `variables`. A variable comes with its value, up to 48 KB, so those come ten at a time to
    /// stay under the size cap. A repository holds at most 500.
    private func namesGitHub(_ t: RemoteTarget, _ token: String, _ store: String) throws -> [String] {
        let base = try githubBase(t)
        var out: [String] = []
        for page in 1...(store == "variables" ? 60 : 20) {
            let r = try call(.github, try url(.github, base + [store], query: [("per_page", store == "variables" ? "10" : "100"), ("page", String(page))]),
                             method: "GET", token: token, headers: Self.githubHeaders)
            let json = try Self.object(r.body)
            guard let total = json["total_count"] as? Int, let rows = json[store] as? [[String: Any]] else { throw NativeRemoteError.badResponse("no \(store) list") }
            let names = try rows.map { row -> String in
                guard let n = row["name"] as? String else { throw NativeRemoteError.badResponse("a secret without a name") }
                return n
            }
            out += names
            if out.count >= total || names.isEmpty { return Array(Set(out)).sorted() }
        }
        throw NativeRemoteError.badResponse("more \(store) than expected")
    }

    // MARK: Railway

    private static let railwayURL = "https://backboard.railway.com/graphql/v2"

    /// A GraphQL call. Railway can answer 200 with `errors`; that's a failure, and the messages aren't kept.
    private func graphQL(_ token: String, _ query: String, _ variables: [String: Any], sending: [String] = []) throws -> [String: Any] {
        guard let url = URL(string: Self.railwayURL) else { throw NativeRemoteError.hostNotAllowed }
        let r = try call(.railway, url, method: "POST", token: token, body: try Self.jsonBody(["query": query, "variables": variables]), sending: sending)
        return try Self.graphQLData(try Self.object(r.body), status: r.status)
    }

    /// `data` from a GraphQL answer, whether it came from the API or through `railway api`.
    private static func graphQLData(_ json: [String: Any], status: Int) throws -> [String: Any] {
        if let errors = json["errors"] as? [Any], !errors.isEmpty {
            let text = errors.compactMap { ($0 as? [String: Any])?["message"] as? String }.joined(separator: " ").lowercased()
            if text.contains("not authorized") || text.contains("unauthorized") || text.contains("unauthenticated") { throw NativeRemoteError.unauthorized }
            if text.contains("not found") { throw NativeRemoteError.notFound }
            throw NativeRemoteError.rejected(status: status, code: "graphql_error")
        }
        guard let data = json["data"] as? [String: Any] else { throw NativeRemoteError.badResponse("no data") }
        return data
    }

    /// The project's environment and service IDs for the names (or IDs) a link holds.
    private func railwayIDs(_ t: RemoteTarget, _ token: String, needService: Bool) throws -> (project: String, environment: String, service: String?) {
        try Self.railwayIDs(t, needService: needService) { try self.graphQL(token, $0, $1) }
    }

    /// Sends a GraphQL query with its variables and returns `data`.
    typealias RailwayQuery = (_ query: String, _ variables: [String: Any]) throws -> [String: Any]

    private static func railwayIDs(_ t: RemoteTarget, needService: Bool, _ ask: RailwayQuery) throws -> (project: String, environment: String, service: String?) {
        let project = t.project ?? ""
        let data = try ask("""
            query project($id: String!) { project(id: $id) { id environments { edges { node { id name } } } services { edges { node { id name } } } } }
            """, ["id": project])
        guard let p = data["project"] as? [String: Any] else { throw NativeRemoteError.notFound }
        func find(_ key: String, _ wanted: String, _ what: String) throws -> String {
            guard let edges = (p[key] as? [String: Any])?["edges"] as? [[String: Any]] else { throw NativeRemoteError.badResponse("no \(what) list") }
            let nodes = edges.compactMap { $0["node"] as? [String: Any] }.compactMap { n -> (String, String)? in
                guard let id = n["id"] as? String, let name = n["name"] as? String else { return nil }
                return (id, name)
            }
            if let byID = nodes.first(where: { $0.0 == wanted }) { return byID.0 }
            let byName = nodes.filter { $0.1 == wanted }
            guard byName.count == 1 else {
                throw NativeRemoteError.invalidTarget(byName.isEmpty ? "Railway has no \(what) named \"\(wanted.prefix(40))\" in this project" : "more than one Railway \(what) is named \"\(wanted.prefix(40))\"; use its ID")
            }
            return byName[0].0
        }
        return (project, try find("environments", t.environment ?? "", "environment"), needService ? try find("services", t.serviceName ?? "", "service") : nil)
    }

    private func pushRailway(_ t: RemoteTarget, _ token: String, _ values: [NativeValue]) -> [Result<Void, NativeRemoteError>] {
        let ids: (project: String, environment: String, service: String?)
        do { ids = try railwayIDs(t, token, needService: true) } catch { return values.map { _ in .failure(error as? NativeRemoteError ?? .network) } }
        return each(values) { v in
            // skipDeploys: setting a variable on Railway starts a deploy otherwise.
            let input: [String: Any] = ["projectId": ids.project, "environmentId": ids.environment, "serviceId": ids.service ?? "",
                                        "name": v.name, "value": v.value, "skipDeploys": true]
            let data = try graphQL(token, "mutation variableUpsert($input: VariableUpsertInput!) { variableUpsert(input: $input) }", ["input": input], sending: [v.value])
            guard let ok = data["variableUpsert"] as? Bool, ok else { throw NativeRemoteError.badResponse("variableUpsert wasn't true") }
        }
    }

    /// `VariableDeleteInput` has no `skipDeploys`, so Railway may redeploy (`RemoteTarget.removalEffect`).
    private func removalRailway(_ t: RemoteTarget, _ token: String) throws -> (String) throws -> Void {
        let ids = try railwayIDs(t, token, needService: true)
        return { name in
            let input: [String: Any] = ["projectId": ids.project, "environmentId": ids.environment, "serviceId": ids.service ?? "", "name": name]
            let data = try graphQL(token, "mutation variableDelete($input: VariableDeleteInput!) { variableDelete(input: $input) }", ["input": input])
            guard let ok = data["variableDelete"] as? Bool, ok else { throw NativeRemoteError.badResponse("variableDelete wasn't true") }
        }
    }

    private func namesRailway(_ t: RemoteTarget, _ token: String) throws -> [String] {
        let ids = try railwayIDs(t, token, needService: true)
        let data = try graphQL(token, """
            query variables($projectId: String!, $environmentId: String!, $serviceId: String) { variables(projectId: $projectId, environmentId: $environmentId, serviceId: $serviceId) }
            """, ["projectId": ids.project, "environmentId": ids.environment, "serviceId": ids.service ?? ""])
        // A map of NAME: value. Only the names are kept.
        guard let map = data["variables"] as? [String: Any] else { throw NativeRemoteError.badResponse("no variables map") }
        return map.keys.sorted()
    }

    private static func railwayValues(_ t: RemoteTarget, _ ask: RailwayQuery) throws -> [String: String] {
        let ids = try railwayIDs(t, needService: true, ask)
        // Without `unrendered`, a reference comes back as another service's value, with nothing to tell it apart.
        let data = try ask("""
            query variables($projectId: String!, $environmentId: String!, $serviceId: String) { variables(projectId: $projectId, environmentId: $environmentId, serviceId: $serviceId, unrendered: true) }
            """, ["projectId": ids.project, "environmentId": ids.environment, "serviceId": ids.service ?? ""])
        guard let map = data["variables"] as? [String: Any] else { throw NativeRemoteError.badResponse("no variables map") }
        return try map.mapValues {
            guard let v = $0 as? String else { throw NativeRemoteError.badResponse("a value isn't text") }
            return v
        }
    }

    /// The same read through Railway's own tool, signed in as you. `railway variable list` can't be used: it fills
    /// references in. The query goes on standard input and its arguments hold only IDs and names.
    static func railwayValues(_ target: RemoteTarget, runner: RemoteRunner) throws -> [String: String] {
        var t = target
        func run(_ args: [String], stdin: String? = nil) throws -> (status: Int32, json: [String: Any]) {
            let r = runner.run(RemoteCommand(tool: "railway", args: args, stdin: stdin, directory: t.directory), timeout: 60)
            guard r.stdout.utf8.count <= maxResponseBytes else { throw NativeRemoteError.tooLarge }
            // Standard output can hold values, so an error only ever quotes standard error.
            if let json = try? object(Data(r.stdout.utf8)) { return (r.status, json) }
            if r.stderr.contains("unrecognized subcommand") || r.stderr.contains("unexpected argument") {
                throw NativeRemoteError.invalidTarget("this needs a newer Railway tool (railway upgrade), or a link with a token item")
            }
            throw r.status == 0 ? NativeRemoteError.badResponse("not JSON") : NativeRemoteError.invalidTarget(Broker.toolError(r, target, quotingOutput: false))
        }
        if (t.project ?? "").isEmpty {
            // The folder decides, so the project it's linked to is looked up.
            let status = try run(["status", "--json"])
            guard status.status == 0, let id = status.json["id"] as? String, UUID(uuidString: id) != nil else {
                throw NativeRemoteError.invalidTarget("couldn't tell which project the linked folder is for; link again with project=ID")
            }
            t.project = id
        }
        return try railwayValues(t) { query, variables in
            let r = try run(["api", "--compact", "--variables", String(decoding: jsonBody(variables), as: UTF8.self)], stdin: query)
            let data = try graphQLData(r.json, status: Int(r.status))
            guard r.status == 0 else { throw NativeRemoteError.badResponse("exit status \(r.status)") }
            return data
        }
    }

    // MARK: Fly

    private func pushFly(_ t: RemoteTarget, _ token: String, _ values: [NativeValue]) -> [Result<Void, NativeRemoteError>] {
        func fail(_ e: Error) -> [Result<Void, NativeRemoteError>] { values.map { _ in .failure(e as? NativeRemoteError ?? .network) } }
        do {
            // One request carries every value; Fly stages them, so nothing is deployed.
            var map: [String: String] = [:]
            for v in values { map[v.name] = v.value }
            let r = try call(.fly, try url(.fly, ["v1", "apps", t.app ?? "", "secrets"]), method: "POST", token: token, body: try Self.jsonBody(["values": map]), sending: Array(map.values))
            guard r.status == 200 else { throw NativeRemoteError.badResponse("HTTP \(r.status)") }
            let json = try Self.object(r.body)
            guard json["version"] is NSNumber, let echoed = json["secrets"] as? [[String: Any]] else { throw NativeRemoteError.badResponse("no version and secrets") }
            // The response repeats the values; only the names are looked at.
            let names = Set(echoed.compactMap { $0["name"] as? String })
            guard Set(map.keys).isSubset(of: names) else { throw NativeRemoteError.badResponse("not every secret was set") }
            return values.map { _ in .success(()) }
        } catch { return fail(error) }
    }

    private func removeFly(_ t: RemoteTarget, _ token: String, _ name: String) throws {
        let r = try call(.fly, try url(.fly, ["v1", "apps", t.app ?? "", "secrets", name]), method: "DELETE", token: token)
        guard r.status == 200, try Self.object(r.body)["version"] is NSNumber else { throw NativeRemoteError.badResponse("no version") }
    }

    private func namesFly(_ t: RemoteTarget, _ token: String) throws -> [String] {
        let r = try call(.fly, try url(.fly, ["v1", "apps", t.app ?? "", "secrets"]), method: "GET", token: token)
        guard let rows = try Self.object(r.body)["secrets"] as? [[String: Any]] else { throw NativeRemoteError.badResponse("no secrets list") }
        return try rows.map { row in
            guard let n = row["name"] as? String else { throw NativeRemoteError.badResponse("a secret without a name") }
            return n
        }.sorted()
    }

    // MARK: Cloudflare

    private func latestCloudflare(_ t: RemoteTarget) throws -> URL {
        try url(.cloudflare, ["client", "v4", "accounts", t.account ?? "", "workers", "workers", t.app ?? "", "versions", "latest"])
    }

    /// The names of a version's secrets. It also lists the Worker's other bindings, some with values, which are dropped.
    private func secretsCloudflare(_ response: NativeResponse) throws -> Set<String> {
        let json = try Self.object(response.body)
        guard json["success"] as? Bool == true, let version = json["result"] as? [String: Any], version["id"] is String,
              let bindings = version["bindings"] as? [[String: Any]] else { throw NativeRemoteError.badResponse("no version and bindings") }
        return Set(try bindings.filter { $0["type"] as? String == "secret_text" }.map { b in
            guard let n = b["name"] as? String else { throw NativeRemoteError.badResponse("a secret without a name") }
            return n
        })
    }

    /// Sets these secrets, or removes the ones with no value, in one new version made from the Worker's latest. Without
    /// `deploy=true` the version isn't deployed. (`/secrets`, the older endpoint, deploys at once.)
    private func patchCloudflare(_ t: RemoteTarget, _ token: String, _ values: [String: String?]) throws {
        let env = values.mapValues { v -> Any in v.map { ["type": "secret_text", "text": $0] } ?? NSNull() }
        let r: NativeResponse
        do {
            r = try call(.cloudflare, try latestCloudflare(t), method: "PATCH", token: token, headers: ["Content-Type": "application/merge-patch+json"],
                         body: try Self.jsonBody(["env": env]), sending: values.values.compactMap { $0 })
        } catch NativeRemoteError.rejected(_, "10222") {
            throw NativeRemoteError.invalidTarget("the Worker has no uploaded version yet; deploy it once first")
        }
        guard r.status == 200 else { throw NativeRemoteError.badResponse("HTTP \(r.status)") }
        let there = try secretsCloudflare(r)
        guard values.allSatisfy({ there.contains($0.key) == ($0.value != nil) }) else { throw NativeRemoteError.badResponse("the new version doesn't have every change") }
    }

    /// Everything goes as a secret, plain settings too: a deploy from a Wrangler config replaces plain variables with
    /// the config's own, and keeps secrets.
    private func pushCloudflare(_ t: RemoteTarget, _ token: String, _ values: [NativeValue]) -> [Result<Void, NativeRemoteError>] {
        guard !values.isEmpty else { return [] }
        do {
            try patchCloudflare(t, token, Dictionary(values.map { ($0.name, $0.value) }, uniquingKeysWith: { _, b in b }))
            return values.map { _ in .success(()) }
        } catch { return values.map { _ in .failure(error as? NativeRemoteError ?? .network) } }
    }

    private func namesCloudflare(_ t: RemoteTarget, _ token: String) throws -> [String] {
        try secretsCloudflare(try call(.cloudflare, try latestCloudflare(t), method: "GET", token: token)).sorted()
    }

    // MARK: Netlify

    private struct NetlifyVariable {
        var key: String
        var values: [(id: String?, context: String, branch: String?)]
    }

    /// The deploy context a link's values are for. A branch's own values are in the context `branch`, with its name.
    private func netlifyContext(_ t: RemoteTarget) -> (context: String, branch: String?) {
        if let b = t.branch, !b.isEmpty { return ("branch", b) }
        return (t.environment ?? "", nil)
    }

    /// The project's own variables, not its team's shared ones. `path` and `query` start every request about them.
    private func openNetlify(_ t: RemoteTarget, _ token: String) throws -> (path: [String], query: [(String, String)], variables: [NetlifyVariable]) {
        let site = try Self.object(try call(.netlify, try url(.netlify, ["api", "v1", "sites", t.project ?? ""]), method: "GET", token: token).body)
        guard let id = site["id"] as? String, let account = site["account_id"] as? String, !id.isEmpty, !account.isEmpty else {
            throw NativeRemoteError.badResponse("no project and account ID")
        }
        let path = ["api", "v1", "accounts", account, "env"], query = [("site_id", id)]
        let r = try call(.netlify, try url(.netlify, path, query: query), method: "GET", token: token)
        guard let rows = try? JSONSerialization.jsonObject(with: r.body) as? [[String: Any]] else { throw NativeRemoteError.badResponse("no list of variables") }
        return (path, query, try rows.map(netlifyVariable))
    }

    /// One variable, without its values, which Netlify also returns.
    private func netlifyVariable(_ row: [String: Any]) throws -> NetlifyVariable {
        guard let key = row["key"] as? String, let values = row["values"] as? [[String: Any]] else { throw NativeRemoteError.badResponse("a variable without a key and values") }
        return NetlifyVariable(key: key, values: try values.map { v in
            guard let context = v["context"] as? String else { throw NativeRemoteError.badResponse("a value without a context") }
            return (v["id"] as? String, context, v["context_parameter"] as? String)
        })
    }

    /// Creates each variable with a value for the link's context only, or sets that context's value on one that's there,
    /// leaving its other contexts and its own secret setting alone. A secret can't have the post-processing scope.
    private func pushNetlify(_ t: RemoteTarget, _ token: String, _ values: [NativeValue]) -> [Result<Void, NativeRemoteError>] {
        guard !values.isEmpty else { return [] }
        do {
            let (path, query, variables) = try openNetlify(t, token)
            let there = Set(variables.map(\.key)), (context, branch) = netlifyContext(t)
            return each(values) { v in
                var value = ["context": context, "value": v.value]
                if let branch { value["context_parameter"] = branch }
                let row: [String: Any]?
                if there.contains(v.name) {
                    let r = try call(.netlify, try url(.netlify, path + [v.name], query: query), method: "PATCH", token: token,
                                     body: try Self.jsonBody(value), sending: [v.value])
                    row = try Self.object(r.body)
                } else {
                    let new: [String: Any] = ["key": v.name, "is_secret": v.secret, "values": [value],
                                              "scopes": ["builds", "functions", "runtime"] + (v.secret ? [] : ["post-processing"])]
                    guard let body = try? JSONSerialization.data(withJSONObject: [new], options: [.sortedKeys]) else { throw NativeRemoteError.badResponse("couldn't encode the request") }
                    let r = try call(.netlify, try url(.netlify, path, query: query), method: "POST", token: token, body: body, sending: [v.value])
                    row = (try? JSONSerialization.jsonObject(with: r.body) as? [[String: Any]])?.first { $0["key"] as? String == v.name }
                }
                guard let row, case let now = try netlifyVariable(row), now.key == v.name,
                      now.values.contains(where: { $0.context == context && (branch == nil || $0.branch == branch) }) else {
                    throw NativeRemoteError.badResponse("the variable doesn't have the new value")
                }
            }
        } catch { return values.map { _ in .failure(error as? NativeRemoteError ?? .network) } }
    }

    /// The names that have a value in the link's context, including one value shared by every context.
    private func namesNetlify(_ t: RemoteTarget, _ token: String) throws -> [String] {
        let (context, branch) = netlifyContext(t)
        return try openNetlify(t, token).variables.filter { v in
            v.values.contains { $0.context == "all" || ($0.context == context && (branch == nil || $0.branch == branch)) }
        }.map(\.key).sorted()
    }

    /// Removes the link's context's value and leaves the other contexts'. One value shared by every context is left for
    /// its owner to split.
    private func removalNetlify(_ t: RemoteTarget, _ token: String) throws -> (String) throws -> Void {
        let (path, query, variables) = try openNetlify(t, token), (context, branch) = netlifyContext(t)
        return { name in
            guard let variable = variables.first(where: { $0.key == name }) else { throw NativeRemoteError.notFound }
            guard !variable.values.contains(where: { $0.context == "all" }) else {
                throw NativeRemoteError.invalidTarget("on Netlify it's one value for every deploy context; change it there")
            }
            let found = variable.values.filter { $0.context == context && (branch == nil || $0.branch == branch) }
            guard !found.isEmpty else { throw NativeRemoteError.notFound }
            guard found.count == 1, let id = found[0].id, !id.isEmpty else { throw NativeRemoteError.badResponse("no single value in that context") }
            _ = try call(.netlify, try url(.netlify, path + [name, "value", id], query: query), method: "DELETE", token: token)
        }
    }

    // MARK: Render

    private func renderVariable(_ t: RemoteTarget, _ name: String) throws -> URL {
        try url(.render, ["v1", "services", t.serviceName ?? "", "env-vars", name])
    }

    /// Render allows about 30 changes a minute, so once it refuses one, the rest aren't tried: each would only wait and fail.
    private func untilRateLimited<T>(_ items: [T], _ body: (T) throws -> Void) -> [Result<Void, NativeRemoteError>] {
        var limited = false
        return items.map { item in
            if limited { return .failure(.rateLimited) }
            do { try body(item); return .success(()) } catch {
                let e = error as? NativeRemoteError ?? .network
                limited = e == .rateLimited
                return .failure(e)
            }
        }
    }

    /// One request per variable. `PUT …/env-vars` takes them all at once but removes every variable it isn't given.
    private func pushRender(_ t: RemoteTarget, _ token: String, _ values: [NativeValue]) -> [Result<Void, NativeRemoteError>] {
        untilRateLimited(values) { v in
            let r = try call(.render, try renderVariable(t, v.name), method: "PUT", token: token, body: try Self.jsonBody(["value": v.value]), sending: [v.value])
            guard try Self.object(r.body)["key"] as? String == v.name else { throw NativeRemoteError.badResponse("not the variable that was sent") }
        }
    }

    /// The service's own variables, not a linked environment group's. Their values come back too, and are dropped.
    private func namesRender(_ t: RemoteTarget, _ token: String) throws -> [String] {
        let size = 100
        var names: Set<String> = [], cursor: String?
        for _ in 0..<20 {
            let query = [("limit", String(size))] + (cursor.map { [("cursor", $0)] } ?? [])
            let r = try call(.render, try url(.render, ["v1", "services", t.serviceName ?? "", "env-vars"], query: query), method: "GET", token: token)
            guard let rows = try? JSONSerialization.jsonObject(with: r.body) as? [[String: Any]] else { throw NativeRemoteError.badResponse("no list of variables") }
            for row in rows {
                guard let key = (row["envVar"] as? [String: Any])?["key"] as? String else { throw NativeRemoteError.badResponse("a variable without a key") }
                names.insert(key)
            }
            if rows.count < size { return names.sorted() }
            guard let next = rows.last?["cursor"] as? String, !next.isEmpty, next != cursor else { throw NativeRemoteError.badResponse("no next page") }
            cursor = next
        }
        throw NativeRemoteError.badResponse("more than 2,000 variables")
    }

    // MARK: GitLab

    /// One variable in the link's scope. GitLab keeps a name once per scope, so every request says which.
    private func gitlabVariable(_ t: RemoteTarget, _ name: String) throws -> URL {
        try url(.gitlab, ["api", "v4", "projects", t.project ?? "", "variables", name], query: [("filter[environment_scope]", t.gitlabScope)])
    }

    /// Creates each variable, or updates the one in the link's scope. Secrets are always masked in job logs, and hidden in
    /// the settings when new (GitLab can't hide one later). `raw`: a `$` in a value stays as it is. A variable already
    /// there stays protected, or a file, if it was.
    private func pushGitLab(_ t: RemoteTarget, _ token: String, _ values: [NativeValue]) -> [Result<Void, NativeRemoteError>] {
        guard !values.isEmpty else { return [] }
        let there: Set<String>
        do { there = Set(try namesGitLab(t, token)) } catch { return values.map { _ in .failure(error as? NativeRemoteError ?? .network) } }
        return each(values) { v in
            guard !v.secret || RemoteTarget.gitlabCanMask(v.value) else { throw NativeRemoteError.invalidTarget("GitLab can't mask this value") }
            var body: [String: Any] = ["value": v.value, "raw": true]
            let r: NativeResponse
            if there.contains(v.name) {
                if v.secret { body["masked"] = true }
                r = try call(.gitlab, try gitlabVariable(t, v.name), method: "PUT", token: token, body: try Self.jsonBody(body), sending: [v.value])
            } else {
                body["key"] = v.name
                body["environment_scope"] = t.gitlabScope
                if v.secret { body["masked_and_hidden"] = true }
                r = try call(.gitlab, try url(.gitlab, ["api", "v4", "projects", t.project ?? "", "variables"]), method: "POST", token: token,
                             body: try Self.jsonBody(body), sending: [v.value])
            }
            let now = try Self.object(r.body)
            guard now["key"] as? String == v.name, now["environment_scope"] as? String == t.gitlabScope else { throw NativeRemoteError.badResponse("not the variable that was sent") }
            guard !v.secret || now["masked"] as? Bool == true else { throw NativeRemoteError.badResponse("the variable was saved but isn't masked") }
        }
    }

    /// The names in the link's scope. GitLab returns values too, except hidden ones; they're dropped.
    private func namesGitLab(_ t: RemoteTarget, _ token: String) throws -> [String] {
        let size = 50
        var names: Set<String> = []
        for page in 1...40 {
            let r = try call(.gitlab, try url(.gitlab, ["api", "v4", "projects", t.project ?? "", "variables"], query: [("per_page", String(size)), ("page", String(page))]),
                             method: "GET", token: token)
            guard let rows = try? JSONSerialization.jsonObject(with: r.body) as? [[String: Any]] else { throw NativeRemoteError.badResponse("no list of variables") }
            for row in rows {
                guard let key = row["key"] as? String, let scope = row["environment_scope"] as? String else { throw NativeRemoteError.badResponse("a variable without a key and environment") }
                if scope == t.gitlabScope { names.insert(key) }
            }
            if rows.count < size { return names.sorted() }
        }
        throw NativeRemoteError.badResponse("more than 2,000 variables")
    }
}
