import Foundation

/// Shared translation only; each transport authenticates its caller before invoking it.
public enum BrowserExtensionMessages {
    public static func answer(_ message: [String: Any], browserName: String = "Safari", send: (Request) -> Response?) -> [String: Any] {
        let page = message["page"] as? String

        switch message["op"] as? String {
        case "status":
            guard let r = send(Request(op: "status")), r.ok else { return unreachable() }
            return ["ok": true]

        case "places":
            // Where a new item can go, and the items it might replace: IDs only, never values.
            guard let r = send(Request(op: "list")), r.ok else { return unreachable() }
            let items = r.secrets ?? []
            let places = Array(Set(items.compactMap { i -> String? in
                let id = ItemID(i.name); return id.map { $0.isShared ? nil : "\($0.project)/\($0.environment)" } ?? nil
            })).sorted()
            let existing = items.map { ["id": $0.name, "service": $0.service ?? ""] }
            return ["ok": true, "places": places, "items": existing]

        case "save":
            guard let id = message["id"] as? String, Wire.isValidName(id),
                  let value = message["value"] as? String, !value.isEmpty, value.utf8.count <= 16 * 1024 else {
                return ["ok": false, "error": "Give the item a name such as STRIPE_SECRET_KEY or shop/production/STRIPE_SECRET_KEY."]
            }
            let kind = ItemKind(rawValue: message["kind"] as? String ?? "token") ?? .token
            // A note for new items only, so replacing a value never overwrites a note you wrote.
            let exists = send(Request(op: "list"))?.secrets?.contains { $0.name == id } ?? false
            let note = exists ? nil : page.map { "saved from \($0) by Pistachio for \(browserName)" }
            guard let r = send(Request(op: "set", names: [id], value: value, kind: kind, note: note,
                                       service: message["service"] as? String, page: page)) else { return unreachable() }
            return r.ok ? ["ok": true, "id": id] : ["ok": false, "error": r.error ?? "Not saved."]

        case "login-offer":
            // Whether to offer to save the sign-in on this page: yes or no, a name, and for an update the user name.
            guard page != nil, let r = send(Request(op: "login-offer", page: page)), r.ok else { return ["ok": false] }
            guard let info = r.info, let offer = info["offer"], let id = info["id"] else { return ["ok": true] }
            return ["ok": true, "offer": offer, "id": id, "username": info["username"] ?? ""]

        case "login-decline":
            var request = Request(op: "login-decline", page: page)
            if message["never"] as? Bool == true { request.signIn = SignInMessage(reason: "never") }
            return ["ok": send(request)?.ok ?? false]

        case "login-save":
            // The sign-in on this page, after you pressed Save there. The app asks before saving it.
            guard let id = message["id"] as? String, Wire.isValidName(id) else {
                return ["ok": false, "error": "Give the login a name such as GITHUB_LOGIN."]
            }
            guard let password = message["password"] as? String, !password.isEmpty, password.utf8.count <= 16 * 1024 else {
                return ["ok": false, "error": "Fill in the password on the page first."]
            }
            let username = (message["username"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard username.count <= 320 else { return ["ok": false, "error": "That user name is too long."] }
            guard let items = send(Request(op: "list"))?.secrets else { return unreachable() }
            let current = items.first { $0.name == id }
            let request: Request
            if message["update"] as? Bool == true {
                guard let current, current.kind == .login else { return ["ok": false, "error": "\(id) isn't a login in Pistachio."] }
                if let saved = current.username, !saved.isEmpty, !username.isEmpty, saved.lowercased() != username.lowercased() {
                    return ["ok": false, "error": "\(id) is for \(saved), not \(username). Nothing was changed."]
                }
                request = Request(op: "set", names: [id], value: password, kind: .login, page: page)
            } else {
                guard current == nil else { return ["ok": false, "error": "Pistachio already has an item named \(id). Choose another name."] }
                guard !username.isEmpty else { return ["ok": false, "error": "Add the user name you sign in with."] }
                request = Request(op: "set", names: [id], value: password, kind: .login,
                                  note: page.map { "saved from \($0) by Pistachio for \(browserName)" }, page: page,
                                  username: username, url: message["url"] as? String)
            }
            guard let r = send(request) else { return unreachable() }
            guard r.ok else { return ["ok": false, "error": r.error ?? "Not saved."] }
            // An agent's sign-in (or yours in a terminal) was waiting for this login: this tab follows it to the end.
            return ["ok": true, "id": id].merging(r.signIn?.id.map { ["signIn": $0] } ?? [:]) { $1 }

        case "fillable":
            // Items the app would let this page have: names, services, kinds and a login's user name (not secret), never
            // values. The app checks again on fill.
            guard let page, let r = send(Request(op: "list")), r.ok else { return unreachable() }
            let items = (r.secrets ?? []).filter { Services.mayFill(origin: page, item: $0) }
            return ["ok": true, "host": Services.fillHost(page) ?? "",
                    "items": items.map { ["id": $0.name, "service": $0.service ?? "", "kind": $0.kind.rawValue,
                                          "username": $0.kind == .login ? $0.username ?? "" : ""] }]

        case "fill" where message["signIn"] is String:
            // A step of an agent's sign-in: the value for one field, under the approval the person already gave.
            guard let id = message["signIn"] as? String, let field = message["field"] as? String, ["username", "password"].contains(field) else {
                return ["ok": false, "error": "Not filled."]
            }
            var request = Request(op: "fill", page: page)
            request.signIn = SignInMessage(id: id, field: field)
            guard let r = send(request) else { return unreachable() }
            guard r.ok, let value = r.values?.values.first else { return ["ok": false, "error": r.error ?? "Not filled."] }
            return ["ok": true, "value": value]

        case "sign-in-listen":
            // Safari's wake-up port: the app sends on it itself (SFSafariApplication.dispatchMessage).
            return ["ok": true]

        case "sign-in-next":
            // The agents' sign-ins waiting for a browser: where, and whether to submit. No item, user name or value.
            var request = Request(op: "sign-in-next")
            request.signIn = SignInMessage(wait: min(max(message["wait"] as? Double ?? 0, 0), SignIn.maxWait))
            guard let r = send(request), r.ok else { return unreachable() }
            let pending = (r.signIn?.pending ?? []).map { ["id": $0.id, "host": $0.host, "url": $0.url, "submit": $0.submit] as [String: Any] }
            return ["ok": true, "pending": pending, "focus": r.signIn?.focus ?? []]

        case "sign-in-claim":
            guard let id = message["id"] as? String else { return ["ok": false, "error": "Unknown sign-in."] }
            var tab: SignInTab?
            if let t = message["tab"] as? [String: Any] {
                tab = SignInTab(active: t["active"] as? Bool ?? false, form: t["form"] as? Bool ?? false,
                                signedIn: t["signedIn"] as? Bool ?? false, lastUsed: t["lastUsed"] as? Double)
            }
            var request = Request(op: "sign-in-claim")
            request.signIn = SignInMessage(id: id, tab: tab)
            guard let r = send(request) else { return unreachable() }
            guard r.ok, let state = r.signIn else { return ["ok": false, "error": r.error ?? "Unknown sign-in."] }
            var answer: [String: Any] = ["ok": true, "status": state.status.rawValue, "assigned": state.assigned ?? false]
            if let open = state.open { answer["open"] = open }
            return answer

        case "sign-in-report":
            guard let id = message["id"] as? String, let status = SignIn.Status(rawValue: message["status"] as? String ?? "") else {
                return ["ok": false, "error": "Unknown sign-in."]
            }
            var request = Request(op: "sign-in-report")
            request.signIn = SignInMessage(id: id, status: status, stage: message["stage"] as? String,
                                           reason: message["reason"] as? String, detail: message["detail"] as? String)
            guard let r = send(request) else { return unreachable() }
            guard r.ok, let state = r.signIn else { return ["ok": false, "error": r.error ?? "Unknown sign-in."] }
            return ["ok": true, "status": state.status.rawValue, "waiting": state.isWaiting]

        case "autofill":
            // A sign-in form on a page that just loaded: the login a fill grant covers for this site, if any. Nothing
            // is asked; with no grant the answer is just no.
            guard page != nil else { return ["ok": false] }
            var request = Request(op: "fill", page: page)
            request.autofill = true
            guard let r = send(request) else { return unreachable() }
            guard r.ok, let password = r.values?.values.first, let username = r.info?["username"] else { return ["ok": false] }
            return ["ok": true, "username": username, "password": password]

        case "fill":
            guard let id = message["id"] as? String, Wire.isValidName(id) else { return ["ok": false, "error": "Choose an item to fill."] }
            guard let r = send(Request(op: "fill", names: [id], page: page)) else { return unreachable() }
            guard r.ok, let value = r.values?[id] else { return ["ok": false, "error": r.error ?? (r.missing != nil ? "\(id) isn't in Pistachio." : "Not filled.")] }
            return ["ok": true, "value": value]

        default:
            return ["ok": false, "error": "Unknown request."]
        }
    }

    public static func unreachable() -> [String: Any] {
        ["ok": false, "error": "Pistachio isn't running, or this extension isn't the one that came with it. Open Pistachio and try again."]
    }
}
