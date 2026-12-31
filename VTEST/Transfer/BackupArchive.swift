import CryptoKit
import Darwin
import Foundation
import Synchronization

enum BackupError: Error, Equatable {
    case invalidRecoveryKey, invalidArchive, invalidContent
}

/// A lock destroys the key and all transfer permissions. Keep only a temporary
/// match for the random key and opaque selection so a user can visit a password
/// manager. Move (never duplicate) the unused export permission into this receipt.
@MainActor
final class BackupHandoff {
    private let fingerprint: SHA256.Digest
    private let selection: Set<SHA256.Digest>
    private let deadline: ContinuousClock.Instant
    private var consumed = false

    init(key: BackupRecoveryKey, selection: Set<URL>, now: ContinuousClock.Instant = .now) throws {
        guard !selection.isEmpty else { throw BackupError.invalidContent }
        try key.claimForExport()
        fingerprint = key.material.withUnsafeBytes { SHA256.hash(data: $0) }
        self.selection = Set(selection.map(Self.identifier))
        deadline = now.advanced(by: .seconds(300))
    }

    private nonisolated static func identifier(_ url: URL) -> SHA256.Digest {
        SHA256.hash(data: Data(url.absoluteString.utf8))
    }

    func match(in files: [URL]) -> Set<URL>? {
        guard !consumed, .now < deadline else { return nil }
        let matches = Set(files.filter { selection.contains(Self.identifier($0)) })
        return matches.count == selection.count ? matches : nil
    }

    var expired: Bool { .now >= deadline }

    func resume(_ candidate: BackupRecoveryKey, now: ContinuousClock.Instant = .now) -> BackupRecoveryKey? {
        guard !consumed, now < deadline,
              candidate.material.withUnsafeBytes({ SHA256.hash(data: $0) }) == fingerprint else { return nil }
        consumed = true
        return BackupRecoveryKey(resuming: candidate.material)
    }
}

/// Only a freshly generated key can start an export. A transcription alone is restore-only.
final class BackupRecoveryKey: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    fileprivate let material: SymmetricKey
    private let canExport: Mutex<Bool>

    init() {
        material = SymmetricKey(size: .bits256)
        canExport = Mutex(true)
    }

    fileprivate init(resuming key: SymmetricKey) {
        material = key
        canExport = Mutex(true)
    }

    init(parsing text: String) throws {
        guard text.utf8.count <= 256 else { throw BackupError.invalidRecoveryKey }
        var bytes = Data(capacity: 32)
        defer { bytes.resetBytes(in: bytes.indices) }
        var high: UInt8?
        for byte in text.utf8 {
            let digit: UInt8
            switch byte {
            case 45, 32, 9...13: continue
            case 48...57: digit = byte - 48
            case 65...70: digit = byte - 55
            case 97...102: digit = byte - 87
            default: throw BackupError.invalidRecoveryKey
            }
            guard bytes.count < 32 else { throw BackupError.invalidRecoveryKey }
            if let upper = high {
                bytes.append(upper << 4 | digit)
                high = nil
            } else {
                high = digit
            }
        }
        guard bytes.count == 32, high == nil else { throw BackupError.invalidRecoveryKey }
        material = SymmetricKey(data: bytes)
        canExport = Mutex(false)
    }

    var formatted: String {
        let alphabet = Array("0123456789ABCDEF".utf8)
        return material.withUnsafeBytes { bytes in
            var encoded = Data(capacity: 79)
            defer { encoded.resetBytes(in: encoded.indices) }
            for (index, byte) in bytes.enumerated() {
                if index > 0 && index.isMultiple(of: 2) { encoded.append(45) }
                encoded.append(alphabet[Int(byte >> 4)])
                encoded.append(alphabet[Int(byte & 15)])
            }
            return String(decoding: encoded, as: UTF8.self)
        }
    }

    var description: String { "<private>" }
    var customMirror: Mirror { Mirror(self, children: [:]) }
    static func == (lhs: BackupRecoveryKey, rhs: BackupRecoveryKey) -> Bool { lhs.material == rhs.material }

    fileprivate func claimForExport() throws {
        try canExport.withLock { available in
            guard available else { throw BackupError.invalidContent }
            available = false
        }
    }
}

/// Format v1 uses the existing streaming cipher, including its position and finality checks.
/// The clear version identifies the format and supplies the stream's associated data.
/// Inside that stream: UInt32 big-endian JSON length, manifest, then consecutive item bytes.
/// There are no filesystem paths or optional trailing records.
let backupVersion = Data("PETALBK".utf8) + Data([1])

actor BackupWriter {
    private let lengths: [Int64]
    private var itemIndex = 0
    private var itemOffset: Int64 = 0
    private var output: BackupOutput?

    /// The caller supplies a new URL in private, backup-excluded staging.
    init(url: URL, key: BackupRecoveryKey, manifest: TransferManifest) throws {
        try Task.checkCancellation()
        try key.claimForExport()
        try manifest.validate()
        var bytes = try JSONEncoder().encode(manifest)
        defer { bytes.resetBytes(in: bytes.indices) }
        guard bytes.count <= TransferManifest.maximumEncodedBytes else { throw BackupError.invalidContent }
        lengths = manifest.items.map(\.length)
        let stream = try BackupOutput(url: url, key: key)
        try stream.append(withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { Data($0) })
        try stream.append(bytes)
        output = stream
    }

    /// One source reader supplies exactly its declared length before the next reader starts.
    func append(_ bytes: Data) throws {
        guard let output else { throw CancellationError() }
        do {
            guard !bytes.isEmpty, bytes.count <= VaultStreamCipher.segmentSize,
                  itemIndex < lengths.count, bytes.count <= lengths[itemIndex] - itemOffset
            else { throw BackupError.invalidContent }
            try output.append(bytes)
            itemOffset += Int64(bytes.count)
            if itemOffset == lengths[itemIndex] {
                itemIndex += 1
                itemOffset = 0
            }
        } catch {
            cancel()
            throw error
        }
    }

    /// Completion hands the closed ciphertext file to the caller. Any failure discards it.
    func finish() throws {
        guard let output else { throw CancellationError() }
        defer { self.output = nil }
        guard itemIndex == lengths.count else { throw BackupError.invalidContent }
        try output.finish()
    }

    func cancel() { output = nil }
}

/// Confined to its writer actor. Owns the unfinished file even during throwing initialization.
private final class BackupOutput {
    private let url: URL
    private let file: FileHandle
    private let cipher: VaultStreamCipher
    private var index: UInt32 = 0
    private var pending = Data()
    private var completed = false

    init(url: URL, key: BackupRecoveryKey) throws {
        let header = try VaultStreamCipher.newHeader()
        cipher = try VaultStreamCipher(fileKey: key.material, associatedData: backupVersion, header: header)
        self.url = url
        try (backupVersion + header).write(to: url, options: [.withoutOverwriting, .completeFileProtection])
        do {
            try SecureFileManager.protect(url)
            file = try FileHandle(forWritingTo: url)
            try file.seekToEnd()
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    deinit {
        guard !completed else { return }
        pending.resetBytes(in: pending.indices)
        try? file.close()
        try? FileManager.default.removeItem(at: url)
    }

    private var capacity: Int {
        VaultStreamCipher.capacity - (index == 0 ? VaultStreamCipher.headerSize : 0)
    }

    func append(_ bytes: Data) throws {
        var remaining = bytes[...]
        while !remaining.isEmpty {
            try Task.checkCancellation()
            // Do not classify a full segment as non-final until another byte arrives.
            if pending.count == capacity { try flush(final: false) }
            let count = min(remaining.count, capacity - pending.count)
            pending.append(remaining.prefix(count))
            remaining = remaining.dropFirst(count)
        }
    }

    private func flush(final: Bool) throws {
        guard !pending.isEmpty, final || index < UInt32.max else { throw BackupError.invalidContent }
        try file.write(contentsOf: cipher.seal(pending, index: index, final: final))
        pending.resetBytes(in: pending.indices)
        pending.removeAll(keepingCapacity: !final)
        if !final { index += 1 }
    }

    func finish() throws {
        try Task.checkCancellation()
        try flush(final: true)
        try file.synchronize()
        try file.close()
        try Task.checkCancellation()
        completed = true
    }
}

/// Only a full first pass can construct this handle. Its second pass decrypts from the
/// same descriptor, checks the file stamp and matches each item to its verified digest.
actor VerifiedBackup {
    nonisolated let manifest: TransferManifest
    private let records: [Record]
    private var input: BackupInput?
    private var reading = false

    private struct Record: Sendable {
        let start: Int64
        let digest: SHA256.Digest
    }

    private init(input: BackupInput, manifest: TransferManifest, records: [Record]) {
        self.input = input
        self.manifest = manifest
        self.records = records
    }

    @concurrent static func open(url: URL, key: BackupRecoveryKey,
                                 progress: @Sendable (Int64, Int64) async throws -> Void = { _, _ in }) async throws -> VerifiedBackup {
        try Task.checkCancellation()
        let input = try BackupInput(url: url, key: key)
        let (manifest, start) = try input.decodeManifest()
        var records: [Record] = []
        let total = manifest.total
        var position = start
        for item in manifest.items {
            let itemStart = position
            let digest = try await input.scan(at: itemStart, length: item.length) { _, count in
                try await progress(itemStart - start + count, total)
            }
            records.append(Record(start: itemStart, digest: digest))
            position += item.length
        }
        try input.checkUnchanged()
        return VerifiedBackup(input: input, manifest: manifest, records: records)
    }

    /// Feed encrypted destination staging only. Publish the new item after this call returns.
    func readItem(at index: Int, _ consume: @Sendable (Data) async throws -> Void) async throws {
        guard let input, !reading else { throw CancellationError() }
        guard records.indices.contains(index) else { throw BackupError.invalidContent }
        reading = true
        defer { reading = false }
        let record = records[index]
        let digest = try await input.scan(at: record.start, length: manifest.items[index].length) { bytes, _ in
            try await self.checkOpen()
            try await consume(bytes)
            try await self.checkOpen()
        }
        try checkOpen()
        guard digest == record.digest else { throw BackupError.invalidArchive }
    }

    private func checkOpen() throws {
        try Task.checkCancellation()
        guard input != nil else { throw CancellationError() }
    }

    func close() { input = nil }
}

/// Only VerifiedBackup accesses the descriptor, sequentially. Opening with O_NOFOLLOW
/// rejects a symbolic link even if it replaced the staged file just before open.
private final class BackupInput: Sendable {
    private let file: FileHandle
    private let stamp: Stamp
    private let cipher: VaultStreamCipher
    private let layout: VaultStreamCipher.Layout

    private struct Stamp: Equatable {
        let size: Int64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        init(_ file: FileHandle) throws {
            var info = stat()
            guard fstat(file.fileDescriptor, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1
            else { throw BackupError.invalidArchive }
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    init(url: URL, key: BackupRecoveryKey) throws {
        guard url.isFileURL else { throw BackupError.invalidArchive }
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK) } ?? -1
        }
        guard descriptor >= 0 else { throw BackupError.invalidArchive }
        file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        stamp = try Stamp(file)
        guard (try? file.readExactly(backupVersion.count)) == backupVersion,
              let header = try? file.readExactly(VaultStreamCipher.headerSize),
              let cipher = try? VaultStreamCipher(fileKey: key.material, associatedData: backupVersion, header: header),
              let layout = try? VaultStreamCipher.Layout(file: file, start: Int64(backupVersion.count)),
              layout.byteCount > 4,
              layout.byteCount <= TransferManifest.maximumBytes + Int64(TransferManifest.maximumEncodedBytes) + 4
        else { throw BackupError.invalidArchive }
        self.cipher = cipher
        self.layout = layout
    }

    func checkUnchanged() throws {
        try Task.checkCancellation()
        guard try Stamp(file) == stamp else { throw BackupError.invalidArchive }
    }

    /// Authenticate a complete segment before returning a bounded slice at this plaintext offset.
    private func chunk(at offset: Int64, limit: Int64) throws -> Data {
        try Task.checkCancellation()
        guard offset >= 0, offset < layout.byteCount, limit > 0 else { throw BackupError.invalidArchive }
        let position = offset + Int64(VaultStreamCipher.headerSize)
        let capacity = Int64(VaultStreamCipher.capacity)
        let index = UInt32(position / capacity)
        let skip = index == 0 ? VaultStreamCipher.headerSize : 0
        let start = Int64(backupVersion.count + skip) + Int64(index) * Int64(VaultStreamCipher.segmentSize)
        let final = index == layout.lastIndex
        let size = (final ? layout.lastSize : VaultStreamCipher.segmentSize) - skip
        let begin = Int(position % capacity) - skip
        guard index <= layout.lastIndex, size > VaultStreamCipher.tagSize, size <= VaultStreamCipher.segmentSize,
              begin >= 0, begin < size - VaultStreamCipher.tagSize else { throw BackupError.invalidArchive }
        try file.seek(toOffset: UInt64(start))
        guard var plaintext = try? cipher.open(file.readExactly(size), index: index, final: final)
        else { throw BackupError.invalidArchive }
        if begin == 0, plaintext.count <= limit { return plaintext }
        defer { plaintext.resetBytes(in: plaintext.indices) }
        return Data(plaintext.dropFirst(begin).prefix(Int(limit)))
    }

    func decodeManifest() throws -> (TransferManifest, Int64) {
        let prefix = try chunk(at: 0, limit: 4)
        let length = prefix.reduce(0) { ($0 << 8) | Int($1) }
        let start = Int64(length) + 4
        guard prefix.count == 4, (1...TransferManifest.maximumEncodedBytes).contains(length), start < layout.byteCount
        else { throw BackupError.invalidArchive }
        var encoded = Data(capacity: length)
        defer { encoded.resetBytes(in: encoded.indices) }
        while encoded.count < length {
            var bytes = try chunk(at: Int64(encoded.count) + 4, limit: Int64(length - encoded.count))
            defer { bytes.resetBytes(in: bytes.indices) }
            encoded.append(bytes)
        }
        guard let manifest = try? JSONDecoder().decode(TransferManifest.self, from: encoded),
              (try? manifest.validate()) != nil, manifest.total == layout.byteCount - start
        else { throw BackupError.invalidArchive }
        return (manifest, start)
    }

    func scan(at start: Int64, length: Int64,
              consume: @Sendable (Data, Int64) async throws -> Void) async throws -> SHA256.Digest {
        try checkUnchanged()
        var count: Int64 = 0
        var hash = SHA256()
        while count < length {
            var bytes = try chunk(at: start + count, limit: length - count)
            defer { bytes.resetBytes(in: bytes.indices) }
            hash.update(data: bytes)
            count += Int64(bytes.count)
            try await consume(bytes, count)
        }
        try checkUnchanged()
        return hash.finalize()
    }
}
