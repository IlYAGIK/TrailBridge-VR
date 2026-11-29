import XCTest
@testable import BasaltCore

final class HeadsetReconnectControllerTests: XCTestCase {
    private final class SilenceBox: @unchecked Sendable {
        private let lock = NSLock()
        private var current: UInt64? = 0
        var value: UInt64? { lock.lock(); defer { lock.unlock() }; return current }
        func set(_ value: UInt64?) { lock.lock(); current = value; lock.unlock() }
    }

    private actor Fixture {
        /// The connected headset's stream silence; it streams unless a test says otherwise.
        nonisolated let silence = SilenceBox()
        /// Like the app's connections, closing one reports its disconnect.
        var closeReportsDisconnect = false
        var attempts = 0
        var preparations = 0
        var preparationFailures = 0
        var failures = 0
        var sleeps = 0
        var closes = 0
        var requestedRates = [Float]()
        var disconnect: (@Sendable () -> Void)?
        var holdConnection = false
        var connectGate: CheckedContinuation<Void, Never>?

        func failNext(_ count: Int) { failures = count }
        func failPreparation(_ count: Int) { preparationFailures = count }
        func prepare() throws {
            preparations += 1
            if preparationFailures > 0 {
                preparationFailures -= 1
                throw BasaltError("forward unavailable")
            }
        }
        func drop() { disconnect?() }
        func closed() { closes += 1 }
        func hold() { holdConnection = true }
        func reportDisconnectOnClose() { closeReportsDisconnect = true }
        func release() { connectGate?.resume(); connectGate = nil }
        func connect(_ endpoint: HeadsetReconnectController.Endpoint, rate: Float,
                     reconnect: Bool, disconnect: @escaping @Sendable () -> Void) async throws
            -> HeadsetReconnectController.Connection {
            attempts += 1
            requestedRates.append(rate)
            if failures > 0 {
                failures -= 1
                throw AlvrTrackingTimeoutError()
            }
            self.disconnect = disconnect
            if holdConnection { await withCheckedContinuation { connectGate = $0 } }
            let reportsDisconnect = closeReportsDisconnect, silence = self.silence
            return .init(refreshRate: 90, close: {
                if reportsDisconnect { disconnect() }
                Task { await self.closed() }
            }, uplinkSilence: { silence.value })
        }
        func backoff(block: Bool) async throws {
            sleeps += 1
            if block { try await Task.sleep(nanoseconds: 60_000_000_000) }
        }
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var values = [String]()
        func append(_ value: String) { lock.lock(); values.append(value); lock.unlock() }
        var snapshot: [String] { lock.lock(); defer { lock.unlock() }; return values }
    }

    func testRepeatedIdenticalFailuresAreLoggedOnce() async {
        let lines = Lines()
        let controller = HeadsetReconnectController(wired: true, refreshRate: 72, connect: { _, _, _, _ in
            throw BasaltError("adb forward: device [serial] not found")
        }, sleep: {}, log: { lines.append($0) })
        // The bounded startup path makes ten attempts with the same failure.
        do {
            try await controller.connectInitially(.init(host: "127.0.0.1"))
            XCTFail("expected the startup attempts to fail")
        } catch {}
        XCTAssertEqual(lines.snapshot, ["ALVR handshake failed: adb forward: device [serial] not found"])
    }

    func testSerialIsRedactedFromADBErrors() {
        XCTAssertEqual(
            AlvrWiredConnection.redactingSerial(
                in: "adb command failed: adb: device 'TESTQUEST00042' not found",
                arguments: ["-s", "TESTQUEST00042", "forward", "tcp:9943", "tcp:9943"]),
            "adb command failed: adb: device '[serial]' not found")
        XCTAssertEqual(
            AlvrWiredConnection.redactingSerial(in: "no devices", arguments: ["devices"]), "no devices")
    }

    private func controller(_ fixture: Fixture, wired: Bool = true,
                            blockingBackoff: Bool = false) -> HeadsetReconnectController {
        HeadsetReconnectController(wired: wired, refreshRate: 85,
                                  prepareWiredAttempt: { try await fixture.prepare() }, connect: {
            try await fixture.connect($0, rate: $1, reconnect: $2, disconnect: $3)
        }, sleep: { try await fixture.backoff(block: blockingBackoff) }, log: { _ in })
    }

    private func eventually(_ condition: () async -> Bool,
                            file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<1_000 {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("Reconnect condition did not arrive", file: file, line: line)
    }

    func testDisconnectRetriesUntilSuccessAndRetainsNegotiatedRate() async throws {
        let fixture = Fixture(), endpoint = HeadsetReconnectController.Endpoint(host: "127.0.0.1")
        let controller = controller(fixture)
        try await controller.connectInitially(endpoint)
        await fixture.failNext(2)
        await fixture.drop()
        try await eventually {
            let attempts = await fixture.attempts
            let state = await controller.state
            return attempts == 4 && state == .connected
        }
        let rates = await fixture.requestedRates
        XCTAssertEqual(rates, [85, 90, 90, 90])
        let sleeps = await fixture.sleeps
        XCTAssertEqual(sleeps, 2)
        let preparations = await fixture.preparations
        XCTAssertEqual(preparations, 4)
        await controller.shutdown()
    }

    func testTrackingTimeoutIsRetried() async throws {
        let fixture = Fixture()
        await fixture.failNext(1)
        let controller = controller(fixture)
        try await controller.connectInitially(.init(host: "127.0.0.1"))
        let attempts = await fixture.attempts
        XCTAssertEqual(attempts, 2)
        let preparations = await fixture.preparations
        XCTAssertEqual(preparations, 2)
        await controller.shutdown()
    }

    func testFailedForwardRestorationRetriesBeforeOpeningHeadsetSocket() async throws {
        let fixture = Fixture()
        await fixture.failPreparation(1)
        let controller = controller(fixture)
        try await controller.connectInitially(.init(host: "127.0.0.1"))
        let preparations = await fixture.preparations
        let attempts = await fixture.attempts
        let sleeps = await fixture.sleeps
        XCTAssertEqual(preparations, 2)
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(sleeps, 1)
        await controller.shutdown()
    }

    func testShutdownInterruptsBackoffAndPreventsFurtherAttempts() async throws {
        let fixture = Fixture()
        let controller = controller(fixture, blockingBackoff: true)
        try await controller.connectInitially(.init(host: "127.0.0.1"))
        await fixture.failNext(10)
        await fixture.drop()
        try await eventually { await fixture.sleeps == 1 }
        await controller.shutdown()
        await controller.offer(.init(host: "127.0.0.1"))
        await fixture.drop()
        let state = await controller.state
        let attempts = await fixture.attempts
        XCTAssertEqual(state, .stopped)
        XCTAssertEqual(attempts, 2)
    }

    func testShutdownBeforeFirstOfferNeverConnects() async {
        let fixture = Fixture()
        let controller = controller(fixture)
        await controller.shutdown()
        await controller.offer(.init(host: "127.0.0.1"))
        try? await controller.connectInitially(.init(host: "127.0.0.1"))
        let attempts = await fixture.attempts
        XCTAssertEqual(attempts, 0)
    }

    func testLateSuccessfulConnectionAfterShutdownIsClosed() async throws {
        let fixture = Fixture()
        await fixture.hold()
        let controller = controller(fixture)
        await controller.offer(.init(host: "127.0.0.1"))
        try await eventually { await fixture.attempts == 1 }
        await controller.shutdown()
        await fixture.release()
        try await eventually { await fixture.closes == 1 }
        let state = await controller.state
        XCTAssertEqual(state, .stopped)
    }

    func testSecondDisconnectAfterReconnect() async throws {
        let fixture = Fixture()
        let controller = controller(fixture)
        try await controller.connectInitially(.init(host: "127.0.0.1"))
        for expected in 2...3 {
            await fixture.drop()
            try await eventually {
                let attempts = await fixture.attempts
                let state = await controller.state
                return attempts == expected && state == .connected
            }
        }
        await controller.shutdown()
        try await eventually { await fixture.closes == 3 }
    }

    func testWirelessWaitsForDiscoveryAndIgnoresBeaconsWhileConnected() async throws {
        let fixture = Fixture(), endpoint = HeadsetReconnectController.Endpoint(host: "192.0.2.1")
        let controller = controller(fixture, wired: false)
        await controller.offer(endpoint)
        try await eventually { await controller.state == .connected }
        await controller.offer(endpoint)
        await fixture.drop()
        try await eventually { await controller.state == .waiting }
        let attempts = await fixture.attempts
        XCTAssertEqual(attempts, 1)
        let preparations = await fixture.preparations
        XCTAssertEqual(preparations, 0)
        await fixture.failNext(1)
        await controller.offer(endpoint)
        try await eventually { await controller.state == .waiting }
        await controller.offer(endpoint)
        try await eventually {
            let attempts = await fixture.attempts
            let state = await controller.state
            return attempts == 3 && state == .connected
        }
        await controller.shutdown()
    }

    private final class ManualClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current: UInt64 = 1_000_000_000
        var value: UInt64 { lock.lock(); defer { lock.unlock() }; return current }
        func advance(by nanoseconds: UInt64) { lock.lock(); current += nanoseconds; lock.unlock() }
    }

    func testWirelessReconnectsAtOnceWhenTheConnectedHeadsetAnnouncesItselfAgain() async throws {
        let fixture = Fixture(), clock = ManualClock(), lines = Lines()
        await fixture.reportDisconnectOnClose()
        let headset = HeadsetReconnectController.Endpoint(host: "192.0.2.1")
        let controller = HeadsetReconnectController(wired: false, refreshRate: 72, connect: {
            try await fixture.connect($0, rate: $1, reconnect: $2, disconnect: $3)
        }, sleep: {}, log: { lines.append($0) }, now: { clock.value })
        await controller.offer(headset)
        try await eventually { await controller.state == .connected }
        let staleDisconnect = await fixture.disconnect

        // While the headset streams, a beacon with its address is ignored:
        // anyone on the network could send one.
        fixture.silence.set(HeadsetReconnectController.restartSilenceNanoseconds - 1)
        await controller.offer(headset)
        // Another headset never displaces the connected one. Ignored beacons
        // are reported at most every thirty seconds.
        await controller.offer(.init(host: "192.0.2.2"))
        clock.advance(by: HeadsetReconnectController.ignoredBeaconLogIntervalNanoseconds)
        await controller.offer(.init(host: "192.0.2.2"))
        try await Task.sleep(nanoseconds: 50_000_000)
        var attempts = await fixture.attempts
        XCTAssertEqual(attempts, 1)
        let closesWhileStreaming = await fixture.closes
        XCTAssertEqual(closesWhileStreaming, 0)

        // Its stream silent, the connected headset announcing itself has
        // started over: the stale connection is closed, reporting its end as
        // the app's connections do, and the headset is connected again at once.
        fixture.silence.set(HeadsetReconnectController.restartSilenceNanoseconds)
        await controller.offer(headset)
        try await eventually {
            let attempts = await fixture.attempts
            let state = await controller.state
            return attempts == 2 && state == .connected
        }
        try await eventually { await fixture.closes == 1 }

        // The stale connection reporting its end again changes nothing.
        staleDisconnect?()
        try await Task.sleep(nanoseconds: 50_000_000)
        attempts = await fixture.attempts
        XCTAssertEqual(attempts, 2)
        let state = await controller.state
        XCTAssertEqual(state, .connected)
        XCTAssertEqual(lines.snapshot, [
            "A beacon named the connected headset while it is streaming; ignored",
            "Another headset announced itself; staying with the connected one",
            "The connected headset announced itself again; its connection here is stale",
            "Headset disconnected; waiting for it to reconnect…",
            "Headset reconnected",
        ])
        await controller.shutdown()
    }

    func testWiredSessionsIgnoreBeacons() async throws {
        let fixture = Fixture()
        fixture.silence.set(HeadsetReconnectController.restartSilenceNanoseconds)
        let controller = HeadsetReconnectController(wired: true, refreshRate: 72, connect: {
            try await fixture.connect($0, rate: $1, reconnect: $2, disconnect: $3)
        }, sleep: {}, log: { _ in })
        try await controller.connectInitially(.init(host: "127.0.0.1"))
        await controller.offer(.init(host: "127.0.0.1"))
        // A wrongly accepted beacon would start an attempt on a worker task.
        try await Task.sleep(nanoseconds: 50_000_000)
        let attempts = await fixture.attempts
        XCTAssertEqual(attempts, 1)
        let closes = await fixture.closes
        XCTAssertEqual(closes, 0)
        let state = await controller.state
        XCTAssertEqual(state, .connected)
        await controller.shutdown()
    }
}
