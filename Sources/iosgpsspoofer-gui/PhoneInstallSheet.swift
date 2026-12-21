import AppKit
import PhoneOnlyCore
import SpooferCore
import SwiftUI

/// File ▸ Set Up AnyWhere on iPhone…: four steps that tick themselves off as the Mac sees them happen.
/// Only the step to do now is open, so there is one thing on screen to do.
struct PhoneInstallSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    private let installer = PhoneInstaller.shared
    private let remote = RemoteHost.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            VStack(alignment: .leading, spacing: 0) {
                ForEach(PhoneSetupGuide.Step.allCases) { step in
                    row(step)
                    if step != .finish { Divider().padding(.leading, 50) }
                }
            }
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
            footer
        }
        .padding(24)
        .frame(width: 560)
        .animation(.easeOut(duration: 0.25), value: PhoneSetupGuide.current(inputs))
        .animation(.easeOut(duration: 0.2), value: installer.step)
        .task { await installer.watch() }
    }

    private var inputs: PhoneSetupGuide.Inputs { installer.guideInputs(model) }
    private var phoneName: String { model.selectedDevice?.deviceName ?? "your iPhone" }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(nsImage: AppIconImage.shared).resizable().frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text("Set up AnyWhere on your iPhone").font(Brand.title(20))
                Text("Four steps, once. After that the iPhone changes its location by itself, without this Mac.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Steps

    private func row(_ step: PhoneSetupGuide.Step) -> some View {
        let mark = PhoneSetupGuide.mark(step, inputs)
        return HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(mark == .done ? AnyShapeStyle(Brand.live)
                              : mark == .now ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(Color.primary.opacity(0.1)))
                if mark == .done {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                } else {
                    Text("\(step.number)").font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(mark == .now ? Color.white : Color.secondary)
                }
            }
            .frame(width: 24, height: 24)
            .accessibilityElement()
            .accessibilityLabel(mark == .done ? "Done" : mark == .now ? "Do this now" : "Later")
            VStack(alignment: .leading, spacing: 10) {
                Text(step.title).font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(mark == .later ? Color.secondary : Color.primary)
                    .frame(minHeight: 24)
                if mark == .now { content(step) }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
    }

    @ViewBuilder
    private func content(_ step: PhoneSetupGuide.Step) -> some View {
        switch step {
        case .iPhone: phoneStep
        case .app: appStep
        case .install: installStep
        case .finish: finishStep
        }
    }

    @ViewBuilder
    private var phoneStep: some View {
        switch PhoneSetupGuide.need(inputs) {
        case .helper?:
            say("AnyWhere needs its small helper tool to talk to an iPhone.")
            Button("Install the Helper") { model.performFix(.installHelper) }
                .buttonStyle(BrandButtonStyle(kind: .primary, large: false))
        case .cable?:
            say("Plug the iPhone into this Mac with its cable and unlock it.")
        case .trust?:
            say("Unlock the iPhone, tap **Trust** and enter its passcode.")
        case .newerIOS(let version)?:
            say("The iPhone app needs iOS 17 or newer, and \(phoneName) has iOS \(version). You can still change its location from this Mac.")
        case .developerMode?:
            say("On the iPhone, open **Settings ▸ Privacy & Security ▸ Developer Mode** and turn it on. It restarts. Then unlock it and tap **Turn On**.")
            Button("I Can't See the Switch") { model.revealDeveloperMode() }
                .buttonStyle(BrandButtonStyle(kind: .secondary, large: false))
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder
    private var appStep: some View {
        switch installer.step {
        case .idle:
            Button("Download AnyWhere for iPhone") { installer.fetch() }
                .buttonStyle(BrandButtonStyle(kind: .primary, large: false))
        case .downloading(let text):
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text(text).font(.callout) }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.callout).foregroundStyle(Brand.warningText).fixedSize(horizontal: false, vertical: true)
            Button("Try Again") { installer.fetch() }
                .buttonStyle(BrandButtonStyle(kind: .primary, large: false))
        case .ready(let downloaded):
            Label("AnyWhere \(downloaded.info.version) is in your Downloads.", systemImage: "checkmark.circle.fill")
                .font(.callout).foregroundStyle(Brand.liveText)
        }
        if installer.sideloaders.isEmpty {
            say("iPhones only open apps signed with an Apple ID. **iloader** is a free tool that does it with yours. It isn't made by us, and AnyWhere never sees your Apple ID.")
            HStack(spacing: 10) {
                Button("Get iloader") { open("https://iloader.app") }
                    .buttonStyle(BrandButtonStyle(kind: .primary, large: false))
                Text("Drag it to Applications. This carries on by itself.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var installStep: some View {
        if case .ready(let downloaded) = installer.step, let tool = installer.sideloaders.first {
            if tool.takesFiles {
                line("a", "Click the button. If \(tool.name) doesn't take the file, drag it in from Downloads.")
                line("b", "Sign in with your Apple ID, then install.")
            } else {
                line("a", "Open iloader and sign in with your Apple ID. A spare one is fine.")
                line("b", "Click **\(phoneName)** in its list.")
                line("c", "Click **Import IPA** and pick **\(downloaded.url.lastPathComponent)** in Downloads.")
            }
            HStack(spacing: 8) {
                Button("Open \(tool.name)") { installer.open(downloaded, with: tool) }
                    .buttonStyle(BrandButtonStyle(kind: .primary, large: false))
                Button("Show the File") { installer.reveal(downloaded) }
                    .buttonStyle(BrandButtonStyle(kind: .secondary, large: false))
            }
            HStack(spacing: 6) {
                if installer.reinstalling {
                    Button("It's Installed") { installer.reinstalling = false }
                        .buttonStyle(BrandButtonStyle(kind: .secondary, large: false))
                    Text("Use the same Apple ID as before, so your setup stays.")
                } else if installer.onPhone == .unreadable {
                    Text("Unlock the iPhone, so this Mac can see when it's there.")
                } else {
                    ProgressView().controlSize(.mini)
                    Text("Waiting for AnyWhere \(downloaded.info.version) to appear on \(phoneName)…")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 14) {
                if tool.takesFiles {
                    // Apple's sign-in changes broke several of these tools in autumn 2026.
                    Button("Can't sign in? Use iloader…") { open("https://iloader.app") }
                }
                Button("It shows an error…") { open("https://github.com/\(Repository.slug)#if-something-goes-wrong") }
            }
            .buttonStyle(.link).font(.callout)
        }
    }

    @ViewBuilder
    private var finishStep: some View {
        developerSupport
        line("a", "Open **AnyWhere**. If it says Untrusted Developer, open **Settings ▸ General ▸ VPN & Device Management**, tap your Apple ID and tap **Trust**.")
        line("b", "Tap **Set Up This iPhone**, then **Get from My Mac**. Pick this Mac and type this code:")
        pairingCode.padding(.leading, 26)
        line("c", "Click **Allow** here when both screens show the same number.")
        line("d", "On the iPhone, tap **Get LocalDevVPN**. It's free. Open it and tap **Connect**.")
        line("e", "Back in AnyWhere, choose a place and tap **Start Here**.")
        Text("After the iPhone restarts, plug it in and open this window once, so this Mac can load Apple's developer support again. With a free Apple ID the app opens for 7 days.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Button("AnyWhere stopped opening? Install it again…") { installer.installAgain() }
            .buttonStyle(.link).font(.callout)
    }

    /// The Mac's own part of the last step, done by itself.
    @ViewBuilder
    private var developerSupport: some View {
        switch installer.support {
        case .notYet:
            say("Keep the iPhone plugged in and unlocked, so this Mac can load Apple's developer support.")
        case .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading Apple's developer support. Keep the iPhone unlocked.").font(.callout)
            }
        case .ready:
            Label("Apple's developer support is loaded.", systemImage: "checkmark.circle.fill")
                .font(.callout).foregroundStyle(Brand.liveText)
        case .failed(let message):
            Label("Couldn't load Apple's developer support: \(message)", systemImage: "exclamationmark.triangle.fill")
                .font(.callout).foregroundStyle(Brand.warningText).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Try Again") { installer.loadSupport() }
                    .buttonStyle(BrandButtonStyle(kind: .primary, large: false))
                Text("This Mac needs the internet, and the iPhone unlocked.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var pairingCode: some View {
        switch remote.state {
        case .off:
            Button("Show the Code") { remote.isEnabled = true }
                .buttonStyle(BrandButtonStyle(kind: .primary, large: false))
        case .starting:
            ProgressView().controlSize(.small)
        case .running:
            HStack(spacing: 10) {
                Text(remote.pairingCode)
                    .font(.system(size: 24, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                Text("“\(remote.serverName)”").font(.caption).foregroundStyle(.secondary)
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.callout).foregroundStyle(Brand.warningText).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Pieces

    private func say(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
    }

    private func line(_ letter: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(letter).font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
                .frame(width: 18, alignment: .leading)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        HStack {
            if inputs.isOnPhone {
                Button("Send the Pairing File Another Way…") {
                    dismiss()
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(450))
                        model.openPairingFileAssistant()
                    }
                }
                .buttonStyle(.link).font(.callout)
            }
            Spacer()
            Button(inputs.isOnPhone ? "Done" : "Close") { dismiss() }
                .buttonStyle(BrandButtonStyle(kind: .secondary, large: false))
                .keyboardShortcut(.cancelAction)
        }
    }

    private func open(_ string: String) {
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }
}
