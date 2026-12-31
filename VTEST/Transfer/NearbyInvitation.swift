import CryptoKit
import Foundation

/// A QR code carries a pin for the host and a fresh client credential valid only
/// for this invite. It contains neither device identifiers nor any vault key.
/// The client proves possession through TLS 1.3 client authentication.
struct NearbyInvitation: Sendable {
    private static let lifetime: Int64 = 120
    let name: String
    let hostRole: NearbyLink.Role
    let deadline: ContinuousClock.Instant
    let code: String?
    let localKey: P256.Signing.PrivateKey
    let peerPin: Data

    init(role: NearbyLink.Role, scanning: String?, now: Date = Date()) throws {
        if let scanning {
            guard scanning.utf8.count <= 180 else { throw NearbyLink.Failure.invalidInvitation }
            let fields = scanning.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count == 6, fields[0] == "PV1",
                  let roleValue = UInt8(fields[1]), String(roleValue) == fields[1],
                  let remote = NearbyLink.Role(rawValue: roleValue),
                  let identifier = UUID(uuidString: String(fields[2])), identifier.uuidString == fields[2],
                  let expiry = Int64(fields[3]), String(expiry) == fields[3],
                  let pin = Self.decode(fields[4]), let credential = Self.decode(fields[5]),
                  let key = try? P256.Signing.PrivateKey(rawRepresentation: credential)
            else { throw NearbyLink.Failure.invalidInvitation }
            guard role != remote else { throw NearbyLink.Failure.wrongRole }
            let remaining = Double(expiry) - now.timeIntervalSince1970
            guard remaining > 0, remaining <= Double(Self.lifetime + 15) else { throw NearbyLink.Failure.expired }
            name = identifier.uuidString
            hostRole = remote
            deadline = .now + .seconds(min(remaining, Double(Self.lifetime)))
            localKey = key
            peerPin = pin
            code = nil
        } else {
            let clientKey = P256.Signing.PrivateKey()
            let expiry = Int64(now.timeIntervalSince1970) + Self.lifetime
            name = UUID().uuidString
            hostRole = role
            localKey = P256.Signing.PrivateKey()
            peerPin = Self.pin(clientKey.publicKey)
            deadline = .now + .seconds(Self.lifetime)
            code = ["PV1", String(role.rawValue), name, String(expiry),
                    Self.pin(localKey.publicKey).base64EncodedString(),
                    clientKey.rawRepresentation.base64EncodedString()].joined(separator: ":")
        }
    }

    private static func decode(_ encoded: Substring) -> Data? {
        guard let data = Data(base64Encoded: String(encoded)), data.count == 32,
              data.base64EncodedString() == encoded else { return nil }
        return data
    }

    private static func pin(_ key: P256.Signing.PublicKey) -> Data {
        Data(SHA256.hash(data: key.x963Representation))
    }

    // Public, role-specific TLS exporter context. Never send or log the QR payload.
    var context: Data { Data("PV1:\(hostRole.rawValue):\(name)".utf8) }
}
