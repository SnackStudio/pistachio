import Foundation

/// A start for a request: the command-line tool, an agent through it, or the browser helper opened the app because no
/// broker answered. Such a run shows no window or Dock icon, only the menu bar icon, and quits once it has been idle,
/// unless you open the app yourself, which makes it an ordinary run until you quit it.
public enum BackgroundLaunch {
    /// Passed by the tool and the browser helper when they start the app; never by Finder, the Dock, Spotlight,
    /// Launchpad or Open at login.
    public static let argument = "--for-request"
    /// How long a run started for a request waits after its last request before it quits.
    public static let idleLimit: TimeInterval = 5 * 60

    /// Whether a run started for a request should quit now: you haven't opened it, nothing of it is on screen (a
    /// window, the approval panel, the menu bar panel), and no request has started or finished within `idleLimit`.
    public static func shouldQuit(forRequest: Bool, somethingShown: Bool, lastRequest: Date, now: Date = Date()) -> Bool {
        forRequest && !somethingShown && now.timeIntervalSince(lastRequest) >= idleLimit
    }
}
