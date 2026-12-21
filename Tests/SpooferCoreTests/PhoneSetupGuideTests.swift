import XCTest

/// Which step of "Set Up AnyWhere on iPhone…" is done and which one shows, from nothing to installed.
final class PhoneSetupGuideTests: XCTestCase {
    private typealias Guide = PhoneSetupGuide

    private var ready: Guide.Inputs {
        Guide.Inputs(connected: true, trusted: true, developerMode: true, iOS: "18.6")
    }

    func testTheFirstStepAsksForOneThingAtATime() {
        var i = Guide.Inputs(helperInstalled: false)
        XCTAssertEqual(Guide.need(i), .helper)
        i.helperInstalled = true
        XCTAssertEqual(Guide.need(i), .cable)
        i.connected = true
        XCTAssertEqual(Guide.need(i), .trust)
        i.trusted = true
        i.iOS = "18.6"
        i.developerMode = false
        XCTAssertEqual(Guide.need(i), .developerMode)
        XCTAssertEqual(Guide.current(i), .iPhone)
        i.developerMode = true
        XCTAssertNil(Guide.need(i))
        XCTAssertEqual(Guide.current(i), .app)
    }

    func testAnIPhoneTooOldForTheAppIsToldSoBeforeAnythingIsDownloaded() {
        var i = ready
        i.iOS = "16.7.10"
        XCTAssertEqual(Guide.need(i), .newerIOS("16.7.10"))
        XCTAssertEqual(Guide.current(i), .iPhone)
        for fine in ["17.0", "26.4.1", "27.0", ""] {
            i.iOS = fine
            XCTAssertNil(Guide.need(i), fine)
        }
    }

    func testAnIPhoneThatHasNotAnsweredAboutDeveloperModeIsNotHeldUp() {
        var i = ready
        i.developerMode = nil
        XCTAssertNil(Guide.need(i))
    }

    func testBothTheAppAndASigningToolAreNeeded() {
        var i = ready
        i.hasDownload = true
        XCTAssertEqual(Guide.current(i), .app)
        i.hasDownload = false
        i.hasSigningTool = true
        XCTAssertEqual(Guide.current(i), .app)
        i.hasDownload = true
        XCTAssertEqual(Guide.current(i), .install)
        XCTAssertEqual(Guide.mark(.app, i), .done)
        XCTAssertEqual(Guide.mark(.finish, i), .later)
    }

    /// Someone who installed it another way goes straight to the last step.
    func testAnInstalledAppSkipsToTheEnd() {
        var i = ready
        i.isOnPhone = true
        XCTAssertEqual(Guide.current(i), .finish)
        XCTAssertEqual(Guide.Step.allCases.map { Guide.mark($0, i) }, [.done, .done, .done, .now])
    }

    /// The last step is done with the iPhone in hand: pulling the cable must not take the code away.
    func testUnpluggingOnceItIsInstalledStaysOnTheLastStep() {
        var i = ready
        i.isOnPhone = true
        i.connected = false
        i.trusted = false
        XCTAssertEqual(Guide.current(i), .finish)
        XCTAssertEqual(Guide.mark(.iPhone, i), .done)
    }

    /// After 7 days the app is still on the iPhone but won't open: the guide has to go back to
    /// installing it, and only the person knows when that's done (the version is the same).
    func testInstallingAgainGoesBackThroughTheAppAndTheInstall() {
        var i = ready
        i.isOnPhone = true
        i.hasSigningTool = true
        i.reinstalling = true
        XCTAssertEqual(Guide.current(i), .app)
        i.hasDownload = true
        XCTAssertEqual(Guide.current(i), .install)
        i.connected = false
        XCTAssertEqual(Guide.current(i), .iPhone, "it needs the cable again")
        i.connected = true
        i.reinstalling = false
        XCTAssertEqual(Guide.current(i), .finish)
    }

    func testDeveloperModeStillComesFirstWhenTheAppIsAlreadyThere() {
        var i = ready
        i.isOnPhone = true
        i.developerMode = false
        XCTAssertEqual(Guide.current(i), .iPhone)
    }

    func testUnpluggingGoesBackToTheCableWithoutLosingTheDownload() {
        var i = ready
        i.hasDownload = true
        i.hasSigningTool = true
        i.connected = false
        XCTAssertEqual(Guide.current(i), .iPhone)
        XCTAssertEqual(Guide.mark(.app, i), .done)
    }
}
