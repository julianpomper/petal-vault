import CryptoKit
import Foundation
import Network
import Security

/// Apple TN3213: Network.framework's TLS-PSK does not support TLS 1.3.
/// Pin both one-use identities instead. No identity is installed in Keychain.
enum NearbyTLS {
    private static let protocolName = "petal-vault/1"

    static func parameters(for invite: NearbyInvitation, queue: DispatchQueue) throws -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_add_tls_application_protocol(options, protocolName)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_peer_authentication_required(options, true)
        sec_protocol_options_set_local_identity(options, try EphemeralIdentity.create(invite.localKey))
        let pin = invite.peerPin
        sec_protocol_options_set_verify_block(options, { metadata, _, complete in
            complete(matchesPeer(metadata, pin: pin))
        }, queue)

        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        parameters.includePeerToPeer = true
        parameters.acceptLocalOnly = true
        parameters.preferNoProxies = true
        parameters.prohibitedInterfaceTypes = [.cellular, .other, .loopback]
        guard let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options else {
            throw NearbyLink.Failure.networkUnavailable
        }
        // Inbound local-only alone doesn't limit outgoing packets.
        ip.hopLimit = 1
        return parameters
    }

    private static func matchesPeer(_ metadata: sec_protocol_metadata_t, pin: Data) -> Bool {
        var count = 0
        var matches = false
        let available = sec_protocol_metadata_access_peer_certificate_chain(metadata) { wrapper in
            count += 1
            let certificate = sec_certificate_copy_ref(wrapper).takeRetainedValue()
            guard count == 1, let key = SecCertificateCopyKey(certificate),
                  let bytes = SecKeyCopyExternalRepresentation(key, nil) as Data?,
                  bytes.count == 65 else { return }
            matches = Data(SHA256.hash(data: bytes)) == pin
        }
        return available && count == 1 && matches
    }

    static func comparison(for connection: NWConnection, invite: NearbyInvitation) throws -> String {
        guard let tls = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else {
            throw NearbyLink.Failure.authentication
        }
        let metadata = tls.securityProtocolMetadata
        guard let name = sec_protocol_metadata_copy_negotiated_protocol(metadata) else { throw NearbyLink.Failure.authentication }
        defer { free(UnsafeMutableRawPointer(mutating: name)) }
        guard sec_protocol_metadata_get_negotiated_tls_protocol_version(metadata) == .TLSv13,
              String(cString: name) == protocolName,
              !sec_protocol_metadata_get_early_data_accepted(metadata),
              matchesPeer(metadata, pin: invite.peerPin) else { throw NearbyLink.Failure.authentication }

        // This is a display value only. The actual authentication is mutual TLS.
        let label = "EXPORTER-PetalVault-Pairing-v1"
        let context = Array(invite.context)
        let output = sec_protocol_metadata_create_secret_with_context(metadata, label.utf8.count, label, context.count, context, 4)
        guard let output else { throw NearbyLink.Failure.authentication }
        let bytes = output as DispatchData
        guard bytes.count == 4 else { throw NearbyLink.Failure.authentication }
        let value = bytes.reduce(UInt32.zero) { ($0 << 8) | UInt32($1) }
        return String(format: "%06u", value % 1_000_000)
    }
}

/// Encode only the fixed shape of our own fresh X.509 leaf. The Security
/// framework parses peer certificates and performs the TLS handshake.
private enum EphemeralIdentity {
    static func create(_ signingKey: P256.Signing.PrivateKey) throws -> sec_identity_t {
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits: 256
        ]
        guard let encoded = try? certificate(signingKey),
              let leaf = SecCertificateCreateWithData(nil, encoded as CFData),
              let key = SecKeyCreateWithData(signingKey.x963Representation as CFData, attributes as CFDictionary, nil),
              let identity = SecIdentityCreate(nil, leaf, key),
              let result = sec_identity_create(identity) else { throw NearbyLink.Failure.authentication }
        return result
    }

    private static func certificate(_ key: P256.Signing.PrivateKey) throws -> Data {
        // ecdsa-with-SHA256 (1.2.840.10045.4.3.2), commonName (2.5.4.3).
        let algorithm = der(0x30, Data([0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02]))
        let commonName = Data([0x06, 0x03, 0x55, 0x04, 0x03]) + der(0x0c, Data("Petal Vault".utf8))
        let name = der(0x30, der(0x31, der(0x30, commonName)))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        let start = der(0x17, Data(formatter.string(from: Date(timeIntervalSinceNow: -300)).utf8))
        let end = der(0x17, Data(formatter.string(from: Date(timeIntervalSinceNow: 3_600)).utf8))
        let serial = der(0x02, Data([1]) + SHA256.hash(data: key.publicKey.derRepresentation).prefix(16))
        let fields = [serial, algorithm, name, der(0x30, start + end), name, key.publicKey.derRepresentation]
        let tbs = der(0x30, fields.reduce(Data(), +))
        let signature = try key.signature(for: tbs)
        return der(0x30, tbs + algorithm + der(0x03, Data([0]) + signature.derRepresentation))
    }

    private static func der(_ tag: UInt8, _ body: Data) -> Data {
        // All fields are fixed-size or generated by CryptoKit and under 512 bytes.
        var data = Data([tag])
        if body.count < 128 {
            data.append(UInt8(body.count))
        } else if body.count <= 255 {
            data.append(contentsOf: [0x81, UInt8(body.count)])
        } else {
            data.append(contentsOf: [0x82, UInt8(body.count >> 8), UInt8(truncatingIfNeeded: body.count)])
        }
        data.append(body)
        return data
    }
}
