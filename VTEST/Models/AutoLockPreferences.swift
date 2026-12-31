import Foundation

enum AutoLockDelay: Int, Codable, CaseIterable {
    case halfMinute = 30, minute = 60, twoMinutes = 120, fiveMinutes = 300
}

/// Only timing choices belong in defaults. A missing or malformed value
/// restores the original one-minute policy, including during playback.
struct AutoLockPreferences: Codable, Equatable {
    static let key = "vault.autoLock.v1"
    var vault: AutoLockDelay = .minute
    var photos: AutoLockDelay?
    var keepPlaying = false

    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key),
              let preferences = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return preferences
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
}
