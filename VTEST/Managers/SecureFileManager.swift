import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class SecureFileManager {
    static let shared = SecureFileManager()
    private let fileManager = FileManager.default
    private let security = SecurityManager.shared
    private let secureDirectory: URL
    private var checkedStaging = false

    init(directory: URL = URL.documentsDirectory.appending(path: "SecureStorage", directoryHint: .isDirectory)) {
        secureDirectory = directory
    }

    private func prepareDirectory() throws {
        try fileManager.createDirectory(at: secureDirectory, withIntermediateDirectories: true,
                                        attributes: [.protectionKey: FileProtectionType.complete])
        try Self.protect(secureDirectory)
        guard !checkedStaging else { return }
        // Run once, before this manager can create a writer. Never remove completed
        // media, directories, links or unrelated hidden files.
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        for url in try fileManager.contentsOfDirectory(at: secureDirectory, includingPropertiesForKeys: Array(keys)) {
            let name = url.lastPathComponent
            guard name.hasPrefix("."), name.hasSuffix(".partial"),
                  let identifier = UUID(uuidString: String(name.dropFirst().dropLast(8))),
                  name == ".\(identifier.uuidString).partial" else { continue }
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            try fileManager.removeItem(at: url)
        }
        checkedStaging = true
    }

    nonisolated static func protect(_ url: URL) throws {
        var url = url
        var values = URLResourceValues()
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    func hasStoredFiles() throws -> Bool {
        try prepareDirectory()
        return try !fileManager.contentsOfDirectory(atPath: secureDirectory.path).isEmpty
    }

    func makeWriter(type: MediaType, uti: String?) throws -> VaultMediaWriter {
        try makeWriter(metadata: .init(type: type, uti: uti))
    }

    func makeTransferWriter(for item: TransferItem) throws -> VaultMediaWriter {
        try item.validate()
        return try makeWriter(metadata: .init(type: item.type, uti: item.uti,
                                              transferID: item.id, originalDate: item.created))
    }

    private func makeWriter(metadata: VaultFileCodec.Metadata) throws -> VaultMediaWriter {
        try prepareDirectory()
        let url = secureDirectory.appending(path: UUID().uuidString)
        return try security.makeWriter(at: url, metadata: metadata)
    }

    func deleteMedia(at url: URL) throws {
        guard security.isUnlocked else { throw SecurityError.mekNotAvailable }
        try fileManager.removeItem(at: url)
    }

    /// Reset must work before the user has unlocked or loaded a list.
    func deleteAllSecureFiles() throws {
        do { try fileManager.removeItem(at: secureDirectory) }
        catch CocoaError.fileNoSuchFile { }
    }

    func listSecureFiles() async throws -> [SecureFile] {
        guard security.isUnlocked else { throw SecurityError.mekNotAvailable }
        let session = security.generation
        try prepareDirectory()
        // Only filesystem metadata leaves the main actor. The master key stays
        // with SecurityManager and every batch rechecks the original session.
        let entries = try await Self.directoryEntries(in: secureDirectory)
        var files: [SecureFile] = []
        files.reserveCapacity(entries.count)
        for (index, entry) in entries.enumerated() {
            if index.isMultiple(of: 12) {
                await Task.yield()
                try security.validateSession(session)
            }
            let metadata = try? security.metadata(at: entry.url)
            files.append(SecureFile(url: entry.url, creationDate: metadata?.originalDate ?? entry.date,
                                    fileType: metadata?.type ?? .unknown, bytes: entry.size))
        }
        try security.validateSession(session)
        return files
    }

    /// Only read entries enumerated from our private directory. Neither the
    /// caller's URLs nor a remote manifest may supply paths for file I/O.
    func transferEntries(selecting selection: Set<URL>? = nil) async throws -> [URL: TransferItem] {
        let session = security.generation
        try security.validateSession(session)
        try prepareDirectory()
        let entries = try await Self.directoryEntries(in: secureDirectory)
        var result: [URL: TransferItem] = [:]
        for (index, entry) in entries.enumerated() {
            if index.isMultiple(of: 12) {
                await Task.yield()
                try security.validateSession(session)
            }
            if let selection, !selection.contains(entry.url) { continue }
            result[entry.url] = try security.transferItem(at: entry.url, created: entry.date)
        }
        try security.validateSession(session)
        return result
    }

    @concurrent private static func directoryEntries(in directory: URL) async throws -> [(url: URL, date: Date, size: Int)] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
        return try urls.compactMap { url -> (url: URL, date: Date, size: Int)? in
            try Task.checkCancellation()
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
            return (url, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
        }.sorted { $0.date > $1.date }
    }

    func saveFromPhotoLibrary(_ item: PhotosPickerItem) async throws {
        let attempt = security.generation
        let imported: EncryptedImport?
        do {
            imported = try await item.loadTransferable(type: EncryptedImport.self)
        } catch {
            try security.validateSession(attempt)
            if error is CancellationError { throw error }
            if (error as? CocoaError)?.code == .fileWriteOutOfSpace { throw error }
            imported = nil
        }
        try security.validateSession(attempt)
        let writer: VaultMediaWriter
        if let imported {
            // The provider succeeded. Never retry validation or storage failures as another import.
            writer = try imported.result.get()
        } else {
            // Some Photos providers vend a still as bytes but no usable file.
            // Never request a movie as in-memory Data or re-encode a Live Photo.
            guard item.supportedContentTypes.contains(where: { $0.conforms(to: .image) }) else {
                throw SecureFileError.pickerUnavailable
            }
            let still: PickerStill?
            do { still = try await item.loadTransferable(type: PickerStill.self) }
            catch {
                try security.validateSession(attempt)
                if error is CancellationError { throw error }
                throw SecureFileError.pickerUnavailable
            }
            try security.validateSession(attempt)
            guard let still else { throw SecureFileError.pickerUnavailable }
            writer = try still.result.get()
        }
        defer { writer.cancel() }
        try security.validateSession(attempt)
        try await security.commit(writer)
    }

    func saveFromCamera(_ media: CapturedMedia) async throws {
        switch media {
        case .image(let image):
            let writer = try makeWriter(type: .image, uti: UTType.jpeg.identifier)
            defer { writer.cancel() }
            try await Task.detached(priority: .userInitiated) {
                guard let frame = image.cgImage else { throw SecureFileError.fileCreationFailed }
                try VaultMediaValidation.checkPhotoDimensions(width: frame.width, height: frame.height)
                guard var data = image.jpegData(compressionQuality: 1) else { throw SecureFileError.fileCreationFailed }
                defer { data.resetBytes(in: data.indices) }
                try VaultMediaValidation.checkPhotoLength(Int64(data.count))
                try writer.append(data)
            }.value
            try await security.commit(writer)
        case .video(let writer):
            try await security.commit(writer)
        }
    }
}

/// Read the picker-owned URL only during the transfer callback. The only file
/// this app creates is the protected, encrypted staging file.
struct EncryptedImport: Transferable {
    let result: Result<VaultMediaWriter, Error>

    static var transferRepresentation: some TransferRepresentation {
        // Request a system-managed read-only copy. Asking Photos to open its
        // original in place can produce a missing file before this callback.
        FileRepresentation(importedContentType: .image) { received in
            await receive(received.file, type: .image)
        }
        FileRepresentation(importedContentType: .movie) { received in
            await receive(received.file, type: .video)
        }
    }

    private static func receive(_ url: URL, type: MediaType) async -> Self {
        do {
            let writer = try await stage(url, type: type) { type, uti in
                try SecureFileManager.shared.makeWriter(type: type, uti: uti)
            }
            return Self(result: .success(writer))
        } catch { return Self(result: .failure(error)) }
    }

    typealias MakeWriter = @MainActor @Sendable (MediaType, String?) throws -> VaultMediaWriter

    static func stage(_ url: URL, type: MediaType, makeWriter: MakeWriter) async throws -> VaultMediaWriter {
        try Task.checkCancellation()
        guard url.isFileURL else { throw MediaValidationError.unreadable }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        guard let length = Int64(exactly: try input.seekToEnd()), length > 0 else {
            throw MediaValidationError.unreadable
        }
        try input.seek(toOffset: 0)
        if type == .image {
            try VaultMediaValidation.checkPhotoLength(length)
            var bytes = try input.readExactly(Int(length))
            defer { bytes.resetBytes(in: bytes.indices) }
            guard try input.seekToEnd() == UInt64(length) else { throw MediaValidationError.unreadable }
            return try await stageStill(bytes, makeWriter: makeWriter)
        }
        guard type == .video else { throw MediaValidationError.unreadable }
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
        ])
        try await VaultMediaValidation.validateVideo(asset)
        try Task.checkCancellation()
        let writer = try await makeWriter(.video, UTType(filenameExtension: url.pathExtension)?.identifier)
        do {
            var remaining = length
            while remaining > 0 {
                try Task.checkCancellation()
                let count = min(remaining, Int64(VaultStreamCipher.segmentSize))
                var bytes = try input.readExactly(Int(count))
                defer { bytes.resetBytes(in: bytes.indices) }
                try writer.append(bytes)
                remaining -= count
            }
            guard try input.seekToEnd() == UInt64(length) else { throw MediaValidationError.unreadable }
            return writer
        } catch {
            writer.cancel()
            throw error
        }
    }

    static func stageStill(_ bytes: Data, makeWriter: MakeWriter) async throws -> VaultMediaWriter {
        try Task.checkCancellation()
        let uti = try VaultMediaValidation.validatePhoto(bytes)
        let writer = try await makeWriter(.image, uti)
        do {
            try writer.append(bytes)
            return writer
        } catch {
            writer.cancel()
            throw error
        }
    }
}

private struct PickerStill: Transferable {
    let result: Result<VaultMediaWriter, Error>

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .image) { bytes in
            do {
                let writer = try await EncryptedImport.stageStill(bytes) { type, uti in
                    try SecureFileManager.shared.makeWriter(type: type, uti: uti)
                }
                return Self(result: .success(writer))
            } catch { return Self(result: .failure(error)) }
        }
    }
}
