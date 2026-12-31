import SwiftUI

extension AutoLockDelay {
    var label: Text {
        switch self {
        case .halfMinute: Text("30 seconds", comment: "Auto-lock duration.")
        case .minute: Text("1 minute", comment: "Default auto-lock duration.")
        case .twoMinutes: Text("2 minutes", comment: "Auto-lock duration.")
        case .fiveMinutes: Text("5 minutes", comment: "Longest auto-lock duration.")
        }
    }
}

struct AutoLockSettings: View {
    @Binding var preferences: AutoLockPreferences

    var body: some View {
        Form {
            Section {
                Picker(selection: $preferences.vault) {
                    ForEach(AutoLockDelay.allCases, id: \.self) { $0.label.tag($0) }
                } label: { Label("Lock After", systemImage: "timer") }
                .accessibilityIdentifier("autoLock.vault")
            } header: {
                Text("Inactivity", comment: "Section for the main vault timer.")
            } footer: {
                Text("Your vault always locks when you leave the app. The longest idle time is five minutes.", comment: "The security limit cannot be turned off.")
            }
            Section {
                Picker(selection: $preferences.photos) {
                    Text("Same as Vault", comment: "Follow the main auto-lock setting.").tag(AutoLockDelay?.none)
                    ForEach(AutoLockDelay.allCases, id: \.self) { $0.label.tag(Optional($0)) }
                } label: { Label("Viewing Photos", systemImage: "photo") }
                .accessibilityIdentifier("autoLock.photos")
            } footer: {
                Text("This timer starts when a photo opens. Zooming or moving the photo restarts it.", comment: "Photo viewer idle behavior.")
            }
            Section {
                Toggle(isOn: $preferences.keepPlaying) {
                    Label("Keep Unlocked During Playback", systemImage: "play.rectangle")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(.switch)
                .accessibilityIdentifier("autoLock.playback")
            } footer: {
                Text("When enabled, playing a video keeps the vault open, including in full screen. Paused, stalled and finished videos use the normal timer.", comment: "Playback exception requires actual foreground playback.")
            }
            Section {
                Button("Restore Default Timers") { preferences = AutoLockPreferences() }
                    .disabled(preferences == AutoLockPreferences())
            } footer: {
                Text("Recording video counts as activity. Nearby pairing and copying allow five minutes without input or progress.", comment: "Other foreground operations with distinct timing.")
            }
        }
        .tint(.accentColor)
        .navigationTitle("Auto-Lock")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
    }
}
