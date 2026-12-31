import Foundation

/// Tracks failed unlock attempts so the app can throttle brute-force password guessing.
/// Persisted in the Keychain (this-device-only) so it survives app relaunches.
struct LockoutState: Codable {
    var failedCount: Int
    var lastFailure: Date?

    static let empty = LockoutState(failedCount: 0, lastFailure: nil)

    /// Remaining lockout in seconds at `now`, based on an escalating backoff schedule.
    /// The first few misses are free; after that the delay grows so offline-speed
    /// guessing through the UI becomes impractical.
    func remainingLockout(now: Date) -> TimeInterval {
        guard let lastFailure, failedCount > 0 else { return 0 }
        let delay = Self.backoffDelay(forFailedCount: failedCount)
        guard delay > 0 else { return 0 }
        let elapsed = now.timeIntervalSince(lastFailure)
        return max(0, delay - elapsed)
    }

    /// Backoff schedule keyed on the number of consecutive failures.
    static func backoffDelay(forFailedCount count: Int) -> TimeInterval {
        switch count {
        case ..<4: return 0          // first 4 attempts are unthrottled
        case 4: return 5
        case 5: return 15
        case 6: return 60
        case 7: return 300
        default: return 900          // 15 minutes for 8+ failures
        }
    }
}
