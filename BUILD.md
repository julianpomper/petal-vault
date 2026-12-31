# Petal Vault 1.0 · build 16

Source tag `v1.0-build.16` covers the iOS, iPadOS and Mac Catalyst app and its tests.
The archive process passes `CURRENT_PROJECT_VERSION=16` to Xcode.
The project default is for local development. Signing configuration is local to each developer.

From a clean checkout, verify the 86 project files before opening Xcode.

```sh
git switch --detach v1.0-build.16
shasum -a 256 -c SHA256SUMS
```

[Build and test instructions](README.md#build-and-test) · [Test cases](VTESTTests/VaultTests.swift)

The manifest checks the contents of the listed files against this source snapshot.
It cannot verify the provenance of the manifest itself or the contents of a signed App Store download.
Apple signing, provisioning profiles, store submissions and marketing materials are outside this repository.
