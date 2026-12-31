import Foundation

protocol TransferEndpoint: Sendable {
    func send(_ frame: Data) async throws
    func receive() async throws -> Data
}

/// Application framing inside one confirmed TLS session. Each side processes
/// the manifest in order, and a receipt always names the precise item index.
struct TransferPipe: Sendable {
    let endpoint: any TransferEndpoint
    static let chunkSize = 256 * 1024
    enum Tag: UInt8 {
        case offer = 1, manifest, accept, ready, skip, data, end, stored, complete, acknowledged
    }

    private func frame(_ tag: Tag, _ number: Int, bytes: Data = Data()) throws -> Data {
        guard var value = UInt32(exactly: number)?.bigEndian else { throw TransferError.invalid }
        var result = Data([tag.rawValue])
        withUnsafeBytes(of: &value) { result.append(contentsOf: $0) }
        result.append(bytes)
        return result
    }

    private func next() async throws -> (tag: Tag, value: Int, bytes: Data) {
        try Task.checkCancellation()
        let input = try await endpoint.receive()
        guard input.count >= 5, input.count <= Self.chunkSize + 5,
              let tag = input.first.flatMap(Tag.init(rawValue:)) else { throw TransferError.invalid }
        let number = input.dropFirst().prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        return (tag, number, Data(input.dropFirst(5)))
    }

    func signal(_ tag: Tag, index: Int) async throws {
        try Task.checkCancellation()
        try await endpoint.send(frame(tag, index))
    }

    func expect(_ tag: Tag, index: Int) async throws {
        let message = try await next()
        guard message.tag == tag, message.value == index, message.bytes.isEmpty else { throw TransferError.invalid }
    }

    func offer(_ manifest: TransferManifest) async throws {
        try manifest.validate()
        let encoded = try JSONEncoder().encode(manifest)
        guard encoded.count <= TransferManifest.maximumEncodedBytes else { throw TransferError.limit }
        try await signal(.offer, index: encoded.count)
        for offset in stride(from: 0, to: encoded.count, by: Self.chunkSize) {
            let bytes = encoded[offset..<min(encoded.count, offset + Self.chunkSize)]
            try await endpoint.send(frame(.manifest, offset, bytes: bytes))
        }
    }

    func readOffer() async throws -> TransferManifest {
        let header = try await next()
        guard header.tag == .offer, header.bytes.isEmpty,
              (1...TransferManifest.maximumEncodedBytes).contains(header.value) else { throw TransferError.invalid }
        var encoded = Data()
        while encoded.count < header.value {
            let part = try await next()
            guard part.tag == .manifest, part.value == encoded.count,
                  part.bytes.count == min(Self.chunkSize, header.value - encoded.count) else { throw TransferError.invalid }
            encoded.append(part.bytes)
        }
        let manifest = try JSONDecoder().decode(TransferManifest.self, from: encoded)
        try manifest.validate()
        return manifest
    }

    func wantsItem(index: Int) async throws -> Bool {
        let message = try await next()
        guard message.value == index, message.bytes.isEmpty,
              message.tag == .ready || message.tag == .skip else { throw TransferError.invalid }
        return message.tag == .ready
    }

    func writeChunk(_ bytes: Data, index: Int) async throws {
        guard (1...Self.chunkSize).contains(bytes.count) else { throw TransferError.invalid }
        try await endpoint.send(frame(.data, index, bytes: bytes))
    }

    func readChunk(index: Int, remaining: Int64) async throws -> Data {
        let message = try await next()
        guard message.tag == .data, message.value == index, remaining > 0,
              message.bytes.count == min(Int64(Self.chunkSize), remaining) else { throw TransferError.invalid }
        return message.bytes
    }
}
