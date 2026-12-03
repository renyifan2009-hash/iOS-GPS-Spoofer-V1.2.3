import CoreLocation
import MapKit
import Observation
import PhoneOnlyCore
import RemoteAPI
import SwiftUI
import UIKit

/// A place you can send the iPhone to.
struct Place: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var subtitle: String?
    var latitude: Double
    var longitude: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var request: LocationRequest {
        LocationRequest(latitude: latitude, longitude: longitude, name: name)
    }

    var coordinateText: String {
        String(format: "%.5f, %.5f", latitude, longitude)
    }

    func isSameSpot(as other: Place) -> Bool {
        abs(latitude - other.latitude) < 1e-5 && abs(longitude - other.longitude) < 1e-5
    }
}

/// What's selected on the map, plus favorites and recents.
@MainActor
@Observable
final class LocationController {
    var selection: Place?
    var camera: MapCameraPosition = .automatic
    /// Show the blue dot: where iOS itself thinks the iPhone is (the real
    /// location, or the simulated one while a location is held). On until the
    /// person turns it off with the map's location button.
    private(set) var showsReportedLocation: Bool
    private(set) var favorites: [Place] = []
    private(set) var recents: [Place] = []

    @ObservationIgnored private let geocoder = CLGeocoder()
    @ObservationIgnored private let watch = MyLocationWatch()
    /// Where iOS last said the iPhone is, kept current while the blue dot is showing.
    private(set) var myLocation: CLLocationCoordinate2D?
    /// The camera last put on the iPhone's location, and that location: while the map is still there
    /// and the iPhone hasn't moved away, the location button is filled and a tap on it hides the dot.
    private var cameraOnMe: MapCameraPosition?
    private var centeredOn: CLLocationCoordinate2D?
    /// How much of the map, from the bottom, the panel covers (0…1). The iPhone's location is shown in
    /// the middle of the part above it. ContentView keeps this current.
    @ObservationIgnored var coveredBelow: Double = 0.46
    /// How far out the map is when it goes to the iPhone's location: a few streets around it.
    static let myLocationDistance: CLLocationDistance = 3000
    @ObservationIgnored private var geocodeTask: Task<Void, Never>?

    private static let favoritesKey = "favorites"
    private static let recentsKey = "recents"
    static let showsLocationKey = "showsMyLocation"

    init() {
        favorites = Self.load(Self.favoritesKey)
        recents = Self.load(Self.recentsKey)
        showsReportedLocation = UserDefaults.standard.object(forKey: Self.showsLocationKey) as? Bool ?? true
        watch.onChange = { [weak self] coordinate in self?.myLocation = coordinate }
    }

    // MARK: - Selection

    /// A tap on the map: drop a pin, then name it from the address.
    func drop(at coordinate: CLLocationCoordinate2D) {
        let place = Place(name: "Dropped Pin", subtitle: nil, latitude: coordinate.latitude, longitude: coordinate.longitude)
        selection = place
        name(place)
    }

    /// A search result, favorite or recent.
    func select(_ place: Place, moveCamera: Bool = true) {
        selection = place
        if moveCamera { focus(on: place.coordinate) }
    }

    func focus(on coordinate: CLLocationCoordinate2D, meters: CLLocationDistance = 1200) {
        camera = .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: meters, longitudinalMeters: meters))
    }

    private func name(_ place: Place) {
        geocodeTask?.cancel()
        let location = CLLocation(latitude: place.latitude, longitude: place.longitude)
        let geocoder = self.geocoder
        geocodeTask = Task { [weak self] in
            let found = await Self.reverseGeocode(location, with: geocoder)
            guard let self, !Task.isCancelled, let found, self.selection?.id == place.id else { return }
            withAnimation(Brand.snappy) {
                self.selection?.name = found.name
                self.selection?.subtitle = found.subtitle
            }
        }
    }

    private static func reverseGeocode(_ location: CLLocation, with geocoder: CLGeocoder) async -> (name: String, subtitle: String)? {
        geocoder.cancelGeocode()
        return await withCheckedContinuation { (continuation: CheckedContinuation<(name: String, subtitle: String)?, Never>) in
            geocoder.reverseGeocodeLocation(location) { placemarks, _ in
                guard let mark = placemarks?.first else {
                    continuation.resume(returning: nil)
                    return
                }
                let name = mark.name ?? mark.thoroughfare ?? mark.locality ?? "Dropped Pin"
                let parts = [mark.locality, mark.administrativeArea, mark.country].compactMap { $0 }
                    .filter { $0 != name }
                continuation.resume(returning: (name, parts.joined(separator: ", ")))
            }
        }
    }

    // MARK: - Favorites & recents

    func isFavorite(_ place: Place) -> Bool {
        favorites.contains { $0.isSameSpot(as: place) }
    }

    func toggleFavorite(_ place: Place) {
        if let index = favorites.firstIndex(where: { $0.isSameSpot(as: place) }) {
            favorites.remove(at: index)
        } else {
            favorites.insert(place, at: 0)
        }
        Self.save(favorites, Self.favoritesKey)
    }

    func removeFavorites(at offsets: IndexSet) {
        favorites.remove(atOffsets: offsets)
        Self.save(favorites, Self.favoritesKey)
    }

    func recordRecent(_ place: Place) {
        recents.removeAll { $0.isSameSpot(as: place) }
        recents.insert(place, at: 0)
        if recents.count > 20 { recents.removeLast(recents.count - 20) }
        Self.save(recents, Self.recentsKey)
    }

    func clearRecents() {
        recents.removeAll()
        Self.save(recents, Self.recentsKey)
    }

    // MARK: - Reported location

    /// Open the map where the iPhone is, as Maps and Find My do. Asks for location access the first
    /// time; the map moves there once iOS has a location, unless a place was picked or the map was
    /// moved in the meantime. Not when the person turned the blue dot off.
    func startAtMyLocation() {
        guard Self.startsAtMyLocation(dotShown: showsReportedLocation, hasSelection: selection != nil,
                                      authorization: watch.authorization) else { return }
        goToMyLocation(asked: false)
    }

    static func startsAtMyLocation(dotShown: Bool, hasSelection: Bool, authorization: CLAuthorizationStatus) -> Bool {
        guard dotShown, !hasSelection else { return false }
        return authorization != .denied && authorization != .restricted
    }

    /// The map is on the iPhone's location (and the blue dot is showing).
    var isFollowingMyLocation: Bool { showsReportedLocation && isOnMyLocation }

    private var isOnMyLocation: Bool {
        guard let cameraOnMe, camera == cameraOnMe, let centeredOn else { return false }
        return Self.stillOn(centeredOn, now: myLocation)
    }

    /// The map put on `centeredOn` still shows the iPhone where it is `now` (unknown counts as yes).
    static func stillOn(_ centeredOn: CLLocationCoordinate2D, now: CLLocationCoordinate2D?) -> Bool {
        guard let now else { return true }
        let from = CLLocation(latitude: centeredOn.latitude, longitude: centeredOn.longitude)
        return from.distance(from: CLLocation(latitude: now.latitude, longitude: now.longitude)) < 100
    }

    /// The location button at the top right: show the blue dot and go to it, as in Maps; when the map
    /// is already there, hide the dot. With location access turned off, open AnyWhere's page in Settings.
    func tapMyLocation() {
        switch MyLocationTap.decide(dotShown: showsReportedLocation, following: isOnMyLocation,
                                    authorization: watch.authorization) {
        case .openSettings:
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        case .showAndCenter:
            setShowsReportedLocation(true)
            goToMyLocation(asked: true)
        case .center:
            goToMyLocation(asked: true)
        case .hide:
            setShowsReportedLocation(false)
            watch.stop()   // and forget a request still waiting for a location
        }
    }

    /// Move the map to the iPhone's location once iOS gives it. When the person `asked` (the location
    /// button) it always goes. When it's the map opening, it doesn't if they picked a place or moved
    /// the map while waiting.
    private func goToMyLocation(asked: Bool) {
        let before = camera
        watch.request { [weak self] location in
            guard let self, self.showsReportedLocation,
                  asked || (self.camera == before && self.selection == nil) else { return }
            let center = Self.cameraCenter(showing: location, coveredBelow: self.coveredBelow,
                                           distance: Self.myLocationDistance)
            let target = MapCameraPosition.camera(MapCamera(centerCoordinate: center,
                                                            distance: Self.myLocationDistance, heading: 0, pitch: 0))
            if asked {
                withAnimation(.easeInOut(duration: 0.5)) { self.camera = target }
            } else {
                self.camera = target
            }
            self.cameraOnMe = target
            self.centeredOn = location
        }
    }

    /// Where to aim the camera so `location` sits in the middle of the map left above the panel. The
    /// map shows about 0.54 × the camera's distance top to bottom (as `keepSimulatedLocationInView`
    /// measured), and the panel covers `coveredBelow` of it.
    static func cameraCenter(showing location: CLLocationCoordinate2D, coveredBelow: Double,
                             distance: CLLocationDistance) -> CLLocationCoordinate2D {
        let covered = coveredBelow.isFinite ? min(max(coveredBelow, 0), 0.9) : 0
        let moved = PhoneGeo.moved(latitude: location.latitude, longitude: location.longitude,
                                   meters: distance * 0.54 * covered / 2, bearing: 180)
        return CLLocationCoordinate2D(latitude: moved.latitude, longitude: moved.longitude)
    }

    private func setShowsReportedLocation(_ shows: Bool) {
        showsReportedLocation = shows
        UserDefaults.standard.set(shows, forKey: Self.showsLocationKey)
    }

    // MARK: - Storage

    private static func load(_ key: String) -> [Place] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let places = try? JSONDecoder().decode([Place].self, from: data) else { return [] }
        return places
    }

    private static func save(_ places: [Place], _ key: String) {
        if let data = try? JSONEncoder().encode(places) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

/// What a tap on the map's location button does.
enum MyLocationTap: Equatable {
    /// Location access is off: AnyWhere's page in Settings, where it's turned on.
    case openSettings
    /// Show the blue dot and move the map to it.
    case showAndCenter
    /// The dot is showing but the map is elsewhere: back to it.
    case center
    /// The map is already on the dot: hide it.
    case hide

    static func decide(dotShown: Bool, following: Bool, authorization: CLAuthorizationStatus) -> MyLocationTap {
        if authorization == .denied || authorization == .restricted { return .openSettings }
        if !dotShown { return .showAndCenter }
        return following ? .hide : .center
    }
}

/// Where iOS says the iPhone is, kept current while the blue dot is showing. Asks for location access
/// the first time it's needed. Only while AnyWhere is on screen: it never runs in the background.
@MainActor
final class MyLocationWatch: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var wanted = false
    private var waiting: ((CLLocationCoordinate2D) -> Void)?
    private var latest: (coordinate: CLLocationCoordinate2D, time: Date)?
    /// Each new location.
    var onChange: ((CLLocationCoordinate2D) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        // A few streets is plenty for showing the map around you, and comes quickly.
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = 25
    }

    var authorization: CLAuthorizationStatus { manager.authorizationStatus }

    func start() {
        wanted = true
        switch manager.authorizationStatus {
        case .notDetermined:
            // The answer comes to locationManagerDidChangeAuthorization, which starts the updates.
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            manager.startUpdatingLocation()
        default:
            break
        }
    }

    /// Stops the updates and forgets a request still waiting.
    func stop() {
        wanted = false
        waiting = nil
        manager.stopUpdatingLocation()
    }

    /// Calls `done` once with the iPhone's location: right away when a recent one is known, otherwise
    /// with the next. Only the latest request is answered; none is while location access is off.
    func request(_ done: @escaping (CLLocationCoordinate2D) -> Void) {
        if let latest, Self.isFresh(latest.time) {
            waiting = nil
            start()
            done(latest.coordinate)
            return
        }
        waiting = done
        // Running updates only report a move of more than the distance filter, so an iPhone lying still
        // would never answer: start them again, and iOS gives the current location now.
        if wanted { manager.stopUpdatingLocation() }
        start()
    }

    /// A location from the last minute. iOS can hand over an older one first, from before.
    nonisolated static func isFresh(_ time: Date, now: Date = Date()) -> Bool {
        now.timeIntervalSince(time) < 60
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            guard self.wanted else { return }
            switch self.manager.authorizationStatus {
            case .authorizedWhenInUse, .authorizedAlways: self.manager.startUpdatingLocation()
            case .denied, .restricted: self.waiting = nil
            default: break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // A negative accuracy marks a fix with no valid coordinate.
        guard let last = locations.last, last.horizontalAccuracy >= 0, Self.isFresh(last.timestamp) else { return }
        let coordinate = last.coordinate, time = last.timestamp
        Task { @MainActor in
            self.latest = (coordinate, time)
            self.onChange?(coordinate)
            let done = self.waiting
            self.waiting = nil
            done?(coordinate)
        }
    }

    // A passing error (no fix yet) doesn't end the updates: the next location still answers a waiting
    // request. A refusal comes to locationManagerDidChangeAuthorization.
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
