import Foundation
import PistachioCore

/// `pst sign-in` and `pst accounts` (SnackStudio/pistachio#202): sign in to a site in the person's browser through
/// Pistachio's extension, and list the accounts that could. Neither ever prints a value.

let signInUsage = """
usage: pst sign-in SITE|URL [--account ID] [--browser safari|chrome|firefox] [--no-submit] [--wait SECONDS] [--json]
       pst sign-in --id ID [--wait SECONDS] [--json]
  Sign in to a site in your browser with a login saved in Pistachio. Pistachio asks you first (or uses a sign-in grant),
  and its browser extension fills the form; the value never reaches this command. --id follows a sign-in already
  started. --wait is how long to follow it (default 45 seconds). With no login saved for the site, its page opens in
  your browser: press Save in Pistachio's panel and sign in, or sign in with Google, Apple or another account, and this
  finishes when you have (it waits five minutes).
  When an agent runs this, Pistachio notifies you instead of opening the page.
    pst sign-in github.com
    pst sign-in https://vercel.com/login --account web/personal/VERCEL
Exit codes: 0 signed in; 66 no account (or several: pick one with --account); 75 still going or needs you (run
again with --id); 77 refused or blocked (don't retry); 64 wrong usage or a browser to pick; 69 no browser with the
extension answered; 1 the site rejected the sign-in.
"""

/// The exit code for a sign-in's status.
func signInExitCode(_ status: SignIn.Status) -> Int32 {
    switch status {
    case .signedIn, .alreadySignedIn: return 0
    case .noAccount, .chooseAccount: return 66
    case .inProgress, .needsYou: return 75
    case .refused, .blocked: return 77
    case .ambiguous: return 64
    case .noBrowser: return 69
    case .siteRejected: return 1
    }
}

func printSignIn(_ state: SignInState, json: Bool) {
    if json {
        let enc = Wire.encoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try! enc.encode(state), as: UTF8.self))
        return
    }
    var line = state.status.rawValue
    if let stage = state.stage, state.status == .inProgress { line += " (\(stage))" }
    if let reason = state.reason { line += " (\(reason))" }
    if let host = state.host { line += "  \(host)" }
    if let account = state.account { line += "  as \(account)" }
    if let browser = state.browser { line += "  in \(browser)" }
    if let id = state.id, !state.isFinal || state.status == .needsYou { line += "  [sign-in \(id)]" }
    print(line)
    for a in state.accounts ?? [] { print("  \(a.account)  \(a.username)\(a.url.map { "  \($0)" } ?? "")") }
    if let browsers = state.browsers, !browsers.isEmpty { print("  browsers: \(browsers.joined(separator: ", "))") }
    if let detail = state.detail { print("  the site says: \(detail)") }
    // Agents usually read this through a pipe; in a terminal it is usually a person.
    if let next = isatty(STDOUT_FILENO) == 1 ? state.nextInTerminal : state.next { print("  \(next)") }
}

func signInCommand(_ input: [String]) -> Never {
    var message = SignInMessage()
    var id: String?
    var wait = SignIn.maxWait
    var json = false
    var waitGiven = false
    // Someone at a terminal, not an agent reading a pipe.
    let person = isatty(STDOUT_FILENO) == 1 && isatty(STDIN_FILENO) == 1
    var rest = input
    while !rest.isEmpty {
        let a = rest.removeFirst()
        switch a {
        case "--help", "-h": print(signInUsage); exit(0)
        case "--json": json = true
        case "--no-submit": message.submit = false
        case "--account", "--browser", "--id", "--wait":
            guard !rest.isEmpty else { fail("\(a) takes a value\n\(signInUsage)", code: 64) }
            let v = rest.removeFirst()
            switch a {
            case "--account":
                guard Wire.isValidName(v) else { fail("--account takes an item ID, such as web/personal/GITHUB", code: 64) }
                message.account = v
            case "--browser":
                guard let b = ["safari": "Safari", "chrome": "Chrome", "firefox": "Firefox"][v.lowercased()] else {
                    fail("--browser takes safari, chrome or firefox", code: 64)
                }
                message.browser = b
            case "--id": id = v
            default:
                guard let s = Double(v), s >= 0 else { fail("--wait takes seconds, such as 45", code: 64) }
                wait = s
                waitGiven = true
            }
        default:
            if a.hasPrefix("-") || message.site != nil { fail(signInUsage, code: 64) }
            if a.contains("://") { message.url = a } else { message.site = a }
        }
    }
    guard (id == nil) != (message.site == nil && message.url == nil) else { fail(signInUsage, code: 64) }
    if person { message.open = true }
    var deadline = Date().addingTimeInterval(wait)
    var told: String?
    // Tells a person at a terminal what it's waiting for while they save the login and sign in, and waits longer.
    func explain(_ s: SignInState) {
        guard person, !json, let reason = s.reason, s.isWaitingForLogin || reason == "sign_in", told != reason else { return }
        told = reason
        if !waitGiven { deadline = Date().addingTimeInterval(SignIn.needsYouTimeout) }
        let site = s.host ?? "the site"
        FileHandle.standardError.write(Data((s.isWaitingForLogin
            ? "No login for \(site) yet, so its page is opening in your browser.\nOn the sign-in form, press Save in Pistachio's panel, then sign in as usual.\nSigning in with Google, Apple or another account works too; nothing is saved then. Waiting…\n"
            : "Saved \(s.account ?? "it"). Waiting for you to finish signing in…\n").utf8))
    }
    var state: SignInState
    do {
        if let id {
            state = SignInState(id: id, status: .inProgress)
        } else {
            let r = try call(Request(op: "sign-in", signIn: message))
            guard r.ok, let s = r.signIn else { fail(r.error ?? "the app refused the request") }
            state = s
            explain(s)
        }
        // Follow it until it ends or the time is up, including while it waits for the person to finish a step.
        // Each status request waits in the app for a change.
        var first = id != nil
        while !state.isFinal, let sid = state.id {
            let left = deadline.timeIntervalSinceNow
            if left <= 0 && !first { break }
            first = false
            let r = try call(Request(op: "sign-in-status", signIn: SignInMessage(id: sid, wait: min(max(left, 0), SignIn.maxWait))))
            guard r.ok, let s = r.signIn else { fail(r.error ?? "no such sign-in; it may have ended", code: 66) }
            state = s
            explain(s)
            // Saved in the app rather than from its page: sign in with it now.
            if s.canStartAgain, message.site != nil || message.url != nil {
                let again = try call(Request(op: "sign-in", signIn: message))
                guard again.ok, let next = again.signIn else { fail(again.error ?? "the app refused the request") }
                state = next
                deadline = max(deadline, Date().addingTimeInterval(wait))
            }
        }
    } catch {
        failRun(error)
    }
    printSignIn(state, json: json)
    exit(signInExitCode(state.status))
}

func accountsCommand(_ input: [String]) -> Never {
    let json = input.contains("--json")
    let sites = input.filter { $0 != "--json" }
    guard sites.count == 1, !sites[0].hasPrefix("-") else { fail("usage: pst accounts SITE [--json]", code: 64) }
    let site = sites[0]
    let r = send(Request(op: "accounts", signIn: site.contains("://") ? SignInMessage(url: site) : SignInMessage(site: site)))
    guard let state = r.signIn else { fail("no answer from the app") }
    if json {
        let enc = Wire.encoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try! enc.encode(state.accounts ?? []), as: UTF8.self))
    } else if let accounts = state.accounts, !accounts.isEmpty {
        for a in accounts { print("\(a.account)  \(a.username)\(a.url.map { "  \($0)" } ?? "")") }
    } else {
        print("No login in Pistachio can sign in to \(state.host ?? site).")
    }
    exit(0)
}
