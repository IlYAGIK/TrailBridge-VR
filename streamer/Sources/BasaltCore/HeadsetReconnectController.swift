import Foundation

public struct AlvrTrackingTimeoutError: LocalizedError {
    public init() {}
    public var errorDescription: String? {
        "Quest reported StreamReady but sent no tracking timestamps; "
            + "keep the headset awake with ALVR in the foreground, then retry"
    }
}

/// Owns one headset session. Discovery offers endpoints only while waiting;
/// USB can retry its fixed endpoint without another beacon. All failures,
/// including missing tracking after StreamReady, follow the same retry path.
///
/// One beacon is acted on while connected over Wi-Fi: the connected headset's
/// own, once its stream has gone silent. An ALVR client announces itself only
/// while it is not streaming (ALVR 20 `connection_pipeline` stops announcing
/// once a streamer connects), so that beacon means the client has started
/// over, for example after the player restarted ALVR, and the connection here
/// is stale. It is closed and the headset connected again at once, without
/// waiting for the old socket to time out. While the headset still streams, a
/// beacon with its address is ignored: anyone on the network can send one,
/// and it must not end a healthy session.
public actor HeadsetReconnectController {
    /// A restarted ALVR takes seconds to start and announce itself; a brief
    /// Wi-Fi gap is shorter, so it cannot pair with a stray beacon.
    static let restartSilenceNanoseconds: UInt64 = 3_000_000_000
    static let ignoredBeaconLogIntervalNanoseconds: UInt64 = 30_000_000_000

    public struct Endpoint: Sendable {
        public let host: String
        public let protocolID: UInt64?
        public init(host: String, protocolID: UInt64? = nil) {
            self.host = host
            self.protocolID = protocolID
        }
    }

    public struct Connection: Sendable {
        public let refreshRate: Float
        public let close: @Sendable () -> Void
        /// How long the headset has sent nothing on its stream; nil if unknown.
        public let uplinkSilence: @Sendable () -> UInt64?
        public init(refreshRate: Float, close: @escaping @Sendable () -> Void,
                    uplinkSilence: @escaping @Sendable () -> UInt64? = { nil }) {
            self.refreshRate = refreshRate
            self.close = close
            self.uplinkSilence = uplinkSilence
        }
    }

    public enum State: Equatable, Sendable { case waiting, connecting, connected, stopped }
    public private(set) var state: State = .waiting
    private let wired: Bool
    private let prepareWiredAttempt: @Sendable () async throws -> Void
    private let connect: @Sendable (Endpoint, Float, Bool, @escaping @Sendable () -> Void) async throws -> Connection
    private let sleep: @Sendable () async throws -> Void
    private let log: @Sendable (String) -> Void
    private let now: @Sendable () -> UInt64
    private var refreshRate: Float
    private var hasConnected = false
    private var attemptID: UUID?
    private var attemptDisconnected = false
    private var connection: Connection?
    private var worker: Task<Void, Never>?
    private var lastFailure: String?
    private var repeatedFailures = 0
    /// The connected headset's address.
    private var connectedHost: String?
    private var ignoredBeaconLoggedAt: UInt64?

    public init(wired: Bool, refreshRate: Float,
                prepareWiredAttempt: @escaping @Sendable () async throws -> Void = {},
                connect: @escaping @Sendable (Endpoint, Float, Bool, @escaping @Sendable () -> Void) async throws -> Connection,
                sleep: @escaping @Sendable () async throws -> Void = {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                }, log: @escaping @Sendable (String) -> Void = { print($0) },
                now: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) {
        self.wired = wired
        self.prepareWiredAttempt = prepareWiredAttempt
        self.refreshRate = refreshRate
        self.connect = connect
        self.sleep = sleep
        self.log = log
        self.now = now
    }

    /// Retains the existing bounded USB startup failure behaviour.
    public func connectInitially(_ endpoint: Endpoint) async throws {
        guard state == .waiting else { return }
        try await run(endpoint, maximumAttempts: 10)
    }

    public func offer(_ endpoint: Endpoint) {
        if state == .connected, !wired {
            guard endpoint.host == connectedHost else {
                logIgnoredBeacon("Another headset announced itself; staying with the connected one")
                return
            }
            guard let silence = connection?.uplinkSilence(),
                  silence >= Self.restartSilenceNanoseconds else {
                logIgnoredBeacon("A beacon named the connected headset while it is streaming; ignored")
                return
            }
            log("The connected headset announced itself again; its connection here is stale")
            dropConnection()
        }
        guard state == .waiting else { return }
        state = .connecting
        worker = Task {
            try? await self.run(endpoint, maximumAttempts: self.wired ? nil : 1)
        }
    }

    public func shutdown() {
        state = .stopped
        attemptID = nil
        connectedHost = nil
        worker?.cancel()
        worker = nil
        connection?.close()
        connection = nil
    }

    private func disconnected(_ id: UUID, endpoint: Endpoint) {
        guard state != .stopped, attemptID == id, !attemptDisconnected else { return }
        guard state == .connected else {
            attemptDisconnected = true
            return
        }
        dropConnection()
        if wired { offer(endpoint) }
    }

    /// One line at most every `ignoredBeaconLogIntervalNanoseconds`.
    private func logIgnoredBeacon(_ message: String) {
        let time = now()
        if let last = ignoredBeaconLoggedAt, time >= last,
           time - last < Self.ignoredBeaconLogIntervalNanoseconds { return }
        ignoredBeaconLoggedAt = time
        log(message)
    }

    /// Closes the connected headset's connection; a later disconnect report
    /// from it changes nothing.
    private func dropConnection() {
        attemptDisconnected = true
        connection?.close()
        connection = nil
        connectedHost = nil
        state = .waiting
        log("Headset disconnected; waiting for it to reconnect…")
    }

    private func run(_ endpoint: Endpoint, maximumAttempts: Int?) async throws {
        var attempts = 0
        while state != .stopped, !Task.isCancelled {
            state = .connecting
            let id = UUID()
            attemptID = id
            attemptDisconnected = false
            attempts += 1
            do {
                if wired { try await prepareWiredAttempt() }
                try Task.checkCancellation()
                guard state != .stopped else { return }
                let result = try await connect(endpoint, refreshRate, hasConnected) {
                    Task { await self.disconnected(id, endpoint: endpoint) }
                }
                guard state != .stopped, !Task.isCancelled,
                      !attemptDisconnected else {
                    result.close()
                    throw CancellationError()
                }
                connection = result
                state = .connected
                connectedHost = endpoint.host
                refreshRate = result.refreshRate
                if hasConnected { log("Headset reconnected") }
                hasConnected = true
                lastFailure = nil
                repeatedFailures = 0
                return
            } catch {
                guard state != .stopped, !Task.isCancelled else { return }
                // Retries come once a second. Log a failure when it changes,
                // then only every tenth repeat, so one cause is one line.
                let failure = error.localizedDescription
                if failure == lastFailure {
                    repeatedFailures += 1
                    if repeatedFailures % 10 == 0 {
                        log("ALVR handshake still failing after \(repeatedFailures + 1) attempts: \(failure)")
                    }
                } else {
                    lastFailure = failure
                    repeatedFailures = 0
                    log("ALVR handshake failed: \(failure)")
                }
                if let maximumAttempts, attempts >= maximumAttempts {
                    state = .waiting
                    throw error
                }
                do { try await sleep() }
                catch {
                    if state != .stopped { state = .waiting }
                    return
                }
            }
        }
    }
}
