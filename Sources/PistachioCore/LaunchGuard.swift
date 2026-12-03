import Foundation

/// Which already-running copy of the app a launching copy hands over to, so two copies (a direct download and an App
/// Store or TestFlight copy share one bundle ID) never both serve. The app (`SingleInstance`) supplies the running
/// copies; this decides, so the rule can be tested.
public enum LaunchGuard {
    public struct Copy: Equatable, Sendable {
        public var pid: Int32
        public var launched: Date?
        /// Its signature is Pistachio's from this build's team (`CodeIdentity.application`).
        public var verified: Bool

        public init(pid: Int32, launched: Date?, verified: Bool) {
            self.pid = pid
            self.launched = launched
            self.verified = verified
        }
    }

    /// The copy `me` hands over to, or nil to keep running. A signed build defers only to a verified copy, so an
    /// unsigned process with the same bundle ID never stops Pistachio from starting; an unsigned development build
    /// can't check and defers to any. Among those, only one that `stays` over `me` counts, so two copies starting
    /// together never both quit.
    public static func handOver(to others: [Copy], me: Copy, signed: Bool) -> Copy? {
        others.first { $0.pid != me.pid && (!signed || $0.verified) && stays($0, over: me) }
    }

    /// Whether `other` keeps running when it and `me` are both up: the earlier launch, then the lower process ID. A
    /// copy whose launch time isn't known counts as the earliest.
    public static func stays(_ other: Copy, over me: Copy) -> Bool {
        let a = other.launched ?? .distantPast, b = me.launched ?? .distantPast
        return a != b ? a < b : other.pid < me.pid
    }
}
