import Darwin
import Foundation
import Security

/// Who signed a running program. The app uses it to tell its own command-line tool from any other program on its
/// socket, and the tool uses it to make sure the socket belongs to the app.
public enum CodeIdentity {
    /// The app's bundle ID and the identifier the command-line tool is signed with.
    public static let appIdentifier = "io.snackstud.latchkey"
    public static let toolIdentifier = "io.snackstud.latchkey.cli"
    public static let browserHostIdentifier = "io.snackstud.pistachio.browser"
    public static let safariExtensionIdentifier = "io.snackstud.latchkey.safari"

    /// The team that signed this process, or nil for an unsigned or ad hoc build, which can't vouch for anyone.
    public static let ownTeam: String? = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        return team(of: code)
    }()

    /// True if the process on the other end of `fd` is `identifier` from `team` (see `requirement`). The kernel's audit token names the process, so a reused process ID can't stand in for it.
    public static func peer(_ fd: Int32, is identifier: String, team: String) -> Bool {
        guard let token = auditToken(fd) else { return false }
        var code: SecCode?
        // Ask Security.framework for the running code's signature through the audit-token-backed dynamic
        // representation. The default disk representation tries to open the peer's executable, which a
        // sandboxed broker cannot do for an external terminal CLI. Never fall back to a PID or claimed path.
        let attributes = [kSecGuestAttributeAudit: token, kSecGuestAttributeDynamicCode: true] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return false }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(Self.requirement(identifier, team: team) as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    /// The parts that ship inside an App Store or TestFlight copy and are re-signed by Apple there: the app, its Safari
    /// extension and the browser helper. The command-line tool ships only with the team's own certificate.
    static let reSignedByApple: Set<String> = [appIdentifier, safariExtensionIdentifier, browserHostIdentifier]

    /// What a signature must satisfy to be `identifier` from `team`: signed with the team's own Apple-issued
    /// certificate (Developer ID or development). The app may instead be re-signed by Apple for the App Store or
    /// TestFlight, whose certificate doesn't name the team; then the team is the one in its sealed
    /// application-identifier entitlement. Only the parts Apple re-signs (`reSignedByApple`) get the second form.
    static func requirement(_ identifier: String, team: String) -> String {
        let own = "certificate leaf[subject.OU] = \"\(team)\""
        let base = "anchor apple generic and identifier \"\(identifier)\""
        guard reSignedByApple.contains(identifier) else { return "\(base) and \(own)" }
        let reSigned = "(certificate leaf[field.1.2.840.113635.100.6.1.9] exists or certificate leaf[field.1.2.840.113635.100.6.1.25.1] exists)"
            + " and entitlement[\"com.apple.application-identifier\"] = \"\(team).\(identifier)\""
        return "\(base) and (\(own) or (\(reSigned)))"
    }

    /// Validate an installed app before using its distribution metadata for endpoint discovery.
    public static func application(at url: URL, team: String) -> Bool {
        var code: SecStaticCode?, requirement: SecRequirement?
        let text = Self.requirement(appIdentifier, team: team)
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess
    }

    /// Supplemental native-browser parent check. The broker still authenticates the helper by audit token.
    public static func browserParent(_ pid: Int32, identifierPrefix: String, team: String) -> Bool {
        guard let started = PeerInfo.started(pid) else { return false }
        var code: SecCode?, staticCode: SecStaticCode?, requirement: SecRequirement?, info: CFDictionary?
        let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        let text = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecCodeCheckValidity(code, [], requirement) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let identifier = (info as? [String: Any])?[kSecCodeInfoIdentifier as String] as? String,
              identifier == identifierPrefix || identifier.hasPrefix(identifierPrefix + ".") else { return false }
        return PeerInfo.started(pid) == started
    }

    /// The audit token of the process on the other end of a Unix socket.
    static func auditToken(_ fd: Int32) -> Data? {
        var token = audit_token_t()
        var len = socklen_t(MemoryLayout<audit_token_t>.size)
        let SOL_LOCAL_: Int32 = 0
        let LOCAL_PEERTOKEN_: Int32 = 0x006
        guard getsockopt(fd, SOL_LOCAL_, LOCAL_PEERTOKEN_, &token, &len) == 0 else { return nil }
        return withUnsafeBytes(of: &token) { Data($0) }
    }

    static func team(of code: SecCode) -> String? {
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
