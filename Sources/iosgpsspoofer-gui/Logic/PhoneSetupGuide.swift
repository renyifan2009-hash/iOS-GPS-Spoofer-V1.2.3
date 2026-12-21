import Foundation

/// File ▸ Set Up AnyWhere on iPhone…: the whole way from a plugged-in iPhone to AnyWhere running on
/// it, as four steps. This decides which steps are done and which one to show; the window draws it.
enum PhoneSetupGuide {
    enum Step: Int, CaseIterable, Identifiable {
        case iPhone, app, install, finish
        var id: Int { rawValue }
        var number: Int { rawValue + 1 }

        var title: String {
            switch self {
            case .iPhone: return "Get the iPhone ready"
            case .app: return "Get the app and iloader"
            case .install: return "Put it on the iPhone"
            case .finish: return "Finish on the iPhone"
            }
        }
    }

    enum Mark: Equatable { case done, now, later }

    struct Inputs: Equatable {
        var helperInstalled = true
        var connected = false
        var trusted = false
        /// Nil until the iPhone has answered.
        var developerMode: Bool?
        var iOS = ""
        /// iloader, Sideloadly, AltStore…: something that signs the app is on this Mac.
        var hasSigningTool = false
        var hasDownload = false
        var isOnPhone = false
        /// It's on the iPhone but stopped opening (a free Apple ID signs it for 7 days), so it is
        /// being installed over itself. The version stays the same: the person says when it's done.
        var reinstalling = false
        fileprivate var isInstalled: Bool { isOnPhone && !reinstalling }
    }

    /// What the first step still needs, one thing at a time.
    enum Need: Equatable {
        case helper, cable, trust, newerIOS(String), developerMode
    }

    static func need(_ i: Inputs) -> Need? {
        if !i.helperInstalled { return .helper }
        if !i.connected { return .cable }
        if !i.trusted { return .trust }
        if let major = Int(i.iOS.prefix { $0.isNumber }), major < 17 { return .newerIOS(i.iOS) }
        // An iPhone that hasn't answered doesn't hold the rest up.
        if i.developerMode == false { return .developerMode }
        return nil
    }

    static func isDone(_ step: Step, _ i: Inputs) -> Bool {
        switch step {
        // Once AnyWhere is on it, the iPhone can be unplugged: the last step happens in the hand.
        case .iPhone: return need(i) == nil || (i.isInstalled && need(i) == .cable)
        case .app: return i.isInstalled || (i.hasDownload && i.hasSigningTool)
        case .install: return i.isInstalled
        // The Mac can't see this one: the iPhone app shows its own ticks.
        case .finish: return false
        }
    }

    /// The first step that isn't done is the one to do now.
    static func current(_ i: Inputs) -> Step {
        Step.allCases.first { !isDone($0, i) } ?? .finish
    }

    static func mark(_ step: Step, _ i: Inputs) -> Mark {
        if step == current(i) { return .now }
        return isDone(step, i) ? .done : .later
    }
}
