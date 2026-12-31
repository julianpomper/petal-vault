import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// A listing can authenticate the metadata but cannot recover the content key.
/// Every item has a separate encapsulation for the device's biometric-gated key.
enum VaultFileCodec {
    struct Metadata: Codable, Equatable, Sendable {
        let type: MediaType
        let uti: String?
        // Optional additions keep existing version 3 files readable.
        var transferID: UUID?
        var originalDate: Date?

        var transferUTI: String? {
            guard let uti, uti.utf8.count <= 160, !uti.hasPrefix("dyn."),
                  let content = UTType(uti), content.conforms(to: type == .image ? .image : .movie)
            else { return nil }
            return content.identifier
        }
    }

    private static let version: UInt8 = 3
    private static let encapsulationSize = 1568
    private static let wrappedKeySize = 32 + 2 * (12 + 16)

    struct Content {
        let header: Data
        let key: SymmetricKey
    }

    static func create(metadata: Metadata, name: String, master: SymmetricKey,
                       recipient: MLKEM1024.PublicKey) throws -> Content {
        let encoded = try JSONEncoder().encode(metadata)
        guard let size = UInt16(exactly: encoded.count + 28) else { throw SecurityError.encryptionFailed }
        var header = Data([version, UInt8(truncatingIfNeeded: size), UInt8(size >> 8)])
        guard let box = try AES.GCM.seal(encoded, using: master,
                                         authenticating: header + Data(name.utf8)).combined else {
            throw SecurityError.encryptionFailed
        }
        header.append(box)
        let result = try recipient.encapsulate()
        header.append(result.encapsulated)
        let fileKey = SymmetricKey(size: .bits256)
        var bytes = fileKey.withUnsafeBytes { Data($0) }
        defer { bytes.resetBytes(in: bytes.indices) }
        guard let inner = try AES.GCM.seal(bytes, using: master, authenticating: header).combined,
              let outer = try AES.GCM.seal(inner, using: result.sharedSecret, authenticating: header).combined else {
            throw SecurityError.encryptionFailed
        }
        header.append(outer)
        return Content(header: header, key: fileKey)
    }

    static func metadata(at url: URL, master: SymmetricKey) throws -> Metadata {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try readMetadata(handle, name: url.lastPathComponent, master: master).metadata
    }

    /// Never send a local path. For a first-generation item, derive an opaque
    /// identifier from its immutable randomized, authenticated metadata box.
    /// Copies carry this identifier inside their own encrypted metadata.
    static func transferID(_ metadata: Metadata, prefix: Data) -> UUID {
        if let identifier = metadata.transferID { return identifier }
        return SHA256.hash(data: prefix).withUnsafeBytes {
            UUID(uuid: $0.loadUnaligned(as: uuid_t.self))
        }
    }

    /// This length is a planning estimate until a fresh authorization verifies
    /// the item key, final position and length against this exact listing.
    static func transferItem(at url: URL, master: SymmetricKey, created: Date) throws -> TransferItem {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let (metadata, prefix) = try readMetadata(file, name: url.lastPathComponent, master: master)
        let start = Int64(prefix.count + encapsulationSize + wrappedKeySize)
        let layout = try VaultStreamCipher.Layout(file: file, start: start)
        return TransferItem(id: transferID(metadata, prefix: prefix), type: metadata.type,
                            uti: metadata.transferUTI, length: layout.byteCount,
                            created: metadata.originalDate ?? created)
    }

    private static func readMetadata(_ handle: FileHandle, name: String, master: SymmetricKey) throws
        -> (metadata: Metadata, header: Data) {
        let prefix = try handle.readExactly(3)
        guard prefix[0] == version else { throw SecurityError.decryptionFailed }
        let size = Int(prefix[1]) + (Int(prefix[2]) << 8)
        guard size >= 28 else { throw SecurityError.decryptionFailed }
        let box = try handle.readExactly(size)
        let bytes = try AES.GCM.open(AES.GCM.SealedBox(combined: box), using: master,
                                     authenticating: prefix + Data(name.utf8))
        return (try JSONDecoder().decode(Metadata.self, from: bytes), prefix + box)
    }

    static func open<Key: KEMPrivateKey>(_ handle: FileHandle, name: String, master: SymmetricKey,
                                         device: Key) throws -> (Metadata, Content, UUID)
    where Key.PublicKey == MLKEM1024.PublicKey {
        let (metadata, prefix) = try readMetadata(handle, name: name, master: master)
        let ciphertext = try handle.readExactly(encapsulationSize)
        let wrapped = try handle.readExactly(wrappedKeySize)
        let header = prefix + ciphertext
        let secret = try device.decapsulate(ciphertext)
        let inner = try AES.GCM.open(AES.GCM.SealedBox(combined: wrapped), using: secret, authenticating: header)
        var bytes = try AES.GCM.open(AES.GCM.SealedBox(combined: inner), using: master, authenticating: header)
        defer { bytes.resetBytes(in: bytes.indices) }
        guard bytes.count == 32 else { throw SecurityError.decryptionFailed }
        return (metadata, Content(header: header + wrapped, key: SymmetricKey(data: bytes)),
                transferID(metadata, prefix: prefix))
    }
}

extension FileHandle {
    func readExactly(_ count: Int) throws -> Data {
        guard let data = try read(upToCount: count), data.count == count else { throw SecurityError.decryptionFailed }
        return data
    }
}
