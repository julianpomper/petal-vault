import Foundation

/// One operation owns its source mapping or its destination index. A new
/// operation always rebuilds that index from authenticated published files.
@MainActor
final class TransferStorage {
    private let security = SecurityManager.shared
    private let storage = SecureFileManager.shared
    private let lifecycle = AppSecurityManager.shared
    private let session: UUID
    private var authorized = false
    private var cancelled = false
    private var busy = false
    private var sources: [UUID: URL] = [:]
    private var reader: VaultMediaReader?
    private var received: [UUID: (type: MediaType, length: Int64)]?
    private var incoming: (item: TransferItem, writer: VaultMediaWriter)?
    private var written: Int64 = 0

    init() throws {
        session = security.generation
        guard !lifecycle.isLocked else { throw TransferError.interrupted }
        try security.beginTransfer(self)
    }

    func cancel() {
        cancelled = true
        authorized = false
        security.endTransfer(self)
        reader?.close()
        reader = nil
        incoming?.writer.cancel()
        incoming = nil
        sources.removeAll()
        received = nil
    }

    private func checkSession() throws {
        try security.validateSession(session)
        guard !cancelled, !lifecycle.isLocked else { throw TransferError.interrupted }
    }

    private func start() throws {
        try checkSession()
        guard authorized, !busy else { throw TransferError.interrupted }
        busy = true
    }

    func reauthenticate(password: String) async throws {
        try checkSession()
        guard !busy, !authorized else { throw TransferError.interrupted }
        busy = true
        defer { busy = false }
        try await security.reauthenticateForTransfer(password: password, owner: self)
        try await lifecycle.waitForActivation()
        try checkSession()
        authorized = true
    }

    func manifest(for files: [SecureFile]) async throws -> TransferManifest {
        try start()
        defer { busy = false }
        guard received == nil, sources.isEmpty else { throw TransferError.invalid }
        guard files.count <= TransferManifest.maximumCount else { throw TransferError.limit }
        let selection = Set(files.map(\.url))
        let entries = try await storage.transferEntries(selecting: selection)
        try checkSession()
        let manifest = TransferManifest(items: try files.map { file in
            guard let item = entries[file.url] else { throw TransferError.invalid }
            return item
        })
        try manifest.validate()
        for (file, item) in zip(files, manifest.items) { sources[item.id] = file.url }
        return manifest
    }

    func open(_ item: TransferItem) async throws -> VaultMediaReader {
        try start()
        defer { busy = false }
        try item.validate()
        guard let url = sources[item.id] else { throw TransferError.invalid }
        reader?.close()
        let opened = try await security.authorizeViewing(at: url, transfer: self)
        do {
            try checkSession()
            reader = opened
            try await lifecycle.waitForActivation()
            try checkSession()
            guard item.id == opened.transferID, item.length == opened.byteCount,
                  item.type == opened.metadata.type, item.uti == opened.metadata.transferUTI else {
                throw TransferError.invalid
            }
            return opened
        } catch {
            opened.close()
            reader = nil
            throw error
        }
    }

    /// False means the ID already belongs to a published item. Never use a
    /// received filename, update an existing item or acknowledge staged data.
    func begin(_ item: TransferItem) async throws -> Bool {
        try start()
        defer { busy = false }
        guard sources.isEmpty, incoming == nil else { throw TransferError.invalid }
        try item.validate()
        if received == nil {
            let entries: [URL: TransferItem]
            do { entries = try await storage.transferEntries() }
            catch {
                try checkSession()
                throw TransferError.unreadableIndex
            }
            try checkSession()
            var index: [UUID: (type: MediaType, length: Int64)] = [:]
            for entry in entries.values {
                guard index[entry.id] == nil else { throw TransferError.duplicate }
                index[entry.id] = (entry.type, entry.length)
            }
            received = index
        }
        if let prior = received?[item.id] {
            guard prior.type == item.type, prior.length == item.length else { throw TransferError.duplicate }
            return false
        }
        try TransferWorkspace.checkSpace(item.length)
        incoming = (item, try storage.makeTransferWriter(for: item))
        written = 0
        return true
    }

    func append(_ bytes: Data) async throws {
        try start()
        defer { busy = false }
        guard let incoming, !bytes.isEmpty, bytes.count <= VaultStreamCipher.segmentSize,
              bytes.count <= incoming.item.length - written else { throw TransferError.invalid }
        try await Self.write(bytes, to: incoming.writer)
        try checkSession()
        written += Int64(bytes.count)
    }

    @concurrent private static func write(_ bytes: Data, to writer: VaultMediaWriter) async throws {
        try writer.append(bytes)
    }

    func commit(whileConnected: @MainActor () -> Bool = { true }) async throws {
        try start()
        defer { busy = false }
        guard let incoming, written == incoming.item.length else { throw TransferError.invalid }
        defer {
            incoming.writer.cancel()
            self.incoming = nil
        }
        try await withTaskCancellationHandler {
            try await security.commit(incoming.writer, incomingLength: written) {
                !self.cancelled && !self.lifecycle.isLocked && whileConnected()
            }
        } onCancel: { incoming.writer.cancel() }
        received?[incoming.item.id] = (incoming.item.type, incoming.item.length)
    }
}
