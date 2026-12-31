import PhotosUI
import LocalAuthentication
import UniformTypeIdentifiers
import SwiftUI

struct PhotoImportResult {
    let total: Int
    private(set) var saved = 0

    var fraction: Double? { total > 1 ? Double(saved) / Double(total) : nil }

    mutating func recordSave() { saved += 1 }

    static func failureMessage(_ error: Error) -> String {
        if let error = error as? MediaValidationError { return error.localizedDescription }
        if let error = error as? SecurityError { return error.localizedDescription }
        if let error = error as? SecureFileError { return error.localizedDescription }
        switch (error as? CocoaError)?.code {
        case .fileWriteOutOfSpace: return SecureFileError.noSpace.localizedDescription
        case .fileNoSuchFile, .fileReadNoSuchFile, .fileReadNoPermission: return SecureFileError.pickerUnavailable.localizedDescription
        default: return SecureFileError.fileCreationFailed.localizedDescription
        }
    }

    var incompleteMessage: String? {
        guard saved < total else { return nil }
        if total == 1 { return SecureFileError.fileCreationFailed.errorDescription }
        return String(localized: "Saved \(saved) of \(total) items. Your originals are still in Photos. Check the copies in your vault before trying again.", comment: "Incomplete import. First number is the saved count, second is the selected count.")
    }
}

@MainActor
final class ContentViewModel: ObservableObject {
    private let security = SecurityManager.shared
    private let storage = SecureFileManager.shared
    private let lifecycle = AppSecurityManager.shared

    @Published private(set) var state: VaultState = .checking
    @Published private(set) var showingSetupCompletion = false
    @Published private(set) var secureFiles: [SecureFile] = []
    @Published private(set) var isLoading = false
    @Published private(set) var savingProgress: (label: String, fraction: Double?)?
    @Published private(set) var transfer: VaultTransfer?
    @Published var message: String?
    #if targetEnvironment(macCatalyst)
    @Published var importNotice: String?
    #endif
    private var pendingBackup: BackupHandoff?
    private var importInterrupted = false
    private var importTask: Task<Void, Never>?

    init() {
        TransferWorkspace.removeAbandoned()
        lifecycle.onLock = { [weak self] in
            guard let self else { return }
            if let transfer {
                pendingBackup = transfer.handoffOnLock()
                transfer.cancel()
                self.transfer = nil
                isLoading = false
            }
            if let importTask {
                importInterrupted = savingProgress != nil
                importTask.cancel()
                self.importTask = nil
                // A provider can take time to return after cancellation. Allow a fresh login now.
                isLoading = false
            }
            secureFiles = []
            showingSetupCompletion = false
            savingProgress = nil
            message = nil
            #if targetEnvironment(macCatalyst)
            importNotice = nil
            #endif
        }
    }

    func checkVault() async {
        do {
            let status = try await security.setupState()
            if status == .new, try storage.hasStoredFiles() {
                state = .unavailable
            } else {
                state = status
            }
        } catch { state = .unavailable }
    }

    func supportedBiometry() async -> LABiometryType { await security.supportedBiometry() }

    func finishSetup() {
        guard showingSetupCompletion, lifecycle.recordActivity() else { return }
        showingSetupCompletion = false
    }

    func unlock(password: String) async {
        guard state == .locked else { return }
        do { try await authenticate(password: password, creating: false) }
        catch { report(error) }
    }

    func createVault(password: String, acknowledgment: LossAcknowledgment) async throws {
        guard state == .new, !isLoading else { throw CancellationError() }
        do { try await authenticate(password: password, creating: true) }
        catch {
            // Creation can fail after credentials have already been written.
            if state == .new { throw error }
            report(error)
        }
    }

    private func authenticate(password: String, creating: Bool) async throws {
        guard !isLoading else { throw CancellationError() }
        isLoading = true
        defer { isLoading = transfer != nil }
        do {
            if creating, try storage.hasStoredFiles() {
                state = .unavailable
                return
            }
            try await security.authenticate(password: password, creating: creating)
            // Choose the next screen before the lifecycle publishes the unlock.
            // Failed activation calls onLock and drops the pending completion.
            showingSetupCompletion = creating
            try await lifecycle.unlockApp(creating: creating)
        } catch {
            if creating { await checkVault() }
            throw error
        }
        state = .locked
        await reloadLibrary()
        guard !lifecycle.isLocked else { return }
        if let pendingBackup {
            self.pendingBackup = nil
            if !creating, message == nil {
                let flow = try VaultTransfer(files: secureFiles)
                if flow.resumeBackup(pendingBackup) {
                    transfer = flow
                } else {
                    flow.cancel()
                    message = String(localized: "Couldn’t resume this backup. Start again and save the new key.", comment: "Backup selection missing or handoff timed out.")
                }
            }
        }
        if importInterrupted {
            importInterrupted = false
            if message == nil {
                message = String(localized: "Import stopped when your vault locked. Check which items were saved before trying again. Your originals are still in Photos.", comment: "Shown after unlocking following an interrupted Photos import")
            }
        }
    }

    func beginTransfer() {
        guard !isLoading, transfer == nil, lifecycle.recordActivity() else { return }
        do {
            transfer = try VaultTransfer(files: secureFiles)
            isLoading = true
        } catch { report(error) }
    }

    func endTransfer() {
        guard let transfer else { return }
        transfer.cancel()
        self.transfer = nil
        isLoading = false
        if transfer.copied > 0 && !transfer.action.needsSelection {
            Task { await refresh() }
        }
    }

    func refresh() async {
        guard !isLoading, lifecycle.recordActivity() else { return }
        isLoading = true
        defer { isLoading = false }
        await reloadLibrary()
    }

    private func reloadLibrary() async {
        let session = security.generation
        do {
            let files = try await storage.listSecureFiles()
            try security.validateSession(session)
            guard !lifecycle.isLocked else { return }
            secureFiles = files
        } catch {
            if session == security.generation, !lifecycle.isLocked { report(error) }
        }
    }

    struct AuthorizedFile: Identifiable {
        let file: SecureFile
        let reader: VaultMediaReader
        var id: URL { file.id }
    }

    /// Never present the viewer while the system biometric UI is still onscreen.
    func authorizeViewing(_ file: SecureFile) async -> AuthorizedFile? {
        guard !isLoading, lifecycle.recordActivity() else { return nil }
        isLoading = true
        defer { isLoading = false }
        let attempt = security.generation
        do {
            let reader = try await security.authorizeViewing(at: file.url)
            try await lifecycle.waitForActivation()
            try security.validateSession(attempt)
            return AuthorizedFile(file: file, reader: reader)
        } catch {
            report(error)
            return nil
        }
    }

    func makeMovieWriter() async throws -> VaultMediaWriter {
        guard !isLoading, lifecycle.recordActivity() else { throw CancellationError() }
        return try storage.makeWriter(type: .video, uti: UTType.mpeg4Movie.identifier)
    }

    func saveFromPhotoLibrary(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty, !isLoading, lifecycle.recordActivity() else { return }
        #if targetEnvironment(macCatalyst)
        importNotice = nil
        #endif
        isLoading = true
        let attempt = security.generation
        let task = Task { await self.importItems(items, attempt: attempt) }
        importTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard importTask == task else { return }
        importTask = nil
        savingProgress = nil
        isLoading = false
    }

    private func importItems(_ items: [PhotosPickerItem], attempt: UUID) async {
        var result = PhotoImportResult(total: items.count)
        var singleFailure: String?
        for (index, item) in items.enumerated() {
            guard attempt == security.generation, !Task.isCancelled else { break }
            let label = String(localized: "Encrypting \(index + 1) of \(items.count)…", comment: "Import progress, current item and total")
            savingProgress = (label, result.fraction)
            do {
                try await storage.saveFromPhotoLibrary(item)
                guard attempt == security.generation, !Task.isCancelled else { break }
                result.recordSave()
                savingProgress = (label, result.fraction)
            } catch is CancellationError {
                break
            } catch {
                if items.count == 1 { singleFailure = PhotoImportResult.failureMessage(error) }
            }
        }
        guard attempt == security.generation, !lifecycle.isLocked else { return }
        await reloadLibrary()
        guard attempt == security.generation, !lifecycle.isLocked, message == nil else { return }
        if let incomplete = singleFailure ?? result.incompleteMessage {
            #if targetEnvironment(macCatalyst)
            // A Catalyst alert takes focus from the vault window. Keep this
            // noninteractive status in the library and preserve the focus lock.
            importNotice = incomplete
            AccessibilityNotification.Announcement(incomplete).post()
            #else
            message = incomplete
            #endif
        } else {
            AccessibilityNotification.Announcement(String(localized: "Import complete", comment: "VoiceOver confirmation after saving media")).post()
        }
    }

    func saveFromCamera(_ media: CapturedMedia) async {
        guard !isLoading, lifecycle.recordActivity() else {
            if case .video(let writer) = media { writer.cancel() }
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            try await storage.saveFromCamera(media)
            await reloadLibrary()
        } catch { report(error) }
    }

    func deleteFile(_ file: SecureFile) {
        guard !isLoading, lifecycle.recordActivity() else { return }
        do {
            try storage.deleteMedia(at: file.url)
            secureFiles.removeAll { $0.id == file.id }
        } catch { report(error) }
    }

    func changePassword(old: String, new: String) async throws {
        guard !isLoading, lifecycle.recordActivity() else { throw CancellationError() }
        isLoading = true
        defer { isLoading = false }
        try await security.changePassword(old: old, new: new)
        try await lifecycle.waitForActivation()
    }

    func lock() { lifecycle.lockApp() }

    func resetEverything() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            try await security.authorizeReset()
            try await lifecycle.waitForActivation()
        }
        catch { report(error); return }

        lock()
        pendingBackup = nil
        importInterrupted = false
        state = .checking
        do {
            try storage.deleteAllSecureFiles()
            try await security.resetSecurity()
            await checkVault()
        } catch {
            await checkVault()
            message = String(localized: "Erasure didn’t finish. Some data may already be gone. Unlock your device and try erasing again.", comment: "Partial failure during full vault reset")
        }
    }

    private func report(_ error: Error) {
        guard !(error is CancellationError) else { return }
        message = Self.description(for: error)
    }

    static func description(for error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription { return description }
        return String(localized: "Couldn’t complete this action. Check available storage and try again.", comment: "Fallback error without exposing system file paths")
    }
}
