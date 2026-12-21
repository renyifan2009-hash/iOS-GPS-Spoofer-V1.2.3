import PhoneOnlyCore
import SwiftUI
import UniformTypeIdentifiers

/// Setting up the iPhone-only mode: what's needed, what's done, and how to
/// do the rest. Each step gets a tick once it's ready.
struct PhoneOnlySetupView: View {
    /// Everything is ready and the person wants to use it.
    var onReady: () -> Void = {}
    @Environment(OnDeviceController.self) private var phone
    @Environment(ConnectionManager.self) private var connection
    @Environment(UpdateChecker.self) private var updates
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var importing = false
    @State private var confirmRemove = false
    @State private var importingImage = false
    @State private var imagePickerError: String?
    @State private var pairingHere = false
    /// Asking the Mac for the pairing file: the code both screens show, while it waits.
    @State private var macCode: String?
    @State private var macRequest: Task<Void, Never>?
    @State private var macError: String?
    /// Added, with something to know: it lacks the part newer iOS versions need.
    @State private var macNote: String?
    /// Pairing with the Mac first, then asking it for the file.
    @State private var pairingMac = false
    @State private var fileAfterPairing = false
    @State private var showOptional = false

    /// LocalDevVPN on the App Store (the link its GitHub README gives).
    static let localDevVPN = URL(string: "https://apps.apple.com/app/localdevvpn/id6755608044")!

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()
                ScrollView {
                    VStack(spacing: 16) {
                        header
                        UpdateNoticeView()
                        if !OnDeviceController.isSupported {
                            step(done: false, symbol: "iphone.slash", title: "Needs iOS 17 or later",
                                 detail: "This iPhone has iOS \(UIDevice.current.systemVersion). Update it in Settings ▸ General ▸ Software Update, or use your Mac instead.")
                        }
                        pairingStep
                        vpnStep
                        step(done: nil, symbol: "hammer.fill", title: "Developer Mode on",
                             detail: "Settings ▸ Privacy & Security ▸ Developer Mode. AnyWhere on your Mac helps you turn it on.")
                        if isReady {
                            Button {
                                onReady()
                                dismiss()
                            } label: {
                                Label("Choose a Place", systemImage: "mappin.and.ellipse").frame(maxWidth: .infinity)
                            }
                            .prominentButton()
                            .transition(.rise)
                        }
                        if let error = phone.lastError {
                            VStack(alignment: .leading, spacing: 8) {
                                Label(error, systemImage: "exclamationmark.triangle.fill")
                                    .font(.subheadline)
                                if let detail = phone.lastErrorDetail {
                                    // For a bug report: which step failed, and how.
                                    Text(detail)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .textSelection(.enabled)
                                }
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .cardSurface(cornerRadius: 18, tint: Brand.warning)
                            .transition(.rise)
                        }
                        optionalSteps
                        footnote
                    }
                    .padding(20)
                    .animation(Brand.spring, value: phone.isSetUp)
                    .animation(Brand.spring, value: phone.loopbackReachable)
                    .animation(Brand.spring, value: phone.onCellularOnly)
                    .animation(Brand.spring, value: phone.pairingFileIsTooOld)
                    .animation(Brand.spring, value: phone.lastError)
                    .animation(Brand.spring, value: phone.importError)
                    .animation(Brand.spring, value: updates.updateAvailable)
                }
            }
            .navigationTitle("This iPhone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: Self.pairingTypes) { result in
                switch result {
                case .success(let url): phone.importPairingFile(from: url)
                case .failure(let error): phone.reportImportFailure(error)
                }
            }
            .sheet(isPresented: $pairingHere) { PhonePairingView() }
            .sheet(isPresented: $pairingMac, onDismiss: {
                // Paired just now: carry on and ask it for the file.
                let carryOn = fileAfterPairing && connection.isPaired
                fileAfterPairing = false
                if carryOn { getFromMac() }
            }) { PairingView() }
            .onDisappear { macRequest?.cancel() }
            .confirmationDialog("Remove the pairing file?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { phone.removePairingFile() }
            } message: {
                Text("This iPhone goes back to its real location. To use this mode again, add a pairing file: " + (PhonePairing.isAvailable ? "Get from My Mac, Choose File or Pair Here." : "Get from My Mac or Choose File."))
            }
            .fileImporter(isPresented: $importingImage, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url):
                    imagePickerError = nil
                    Task { await phone.importDeveloperImage(from: url) }
                case .failure(let error):
                    if (error as? CocoaError)?.code != .userCancelled { imagePickerError = error.localizedDescription }
                }
            }
            .sensoryFeedback(.success, trigger: phone.isSetUp) { _, isSetUp in isSetUp }
            .sensoryFeedback(.error, trigger: phone.importFailures)
            .onChange(of: phone.importFailures) {
                // The message is in the pairing card, by the button. Say it aloud for VoiceOver.
                if let error = phone.importError { AccessibilityNotification.Announcement(error).post() }
            }
        }
        .tint(Brand.sky)     // Find My's blue for the buttons and links
        .task { await phone.checkLoopback() }
        .onChange(of: scenePhase) { _, phase in
            // Back from LocalDevVPN: see whether it's on now.
            if phase == .active { Task { await phone.checkLoopback() } }
        }
    }

    /// `.mobiledevicepairing` files, and plain plists for records saved by other tools.
    static var pairingTypes: [UTType] {
        [UTType(filenameExtension: "mobiledevicepairing") ?? .data, .propertyList, .xml, .data]
    }

    // MARK: - Pieces

    /// Everything the first Start needs, as far as this app can see.
    private var isReady: Bool {
        phone.isSetUp && !phone.pairingFileIsTooOld && phone.loopbackReachable == true
    }

    /// Not needed to get going, so not in the way of the steps that are.
    private var optionalSteps: some View {
        DisclosureGroup(isExpanded: $showOptional) {
            VStack(spacing: 16) {
                developerImageStep
                step(done: nil, symbol: "checklist", title: "iOS versions",
                     detail: "This is a beta for iOS 17 and newer. iOS 17.0–17.3 is untested, and an iOS update can change Apple's developer services.")
            }
            .padding(.top, 12)
        } label: {
            Text("After a restart without your Mac")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
    }

    private var developerImageStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            step(done: phone.developerImageBuild != nil, symbol: "externaldrive.fill",
                 title: "Apple's developer support",
                 detail: phone.developerImageBuild.map { "Stored Apple developer image: \($0)." }
                    ?? "Your Mac loads this during setup, and again when you plug in after a restart. To do without the Mac, copy a matching Apple DDI folder to Files once. Select the folder containing BuildManifest.plist and its image payloads. After a restart, AnyWhere can try loading it from this iPhone; Apple's signing service may need internet.")
            Button { importingImage = true } label: {
                Label(phone.importingDeveloperImage ? "Checking developer image…" : "Choose Developer Image Folder",
                      systemImage: "folder")
            }
            .glassButton()
            .disabled(phone.isSpoofing || phone.isWorking || phone.importingDeveloperImage)
            if phone.importingDeveloperImage { ProgressView() }
            if let error = phone.developerImageError ?? imagePickerError {
                Text(error).font(.footnote).foregroundStyle(Brand.warningText)
            }
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle().fill(Brand.gradient).frame(width: 74, height: 74)
                    .shadow(color: Brand.indigo.opacity(0.6), radius: 20, y: 8)
                Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.white)
            }
            Text("Use this iPhone on its own")
                .font(Brand.rounded(.title2))
                .multilineTextAlignment(.center)
            Text(PhonePairing.isAvailable
                 ? "Set it up once, here or with your Mac. After that, change the location right here, on Wi-Fi or in Airplane Mode."
                 : "Set it up once with your Mac. After that, change the location right here, on Wi-Fi or in Airplane Mode.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 8)
    }

    private var pairingStep: some View {
        // Added, but this iPhone's iOS only takes the newer kind of file.
        let tooOld = phone.pairingFileIsTooOld
        return step(done: phone.isSetUp && !tooOld, symbol: "key.fill", title: pairingTitle(tooOld: tooOld),
                    detail: pairingDetail(tooOld: tooOld)) {
            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { pairingButtons(tooOld: tooOld) }
                    VStack(alignment: .leading, spacing: 8) { pairingButtons(tooOld: tooOld) }
                }
                if let code = macCode {
                    macWaiting(code: code)
                        .transition(.rise)
                }
                if let error = macError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(Brand.warningText)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.rise)
                } else if let note = macNote {
                    Label(note, systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(Brand.warningText)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.rise)
                }
                if let error = phone.importError {
                    // Right under the button that caused it, not at the bottom of the screen.
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(Brand.warningText)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.rise)
                }
            }
        }
    }

    private func pairingTitle(tooOld: Bool) -> String {
        if !phone.isSetUp { return "Add the pairing file" }
        return tooOld ? "This pairing file is too old" : "Pairing file added"
    }

    private func pairingDetail(tooOld: Bool) -> String {
        let here = PhonePairing.isAvailable
            ? " Or tap Pair Here to make one on this iPhone, with no computer." : ""
        if !phone.isSetUp {
            return "Plug this iPhone into your Mac with a cable, open AnyWhere on the Mac, and tap Get from My Mac. Click Allow on the Mac and the file comes straight here. (The first time, it asks you to pair with the Mac.) If you already have the file in Files, tap Choose File." + here
        }
        if tooOld {
            return "This pairing file can't be used on this iPhone's iOS. Plug this iPhone into your Mac with a cable, unlock it, and tap Get from My Mac for a new one. If it still fails, update AnyWhere on the Mac first." + here
        }
        let held = "It's in this iPhone's Keychain. It lets this app talk to the iPhone like your Mac does."
        // Which file it is, so a file left from before a reinstall isn't a mystery.
        guard let source = phone.pairingSource else { return held }
        return "\(source.summary()). \(held)"
    }

    @ViewBuilder
    private func pairingButtons(tooOld: Bool) -> some View {
        if PhonePairing.isAvailable {
            // iOS 27: a new pairing file right here, no computer or cable.
            Button {
                pairingHere = true
            } label: {
                Label(phone.isSetUp && !tooOld ? "Pair Again Here" : "Pair Here", systemImage: "link")
                    .fixedSize()
            }
            .glassButton()
        }
        if !phone.isSetUp || tooOld {
            Button {
                getFromMac()
            } label: {
                Label("Get from My Mac", systemImage: "laptopcomputer.and.arrow.down")
                    .fixedSize()
            }
            .prominentButton()
            .disabled(macRequest != nil)
            Button {
                phone.clearImportError()
                importing = true
            } label: {
                Label("Choose File", systemImage: "folder")
                    .fixedSize()
            }
            .glassButton()
        }
        if phone.isSetUp {
            Button("Remove", role: .destructive) { confirmRemove = true }
                .glassButton()
        }
    }

    /// Waiting for the Mac: the code to compare, and a way out.
    private func macWaiting(code: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ProgressView()
            VStack(alignment: .leading, spacing: 2) {
                Text("Click Allow on your Mac")
                    .font(.subheadline.weight(.semibold))
                Text("Only if it shows the code")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(code)
                    .font(.title2.weight(.bold).monospacedDigit())
                    .accessibilityLabel(code.map { String($0) }.joined(separator: " "))
            }
            Spacer(minLength: 8)
            Button("Cancel") { macRequest?.cancel() }
                .font(.subheadline.weight(.semibold))
        }
        .padding(12)
        .cardSurface(cornerRadius: 16, tint: Brand.sky)
        .accessibilityElement(children: .combine)
    }

    /// Ask the Mac for this iPhone's pairing file; pair with it first if they never have.
    private func getFromMac() {
        phone.clearImportError()
        macError = nil
        macNote = nil
        guard connection.isPaired else {
            fileAfterPairing = true
            pairingMac = true
            return
        }
        macRequest = Task {
            defer {
                macRequest = nil
                withAnimation(Brand.spring) { macCode = nil }
            }
            do {
                let file = try await connection.requestPairingFile { code in
                    withAnimation(Brand.spring) { macCode = code }
                }
                let mac = connection.server?.name ?? "your Mac"
                if phone.importPairingFile(data: file.data, fromMac: mac), let reason = file.olderIOSOnly {
                    macNote = "Added. It's missing the part newer iOS versions need, so it may only work on older iOS: \(reason)"
                }
            } catch is CancellationError {
                // Cancel, or the screen closed.
            } catch {
                withAnimation(Brand.spring) { macError = error.localizedDescription }
            }
        }
    }

    private var vpnStep: some View {
        let reachable = phone.loopbackReachable
        let blockedByCellular = reachable == false && phone.onCellularOnly
        return step(done: phone.checkingLoopback ? nil : reachable,
                    symbol: "network.badge.shield.half.filled",
                    title: reachable == true ? "Developer services reachable"
                        : blockedByCellular ? "Needs Wi‑Fi or Airplane Mode" : "Connect LocalDevVPN",
                    detail: reachable == true
                        ? "The iPhone’s developer port answered through the local tunnel."
                        : blockedByCellular ? TunnelFailure.cellularExplanation
                        : "Get the free LocalDevVPN app, open it and tap Connect. It lets this app reach the iPhone's own developer services, and leaves your other traffic alone.") {
            // Side by side when they fit, one above the other when not.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { vpnButtons(reachable) }
                VStack(alignment: .leading, spacing: 8) { vpnButtons(reachable) }
            }
        }
    }

    @ViewBuilder
    private func vpnButtons(_ reachable: Bool?) -> some View {
        if reachable != true {
            Link(destination: Self.localDevVPN) {
                Label("Get LocalDevVPN", systemImage: "arrow.up.right.square")
                    .fixedSize()
            }
            .glassButton()
        }
        Button {
            Task { await phone.checkLoopback() }
        } label: {
            Group {
                if phone.checkingLoopback {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Check", systemImage: "arrow.clockwise")
                }
            }
            .fixedSize()
        }
        .glassButton()
        .disabled(phone.checkingLoopback)
    }

    private var footnote: some View {
        Text("The location stays while AnyWhere runs; the blue pill in the status bar shows it's holding one. Stop, or restart the iPhone, to get the real location back. The pairing file never leaves this iPhone.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 8)
    }

    /// One step: a status mark, what it is, how to do it, and an optional button.
    private func step(done: Bool?, symbol: String, title: String, detail: String) -> some View {
        step(done: done, symbol: symbol, title: title, detail: detail) { EmptyView() }
    }

    private func step<Actions: View>(done: Bool?, symbol: String, title: String, detail: String,
                                     @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle()
                    .fill(done == true ? AnyShapeStyle(Brand.live) : AnyShapeStyle(Color.primary.opacity(0.1)))
                    .frame(width: 34, height: 34)
                Image(systemName: done == true ? "checkmark" : symbol)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(done == false ? Brand.warning : (done == true ? Color.white : Brand.sky))
                    .contentTransition(.symbolEffect(.replace))
            }
            // The tick is the only thing that says whether the step is done. A step
            // with no yes or no (done is nil) has nothing to say.
            .accessibilityElement()
            .accessibilityLabel(done == true ? "Done" : "Not done yet")
            .accessibilityHidden(done == nil)
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(Brand.rounded(.headline))
                    .contentTransition(.opacity)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                actions()
                    .font(.subheadline.weight(.semibold))
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(cornerRadius: 22)
    }
}
