# Security and privacy

## Report privately

[Open a private vulnerability report](https://github.com/julianpomper/petal-vault/security/advisories/new) or email [Petal Vault support](mailto:contact@office.pomper.dev?subject=Petal%20Vault%20security) with the subject “Petal Vault security”. Use the latest source tag when possible. Include the affected build, platform, impact and minimal steps using disposable data. Please give the maintainer time to investigate before publishing details.

Never send real media, passwords, recovery keys, backups, pairing codes, QR images, screenshots of a vault or raw device logs. Use a synthetic example. For a lost password or key, see [support](https://pomper.dev/petal-vault/). The developer cannot recover it.

## What protects a locked vault

- **Vault access.** [SecureEnclaveKeyManager](VTEST/Managers/SecureEnclaveKeyManager.swift) uses PBKDF2-HMAC-SHA256 with a random salt and 600,000 iterations for the password key. AES-GCM protects a random master key under the password key and a secret obtained using ML-KEM-1024. The device holds the Secure Enclave private key. The current biometric enrollment is part of the access policy.
- **Each item.** [SecurityManager](VTEST/Managers/SecurityManager.swift) manages session authorization and per-file keys. [VaultFileCodec](VTEST/Managers/VaultFileCodec.swift) handles the encrypted header. [VaultMediaStream](VTEST/Managers/VaultMediaStream.swift) uses authenticated AES-256-GCM segments. Opening an item requires a fresh biometric authorization.
- **Leaving the app.** [AppSecurityManager](VTEST/Managers/AppSecurityManager.swift) handles inactivity, backgrounding and capture changes. The privacy cover and the lock serve different purposes. An unlocked session can display plaintext. Screenshots, external cameras, malware with access to the running app and a compromised operating system are outside the protection a locked vault can provide.

## Where copies can exist

- **Photos.** Importing leaves the original in place. Photos, iCloud and other apps may have their own copies. File sizes and activity can reveal information even when contents are encrypted.
- **Nearby.** [Pairing](VTEST/Transfer/NearbyInvitation.swift) and [mutual TLS](VTEST/Transfer/NearbyTLS.swift) authenticate a temporary direct connection. Showing a code starts a local listener. Keep the QR private, compare the six digits on both devices and cancel on any mismatch. Nearby observers may infer activity. The recipient controls received copies. The device key's post-quantum protection does not extend to this connection.
- **Backups.** [Each archive](VTEST/Transfer/BackupArchive.swift) uses an independent random 256-bit recovery key. Store it separately. Changing the vault password or deleting the vault does not revoke a backup. A file provider can see the file name, size and dates. [Copying the recovery key](VTEST/Transfer/RecoveryClipboard.swift) requests a local-only pasteboard item with a 60-second expiration. Clipboard utilities may keep their own copies.
- **Loss of access.** Changing enrolled biometrics, removing the device passcode, losing the device or forgetting the password can permanently prevent access. A backup key can restore its matching backup into another vault. It cannot unlock the original vault.

## Verification limits

Read the [tests](VTESTTests/VaultTests.swift) and [build notes](BUILD.md). Simulator checks cannot establish hardware-backed behavior or the safety of a device. A published source snapshot lets reviewers inspect the implementation. It does not certify the security of a release.
