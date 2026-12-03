import Foundation
import MapKit
import Observation
import PhoneOnlyCore
import RemoteAPI

/// All GPS commands go to OnDeviceController, never to ConnectionManager or a remote computer.
@MainActor
@Observable
final class PhoneMotionController: ControlTarget {
    let phone: OnDeviceController
    var executionName: String { "iPhone" }
    var drivesAtSpeedLimits: Bool { true }
    private(set) var activity = "hold"
    private(set) var progress = 0.0
    private(set) var paused = false
    private(set) var speed = 0.0
    private(set) var deadline: Date?
    private(set) var lastError: String?
    private(set) var planning = false
    /// While a route stands at one of its stops: which, and for how long (shown as "Leaving in 29:41").
    private(set) var routeWait: RouteWait?
    /// The exact place being held. With the GPS wobble on, `phone.current` wanders a few metres around it.
    private(set) var anchor: CLLocationCoordinate2D?
    private var heading = 0.0
    private var input = JoystickInput.idle
    private var inputAt = Date.distantPast
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var directions: MKDirections?
    @ObservationIgnored private let now: @Sendable () -> Date

    /// What a drive is waiting for on an iPhone with no Wi‑Fi (see `CellularDrive`): Apple Maps plans the roads
    /// over the internet, and the developer connection only opens with cellular data off.
    enum NetworkWait: Equatable {
        /// Planned on cellular data; the connection opens once Airplane Mode is on.
        case airplaneMode
        /// Connected in Airplane Mode; the roads are planned once the internet is back.
        case internet
    }
    /// Nil unless a drive is waiting for the network to change.
    private(set) var waitingFor: NetworkWait?

    /// One leg of road between two stops. Apple Maps unless a test gives its own.
    typealias LegPlanner = @MainActor (StandaloneRoute.Point, StandaloneRoute.Point, Bool) async throws -> AppleMapsLeg
    @ObservationIgnored private let planLeg: LegPlanner?
    /// How long a drive waits for Airplane Mode to go on or off before it gives up.
    @ObservationIgnored private let networkWaitLimit: Duration
    /// A moment for LocalDevVPN once Airplane Mode is on, before connecting.
    @ObservationIgnored private let networkSettle: Duration

    init(phone: OnDeviceController, now: @escaping @Sendable () -> Date = { Date() },
         networkWaitLimit: Duration = .seconds(10 * 60), networkSettle: Duration = .milliseconds(1500),
         planLeg: LegPlanner? = nil) {
        self.phone = phone
        self.now = now
        self.networkWaitLimit = networkWaitLimit
        self.networkSettle = networkSettle
        self.planLeg = planLeg
    }

    var isSpoofing: Bool { phone.isSpoofing }
    var isWorking: Bool { planning || phone.isWorking }
    var status: RemoteStatus? {
        RemoteStatus(connected: phone.isSetUp, spoofing: phone.isSpoofing,
                     latitude: phone.current?.latitude, longitude: phone.current?.longitude,
                     placeName: phone.currentName,
                     phase: phone.phase == .stopping ? .stopping : (isWorking ? .starting : (isSpoofing ? .active : .idle)),
                     serverName: "This iPhone", activity: planning ? "planning" : activity,
                     speed: speed, heading: heading, routeProgress: activity == "route" ? progress : nil,
                     routePaused: paused, autoStopAt: deadline?.timeIntervalSince1970,
                     routeWait: activity == "route" ? routeWait : nil)
    }

    @discardableResult
    func start(at coordinate: CLLocationCoordinate2D, name: String?, joystick: Bool = false) async -> Bool {
        guard !isWorking else { return false }
        cancelMotion()
        let token = generation
        // Move straight to the new place. Stopping first would put the real location back on the iPhone
        // until the new one is set: seconds, or longer if the connection has to be made again.
        guard await settle(), token == generation else { return false }
        guard await phone.set(coordinate, name: name), token == generation else { return false }
        activity = joystick ? "joystick" : "hold"
        anchor = joystick ? nil : coordinate
        lastError = nil
        if joystick {
            runJoystick(token: token)
        } else {
            holdNaturally(at: StandaloneRoute.Point(coordinate.latitude, coordinate.longitude), token: token)
        }
        return true
    }

    func steer(heading: Double, speed: Double) async -> String? {
        guard !isWorking else { return "Wait for this iPhone to finish starting or stopping." }
        guard phone.isSpoofing else { return "Start the location on this iPhone first." }
        guard heading.isFinite, speed.isFinite, (0...JoystickInput.maxSpeed).contains(speed) else {
            return "That direction or speed isn't valid."
        }
        if activity != "joystick" {
            cancelMotion()
            activity = "joystick"
            runJoystick(token: generation)
        }
        input = JoystickInput(heading: JoystickInput.wrap(heading), speed: speed)
        inputAt = Date()
        self.heading = input.heading
        return nil
    }

    /// Release the thumb immediately when the app becomes inactive. Held locations and routes
    /// retain their background session; joystick motion never continues after the UI disappears.
    func releaseJoystick() { input = .idle; speed = 0 }

    private func runJoystick(token: Int) {
        runner = Task { [weak self] in
            var previous = ContinuousClock.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self, token == self.generation, self.phone.isSpoofing else { return }
                let now = ContinuousClock.now
                let dt = min(0.5, max(0, previous.duration(to: now).seconds))
                previous = now
                // While the connection is coming back, the heartbeat does the reconnecting.
                guard !self.phone.isUpdatingLocation, !self.phone.isReconnecting else { continue }
                let speed = Date().timeIntervalSince(self.inputAt) <= RemoteAPI.joystickTimeout ? self.input.speed : 0
                self.speed = speed
                guard speed > 0, let current = self.phone.current else { continue }
                let moved = PhoneGeo.moved(latitude: current.latitude, longitude: current.longitude,
                                           meters: speed * dt, bearing: self.input.heading)
                guard await self.phone.set(CLLocationCoordinate2D(latitude: moved.latitude, longitude: moved.longitude),
                                          name: "Joystick"), token == self.generation else {
                    if token == self.generation, self.phone.isReconnecting { self.speed = 0; continue }
                    if token == self.generation { self.lastError = self.phone.lastError; self.speed = 0 }
                    return
                }
            }
        }
    }

    @discardableResult
    /// With `followSpeedLimits` (driving like a person on roads), it looks up each road's limit while it
    /// plans and drives at about that; where none is found it uses the request's speed.
    ///
    /// With no Wi‑Fi, planning (the internet) and connecting (no cellular data) can't happen at once, so each
    /// waits for its network (`waitingFor`): on cellular data it plans, then starts once Airplane Mode is on; in
    /// Airplane Mode it connects at the first stop, then plans once Airplane Mode is off. A connection opened
    /// in Airplane Mode keeps going after it, so the drive does too.
    func driveRoute(_ request: RouteRequest, followSpeedLimits: Bool = false) async -> Bool {
        guard !isWorking, request.isValid, request.waypoints.count <= SavedRoute.maxStops else { return false }
        cancelMotion()
        let token = generation
        planning = true
        defer { if token == generation { planning = false; waitingFor = nil } }
        // Plan first, while the place being held stays held; then move to the route's start. (Stopping first
        // would show the real location for as long as the road directions take.)
        do {
            var waypoints = request.waypoints
            if request.loopMode == "loop", let first = waypoints.first, let last = waypoints.last,
               first.latitude != last.latitude || first.longitude != last.longitude {
                waypoints.append(.init(latitude: first.latitude, longitude: first.longitude))
            }
            let points = waypoints.map { StandaloneRoute.Point($0.latitude, $0.longitude) }
            let needsInternet = request.followRoads
                && zip(points, points.dropFirst()).contains { StandaloneRoute.distance($0, $1) > 0.01 }
            var planned: PlannedRoute?
            while planned == nil {
                if needsInternet, !phone.online {
                    // Airplane Mode: no internet to plan with, but the developer connection opens. Open it now,
                    // at the first stop, and plan once Airplane Mode is off.
                    if !phone.isSpoofing {
                        guard await settle(), token == generation else { return false }
                        guard await phone.set(.init(latitude: points[0].latitude, longitude: points[0].longitude),
                                              name: request.name), token == generation else { return false }
                    }
                    guard await wait(for: .internet, token: token, until: { phone.online }) else { return false }
                }
                do {
                    planned = try await plan(waypoints, request: request, followSpeedLimits: followSpeedLimits,
                                             token: token)
                } catch is Superseded {
                    return false
                } catch where needsInternet && !phone.online {
                    // Airplane Mode went on while it planned: connect, wait for the internet, and plan again.
                    continue
                }
            }
            guard let planned else { return false }
            if !phone.isSpoofing, phone.onCellularOnly {
                // On cellular data alone iOS turns the connection away. The roads are planned: wait for
                // Airplane Mode, and give LocalDevVPN a moment as the radios change. It has to be connected
                // before Airplane Mode goes on, so it is turned on now if AnyWhere hasn't already.
                _ = phone.turnOnVPN?()
                guard await wait(for: .airplaneMode, token: token, until: { !phone.onCellularOnly }) else { return false }
                do { try await Task.sleep(for: networkSettle) } catch { return false }
                guard token == generation else { return false }
            }
            let first = planned.route.start
            guard await settle(), token == generation else { return false }
            guard await phone.set(.init(latitude: first.latitude, longitude: first.longitude), name: request.name),
                  token == generation else { return false }
            activity = "route"; progress = 0; paused = false; lastError = nil; anchor = nil
            runRoute(planned.route, natural: request.realistic, driving: request.travelMode == "driving",
                     limits: planned.limits, token: token)
            return true
        } catch {
            if token == generation { lastError = "Couldn't plan this route on the iPhone: \(error.localizedDescription)" }
            return false
        }
    }

    /// A newer action (or Stop) took over while a drive planned.
    private struct Superseded: Error {}

    /// A route with its roads, and the speed limits along them (empty unless asked for).
    private struct PlannedRoute {
        var route: StandaloneRoute
        var limits: [SpeedZone]
    }

    /// The roads between the stops (Apple Maps, so the internet, when following roads) and their limits.
    private func plan(_ waypoints: [RouteRequest.Waypoint], request: RouteRequest, followSpeedLimits: Bool,
                      token: Int) async throws -> PlannedRoute {
        let driving = request.travelMode == "driving"
        var legs: [[StandaloneRoute.Point]] = []
        /// Apple Maps' typical cruise for each leg (nil for a straight leg).
        var legCruise: [Double?] = []
        for index in 1..<waypoints.count {
            guard token == generation else { throw Superseded() }
            let a = StandaloneRoute.Point(waypoints[index - 1].latitude, waypoints[index - 1].longitude)
            let b = StandaloneRoute.Point(waypoints[index].latitude, waypoints[index].longitude)
            if request.followRoads, StandaloneRoute.distance(a, b) > 0.01 {
                let leg = try await roadLeg(from: a, to: b, driving: driving)
                guard token == generation else { throw Superseded() }
                legs.append(leg.points)
                legCruise.append(leg.expectedSeconds.flatMap { SpeedZone.cruise(meters: leg.meters, expectedSeconds: $0) })
            } else {
                legs.append([a, b])
                legCruise.append(nil)
            }
        }
        let route = try StandaloneRoute(legs: legs, waits: waypoints.map { $0.wait ?? 0 },
                                        speed: request.speed, repeatMode: request.loopMode)
        guard token == generation else { throw Superseded() }
        var limits: [SpeedZone] = []
        if followSpeedLimits, driving, request.realistic, request.followRoads {
            let roads = await Self.speedLimits.zones(along: route.passPath.map { GeoPoint($0.latitude, $0.longitude) })
            guard token == generation else { throw Superseded() }
            // Where OpenStreetMap has no limit (or its servers are busy): Apple Maps' typical speed for the leg.
            limits = SpeedZone.merged(primary: roads, fallback: Self.legZones(legs, cruise: legCruise,
                                                                                pingPong: request.loopMode == "pingPong"))
        }
        return PlannedRoute(route: route, limits: limits)
    }

    /// Wait for the network to change (`ready`), as long as this drive is still the current one and for at most
    /// `networkWaitLimit`. Polled: the network watcher updates `phone` on the main actor.
    private func wait(for what: NetworkWait, token: Int, until ready: () -> Bool) async -> Bool {
        waitingFor = what
        defer { if token == generation { waitingFor = nil } }
        let end = ContinuousClock.now + networkWaitLimit
        while !ready() {
            guard ContinuousClock.now < end else {
                lastError = what == .airplaneMode ? CellularDrive.gaveUpOnAirplaneMode : CellularDrive.gaveUpOnInternet
                return false
            }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return false }
            guard token == generation else { return false }
        }
        return true
    }

    /// Road speed limits from OpenStreetMap's public Overpass servers: only the route's own path is sent.
    private static let speedLimits = RoadSpeedLimits(
        userAgent: "AnyWhere-iPhone (+https://github.com/renyifan2009-hash/iOS-GPS-Spoofer-V1.2.3)", timeBudget: 10)

    /// Each leg's cruise as a stretch of one pass (metres the way `StandaloneRoute` counts them), there and
    /// back for a ping-pong route.
    static func legZones(_ legs: [[StandaloneRoute.Point]], cruise: [Double?], pingPong: Bool) -> [SpeedZone] {
        var zones: [SpeedZone] = []
        var at = 0.0
        func add(_ points: [StandaloneRoute.Point], _ speed: Double?) {
            let length = zip(points, points.dropFirst()).reduce(0) { $0 + StandaloneRoute.distance($1.0, $1.1) }
            if let speed, length > 0 { zones.append(SpeedZone(start: at, end: at + length, speed: speed)) }
            at += length
        }
        for (leg, speed) in zip(legs, cruise) { add(leg, speed) }
        if pingPong { for (leg, speed) in zip(legs, cruise).reversed() { add(leg.reversed(), speed) } }
        return zones
    }

    /// A road leg from Apple Maps: its points, its length and how long Apple expects it to take.
    private func roadLeg(from a: StandaloneRoute.Point, to b: StandaloneRoute.Point, driving: Bool) async throws
        -> AppleMapsLeg {
        if let planLeg { return try await planLeg(a, b, driving) }
        let directions = AppleMapsLeg.directions(from: a, to: b, driving: driving)
        self.directions = directions
        defer { self.directions = nil }
        return try await AppleMapsLeg.calculate(directions, from: a, to: b)
    }

    /// Play the route. With `natural` on (Drive like a real person) the car eases off and on, slows for
    /// corners, stops at some lights and signs, and the GPS wobbles a few metres like a real phone's;
    /// off, it keeps to the selected speed on a clean line.
    private func runRoute(_ route: StandaloneRoute, natural: Bool, driving: Bool, limits: [SpeedZone], token: Int) {
        runner = Task { [weak self] in
            var drive = NaturalDrive(route: route, driving: driving, speedLimits: natural ? limits : [])
            var wobble = GPSWobble(size: natural ? (driving ? 3.5 : 3) : 0)
            var elapsed = 0.0
            var previous = ContinuousClock.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self, token == self.generation, self.phone.isSpoofing else { return }
                let now = ContinuousClock.now
                let dt = min(0.5, max(0, previous.duration(to: now).seconds))
                previous = now
                // Paused, or the connection is coming back (the heartbeat reconnects): time stands still.
                guard !self.paused, !self.phone.isUpdatingLocation, !self.phone.isReconnecting else {
                    self.speed = 0
                    continue
                }
                // Worked out on a copy, and kept only once the iPhone has the point: a move that fails
                // while the connection comes back mustn't skip the car ahead.
                var trial = drive
                let step = natural ? trial.advance(dt: dt)
                    : NaturalDrive.Step(elapsed: elapsed + dt, speed: route.speed, reason: nil, remaining: nil)
                let sample = route.sample(at: step.elapsed)
                let shown = wobble.apply(latitude: sample.point.latitude, longitude: sample.point.longitude, dt: dt)
                guard await self.phone.set(.init(latitude: shown.latitude, longitude: shown.longitude),
                                          name: self.phone.currentName), token == self.generation else {
                    if token == self.generation, self.phone.isReconnecting { self.speed = 0; continue }
                    if token == self.generation { self.lastError = self.phone.lastError; self.speed = 0 }
                    return
                }
                drive = trial
                elapsed = step.elapsed; self.progress = sample.progress
                self.speed = sample.moving && step.reason == nil ? step.speed : 0
                let wait: RouteWait?
                if let stop = route.waiting(at: step.elapsed) {
                    wait = RouteWait(reason: "stop", stop: stop.stop, remaining: stop.remaining)
                } else if let reason = step.reason {
                    wait = RouteWait(reason: reason, remaining: step.remaining)
                } else {
                    wait = nil
                }
                if wait != self.routeWait { self.routeWait = wait }
                if sample.finished {
                    self.activity = "hold"; self.speed = 0; self.routeWait = nil
                    self.anchor = CLLocationCoordinate2D(latitude: sample.point.latitude, longitude: sample.point.longitude)
                    if natural { self.holdNaturally(at: sample.point, token: token) }
                    return
                }
            }
        }
    }

    /// GPS wobble while a place is held, so it doesn't sit on one exact point like a pin: a phone
    /// standing still still wanders a few metres. Off in Settings, the point stays exact.
    private func holdNaturally(at point: StandaloneRoute.Point, token: Int) {
        guard NaturalSettings.holdWobble else { return }
        runner = Task { [weak self] in
            var wobble = GPSWobble(size: 2.2)
            var previous = ContinuousClock.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, token == self.generation, self.phone.isSpoofing, self.activity == "hold" else { return }
                let now = ContinuousClock.now
                let dt = previous.duration(to: now).seconds
                previous = now
                guard !self.phone.isUpdatingLocation, !self.phone.isReconnecting else { continue }
                let shown = wobble.apply(latitude: point.latitude, longitude: point.longitude, dt: dt)
                _ = await self.phone.set(.init(latitude: shown.latitude, longitude: shown.longitude),
                                         name: self.phone.currentName)
            }
        }
    }

    @discardableResult
    func setPaused(_ paused: Bool) async -> Bool {
        guard activity == "route", phone.isSpoofing else { return false }
        self.paused = paused
        if paused { speed = 0 }
        return true
    }

    @discardableResult
    func setAutoStop(minutes: Int) async -> Bool {
        timer?.cancel(); timer = nil
        deadline = Killswitch.deadline(from: now(), minutes: minutes)
        guard let deadline else { return true }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.deadline == deadline else { return }
                if !self.phone.isSpoofing, !self.phone.isWorking, !self.planning {
                    self.deadline = nil
                    return
                }
                if self.now() >= deadline { _ = await self.stop(); return }
            }
        }
        return true
    }

    @discardableResult
    func stop() async -> Bool {
        cancelMotion()
        timer?.cancel(); timer = nil; deadline = nil
        planning = false; activity = "hold"; anchor = nil
        return await phone.stop()
    }

    private func cancelMotion() {
        generation += 1
        runner?.cancel(); runner = nil
        directions?.cancel(); directions = nil
        input = .idle; inputAt = .distantPast; speed = 0; paused = false; routeWait = nil; waitingFor = nil
    }

    /// A joystick or route step may still be sending its last point, and a new place can't be set while one is
    /// in flight. Wait for it (up to five seconds) instead of stopping the location.
    private func settle() async -> Bool {
        for _ in 0..<50 where phone.isUpdatingLocation {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
        }
        return !phone.isUpdatingLocation
    }
}

/// Choices for how natural the simulated GPS looks, from Settings.
enum NaturalSettings {
    static let holdWobbleKey = "natural.holdWobble"

    /// A held place wanders a few metres like a real phone's GPS. On unless turned off.
    static var holdWobble: Bool {
        UserDefaults.standard.object(forKey: holdWobbleKey) as? Bool ?? true
    }
}

private extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
