import AVFoundation
import Foundation
import UniformTypeIdentifiers
import os

/// AVFoundation calls its delegate on `queue`. Only that serial queue touches the
/// loading requests. The main actor can revoke access while a read is in flight.
final class EncryptedAssetResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private let reader: VaultMediaReader
    private let url = URL(string: "vtestcrypto://asset/\(UUID().uuidString)")!
    private let queue = DispatchQueue(label: "dev.pomper.PetalVault.assetloader", qos: .userInitiated,
                                      autoreleaseFrequency: .workItem)
    private let revoked = OSAllocatedUnfairLock(initialState: false)
    private var pending: [ObjectIdentifier: AVAssetResourceLoadingRequest] = [:]

    init(reader: VaultMediaReader) {
        self.reader = reader
    }

    func makeAsset() -> AVURLAsset {
        // Only serve the authorized container. Reject references to other media.
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
        ])
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    func close() {
        revoked.withLock { $0 = true }
        reader.close()
        // Each pending request has exactly one continuation on the queue.
        // It will finish with cancellation unless AVFoundation cancelled it first.
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard request.request.url == url, !revoked.withLock({ $0 }) else { return false }
        if let info = request.contentInformationRequest {
            info.contentType = reader.metadata.uti ?? UTType.mpeg4Movie.identifier
            info.contentLength = reader.byteCount
            info.isByteRangeAccessSupported = true
            info.isEntireLengthAvailableOnDemand = true
        }
        let identifier = ObjectIdentifier(request)
        pending[identifier] = request
        respondNext(identifier)
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        pending.removeValue(forKey: ObjectIdentifier(loadingRequest))
    }

    /// Yield to cancellation and new seeks between chunks, including open-ended reads.
    private func respondNext(_ identifier: ObjectIdentifier) {
        guard let request = pending.removeValue(forKey: identifier),
              !request.isCancelled, !request.isFinished else { return }
        do {
            guard !revoked.withLock({ $0 }) else { throw URLError(.cancelled) }
            guard let data = request.dataRequest else {
                request.finishLoading()
                return
            }
            let start = data.requestedOffset
            let offset = data.currentOffset
            let length = reader.byteCount
            guard start >= 0, start <= length, offset >= start,
                  data.requestsAllDataToEndOfResource || data.requestedLength >= 0 else {
                throw URLError(.badServerResponse)
            }
            // Clamp before adding. AVFoundation can request Int.max bytes.
            let end = data.requestsAllDataToEndOfResource
                ? length
                : start + min(length - start, Int64(data.requestedLength))
            if offset < end {
                let count = Int(min(end - offset, Int64(VaultStreamCipher.segmentSize)))
                let chunk = try reader.read(offset: offset, count: count)
                guard chunk.count == count else { throw URLError(.cannotDecodeContentData) }
                guard !request.isCancelled else { return }
                guard !revoked.withLock({ $0 }) else { throw URLError(.cancelled) }
                data.respond(with: chunk)
                if data.currentOffset < end {
                    pending[identifier] = request
                    queue.async { self.respondNext(identifier) }
                    return
                }
            }
            if !request.isCancelled { request.finishLoading() }
        } catch {
            if !request.isCancelled { request.finishLoading(with: error) }
        }
    }
}
