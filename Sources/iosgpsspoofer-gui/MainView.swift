import AppKit
import SpooferCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Map-related model helpers

extension AppModel {
    static let targetPinID = UUID()

    var mapPins: [MapPin] {
        switch mode {
        case .teleport:
            guard let target else { return [] }
            return [MapPin(id: Self.targetPinID, point: target, role: .target)]
        case .joystick:
            guard session == nil, let target else { return [] }
            return [MapPin(id: Self.targetPinID, point: target, role: .target)]
        case .route:
            let n = waypoints.count
            let compact = n > 60
            return waypoints.enumerated().map { i, w in
                let role: MapPin.Role
                if i == 0 { role = .start }
                else if i == n - 1 { role = .end }
                else { role = compact ? .compact : .waypoint(i + 1) }
                return MapPin(id: w.id, point: w.point, role: role)
            }
        }
    }

    var deviceMarker: DeviceMarker? {
        guard session != nil, let devicePosition else { return nil }
        return DeviceMarker(point: devicePosition, heading: deviceSpeed > 0 ? deviceHeading : nil, live: isEngaged,
                            moving: (activity == .routing || activity == .joystick) && !isPaused)
    }

    /// Centre the map on the blue dot and keep it there.
    func recenterOnDevice() {
        guard session != nil, devicePosition != nil else { return }
        isFollowingDevice = true
    }

    /// The map was moved by hand, or asked to show something else.
    func stopFollowingDevice() {
        if isFollowingDevice { isFollowingDevice = false }
    }

    /// Show the Re-center button: there's a dot, and the map isn't on it.
    var canRecenter: Bool { session != nil && devicePosition != nil && !isFollowingDevice }

    /// Right-click actions that can't run now, and why. The place comes from the click, so a
    /// missing destination never blocks them.
    var blockedMapActions: [MapContextAction: String] {
        var blocked: [MapContextAction: String] = [:]
        if let reason = startIssue(for: .teleport, hasDestination: true)?.menuReason {
            blocked[.teleportHere] = reason
        }
        if let reason = startIssue(for: .joystick, hasDestination: true)?.menuReason {
            blocked[.joystickHere] = reason
        }
        return blocked
    }

    func pinDragged(_ id: UUID, to point: GeoPoint) {
        if id == Self.targetPinID {
            setTarget(point)
            if prefs.instantTeleport, session != nil, canStream, mode == .teleport { teleport(to: point, name: nil) }
        } else {
            moveWaypoint(id: id, to: point)
        }
    }

    func performContextAction(_ action: MapContextAction, at point: GeoPoint) {
        switch action {
        case .teleportHere:
            setTarget(point)
            if mode == .route { mode = .teleport }
            teleport(to: point, name: nil)
        case .setTarget:
            if mode == .route { mode = .teleport }
            setTarget(point)
        case .addWaypoint:
            mode = .route
            addWaypoint(point)
        case .joystickHere:
            setTarget(point)
            mode = .joystick
            if let session, session.canStream {
                teleport(to: point, name: nil)
                activity = .joystick
            } else if session == nil {
                startJoystick()
            }
        case .addFavorite:
            addFavorite(at: point, suggestedName: nil)
        case .copyCoordinates:
            copyCoordinates(point)
        }
    }

    /// A place picked from search.
    func placeChosen(_ point: GeoPoint, name: String) {
        switch mode {
        case .route:
            addWaypoint(point)
            focus(on: point)
        case .teleport:
            setTarget(point, name: name, focus: true)
            if prefs.instantTeleport, session != nil, canStream { teleport(to: point, name: name) }
        case .joystick:
            setTarget(point, name: name, focus: true)
            if activity == .joystick, canStream {
                teleport(to: point, name: name)
                activity = .joystick
            }
        }
    }
}

// MARK: - Main view

struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(Preferences.self) private var prefs
    @State private var search = PlaceSearch()
    @State private var dropTargeted = false
    /// Height of the panels along the bottom of the map (joystick, HUD).
    @State private var bottomPanelsHeight: CGFloat = 0

    var body: some View {
        @Bindable var model = model
        mapLayer
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    if let toast = model.toast {
                        ToastView(toast: toast)
                            .id(toast.id)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    Banners()
                }
                .padding(.top, 72)
                .animation(.spring(duration: 0.35), value: model.toast)
            }
            // One stack along the bottom, so the joystick, Re-center and the
            // HUD never overlap, however narrow the window.
            .overlay(alignment: .bottom) {
                VStack(spacing: 10) {
                    if model.mode == .joystick {
                        HStack {
                            JoystickPanel()
                            Spacer(minLength: 0)
                        }
                        .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                    if model.canRecenter {
                        RecenterButton()
                            .transition(.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.9)))
                    }
                    if model.hasSession {
                        HUDView()
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .animation(.spring(duration: 0.35, bounce: 0.2), value: model.canRecenter)
                // onGeometryChange, not a preference: Xcode 16's
                // onPreferenceChange takes a @Sendable closure, which can't
                // set @State under Swift 6.
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    bottomPanelsHeight = height
                }
            }
            .overlay(alignment: .top) {
                HStack(alignment: .top, spacing: 12) {
                    SearchBar(search: search)
                        .frame(maxWidth: 430)
                    Spacer(minLength: 12)
                    MapControls()
                }
                .padding(14)
            }
            .overlay {
                if model.setupError != nil {
                    MapScrim { SetupCard() }
                } else if model.shouldShowConnectCard {
                    MapScrim { ConnectCard() }
                } else if dropTargeted {
                    DropHint()
                }
            }
            .animation(.snappy(duration: 0.3), value: model.hasSession)
            .animation(.snappy(duration: 0.3), value: model.mode)
            .animation(.easeOut(duration: 0.25), value: model.shouldShowConnectCard)
            .dropDestination(for: URL.self) { urls, _ in
                // Only files on this Mac: a dragged web link would be fetched on the spot.
                guard let url = urls.first(where: { $0.isFileURL && RouteImporter.supportedExtensions.contains($0.pathExtension.lowercased()) })
                else { return false }
                model.importRoute(from: url)
                return true
            } isTargeted: { dropTargeted = $0 }
            .inspector(isPresented: $model.showInspector) {
                InspectorView()
                    .inspectorColumnWidth(min: 330, ideal: 370, max: 480)
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    ModeSwitcher(mode: $model.mode)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.showInspector.toggle()
                    } label: {
                        Label("Inspector", systemImage: "sidebar.trailing")
                    }
                    .help("Show or hide the inspector (⌥⌘I)")
                }
            }
            .navigationTitle(model.activeDevice?.deviceName ?? "AnyWhere")
            .navigationSubtitle(subtitle)
    }

    private var subtitle: String {
        guard let device = model.activeDevice else { return "No iPhone connected" }
        if model.hasSession { return model.statusDisplay.title }
        return device.versionLine
    }

    private var mapLayer: some View {
        MapPicker(
            pins: model.mapPins,
            route: model.displayedRoute,
            travelledFraction: model.travelledFraction,
            isPlaying: model.activity == .routing,
            device: model.deviceMarker,
            style: prefs.mapStyle,
            focus: model.mapFocus,
            follow: model.isFollowingDevice && model.session != nil,
            // The search bar and map controls at the top, the panels at the bottom.
            coveredInsets: NSEdgeInsets(top: 70, left: 0, bottom: bottomPanelsHeight, right: 0),
            roadMarkers: model.roadMarkers,
            contextActions: [.teleportHere, .setTarget, .addWaypoint, .joystickHere, .addFavorite, .copyCoordinates],
            blockedContextActions: model.blockedMapActions,
            onClick: { model.mapClicked($0) },
            onDragPin: { id, point in model.pinDragged(id, to: point) },
            onContextAction: { action, point in model.performContextAction(action, at: point) },
            onCameraChange: { center, span, heading in
                if abs(model.mapHeading - heading) > 0.01 { model.mapHeading = heading }
                search.setRegion(center: center, spanDegrees: min(max(span * 2, 0.2), 40))
            },
            onStopFollowing: { model.stopFollowingDevice() }
        )
    }
}

/// Teleport · Route · Joystick, with a sliding gradient selection.
struct ModeSwitcher: View {
    @Binding var mode: AppModel.Mode
    @Namespace private var selection

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppModel.Mode.allCases) { item in
                let selected = item == mode
                Button {
                    withAnimation(.snappy(duration: 0.28)) { mode = item }
                } label: {
                    Label(item.label, systemImage: item.symbolName)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .labelStyle(.titleAndIcon)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 5)
                        .foregroundStyle(selected ? Color.white : Color.secondary)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(Brand.gradient)
                                    .shadow(color: Brand.indigo.opacity(0.35), radius: 4, y: 1)
                                    .matchedGeometryEffect(id: "selection", in: selection)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(help(for: item))
                .accessibilityLabel(item.label)
                .accessibilityHint(help(for: item))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
    }

    private func help(for item: AppModel.Mode) -> String {
        switch item {
        case .teleport: return "Jump to any place (⌘1)"
        case .route: return "Travel along a route (⌘2)"
        case .joystick: return "Steer live with a joystick (⌘3)"
        }
    }
}

/// Dims the map behind a centred card.
struct MapScrim<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.18)).ignoresSafeArea()
            content
        }
        .transition(.opacity)
    }
}

// MARK: - Search

struct SearchBar: View {
    @Environment(AppModel.self) private var model
    @Bindable var search: PlaceSearch
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Brand.gradient)
                // Short enough for a 13-inch screen with both side panels open.
                TextField("Search or paste coordinates", text: $search.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .focused($focused)
                    .help("A place or an address. You can also paste coordinates, like 37.3349, -122.0090, or a Google Maps or Apple Maps link.")
                    .onSubmit { choose(search.highlighted) }
                    .onKeyPress(.downArrow) {
                        search.moveHighlight(1)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        search.moveHighlight(-1)
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        search.clear()
                        focused = false
                        return .handled
                    }
                if search.isResolving {
                    ProgressView().controlSize(.small)
                } else if !search.query.isEmpty {
                    Button {
                        search.clear()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Clear search")
                } else {
                    Text("⌘F")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                }
            }
            .padding(.horizontal, 13)
            .frame(height: 42)

            if !search.query.isEmpty && !search.suggestions.isEmpty {
                Divider().padding(.horizontal, 8)
                VStack(spacing: 1) {
                    ForEach(Array(search.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                        suggestionRow(suggestion, highlighted: index == search.highlighted)
                            .onTapGesture { choose(index) }
                            .onHover { inside in if inside { search.highlighted = index } }
                            // A tap gesture is not a button to VoiceOver: say so, and what it does.
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { choose(index) }
                    }
                }
                .padding(6)
            }
        }
        .glassPanel(cornerRadius: 14)
        .onChange(of: model.searchFocusRequest) { focused = true }
    }

    private func suggestionRow(_ suggestion: PlaceSearch.Suggestion, highlighted: Bool) -> some View {
        HStack(spacing: 10) {
            IconTile(symbol: suggestion.symbolName,
                     colors: suggestion.symbolName == "star.fill" ? TileColors.yellow
                        : (suggestion.symbolName == "scope" ? TileColors.purple : TileColors.brand),
                     size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(suggestion.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                if !suggestion.subtitle.isEmpty {
                    Text(suggestion.subtitle)
                        .font(.caption)
                        .foregroundStyle(highlighted ? Color.white.opacity(0.85) : Color.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if highlighted {
                Image(systemName: "return")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.8))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .foregroundStyle(highlighted ? Color.white : Color.primary)
        .background {
            if highlighted {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Brand.gradient)
            }
        }
        .contentShape(Rectangle())
    }

    /// Return picks the highlighted suggestion; with no suggestions yet it
    /// searches for the typed text directly, like a classic search field.
    private func choose(_ index: Int) {
        let suggestion = search.suggestions.indices.contains(index) ? search.suggestions[index] : nil
        let typed = search.query
        guard suggestion != nil || !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task {
            var found: PlaceSearch.Place?
            if let suggestion {
                found = await search.resolve(suggestion)
            }
            if found == nil {
                found = await search.search(typed)
            }
            guard let place = found else {
                model.showToast(Toast(symbol: "questionmark.circle.fill", title: "Couldn't locate that place",
                                      subtitle: suggestion?.title ?? typed, style: .warning))
                return
            }
            model.placeChosen(place.point, name: place.name)
            search.clear()
            focused = false
        }
    }
}

// MARK: - Map controls

struct MapControls: View {
    @Environment(AppModel.self) private var model
    @Environment(Preferences.self) private var prefs

    private var following: Bool { model.isFollowingDevice && model.session != nil && model.devicePosition != nil }

    var body: some View {
        @Bindable var prefs = prefs
        VStack(spacing: 6) {
            Menu {
                Picker("Map Style", selection: $prefs.mapStyle) {
                    ForEach(MapStyle.allCases) { style in
                        Label(style.label, systemImage: style.symbolName).tag(style)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: prefs.mapStyle.symbolName)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 32, height: 32)
                    .contentShape(Circle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 32, height: 32)
            .help("Map style")
            .accessibilityLabel("Map style")
            .accessibilityValue(prefs.mapStyle.label)

            Button {
                model.fitMap()
            } label: {
                Image(systemName: "scope")
            }
            .buttonStyle(CircleIconButtonStyle())
            .help("Fit the map to what matters (⌘0)")
            .accessibilityLabel("Fit the map")

            Button {
                if model.isFollowingDevice { model.stopFollowingDevice() } else { model.recenterOnDevice() }
            } label: {
                Image(systemName: following ? "location.fill" : "location")
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(CircleIconButtonStyle(prominent: following))
            .disabled(model.session == nil || model.devicePosition == nil)
            .help(following ? "Following your iPhone. Click to stop (⌘L)"
                            : "Re-center on your iPhone and follow it (⌘L)")
            .accessibilityLabel(following ? "Stop following your iPhone" : "Follow your iPhone")
        }
        .padding(5)
        .glassPanel(cornerRadius: 22)
    }
}

// MARK: - Re-center

/// Brings the map back to the blue dot after you've moved it away.
struct RecenterButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            model.recenterOnDevice()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "location.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Brand.gradient)
                Text("Re-center")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassPanel(cornerRadius: 20)
        .help("Center the map on your iPhone's simulated location and follow it (⌘L)")
    }
}

// MARK: - Banners

struct Banners: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 8) {
            if let device = model.selectedDevice, model.developerModeEnabled == false, model.session == nil {
                banner(icon: "hammer.fill", colors: TileColors.orange,
                       text: "Developer Mode is off on \(device.deviceName).") {
                    Button("Show the Switch") { model.revealDeveloperMode() }
                        .buttonStyle(BrandButtonStyle(kind: .primary, large: false))
                        .help("The Developer Mode switch is hidden on a new iPhone. This makes it appear in the iPhone's Settings ▸ Privacy & Security")
                    Button("How to turn it on") { model.showConnectionHelp = true }
                        .buttonStyle(BrandButtonStyle(kind: .secondary, large: false))
                }
            }
            if model.directionsState == .computing {
                banner(icon: model.travelMode.symbolName, colors: TileColors.brand,
                       text: "Finding a \(model.travelMode.label.lowercased()) route…") {
                    ProgressView().controlSize(.small)
                }
            }
            if let old = model.oldSpoofRemote {
                banner(icon: "iphone.and.arrow.forward", colors: TileColors.orange,
                       text: "\(old.deviceName) has an old AnyWhere app. Update it, or the iPhone-only mode can fail.") {
                    Button("Update It…") { PhoneInstaller.shared.open() }
                        .buttonStyle(BrandButtonStyle(kind: .primary, large: false))
                        .help("Open the releases page to reinstall the newest AnyWhere app on the iPhone")
                }
            }
            switch Updater.shared.state {
            case .available:
                banner(icon: "arrow.down.circle.fill", colors: TileColors.brand, text: "A new version is available.") {
                    if let url = Updater.shared.whatsNewURL {
                        Button("What's New") { NSWorkspace.shared.open(url) }
                            .buttonStyle(BrandButtonStyle(kind: .secondary, large: false))
                    }
                    Button("Update") { Updater.shared.installUpdate() }
                        .buttonStyle(BrandButtonStyle(kind: .primary, large: false))
                }
            case .updating:
                banner(icon: "arrow.down.circle.fill", colors: TileColors.brand,
                       text: "Updating. This takes a few minutes, then the app restarts.") {
                    ProgressView().controlSize(.small)
                }
            case .failed(let message):
                banner(icon: "exclamationmark.triangle.fill", colors: TileColors.orange, text: message) {
                    Button("Show Log") { Updater.shared.revealLog() }
                        .buttonStyle(BrandButtonStyle(kind: .secondary, large: false))
                }
            default:
                EmptyView()
            }
            if model.hasPendingRouteChange {
                banner(icon: "arrow.triangle.2.circlepath", colors: TileColors.brand, text: "You edited the route.") {
                    Button("Apply Changes") { model.applyRouteChanges() }
                        .buttonStyle(BrandButtonStyle(kind: .primary, large: false))
                }
            }
        }
    }

    private func banner<Accessory: View>(icon: String, colors: [Color], text: String,
                                         @ViewBuilder accessory: () -> Accessory) -> some View {
        HStack(spacing: 10) {
            IconTile(symbol: icon, colors: colors, size: 24)
            Text(text).font(.system(size: 13, weight: .medium))
            accessory()
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 7)
        .glassPanel(cornerRadius: 22)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

struct DropHint: View {
    var body: some View {
        VStack(spacing: 12) {
            IconTile(symbol: "square.and.arrow.down.fill", size: 56)
            Text("Drop to import the route").font(Brand.title(18))
            Text("GPX or KML — tracks, routes or waypoints").font(.callout).foregroundStyle(.secondary)
        }
        .padding(32)
        .glassPanel(cornerRadius: 22)
        .allowsHitTesting(false)
    }
}

// MARK: - Connect card

/// Shown over the map until an iPhone appears.
struct ConnectCard: View {
    @Environment(AppModel.self) private var model
    @State private var animate = false

    var body: some View {
        VStack(spacing: 20) {
            HStack(spacing: 16) {
                IconTile(symbol: "laptopcomputer", colors: TileColors.gray, size: 58)
                HStack(spacing: 7) {
                    ForEach(0..<5) { i in
                        Circle()
                            .fill(Brand.gradient)
                            .frame(width: 7, height: 7)
                            .opacity(animate ? 1 : 0.2)
                            .scaleEffect(animate ? 1 : 0.6)
                            .animation(.easeInOut(duration: 0.7).repeatForever().delay(Double(i) * 0.14), value: animate)
                    }
                }
                IconTile(symbol: "iphone", colors: TileColors.brand, size: 58)
            }
            VStack(spacing: 6) {
                // If the helper itself can't list iPhones, the cable is not the thing to check.
                Text(model.deviceListError == nil ? "Connect your iPhone" : "Can't look for iPhones").font(Brand.title(24))
                Text(LocalizedStringKey(model.deviceListError == nil
                     ? "Plug it into this Mac with a USB cable, unlock it and tap **Trust**. It appears here automatically."
                     : "The helper tool didn't answer. Install it again below, then plug in your iPhone."))
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 12) {
                ForEach(model.setupChecks) { SetupCheckRow(check: $0) }
            }
            .padding(16)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            HStack {
                Button("Setup help") { model.showConnectionHelp = true }
                    .buttonStyle(BrandButtonStyle(kind: .secondary, large: false))
                Spacer()
                Button("Plan without a device") { model.connectCardDismissed = true }
                    .buttonStyle(BrandButtonStyle(kind: .primary, large: false))
            }
        }
        .padding(28)
        .frame(width: 470)
        .glassPanel(cornerRadius: 24)
        .onAppear { animate = true }
    }
}

// MARK: - Setup card

/// Shown over the map when pymobiledevice3 isn't installed (or is broken).
struct SetupCard: View {
    @Environment(AppModel.self) private var model
    @State private var showTerminal = false

    private var installer: HelperInstaller { HelperInstaller.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                IconTile(symbol: "wrench.and.screwdriver.fill", colors: TileColors.orange, size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text("One more thing to install").font(Brand.title(20))
                    Text("The app talks to your iPhone through a free helper tool called pymobiledevice3. Installing it takes about a minute.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            status

            HStack {
                Button("Choose the Helper…") { model.choosePymobiledevice3() }
                    .buttonStyle(BrandButtonStyle(kind: .secondary, large: false))
                    .help("Already installed it yourself? Pick the pymobiledevice3 program.")
                Spacer()
                primaryButton
            }

            DisclosureGroup("Use Terminal instead", isExpanded: $showTerminal) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Paste this into Terminal, then click Check Again:").font(.caption).foregroundStyle(.secondary)
                    command("curl -fsSL https://raw.githubusercontent.com/renyifan2009-hash/iOS-GPS-Spoofer-V1.2.3/main/install.sh | bash")
                    Button("Check Again") {
                        model.resolveTool()
                        Task { await model.refresh() }
                    }
                    .buttonStyle(BrandButtonStyle(kind: .secondary, large: false))
                }
                .padding(.top, 6)
            }
            .font(.caption)
        }
        .padding(26)
        .frame(width: 500)
        .glassPanel(cornerRadius: 22)
    }

    @ViewBuilder
    private var status: some View {
        switch installer.phase {
        case .working(let step):
            HStack(alignment: .top, spacing: 10) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(step).font(.callout.weight(.medium))
                    if !installer.detail.isEmpty {
                        Text(installer.detail).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
            }
        case .needsDeveloperTools:
            Label("This Mac needs Apple's Command Line Tools first. They're free and include Python. Click Install Developer Tools, follow Apple's installer, then click Install again.",
                  systemImage: "info.circle.fill")
                .font(.callout).foregroundStyle(Brand.warningText)
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label("That didn't work.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.medium)).foregroundStyle(Brand.dangerText)
                Text(message).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(6)
            }
        case .idle, .finished:
            if let error = model.setupError, model.pmd == nil, !error.contains("could not find") {
                DisclosureGroup("What went wrong") {
                    Text(error).font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption)
            }
        }
    }

    @ViewBuilder
    private var primaryButton: some View {
        if case .needsDeveloperTools = installer.phase {
            Button("Install Developer Tools") { installer.installDeveloperTools() }
                .buttonStyle(BrandButtonStyle(kind: .primary, large: false))
                .keyboardShortcut(.defaultAction)
        } else {
            Button {
                installer.install()
            } label: {
                Label(installer.isWorking ? "Installing…" : (isRetry ? "Try Again" : "Install"),
                      systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(BrandButtonStyle(kind: .primary, large: false))
            .keyboardShortcut(.defaultAction)
            .disabled(installer.isWorking)
        }
    }

    private var isRetry: Bool {
        if case .failed = installer.phase { return true }
        return false
    }

    private func command(_ text: String) -> some View {
        HStack {
            Text("$").foregroundStyle(.tertiary)
            Text(text).textSelection(.enabled)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                model.showToast(Toast(symbol: "doc.on.doc.fill", title: "Copied", subtitle: text, style: .info))
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy")
        }
        .font(.system(size: 12.5, design: .monospaced))
        .padding(10)
        .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .foregroundStyle(Color.white)
    }
}
