import UIKit

struct LockDeadlines {
    var lastActivity: ContinuousClock.Instant = .now
    var enteredBackground: ContinuousClock.Instant?
    private(set) var nearbyOwner: UUID?

    private(set) var photoOwner: UUID?
    var preferences = AutoLockPreferences()

    var idleDeadline: ContinuousClock.Instant {
        let delay = photoOwner == nil ? preferences.vault : preferences.photos ?? preferences.vault
        return lastActivity + .seconds(nearbyOwner == nil ? delay.rawValue : 300)
    }

    mutating func beginPhoto(_ owner: UUID, at now: ContinuousClock.Instant) -> Bool {
        guard photoOwner == nil, nearbyOwner == nil, !expired(at: now) else { return false }
        photoOwner = owner
        lastActivity = now
        return true
    }

    mutating func endPhoto(_ owner: UUID, at now: ContinuousClock.Instant) -> Bool {
        // Check before switching back to a potentially longer library timer.
        guard photoOwner == owner, !expired(at: now) else { return false }
        photoOwner = nil
        lastActivity = now
        return true
    }

    func canCountPlayback(playing: Bool, at now: ContinuousClock.Instant) -> Bool {
        playing && preferences.keepPlaying && photoOwner == nil && nearbyOwner == nil && !expired(at: now)
    }

    mutating func beginNearby(_ owner: UUID, at now: ContinuousClock.Instant) -> Bool {
        guard nearbyOwner == nil, photoOwner == nil, !expired(at: now) else { return false }
        nearbyOwner = owner
        lastActivity = now
        return true
    }

    mutating func endNearby(_ owner: UUID, at now: ContinuousClock.Instant) -> Bool {
        guard nearbyOwner == owner else { return false }
        if !expired(at: now) { lastActivity = now }
        nearbyOwner = nil
        return true
    }

    func expired(at now: ContinuousClock.Instant) -> Bool {
        if let enteredBackground, now >= enteredBackground { return true }
        return now >= idleDeadline
    }
}

/// A system sheet can take focus without the app leaving the foreground.
/// These exceptions apply only to focus changes, never to the other lock paths.
struct WindowInterruptionPolicy {
    var pickingPhotos = false
    var pickingDocument = false
    var requestingPermission = false

    func shouldLock(authorizing: Bool) -> Bool {
        !authorizing && !pickingPhotos && !pickingDocument && !requestingPermission
    }
}

/// The shield must never take keyboard focus or change the SwiftUI hosting hierarchy.
private final class PrivacyWindow: UIWindow {
    override var canBecomeKey: Bool { false }
}

/// A short interruption can end before UIKit finishes showing the shield.
/// Never hide its window in the middle of the controller's appearance transition.
private final class PrivacyController: UIViewController {
    private var appearing = false
    private var completion: (() -> Void)?

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        appearing = true
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        appearing = false
        let pending = completion
        completion = nil
        pending?()
    }

    func afterAppearance(_ action: @escaping () -> Void) {
        if appearing { completion = action } else { action() }
    }
}

@MainActor
final class AppSecurityManager: ObservableObject {
    static let shared = AppSecurityManager()
    @Published private(set) var autoLock = AutoLockPreferences.load()
    @Published private(set) var isLocked = true
    @Published private(set) var isBlocked = false
    @Published private(set) var presentationID = UUID()
    private let security = SecurityManager.shared
    private var deadlines = LockDeadlines()
    #if targetEnvironment(macCatalyst)
    private var displayActivity: NSObjectProtocol?
    #else
    private var previousIdleSetting: Bool?
    #endif
    private var timer: Task<Void, Never>?
    private var privacyWindow: PrivacyWindow?
    private var coverRevision = 0
    private var awaitingActivation: CheckedContinuation<Void, Never>?
    private var inactive = false
    private var isCaptured = false
    private let desktop = ProcessInfo.processInfo.isMacCatalystApp
    private let observesWindowFocus = ProcessInfo.processInfo.isMacCatalystApp || UIDevice.current.userInterfaceIdiom == .pad
    private weak var observedScene: UIWindowScene?
    private var focusRegistration: UITraitChangeRegistration?
    private var interruption = WindowInterruptionPolicy()
    private var windowFocusLost = false
    var onLock: (() -> Void)?

    private init() {
        let center = NotificationCenter.default
        // A single scene owns the vault. Observe its transitions once, including Face ID interruptions.
        for name in [UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification, UIScene.didActivateNotification] {
            center.addObserver(self, selector: #selector(sceneChanged(_:)), name: name, object: nil)
        }
        if observesWindowFocus {
            center.addObserver(self, selector: #selector(sceneChanged(_:)), name: UIScene.didDisconnectNotification, object: nil)
            // SwiftUI can construct the model after an existing window has already activated.
            if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.session.role == .windowApplication && $0.activationState == .foregroundActive }) {
                observeWindow(scene)
                windowFocusChanged(scene)
            }
        }
        center.addObserver(self, selector: #selector(lockApp), name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
        isBlocked = isDeviceJailbroken
    }

    @objc func sceneChanged(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene,
              scene.session.role == .windowApplication else { return }
        switch notification.name {
        case UIScene.willDeactivateNotification:
            if desktop { windowDidLoseFocus(scene) } else { showPrivacyCover(in: scene) }
        case UIScene.didEnterBackgroundNotification:
            showPrivacyCover(in: scene)
            background()
        case UIScene.didActivateNotification:
            if observesWindowFocus {
                observeWindow(scene)
                windowFocusChanged(scene)
            } else {
                activate()
            }
        case UIScene.didDisconnectNotification:
            guard scene === observedScene else { return }
            if let focusRegistration { scene.unregisterForTraitChanges(focusRegistration) }
            focusRegistration = nil
            observedScene = nil
            windowFocusLost = true
            inactive = true
            coverRevision += 1
            privacyWindow?.isHidden = true
            privacyWindow = nil
            lockApp()
        default: break
        }
    }

    /// A window can remain foregroundActive while the user works in another app.
    private func observeWindow(_ scene: UIWindowScene) {
        guard observedScene !== scene else { return }
        if let focusRegistration { observedScene?.unregisterForTraitChanges(focusRegistration) }
        observedScene = scene
        focusRegistration = scene.registerForTraitChanges([UITraitActiveAppearance.self]) {
            [weak self] (scene: UIWindowScene, _: UITraitCollection) in
            self?.windowFocusChanged(scene)
        }
    }

    private func windowFocusChanged(_ scene: UIWindowScene) {
        guard scene === observedScene else { return }
        // On iPad a system prompt may deactivate the scene temporarily. The
        // normal deactivation path covers it until didActivate rechecks focus.
        guard desktop || scene.activationState == .foregroundActive else { return }
        let appearance = scene.traitCollection.activeAppearance
        guard scene.activationState == .foregroundActive,
              appearance == .active || (!desktop && appearance == .unspecified) else {
            windowDidLoseFocus(scene)
            return
        }
        windowFocusLost = false
        activate()
    }

    private func windowDidLoseFocus(_ scene: UIWindowScene) {
        showPrivacyCover(in: scene)
        guard !windowFocusLost else { return }
        windowFocusLost = true
        if interruption.shouldLock(authorizing: security.isAuthorizing) {
            lockApp()
        } else if isLocked {
            // An initial unlock has no idle deadline yet. Bound a delayed response.
            timer?.cancel()
            timer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                self?.lockApp()
            }
        }
    }

    func setPhotosPickerPresented(_ presented: Bool) {
        guard observesWindowFocus else { return }
        interruption.pickingPhotos = presented && !isLocked
    }

    func setDocumentPickerPresented(_ presented: Bool) {
        guard observesWindowFocus else { return }
        interruption.pickingDocument = presented && !isLocked
    }

    func withSystemPrompt<Result>(_ operation: @MainActor () async -> Result) async -> Result {
        guard observesWindowFocus else { return await operation() }
        let generation = security.generation
        interruption.requestingPermission = true
        defer { if security.generation == generation { interruption.requestingPermission = false } }
        return await operation()
    }

    private func showPrivacyCover(in scene: UIWindowScene) {
        inactive = true
        coverRevision += 1
        guard privacyWindow == nil else { return }

        let shield = PrivacyWindow(windowScene: scene)
        shield.windowLevel = .init(rawValue: UIWindow.Level.alert.rawValue - 1)
        shield.backgroundColor = .black
        let controller = PrivacyController()
        controller.view = PrivacyShield.makeLock()
        shield.rootViewController = controller
        privacyWindow = shield
        shield.isHidden = false
    }

    private func background() {
        guard deadlines.enteredBackground == nil else { return }
        deadlines.enteredBackground = .now
        // Suspension may occur before a delayed timer can run. Face ID alone
        // deactivates the scene and never enters this branch.
        lockApp()
    }

    private func activate() {
        isBlocked = isDeviceJailbroken
        if isBlocked || isCaptured || (!isLocked && (deadlines.expired(at: .now) || !security.isUnlocked)) {
            lockApp()
        }
        deadlines.enteredBackground = nil
        scheduleLock()
        // Let SwiftUI apply a lock first. Only a newer deactivation may cancel this removal.
        let revision = coverRevision
        let remove: () -> Void = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, revision == coverRevision else { return }
                privacyWindow?.isHidden = true
                privacyWindow = nil
                inactive = false
                resumePendingAction()
            }
        }
        if let controller = privacyWindow?.rootViewController as? PrivacyController {
            controller.afterAppearance(remove)
        } else {
            remove()
        }
    }

    func captureChanged(_ captured: Bool) {
        guard captured != isCaptured else { return }
        isCaptured = captured
        if captured { lockApp() }
    }

    @objc func lockApp() {
        if let owner = deadlines.nearbyOwner {
            _ = deadlines.endNearby(owner, at: .now)
            restoreDisplaySleep()
        }
        security.lock()
        interruption = WindowInterruptionPolicy()
        resumePendingAction()
        timer?.cancel()
        timer = nil
        isLocked = true
        presentationID = UUID()
        onLock?()
    }

    private func resumePendingAction() {
        let pending = awaitingActivation
        awaitingActivation = nil
        pending?.resume()
    }

    /// Face ID can complete before the scene is active. Keep the current root until the
    /// privacy cover is gone. Entering the background or locking cancels this unlock.
    func waitForActivation() async throws {
        let generation = security.generation
        if inactive && deadlines.enteredBackground == nil {
            guard awaitingActivation == nil else { throw CancellationError() }
            await withCheckedContinuation { awaitingActivation = $0 }
        }
        try Task.checkCancellation()
        guard generation == security.generation, !inactive, !isBlocked, !isCaptured,
              deadlines.enteredBackground == nil else { throw CancellationError() }
    }

    func unlockApp(creating: Bool = false) async throws {
        do { try await waitForActivation() }
        catch { lockApp(); throw error }
        guard security.isUnlocked else {
            lockApp()
            throw CancellationError()
        }
        if creating {
            autoLock = AutoLockPreferences()
            autoLock.save()
        }
        deadlines = LockDeadlines()
        deadlines.preferences = autoLock
        isLocked = false
        scheduleLock()
    }

    @discardableResult
    func recordActivity() -> Bool {
        guard !isLocked, deadlines.enteredBackground == nil, !windowFocusLost else { return false }
        guard !deadlines.expired(at: .now), security.isUnlocked else {
            lockApp()
            return false
        }
        deadlines.lastActivity = .now
        security.extendSession()
        scheduleLock()
        return true
    }

    func updateAutoLock(_ preferences: AutoLockPreferences) {
        guard !inactive, recordActivity() else { return }
        deadlines.preferences = preferences
        autoLock = preferences
        preferences.save()
        scheduleLock()
    }

    func beginPhoto(_ owner: UUID) throws {
        guard !inactive, !windowFocusLost, !isLocked, security.isUnlocked else { throw CancellationError() }
        guard deadlines.beginPhoto(owner, at: .now) else {
            if deadlines.expired(at: .now) { lockApp() }
            throw CancellationError()
        }
        security.extendSession()
        scheduleLock()
    }

    func endPhoto(_ owner: UUID) {
        guard !isLocked, deadlines.photoOwner == owner else { return }
        guard deadlines.endPhoto(owner, at: .now), security.isUnlocked else { lockApp(); return }
        security.extendSession()
        scheduleLock()
    }

    func playbackAdvanced(playing: Bool, session: UUID) {
        guard session == security.generation, !inactive, !isLocked, !windowFocusLost,
              deadlines.canCountPlayback(playing: playing, at: .now) else { return }
        recordActivity()
    }

    func beginNearby(_ owner: UUID) throws {
        guard !inactive, !windowFocusLost, !isLocked, security.isUnlocked,
              deadlines.beginNearby(owner, at: .now) else { throw CancellationError() }
        security.extendSession()
        #if targetEnvironment(macCatalyst)
        displayActivity = ProcessInfo.processInfo.beginActivity(
            options: .idleDisplaySleepDisabled, reason: "Nearby vault transfer")
        #else
        previousIdleSetting = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        #endif
        scheduleLock()
    }

    func nearbyCopyProgress(_ owner: UUID) {
        guard deadlines.nearbyOwner == owner, !inactive,
              deadlines.lastActivity.duration(to: .now) >= .seconds(15) else { return }
        recordActivity()
    }

    func endNearby(_ owner: UUID) {
        guard deadlines.endNearby(owner, at: .now) else { return }
        restoreDisplaySleep()
        guard !isLocked else { return }
        guard !deadlines.expired(at: .now), security.isUnlocked else { lockApp(); return }
        security.extendSession()
        scheduleLock()
    }

    private func restoreDisplaySleep() {
        #if targetEnvironment(macCatalyst)
        if let displayActivity { ProcessInfo.processInfo.endActivity(displayActivity) }
        displayActivity = nil
        #else
        if let previousIdleSetting { UIApplication.shared.isIdleTimerDisabled = previousIdleSetting }
        previousIdleSetting = nil
        #endif
    }

    private func scheduleLock() {
        timer?.cancel()
        guard !isLocked else { return }
        let deadline = deadlines.idleDeadline
        timer = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard !Task.isCancelled, let self, deadlines.expired(at: .now) else { return }
            lockApp()
        }
    }

    // MARK: - Jailbreak Detection
    
    var isDeviceJailbroken: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return checkJailbreakIndicators()
        #endif
    }
    
    private func checkJailbreakIndicators() -> Bool {
        var jailbreakPaths = [
            "/Applications/Cydia.app",
            "/Applications/Sileo.app",
            "/Applications/Zebra.app",
            "/Library/MobileSubstrate/MobileSubstrate.dylib",
            "/etc/apt",
            "/private/var/lib/apt/",
            "/private/var/lib/cydia",
            "/private/var/stash",
            "/var/cache/apt",
            "/var/lib/cydia",
            "/var/tmp/cydia.log"
        ]
        // A shell and SSH are standard macOS software.
        if !desktop { jailbreakPaths += ["/bin/bash", "/usr/sbin/sshd", "/usr/bin/ssh"] }

        for path in jailbreakPaths {
            if FileManager.default.fileExists(atPath: path) {
                return true
            }
        }
        
        let suspiciousDylibs = [
            "SubstrateLoader.dylib",
            "SSLKillSwitch2.dylib",
            "SSLKillSwitch.dylib",
            "MobileSubstrate.dylib",
            "TweakInject.dylib",
            "CydiaSubstrate",
            "cynject",
            "CustomWidgetIcons",
            "PreferenceLoader",
            "RocketBootstrap",
            "WeeLoader"
        ]
        
        if let envPointer = getenv("DYLD_INSERT_LIBRARIES") {
            let immutablePointer = UnsafePointer<CChar>(envPointer)
            let loadedLibraries = String(cString: immutablePointer)
            for dylib in suspiciousDylibs {
                if loadedLibraries.contains(dylib) {
                    return true
                }
            }
        }
        
        return false
    }
}
