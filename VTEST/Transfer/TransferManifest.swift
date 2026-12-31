import Foundation
import UniformTypeIdentifiers

enum TransferError: Error, Equatable {
    case invalid, limit, interrupted, space, duplicate, unreadableIndex
}

struct TransferItem: Codable, Sendable {
    let id: UUID
    let type: MediaType
    let uti: String?
    let length: Int64
    let created: Date

    func validate() throws {
        guard length > 0, type != .unknown,
              (0...253_402_300_799).contains(created.timeIntervalSince1970) else { throw TransferError.invalid }
        guard length <= (type == .image ? 64_000_000 : 64 * 1024 * 1024 * 1024) else { throw TransferError.limit }
        if let uti {
            guard uti.utf8.count <= 160, !uti.hasPrefix("dyn."),
                  let content = UTType(uti), content.conforms(to: type == .image ? .image : .movie)
            else { throw TransferError.invalid }
        }
    }
}

struct TransferManifest: Codable, Sendable {
    // Limit counts before iteration and lengths before any allocation or conversion.
    static let maximumCount = 5_000
    static let maximumBytes: Int64 = 512 * 1024 * 1024 * 1024
    static let maximumEncodedBytes = 4 * 1024 * 1024
    let items: [TransferItem]

    var total: Int64 { items.reduce(0) { $0 + $1.length } }

    func validate() throws {
        guard !items.isEmpty else { throw TransferError.invalid }
        guard items.count <= Self.maximumCount else { throw TransferError.limit }
        var identifiers = Set<UUID>()
        for item in items {
            try item.validate()
            guard identifiers.insert(item.id).inserted else { throw TransferError.duplicate }
        }
        guard total <= Self.maximumBytes else { throw TransferError.limit }
    }
}
