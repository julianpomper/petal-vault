import AVFoundation
import Combine
import Foundation

extension NearbyLink: TransferEndpoint {}

/// One presentation owns one operation. Nothing here is shared between vaults
/// or restored across launches. A lock revokes it synchronously via the owner.
@MainActor
final class VaultTransfer: ObservableObject, Identifiable {
    enum Action: CaseIterable {
        case send, receive, backup, restore
        var needsSelection: Bool { self == .send || self == .backup }
        var nearby: Bool { self == .send || self == .receive }
    }

    enum Phase {
        case menu, selection, authenticate, working, pair, scan, invite, compare, waiting
        case recovery, confirmKey, chooseFile, enterKey, verifying, review, copying, save, finished, stopped
    }

    let files: [SecureFile]
    let hasUnreadableItems: Bool
    private let lifecycle = AppSecurityManager.shared
    private let generation = SecurityManager.shared.generation
    private let storage: TransferStorage
    private var operation: Task<Void, Never>?
    private var connection: NearbyLink?
    private var backup: VerifiedBackup?
    private var workspace: TransferWorkspace?
    private var revoked = false
    private let nearbyOwner = UUID()
    @Published private(set) var keepingAwake = false
    private var processed: Int64 = 0
    private var plannedBytes: Int64 = 0
    private var lastUpdate = ContinuousClock.now
    private var recordingReceipt = false
    private var expectingEnd = false
    private(set) var action: Action = .receive
    private(set) var manifest: TransferManifest?
    private(set) var key: BackupRecoveryKey?
    private var handoff: BackupHandoff?
    private var copiedKey = false
    var resumingBackup: Bool { handoff != nil || (action == .backup && phase == .authenticate && key != nil) }
    private(set) var comparison = ""
    private(set) var invitation: String?
    private(set) var failure: String?
    private(set) var unconfirmed = 0
    @Published private(set) var phase: Phase = .menu
    @Published private(set) var progress: Double = 0
    @Published private(set) var copied = 0
    @Published private(set) var skipped = 0
    @Published private(set) var position = 0
    @Published var selected = Set<URL>()
    @Published var dialog = BackupDialog()
    var exportFile: URL? { phase == .save ? workspace?.archive : nil }

    init(files: [SecureFile]) throws {
        hasUnreadableItems = files.contains { $0.fileType == .unknown }
        self.files = files.filter { $0.fileType != .unknown }
        storage = try TransferStorage()
    }

    func copyRecoveryKey() -> Bool {
        guard phase == .recovery, !revoked, let key, lifecycle.recordActivity(),
              (try? check()) != nil else { return false }
        RecoveryClipboard.copy(key)
        copiedKey = true
        return true
    }

    /// The owner immediately cancels this transfer. Never resume a writer,
    /// authenticated session, or even a reviewed plan after a lock.
    func handoffOnLock() -> BackupHandoff? {
        guard !revoked, action == .backup, copiedKey,
              [.recovery, .confirmKey, .authenticate].contains(phase) else { return nil }
        if let handoff { return handoff }
        guard let key else { return nil }
        return try? BackupHandoff(key: key, selection: selected)
    }

    func resumeBackup(_ pending: BackupHandoff) -> Bool {
        guard phase == .menu, !revoked, let selection = pending.match(in: files.map(\.id)) else { return false }
        selected = selection
        action = .backup
        handoff = pending
        copiedKey = true
        phase = .confirmKey
        return true
    }

    func choose(_ action: Action) {
        guard phase == .menu, lifecycle.recordActivity() else { return }
        self.action = action
        phase = action.needsSelection ? .selection : .authenticate
    }

    func selectNext() {
        guard phase == .selection, !selected.isEmpty, selected.count <= TransferManifest.maximumCount,
              lifecycle.recordActivity() else { return }
        phase = .authenticate
    }

    func back() {
        guard !resumingBackup, lifecycle.recordActivity() else { return }
        switch phase {
        case .selection: selected.removeAll(); phase = .menu
        case .authenticate: phase = action.needsSelection ? .selection : .menu
        case .confirmKey: phase = .recovery
        case .scan: phase = .pair
        default: break
        }
    }

    func keepActive() { _ = lifecycle.recordActivity() }

    func authenticate(_ password: String) {
        guard phase == .authenticate, !password.isEmpty else { return }
        run(.working) { [self] in
            try await storage.reauthenticate(password: password)
            try check()
            if action.needsSelection {
                let plan = try await storage.manifest(for: files.filter { selected.contains($0.id) })
                try check()
                try plan.validate()
                manifest = plan
            }
            switch action {
            case .send, .receive:
                try lifecycle.beginNearby(nearbyOwner)
                keepingAwake = true
                phase = .pair
            case .backup:
                if key != nil {
                    phase = .review
                } else {
                    key = BackupRecoveryKey()
                    phase = .recovery
                }
            case .restore: phase = .chooseFile
            }
        }
    }

    func startScanning() {
        guard phase == .pair else { return }
        run(.working) { [self] in
            if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                _ = await lifecycle.withSystemPrompt { await AVCaptureDevice.requestAccess(for: .video) }
            }
            try await lifecycle.waitForActivation()
            try check()
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { throw CameraFailure.unavailable }
            phase = .scan
        }
    }

    func scanFailed() {
        guard phase == .scan else { return }
        stop(CameraFailure.unavailable)
    }

    func pair(scanning code: String? = nil) {
        guard phase == (code == nil ? .pair : .scan), action.nearby else { return }
        run(.working) { [self] in
            let link = try NearbyLink(role: action == .send ? .send : .receive, scanning: code)
            connection = link
            link.onDisconnect { [weak self, weak link] in
                Task { @MainActor in
                    guard let self, let link, self.connection === link, !self.expectingEnd else { return }
                    self.stop(NearbyLink.Failure.disconnected)
                }
            }
            if code == nil {
                invitation = link.invitation
                phase = .invite
            }
            let number = try await link.connect()
            try check()
            invitation = nil
            comparison = number
            phase = .compare
        }
    }

    func confirmMatch() {
        guard phase == .compare, let connection else { return }
        run(.waiting) { [self] in
            try await connection.confirm()
            try check()
            let pipe = TransferPipe(endpoint: connection)
            if action == .receive {
                let plan = try await pipe.readOffer()
                try check()
                manifest = plan
            }
            phase = .review
        }
    }

    func requestKeyCheck() {
        guard phase == .recovery, lifecycle.recordActivity() else { return }
        phase = .confirmKey
    }

    func confirmRecoveryKey(_ value: String) -> Bool {
        guard phase == .confirmKey, !revoked, lifecycle.recordActivity(),
              let candidate = try? BackupRecoveryKey(parsing: value) else { return false }
        if let handoff {
            guard !handoff.expired else {
                failure = String(localized: "The five minutes to resume have passed. Create a new backup with a new key.", comment: "Expired backup handoff.")
                phase = .stopped
                cancel()
                return false
            }
            guard let resumed = handoff.resume(candidate) else { return false }
            key = resumed
            self.handoff = nil
            phase = .authenticate
            return true
        }
        guard let key, candidate == key else { return false }
        phase = .review
        return true
    }

    func chooseDocument() {
        guard !revoked, phase == .chooseFile || exportFile != nil,
              lifecycle.recordActivity(), dialog.begin(phase == .save ? .save : .open) else { return }
        lifecycle.setDocumentPickerPresented(true)
    }

    func finishDialog(_ kind: BackupDialog.Kind, result: Result<URL, Error>?) {
        guard !revoked, dialog.finish(kind) else { return }
        lifecycle.setDocumentPickerPresented(false)
        guard let result else { return }
        do {
            let url = try result.get()
            guard url.isFileURL else { throw TransferError.invalid }
            switch kind {
            case .save:
                guard phase == .save else { return }
                complete()
            case .open:
                guard phase == .chooseFile else { return }
                run(.working, userAction: false) { [self] in
                    try await lifecycle.waitForActivation()
                    try check()
                    let area = try TransferWorkspace()
                    workspace = area
                    try await area.importDocument(url)
                    try check()
                    phase = .enterKey
                }
            }
        } catch {
            if (error as? CocoaError)?.code != .userCancelled { stop(error) }
        }
    }

    func verify(_ value: String) {
        guard phase == .enterKey, let workspace else { return }
        run(.verifying) { [self] in
            let recovery = try BackupRecoveryKey(parsing: value)
            let verified = try await VerifiedBackup.open(url: workspace.archive, key: recovery) { [weak self] done, total in
                guard let self else { throw CancellationError() }
                try await self.updateVerification(done, total)
            }
            try check()
            backup = verified
            manifest = verified.manifest
            progress = 0
            phase = .review
        }
    }

    func accept() {
        guard phase == .review, let plan = manifest else { return }
        run(action == .send ? .waiting : .copying) { [self] in
            plannedBytes = plan.total
            switch action {
            case .send:
                guard let connection else { throw TransferError.interrupted }
                try await send(plan, over: TransferPipe(endpoint: connection))
            case .receive:
                guard let connection else { throw TransferError.interrupted }
                try await receive(plan, over: TransferPipe(endpoint: connection))
            case .backup:
                try TransferWorkspace.checkSpace(plan.total)
                try await export(plan)
                return
            case .restore:
                guard let backup else { throw TransferError.interrupted }
                try await restore(plan, from: backup)
            }
            try check()
            complete()
        }
    }

    @concurrent private static func makeBackup(at url: URL, key: BackupRecoveryKey, plan: TransferManifest) async throws -> BackupWriter {
        try Task.checkCancellation()
        return try BackupWriter(url: url, key: key, manifest: plan)
    }

    private func export(_ plan: TransferManifest) async throws {
        guard let key else { throw TransferError.interrupted }
        let area = try TransferWorkspace()
        workspace = area
        let writer = try await Self.makeBackup(at: area.archive, key: key, plan: plan)
        self.key = nil
        do {
            for (index, item) in plan.items.enumerated() {
                position = index + 1
                try await stream(item) { try await writer.append($0) }
            }
            try check()
            try await writer.finish()
            try check()
            phase = .save
        } catch {
            await writer.cancel()
            throw error
        }
    }

    private func restore(_ plan: TransferManifest, from backup: VerifiedBackup) async throws {
        for (index, item) in plan.items.enumerated() {
            try check()
            position = index + 1
            guard try await storage.begin(item) else { skip(item); continue }
            try await backup.readItem(at: index) { [weak self] bytes in
                guard let self else { throw CancellationError() }
                try await self.stage(bytes)
            }
            try check()
            try await storage.commit()
            copied += 1
        }
    }

    private func send(_ plan: TransferManifest, over pipe: TransferPipe) async throws {
        try await pipe.offer(plan)
        try await pipe.expect(.accept, index: plan.items.count)
        try check()
        phase = .copying
        for (index, item) in plan.items.enumerated() {
            position = index + 1
            guard try await pipe.wantsItem(index: index) else { skip(item); continue }
            try await stream(item) { bytes in try await pipe.writeChunk(bytes, index: index) }
            recordingReceipt = true
            try await pipe.signal(.end, index: index)
            try await pipe.expect(.stored, index: index)
            recordingReceipt = false
            copied += 1
        }
        try await pipe.signal(.complete, index: plan.items.count)
        expectingEnd = true
        try await pipe.expect(.acknowledged, index: plan.items.count)
    }

    private func receive(_ plan: TransferManifest, over pipe: TransferPipe) async throws {
        try await pipe.signal(.accept, index: plan.items.count)
        for (index, item) in plan.items.enumerated() {
            try check()
            position = index + 1
            guard try await storage.begin(item) else {
                skip(item)
                try await pipe.signal(.skip, index: index)
                continue
            }
            try await pipe.signal(.ready, index: index)
            var remaining = item.length
            while remaining > 0 {
                var chunk = try await pipe.readChunk(index: index, remaining: remaining)
                defer { chunk.resetBytes(in: chunk.indices) }
                try await stage(chunk)
                remaining -= Int64(chunk.count)
            }
            try await pipe.expect(.end, index: index)
            try check()
            try await storage.commit { [weak self] in self?.connection?.isConnected == true }
            copied += 1
            try await pipe.signal(.stored, index: index)
        }
        try await pipe.expect(.complete, index: plan.items.count)
        expectingEnd = true
        try await pipe.signal(.acknowledged, index: plan.items.count)
    }

    private func stage(_ bytes: Data) async throws {
        try check()
        try await storage.append(bytes)
        if keepingAwake { lifecycle.nearbyCopyProgress(nearbyOwner) }
        advance(Int64(bytes.count))
    }

    private func stream(_ item: TransferItem, write: (Data) async throws -> Void) async throws {
        try check()
        let reader = try await storage.open(item)
        defer { reader.close() }
        var offset: Int64 = 0
        while offset < item.length {
            try check()
            let start = offset
            let length = min(Int64(TransferPipe.chunkSize), item.length - start)
            var chunk = try await Task.detached(priority: .userInitiated) {
                try reader.read(offset: start, count: Int(length))
            }.value
            defer { chunk.resetBytes(in: chunk.indices) }
            try check()
            try await write(chunk)
            if keepingAwake { lifecycle.nearbyCopyProgress(nearbyOwner) }
            offset += length
            advance(length)
        }
    }

    private func updateVerification(_ done: Int64, _ total: Int64) throws {
        try check()
        updateProgress(done, total)
    }

    private func skip(_ item: TransferItem) {
        skipped += 1
        advance(item.length)
    }

    private func advance(_ length: Int64) {
        processed += length
        updateProgress(processed, plannedBytes)
    }

    private func updateProgress(_ done: Int64, _ total: Int64) {
        guard total > 0, done == total || lastUpdate.duration(to: .now) >= .milliseconds(65) else { return }
        lastUpdate = .now
        progress = min(1, Double(done) / Double(total))
    }

    private func check() throws {
        try Task.checkCancellation()
        guard !revoked, !lifecycle.isLocked else { throw CancellationError() }
        try SecurityManager.shared.validateSession(generation)
    }

    private func run(_ next: Phase, userAction: Bool = true, _ work: @escaping @MainActor () async throws -> Void) {
        guard !revoked, operation == nil, !userAction || lifecycle.recordActivity() else { return }
        phase = next
        operation = Task {
            defer { operation = nil }
            do {
                try check()
                try await work()
            } catch {
                if !revoked { stop(error) }
            }
        }
    }

    private func complete() {
        if action == .backup { copied = manifest?.items.count ?? 0 }
        connection?.finish()
        connection = nil
        progress = 1
        phase = .finished
        cancel()
    }

    func stop(_ error: Error = CancellationError()) {
        guard !revoked else { return }
        if recordingReceipt { unconfirmed = 1 }
        failure = Self.explain(error)
        phase = .stopped
        cancel()
    }

    func cancel() {
        guard !revoked else { return }
        revoked = true
        operation?.cancel()
        connection?.cancel()
        connection = nil
        storage.cancel()
        if keepingAwake {
            keepingAwake = false
            lifecycle.endNearby(nearbyOwner)
        }
        key = nil
        handoff = nil
        invitation = nil
        comparison = ""
        if let backup { Task { await backup.close() } }
        backup = nil
        workspace?.discard()
        workspace = nil
        dialog.cancel()
        lifecycle.setDocumentPickerPresented(false)
    }
}

extension VaultTransfer {
    static func explain(_ error: Error) -> String {
        if let failure = error as? NearbyLink.Failure {
            switch failure {
            case .wrongRole:
                return String(localized: "Choose Send on one device and Receive on the other.", comment: "Nearby roles must differ.")
            case .expired, .invalidInvitation, .authentication:
                return String(localized: "Couldn’t verify this pairing. Start again with a fresh code on the other device.", comment: "Pairing failed or expired.")
            default:
                return String(localized: "Connection lost. Keep both apps open, check Local Network access and Wi-Fi, then pair again.", comment: "Local transfer error.")
            }
        }
        if error is BackupError {
            return String(localized: "Check the recovery key and use the original, complete backup file.", comment: "Archive authentication or format error.")
        }
        if error as? TransferError == .space || (error as? CocoaError)?.code == .fileWriteOutOfSpace {
            return String(localized: "Free up space on this device and try again.", comment: "Insufficient local storage.")
        }
        if error as? TransferError == .unreadableIndex {
            return String(localized: "An existing item couldn’t be checked for duplicates. Keep your originals and try a different vault.", comment: "Stop rather than overwriting unreadable items.")
        }
        if error as? TransferError == .limit {
            return String(localized: "Choose fewer items. A transfer can include up to 5,000 items, 64 GiB per video and 512 GiB in total.", comment: "Transfer size limits.")
        }
        if error is SecurityError || error is CameraFailure || error is MediaValidationError || error is SecureEnclaveError {
            return ContentViewModel.description(for: error)
        }
        if error is CancellationError {
            return String(localized: "The operation was cancelled. Your original items are unchanged.", comment: "Stopped a transfer.")
        }
        return String(localized: "Couldn’t finish the transfer. Check the source files and available storage.", comment: "Safe transfer failure without device or file details.")
    }
}
