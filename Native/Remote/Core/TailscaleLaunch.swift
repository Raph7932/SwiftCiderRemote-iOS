import Foundation

// The normal saved-PC request uses a *.ts.net name. Give VPN On Demand
// time to resolve it before asking an optional personal shortcut for help.
struct TailscaleLaunch {
    static let enabledKey = "tailscaleShortcutOnOpen"
    static let fallbackKey = "tailscaleShortcutOnlyOnFailure"
    static let lastRunKey = "tailscaleShortcutLastRun"
    static let name = "Swift Cider Connect"
    static let shortcut: URL = {
        var url = URLComponents()
        url.scheme = "shortcuts"
        url.host = "run-shortcut"
        url.queryItems = [URLQueryItem(name: "name", value: name)]
        return url.url!
    }()

    enum Action: Equatable { case normal, retrySoon, runShortcut }
    private var openedAt: TimeInterval?
    private var attempts = 0

    static func shouldConnectImmediately(enabled: Bool, fallbackOnly: Bool,
                                         secondsSinceRun: TimeInterval?) -> Bool {
        enabled && !fallbackOnly && (secondsSinceRun ?? .infinity) >= 90
    }

    mutating func begin(at time: TimeInterval) {
        openedAt = time
        attempts = 0
    }

    mutating func finish() { openedAt = nil }

    // Only the first few foreground reads may invoke Shortcuts. A server
    // rejecting access, a sleeping PC or a TLS error cannot trigger a VPN change.
    mutating func failed(_ code: URLError.Code?, now: TimeInterval, online: Bool,
                         allowShortcut: Bool, secondsSinceRun: TimeInterval?) -> Action {
        guard let openedAt, (0...12).contains(now - openedAt), online,
              code == .cannotFindHost || code == .dnsLookupFailed else {
            finish()
            return .normal
        }
        attempts += 1
        if attempts <= 2 { return .retrySoon }
        finish()
        // A saved timestamp also protects against the host being restarted
        // by the shortcut's Open App action, including in a container.
        guard allowShortcut, (secondsSinceRun ?? .infinity) >= 90 else { return .normal }
        return .runShortcut
    }
}
