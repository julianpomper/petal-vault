import CommonCrypto
import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// Manages cryptographic operations using the Secure Enclave
/// Provides hardware-backed key generation, storage, and key encapsulation operations
actor SecureEnclaveKeyManager {

    static let shared = SecureEnclaveKeyManager()

    // Credential version. File versions are independent.
    static let currentFormatVersion: UInt8 = 2

    private let secureEnclaveKeyTag = "com.vtest.secureenclave.keyagreement"
    private let wrappedMEKKeychainKey = "com.vtest.wrapped.mek"
    private let mekSaltKeychainKey = "com.vtest.mek.salt"
    private let ephemeralPublicKeyKeychainKey = "com.vtest.ephemeral.publickey"
    private let formatVersionKeychainKey = "com.vtest.format.version"
    private let lockoutStateKeychainKey = "com.vtest.lockout.state"

    private init() {}

    // LAContext never crosses isolation boundaries. The session owner only receives an operation ID.
    private var authorization: (id: UUID, context: LAContext)?

    // Display hint only. Authorization always uses a fresh context below.
    func supportedBiometry() -> LABiometryType {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return context.biometryType
    }

    func authorize(id: UUID, policy: LAPolicy, reason: String) async throws {
        try Task.checkCancellation()
        guard authorization == nil else { throw CancellationError() }
        let authentication = LAContext()
        authentication.localizedReason = reason
        if ProcessInfo.processInfo.isMacCatalystApp, policy == .deviceOwnerAuthenticationWithBiometrics {
            guard SecureEnclave.isAvailable else { throw SecureEnclaveError.secureEnclaveNotAvailable }
            var failure: NSError?
            guard authentication.canEvaluatePolicy(policy, error: &failure) else {
                switch (failure as? LAError)?.code {
                case .biometryNotEnrolled: throw SecurityError.biometricNotEnrolled
                case .biometryLockout: throw SecurityError.biometricLockout
                default: throw SecurityError.biometricNotAvailable
                }
            }
            guard authentication.biometryType != .none else { throw SecurityError.biometricNotAvailable }
        }
        if policy == .deviceOwnerAuthenticationWithBiometrics { authentication.localizedFallbackTitle = "" }
        authorization = (id, authentication)
        do {
            let verified: Bool = try await withCheckedThrowingContinuation { continuation in
                authentication.evaluatePolicy(policy, localizedReason: reason) { success, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: success) }
                }
            }
            guard verified else {
                throw SecurityError.authenticationFailed
            }
            guard authorization?.id == id else { throw CancellationError() }
        } catch {
            finish(id)
            if error is CancellationError { throw error }
            switch (error as? LAError)?.code {
            case .userCancel, .systemCancel, .appCancel: throw CancellationError()
            case .biometryNotEnrolled: throw SecurityError.biometricNotEnrolled
            case .biometryNotAvailable: throw SecurityError.biometricNotAvailable
            case .biometryLockout: throw SecurityError.biometricLockout
            default: throw SecurityError.authenticationFailed
            }
        }
    }

    func finish(_ id: UUID) {
        guard authorization?.id == id else { return }
        authorization?.context.invalidate()
        authorization = nil
    }

    private func context(for id: UUID) throws -> LAContext {
        guard let authorization, authorization.id == id else { throw CancellationError() }
        return authorization.context
    }

    /// A read error must never make this device eligible for setup.
    func setupState() throws -> VaultState {
        let reference = try retrieveSecureEnclaveKeyReference()
        let marker = try retrieveFromKeychain(key: formatVersionKeychainKey)
        let wrappedKeyPresent = try hasWrappedKey()
        let credentials = Self.credentialState(reference: reference, marker: marker, wrappedKeyPresent: wrappedKeyPresent)
        guard credentials == .new else { return credentials }
        for key in [mekSaltKeychainKey, ephemeralPublicKeyKeychainKey, lockoutStateKeychainKey] {
            if try retrieveFromKeychain(key: key) != nil { return .unavailable }
        }
        return .new
    }

    static func credentialState(reference: Data?, marker: Data?, wrappedKeyPresent: Bool) -> VaultState {
        if reference == nil && marker == nil && !wrappedKeyPresent { return .new }
        guard let reference, !reference.isEmpty, marker == Data([currentFormatVersion]),
              wrappedKeyPresent else { return .unavailable }
        return .locked
    }

    /// Probe attributes only. A matching entry that requires interaction is occupied.
    private func hasWrappedKey() throws -> Bool {
        let context = LAContext()
        context.interactionNotAllowed = true
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: wrappedMEKKeychainKey,
            kSecAttrAccount as String: "data",
            kSecUseAuthenticationContext as String: context,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &result) {
        case errSecSuccess, errSecInteractionNotAllowed: return true
        case errSecItemNotFound: return false
        case let status: throw SecureEnclaveError.keychainOperationFailed(status)
        }
    }

    private func generateSecureEnclaveKey(authContext: LAContext) throws -> SecureEnclave.MLKEM1024.PrivateKey {
        guard SecureEnclave.isAvailable else { throw SecureEnclaveError.secureEnclaveNotAvailable }

        var accessControlError: Unmanaged<CFError>?
        guard let accessControl = SecAccessControlCreateWithFlags(
            nil,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            [.privateKeyUsage, .biometryCurrentSet],
            &accessControlError
        ) else {
            throw SecureEnclaveError.keyGenerationFailed
        }

        return try SecureEnclave.MLKEM1024.PrivateKey(
            accessControl: accessControl,
            authenticationContext: authContext
        )
    }

    private func getSecureEnclaveKey(authContext: LAContext) throws -> SecureEnclave.MLKEM1024.PrivateKey {
        guard let keyData = try retrieveSecureEnclaveKeyReference() else {
            throw SecureEnclaveError.keyNotFound
        }

        return try SecureEnclave.MLKEM1024.PrivateKey(
            dataRepresentation: keyData,
            authenticationContext: authContext
        )
    }

    func mediaRecipient(id: UUID) throws -> MLKEM1024.PublicKey {
        try getSecureEnclaveKey(authContext: context(for: id)).publicKey
    }

    /// Keep the authenticated context inside this actor through the device operation.
    /// No listing or upload API returns an authenticated private key.
    func openMedia(at url: URL, master: SymmetricKey, id: UUID) throws -> VaultMediaReader {
        let privateKey = try getSecureEnclaveKey(authContext: context(for: id))
        return try VaultMediaReader(url: url, master: master, device: privateKey)
    }

    func createVault(password: String, id: UUID) throws -> SymmetricKey {
        let authContext = try context(for: id)
        guard try setupState() == .new else { throw SecurityError.notSetUp }
        // Add only. A duplicate or failed setup must never delete pre-existing credentials.
        let privateKey = try generateSecureEnclaveKey(authContext: authContext)
        let masterKey = SymmetricKey(size: .bits256)
        let envelope = try KeyEnvelope.seal(masterKey, password: password, using: privateKey).encoded()
        try storeSecureEnclaveKeyReference(privateKey.dataRepresentation)
        try storeInKeychain(data: envelope, key: wrappedMEKKeychainKey, requireBiometry: true)
        try storeInKeychain(data: Data([Self.currentFormatVersion]), key: formatVersionKeychainKey)
        return masterKey
    }

    func checkLockout() throws {
        let remaining = try loadLockoutState().remainingLockout(now: Date())
        if remaining > 0 { throw SecurityError.lockedOut(remainingSeconds: Int(remaining.rounded(.up))) }
    }

    func unlock(password: String, id: UUID) throws -> SymmetricKey {
        let authContext = try context(for: id)
        try checkLockout()
        guard let stored = try retrieveFromKeychain(key: wrappedMEKKeychainKey, authContext: authContext) else {
            throw SecurityError.notSetUp
        }
        let envelope = try KeyEnvelope.decode(stored)
        let privateKey = try getSecureEnclaveKey(authContext: authContext)
        let key: SymmetricKey
        do {
            key = try envelope.open(password: password, using: privateKey)
        } catch CryptoKitError.authenticationFailure {
            var state = try loadLockoutState()
            state.failedCount = min(state.failedCount, 8) + 1
            state.lastFailure = Date()
            let data = try JSONEncoder().encode(state)
            do {
                try updateItem(key: lockoutStateKeychainKey, data: data)
            } catch SecureEnclaveError.keychainOperationFailed(errSecItemNotFound) {
                try storeInKeychain(data: data, key: lockoutStateKeychainKey)
            }
            throw SecurityError.authenticationFailed
        }
        try deleteFromKeychain(key: lockoutStateKeychainKey)
        return key
    }

    func preparePasswordChange(old: String, new: String, id: UUID) throws -> Data {
        let authContext = try context(for: id)
        let masterKey = try unlock(password: old, id: id)
        let privateKey = try getSecureEnclaveKey(authContext: authContext)
        return try KeyEnvelope.seal(masterKey, password: new, using: privateKey).encoded()
    }

    /// One update preserves the existing access control and replaces all dependent values together.
    func commitPasswordChange(_ envelope: Data, id: UUID) throws {
        let authContext = try context(for: id)
        try updateItem(key: wrappedMEKKeychainKey, data: envelope, context: authContext)
    }

    private func updateItem(key: String, data: Data, context: LAContext? = nil) throws {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: key,
            kSecAttrAccount as String: "data"
        ]
        if let context { query[kSecUseAuthenticationContext as String] = context }
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecSuccess else { throw SecureEnclaveError.keychainOperationFailed(status) }
    }

    private func loadLockoutState() throws -> LockoutState {
        guard let data = try retrieveFromKeychain(key: lockoutStateKeychainKey) else { return .empty }
        return try JSONDecoder().decode(LockoutState.self, from: data)
    }

    // MARK: - Keychain Operations

    // Catalyst and iOS-on-Mac only support the data protection Keychain (TN3137).
    // Keep the existing device-only accessibility classes and current biometric set.

    private func storeSecureEnclaveKeyReference(_ keyData: Data) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: secureEnclaveKeyTag,
            kSecAttrAccount as String: "keyReference",
            kSecValueData as String: keyData,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
        ]

        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw SecureEnclaveError.keychainOperationFailed(status)
        }
    }

    private func retrieveSecureEnclaveKeyReference() throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: secureEnclaveKeyTag,
            kSecAttrAccount as String: "keyReference",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecItemNotFound {
            return nil
        }

        guard status == errSecSuccess else {
            throw SecureEnclaveError.keychainOperationFailed(status)
        }

        guard let data = result as? Data else { throw SecureEnclaveError.invalidKeyData }
        return data
    }

    private func deleteSecureEnclaveKey() throws {
        let status = deleteKeychainItem(service: secureEnclaveKeyTag, account: "keyReference")
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecureEnclaveError.keychainOperationFailed(status)
        }
    }

    /// Stores a Keychain item. When `requireBiometry` is true the item is protected by a
    /// `.biometryCurrentSet` access control (re-reading requires biometrics and the item is
    /// invalidated if the enrolled biometric set changes). Otherwise it is simply
    /// passcode-gated and this-device-only.
    private func storeInKeychain(data: Data, key: String, requireBiometry: Bool = false) throws {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: key,
            kSecAttrAccount as String: "data",
            kSecValueData as String: data
        ]

        if requireBiometry {
            var accessControlError: Unmanaged<CFError>?
            guard let accessControl = SecAccessControlCreateWithFlags(
                kCFAllocatorDefault,
                kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                .biometryCurrentSet,
                &accessControlError
            ) else {
                throw SecureEnclaveError.keychainOperationFailed(errSecParam)
            }
            query[kSecAttrAccessControl as String] = accessControl
        } else {
            query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
        }

        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw SecureEnclaveError.keychainOperationFailed(status)
        }
    }

    /// Reads a Keychain item. Pass the already-evaluated `authContext` for biometric-gated
    /// items so the read reuses that evaluation instead of prompting again.
    private func retrieveFromKeychain(key: String, authContext: LAContext? = nil) throws -> Data? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: key,
            kSecAttrAccount as String: "data",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        if let authContext {
            query[kSecUseAuthenticationContext as String] = authContext
        }

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecItemNotFound {
            return nil
        }

        guard status == errSecSuccess else {
            throw SecureEnclaveError.keychainOperationFailed(status)
        }

        guard let data = result as? Data else { throw SecureEnclaveError.invalidKeyData }
        return data
    }

    private func deleteFromKeychain(key: String) throws {
        let status = deleteKeychainItem(service: key, account: "data")
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecureEnclaveError.keychainOperationFailed(status)
        }
    }

    @discardableResult
    private func deleteKeychainItem(service: String, account: String) -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        return SecItemDelete(query as CFDictionary)
    }

    func clearAllSecureData() throws {
        try deleteSecureEnclaveKey()
        for key in [wrappedMEKKeychainKey, mekSaltKeychainKey, ephemeralPublicKeyKeychainKey, lockoutStateKeychainKey, formatVersionKeychainKey] {
            try deleteFromKeychain(key: key)
        }
    }
}

/// Credential v2. The password protects the master key, and the Secure Enclave
/// protects the resulting box. Only the complete outer record goes to Keychain.
/// The generic constraint allows CryptoKit's in-memory ML-KEM key in unit tests.
struct KeyEnvelope: Codable, Equatable {
    private static let pbkdf2Rounds: UInt32 = 600_000
    private static let domain = Data("com.vtest.credential.v2.mlkem1024".utf8)
    private let version: UInt8
    private let salt: Data
    private let encapsulated: Data
    private let wrappedKey: Data

    static func seal<Key: KEMPrivateKey>(_ master: SymmetricKey, password: String, using key: Key) throws -> Self
    where Key.PublicKey == MLKEM1024.PublicKey {
        guard master.bitCount == 256 else { throw SecureEnclaveError.invalidKeyData }
        let result = try key.publicKey.encapsulate()
        // Check the biometric-gated private operation before committing any credential.
        guard try key.decapsulate(result.encapsulated) == result.sharedSecret else {
            throw SecureEnclaveError.keyWrappingFailed
        }
        let salt = try generateSecureRandomData(count: 32)
        let passwordKey = try deriveKeyFromPassword(password: password, salt: salt)
        var bytes = master.withUnsafeBytes { Data($0) }
        defer { bytes.resetBytes(in: bytes.indices) }
        guard let inner = try AES.GCM.seal(bytes, using: passwordKey, authenticating: domain).combined,
              let outer = try AES.GCM.seal(inner, using: result.sharedSecret,
                                           authenticating: domain + salt + result.encapsulated).combined else {
            throw SecureEnclaveError.keyWrappingFailed
        }
        return Self(version: SecureEnclaveKeyManager.currentFormatVersion, salt: salt,
                    encapsulated: result.encapsulated, wrappedKey: outer)
    }

    func open<Key: KEMPrivateKey>(password: String, using key: Key) throws -> SymmetricKey
    where Key.PublicKey == MLKEM1024.PublicKey {
        try validate()
        let secret = try key.decapsulate(encapsulated)
        let outer = try AES.GCM.SealedBox(combined: wrappedKey)
        let inner = try AES.GCM.open(outer, using: secret, authenticating: Self.domain + salt + encapsulated)
        let passwordKey = try Self.deriveKeyFromPassword(password: password, salt: salt)
        var bytes = try AES.GCM.open(AES.GCM.SealedBox(combined: inner), using: passwordKey,
                                     authenticating: Self.domain)
        defer { bytes.resetBytes(in: bytes.indices) }
        guard bytes.count == 32 else { throw SecureEnclaveError.invalidKeyData }
        return SymmetricKey(data: bytes)
    }

    // FIPS 203 ML-KEM-1024 ciphertext, plus two 12-byte nonces and two 16-byte tags.
    private func validate() throws {
        guard version == SecureEnclaveKeyManager.currentFormatVersion, salt.count == 32,
              encapsulated.count == 1568, wrappedKey.count == 32 + 2 * (12 + 16) else {
            throw SecureEnclaveError.invalidKeyData
        }
    }

    func encoded() throws -> Data {
        try validate()
        return try JSONEncoder().encode(self)
    }

    static func decode(_ data: Data) throws -> Self {
        let record = try JSONDecoder().decode(Self.self, from: data)
        try record.validate()
        return record
    }

    private static func deriveKeyFromPassword(password: String, salt: Data) throws -> SymmetricKey {
        var passwordData = Data(password.utf8)
        defer { passwordData.resetBytes(in: passwordData.indices) }
        guard !passwordData.isEmpty, !salt.isEmpty else {
            throw SecureEnclaveError.keyDerivationFailed
        }

        var derived = Data(count: 32)
        defer { derived.resetBytes(in: derived.indices) }
        let status: Int32 = derived.withUnsafeMutableBytes { derivedBuffer in
            passwordData.withUnsafeBytes { passwordBuffer in
                salt.withUnsafeBytes { saltBuffer in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBuffer.baseAddress?.assumingMemoryBound(to: CChar.self),
                        passwordData.count,
                        saltBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        pbkdf2Rounds,
                        derivedBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        derivedBuffer.count
                    )
                }
            }
        }

        guard Int(status) == kCCSuccess else {
            throw SecureEnclaveError.keyDerivationFailed
        }

        return SymmetricKey(data: derived)
    }

    private static func generateSecureRandomData(count: Int) throws -> Data {
        var data = Data(count: count)
        let result = data.withUnsafeMutableBytes { ptr in
            SecRandomCopyBytes(kSecRandomDefault, count, ptr.baseAddress!)
        }
        guard result == errSecSuccess else {
            throw SecureEnclaveError.keyGenerationFailed
        }
        return data
    }
}
