import Foundation

/// A path and its authentication policy travel together. An SSH environment variable must never disable
/// signature checking for an explicitly selected local endpoint.
public struct BrokerEndpoint: Equatable, Sendable {
    public enum Authentication: Equatable, Sendable {
        case sameTeamApplication(String)
        case unsignedDevelopment
        case sshForward
    }
    public let path: String
    public let authentication: Authentication

    public enum ConfigurationError: Error, LocalizedError {
        case invalidChannel, signedToolRequired, forwardingUnavailable, invalidLocalSocket
        public var errorDescription: String? {
            switch self {
            case .invalidLocalSocket: return "PISTACHIO_LOCAL_SOCKET (or LATCHKEY_LOCAL_SOCKET) must be an absolute path and cannot be combined with PISTACHIO_SOCKET (or LATCHKEY_SOCKET)."
            case .invalidChannel: return "PISTACHIO_BROKER (or LATCHKEY_BROKER) must be auto, direct or app-store."
            case .signedToolRequired: return "The App Store broker requires the signed Pistachio CLI from the same developer team."
            case .forwardingUnavailable: return "SSH forwarding is not yet supported by the App Store broker. Select the direct broker explicitly."
            }
        }
    }

    public static func local(path: String, team: String?) -> Self {
        Self(path: path, authentication: team.map(Authentication.sameTeamApplication) ?? .unsignedDevelopment)
    }

    /// Terminal clients use the real user's Group Containers directory. The app obtains the matching container
    /// through FileManager's App Group API, never by assuming its sandbox home is the user's home.
    public static func appStorePath(container: URL) -> String { container.appendingPathComponent("cli.sock").path }

    /// The two kinds of the app a Mac can have installed, even both at once (a direct download and a TestFlight build).
    public enum InstalledKind: Hashable, Sendable { case store, direct }

    public enum DiscoveryError: Error, LocalizedError, Equatable {
        case bothRunning, neitherRunning, severalToStart(Int)
        public var errorDescription: String? {
            switch self {
            case .severalToStart(let count):
                return "Pistachio isn't running and \(count) signed copies are installed, so it won't guess which to start. Open the one you use."
            case .bothRunning:
                return "Two copies of Pistachio are running, an App Store or TestFlight one and a direct download, so the tool won't guess which to use. Quit one, or set PISTACHIO_BROKER to app-store or direct."
            case .neitherRunning:
                return "Pistachio isn't running. Two copies are installed, an App Store or TestFlight one and a direct download; open the one you use, or set PISTACHIO_BROKER to app-store or direct."
            }
        }
    }

    /// Which kind to talk to when PISTACHIO_BROKER is auto. `verified` holds only the installed copies whose signature
    /// passed `CodeIdentity.application`; any other copy is never consulted. With one kind installed that's the
    /// answer; with both, the one whose broker answers on its socket with the app's signature (`running`), and
    /// neither or both is an error rather than a guess.
    public static func installedKind(verified: Set<InstalledKind>, running: (InstalledKind) -> Bool) throws -> InstalledKind {
        guard verified.count > 1 else { return verified.first ?? .direct }
        let live = verified.filter(running)
        if live.count == 1, let only = live.first { return only }
        throw live.isEmpty ? DiscoveryError.neitherRunning : DiscoveryError.bothRunning
    }

    /// The installed copies worth considering at all, from what Launch Services lists: not one in a Trash (a direct
    /// download you deleted is still registered, and its signature still passes) and not one on a read-only, removable
    /// or ejectable volume (a mounted disk image, a USB drive). Without this, a trashed copy beside a live TestFlight
    /// copy counted as a second installed kind, and the tool refused or guessed. Applied before the signature check.
    public static func usableCopies(_ urls: [URL]) -> [URL] {
        urls.filter { url in
            let parts = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            if parts.contains(".Trash") || parts.contains(".Trashes") { return false }
            let keys: Set<URLResourceKey> = [.volumeIsReadOnlyKey, .volumeIsRemovableKey, .volumeIsEjectableKey]
            guard let volume = try? url.resourceValues(forKeys: keys) else { return false }
            return volume.volumeIsReadOnly != true && volume.volumeIsRemovable != true && volume.volumeIsEjectable != true
        }
    }

    /// The installed copy a helper may start when no broker answers. `verified` holds only the copies whose signature
    /// passed `CodeIdentity.application`, so a copy Launch Services happens to prefer is never started on its say-so.
    /// None is nil; more than one distinct copy (a direct download beside a TestFlight build, a mounted disk image, an
    /// Xcode build) is an error rather than a guess.
    public static func copyToStart(verified: [URL]) throws -> URL? {
        var seen = Set<String>(), copies: [URL] = []
        for url in verified where seen.insert(url.standardizedFileURL.resolvingSymlinksInPath().path).inserted { copies.append(url) }
        guard copies.count <= 1 else { throw DiscoveryError.severalToStart(copies.count) }
        return copies.first
    }

    public static func select(environment: [String: String], team: String?, installedAppIsStore: Bool,
                              home: URL, directPath: String) throws -> Self {
        let channel = Setting.value("BROKER", in: environment) ?? "auto"
        guard ["auto", "direct", "app-store"].contains(channel) else { throw ConfigurationError.invalidChannel }
        let local = Setting.value("LOCAL_SOCKET", in: environment).flatMap { $0.isEmpty ? nil : $0 }
        let forwarded = Setting.value("SOCKET", in: environment).flatMap { $0.isEmpty ? nil : $0 }
        if let local, !local.hasPrefix("/") || forwarded != nil {
            throw ConfigurationError.invalidLocalSocket
        }
        let store = channel == "app-store" || (channel == "auto" && installedAppIsStore)
        if let forwarded {
            guard !store else { throw ConfigurationError.forwardingUnavailable }
            return Self(path: forwarded, authentication: .sshForward)
        }
        if store {
            guard let team, !team.isEmpty, team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
                throw ConfigurationError.signedToolRequired
            }
            let container = home.appendingPathComponent("Library/Group Containers", isDirectory: true)
                .appendingPathComponent(team + "." + CodeIdentity.appIdentifier, isDirectory: true)
            return .local(path: local ?? appStorePath(container: container), team: team)
        }
        return .local(path: local ?? directPath, team: team)
    }
}
