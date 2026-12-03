import CoreLocation
import XCTest
@testable import AnyWhere

/// The map opens where the iPhone is, and the location button at the top right works like Apple Maps'.
@MainActor
final class MyLocationTests: XCTestCase {
    private let allowed: [CLAuthorizationStatus] = [.authorizedWhenInUse, .authorizedAlways]

    func testTheMapOpensWhereTheIPhoneIs() {
        for status in allowed + [.notDetermined] {
            XCTAssertTrue(LocationController.startsAtMyLocation(dotShown: true, hasSelection: false, authorization: status),
                          "\(status.rawValue)")
        }
    }

    func testAPickedPlaceOrATurnedOffDotOrNoAccessKeepsTheMapWhereItIs() {
        XCTAssertFalse(LocationController.startsAtMyLocation(dotShown: true, hasSelection: true,
                                                             authorization: .authorizedWhenInUse))
        XCTAssertFalse(LocationController.startsAtMyLocation(dotShown: false, hasSelection: false,
                                                             authorization: .authorizedWhenInUse))
        for status in [CLAuthorizationStatus.denied, .restricted] {
            XCTAssertFalse(LocationController.startsAtMyLocation(dotShown: true, hasSelection: false, authorization: status))
        }
    }

    func testTheLocationButtonShowsAndMovesToTheIPhone() {
        for status in allowed + [.notDetermined] {
            XCTAssertEqual(MyLocationTap.decide(dotShown: false, following: false, authorization: status), .showAndCenter)
            XCTAssertEqual(MyLocationTap.decide(dotShown: true, following: false, authorization: status), .center)
            // Already there: a second tap hides the dot.
            XCTAssertEqual(MyLocationTap.decide(dotShown: true, following: true, authorization: status), .hide)
        }
    }

    func testWithLocationTurnedOffTheButtonOpensSettings() {
        for status in [CLAuthorizationStatus.denied, .restricted] {
            for dot in [false, true] {
                XCTAssertEqual(MyLocationTap.decide(dotShown: dot, following: false, authorization: status), .openSettings)
            }
        }
    }

    func testTheLocationSitsInTheMiddleOfTheMapAboveThePanel() {
        let here = CLLocationCoordinate2D(latitude: 41.8790, longitude: -87.6359)
        let open = LocationController.cameraCenter(showing: here, coveredBelow: 0, distance: 3000)
        XCTAssertEqual(open.latitude, here.latitude, accuracy: 1e-9)
        XCTAssertEqual(open.longitude, here.longitude, accuracy: 1e-9)

        // The panel covers 46%: the camera aims south of the location by a quarter of what the map shows.
        let aim = LocationController.cameraCenter(showing: here, coveredBelow: 0.46, distance: 3000)
        let meters = CLLocation(latitude: aim.latitude, longitude: aim.longitude)
            .distance(from: CLLocation(latitude: here.latitude, longitude: here.longitude))
        XCTAssertEqual(meters, 3000 * 0.54 * 0.46 / 2, accuracy: 2)
        XCTAssertLessThan(aim.latitude, here.latitude)
        XCTAssertEqual(aim.longitude, here.longitude, accuracy: 1e-9)

        // Nonsense from a layout pass never throws the map off.
        let odd = LocationController.cameraCenter(showing: here, coveredBelow: .nan, distance: 3000)
        XCTAssertEqual(odd.latitude, here.latitude, accuracy: 1e-9)
    }

    func testTheButtonGoesToTheIPhoneAgainOnceItHasMovedAway() {
        let here = CLLocationCoordinate2D(latitude: 41.8790, longitude: -87.6359)
        XCTAssertTrue(LocationController.stillOn(here, now: nil))
        XCTAssertTrue(LocationController.stillOn(here, now: CLLocationCoordinate2D(latitude: 41.8794, longitude: -87.6359)))
        // A teleport, or a walk of a few blocks: the map no longer shows where the iPhone is.
        XCTAssertFalse(LocationController.stillOn(here, now: CLLocationCoordinate2D(latitude: 41.8810, longitude: -87.6359)))
        XCTAssertFalse(LocationController.stillOn(here, now: CLLocationCoordinate2D(latitude: 35.6595, longitude: 139.7005)))
    }

    func testOnlyALocationFromTheLastMinuteMovesTheMap() {
        let now = Date()
        XCTAssertTrue(MyLocationWatch.isFresh(now.addingTimeInterval(-5), now: now))
        XCTAssertFalse(MyLocationWatch.isFresh(now.addingTimeInterval(-61), now: now))
        XCTAssertFalse(MyLocationWatch.isFresh(now.addingTimeInterval(-3600), now: now))
    }

    func testTheDotIsOnUntilTurnedOffAndStaysThatWay() {
        let key = LocationController.showsLocationKey
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }

        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertTrue(LocationController().showsReportedLocation)

        UserDefaults.standard.set(false, forKey: key)
        XCTAssertFalse(LocationController().showsReportedLocation)
    }
}
