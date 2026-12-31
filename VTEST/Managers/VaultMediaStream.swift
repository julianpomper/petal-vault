import CryptoKit
import Foundation

/// AES-256-GCM-HKDF streaming layout, with the authenticated vault header as associated data.
/// https://developers.google.com/tink/streaming-aead/aes_gcm_hkdf_streaming
/// Files are immutable. Never resume or overwrite a segment with the same key and nonce.
struct VaultStreamCipher {
    static let headerSize = 40
    static let segmentSize = 256 * 1024
    static let tagSize = 16
    static let capacity = segmentSize - tagSize

    struct Layout {
        let lastIndex: UInt32
        let lastSize: Int
        let byteCount: Int64

        init(file: FileHandle, start: Int64) throws {
            guard start >= 0, let size = Int64(exactly: try file.seekToEnd()), size > start else {
                throw SecurityError.decryptionFailed
            }
            let length = size - start
            let segment = Int64(segmentSize)
            guard let last = UInt32(exactly: (length - 1) / segment) else {
                throw SecurityError.decryptionFailed
            }
            lastIndex = last
            lastSize = Int(length - Int64(last) * segment)
            byteCount = length - Int64(headerSize) - (Int64(last) + 1) * Int64(tagSize)
            guard byteCount > 0, lastSize > tagSize else { throw SecurityError.decryptionFailed }
        }
    }

    private let key: SymmetricKey
    private let noncePrefix: Data

    static func newHeader() throws -> Data {
        var random = Data(count: headerSize - 1)
        let result = random.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!)
        }
        guard result == errSecSuccess else { throw SecurityError.encryptionFailed }
        return Data([UInt8(headerSize)]) + random
    }

    init(fileKey: SymmetricKey, associatedData: Data, header: Data) throws {
        guard header.count == Self.headerSize, header.first == UInt8(Self.headerSize) else {
            throw SecurityError.decryptionFailed
        }
        key = HKDF<SHA256>.deriveKey(inputKeyMaterial: fileKey, salt: header.dropFirst().prefix(32),
                                     info: associatedData, outputByteCount: 32)
        noncePrefix = Data(header.suffix(7))
    }

    private func nonce(index: UInt32, final: Bool) throws -> AES.GCM.Nonce {
        var bytes = noncePrefix
        withUnsafeBytes(of: index.bigEndian) { bytes.append(contentsOf: $0) }
        bytes.append(final ? 1 : 0)
        return try AES.GCM.Nonce(data: bytes)
    }

    func seal(_ bytes: Data, index: UInt32, final: Bool) throws -> Data {
        let box = try AES.GCM.seal(bytes, using: key, nonce: nonce(index: index, final: final))
        return box.ciphertext + box.tag
    }

    func open(_ bytes: Data, index: UInt32, final: Bool) throws -> Data {
        guard bytes.count > Self.tagSize else { throw SecurityError.decryptionFailed }
        let box = try AES.GCM.SealedBox(nonce: nonce(index: index, final: final),
                                        ciphertext: bytes.dropLast(Self.tagSize), tag: bytes.suffix(Self.tagSize))
        return try AES.GCM.open(box, using: key)
    }
}

/// Camera callbacks and imports append on background queues. The lock protects every
/// mutable field and lets session revocation discard an unfinished recording.
final class VaultMediaWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let destination: URL
    private let staging: URL
    private var handle: FileHandle?
    private var cipher: VaultStreamCipher?
    private var index: UInt32 = 0
    private var buffer = Data()
    private enum State { case writing, synchronizing, pendingValidation, ready, closed }
    private var state = State.writing
    private let incoming: (metadata: VaultFileCodec.Metadata, header: Data)?
    private var validationReader: VaultMediaReader?

    init(destination: URL, metadata: VaultFileCodec.Metadata, master: SymmetricKey,
         recipient: MLKEM1024.PublicKey) throws {
        self.destination = destination
        staging = destination.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).partial")
        let content = try VaultFileCodec.create(metadata: metadata, name: destination.lastPathComponent,
                                                master: master, recipient: recipient)
        let header = try VaultStreamCipher.newHeader()
        cipher = try VaultStreamCipher(fileKey: content.key, associatedData: content.header, header: header)
        let prefix = content.header + header
        incoming = metadata.transferID == nil ? nil : (metadata, prefix)
        try prefix.write(to: staging, options: [.withoutOverwriting, .completeFileProtection])
        do {
            try SecureFileManager.protect(staging)
            handle = try FileHandle(forWritingTo: staging)
            try handle?.seekToEnd()
        } catch {
            discard()
            throw error
        }
    }

    deinit { cancel() }

    func append(_ data: Data) throws {
        // One producer per writer. Yield the lock between segments so a large
        // camera buffer cannot indefinitely delay a background revocation.
        var remaining = data[...]
        while !remaining.isEmpty {
            try appendSegment(&remaining)
        }
    }

    private var segmentCapacity: Int {
        VaultStreamCipher.capacity - (index == 0 ? VaultStreamCipher.headerSize : 0)
    }

    private func appendSegment(_ remaining: inout Data) throws {
        try lock.withLock {
            guard handle != nil else { throw CancellationError() }
            do {
                try Task.checkCancellation()
                // Retain a completely full last segment until we know another byte follows.
                if buffer.count == segmentCapacity { try flush(final: false) }
                let space = segmentCapacity - buffer.count
                let length = min(space, remaining.count)
                buffer.append(remaining.prefix(length))
                remaining = remaining.dropFirst(length)
            } catch {
                discard()
                throw error
            }
        }
    }

    private func flush(final: Bool) throws {
        guard let handle, let cipher, !buffer.isEmpty, final || index < UInt32.max else {
            throw SecureFileError.fileCreationFailed
        }
        try handle.write(contentsOf: cipher.seal(buffer, index: index, final: final))
        buffer.resetBytes(in: buffer.indices)
        buffer.removeAll(keepingCapacity: !final)
        if !final { index += 1 }
    }

    /// Synchronize off the main actor. Revocation can unlink the staging file
    /// immediately while the last encrypted bytes are being flushed to storage.
    func prepareForPublication() throws {
        let file = try lock.withLock {
            guard state == .writing, let handle else { throw CancellationError() }
            do {
                try Task.checkCancellation()
                try flush(final: true)
                self.handle = nil
                if incoming == nil { cipher = nil }
                state = .synchronizing
                return handle
            } catch {
                discard()
                throw error
            }
        }
        do {
            try file.synchronize()
            try file.close()
            try lock.withLock {
                guard state == .synchronizing else { throw CancellationError() }
                state = incoming == nil ? .ready : .pendingValidation
            }
        } catch {
            try? file.close()
            cancel()
            throw error
        }
    }

    /// Validate only this writer's own encrypted staging file. The temporary
    /// stream key and reader are gone before the destination becomes visible.
    @concurrent func validateTransfer(length: Int64) async throws {
        do {
            let reader = try lock.withLock {
                try Task.checkCancellation()
                guard state == .pendingValidation, let incoming, let id = incoming.metadata.transferID,
                      let cipher else { throw CancellationError() }
                let file = try FileHandle(forReadingFrom: staging)
                do {
                    guard try file.readExactly(incoming.header.count) == incoming.header else {
                        throw SecurityError.decryptionFailed
                    }
                    let start = Int64(incoming.header.count - VaultStreamCipher.headerSize)
                    let reader = try VaultMediaReader(file: file, start: start, metadata: incoming.metadata,
                                                      transferID: id, cipher: cipher)
                    self.cipher = nil
                    validationReader = reader
                    return reader
                } catch {
                    try? file.close()
                    throw error
                }
            }
            guard reader.byteCount == length else { throw TransferError.invalid }
            try await VaultMediaValidation.validateIncoming(reader)
            reader.close()
            try lock.withLock {
                try Task.checkCancellation()
                guard state == .pendingValidation, validationReader === reader else { throw CancellationError() }
                validationReader = nil
                state = .ready
            }
        } catch {
            cancel()
            throw error
        }
    }

    /// The main actor rechecks the originating session immediately before this rename.
    func publish() throws {
        try lock.withLock {
            guard state == .ready else { throw CancellationError() }
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: staging, to: destination)
            state = .closed
            do { try SecureFileManager.protect(destination) } catch {
                try FileManager.default.removeItem(at: destination)
                throw error
            }
        }
    }

    func cancel() { lock.withLock { if state != .closed { discard() } } }

    private func discard() {
        state = .closed
        cipher = nil
        validationReader?.close()
        validationReader = nil
        buffer.resetBytes(in: buffer.indices)
        buffer.removeAll()
        try? handle?.close()
        handle = nil
        try? FileManager.default.removeItem(at: staging)
    }
}

/// One file descriptor pins the authorized file for its entire lifetime. All reads and
/// revocation are serialized. Only the derived key for this stream survives opening.
final class VaultMediaReader: @unchecked Sendable {
    let byteCount: Int64
    let metadata: VaultFileCodec.Metadata
    let transferID: UUID
    private let lock = NSLock()
    private let handle: FileHandle
    private let start: Int64
    private let lastIndex: UInt32
    private let lastSize: Int
    private var cipher: VaultStreamCipher?

    convenience init<Key: KEMPrivateKey>(url: URL, master: SymmetricKey, device: Key) throws
    where Key.PublicKey == MLKEM1024.PublicKey {
        let file = try FileHandle(forReadingFrom: url)
        do {
            let (metadata, content, transferID) = try VaultFileCodec.open(file, name: url.lastPathComponent,
                                                                        master: master, device: device)
            let header = try file.readExactly(VaultStreamCipher.headerSize)
            let cipher = try VaultStreamCipher(fileKey: content.key, associatedData: content.header, header: header)
            try self.init(file: file, start: Int64(content.header.count), metadata: metadata,
                          transferID: transferID, cipher: cipher)
        } catch {
            try? file.close()
            throw error
        }
    }

    fileprivate init(file: FileHandle, start: Int64, metadata: VaultFileCodec.Metadata,
                     transferID: UUID, cipher: VaultStreamCipher) throws {
        let layout = try VaultStreamCipher.Layout(file: file, start: start)
        handle = file
        self.start = start
        self.metadata = metadata
        self.transferID = transferID
        self.cipher = cipher
        lastIndex = layout.lastIndex
        lastSize = layout.lastSize
        byteCount = layout.byteCount
        // Authenticate the final position before advertising a length or serving a range.
        _ = try readSegment(lastIndex)
    }

    deinit { close() }

    func close() {
        lock.withLock {
            guard cipher != nil else { return }
            cipher = nil
            try? handle.close()
        }
    }

    private func readSegment(_ index: UInt32) throws -> Data {
        guard let cipher else { throw CancellationError() }
        let skip = index == 0 ? VaultStreamCipher.headerSize : 0
        let final = index == lastIndex
        let size = (final ? lastSize : VaultStreamCipher.segmentSize) - skip
        guard size > VaultStreamCipher.tagSize else { throw SecurityError.decryptionFailed }
        let offset = start + Int64(index) * Int64(VaultStreamCipher.segmentSize) + Int64(skip)
        try handle.seek(toOffset: UInt64(offset))
        return try cipher.open(handle.readExactly(size), index: index, final: final)
    }

    func read(offset: Int64, count: Int) throws -> Data {
        guard offset >= 0, offset <= byteCount, count >= 0, count <= VaultStreamCipher.segmentSize,
              Int64(count) <= byteCount - offset else { throw SecurityError.decryptionFailed }
        return try lock.withLock {
            guard cipher != nil else { throw CancellationError() }
            var output = Data(capacity: count)
            while output.count < count {
                try Task.checkCancellation()
                let position = offset + Int64(output.count) + Int64(VaultStreamCipher.headerSize)
                let index = UInt32(position / Int64(VaultStreamCipher.capacity))
                let begin = Int(position % Int64(VaultStreamCipher.capacity)) - (index == 0 ? VaultStreamCipher.headerSize : 0)
                let segment = try readSegment(index)
                guard begin >= 0, begin < segment.count else { throw SecurityError.decryptionFailed }
                output.append(segment.dropFirst(begin).prefix(count - output.count))
            }
            return output
        }
    }
}
