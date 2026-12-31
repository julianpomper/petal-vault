import CryptoKit
import Foundation
import LocalAuthentication

/// Session mutations run on the main actor. Keychain operations and PBKDF2 run on the key actor.
@MainActor
final class SecurityManager {
    static let shared = SecurityManager()
    private let keys = SecureEnclaveKeyManager.shared
    private var activeMEK: SymmetricKey?
    private var recipient: MLKEM1024.PublicKey?
    private weak var activeReader: VaultMediaReader?
    private weak var activeWriter: VaultMediaWriter?
    private weak var activeTransfer: TransferStorage?
    private var transferAuthorization: UUID?
    private var expiration: ContinuousClock.Instant?
    private var pendingAuthorization: UUID?
    var isAuthorizing: Bool { pendingAuthorization != nil }
    private(set) var generation = UUID()

    private init() {}

    func setupState() async throws -> VaultState { try await keys.setupState() }
    func supportedBiometry() async -> LABiometryType { await keys.supportedBiometry() }

    func authenticate(password: String, creating: Bool) async throws {
        let attempt = generation
        if creating {
            guard PasswordRequirements(password).satisfied else { throw SecurityError.invalidPassword }
            guard SecureEnclave.isAvailable else { throw SecureEnclaveError.secureEnclaveNotAvailable }
        } else {
            try await keys.checkLockout()
        }
        try validate(attempt)
        let reason = creating
            ? String(localized: "Create your private vault", comment: "Biometric prompt on first setup")
            : String(localized: "Unlock your vault", comment: "Biometric prompt after entering password")
        let authentication = try await authorize(reason: reason)
        defer { finish(authentication) }
        try validate(attempt)
        let key: SymmetricKey
        if creating {
            key = try await keys.createVault(password: password, id: authentication)
        } else {
            key = try await keys.unlock(password: password, id: authentication)
        }
        let mediaKey = try await keys.mediaRecipient(id: authentication)
        try validate(attempt)
        recipient = mediaKey
        activeMEK = key
        expiration = .now + .seconds(300)
    }

    func changePassword(old: String, new: String) async throws {
        guard PasswordRequirements(new).satisfied else { throw SecurityError.invalidPassword }
        let attempt = generation
        try await keys.checkLockout()
        try validateSession(attempt)
        let authentication = try await authorize(reason: String(localized: "Change your vault password", comment: "Biometric prompt for password change"))
        defer { finish(authentication) }
        try validateSession(attempt)
        let envelope = try await keys.preparePasswordChange(old: old, new: new, id: authentication)
        try validateSession(attempt)
        try await keys.commitPasswordChange(envelope, id: authentication)
    }

    func beginTransfer(_ owner: TransferStorage) throws {
        try validateSession(generation)
        guard activeTransfer == nil, activeWriter == nil, !isAuthorizing else { throw TransferError.interrupted }
        activeTransfer = owner
    }

    func endTransfer(_ owner: TransferStorage) {
        guard activeTransfer === owner else { return }
        activeTransfer = nil
        if let transferAuthorization { finish(transferAuthorization) }
    }

    /// Reopen the current credential through the normal lockout and biometrics
    /// path. Do not start a new session or lengthen the existing one.
    func reauthenticateForTransfer(password: String, owner: TransferStorage) async throws {
        let attempt = generation
        try validateSession(attempt)
        try await keys.checkLockout()
        try validateSession(attempt)
        let reason = String(localized: "Authorize vault transfer", comment: "Verify the current password and biometrics before copying or restoring items.")
        let authentication = try await authorize(reason: reason, transfer: owner)
        defer { finish(authentication) }
        try validateSession(attempt)
        let verified = try await keys.unlock(password: password, id: authentication)
        try validateSession(attempt)
        guard try verified == masterKey() else { throw SecurityError.authenticationFailed }
        try await finishTransferPrompt(authentication, owner: owner)
    }

    func authorizeViewing(at url: URL, transfer: TransferStorage? = nil) async throws -> VaultMediaReader {
        let attempt = generation
        try validateSession(attempt)
        let reason = transfer != nil
            ? String(localized: "Copy this private item", comment: "Separate biometric check for each item leaving the vault.")
            : String(localized: "View this private item", comment: "Biometric prompt before opening a photo or video")
        let authentication = try await authorize(reason: reason, transfer: transfer)
        defer { finish(authentication) }
        try validateSession(attempt)
        let reader = try await keys.openMedia(at: url, master: masterKey(), id: authentication)
        do {
            if let transfer { try await finishTransferPrompt(authentication, owner: transfer) }
            try validateSession(attempt)
        } catch { reader.close(); throw error }
        activeReader?.close()
        activeReader = reader
        return reader
    }

    func authorizeReset() async throws {
        let attempt = generation
        let authentication = try await authorize(policy: .deviceOwnerAuthentication, reason: String(localized: "Erase all vault media and keys", comment: "Device owner verification before reset"))
        finish(authentication)
        try validate(attempt)
    }

    private func authorize(policy: LAPolicy = .deviceOwnerAuthenticationWithBiometrics, reason: String,
                           transfer: TransferStorage? = nil) async throws -> UUID {
        guard pendingAuthorization == nil else { throw CancellationError() }
        if let transfer, activeTransfer !== transfer { throw CancellationError() }
        let id = UUID()
        pendingAuthorization = id
        if transfer != nil { transferAuthorization = id }
        do {
            try await keys.authorize(id: id, policy: policy, reason: reason)
            guard pendingAuthorization == id else {
                // Cancellation can reach the key actor before authorize starts.
                // A late successful prompt must not retain its context.
                await keys.finish(id)
                throw CancellationError()
            }
            return id
        } catch {
            finish(id)
            throw error
        }
    }

    /// Do not start the next item's prompt until the prior context has been
    /// invalidated. A cancellation during that hop must also reject the result.
    private func finishTransferPrompt(_ id: UUID, owner: TransferStorage) async throws {
        await keys.finish(id)
        guard activeTransfer === owner, pendingAuthorization == id else { throw CancellationError() }
        pendingAuthorization = nil
        transferAuthorization = nil
    }

    private func finish(_ id: UUID) {
        guard pendingAuthorization == id else { return }
        pendingAuthorization = nil
        if transferAuthorization == id { transferAuthorization = nil }
        Task { await keys.finish(id) }
    }

    func lock() {
        generation = UUID()
        activeTransfer?.cancel()
        if let pendingAuthorization { finish(pendingAuthorization) }
        activeMEK = nil
        recipient = nil
        activeReader?.close()
        activeWriter?.cancel()
        activeWriter = nil
        expiration = nil
    }

    var isUnlocked: Bool {
        guard let expiration, expiration > .now else {
            if activeMEK != nil { lock() }
            return false
        }
        return activeMEK != nil
    }

    func extendSession() {
        if isUnlocked { expiration = .now + .seconds(300) }
    }

    private func validate(_ attempt: UUID) throws {
        try Task.checkCancellation()
        guard attempt == generation else { throw CancellationError() }
    }

    func validateSession(_ attempt: UUID) throws {
        try validate(attempt)
        guard isUnlocked else { throw SecurityError.mekNotAvailable }
    }

    private func masterKey() throws -> SymmetricKey {
        guard isUnlocked, let activeMEK else { throw SecurityError.mekNotAvailable }
        return activeMEK
    }

    func makeWriter(at url: URL, metadata: VaultFileCodec.Metadata) throws -> VaultMediaWriter {
        try Task.checkCancellation()
        guard activeWriter == nil else { throw CancellationError() }
        guard let recipient else { throw SecurityError.mekNotAvailable }
        let writer = try VaultMediaWriter(destination: url, metadata: metadata, master: masterKey(), recipient: recipient)
        activeWriter = writer
        return writer
    }

    func commit(_ writer: VaultMediaWriter, incomingLength: Int64? = nil,
                whileConnected: @MainActor () -> Bool = { true }) async throws {
        let attempt = generation
        guard activeWriter === writer, isUnlocked else { writer.cancel(); throw CancellationError() }
        defer { writer.cancel() }
        try await Task.detached(priority: .userInitiated) { try writer.prepareForPublication() }.value
        try validateSession(attempt)
        if let incomingLength {
            try await writer.validateTransfer(length: incomingLength)
            try validateSession(attempt)
        }
        guard activeWriter === writer, isUnlocked else { writer.cancel(); throw CancellationError() }
        guard whileConnected() else { throw TransferError.interrupted }
        try writer.publish()
        activeWriter = nil
    }

    func mediaType(at url: URL) throws -> MediaType {
        try metadata(at: url).type
    }

    func metadata(at url: URL) throws -> VaultFileCodec.Metadata {
        try VaultFileCodec.metadata(at: url, master: masterKey())
    }

    func transferItem(at url: URL, created: Date) throws -> TransferItem {
        try VaultFileCodec.transferItem(at: url, master: masterKey(), created: created)
    }

    func resetSecurity() async throws {
        lock()
        try await keys.clearAllSecureData()
    }
}
