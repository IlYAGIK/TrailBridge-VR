import XCTest
@testable import BasaltCore

final class AlvrVideoStreamTests: XCTestCase {
    func testUninstallReleasesUDPPortAndIgnoresAnOldSender() throws {
        let reservation = socket(AF_INET, SOCK_DGRAM, 0)
        XCTAssertGreaterThanOrEqual(reservation, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        XCTAssertEqual(withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(reservation, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }, 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = getsockname(reservation, $0, &length)
            }
        }
        let port = UInt16(bigEndian: address.sin_port)
        close(reservation)
        var sockets: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets), 0)
        defer { close(sockets[1]) }
        let control = AlvrSessionHandshakeResult(clientState: .standby,
            negotiatedSettings: nil, streamReady: false, socket: sockets[0])
        let router = AlvrVideoStreamRouter()
        let old = try AlvrVideoStreamSender(host: "127.0.0.1", remotePort: 9999, localPort: port)
        router.install(old, controlSession: control)
        XCTAssertTrue(router.hasSender)
        DispatchQueue.concurrentPerform(iterations: 8) { _ in router.uninstall(old) }
        XCTAssertFalse(router.hasSender)
        XCTAssertFalse(router.sendAudioPCM16(Data(repeating: 0, count: 4)))
        let replacement = try AlvrVideoStreamSender(host: "127.0.0.1", remotePort: 9999, localPort: port)
        router.install(replacement, controlSession: control)
        router.uninstall(old)
        XCTAssertTrue(router.hasSender)
        router.uninstall(replacement)
        XCTAssertFalse(router.hasSender)
    }
    private static func appendLittleEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var value = value.littleEndian
        withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
    }

    private static func duration(seconds: UInt64, nanoseconds: UInt32) -> Data {
        var data = Data()
        appendLittleEndian(seconds, to: &data)
        appendLittleEndian(nanoseconds, to: &data)
        return data
    }

    private static func uplinkDatagram(streamID: UInt16, payload: Data,
                                       shardCount: UInt32 = 1) -> Data {
        var result = Data(repeating: 0, count: 18)
        result.append(payload)
        func write<T: FixedWidthInteger>(_ value: T, at offset: Int) {
            var value = value.bigEndian
            withUnsafeBytes(of: &value) {
                result.replaceSubrange(offset..<offset + $0.count, with: $0)
            }
        }
        write(UInt32(result.count - 4), at: 0)
        write(streamID, at: 4)
        write(UInt32(7), at: 6)
        write(shardCount, at: 10)
        write(UInt32(0), at: 14)
        return result
    }

    func testDecodesTrackingTimestampAndClientStatistics() throws {
        let tracking = Self.uplinkDatagram(
            streamID: 0,
            payload: Self.duration(seconds: 12, nanoseconds: 345))
        XCTAssertEqual(try AlvrUplinkPacketDecoder.decode(tracking),
                       .tracking(timestampNanoseconds: 12_000_000_345, headPose: nil,
                                 leftController: nil, rightController: nil,
                                 controllerMask: 0))

        var statisticsPayload = Data()
        for value: UInt32 in [1, 14_000_000, 5_000_000, 2_000_000,
                              3_000_000, 6_000_000, 40_000_000] {
            statisticsPayload.append(Self.duration(seconds: 0, nanoseconds: value))
        }
        let statisticsPacket = Self.uplinkDatagram(streamID: 4, payload: statisticsPayload)
        guard case .statistics(let statistics) =
                try AlvrUplinkPacketDecoder.decode(statisticsPacket) else {
            return XCTFail("Expected ALVR client statistics")
        }
        XCTAssertEqual(statistics.targetTimestampNanoseconds, 1)
        XCTAssertEqual(statistics.frameIntervalNanoseconds, 14_000_000)
        XCTAssertEqual(statistics.videoDecodeNanoseconds, 5_000_000)
        XCTAssertEqual(statistics.videoDecoderQueueNanoseconds, 2_000_000)
        XCTAssertEqual(statistics.totalPipelineLatencyNanoseconds, 40_000_000)
    }

    func testDecodesHeadPoseFromFirstTrackingMotion() throws {
        var payload = Self.duration(seconds: 2, nanoseconds: 3)
        Self.appendLittleEndian(UInt64(1), to: &payload) // device motion count
        Self.appendLittleEndian(UInt64(0x5b90_853d_c920_2538), to: &payload) // HEAD id
        for value: Float in [0, 0.258819, 0, 0.965926, 1, 2, 3, 0, 0, 0, 0, 0, 0] {
            Self.appendLittleEndian(value.bitPattern, to: &payload)
        }
        let packet = Self.uplinkDatagram(streamID: 0, payload: payload)
        guard case .tracking(let timestamp, let pose?, _, _, let mask) =
                try AlvrUplinkPacketDecoder.decode(packet) else {
            return XCTFail("Expected tracking pose")
        }
        XCTAssertEqual(timestamp, 2_000_000_003)
        XCTAssertEqual(pose.orientationY, 0.258819, accuracy: 0.000001)
        XCTAssertEqual(pose.orientationW, 0.965926, accuracy: 0.000001)
        XCTAssertEqual(pose.positionX, 1)
        XCTAssertEqual(pose.positionY, 2)
        XCTAssertEqual(pose.positionZ, 3)
        XCTAssertEqual(mask, 0)
    }

    func testDecodesControllerMotionsByDeviceID() throws {
        var payload = Self.duration(seconds: 3, nanoseconds: 4)
        Self.appendLittleEndian(UInt64(2), to: &payload)

        func appendMotion(id: UInt64, position: (Float, Float, Float),
                          velocity: (Float, Float, Float)) {
            Self.appendLittleEndian(id, to: &payload)
            let values: [Float] = [
                0, 0, 0, 1, position.0, position.1, position.2,
                velocity.0, velocity.1, velocity.2, 0.1, 0.2, 0.3,
            ]
            for value in values { Self.appendLittleEndian(value.bitPattern, to: &payload) }
        }

        // Reverse the normal left/right order to prove IDs, not indices, are used.
        appendMotion(id: 0xf6b8_1330_eb3d_bdd8, position: (1, 2, 3),
                     velocity: (4, 5, 6))
        appendMotion(id: 0xe521_d8da_be2d_07a2, position: (-1, -2, -3),
                     velocity: (-4, -5, -6))

        let packet = Self.uplinkDatagram(streamID: 0, payload: payload)
        guard case .tracking(let timestamp, _, let left?, let right?, let mask) =
                try AlvrUplinkPacketDecoder.decode(packet) else {
            return XCTFail("Expected both controller motions")
        }
        XCTAssertEqual(timestamp, 3_000_000_004)
        XCTAssertEqual(left.pose.positionX, -1)
        XCTAssertEqual(left.linearVelocityZ, -6)
        XCTAssertEqual(right.pose.positionZ, 3)
        XCTAssertEqual(right.angularVelocityY, 0.2, accuracy: 0.000001)
        XCTAssertEqual(mask, 3)
    }

    func testDecodesControllerPrefixFromShardedTrackingVector() throws {
        var payload = Self.duration(seconds: 4, nanoseconds: 5)
        Self.appendLittleEndian(UInt64(20), to: &payload) // body motions continue later
        for (id, x) in [
            (UInt64(0x5b90_853d_c920_2538), Float(0)),
            (UInt64(0xe521_d8da_be2d_07a2), Float(-0.2)),
            (UInt64(0xf6b8_1330_eb3d_bdd8), Float(0.2)),
        ] {
            Self.appendLittleEndian(id, to: &payload)
            for value: Float in [0, 0, 0, 1, x, 1.2, -0.4, 0, 0, 0, 0, 0, 0] {
                Self.appendLittleEndian(value.bitPattern, to: &payload)
            }
        }
        let packet = Self.uplinkDatagram(
            streamID: 0, payload: payload, shardCount: 2)
        guard case .tracking(_, let head?, let left?, let right?, let mask) =
                try AlvrUplinkPacketDecoder.decode(packet) else {
            return XCTFail("Expected the complete HMD/controller prefix")
        }
        XCTAssertEqual(head.positionY, 1.2)
        XCTAssertEqual(left.pose.positionX, -0.2)
        XCTAssertEqual(right.pose.positionX, 0.2)
        XCTAssertEqual(mask, 3)
    }

    func testControllerMaskReflectsMissingHandByDeviceID() throws {
        var payload = Self.duration(seconds: 5, nanoseconds: 6)
        Self.appendLittleEndian(UInt64(2), to: &payload)
        for id in [UInt64(0x5b90_853d_c920_2538),
                   UInt64(0xf6b8_1330_eb3d_bdd8)] {
            Self.appendLittleEndian(id, to: &payload)
            for value: Float in [0, 0, 0, 1, 0, 1, -0.4, 0, 0, 0, 0, 0, 0] {
                Self.appendLittleEndian(value.bitPattern, to: &payload)
            }
        }

        guard case .tracking(_, _, nil, let right?, let mask) =
                try AlvrUplinkPacketDecoder.decode(
                    Self.uplinkDatagram(streamID: 0, payload: payload)) else {
            return XCTFail("Expected only the right controller")
        }
        XCTAssertEqual(right.pose.positionY, 1)
        XCTAssertEqual(mask, 2)
    }

    func testSendsPacketizedVideoOverUDP() throws {
        let receiver = socket(AF_INET, SOCK_DGRAM, 0)
        XCTAssertGreaterThanOrEqual(receiver, 0)
        defer { close(receiver) }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindResult = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(receiver, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bindResult, 0)
        var bound = sockaddr_in()
        var boundSize = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = getsockname(receiver, $0, &boundSize)
            }
        }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(receiver, SOL_SOCKET, SO_RCVTIMEO, &timeout,
                   socklen_t(MemoryLayout<timeval>.size))

        let sender = try AlvrVideoStreamSender(
            host: "127.0.0.1", remotePort: UInt16(bigEndian: bound.sin_port), localPort: 0)
        sender.send(annexB: Data([0, 0, 0, 1, 0x65]),
                    timestampNanoseconds: 1, isIDR: true)

        var buffer = [UInt8](repeating: 0, count: 2_048)
        let count = recv(receiver, &buffer, buffer.count, 0)
        XCTAssertGreaterThan(count, 18)
        XCTAssertEqual(Data(buffer[4..<6]), Data([0, 3]))
        XCTAssertEqual(Data(buffer[10..<14]), Data([0, 0, 0, 1]))
    }

    func testSendsAndReceivesLengthFramedStreamPacketsOverTCP() throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listener, 0)
        defer { close(listener) }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindResult = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bindResult, 0)
        XCTAssertEqual(listen(listener, 1), 0)
        var bound = sockaddr_in()
        var boundSize = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = getsockname(listener, $0, &boundSize)
            }
        }

        let sender = try AlvrVideoStreamSender(
            host: "127.0.0.1", remotePort: UInt16(bigEndian: bound.sin_port),
            localPort: 0, transport: .tcp)
        XCTAssertEqual(sender.transport, .tcp)
        let peer = accept(listener, nil, nil)
        XCTAssertGreaterThanOrEqual(peer, 0)
        defer { close(peer) }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(peer, SOL_SOCKET, SO_RCVTIMEO, &timeout,
                   socklen_t(MemoryLayout<timeval>.size))

        let reportReceived = expectation(description: "completed access-unit report")
        sender.onFrameSent = { report in
            XCTAssertEqual(report.timestampNanoseconds, 1)
            XCTAssertEqual(report.accessUnitBytes, 5)
            XCTAssertGreaterThan(report.wireBytes, report.accessUnitBytes)
            XCTAssertEqual(report.shardCount, 1)
            XCTAssertTrue(report.isIDR)
            XCTAssertGreaterThan(report.durationNanoseconds, 0)
            reportReceived.fulfill()
        }
        let stalled = expectation(description: "silent USB forward is replaced")
        stalled.assertForOverFulfill = true
        sender.onError = { error in
            XCTAssertTrue(error.localizedDescription.contains("tracking stalled"))
            stalled.fulfill()
        }
        // Before the first tracking packet, readiness owns the timeout.
        sender.checkTrackingLiveness(at: DispatchTime.now().uptimeNanoseconds
            + AlvrVideoStreamSender.trackingTimeoutNanoseconds)
        sender.start()
        sender.send(annexB: Data([0, 0, 0, 1, 0x65]),
                    timestampNanoseconds: 1, isIDR: true)
        let prefix = try readExactly(4, from: peer)
        let payloadLength = prefix.reduce(0) { ($0 << 8) | Int($1) }
        let payload = try readExactly(payloadLength, from: peer)
        XCTAssertEqual(payload.prefix(2), Data([0, 3]))
        XCTAssertEqual(payload[6..<10], Data([0, 0, 0, 1]))

        let pcm = Data([0x00, 0x80, 0xff, 0x7f])
        XCTAssertTrue(sender.sendAudioPCM16(pcm))
        let audioPrefix = try readExactly(4, from: peer)
        let audioPayloadLength = audioPrefix.reduce(0) { ($0 << 8) | Int($1) }
        let audioPayload = try readExactly(audioPayloadLength, from: peer)
        XCTAssertEqual(audioPayload.prefix(2), Data([0, 2]))
        XCTAssertEqual(audioPayload[2..<6], Data([0, 0, 0, 0]))
        XCTAssertEqual(audioPayload[6..<10], Data([0, 0, 0, 1]))
        XCTAssertEqual(audioPayload[10..<14], Data([0, 0, 0, 0]))
        XCTAssertEqual(audioPayload[14...], pcm)

        let questTimestamp: UInt64 = 12_000_000_345
        let tracking = Self.uplinkDatagram(
            streamID: 0,
            payload: Self.duration(seconds: 12, nanoseconds: 345))
        tracking.withUnsafeBytes {
            XCTAssertEqual(Darwin.send(peer, $0.baseAddress, tracking.count, 0), tracking.count)
        }
        let deadline = Date().addingTimeInterval(1)
        var videoTimestamp: UInt64?
        while videoTimestamp == nil, Date() < deadline {
            videoTimestamp = sender.timestampForVideoFrame()
            usleep(1_000)
        }
        XCTAssertEqual(videoTimestamp, questTimestamp)
        XCTAssertEqual(sender.timestampForVideoFrame(), questTimestamp)
        wait(for: [reportReceived], timeout: 1)

        sender.checkTrackingLiveness(at: DispatchTime.now().uptimeNanoseconds
            + AlvrVideoStreamSender.trackingTimeoutNanoseconds)
        wait(for: [stalled], timeout: 1)
        sender.checkTrackingLiveness(at: DispatchTime.now().uptimeNanoseconds
            + AlvrVideoStreamSender.trackingTimeoutNanoseconds)
        XCTAssertFalse(sender.send(annexB: Data([0, 0, 0, 1, 0x41]),
                                   timestampNanoseconds: 2, isIDR: false))
    }

    func testWiredBufferPolicyCanHoldAnIDRWithoutGrowingUDPQueue() {
        XCTAssertEqual(AlvrVideoStreamSender.udpSendBufferBytes, 64 * 1_024)
        XCTAssertEqual(AlvrVideoStreamSender.tcpSendBufferBytes, 1 * 1_024 * 1_024)
        XCTAssertEqual(AlvrVideoStreamSender.tcpReceiveBufferBytes, 1 * 1_024 * 1_024)
        XCTAssertGreaterThan(AlvrVideoStreamSender.tcpSendBufferBytes,
                             AlvrVideoStreamSender.udpSendBufferBytes)
        XCTAssertEqual(AlvrVideoStreamSender.tcpAccessUnitDeadlineNanoseconds,
                       50_000_000)
    }

    func testWiredAccessUnitTimeoutFailsConnectionInsteadOfReusingPartialStream() throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listener, 0)
        defer { close(listener) }
        var receiveBuffer: Int32 = 4 * 1_024
        setsockopt(listener, SOL_SOCKET, SO_RCVBUF, &receiveBuffer,
                   socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindResult = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bindResult, 0)
        XCTAssertEqual(listen(listener, 1), 0)
        var bound = sockaddr_in()
        var boundSize = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = getsockname(listener, $0, &boundSize)
            }
        }

        let sender = try AlvrVideoStreamSender(
            host: "127.0.0.1", remotePort: UInt16(bigEndian: bound.sin_port),
            localPort: 0, transport: .tcp)
        let peer = accept(listener, nil, nil)
        XCTAssertGreaterThanOrEqual(peer, 0)
        defer { close(peer) }

        let failed = expectation(description: "whole access-unit write timed out")
        sender.onError = { error in
            XCTAssertTrue(error.localizedDescription.contains("access unit"))
            failed.fulfill()
        }
        XCTAssertTrue(sender.send(
            annexB: Data(repeating: 0x55, count: 8 * 1_024 * 1_024),
            timestampNanoseconds: 1, isIDR: true))
        wait(for: [failed], timeout: 2)

        // Once any TCP frame is partial, sending another frame would corrupt
        // the stream. The sender remains failed until the session reconnects.
        XCTAssertFalse(sender.send(
            annexB: Data([0, 0, 0, 1, 0x41]),
            timestampNanoseconds: 2, isIDR: false))
    }

    func testWiredUplinkEOFFailsTransportInsteadOfSpinning() throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listener, 0)
        defer { close(listener) }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindResult = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bindResult, 0)
        XCTAssertEqual(listen(listener, 1), 0)
        var bound = sockaddr_in()
        var boundSize = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = getsockname(listener, $0, &boundSize)
            }
        }

        let sender = try AlvrVideoStreamSender(
            host: "127.0.0.1", remotePort: UInt16(bigEndian: bound.sin_port),
            localPort: 0, transport: .tcp)
        let peer = accept(listener, nil, nil)
        XCTAssertGreaterThanOrEqual(peer, 0)

        let failed = expectation(description: "headset EOF reported once")
        failed.assertForOverFulfill = true
        sender.onError = { error in
            XCTAssertTrue(error.localizedDescription.contains("closed"))
            failed.fulfill()
        }
        sender.start()
        close(peer)
        wait(for: [failed], timeout: 2)

        // The EOF permanently fails the connection; the read source was
        // cancelled rather than left firing on a readable, closed socket.
        XCTAssertFalse(sender.send(
            annexB: Data([0, 0, 0, 1, 0x41]),
            timestampNanoseconds: 1, isIDR: false))
    }

    func testWiredUplinkDoesNotKeepTheBytesItHasRead() throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listener, 0)
        defer { close(listener) }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindResult = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bindResult, 0)
        XCTAssertEqual(listen(listener, 1), 0)
        var bound = sockaddr_in()
        var boundSize = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = getsockname(listener, $0, &boundSize)
            }
        }

        let sender = try AlvrVideoStreamSender(
            host: "127.0.0.1", remotePort: UInt16(bigEndian: bound.sin_port),
            localPort: 0, transport: .tcp)
        let peer = accept(listener, nil, nil)
        XCTAssertGreaterThanOrEqual(peer, 0)
        defer { close(peer) }
        sender.start()

        // 24 MiB of valid packets on a stream the sender ignores, then one
        // tracking packet to tell when it got through them.
        let filler = Self.uplinkDatagram(streamID: 0xffff, payload: Data(count: 256 * 1_024))
        let fillerCount = 96
        let tracking = Self.uplinkDatagram(
            streamID: 0, payload: Self.duration(seconds: 12, nanoseconds: 345))
        let inUseBefore = Self.mallocBytesInUse()
        for packet in Array(repeating: filler, count: fillerCount) + [tracking] {
            var sent = 0
            while sent < packet.count {
                let count = packet.withUnsafeBytes {
                    Darwin.send(peer, $0.baseAddress! + sent, packet.count - sent, 0)
                }
                guard count > 0 else { return XCTFail("send failed: \(errno)") }
                sent += count
            }
        }
        let deadline = Date().addingTimeInterval(10)
        var videoTimestamp: UInt64?
        while videoTimestamp == nil, Date() < deadline {
            videoTimestamp = sender.timestampForVideoFrame()
            usleep(1_000)
        }
        XCTAssertEqual(videoTimestamp, 12_000_000_345)

        // At most one unfinished packet may stay buffered, never the history.
        XCTAssertLessThan(Self.mallocBytesInUse() - inUseBefore, 4 * 1_024 * 1_024,
                          "after receiving \(fillerCount * filler.count) bytes")
    }

    private static func mallocBytesInUse() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return statistics.size_in_use
    }

    func testUplinkIsNotReadUntilStarted() throws {
        let receiver = socket(AF_INET, SOCK_DGRAM, 0)
        XCTAssertGreaterThanOrEqual(receiver, 0)
        defer { close(receiver) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindResult = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(receiver, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bindResult, 0)
        var bound = sockaddr_in()
        var boundSize = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = getsockname(receiver, $0, &boundSize)
            }
        }

        let sender = try AlvrVideoStreamSender(
            host: "127.0.0.1", remotePort: UInt16(bigEndian: bound.sin_port), localPort: 0)
        var senderAddress = sockaddr_in()
        var senderAddressSize = socklen_t(MemoryLayout<sockaddr_in>.size)
        sender.send(annexB: Data([0, 0, 0, 1, 0x65]), timestampNanoseconds: 1, isIDR: true)
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(receiver, SOL_SOCKET, SO_RCVTIMEO, &timeout,
                   socklen_t(MemoryLayout<timeval>.size))
        var buffer = [UInt8](repeating: 0, count: 2_048)
        let received = withUnsafeMutablePointer(to: &senderAddress) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                recvfrom(receiver, &buffer, buffer.count, 0, $0, &senderAddressSize)
            }
        }
        XCTAssertGreaterThan(received, 0)

        let tracking = Self.uplinkDatagram(
            streamID: 0, payload: Self.duration(seconds: 3, nanoseconds: 0))
        func sendTracking() {
            _ = tracking.withUnsafeBytes { bytes in
                withUnsafePointer(to: &senderAddress) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(receiver, bytes.baseAddress, tracking.count, 0,
                               $0, senderAddressSize)
                    }
                }
            }
        }
        sendTracking()
        usleep(100_000)
        XCTAssertNil(sender.timestampForVideoFrame())

        // Handlers are installed; the queued datagram is read on start.
        let stillSending = expectation(description: "frames go out while tracking is fresh")
        let stalled = expectation(description: "a Wi-Fi headset that stops tracking is let go")
        stalled.assertForOverFulfill = true
        let errors = CallCounter()
        sender.onError = { error in
            XCTAssertTrue(error.localizedDescription.contains("Wi-Fi uplink stalled"))
            errors.increment()
            stalled.fulfill()
        }
        sender.onFrameSent = { _ in stillSending.fulfill() }
        XCTAssertNil(sender.uplinkSilenceNanoseconds(at: DispatchTime.now().uptimeNanoseconds))
        sender.start()
        XCTAssertTrue(sender.isTrackingWatchdogArmed)
        let deadline = Date().addingTimeInterval(1)
        var videoTimestamp: UInt64?
        while videoTimestamp == nil, Date() < deadline {
            videoTimestamp = sender.timestampForVideoFrame()
            usleep(1_000)
        }
        XCTAssertEqual(videoTimestamp, 3_000_000_000)
        let silence = sender.uplinkSilenceNanoseconds(at: DispatchTime.now().uptimeNanoseconds)
        XCTAssertNotNil(silence)
        XCTAssertLessThan(silence ?? .max, AlvrVideoStreamSender.trackingTimeoutNanoseconds)
        sender.checkTrackingLiveness(at: DispatchTime.now().uptimeNanoseconds)
        XCTAssertTrue(sender.send(annexB: Data([0, 0, 0, 1, 0x41]),
                                   timestampNanoseconds: 3_000_000_000, isIDR: false))
        wait(for: [stillSending], timeout: 1)

        // Statistics alone keep a Wi-Fi headset: only the whole uplink going
        // quiet ends the stream, not tracking alone.
        usleep(200_000)
        var statisticsPayload = Data()
        for value: UInt32 in [1, 14_000_000, 5_000_000, 2_000_000,
                              3_000_000, 6_000_000, 40_000_000] {
            statisticsPayload.append(Self.duration(seconds: 0, nanoseconds: value))
        }
        let statistics = Self.uplinkDatagram(streamID: 4, payload: statisticsPayload)
        _ = statistics.withUnsafeBytes { bytes in
            withUnsafePointer(to: &senderAddress) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(receiver, bytes.baseAddress, statistics.count, 0, $0, senderAddressSize)
                }
            }
        }
        var statisticsArrival: UInt64?
        let statisticsDeadline = Date().addingTimeInterval(1)
        while statisticsArrival == nil, Date() < statisticsDeadline {
            let now = DispatchTime.now().uptimeNanoseconds
            if let silence = sender.uplinkSilenceNanoseconds(at: now), silence < 100_000_000 {
                statisticsArrival = now - silence
            } else {
                usleep(1_000)
            }
        }
        let arrival = try XCTUnwrap(statisticsArrival)
        sender.checkTrackingLiveness(at: arrival + AlvrVideoStreamSender.trackingTimeoutNanoseconds - 1_000_000)
        XCTAssertEqual(errors.count, 0, "tracking alone went quiet; statistics still arrive")

        // Five seconds without any uplink end the stream, once.
        sender.checkTrackingLiveness(at: DispatchTime.now().uptimeNanoseconds
            + AlvrVideoStreamSender.trackingTimeoutNanoseconds)
        wait(for: [stalled], timeout: 1)
        sender.checkTrackingLiveness(at: DispatchTime.now().uptimeNanoseconds
            + AlvrVideoStreamSender.trackingTimeoutNanoseconds)
        XCTAssertFalse(sender.send(annexB: Data([0, 0, 0, 1, 0x41]),
                                    timestampNanoseconds: 3_000_000_001, isIDR: false))
        XCTAssertEqual(errors.count, 1)
    }

    private final class CallCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        func increment() { lock.lock(); value += 1; lock.unlock() }
    }

    private func readExactly(_ count: Int, from socket: Int32) throws -> Data {
        var result = Data(count: count)
        var offset = 0
        while offset < count {
            let received = result.withUnsafeMutableBytes {
                recv(socket, $0.baseAddress!.advanced(by: offset), count - offset, 0)
            }
            guard received > 0 else { throw BasaltError("Loopback TCP peer closed") }
            offset += received
        }
        return result
    }
}
