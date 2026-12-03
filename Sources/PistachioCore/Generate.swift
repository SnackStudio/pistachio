import Foundation
import Security

/// Random values for secrets you make yourself: a database password, a webhook or session signing secret, a login's
/// password. Token, password and login items can be generated; key material, notes and plain values can't.
///
/// Every character is drawn from the system's secure random source with rejection sampling, so no character is more
/// likely than another. Symbols leave out anything that needs quoting in a shell, an env file or a URL
/// (quotes, `\`, `$`, `` ` ``, space, `#`, `%`, `@`, `:`, `/`, `?`, `&`), so a generated password can go straight into
/// a connection string.
public enum Generate {
    public static let letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
    public static let digits = "0123456789"
    public static let symbols = "!^*-_=+.,~"
    /// The base64url alphabet: a token of 43 characters carries 258 bits.
    public static let tokenAlphabet = letters + digits + "-_"

    public static let lengths = 8...128

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case kind(ItemKind)
        case length(Int)
        case random

        public var description: String {
            switch self {
            case .kind(let k): return "\(k.label.lowercased()) items can't be generated; only tokens, passwords and logins can"
            case .length(let n): return "length \(n) is out of range; use \(lengths.lowerBound) to \(lengths.upperBound)"
            case .random: return "the system's random source failed; nothing was generated"
            }
        }
    }

    /// Whether items of `kind` can be generated.
    public static func supports(_ kind: ItemKind) -> Bool { kind == .token || kind == .password || kind == .login }

    /// 43 characters for a token, 24 for a password or a login's password.
    public static func defaultLength(_ kind: ItemKind) -> Int { kind == .token ? 43 : 24 }

    /// A new value for an item of `kind`. A password, a login's included, has at least one upper-case letter,
    /// lower-case letter, digit and symbol, since many services require each; a token is base64url characters.
    public static func value(_ kind: ItemKind, length: Int? = nil) throws -> String {
        guard supports(kind) else { throw Failure.kind(kind) }
        let n = length ?? defaultLength(kind)
        guard lengths.contains(n) else { throw Failure.length(n) }
        if kind == .token { return try draw(n, from: Array(tokenAlphabet)) }
        let alphabet = Array(letters + digits + symbols)
        let classes = [Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ"), Set("abcdefghijklmnopqrstuvwxyz"), Set(digits), Set(symbols)]
        // Drawing again until every class appears keeps each acceptable password equally likely. At length 8 about
        // 30% of draws are accepted, so 64 attempts all failing has probability below 1e-9.
        for _ in 0..<64 {
            let s = try draw(n, from: alphabet)
            if classes.allSatisfy({ c in s.contains(where: c.contains) }) { return s }
        }
        throw Failure.random
    }

    /// `count` characters, each uniform over `alphabet` (at most 256 characters).
    static func draw(_ count: Int, from alphabet: [Character]) throws -> String {
        precondition(!alphabet.isEmpty && alphabet.count <= 256)
        let limit = 256 - 256 % alphabet.count  // bytes at or above this would favour the first characters
        var out: [Character] = []
        out.reserveCapacity(count)
        var buffer = [UInt8](repeating: 0, count: 64)
        defer { for i in buffer.indices { buffer[i] = 0 } }
        while out.count < count {
            guard SecRandomCopyBytes(kSecRandomDefault, buffer.count, &buffer) == errSecSuccess else { throw Failure.random }
            for b in buffer where Int(b) < limit && out.count < count {
                out.append(alphabet[Int(b) % alphabet.count])
            }
        }
        return String(out)
    }
}
