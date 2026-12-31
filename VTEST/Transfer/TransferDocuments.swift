import Darwin
import SwiftUI
import UniformTypeIdentifiers

/// Exports contain only ciphertext. Treat protected import snapshots as
/// untrusted until VerifiedBackup has authenticated every segment.
struct TransferWorkspace: Sendable {
    private static let root = URL.cachesDirectory.appending(path: "PetalTransfers", directoryHint: .isDirectory)
    private let folder: URL
    let archive: URL

    init() throws {
        let id = UUID().uuidString
        folder = Self.root.appending(path: id, directoryHint: .isDirectory)
        archive = folder.appending(path: "Petal Vault \(id.prefix(8)).petalvault")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                              attributes: [.protectionKey: FileProtectionType.complete])
        try SecureFileManager.protect(folder)
    }

    func discard() { try? FileManager.default.removeItem(at: folder) }

    static func removeAbandoned() {
        let manager = FileManager.default
        guard let dirs = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for dir in dirs where UUID(uuidString: dir.lastPathComponent)?.uuidString == dir.lastPathComponent {
            try? manager.removeItem(at: dir)
        }
    }

    static func checkSpace(_ count: Int64) throws {
        // A provider can still fill the disk after this check. All writes remain fallible.
        guard count > 0, count <= TransferManifest.maximumBytes + 128 * 1024 * 1024 else { throw TransferError.limit }
        let resources = try URL.cachesDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = resources.volumeAvailableCapacityForImportantUsage, count + count / 500 + 8_388_608 > available {
            throw TransferError.space
        }
    }

    /// NSFileCoordinator explicitly allows cancel() from any thread. Keep the
    /// coordinator's other calls on the single thread performing the read.
    private struct ReadCancellation: @unchecked Sendable {
        let coordinator: NSFileCoordinator
        func cancel() { coordinator.cancel() }
    }

    /// A picker opened in place supplies a security-scoped URL. Keep that
    /// access only for the coordinated snapshot, never for key entry or restore.
    @concurrent func importDocument(_ source: URL) async throws {
        try Task.checkCancellation()
        guard source.isFileURL, source.pathExtension.lowercased() == "petalvault",
              source.startAccessingSecurityScopedResource() else { throw TransferError.invalid }
        defer { source.stopAccessingSecurityScopedResource() }
        let coordinator = NSFileCoordinator()
        let cancellation = ReadCancellation(coordinator: coordinator)
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            var coordinationError: NSError?
            var outcome: Result<Void, Error> = .failure(TransferError.invalid)
            coordinator.coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { url in
                outcome = Result { try snapshot(url) }
            }
            try Task.checkCancellation()
            if let coordinationError { throw coordinationError }
            try outcome.get()
        } onCancel: { cancellation.cancel() }
    }

    /// Copy from a single pinned, regular file. Reject obvious non-archives
    /// before writing anything, including a photo with a renamed extension.
    func snapshot(_ source: URL) throws {
        try Task.checkCancellation()
        guard source.isFileURL else { throw TransferError.invalid }
        let descriptor = source.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw TransferError.invalid }
        let input = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? input.close() }
        var status = stat()
        guard fstat(descriptor, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG else { throw TransferError.invalid }
        let prefixSize = backupVersion.count + VaultStreamCipher.headerSize
        guard status.st_size > Int64(prefixSize),
              let prefix = try? input.readExactly(prefixSize),
              prefix.starts(with: backupVersion),
              prefix[backupVersion.count] == UInt8(VaultStreamCipher.headerSize),
              let layout = try? VaultStreamCipher.Layout(file: input, start: Int64(backupVersion.count)),
              try input.offset() == UInt64(status.st_size),
              layout.byteCount >= 4 + 1 + 1, // Manifest length, manifest, media.
              layout.byteCount <= TransferManifest.maximumBytes + Int64(TransferManifest.maximumEncodedBytes) + 4
        else { throw BackupError.invalidArchive }
        try input.seek(toOffset: UInt64(prefixSize))
        try Self.checkSpace(status.st_size)
        try Task.checkCancellation()
        try prefix.write(to: archive, options: [.withoutOverwriting, .completeFileProtection])
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at: archive) } }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archive.path)
        try SecureFileManager.protect(archive)
        let output = try FileHandle(forWritingTo: archive)
        defer { try? output.close() }
        try output.seekToEnd()
        var remaining = status.st_size - Int64(prefixSize)
        while remaining > 0 {
            try Task.checkCancellation()
            let data = try input.readExactly(Int(min(remaining, Int64(VaultStreamCipher.segmentSize))))
            try Task.checkCancellation()
            try output.write(contentsOf: data)
            remaining -= Int64(data.count)
        }
        guard try input.read(upToCount: 1)?.isEmpty != false else { throw TransferError.invalid }
        try output.synchronize()
        try output.close()
        try Task.checkCancellation()
        completed = true
    }
}

/// Presentation bindings can become false before the system delivers its
/// result. Only the matching completion or cancellation ends a request.
struct BackupDialog {
    enum Kind { case open, save }
    private var pending: Kind?
    var showOpen = false
    var showSave = false

    mutating func begin(_ kind: Kind) -> Bool {
        guard pending == nil else { return false }
        pending = kind
        showOpen = kind == .open
        showSave = kind == .save
        return true
    }

    mutating func finish(_ kind: Kind) -> Bool {
        guard pending == kind else { return false }
        cancel()
        return true
    }

    mutating func cancel() { self = BackupDialog() }
}

extension UTType {
    static let vaultBackup = UTType(exportedAs: "dev.pomper.petalvault.backup", conformingTo: .data)
}

/// Present the staged ciphertext directly. SwiftUI's Transferable exporter
/// aborts building an NSFileWrapper for this file on iOS 27.2 and 27.3. The presenter
/// belongs to the transfer screen and outlives the picker dismissal.
struct BackupExportPresenter: UIViewControllerRepresentable {
    let archive: URL?
    let completion: (Result<URL, Error>?) -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        if let archive { controller.configure(archive: archive, completion: completion) }
        else { controller.revoke() }
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.revoke()
    }

    @MainActor final class Controller: UIViewController, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        private(set) var picker: UIDocumentPickerViewController?
        private var presented = false
        private var completion: ((Result<URL, Error>?) -> Void)?

        func configure(archive: URL, completion: @escaping (Result<URL, Error>?) -> Void) {
            guard picker == nil else { return }
            let picker = UIDocumentPickerViewController(forExporting: [archive], asCopy: true)
            self.picker = picker
            self.completion = completion
            picker.delegate = self
            picker.presentationController?.delegate = self
            presentIfReady()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            presentIfReady()
        }

        private func presentIfReady() {
            // The host can reappear while a full-screen picker is dismissing,
            // before UIKit has delivered the final delegate callback.
            guard !presented, viewIfLoaded?.window != nil, let picker,
                  presentedViewController == nil else { return }
            presented = true
            present(picker, animated: true)
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard urls.count == 1, let url = urls.first else {
                finish(controller, .failure(TransferError.invalid))
                return
            }
            finish(controller, .success(url))
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finish(controller, nil)
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            guard let picker, presentationController.presentedViewController === picker else { return }
            finish(picker, nil)
        }

        private func finish(_ controller: UIDocumentPickerViewController, _ result: Result<URL, Error>?) {
            guard controller === picker else { return }
            let callback = completion
            releasePicker()
            callback?(result)
        }

        private func releasePicker() {
            picker?.delegate = nil
            picker?.presentationController?.delegate = nil
            picker = nil
            presented = false
            completion = nil
        }

        func revoke() {
            guard let picker else { return }
            releasePicker()
            if picker.presentingViewController != nil { picker.dismiss(animated: false) }
        }
    }
}
