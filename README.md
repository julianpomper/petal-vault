# Petal Vault

A local photo and video vault for iPhone, iPad and Mac. It works without a Petal Vault account. The app has no analytics SDK, advertising or cloud vault. You decide when to send a copy to another device or save an encrypted backup.

**[How the vault works](SECURITY.md)** · **[Report a security issue privately](https://github.com/julianpomper/petal-vault/security/advisories/new)** · **[Support](https://pomper.dev/petal-vault/)** · **[Privacy](https://pomper.dev/petal-vault/privacy/)**

## Follow one photo

1. **Import.** [The file manager](VTEST/Managers/SecureFileManager.swift) writes an encrypted copy. The original remains in Photos, where iCloud may sync it.
2. **Unlock.** [The key manager](VTEST/Managers/SecureEnclaveKeyManager.swift) combines a vault password with biometric access to a device-bound key. Opening an individual item requires another biometric check.
3. **View.** [The media viewer](VTEST/Views/Media/SecureMediaViewer.swift) opens an authorized reader. [The app lock](VTEST/Managers/AppSecurityManager.swift) covers the vault when the scene becomes inactive and locks it in the background.
4. **Take a copy.** [Nearby transfer](VTEST/Transfer/NearbyLink.swift) pairs two devices directly. [Backup](VTEST/Transfer/BackupArchive.swift) uses an independent recovery key. Anyone with both that key and the file can read the backup.

There is no password reset or automatic backup. Changing enrolled biometrics can permanently prevent access. Keep independent copies of irreplaceable files.

## Build and test

Use Xcode with the iOS 26 SDK or newer and an installed simulator runtime. The app uses Apple frameworks and targets iOS 26, iPadOS 26 and macOS 26 via Mac Catalyst. The project and scheme are named **VTEST**.

```sh
git clone https://github.com/julianpomper/petal-vault.git
cd petal-vault
open VTEST.xcodeproj
```

Choose the VTEST scheme and an iPhone or iPad simulator, then press Command-U. For Terminal, substitute an available simulator name.

```sh
xcrun simctl list devices available
xcodebuild -project VTEST.xcodeproj -scheme VTEST \
  -destination 'platform=iOS Simulator,name=iPhone 17e' \
  -parallel-testing-enabled NO -test-timeouts-enabled YES test
```

Use disposable media and an isolated test device. Simulator tests exercise software paths. Real vault creation, biometric access, Secure Enclave operations and paired-device testing require compatible hardware. On a Mac, use Apple silicon and Touch ID.

For a signed development build, choose your own unique bundle identifiers for the app and tests in Xcode and select your team. You can put `DEVELOPMENT_TEAM = YOURTEAMID` in an ignored `LocalSigning.xcconfig` at the repository root. Check the Keychain access group and entitlements for your identifiers. Never install an experimental build over a vault you depend on.

## Source and releases

[Tags](https://github.com/julianpomper/petal-vault/tags) identify source snapshots by version and build number. Each includes the project, app, tests and a [source manifest](BUILD.md). To find your version, open Help & Privacy in the app. Publication of a tag does not indicate App Store approval, an independent security audit or byte-for-byte reproduction of a signed binary.

## License

The code is available under the [Mozilla Public License 2.0](LICENSE). See [NOTICE](NOTICE.md) for the scope of the license and separate terms for official artwork and branding. Please read [CONTRIBUTING](CONTRIBUTING.md) before opening an issue or pull request.
