import Foundation
import Network
import Synchronization

/// One use only. The QR host may be either the sender or the recipient.
/// Operations are ordered. Cancellation also works between calls, while the
/// owner is reading a confirmation or authenticating an individual item.
final class NearbyLink: Sendable {
    enum Role: UInt8, Sendable {
        case send = 1, receive
    }
    enum Failure: Error, Equatable, Sendable {
        case invalidInvitation, wrongRole, expired, networkUnavailable, disconnected, authentication, invalidFrame, timedOut
    }

    static let maximumFrameLength = 266_240
    private enum Phase { case invited, comparing, open }

    private struct Session {
        var invite: NearbyInvitation?
        var phase = Phase.invited
        var busy = false
        var listener: NWListener?
        var connection: NWConnection?
        var opening: CheckedContinuation<NWConnection, Error>?
        var firstByte: UInt8?
        var waiting: CheckedContinuation<UInt8, Error>?
        var onDisconnect: (@Sendable () -> Void)?
        var terminalError: Error?
        var deadline: ContinuousClock.Instant
        var watchdog: Task<Void, Never>?

        func check() throws {
            if let terminalError { throw terminalError }
            guard deadline > .now else { throw phase == .open ? Failure.timedOut : Failure.expired }
        }
    }

    private let queue = DispatchQueue(label: "dev.pomper.PetalVault.nearby")
    private let session: Mutex<Session>
    var invitation: String? { session.withLock { $0.invite?.code } }

    init(role: Role, scanning code: String? = nil) throws {
        let invite = try NearbyInvitation(role: role, scanning: code)
        session = Mutex(Session(invite: invite, deadline: invite.deadline))
        session.withLock { $0.watchdog = timeout(at: invite.deadline) }
    }

    deinit { cancel() }

    /// Register before connect(). The closure can run on a network queue.
    func onDisconnect(_ handler: @escaping @Sendable () -> Void) {
        session.withLock { state in
            if state.terminalError == nil { state.onDisconnect = handler }
        }
    }

    var isConnected: Bool {
        session.withLock {
            $0.terminalError == nil && $0.phase == .open && $0.deadline > .now && $0.connection?.state == .ready
        }
    }

    /// The caller shows the returned number and asks the user to check it
    /// on the other screen. Never transmit the display number as a proof.
    func connect() async throws -> String {
        let comparison = try await perform(from: .invited, to: .comparing) {
            guard let invite = session.withLock({ $0.invite }) else { throw Failure.expired }
            let parameters = try NearbyTLS.parameters(for: invite, queue: queue)
            let connection = try await establish(parameters, invite)
            let code = try NearbyTLS.comparison(for: connection, invite: invite)
            // Reject modified QR role, service or protocol even before the
            // human comparison. This exchange contains no library metadata.
            try await write(invite.context)
            guard try await read(invite.context.count) == invite.context else { throw Failure.authentication }
            session.withLock { $0.invite = nil }
            return code
        }
        watchPeer()
        return comparison
    }

    /// Call only after a local match. Wait for the peer's explicit approval.
    func confirm() async throws {
        try await perform(from: .comparing, to: .open) {
            try await write(Data([0xAC]))
            guard try await nextByte() == 0xAC else { throw Failure.authentication }
        }
        watchPeer()
    }

    func send(_ frame: Data) async throws {
        try await perform(from: .open, to: .open) {
            guard (1...Self.maximumFrameLength).contains(frame.count) else { throw Failure.invalidFrame }
            let length = withUnsafeBytes(of: UInt32(frame.count).bigEndian) { Data($0) }
            try await write(length + frame)
        }
    }

    func receive() async throws -> Data {
        let frame = try await perform(from: .open, to: .open) {
            let first = try await nextByte()
            let count = try await read(3).reduce(Int(first)) { ($0 << 8) | Int($1) }
            guard (1...Self.maximumFrameLength).contains(count) else { throw Failure.invalidFrame }
            return try await read(count)
        }
        watchPeer()
        return frame
    }

    /// Graceful close after the last receipt has been sent.
    func finish() { stop(Failure.disconnected, graceful: true) }
    func cancel() { stop(CancellationError()) }

    private func perform<Value: Sendable>(from expected: Phase, to next: Phase,
                                          _ action: () async throws -> Value) async throws -> Value {
        try await withTaskCancellationHandler {
            do {
                try Task.checkCancellation()
                try session.withLock { state in
                    try state.check()
                    guard state.phase == expected, !state.busy else { throw Failure.authentication }
                    state.busy = true
                }
                let result = try await action()
                try Task.checkCancellation()
                try session.withLock { state in
                    try state.check()
                    state.busy = false
                    state.phase = next
                    if next == .open {
                        state.watchdog?.cancel()
                        state.deadline = .now + .seconds(90)
                        state.watchdog = timeout(at: state.deadline)
                    }
                }
                return result
            } catch {
                stop(error)
                throw session.withLock { $0.terminalError } ?? error
            }
        } onCancel: { cancel() }
    }

    private func timeout(at deadline: ContinuousClock.Instant) -> Task<Void, Never> {
        Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.stop(Failure.timedOut, ifExpired: deadline)
        }
    }

    private func stop(_ error: Error, graceful: Bool = false, ifExpired deadline: ContinuousClock.Instant? = nil) {
        let handler = session.withLock { state -> (@Sendable () -> Void)? in
            guard state.terminalError == nil, deadline == nil || state.deadline == deadline else { return nil }
            let reason: Error = deadline != nil && state.phase != .open ? Failure.expired : error
            state.terminalError = reason
            state.watchdog?.cancel()
            state.invite = nil
            state.listener?.cancel()
            state.listener = nil
            if graceful { state.connection?.cancel() } else { state.connection?.forceCancel() }
            state.connection = nil
            state.opening?.resume(throwing: reason)
            state.opening = nil
            state.waiting?.resume(throwing: reason)
            state.waiting = nil
            defer { state.onDisconnect = nil }
            guard state.phase != .invited, !(reason is CancellationError), !graceful else { return nil }
            return state.onDisconnect
        }
        handler?()
    }

    // MARK: - Local Network.framework transport

    private static let serviceType = "_petalvault._tcp"

    private func establish(_ parameters: NWParameters, _ invite: NearbyInvitation) async throws -> NWConnection {
        try await withCheckedThrowingContinuation { continuation in
            do {
                try session.withLock { state in
                    try state.check()
                    if invite.code != nil {
                        var service = NWListener.Service(name: invite.name, type: Self.serviceType, domain: "local.")
                        service.noAutoRename = true
                        let listener = try NWListener(using: parameters)
                        listener.newConnectionLimit = 1
                        listener.service = service
                        listener.newConnectionHandler = { [weak self] peer in
                            guard let self else { peer.forceCancel(); return }
                            self.accept(peer)
                        }
                        listener.stateUpdateHandler = { [weak self] update in
                            if case .failed = update { self?.stop(Failure.networkUnavailable) }
                        }
                        state.listener = listener
                        state.opening = continuation
                        listener.start(queue: queue)
                    } else {
                        let target = NWEndpoint.service(name: invite.name, type: Self.serviceType,
                                                        domain: "local.", interface: nil)
                        state.opening = continuation
                        start(NWConnection(to: target, using: parameters), in: &state)
                    }
                }
            } catch { continuation.resume(throwing: Failure.networkUnavailable) }
        }
    }

    private func accept(_ peer: NWConnection) {
        session.withLock { state in
            guard state.listener != nil, state.connection == nil, state.terminalError == nil,
                  state.deadline > .now else { peer.forceCancel(); return }
            state.listener?.cancel()
            state.listener = nil
            start(peer, in: &state)
        }
    }

    private func start(_ connection: NWConnection, in state: inout Session) {
        state.connection = connection
        let outgoing = state.invite?.code == nil
        connection.stateUpdateHandler = { [weak self] update in
            guard let self else { return }
            switch update {
            case .ready:
                guard outgoing else { connected(); return }
                // preferNoProxies is a preference. Require a direct connection
                // before releasing the scanner's connection to the protocol.
                let peer = session.withLock { $0.connection }
                peer?.requestEstablishmentReport(queue: queue) { [weak self] report in
                    guard report?.usedProxy == false else {
                        self?.stop(Failure.networkUnavailable)
                        return
                    }
                    self?.connected()
                }
            // A rejected pin can appear as waiting(.tls) on the scanner.
            // Never retry a failed authentication with the same invitation.
            case .failed(.tls), .waiting(.tls): stop(Failure.authentication)
            case .failed(.dns): stop(Failure.networkUnavailable)
            case .failed, .cancelled: stop(Failure.disconnected)
            case .waiting:
                // Allow the initial local-network permission prompt. Never
                // resume a transfer on a replacement path after it starts.
                if session.withLock({ $0.opening == nil }) { stop(Failure.disconnected) }
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private func connected() {
        session.withLock { state in
            guard let peer = state.connection else { return }
            state.opening?.resume(returning: peer)
            state.opening = nil
        }
    }

    private func current() throws -> NWConnection {
        try session.withLock { state in
            try state.check()
            guard let peer = state.connection, peer.state == .ready else { throw Failure.disconnected }
            return peer
        }
    }

    /// A remote FIN may not change NWConnection.state until a receive is
    /// pending. Read ahead by just one byte while waiting for local approval,
    /// biometric verification or the final publication of an item.
    private func watchPeer() {
        guard let peer = session.withLock({ $0.connection }) else { return }
        peer.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] data, _, complete, error in
            guard let self else { return }
            guard error == nil, !complete, let byte = data?.first else {
                stop(Failure.disconnected)
                return
            }
            session.withLock { state in
                guard state.terminalError == nil else { return }
                if let waiting = state.waiting {
                    state.waiting = nil
                    waiting.resume(returning: byte)
                } else {
                    state.firstByte = byte
                }
            }
        }
    }

    private func nextByte() async throws -> UInt8 {
        try await withCheckedThrowingContinuation { continuation in
            session.withLock { state in
                if let error = state.terminalError {
                    continuation.resume(throwing: error)
                } else if let byte = state.firstByte {
                    state.firstByte = nil
                    continuation.resume(returning: byte)
                } else {
                    state.waiting = continuation
                }
            }
        }
    }

    private func write(_ data: Data) async throws {
        let peer = try current()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            peer.send(content: data, completion: .contentProcessed { error in
                if error != nil { continuation.resume(throwing: Failure.disconnected) }
                else { continuation.resume() }
            })
        }
    }

    private func read(_ count: Int) async throws -> Data {
        let peer = try current()
        var bytes = Data()
        while bytes.count < count {
            try Task.checkCancellation()
            let remaining = count - bytes.count
            let part: Data = try await withCheckedThrowingContinuation { continuation in
                peer.receive(minimumIncompleteLength: remaining, maximumLength: remaining) { data, _, _, error in
                    guard error == nil, let data, !data.isEmpty, data.count <= remaining else {
                        continuation.resume(throwing: Failure.disconnected)
                        return
                    }
                    continuation.resume(returning: data)
                }
            }
            bytes.append(part)
        }
        return bytes
    }
}
