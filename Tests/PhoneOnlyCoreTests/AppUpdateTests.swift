import Foundation
import XCTest
@testable import PhoneOnlyCore

final class AppUpdateTests: XCTestCase {
    // MARK: - Where the new iPhone app is

    func testTheIPAOfAReleaseIsThatTagsDownload() {
        XCTAssertEqual(Repository.ipaURL(tag: "v2.6.8")?.absoluteString,
                       "https://github.com/\(Repository.slug)/releases/download/v2.6.8/AnyWhere.ipa")
    }

    func testNoIPALinkWithoutATag() {
        XCTAssertNil(Repository.ipaURL(tag: ""))
        XCTAssertNil(Repository.ipaURL(tag: "  "))
    }

    /// The link is only good while CI uploads the iPhone app under this name.
    func testTheReleaseJobUploadsTheIPAUnderThatName() throws {
        let ci = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".github/workflows/ci.yml")
        let text = try String(contentsOf: ci, encoding: .utf8)
        XCTAssertTrue(text.contains(Repository.ipaName), "ci.yml no longer mentions \(Repository.ipaName)")
    }

    // MARK: - SideStore's install link

    func testSideStoreInstallLinkCarriesTheIPA() throws {
        let ipa = try XCTUnwrap(Repository.ipaURL(tag: "v2.6.8"))
        let link = try XCTUnwrap(SideStoreLink.install(ipa: ipa))
        let parts = try XCTUnwrap(URLComponents(url: link, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "sidestore")
        XCTAssertEqual(parts.host, "install")
        // SideStore reads it back with URLComponents.queryItems, which decodes it.
        XCTAssertEqual(parts.queryItems?.first { $0.name == "url" }?.value, ipa.absoluteString)
    }

    func testSideStoreSourceLinkCarriesTheSource() throws {
        let source = try XCTUnwrap(URL(string: "https://github.com/\(Repository.slug)/releases/latest/download/source.json"))
        let link = try XCTUnwrap(SideStoreLink.addSource(source))
        let parts = try XCTUnwrap(URLComponents(url: link, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.host, "source")
        XCTAssertEqual(parts.queryItems?.first { $0.name == "url" }?.value, source.absoluteString)
    }

    // MARK: - Which way an update goes

    func testSideStoreUpdatesTheCopyItInstalledInPlace() {
        XCTAssertEqual(UpdatePath.choose(sideStoreInstalled: true, installedBySideStore: true), .sideStoreInPlace)
    }

    /// Installed some other way, the copy SideStore signs has another bundle ID: a second app, set up once.
    func testSideStoreMakesANewCopyOfAnAppItDidntInstall() {
        XCTAssertEqual(UpdatePath.choose(sideStoreInstalled: true, installedBySideStore: false), .sideStoreNewCopy)
    }

    func testWithoutSideStoreItsTheReleasePage() {
        XCTAssertEqual(UpdatePath.choose(sideStoreInstalled: false, installedBySideStore: false), .releasePage)
        // Installed by SideStore, but SideStore has since been deleted.
        XCTAssertEqual(UpdatePath.choose(sideStoreInstalled: false, installedBySideStore: true), .releasePage)
    }

    func testOnlyTheInPlaceUpdateSaysTheSetupStays() {
        XCTAssertTrue(UpdatePath.sideStoreInPlace.notice(version: "2.6.9").contains("stay"))
        XCTAssertFalse(UpdatePath.sideStoreNewCopy.notice(version: "2.6.9").contains("stay"))
        XCTAssertFalse(UpdatePath.releasePage.notice(version: "2.6.9").contains("stay"))
        for path in [UpdatePath.sideStoreInPlace, .sideStoreNewCopy, .releasePage] {
            XCTAssertTrue(path.notice(version: "2.6.9").contains("2.6.9"))
        }
    }

    func testTheButtonSaysWhatItDoes() {
        XCTAssertEqual(UpdatePath.sideStoreInPlace.button, "Update")
        XCTAssertEqual(UpdatePath.sideStoreNewCopy.button, "Install with SideStore")
        XCTAssertEqual(UpdatePath.releasePage.button, "Get")
    }

    // MARK: - How often it looks

    /// A tester gets fixes the same day: an answer holds for 3 hours, not a day.
    func testAnAnswerHoldsForThreeHours() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        XCTAssertFalse(UpdateSchedule.isDue(lastCheck: now.addingTimeInterval(-(3 * 3600 - 60)), outcome: .answered, now: now))
        XCTAssertTrue(UpdateSchedule.isDue(lastCheck: now.addingTimeInterval(-(3 * 3600 + 60)), outcome: .answered, now: now))
    }
}
