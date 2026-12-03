import CoreLocation
import Foundation
import PhoneOnlyCore
import RemoteAPI
import XCTest
@testable import AnyWhere

private final class FakeDevice: OnDeviceOperations, @unchecked Sendable {
    private let lock = NSLock()
    private var writes: [(Double, Double)] = []
    var confirmsClear = true
    var failSet = false
    var transportFailures = 0
    var attempts = 0
    var clearDelay: Duration?
    /// How many times the real location was put back.
    var clears = 0
    var route: TunnelRoute? { .lockdown }
    var count: Int { lock.withLock { writes.count } }
    func onAbandonedCallEnded(_ handler: @escaping @Sendable () -> Void) {}
    func takeRenewedPairing() -> PairingRecord? { nil }
    func set(latitude: Double, longitude: Double, pairing: PairingRecord, routes: [TunnelRoute], developerImage: URL?) async throws {
        attempts += 1
        if transportFailures > 0 {
            transportFailures -= 1
            throw TunnelFailure(step: .reach, code: 1, message: "Connection refused")
        }
        if failSet { throw TunnelFailure(step: .setLocation, message: "Fake disconnected device") }
        lock.withLock { writes.append((latitude, longitude)) }
    }
    func clear() async -> Bool {
        clears += 1
        if let clearDelay { try? await Task.sleep(for: clearDelay) }
        return confirmsClear
    }
}

@MainActor
private final class FakeBackground: BackgroundHolding {
    func start() {}
    func stop() {}
}

private actor ProbeGate {
    private var continuation: CheckedContinuation<DeveloperPorts, Never>?
    private var started = false
    func wait() async -> DeveloperPorts {
        started = true
        return await withCheckedContinuation { continuation = $0 }
    }
    func hasStarted() -> Bool { started }
    func finish() { continuation?.resume(returning: DeveloperPorts(remotePairing: [49152], lockdown: true)); continuation = nil }
}

/// A pretend LocalDevVPN: off until turned on, then answering from the `answersAfter`-th look on.
private final class FakeVPN: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    private var looksSinceOn = 0
    private(set) var looks = 0
    private(set) var turnOns = 0
    var answersAfter = 1
    func turnOn() { lock.withLock { on = true; turnOns += 1 } }
    func probe() -> DeveloperPorts {
        lock.withLock {
            looks += 1
            guard on else { return DeveloperPorts() }
            looksSinceOn += 1
            return looksSinceOn >= answersAfter ? DeveloperPorts(remotePairing: [49152], lockdown: true) : DeveloperPorts()
        }
    }
}

/// Cellular data on or off, as Airplane Mode leaves it: 10.7.0.1 only answers with it off (see `PhoneNetwork`).
private final class FakeRadio: @unchecked Sendable {
    private let lock = NSLock()
    private var cellular = true
    var onCellular: Bool {
        get { lock.withLock { cellular } }
        set { lock.withLock { cellular = newValue } }
    }
    func probe() -> DeveloperPorts {
        onCellular ? DeveloperPorts() : DeveloperPorts(remotePairing: [49152], lockdown: true)
    }
}

/// Apple Maps without the network: each leg a straight road, counted.
@MainActor
private final class FakeMaps {
    var legs = 0
    func leg(_ a: StandaloneRoute.Point, _ b: StandaloneRoute.Point, _ driving: Bool) async throws -> AppleMapsLeg {
        legs += 1
        return AppleMapsLeg(points: [a, b], meters: StandaloneRoute.distance(a, b), expectedSeconds: nil)
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date()
    func now() -> Date { lock.withLock { date } }
    func advance(_ seconds: Double) { lock.withLock { date.addTimeInterval(seconds) } }
}

@MainActor
final class StandaloneControlTests: XCTestCase {
    private func pairing() throws -> PairingFile {
        var dictionary: [String: Any] = [:]
        for key in ["DeviceCertificate", "HostCertificate", "HostPrivateKey", "RootCertificate", "RootPrivateKey"] {
            dictionary[key] = Data("fake-test-key".utf8)
        }
        for key in ["HostID", "SystemBUID", "WiFiMACAddress"] { dictionary[key] = "test" }
        // A Remote Pairing identity too: from iOS 26.4 it is the only way in (no lockdown through
        // LocalDevVPN), and the Simulator these tests run in has a newer iOS than that.
        dictionary["public_key"] = Data(repeating: 1, count: 32)
        dictionary["private_key"] = Data(repeating: 2, count: 32)
        dictionary["identifier"] = "test-host"
        return try PairingFile(data: PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0))
    }

    /// Waits until `condition` holds, checking every 10 ms, for at most `seconds`. A fixed sleep flakes on a slow
    /// CI machine, where a 30 ms heartbeat can take far longer than 30 ms to come round.
    private func waitUntil(seconds: Double = 5, _ condition: () -> Bool) async throws -> Bool {
        let end = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            if ContinuousClock.now >= end { return false }
            try await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    private func phone(_ engine: FakeDevice, probe: (@Sendable () async -> DeveloperPorts)? = nil) throws -> OnDeviceController {
        OnDeviceController(engine: engine, pairing: try pairing(), keepAlive: FakeBackground(),
                           developerPortProbe: probe ?? { DeveloperPorts(remotePairing: [49152], lockdown: true) })
    }

    func testTransientTransportFailureRecovers() async throws {
        let engine = FakeDevice()
        engine.transportFailures = 1
        let phone = OnDeviceController(engine: engine, pairing: try pairing(), keepAlive: FakeBackground(),
                                       developerPortProbe: { DeveloperPorts(remotePairing: [49152], lockdown: true) },
                                       recoveryDelay: .milliseconds(10))
        let started = await phone.set(.init(latitude: 0, longitude: 0), name: "Test")
        XCTAssertTrue(started)
        XCTAssertEqual(engine.attempts, 2)
        XCTAssertNil(phone.lastError)
        await phone.stop()
    }

    func testPersistentTransportFailureHasBoundedRetries() async throws {
        let engine = FakeDevice()
        engine.transportFailures = 10
        let phone = OnDeviceController(engine: engine, pairing: try pairing(), keepAlive: FakeBackground(),
                                       developerPortProbe: { DeveloperPorts(remotePairing: [49152], lockdown: true) },
                                       recoveryDelay: .milliseconds(10))
        let started = await phone.set(.init(latitude: 0, longitude: 0), name: "Test")
        XCTAssertFalse(started)
        XCTAssertEqual(engine.attempts, 3)
        XCTAssertFalse(phone.isSpoofing)
    }

    func testStopDuringRecoveryPreventsRestart() async throws {
        let engine = FakeDevice()
        engine.transportFailures = 1
        let phone = OnDeviceController(engine: engine, pairing: try pairing(), keepAlive: FakeBackground(),
                                       developerPortProbe: { DeveloperPorts(remotePairing: [49152], lockdown: true) },
                                       recoveryDelay: .milliseconds(200))
        let start = Task { await phone.set(.init(latitude: 0, longitude: 0), name: "Test") }
        while phone.lastError == nil { await Task.yield() }
        await phone.stop()
        let started = await start.value
        XCTAssertFalse(started)
        XCTAssertEqual(engine.count, 0)
        XCTAssertEqual(engine.attempts, 1)
    }

    func testStopDuringVPNProbePreventsAnyLocationCommand() async throws {
        let engine = FakeDevice(), gate = ProbeGate()
        let phone = try phone(engine, probe: { await gate.wait() })
        let start = Task { await phone.set(.init(latitude: 0, longitude: 0), name: "Test") }
        while !(await gate.hasStarted()) { await Task.yield() }
        let stopped = await phone.stop()
        XCTAssertTrue(stopped)
        await gate.finish()
        let started = await start.value
        XCTAssertFalse(started)
        XCTAssertEqual(engine.count, 0)
        XCTAssertFalse(phone.isSpoofing)
    }

    func testInvalidCoordinateNeverReachesDevice() async throws {
        let engine = FakeDevice(), phone = try phone(engine)
        let started = await phone.set(.init(latitude: .nan, longitude: 0), name: nil)
        XCTAssertFalse(started)
        XCTAssertEqual(engine.count, 0)
    }

    func testFailedStopDoesNotClaimConfirmation() async throws {
        let engine = FakeDevice(), phone = try phone(engine)
        let started = await phone.set(.init(latitude: 0, longitude: 0), name: "Test")
        XCTAssertTrue(started)
        engine.confirmsClear = false
        let stopped = await phone.stop()
        XCTAssertFalse(stopped)
        XCTAssertTrue(phone.lastError?.contains("didn't confirm Stop") == true)
    }

    func testJoystickWritesLocallyAndStopsOnRelease() async throws {
        let engine = FakeDevice(), phone = try phone(engine)
        let controls = PhoneMotionController(phone: phone)
        let started = await controls.start(at: .init(latitude: 0, longitude: 0), name: "Start", joystick: true)
        XCTAssertTrue(started)
        _ = await controls.steer(heading: 0, speed: 10)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertGreaterThan(engine.count, 1)
        controls.releaseJoystick()
        let count = engine.count
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(engine.count, count)
        _ = await controls.stop()
    }

    /// "Move Here" while holding a place goes straight there: the real location must never show in between.
    func testMovingWhileHoldingNeverPutsTheRealLocationBack() async throws {
        let engine = FakeDevice(), phone = try phone(engine)
        let controls = PhoneMotionController(phone: phone)
        let first = await controls.start(at: .init(latitude: 1, longitude: 1), name: "A")
        XCTAssertTrue(first)
        let moved = await controls.start(at: .init(latitude: 2, longitude: 2), name: "B")
        XCTAssertTrue(moved)
        XCTAssertEqual(engine.clears, 0, "no clear between the two places")
        XCTAssertEqual(phone.current?.latitude ?? 0, 2, accuracy: 1e-9)
        _ = await controls.stop()
        XCTAssertEqual(engine.clears, 1, "Stop still puts the real location back")
    }

    /// Driving a route from a held place plans first and moves to the start; no clear on the way.
    func testDrivingARouteFromAHoldNeverPutsTheRealLocationBack() async throws {
        let engine = FakeDevice(), phone = try phone(engine)
        let controls = PhoneMotionController(phone: phone)
        _ = await controls.start(at: .init(latitude: 0.5, longitude: 0.5), name: "Home")
        let request = RouteRequest(waypoints: [.init(latitude: 0, longitude: 0), .init(latitude: 0, longitude: 0.001)],
                                   followRoads: false, speed: 10, realistic: false)
        let started = await controls.driveRoute(request)
        XCTAssertTrue(started)
        XCTAssertEqual(engine.clears, 0)
        _ = await controls.stop()
    }

    /// "Leave in …" on this iPhone: the route stands at the start and says so.
    func testAWaitBeforeLeavingIsReportedAsStopZero() async throws {
        let engine = FakeDevice(), phone = try phone(engine)
        let controls = PhoneMotionController(phone: phone)
        let request = RouteRequest(waypoints: [.init(latitude: 0, longitude: 0, wait: 60), .init(latitude: 0, longitude: 0.001)],
                                   followRoads: false, speed: 10, realistic: false)
        let started = await controls.driveRoute(request)
        XCTAssertTrue(started)
        try await Task.sleep(for: .milliseconds(600))
        let wait = controls.status?.routeWait
        XCTAssertEqual(wait?.reason, "stop")
        XCTAssertEqual(wait?.stop, 0)
        XCTAssertGreaterThan(wait?.remaining ?? 0, 55)
        XCTAssertEqual(phone.current?.longitude ?? -1, 0, accuracy: 1e-9, "still at the start")
        _ = await controls.stop()
    }

    func testRoutePauseAndStopPreventFurtherWrites() async throws {
        let engine = FakeDevice(), phone = try phone(engine)
        let controls = PhoneMotionController(phone: phone)
        let request = RouteRequest(waypoints: [.init(latitude: 0, longitude: 0), .init(latitude: 0, longitude: 0.001)],
                                   followRoads: false, speed: 10, realistic: false)
        let started = await controls.driveRoute(request)
        XCTAssertTrue(started)
        try await Task.sleep(for: .milliseconds(350))
        let didPause = await controls.setPaused(true)
        XCTAssertTrue(didPause)
        let progress = controls.progress, count = engine.count
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(controls.progress, progress)
        XCTAssertEqual(engine.count, count)
        _ = await controls.setPaused(false)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertGreaterThan(engine.count, count)
        _ = await controls.stop()
        let stoppedCount = engine.count
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(engine.count, stoppedCount)
    }

    func testHeldLocationReconnectsInsteadOfQuittingWhenTheLinkDrops() async throws {
        let engine = FakeDevice()
        let phone = OnDeviceController(engine: engine, pairing: try pairing(), keepAlive: FakeBackground(),
                                       developerPortProbe: { DeveloperPorts(remotePairing: [49152], lockdown: true) },
                                       heartbeatInterval: .milliseconds(30), recoveryDelay: .milliseconds(10))
        var lost = 0
        phone.onConnectionLost = { lost += 1 }
        let started = await phone.set(.init(latitude: 0, longitude: 0), name: "Hold")
        XCTAssertTrue(started)
        engine.failSet = true
        let noticed = try await waitUntil { phone.isReconnecting }
        XCTAssertTrue(noticed, "the heartbeat notices the link is down")
        XCTAssertTrue(phone.isSpoofing, "the session is kept while the link is down")
        // A few more heartbeats while it's still down: still only one notice.
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(lost, 1, "told once per outage")
        engine.failSet = false
        let back = try await waitUntil { !phone.isReconnecting }
        XCTAssertTrue(back, "it reconnects once the link is back")
        XCTAssertTrue(phone.isSpoofing)
        XCTAssertNil(phone.lastError)
        await phone.stop()
    }

    func testOnCellularDataAloneStartSaysSoInsteadOfBlamingLocalDevVPN() async throws {
        let engine = FakeDevice()
        // 10.7.0.1 turns every port away, as it does on cellular data.
        let phone = OnDeviceController(engine: engine, pairing: try pairing(), keepAlive: FakeBackground(),
                                       developerPortProbe: { DeveloperPorts() }, recoveryDelay: .milliseconds(10))
        phone.networkChanged(cellularOnly: true)
        let started = await phone.set(.init(latitude: 0, longitude: 0), name: "Test")
        XCTAssertFalse(started)
        XCTAssertEqual(engine.attempts, 0, "nothing answered, so no connection is tried")
        XCTAssertEqual(phone.lastError, TunnelFailure.cellularExplanation)
        phone.networkChanged(cellularOnly: false)
        let again = await phone.set(.init(latitude: 0, longitude: 0), name: "Test")
        XCTAssertFalse(again)
        XCTAssertEqual(phone.lastError, TunnelFailure.unreachableExplanation)
    }

    func testReconnectingOnCellularDataSaysWhatBringsItBack() async throws {
        let engine = FakeDevice()
        let phone = OnDeviceController(engine: engine, pairing: try pairing(), keepAlive: FakeBackground(),
                                       developerPortProbe: { DeveloperPorts(remotePairing: [49152], lockdown: true) },
                                       heartbeatInterval: .milliseconds(30), recoveryDelay: .milliseconds(10))
        let started = await phone.set(.init(latitude: 0, longitude: 0), name: "Hold")
        XCTAssertTrue(started)
        engine.failSet = true
        let noticed = try await waitUntil { phone.isReconnecting }
        XCTAssertTrue(noticed)
        XCTAssertEqual(phone.lastError, "Connection lost. Reconnecting…")
        phone.networkChanged(cellularOnly: true)
        XCTAssertTrue(phone.lastError?.contains("Airplane Mode") == true, "says what brings it back")
        phone.networkChanged(cellularOnly: false)
        XCTAssertEqual(phone.lastError, "Connection lost. Reconnecting…")
        await phone.stop()
    }

    func testStartTurnsLocalDevVPNOnAndWaitsForItToConnect() async throws {
        let engine = FakeDevice(), vpn = FakeVPN()
        vpn.answersAfter = 3   // connecting takes a few looks
        let phone = OnDeviceController(engine: engine, pairing: try pairing(), keepAlive: FakeBackground(),
                                       developerPortProbe: { vpn.probe() }, recoveryDelay: .milliseconds(10))
        phone.turnOnVPN = { vpn.turnOn(); return true }
        let started = await phone.set(.init(latitude: 0, longitude: 0), name: "Test")
        XCTAssertTrue(started, "Start waits for LocalDevVPN instead of failing")
        XCTAssertEqual(vpn.turnOns, 1)
        XCTAssertEqual(engine.attempts, 1)
        XCTAssertNil(phone.lastError)
        await phone.stop()
    }

    func testStartGivesUpWhenLocalDevVPNNeverConnects() async throws {
        let engine = FakeDevice(), vpn = FakeVPN()
        vpn.answersAfter = .max
        let phone = OnDeviceController(engine: engine, pairing: try pairing(), keepAlive: FakeBackground(),
                                       developerPortProbe: { vpn.probe() }, recoveryDelay: .milliseconds(10))
        phone.turnOnVPN = { vpn.turnOn(); return true }
        let started = await phone.set(.init(latitude: 0, longitude: 0), name: "Test")
        XCTAssertFalse(started)
        XCTAssertEqual(vpn.looks, 1 + OnDeviceController.looksWhileLocalDevVPNStarts, "a few looks, then it stops")
        XCTAssertEqual(engine.attempts, 0)
        XCTAssertEqual(phone.lastError, TunnelFailure.unreachableExplanation)
    }

    func testOnCellularDataAloneStartDoesNotWaitForLocalDevVPN() async throws {
        let engine = FakeDevice(), vpn = FakeVPN()
        vpn.answersAfter = .max   // cellular: nothing answers even with it on
        let phone = OnDeviceController(engine: engine, pairing: try pairing(), keepAlive: FakeBackground(),
                                       developerPortProbe: { vpn.probe() }, recoveryDelay: .milliseconds(10))
        phone.networkChanged(cellularOnly: true)
        phone.turnOnVPN = { vpn.turnOn(); return true }
        let started = await phone.set(.init(latitude: 0, longitude: 0), name: "Test")
        XCTAssertFalse(started)
        XCTAssertEqual(vpn.turnOns, 1, "turned on, so it's connected before Airplane Mode")
        XCTAssertEqual(vpn.looks, 2, "one more look, as before")
        XCTAssertEqual(phone.lastError, TunnelFailure.cellularExplanation)
    }

    func testStopTellsTheAppOnlyWhenALocationWasStopped() async throws {
        let engine = FakeDevice()
        let phone = try phone(engine)
        var stopped = 0
        phone.onStopped = { stopped += 1 }
        await phone.stop()
        XCTAssertEqual(stopped, 0, "nothing was held")
        let started = await phone.set(.init(latitude: 0, longitude: 0), name: "Hold")
        XCTAssertTrue(started)
        await phone.stop()
        XCTAssertEqual(stopped, 1)
        XCTAssertEqual(engine.clears, 1, "after the real location was put back")
        await phone.stop()
        XCTAssertEqual(stopped, 1)
    }

    func testEachLegsTypicalSpeedCoversItsStretchThereAndBack() throws {
        let a = StandaloneRoute.Point(37.0, -122.0)
        let b = StandaloneRoute.Point(37.0, -121.99), c = StandaloneRoute.Point(37.01, -121.99)
        let ab = StandaloneRoute.distance(a, b), bc = StandaloneRoute.distance(b, c)
        let once = PhoneMotionController.legZones([[a, b], [b, c]], cruise: [10, nil], pingPong: false)
        XCTAssertEqual(once.count, 1, "a straight leg has no typical speed")
        XCTAssertEqual(once[0].end, ab, accuracy: 0.01)
        let both = PhoneMotionController.legZones([[a, b], [b, c]], cruise: [10, 20], pingPong: true)
        XCTAssertEqual(both.map(\.speed), [10, 20, 20, 10])
        XCTAssertEqual(both.last?.end ?? 0, 2 * (ab + bc), accuracy: 0.01)
        // The same metres the route counts.
        let route = try StandaloneRoute(legs: [[a, b], [b, c]], waits: [0, 0, 0], speed: 10, repeatMode: "pingPong")
        XCTAssertEqual(route.passMeters, both.last?.end ?? 0, accuracy: 0.5)
    }

    func testReconnectingGivesUpAfterItsWindow() async throws {
        let engine = FakeDevice()
        let phone = OnDeviceController(engine: engine, pairing: try pairing(), keepAlive: FakeBackground(),
                                       developerPortProbe: { DeveloperPorts(remotePairing: [49152], lockdown: true) },
                                       heartbeatInterval: .milliseconds(30), recoveryDelay: .milliseconds(10),
                                       reconnectWindow: .milliseconds(120))
        let started = await phone.set(.init(latitude: 0, longitude: 0), name: "Hold")
        XCTAssertTrue(started)
        engine.failSet = true
        let ended = try await waitUntil { !phone.isSpoofing }
        XCTAssertTrue(ended, "the session ends once the window is over")
        XCTAssertFalse(phone.isSpoofing)
        XCTAssertFalse(phone.isReconnecting)
        XCTAssertTrue(phone.lastErrorDetail?.contains("Fake disconnected device") == true)
    }

    func testStopWhileReconnectingEndsIt() async throws {
        let engine = FakeDevice()
        let phone = OnDeviceController(engine: engine, pairing: try pairing(), keepAlive: FakeBackground(),
                                       developerPortProbe: { DeveloperPorts(remotePairing: [49152], lockdown: true) },
                                       heartbeatInterval: .milliseconds(30), recoveryDelay: .milliseconds(10))
        _ = await phone.set(.init(latitude: 0, longitude: 0), name: "Hold")
        engine.failSet = true
        let noticed = try await waitUntil { phone.isReconnecting }
        XCTAssertTrue(noticed, "the heartbeat notices the link is down")
        await phone.stop()
        XCTAssertFalse(phone.isSpoofing)
        XCTAssertFalse(phone.isReconnecting)
        engine.failSet = false
        let count = engine.count
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(engine.count, count, "nothing is set again after Stop")
    }

    func testPhoneTimerStopsWithoutAnyMacController() async throws {
        let engine = FakeDevice(), phone = try phone(engine), clock = TestClock()
        let controls = PhoneMotionController(phone: phone, now: { clock.now() })
        let started = await controls.start(at: .init(latitude: 0, longitude: 0), name: "Hold")
        XCTAssertTrue(started)
        _ = await controls.setAutoStop(minutes: 1)
        XCTAssertNotNil(controls.deadline)
        clock.advance(61)
        try await Task.sleep(for: .milliseconds(1250))
        XCTAssertFalse(phone.isSpoofing)
        XCTAssertNil(controls.deadline)
    }

    func testInputsDuringSlowStopCannotRestartMotion() async throws {
        let engine = FakeDevice(), phone = try phone(engine)
        let controls = PhoneMotionController(phone: phone)
        let started = await controls.start(at: .init(latitude: 0, longitude: 0), name: "Hold", joystick: true)
        XCTAssertTrue(started)
        engine.clearDelay = .milliseconds(300)
        let stopping = Task { await controls.stop() }
        while phone.phase != .stopping { await Task.yield() }
        let count = engine.count
        let moved = await phone.set(.init(latitude: 1, longitude: 1), name: "Must not run")
        XCTAssertFalse(moved)
        let steeringError = await controls.steer(heading: 0, speed: 10)
        XCTAssertNotNil(steeringError)
        let stopped = await stopping.value
        XCTAssertTrue(stopped)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(engine.count, count)
        XCTAssertFalse(phone.isSpoofing)
    }

    // MARK: Drive Route with no Wi‑Fi

    /// A road route: planning it needs Apple Maps, so the internet.
    private func roadRoute() -> RouteRequest {
        RouteRequest(waypoints: [.init(latitude: 0, longitude: 0), .init(latitude: 0, longitude: 0.001)],
                     followRoads: true, speed: 10, realistic: false)
    }

    /// On cellular data the roads can be planned but iOS refuses the connection; in Airplane Mode it's the other
    /// way round. The drive plans first, waits for Airplane Mode, starts, and keeps going once it's off again.
    func testOnCellularDataAloneDriveRoutePlansThenStartsWhenAirplaneModeGoesOn() async throws {
        let engine = FakeDevice(), radio = FakeRadio(), maps = FakeMaps()
        let phone = try phone(engine, probe: { radio.probe() })
        phone.networkChanged(cellularOnly: true)
        let controls = PhoneMotionController(phone: phone, networkSettle: .milliseconds(10), planLeg: maps.leg)
        let drive = Task { await controls.driveRoute(self.roadRoute()) }
        let waiting = try await waitUntil { controls.waitingFor == .airplaneMode }
        XCTAssertTrue(waiting, "planned, then waits for Airplane Mode")
        XCTAssertEqual(maps.legs, 1, "the roads were planned on cellular data")
        XCTAssertEqual(engine.attempts, 0, "no connection is tried while iOS would refuse it")
        XCTAssertNil(phone.lastError, "waiting isn't a failure")
        // Airplane Mode on: cellular data goes and LocalDevVPN answers.
        radio.onCellular = false
        phone.networkChanged(cellularOnly: false, online: false)
        let started = await drive.value
        XCTAssertTrue(started)
        XCTAssertNil(controls.waitingFor)
        XCTAssertEqual(controls.activity, "route")
        // Airplane Mode off again: the drive goes on over the connection it has.
        radio.onCellular = true
        phone.networkChanged(cellularOnly: true)
        let writes = engine.count
        let moving = try await waitUntil { engine.count > writes }
        XCTAssertTrue(moving, "still driving after Airplane Mode is off")
        _ = await controls.stop()
    }

    /// Started in Airplane Mode: it connects at the first stop, then plans once Airplane Mode is off.
    func testInAirplaneModeDriveRouteConnectsFirstThenPlansWhenTheInternetIsBack() async throws {
        let engine = FakeDevice(), radio = FakeRadio(), maps = FakeMaps()
        radio.onCellular = false
        let phone = try phone(engine, probe: { radio.probe() })
        phone.networkChanged(cellularOnly: false, online: false)
        let controls = PhoneMotionController(phone: phone, networkSettle: .milliseconds(10), planLeg: maps.leg)
        let drive = Task { await controls.driveRoute(self.roadRoute()) }
        let waiting = try await waitUntil { controls.waitingFor == .internet }
        XCTAssertTrue(waiting, "connected, then waits for the internet")
        XCTAssertTrue(phone.isSpoofing, "the connection is open, holding the first stop")
        XCTAssertEqual(phone.current?.longitude ?? -1, 0, accuracy: 1e-9)
        XCTAssertEqual(maps.legs, 0, "nothing is planned without the internet")
        // Airplane Mode off: cellular data is back.
        radio.onCellular = true
        phone.networkChanged(cellularOnly: true)
        let started = await drive.value
        XCTAssertTrue(started)
        XCTAssertEqual(maps.legs, 1)
        XCTAssertEqual(controls.activity, "route")
        XCTAssertEqual(engine.clears, 0, "the real location never came back in between")
        _ = await controls.stop()
    }

    func testStopWhileWaitingForAirplaneModeConnectsNothingLater() async throws {
        let engine = FakeDevice(), radio = FakeRadio(), maps = FakeMaps()
        let phone = try phone(engine, probe: { radio.probe() })
        phone.networkChanged(cellularOnly: true)
        let controls = PhoneMotionController(phone: phone, networkSettle: .milliseconds(10), planLeg: maps.leg)
        let drive = Task { await controls.driveRoute(self.roadRoute()) }
        let waiting = try await waitUntil { controls.waitingFor == .airplaneMode }
        XCTAssertTrue(waiting)
        _ = await controls.stop()
        let started = await drive.value
        XCTAssertFalse(started)
        XCTAssertNil(controls.waitingFor)
        XCTAssertFalse(controls.planning)
        radio.onCellular = false
        phone.networkChanged(cellularOnly: false, online: false)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(engine.attempts, 0, "a stopped drive doesn't start when Airplane Mode goes on")
        XCTAssertFalse(phone.isSpoofing)
    }

    func testWaitingForAirplaneModeEndsAfterItsLimit() async throws {
        let engine = FakeDevice(), radio = FakeRadio(), maps = FakeMaps()
        let phone = try phone(engine, probe: { radio.probe() })
        phone.networkChanged(cellularOnly: true)
        let controls = PhoneMotionController(phone: phone, networkWaitLimit: .milliseconds(60),
                                             networkSettle: .milliseconds(10), planLeg: maps.leg)
        let started = await controls.driveRoute(roadRoute())
        XCTAssertFalse(started)
        XCTAssertEqual(controls.lastError, CellularDrive.gaveUpOnAirplaneMode)
        XCTAssertNil(controls.waitingFor)
        XCTAssertFalse(controls.planning)
        XCTAssertEqual(engine.attempts, 0)
    }
}
