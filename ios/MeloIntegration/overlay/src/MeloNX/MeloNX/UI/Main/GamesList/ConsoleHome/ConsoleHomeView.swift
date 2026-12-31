//
//  ConsoleHomeView.swift
//  MeloNX
//
//  Ryu integration: a console-style home screen. One row of large game tiles
//  with the selected title above it, a dock of round buttons and a controller
//  hint bar, with a gliding cursor, a launch zoom and an Options panel that a
//  controller can drive. Settings > Console Home switches back to the classic
//  Library and Settings tabs.
//

import SwiftUI
import UIKit
import Combine
import Network
import AudioToolbox
import UniformTypeIdentifiers

extension GamesListView {
    /// The console home, sharing the library's sheets, per-game menu and delete action.
    var consoleHomeScreen: some View {
        ConsoleHomeView(activeSheet: $activeSheet, controllerEditor: $controllerEditor,
                        deleteGame: { deleteGame(game: $0) }) { game in
            gameContextMenu(for: game)
        }
    }
}

// MARK: - Home screen

struct ConsoleHomeView<GameMenu: View>: View {
    @Binding var activeSheet: ActiveSheet?
    @Binding var controllerEditor: GameInfo?
    let deleteGame: (GameInfo) -> Void
    let gameMenu: (GameInfo) -> GameMenu

    @EnvironmentObject private var ryujinxController: RyujinxController
    @ObservedObject private var controllers = ControllerManager.shared
    @ObservedObject private var status = ConsoleStatusModel.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Held in @State while the home is on screen (each cursor step would otherwise write UserDefaults and
    /// refresh every settings observer); saved when the home disappears and by ConsoleRecents at launch.
    @State private var selectionKey = UserDefaults.standard.string(forKey: ConsoleRecents.selectionDefaultsKey) ?? ""
    @State private var focus: ConsoleHomeFocus = .tiles
    @State private var panel: ConsolePanel?
    @State private var panelFocus = 0
    /// A console page drawn over the home (Settings, All Games, Profiles, Game Info, Game Settings).
    @State private var page: ConsoleHomePage?
    @State private var importing = false
    @State private var avatar: UIImage?
    @State private var profileName = ""
    @State private var appeared = false
    @State private var launchingKey: String?
    @Namespace private var cursorSpace

    @State private var edgeBump = 0
    @State private var bumpDirection: CGFloat = 1
    @State private var launchTick = 0
    @AppStorage("consoleHomeSounds") private var menuSounds = true
    /// Whether JIT is active for this app session; the JIT dock button is drawn filled while it is.
    @State private var jitReady = false
    /// The JIT button asked the enabler for JIT and the answer is not in yet.
    @State private var jitRequestedHere = false
    /// Whether LocalDevVPN's tunnel is up; the VPN dock button is drawn filled while it is.
    @State private var vpnUp = false
    /// The Shortcuts app could not be opened (it was removed); the VPN panel says so.
    @State private var shortcutsMissing = false
    @AppStorage(LocalDevVPNLink.setUpDefaultsKey) private var vpnShortcutSetUp = false
    /// The optional user picker appears over the home. Only the first home
    /// of the launch can get true: shouldShow() answers once per process (this initial value is
    /// re-evaluated on every init of the view, and every home after a game is a new view).
    @State private var showingStartup = ConsoleStartup.shouldShow()

    /// The cursor's quick, lightly damped glide between tiles and dock buttons.
    private var cursorSpring: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.22, dampingFraction: 0.88)
    }

    private func entry(_ delay: Double = 0) -> Animation {
        reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.35, dampingFraction: 0.9).delay(delay)
    }

    /// The row shows the most recently played games first (up to 12); View More lists everything.
    private var rowItems: [ConsoleRowItem] {
        let games = ConsoleRecents.ordered(ryujinxController.games)
        var items: [ConsoleRowItem] = games.prefix(ConsoleRecents.rowLimit).map { ConsoleRowItem.game($0) }
        items.append(.addGame)
        if !games.isEmpty { items.append(.viewMore) }
        return items
    }

    private func selectedIndex(in items: [ConsoleRowItem]) -> Int {
        items.firstIndex { $0.key == selectionKey } ?? 0
    }

    private var selectedItem: ConsoleRowItem {
        let items = rowItems
        return items[selectedIndex(in: items)]
    }

    private var selectedGame: GameInfo? {
        if case .game(let game) = selectedItem { return game }
        return nil
    }

    private var isActive: Bool {
        activeSheet == nil && controllerEditor == nil && page == nil && panel == nil
            && !importing && launchingKey == nil && !showingStartup
    }

    /// One value for "the cursor moved", so a tap that changes both focus and selection ticks once.
    private var cursorSignature: String {
        switch focus {
        case .avatar: "avatar"
        case .tiles: "tiles|\(selectionKey)"
        case .dock(let index): "dock|\(index)"
        }
    }

    private var cursorSound: ConsoleSound {
        switch focus {
        case .avatar: return .avatar
        case .tiles: return .tile
        case .dock: return .dock
        }
    }

    var body: some View {
        GeometryReader { geo in
            let metrics = ConsoleMetrics(size: geo.size)
            // The status bar is hidden, so the top inset is often zero while the home indicator keeps a
            // bottom inset. Pad both ends to the larger one so the top and bottom margins match.
            let edge = max(geo.safeAreaInsets.top, geo.safeAreaInsets.bottom, 10)

            VStack(spacing: 0) {
                topBar(metrics)
                    .frame(minHeight: 40)
                    .padding(.horizontal, metrics.barInset)
                    .padding(.top, edge - geo.safeAreaInsets.top)
                    .opacity(appeared ? 1 : 0)
                    .animation(entry(), value: appeared)

                Spacer(minLength: 0)

                tileRow(metrics)

                Spacer(minLength: 6)

                dock(metrics)
                    .offset(y: appeared || reduceMotion ? 0 : 36)
                    .opacity(appeared ? 1 : 0)
                    .animation(entry(0.12), value: appeared)

                hintBar(metrics)
                    .padding(.horizontal, metrics.barInset)
                    .padding(.bottom, edge - geo.safeAreaInsets.bottom)
                    .opacity(appeared ? 1 : 0)
                    .animation(entry(0.18), value: appeared)
            }
        }
        .background(palette.background.ignoresSafeArea())
        .allowsHitTesting(page == nil && panel == nil)
        .accessibilityHidden(page != nil || showingStartup)
        .overlay { pageLayer }
        .overlay {
            if let panel {
                ConsolePanelView(title: panelTitle(panel), subtitle: panelSubtitle(panel),
                                 actions: panelActions(panel), focus: $panelFocus,
                                 palette: palette, cursorSpring: cursorSpring) {
                    closePanel()
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .overlay {
            // Match the loading screen through the launch fade.
            palette.background
                .ignoresSafeArea()
                .opacity(launchingKey == nil ? 0 : 1)
                .allowsHitTesting(launchingKey != nil)
        }
        .overlay {
            if showingStartup {
                ConsoleStartupView(palette: palette) { userChanged in
                    showingStartup = false
                    if userChanged { loadProfile() }
                    appeared = true
                }
            }
        }
        // System notifications draw over pages and panels; they wait while a UIKit sheet, the launch
        // zoom or the user picker is up, and the host clears them when a game starts.
        .overlay {
            ConsoleToastHost(palette: palette,
                             visible: launchingKey == nil && activeSheet == nil && controllerEditor == nil
                                 && !showingStartup)
        }
        .modifier(ConsoleScreenSpace(background: launchingKey == nil ? palette.background : .black,
                                     guideColor: page == .settings ? palette.title : nil))
        .consoleSystemNotifications(active: launchingKey == nil && !showingStartup,
                                    jitReady: jitReady, vpnUp: vpnUp)
        .fontDesign(.rounded)
        .statusBarHidden(true)
        .sensoryFeedback(.selection, trigger: cursorSignature)
        .sensoryFeedback(.selection, trigger: panelFocus)
        .sensoryFeedback(.impact(weight: .light), trigger: edgeBump)
        .sensoryFeedback(.impact(weight: .medium), trigger: launchTick)
        .onChange(of: cursorSignature) { _, _ in ConsoleSounds.tick(cursorSound, enabled: menuSounds) }
        .onChange(of: panelFocus) { _, _ in ConsoleSounds.tick(enabled: menuSounds) }
        // Update/DLC/Mod Manager and the layout editor are dismissed outside this view.
        .onChange(of: activeSheet == nil && controllerEditor == nil) { _, closed in
            if closed { ConsoleSounds.play(.close) }
        }
        .consoleInputHost(homeActive: isActive) { navigate($0) }
        .onAppear {
            loadProfile()
            launchingKey = nil
            // With the start-up screen up, the home's entry animation plays as it ends instead.
            if !showingStartup { appeared = true }
        }
        .onDisappear {
            // A launch has just recorded the played game as the selection; keep that one.
            guard Date().timeIntervalSince(ConsoleRecents.lastStamp) > 3 else { return }
            UserDefaults.standard.set(selectionKey, forKey: ConsoleRecents.selectionDefaultsKey)
        }
        .onChange(of: isActive) { _, active in
            if active { loadProfile() }
        }
        // The app uses the UIKit lifecycle, so SwiftUI's scenePhase is not relied on: the loop simply
        // pauses while the app is suspended (e.g. in the JIT enabler) and checks again on return.
        .task(id: isActive) { await watchJIT() }
        .task(id: isActive) { await watchVPN() }
    }

    // MARK: VPN

    /// Follows the tunnel both ways (it can be switched off in LocalDevVPN or Settings at any time).
    private func watchVPN() async {
        guard isActive else { return }
        // The interface probe can miss a working tunnel. Keep status updates
        // passive so a negative probe never interrupts navigation.
        while !Task.isCancelled {
            let up = LocalDevVPNLink.isConnected()
            if up != vpnUp {
                withAnimation(.easeInOut(duration: 0.25)) { vpnUp = up }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func startVPN() {
        guard vpnShortcutSetUp, !vpnUp else {
            openPanel(.vpn)
            return
        }
        runVPNShortcut()
    }

    private func runVPNShortcut() {
        ConsoleSounds.play(.select)
        LocalDevVPNLink.runShortcut { opened in
            shortcutsMissing = !opened
            if opened {
                vpnShortcutSetUp = true
            } else {
                openPanel(.vpn, sound: .error)
            }
        }
    }

    private func openShortcutsApp() {
        ConsoleSounds.play(.select)
        LocalDevVPNLink.openShortcutsApp { opened in
            shortcutsMissing = !opened
            if !opened { openPanel(.vpn, sound: .error) }
        }
    }

    // MARK: JIT

    /// Polls until JIT becomes active, the same check the JIT launch page uses. Once active it stays active
    /// for the rest of the app session, so the loop ends there.
    private func watchJIT() async {
        guard isActive else { return }
        var checks = 0
        while !Task.isCancelled {
            let ready = jitEnabled()
            if ready != jitReady {
                withAnimation(.easeInOut(duration: 0.25)) { jitReady = ready }
            }
            if ready {
                jitRequestedHere = false
                return
            }
            // Count only foreground checks made since the button asked, so neither a long-open home nor
            // the trip to the enabler counts against it.
            let foreground = UIApplication.shared.applicationState == .active
            checks = jitRequestedHere && foreground ? checks + 1 : 0
            // Still no JIT 5 seconds after asking (the enabler is missing, or came back without JIT):
            // forget the request, so the next game launch asks again by itself, and say so.
            if jitRequestedHere && checks >= 5 {
                jitRequestedHere = false
                jitSessionState.activationFailed()
                if isActive { openPanel(.jit, sound: .error) }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private var jitProvider: JITProvider {
        NativeSettingsManager.shared.jitProvider(JITProvider.stikdebug).value
    }

    private func enableJIT() {
        guard !jitReady, jitEnabled() == false else {
            withAnimation(.easeInOut(duration: 0.25)) { jitReady = true }
            openPanel(.jit)
            return
        }
        if jitProvider == .disabled {
            openPanel(.jit, sound: .error)
        } else {
            ConsoleSounds.play(.select)
            jitRequestedHere = true
            EnableJIT.enableJIT(jitProvider, explicitRetry: true)
        }
    }

    private func dockTitle(_ item: ConsoleDockItem) -> String {
        switch item {
        case .jit: jitReady ? "JIT Active" : "Enable JIT"
        case .vpn: vpnUp ? "LocalDevVPN Connected" : "Start LocalDevVPN"
        default: item.title
        }
    }

    // MARK: Pages

    /// Pages are drawn inside the home's own hierarchy rather than as UIKit sheets, so the
    /// controller keeps working in them and after they close.
    @ViewBuilder
    private var pageLayer: some View {
        if let page {
            pageView(page)
                .transition(ConsoleMotion.pageTransition(reduceMotion: reduceMotion))
                .zIndex(1)
        }
    }

    @ViewBuilder
    private func pageView(_ page: ConsoleHomePage) -> some View {
        switch page {
        case .settings:
            ConsoleSettingsView(scope: .global) { leavePage() }
        case .controllers:
            ConsoleSettingsView(scope: .global, controllersOnly: true) { leavePage() }
        case .gameSettings(let game):
            ConsoleSettingsView(scope: .game(game)) { leavePage() }
        case .library:
            libraryScreen
        case .profiles:
            ConsoleProfilesView {
                leavePage()
                loadProfile()
            }
        case .gameInfo(let game):
            ConsoleGameInfoView(game: game,
                                onStart: { startFromPage(game) },
                                onSettings: { openPage(.gameSettings(game)) },
                                onClose: { leavePage() })
        }
    }

    private func openPage(_ newPage: ConsoleHomePage) {
        // With no title ID the native setting keys would collide with global preferences.
        if case .gameSettings(let game) = newPage, game.titleId.isEmpty || game.titleId == "0" {
            openPanel(.missingTitleID, sound: .error)
            return
        }
        switch newPage {
        case .library: ConsoleSounds.play(.library)
        case .profiles: ConsoleSounds.play(.profiles)
        case .controllers: ConsoleSounds.play(.controllers)
        case .settings, .gameSettings: ConsoleSounds.play(.settings)
        case .gameInfo: ConsoleSounds.play(.select)
        }
        withAnimation(ConsoleMotion.page(reduceMotion: reduceMotion)) { page = newPage }
    }

    /// B / Back on a page: back to the home.
    private func leavePage() {
        ConsoleSounds.play(.back)
        closePage()
    }

    /// Start chosen on a page: the chime plays now, the game starts once the page has closed.
    private func startFromPage(_ game: GameInfo) {
        ConsoleSounds.play(.launch)
        closePage { launch(game, key: nil, chime: false) }
    }

    /// Closes the page; `action` runs once the home is listening to the controller again.
    private func closePage(then action: (() -> Void)? = nil) {
        withAnimation(ConsoleMotion.page(reduceMotion: reduceMotion)) { page = nil }
        guard let action else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            action()
        }
    }

    private var palette: ConsolePalette { ConsolePalette(colorScheme) }

    // MARK: Top bar

    private func topBar(_ metrics: ConsoleMetrics) -> some View {
        HStack(spacing: 14) {
            Button {
                openPage(.profiles)
            } label: {
                ConsoleAvatar(image: avatar, side: metrics.avatar, palette: palette)
                    .overlay {
                        if focus == .avatar {
                            ConsoleSelectionRing(cornerRadius: metrics.avatar / 2 + 4, width: 3)
                                .padding(-4)
                                .matchedGeometryEffect(id: "console-cursor", in: cursorSpace)
                        }
                    }
                    .scaleEffect(focus == .avatar ? 1.06 : 1)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(profileName.isEmpty ? "Profiles" : "Profile: \(profileName)")

            Spacer()

            if ryujinxController.isJITEnabled {
                Circle()
                    .fill(checkAppEntitlement("com.apple.developer.kernel.increased-memory-limit") ? Color.green : Color.orange)
                    .frame(width: 9, height: 9)
                    .accessibilityLabel("JIT enabled")
            }

            TimelineView(.everyMinute) { context in
                Text(context.date, format: .dateTime.hour().minute())
                    .font(.system(size: metrics.statusFont, weight: .medium).monospacedDigit())
            }

            if status.isOnline {
                Image(systemName: status.isOnWiFi ? "wifi" : "antenna.radiowaves.left.and.right")
                    .font(.system(size: metrics.statusFont, weight: .semibold))
            }

            if let battery = status.batterySymbol {
                Image(systemName: battery)
                    .font(.system(size: metrics.statusFont + 2))
                    .accessibilityLabel("Battery \(Int(status.batteryLevel * 100)) percent")
            }
        }
        .foregroundStyle(palette.ink)
    }

    // MARK: Game row

    private func tileRow(_ metrics: ConsoleMetrics) -> some View {
        let items = rowItems
        let selected = selectedIndex(in: items)
        let direction = bumpDirection
        let tileSide = metrics.tile

        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .bottom, spacing: metrics.tileSpacing) {
                    ForEach(Array(items.enumerated()), id: \.element.key) { index, item in
                        tile(for: item, selected: index == selected, metrics: metrics)
                            .offset(x: appeared || reduceMotion ? 0 : metrics.tile * 0.5)
                            .opacity(appeared ? 1 : 0)
                            .animation(entry(0.04 + Double(min(index, 10)) * 0.03), value: appeared)
                            .zIndex(item.key == launchingKey ? 1 : 0)
                            .id(item.key)
                    }
                }
                .padding(.horizontal, metrics.rowInset)
                .padding(.vertical, 12)
                // The row nudges and springs back at either end instead of wrapping round.
                .keyframeAnimator(initialValue: CGFloat(0), trigger: edgeBump) { content, x in
                    content.offset(x: x * direction)
                } keyframes: { _ in
                    KeyframeTrack {
                        CubicKeyframe(6, duration: 0.06)
                        SpringKeyframe(0, duration: 0.2, spring: .smooth)
                    }
                }
            }
            .scrollClipDisabled()
            .onAppear {
                proxy.scrollTo(items[selected].key, anchor: .center)
            }
            // Follows the resolved index, so it also scrolls when the library finishes loading.
            .onChange(of: selected) { _, index in
                let key = items.indices.contains(index) ? items[index].key : items[0].key
                withAnimation(.easeOut(duration: 0.22)) { proxy.scrollTo(key) }
            }
            // Rotation, Split View or Stage Manager resizes the tiles; keep the cursor in view.
            .onChange(of: tileSide) { _, _ in
                proxy.scrollTo(items[selected].key, anchor: .center)
            }
        }
    }

    /// First tap moves the cursor, a tap on the selected tile starts it, a long press opens Options.
    private func tile(for item: ConsoleRowItem, selected: Bool, metrics: ConsoleMetrics) -> some View {
        ConsoleTile(item: item, side: metrics.tile, selected: selected,
                    showsRing: selected && focus == .tiles, launching: item.key == launchingKey,
                    animated: !reduceMotion, cursorSpace: cursorSpace, palette: palette)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(cursorSpring) {
                    focus = .tiles
                    if !selected { selectionKey = item.key }
                }
                if selected { activate(item) }
            }
            .onLongPressGesture(minimumDuration: 0.4) {
                guard case .game(let game) = item else { return }
                withAnimation(cursorSpring) {
                    focus = .tiles
                    selectionKey = item.key
                }
                openPanel(.options(game))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.title)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint(selected ? "Opens it" : "Selects it")
            .accessibilityAction(named: "Options") {
                if case .game(let game) = item { openPanel(.options(game)) }
            }
    }

    // MARK: Library (View More)

    private var libraryScreen: some View {
        ConsoleLibraryView(games: ryujinxController.games, palette: palette, animated: !reduceMotion,
                           cursorSpring: cursorSpring,
                           onStart: { game in startFromPage(game) },
                           onOptions: { game in
                               // The panel opens after the page closes; its sound plays now.
                               ConsoleSounds.play(.open)
                               closePage {
                                   selectionKey = ConsoleRowItem.game(game).key
                                   openPanel(.options(game), sound: nil)
                               }
                           },
                           onClose: { leavePage() })
    }

    // MARK: Dock

    private func dock(_ metrics: ConsoleMetrics) -> some View {
        let items = ConsoleDockItem.allCases
        let button = metrics.dockButton(count: items.count)
        let capsule = HStack(spacing: button * 0.22) {
            ForEach(Array(items.enumerated()), id: \.element) { index, item in
                Button {
                    withAnimation(cursorSpring) { focus = .dock(index) }
                    perform(item)
                } label: {
                    ConsoleDockButton(item: item, side: button, focused: focus == .dock(index),
                                      filled: item.isFeatured || (item == .jit && jitReady) || (item == .vpn && vpnUp),
                                      busy: item == .system && ryujinxController.firmwareInstallState.isInstalling,
                                      cursorSpace: cursorSpace, palette: palette)
                }
                .buttonStyle(ConsolePressStyle())
                .accessibilityLabel(dockTitle(item))
            }
        }
        .padding(.horizontal, button * 0.32)
        .padding(.vertical, button * 0.2)
        .background(Capsule().fill(palette.dock))
        .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.06), radius: 8, y: 2)

        return VStack(spacing: 6) {
            Text(focusedDockTitle ?? " ")
                .font(.system(size: metrics.hintFont, weight: .medium))
                .foregroundStyle(palette.ink)
                .opacity(focusedDockTitle == nil ? 0 : 1)

            // Narrow screens (iPhone portrait) scroll the dock rather than shrinking its buttons.
            ViewThatFits(in: .horizontal) {
                capsule
                ScrollView(.horizontal, showsIndicators: false) {
                    capsule.padding(.horizontal, 12).padding(.vertical, 8)
                }
                .scrollClipDisabled()
            }
        }
    }

    private var focusedDockTitle: String? {
        guard case .dock(let index) = focus, ConsoleDockItem.allCases.indices.contains(index) else { return nil }
        return dockTitle(ConsoleDockItem.allCases[index])
    }

    // MARK: Hint bar

    private func hintBar(_ metrics: ConsoleMetrics) -> some View {
        HStack(spacing: 18) {
            Image(systemName: controllers.hasPhysicalController ? "gamecontroller.fill" : handheldSymbol)
                .font(.system(size: metrics.hintFont + 4))
                .accessibilityLabel(controllers.hasPhysicalController ? "Controller connected" : "Touch controls")

            Spacer()

            ForEach(homeHints) { hint in
                Button { navigate(hint.event) } label: {
                    ConsoleHint(hint.event, symbol: hint.symbol, text: hint.title, size: metrics.hintFont)
                        .frame(minHeight: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .foregroundStyle(palette.ink)
    }

    private var homeHints: [ConsoleHintItem] {
        switch focus {
        case .avatar:
            return [.back(), .ok("Profiles")]
        case .dock(let index):
            switch ConsoleDockItem.allCases[index] {
            case .addGame: return [.back(), .ok("Add")]
            case .jit: return [.back(), .ok(jitReady ? "Details" : "Enable")]
            case .vpn: return [.back(), .ok(vpnUp ? "Details" : (vpnShortcutSetUp ? "Start" : "Set Up"))]
            default: return [.back(), .ok("Open")]
            }
        case .tiles:
            if case .game = selectedItem { return [.options(), .ok("Start")] }
            if case .viewMore = selectedItem { return [.ok("View More")] }
            return [.ok("Add")]
        }
    }

    private var handheldSymbol: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad.landscape" : "iphone.landscape"
    }

    // MARK: Actions

    private func activate(_ item: ConsoleRowItem) {
        guard launchingKey == nil else { return }
        switch item {
        case .addGame:
            perform(.addGame)
        case .viewMore:
            openPage(.library)
        case .game(let game):
            launch(game, key: item.key)
        }
    }

    /// `chime: false` when the caller already played the launch sound (a page closing first).
    private func launch(_ game: GameInfo, key: String?, chime: Bool = true) {
        if chime { ConsoleSounds.play(.launch) }
        launchTick += 1
        guard !reduceMotion, let key else {
            ryujinxController.startGame(game)
            return
        }
        // Zoom the tile and fade to black, then hand over to the emulator.
        withAnimation(.easeIn(duration: 0.28)) { launchingKey = key }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            // Do not start emulation if the app went to the background during the zoom.
            guard UIApplication.shared.applicationState == .active else {
                withAnimation(.easeOut(duration: 0.2)) { launchingKey = nil }
                return
            }
            ryujinxController.startGame(game)
            // If the home screen is still showing (the launch was refused), bring it back.
            try? await Task.sleep(for: .milliseconds(1500))
            withAnimation(.easeOut(duration: 0.25)) { launchingKey = nil }
        }
    }

    private func perform(_ item: ConsoleDockItem) {
        switch item {
        case .addGame:
            importFiles(types: [.nsp, .xci, .item]) { ryujinxController.handleAddingGame(result: $0) }
        case .controllers:
            openPage(.controllers)
        case .vpn:
            startVPN()
        case .jit:
            enableJIT()
        case .system:
            openPanel(.system)
        case .settings:
            openPage(.settings)
        case .reload:
            ConsoleSounds.play(.select)
            ryujinxController.loadGames()
        }
    }

    /// Runs a game file without adding it to the library.
    private func openGameFile() {
        importFiles(types: [.nsp, .xci, .item], picked: .launch) { ryujinxController.handleRunningGame(result: $0) }
    }

    /// The document picker is presented by UIKit, out of SwiftUI's sight; keep controller input
    /// away from the hidden home screen until it reports back (pick, cancel or no presenter).
    /// `picked` is the sound for a chosen file; a cancel plays close, a failure error.
    private func importFiles(types: [UTType], securityScoped: Bool = true, picked: ConsoleSound = .select,
                             completion: @escaping (Result<[URL], Error>) -> Void) {
        ConsoleSounds.play(.open)
        importing = true
        FileImporterManager.shared.importFiles(types: types, securityScoped: securityScoped) { result in
            importing = false
            switch result {
            case .success: ConsoleSounds.play(picked)
            case .failure(let error): ConsoleSounds.play((error as NSError).code == 2 ? .close : .error)
            }
            completion(result)
        }
    }

    private func importFirmware() {
        importFiles(types: [.folder, .zip, .xci], securityScoped: false) {
            ryujinxController.handleFirmwareImport(result: $0)
        }
    }

    // MARK: Options and System panel

    /// `sound`: .error for a panel reporting a failure, nil when the caller already played one.
    private func openPanel(_ newPanel: ConsolePanel, sound: ConsoleSound? = .open) {
        if let sound { ConsoleSounds.play(sound) }
        panelFocus = 0
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { panel = newPanel }
    }

    private func presentSheet(_ sheet: ActiveSheet) {
        ConsoleSounds.play(.open)
        activeSheet = sheet
    }

    /// Silent: ConsolePanelView plays the dismiss sound itself, and also calls this after a choice.
    private func closePanel() {
        withAnimation(.easeOut(duration: 0.18)) { panel = nil }
    }

    private func panelTitle(_ panel: ConsolePanel) -> String {
        switch panel {
        case .missingTitleID: "Game Settings Unavailable"
        case .options(let game): game.titleName
        case .confirmDelete(let game): "Delete \(game.titleName)?"
        case .confirmClearShaders(let game): "Clear \(game.titleName)'s shader cache?"
        case .system: ryujinxController.firmwareInstallState.isInstalling ? "Installing Firmware\u{2026}" : "System"
        case .jit: jitReady ? "JIT Is Active" : (jitProvider == .disabled ? "No JIT Enabler" : "JIT Not Enabled")
        case .vpn: vpnUp ? "LocalDevVPN Is Connected" : (shortcutsMissing ? "Shortcuts Not Found" : "Set Up the VPN Button")
        }
    }

    private func panelSubtitle(_ panel: ConsolePanel) -> String? {
        switch panel {
        case .missingTitleID:
            return "This game has no title ID. It uses the global settings."
        case .options(let game):
            return [game.developer, game.version].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
        case .confirmDelete:
            return "The game file is deleted from its folder, including linked folders. Saves are kept."
        case .confirmClearShaders:
            return "Shaders are rebuilt the next time the game runs, which can stutter at first."
        case .system:
            if ryujinxController.firmwareInstalled { return "Firmware \(ryujinxController.firmwareVersion)" }
            return "No firmware installed"
        case .jit:
            if jitReady { return "Games start straight away without waiting for JIT. It stays active until the app is closed." }
            if jitProvider == .disabled { return "Choose a JIT enabler in Settings > System, or enable JIT manually, then return here." }
            if jitProvider == .trollstore { return "Couldn't get JIT from TrollStore. Check that it is installed, then try again." }
            return "Couldn't get JIT from \(jitProvider.displayName). Check that it is installed and connected (with its VPN on), then try again."
        case .vpn:
            let name = LocalDevVPNLink.shortcutName
            if vpnUp { return "The tunnel is up, so the JIT enabler can reach this device. Turn it off in LocalDevVPN when you are done." }
            if shortcutsMissing { return "The button uses Apple's Shortcuts app, which is not installed. Reinstall Shortcuts from the App Store, then try again." }
            return "iOS only lets apps reach LocalDevVPN through Shortcuts. Once: in the Shortcuts app, make a shortcut named \u{201C}\(name)\u{201D} with LocalDevVPN's Start LocalDevVPN action, then come back and choose Run Shortcut. The VPN then starts without leaving this app."
        }
    }

    private func panelActions(_ panel: ConsolePanel) -> [ConsoleAction] {
        switch panel {
        case .missingTitleID:
            return [ConsoleAction("OK", "checkmark") {}]
        case .options(let game):
            var actions: [ConsoleAction] = [
                ConsoleAction("Start", "play.fill") { launch(game, key: ConsoleRowItem.game(game).key) },
                ConsoleAction("Game Info", "info.circle") { openPage(.gameInfo(game)) },
                ConsoleAction("Game Settings", ryujinxController.hasPerGameConfig(game.titleId) ? "checkmark.circle" : "gearshape") {
                    openPage(.gameSettings(game))
                },
                ConsoleAction("Controller Layout", "formfitting.gamecontroller") {
                    ConsoleSounds.play(.open)
                    controllerEditor = game
                },
                ConsoleAction("Update Manager", "arrow.up.circle") { presentSheet(.update(game: game)) },
                ConsoleAction("DLC Manager", "plus.circle") { presentSheet(.dlc(game: game)) },
                ConsoleAction("Mod Manager", "folder.circle") { presentSheet(.mods(game: game)) },
            ]
            actions += SaveDataType.allCases.map { type in
                ConsoleAction("Open \(type.name)", type.symbol) { ryujinxController.openSaveDirectory(for: game, type: type) }
            }
            actions += [
                ConsoleAction("Clear Shader Cache", "trash", destructive: true, keepsPanel: true) { openPanel(.confirmClearShaders(game)) },
                ConsoleAction("Delete Game", "trash.fill", destructive: true, keepsPanel: true) { openPanel(.confirmDelete(game)) },
            ]
            return actions
        case .confirmDelete(let game):
            return [
                ConsoleAction("Cancel", "xmark", keepsPanel: true) { openPanel(.options(game), sound: .back) },
                ConsoleAction("Delete Game", "trash.fill", destructive: true) { deleteGame(game) },
            ]
        case .confirmClearShaders(let game):
            return [
                ConsoleAction("Cancel", "xmark", keepsPanel: true) { openPanel(.options(game), sound: .back) },
                ConsoleAction("Clear Shader Cache", "trash", destructive: true) {
                    ryujinxController.clearShaderCache(game)
                },
            ]
        case .jit:
            if jitReady { return [ConsoleAction("OK", "checkmark") {}] }
            if jitProvider != .disabled {
                return [
                    ConsoleAction("Try Again", "arrow.clockwise") { enableJIT() },
                    ConsoleAction("Open Settings", "gearshape") { openPage(.settings) },
                    ConsoleAction("Close", "xmark") { ConsoleSounds.play(.close) },
                ]
            }
            return [
                ConsoleAction("Open Settings", "gearshape") { openPage(.settings) },
                ConsoleAction("Close", "xmark") { ConsoleSounds.play(.close) },
            ]
        case .vpn:
            if vpnUp {
                return [
                    ConsoleAction("OK", "checkmark") {},
                    ConsoleAction("Run Shortcut Again", "arrow.clockwise") { runVPNShortcut() },
                ]
            }
            return [
                ConsoleAction(vpnShortcutSetUp ? "Try Again" : "Run Shortcut", "play.fill") { runVPNShortcut() },
                ConsoleAction("Open Shortcuts", "square.stack.3d.up") { openShortcutsApp() },
                ConsoleAction("Close", "xmark") { ConsoleSounds.play(.close) },
            ]
        case .system:
            guard !ryujinxController.firmwareInstallState.isInstalling else {
                return [ConsoleAction("Close", "xmark") { ConsoleSounds.play(.close) }]
            }
            var actions: [ConsoleAction] = []
            if ryujinxController.firmwareInstalled {
                actions.append(ConsoleAction("Launch Avatar Editor", "person.crop.circle") {
                    let applet = GameInfo(containerFolder: URL(string: "none")!, fileType: .item,
                                          fileURL: URL(string: "0x0100000000001009")!, titleName: "Avatar Editor",
                                          titleId: "0", developer: "System", version: ryujinxController.firmwareVersion)
                    ConsoleSounds.play(.launch)
                    ryujinxController.startGame(applet)
                })
                actions.append(ConsoleAction("Update Firmware", "arrow.down.circle") { importFirmware() })
            } else {
                actions.append(ConsoleAction("Install Firmware", "square.and.arrow.down") { importFirmware() })
            }
            actions.append(ConsoleAction("Open Game File", "play.rectangle") { openGameFile() })
            actions.append(ConsoleAction("Show MeloNX Folder", "folder") { URL.documentsDirectory.openInFiles() })
            actions.append(ConsoleAction("Reload Games", "arrow.clockwise") { ryujinxController.loadGames() })
            return actions
        }
    }

    // MARK: Controller navigation

    private func navigate(_ event: MenuNavigation) {
        guard isActive, !ConsoleUIKit.isPresenting else { return }
        let dockCount = ConsoleDockItem.allCases.count
        let items = rowItems
        let selected = selectedIndex(in: items)
        switch (focus, event) {
        case (.tiles, .left):
            if selected == 0 { bump(-1) } else { withAnimation(cursorSpring) { selectionKey = items[selected - 1].key } }
        case (.tiles, .right):
            if selected == items.count - 1 { bump(1) } else { withAnimation(cursorSpring) { selectionKey = items[selected + 1].key } }
        case (.tiles, .up):
            withAnimation(cursorSpring) { focus = .avatar }
        case (.tiles, .down):
            withAnimation(cursorSpring) { focus = .dock(0) }
        case (.avatar, .down):
            withAnimation(cursorSpring) { focus = .tiles }
        case (.avatar, .cancel), (.dock, .cancel):
            // The back sound plays first, so the cursor tick that follows is dropped.
            ConsoleSounds.play(.back)
            withAnimation(cursorSpring) { focus = .tiles }
        case (.avatar, .confirm):
            openPage(.profiles)
        case (.tiles, .confirm):
            activate(items[selected])
        case (.tiles, .options):
            if case .game(let game) = items[selected] { openPanel(.options(game)) } else { ConsoleSounds.play(.bump) }
        case (.dock(let index), .left):
            if index > 0 { withAnimation(cursorSpring) { focus = .dock(index - 1) } } else { ConsoleSounds.play(.bump) }
        case (.dock(let index), .right):
            if index < dockCount - 1 { withAnimation(cursorSpring) { focus = .dock(index + 1) } } else { ConsoleSounds.play(.bump) }
        case (.dock, .up):
            withAnimation(cursorSpring) { focus = .tiles }
        case (.dock(let index), .confirm):
            perform(ConsoleDockItem.allCases[index])
        default:
            // Nothing to do here (avatar left/right/up, B on the row, down from the dock...).
            ConsoleSounds.play(.bump)
        }
    }

    private func bump(_ direction: CGFloat) {
        ConsoleSounds.play(.bump)
        guard !reduceMotion else { return }
        bumpDirection = direction
        edgeBump += 1
    }

    // MARK: Profile

    private func loadProfile() {
        let url = URL.documentsDirectory.appendingPathComponent("system").appendingPathComponent("Profiles.json")
        guard let data = try? Data(contentsOf: url),
              let profiles = try? JSONDecoder().decode(Profiles.self, from: data),
              let current = profiles.profiles.first(where: { $0.user_id == profiles.last_opened }) ?? profiles.profiles.first else {
            avatar = nil
            profileName = ""
            return
        }
        profileName = current.name
        avatar = Data(base64Encoded: current.image ?? "").flatMap(UIImage.init(data:))
    }
}

// MARK: - Model

private enum ConsoleHomeFocus: Hashable {
    /// The profile picture in the top-left corner.
    case avatar
    case tiles
    case dock(Int)
}

enum ConsolePanel {
    case missingTitleID
    case options(GameInfo)
    case confirmDelete(GameInfo)
    case confirmClearShaders(GameInfo)
    case system
    case jit
    case vpn
}

/// Console pages that open over the home screen.
enum ConsoleHomePage: Equatable {
    case settings
    case controllers
    case library
    case profiles
    case gameInfo(GameInfo)
    case gameSettings(GameInfo)
}

struct ConsoleAction: Identifiable {
    let id: String
    let title: String
    let symbol: String?
    let destructive: Bool
    /// Actions that swap to another panel keep it open; the rest close it first.
    let keepsPanel: Bool
    /// Marks the current choice in an option list.
    let checked: Bool
    let run: () -> Void

    init(_ title: String, _ symbol: String?, id: String? = nil, destructive: Bool = false, keepsPanel: Bool = false,
         checked: Bool = false, run: @escaping () -> Void) {
        self.id = id ?? title
        self.title = title
        self.symbol = symbol
        self.destructive = destructive
        self.keepsPanel = keepsPanel
        self.checked = checked
        self.run = run
    }
}

enum ConsoleRowItem {
    case game(GameInfo)
    case addGame
    case viewMore

    var key: String {
        switch self {
        case .game(let game): ConsoleRecents.key(for: game)
        case .addGame: "console-home.add-game"
        case .viewMore: "console-home.view-more"
        }
    }

    var title: String {
        switch self {
        case .game(let game): game.titleName
        case .addGame: "Add Game"
        case .viewMore: "View More"
        }
    }

    /// A neutral format tag shown above game tiles (the file type, not any console marker).
    var badge: String? {
        guard case .game(let game) = self else { return nil }
        let ext = game.fileURL.pathExtension.uppercased()
        return ext.isEmpty ? nil : ext
    }
}

/// Last-played times, so the home row lists the most recent games first.
enum ConsoleRecents {
    static let rowLimit = 12
    static let selectionDefaultsKey = "consoleHomeSelection"
    private static let timesDefaultsKey = "consoleHomeLastPlayed"
    private static let keep = 50
    /// When the last launch was recorded; the home screen does not overwrite that selection as it disappears.
    private(set) static var lastStamp = Date.distantPast

    /// A key that survives reinstalls (the app container path changes): title ID plus file name.
    static func key(for game: GameInfo) -> String {
        "\(game.titleId)|\(game.fileURL.lastPathComponent)"
    }

    /// Called at the start of every launch: moves the game to the front of the row and puts the cursor on it.
    static func stamp(_ game: GameInfo) {
        guard game.titleId != "0" else { return }   // built-in applets such as Mii Maker
        let gameKey = key(for: game)
        var times = UserDefaults.standard.dictionary(forKey: timesDefaultsKey) as? [String: Double] ?? [:]
        times[gameKey] = Date().timeIntervalSince1970
        if times.count > keep {
            let newest = times.sorted { $0.value > $1.value }.prefix(keep)
            times = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        }
        UserDefaults.standard.set(times, forKey: timesDefaultsKey)
        UserDefaults.standard.set(gameKey, forKey: selectionDefaultsKey)
        lastStamp = Date()
    }

    static func ordered(_ games: [GameInfo]) -> [GameInfo] {
        let times = UserDefaults.standard.dictionary(forKey: timesDefaultsKey) as? [String: Double] ?? [:]
        guard !times.isEmpty else { return games }
        return games.enumerated().sorted { lhs, rhs in
            let left = times[key(for: lhs.element)] ?? 0
            let right = times[key(for: rhs.element)] ?? 0
            return left != right ? left > right : lhs.offset < rhs.offset
        }.map(\.element)
    }
}


enum ConsoleDockItem: CaseIterable, Hashable {
    case addGame, controllers, vpn, jit, system, settings, reload

    var title: String {
        switch self {
        case .addGame: "Add Game"
        case .controllers: "Controllers"
        case .vpn: "LocalDevVPN"
        case .jit: "JIT"
        case .system: "System"
        case .settings: "Settings"
        case .reload: "Reload Games"
        }
    }

    var symbol: String {
        switch self {
        case .addGame: "plus"
        case .controllers: "gamecontroller.fill"
        case .vpn: "network.badge.shield.half.filled"
        case .jit: "bolt.fill"
        case .system: "cpu.fill"
        case .settings: "gearshape.fill"
        case .reload: "arrow.clockwise"
        }
    }

    var tint: Color {
        switch self {
        case .addGame: Color(red: 0.90, green: 0.12, blue: 0.16)
        case .controllers: Color(red: 0.55, green: 0.55, blue: 0.58)
        case .vpn: Color(red: 0.22, green: 0.46, blue: 0.95)
        case .jit: Color(red: 0.20, green: 0.70, blue: 0.36)
        case .system: Color(red: 0.12, green: 0.68, blue: 0.80)
        case .settings: Color(red: 0.50, green: 0.50, blue: 0.54)
        case .reload: Color(red: 0.50, green: 0.50, blue: 0.54)
        }
    }

    /// The first button is drawn filled, like a console's featured service.
    var isFeatured: Bool { self == .addGame }
}

/// Sizes derived from the available area, so the same layout works on iPhone and iPad in either orientation.
struct ConsoleMetrics {
    let size: CGSize

    private var isPortrait: Bool { size.height > size.width }

    var tile: CGFloat {
        let raw = isPortrait ? size.width * 0.44 : min(size.height * 0.33, size.width * 0.205)
        return min(max(raw, 96), 340)
    }

    var tileSpacing: CGFloat { tile * 0.075 }
    var rowInset: CGFloat { isPortrait ? 22 : max(30, size.width * 0.07) }
    var barInset: CGFloat { isPortrait ? 18 : max(22, size.width * 0.045) }
    var avatar: CGFloat { min(max(tile * 0.24, 30), 46) }
    var statusFont: CGFloat { min(max(tile * 0.1, 14), 19) }
    var hintFont: CGFloat { min(max(tile * 0.085, 12), 16) }

    /// Shrinks the buttons when the whole dock would not fit across (seven buttons in iPhone portrait).
    /// The capsule is side x (1.22 x count + 0.42) wide: buttons, 0.22 gaps and 0.32 end padding.
    func dockButton(count: Int) -> CGFloat {
        let fit = (size.width - 2 * barInset) / (CGFloat(count) * 1.22 + 0.42)
        return min(max(min(tile * 0.28, fit), 34), 56)
    }
}

struct ConsolePalette {
    /// A game's own settings use another accent, so they are not mistaken for the normal ones.
    static func game(_ scheme: ColorScheme) -> ConsolePalette {
        var palette = ConsolePalette(scheme)
        palette.title = scheme == .dark ? Color(red: 1.0, green: 0.62, blue: 0.30) : Color(red: 0.76, green: 0.33, blue: 0.04)
        return palette
    }

    let background: Color
    let ink: Color
    private(set) var title: Color
    let dock: Color
    let button: Color
    let tilePlaceholder: Color
    let panel: Color
    /// Row cards on settings-style pages, and the same card when the cursor is on it.
    let surface: Color
    let surfaceFocused: Color
    let secondaryInk: Color
    let separator: Color
    let destructive: Color
    let toggleOff: Color

    init(_ scheme: ColorScheme) {
        if scheme == .dark {
            background = Color(red: 0.13, green: 0.13, blue: 0.14)
            ink = Color(white: 0.92)
            title = Color(red: 0.47, green: 0.68, blue: 1.0)
            dock = Color.white.opacity(0.07)
            button = Color(white: 0.24)
            tilePlaceholder = Color(white: 0.22)
            panel = Color(white: 0.19)
            surface = Color(white: 0.19)
            surfaceFocused = Color(white: 0.23)
            secondaryInk = Color(white: 0.64)
            separator = Color.white.opacity(0.10)
            destructive = Color(red: 1.0, green: 0.40, blue: 0.40)
            toggleOff = Color(white: 0.36)
        } else {
            background = Color(red: 0.925, green: 0.925, blue: 0.93)
            ink = Color(white: 0.16)
            title = Color(red: 0.17, green: 0.42, blue: 0.93)
            dock = Color.white.opacity(0.75)
            button = .white
            tilePlaceholder = Color(white: 0.82)
            panel = Color(white: 0.97)
            surface = .white
            surfaceFocused = Color(white: 0.985)
            secondaryInk = Color(white: 0.42)
            separator = Color.black.opacity(0.10)
            destructive = Color(red: 0.86, green: 0.18, blue: 0.20)
            toggleOff = Color(white: 0.78)
        }
    }
}

// MARK: - Pieces

struct ConsoleTile: View {
    let item: ConsoleRowItem
    let side: CGFloat
    let selected: Bool
    let showsRing: Bool
    let launching: Bool
    let animated: Bool
    let cursorSpace: Namespace.ID
    let palette: ConsolePalette

    private var radius: CGFloat { side * 0.10 }

    var body: some View {
        VStack(alignment: .leading, spacing: side * 0.04) {
            Text(item.title)
                .font(.system(size: max(12, side * 0.085), weight: .medium))
                .foregroundStyle(palette.title)
                .lineLimit(1)
                .fixedSize()
                .frame(width: side, alignment: .leading)
                .opacity(selected ? 1 : 0)
                .accessibilityHidden(true)

            if let badge = item.badge {
                Text(badge)
                    .font(.system(size: max(9, side * 0.065), weight: .semibold))
                    .foregroundStyle(palette.ink.opacity(0.75))
                    .padding(.horizontal, 6)
                    .frame(height: max(14, side * 0.11))
                    .background(Capsule().fill(palette.ink.opacity(0.12)))
                    .accessibilityHidden(true)
            }

            artwork
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay {
                    if showsRing {
                        ConsoleSelectionRing(cornerRadius: radius)
                            .matchedGeometryEffect(id: "console-cursor", in: cursorSpace)
                    }
                }
                .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                // A small bounce when the cursor lands on this tile.
                .keyframeAnimator(initialValue: CGFloat(1), trigger: selected) { content, scale in
                    content.scaleEffect(selected && animated ? scale : 1)
                } keyframes: { _ in
                    KeyframeTrack {
                        CubicKeyframe(1.03, duration: 0.08)
                        SpringKeyframe(1.0, duration: 0.18, spring: .smooth)
                    }
                }
                .scaleEffect(launching ? 1.1 : 1)
        }
    }

    @ViewBuilder
    private var artwork: some View {
        switch item {
        case .game(let game):
            if let image = ConsoleIconCache.image(for: game) {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                ZStack {
                    palette.tilePlaceholder
                    VStack(spacing: 8) {
                        Image(systemName: "gamecontroller.fill")
                            .font(.system(size: side * 0.22))
                        Text(game.titleName)
                            .font(.system(size: max(11, side * 0.075), weight: .semibold))
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .padding(.horizontal, 8)
                    }
                    .foregroundStyle(palette.ink.opacity(0.7))
                }
            }
        case .viewMore:
            ZStack {
                palette.tilePlaceholder.opacity(0.7)
                VStack(spacing: 8) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: side * 0.24, weight: .medium))
                    Text("View More")
                        .font(.system(size: max(11, side * 0.08), weight: .semibold))
                }
                .foregroundStyle(palette.ink.opacity(0.65))
            }
        case .addGame:
            ZStack {
                palette.button.opacity(0.6)
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(palette.ink.opacity(0.25), style: StrokeStyle(lineWidth: 2, dash: [7, 6]))
                VStack(spacing: 8) {
                    Image(systemName: "plus")
                        .font(.system(size: side * 0.22, weight: .semibold))
                    Text("Add Game")
                        .font(.system(size: max(11, side * 0.08), weight: .semibold))
                }
                .foregroundStyle(palette.ink.opacity(0.6))
            }
        }
    }
}

/// The cursor: a cyan-to-violet border whose colours flow around it, with a white inner line and a slow glow.
struct ConsoleSelectionRing: View {
    let cornerRadius: CGFloat
    var width: CGFloat = 4

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A blue-weighted rainbow that loops: blues and violets cover most of the ring, warm tones a short arc.
    private static let gradient = Gradient(stops: [
        .init(color: Color(red: 0.25, green: 0.85, blue: 1.0), location: 0.0),
        .init(color: Color(red: 0.30, green: 0.50, blue: 1.0), location: 0.22),
        .init(color: Color(red: 0.42, green: 0.36, blue: 1.0), location: 0.44),
        .init(color: Color(red: 0.70, green: 0.42, blue: 1.0), location: 0.64),
        .init(color: Color(red: 1.0, green: 0.42, blue: 0.78), location: 0.76),
        .init(color: Color(red: 1.0, green: 0.63, blue: 0.25), location: 0.86),
        .init(color: Color(red: 0.25, green: 0.85, blue: 1.0), location: 1.0),
    ])

    var body: some View {
        ZStack {
            // A rotating sweep, cut to the ring's shape: the colour travels round, it does not pulse.
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { time in
                let phase = time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3)
                let angle = Angle.degrees(reduceMotion ? 0 : phase * 120)
                RoundedRectangle(cornerRadius: cornerRadius + width + 2, style: .continuous)
                    .strokeBorder(AngularGradient(gradient: Self.gradient, center: .center, angle: angle),
                                  lineWidth: width)
            }
            .padding(-(width + 2))
            RoundedRectangle(cornerRadius: cornerRadius + 2, style: .continuous)
                .strokeBorder(Color.white, lineWidth: 2)
                .padding(-2)
        }
        .shadow(color: Color(red: 0.30, green: 0.50, blue: 1.0).opacity(0.35), radius: width * 2)
        .allowsHitTesting(false)
    }
}

private struct ConsoleDockButton: View {
    let item: ConsoleDockItem
    let side: CGFloat
    let focused: Bool
    /// Drawn in solid colour: the featured Add Game button, LocalDevVPN while its tunnel is up and JIT while it is active.
    let filled: Bool
    let busy: Bool
    let cursorSpace: Namespace.ID
    let palette: ConsolePalette

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        ZStack {
            Circle()
                .fill(filled ? item.tint : palette.button)
                .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
            if busy {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: item.symbol)
                    .font(.system(size: side * 0.4, weight: .semibold))
                    .foregroundStyle(filled ? Color.white : item.tint)
            }
        }
        .frame(width: side, height: side)
        .opacity(isEnabled ? 1 : 0.4)
        .overlay {
            if focused {
                ConsoleSelectionRing(cornerRadius: side / 2, width: 3)
                    .matchedGeometryEffect(id: "console-cursor", in: cursorSpace)
            }
        }
        .scaleEffect(focused ? 1.05 : 1)
    }
}

/// View More: every game as a grid of console tiles. Touch: tap selects, tap again starts, long press
/// opens Options. Controller: D-pad moves, A starts, + or - opens Options, B returns home.
private struct ConsoleLibraryView: View {
    let games: [GameInfo]
    let palette: ConsolePalette
    let animated: Bool
    let cursorSpring: Animation
    let onStart: (GameInfo) -> Void
    let onOptions: (GameInfo) -> Void
    let onClose: () -> Void

    @State private var focus = 0
    @State private var columns = 1
    @State private var edgeBump = 0
    @Namespace private var cursorSpace

    private var hints: [ConsoleHintItem] {
        games.isEmpty ? [.back()] : [.back(), .options(), .ok("Start")]
    }

    var body: some View {
        ConsolePageChrome(title: "All Games", symbol: "square.grid.2x2.fill",
                          trailing: games.count == 1 ? "1 game" : "\(games.count) games",
                          hints: hints, palette: palette, send: handle) {
            GeometryReader { geo in
                let side = Self.side(for: geo.size)
                let count = Self.columns(for: geo.size)

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: side * 0.14), count: count),
                                  spacing: side * 0.1) {
                            ForEach(Array(games.enumerated()), id: \.element.id) { index, game in
                                ConsoleTile(item: .game(game), side: side, selected: index == focus, showsRing: index == focus,
                                            launching: false, animated: animated, cursorSpace: cursorSpace, palette: palette)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        if index == focus { onStart(game) } else { withAnimation(cursorSpring) { focus = index } }
                                    }
                                    .onLongPressGesture(minimumDuration: 0.4) { onOptions(game) }
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel(game.titleName)
                                    .accessibilityAddTraits(.isButton)
                                    .accessibilityAction(named: "Options") { onOptions(game) }
                                    .id(index)
                            }
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 16)
                    }
                    .scrollClipDisabled()
                    .onChange(of: focus) { _, index in
                        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(index) }
                    }
                }
                .onAppear { columns = count }
                .onChange(of: geo.size) { _, size in columns = Self.columns(for: size) }
            }
        }
        .consoleNavigation { event in handle(event) }
        .sensoryFeedback(.selection, trigger: focus)
        .sensoryFeedback(.impact(weight: .light), trigger: edgeBump)
        .onChange(of: focus) { _, _ in ConsoleSounds.tick(.tile, enabled: ConsoleSounds.isEnabled) }
    }

    private static func side(for size: CGSize) -> CGFloat {
        min(max(size.width / (size.width > size.height ? 7.2 : 3.6), 84), 200)
    }

    private static func columns(for size: CGSize) -> Int {
        let tile = Self.side(for: size)
        return max(1, Int((size.width - 48) / (tile + tile * 0.14)))
    }

    private func move(to index: Int) {
        guard games.indices.contains(index) else {
            ConsoleSounds.play(.bump)
            edgeBump += 1
            return
        }
        withAnimation(cursorSpring) { focus = index }
    }

    private func handle(_ event: MenuNavigation) {
        guard !ConsoleUIKit.isPresenting else { return }
        // onStart, onOptions and onClose play their own sounds (launch, open, back).
        guard !games.isEmpty else {
            if case .cancel = event { onClose() } else { ConsoleSounds.play(.bump) }
            return
        }
        switch event {
        case .left: move(to: focus - 1)
        case .right: move(to: focus + 1)
        case .up: move(to: focus - columns)
        case .down: move(to: focus + columns)
        case .confirm: if games.indices.contains(focus) { onStart(games[focus]) } else { ConsoleSounds.play(.bump) }
        case .options: if games.indices.contains(focus) { onOptions(games[focus]) } else { ConsoleSounds.play(.bump) }
        case .cancel: onClose()
        }
    }
}

/// A centred list of actions over a dimmed home screen. Works with touch and with a controller
/// (up/down to move, confirm to choose, back to close), unlike system alerts.
struct ConsolePanelView: View {
    let title: String
    let subtitle: String?
    let actions: [ConsoleAction]
    @Binding var focus: Int
    let palette: ConsolePalette
    let cursorSpring: Animation
    let close: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .onTapGesture(perform: dismissPanel)

            GeometryReader { geo in
                let layout = PanelLayout(size: geo.size, rows: actions.count, subtitle: subtitle ?? "")
                card(layout)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .consoleNavigation(panel: true) { event in
            guard !ConsoleUIKit.isPresenting else { return }
            switch event {
            case .up:
                if focus > 0 { withAnimation(cursorSpring) { focus -= 1 } } else { ConsoleSounds.play(.bump) }
            case .down:
                if focus < actions.count - 1 { withAnimation(cursorSpring) { focus += 1 } } else { ConsoleSounds.play(.bump) }
            case .confirm: if actions.indices.contains(focus) { choose(actions[focus]) }
            case .cancel, .options: dismissPanel()
            case .left, .right: ConsoleSounds.play(.bump)
            }
        }
    }

    /// Sizes from the space the panel has, like the rest of the home: larger type and rows on iPad, and on
    /// a short screen (iPhone landscape) the rows tighten so the whole list fits before it has to scroll.
    /// Not `Layout`, which would shadow SwiftUI's Layout protocol inside this view.
    private struct PanelLayout {
        let scale: CGFloat
        /// One row's pitch: the row itself plus the 4 * scale spacing under it.
        let rowHeight: CGFloat
        let width: CGFloat
        let margin: CGFloat

        init(size: CGSize, rows: Int, subtitle: String) {
            let s = min(max(min(size.height / 400, size.width / 640), 0.85), 1.35)
            scale = s
            margin = 20 * s
            width = min(420 * s, size.width - 2 * margin)
            // Header and hint row at this scale: paddings and the title, about 18 * s per subtitle line
            // (15 * s type averages about 7.2 * s per character across the text width), then the hints.
            let perLine = max(1, ((width - 40 * s) / (7.2 * s)).rounded(.down))
            let lines = subtitle.isEmpty ? 0 : (CGFloat(subtitle.count) / perLine).rounded(.up)
            let chrome = (52 + 18 * lines + 44) * s
            let room = size.height - 2 * margin - chrome
            let natural = 48 * s
            // Rows tighten to fit a short screen, but not below a comfortable touch height.
            rowHeight = rows > 0 ? min(natural, max(40 * s, room / CGFloat(rows))) : natural
        }
    }

    private func card(_ layout: PanelLayout) -> some View {
        let s = layout.scale
        return VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 3 * s) {
                    Text(title)
                        .font(.system(size: 17 * s, weight: .semibold))
                        .lineLimit(2)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 15 * s))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 20 * s)
                .padding(.top, 18 * s)
                .padding(.bottom, 10 * s)

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 4 * s) {
                            ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                                Button {
                                    focus = index
                                    choose(action)
                                } label: {
                                    HStack(spacing: 12 * s) {
                                        if let symbol = action.symbol {
                                            Image(systemName: symbol)
                                                .frame(width: 24 * s)
                                        }
                                        Text(action.title)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.8)
                                        Spacer(minLength: 0)
                                        if action.checked {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 17 * s, weight: .semibold))
                                                .foregroundStyle(palette.title)
                                        }
                                    }
                                    .font(.system(size: 17 * s, weight: .medium))
                                    .foregroundStyle(action.destructive ? Color.red : palette.ink)
                                    .padding(.horizontal, 14 * s)
                                    .padding(.vertical, 2 * s)
                                    // A fixed height rather than padding around a guessed line height, so
                                    // the rows add up to exactly the height the frame below allows them.
                                    .frame(minHeight: layout.rowHeight - 4 * s)
                                    .background {
                                        if index == focus {
                                            RoundedRectangle(cornerRadius: 12 * s, style: .continuous)
                                                .fill(palette.title.opacity(0.12))
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(action.checked ? .isSelected : [])
                                .id(index)
                            }
                        }
                        .padding(.horizontal, 8 * s)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    // As tall as the rows need, shrinking (and scrolling) when the screen is still shorter.
                    // The rows total count * rowHeight - 4 * s (no spacing after the last); 2 * s of slack
                    // keeps pixel rounding from making a list that fits scroll by a fraction of a point.
                    .frame(maxHeight: CGFloat(actions.count) * layout.rowHeight - 2 * s)
                    .onAppear { proxy.scrollTo(focus, anchor: .center) }
                    .onChange(of: focus) { _, index in
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(index) }
                    }
                }

                HStack(spacing: 16 * s) {
                    Spacer()
                    ConsoleHint(.cancel, text: "Back", size: 13 * s)
                        .frame(minHeight: 32 * s)
                        .onTapGesture(perform: dismissPanel)
                    ConsoleHint(.confirm, text: "OK", size: 13 * s)
                        .frame(minHeight: 32 * s)
                        .onTapGesture { if actions.indices.contains(focus) { choose(actions[focus]) } }
                }
                .foregroundStyle(palette.ink)
                .padding(.horizontal, 20 * s)
                .padding(.vertical, 6 * s)
            }
            .frame(width: layout.width)
            .background(palette.panel, in: RoundedRectangle(cornerRadius: 22 * s, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 24 * s, y: 8 * s)
            .padding(layout.margin)
    }

    /// Closed without a choice (B, Back, a tap outside). `close` itself stays silent, since a choice also calls it.
    private func dismissPanel() {
        ConsoleSounds.play(.close)
        close()
    }

    /// The action plays its own, more specific sound (open, launch, error...) if it has one; that one is
    /// first, so the generic select after it is dropped.
    private func choose(_ action: ConsoleAction) {
        if !action.keepsPanel { close() }
        action.run()
        ConsoleSounds.play(.select)
    }
}

struct ConsoleAvatar: View {
    let image: UIImage?
    let side: CGFloat
    let palette: ConsolePalette

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .foregroundStyle(palette.ink.opacity(0.5))
            }
        }
        .frame(width: side, height: side)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
    }
}

struct ConsoleHint: View {
    private let event: MenuNavigation
    private let symbol: String?
    private let text: String
    private let size: CGFloat
    @AppStorage(ConsoleMenuButtons.confirmKey) private var confirmsWithB = true

    /// `symbol` is for commands other than OK and Back.
    init(_ event: MenuNavigation, symbol: String? = nil, text: String, size: CGFloat) {
        self.event = event
        self.symbol = symbol
        self.text = text
        self.size = size
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol ?? ConsoleMenuButtons.symbol(for: event, confirmsWithB: confirmsWithB) ?? "circle.fill")
                .font(.system(size: size + 3))
            Text(text)
                .font(.system(size: size, weight: .medium))
        }
        .contentShape(Rectangle())
    }
}

struct ConsolePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.2, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: - Helpers

/// Decoded game icons, so tiles do not decode image data on every redraw.
enum ConsoleIconCache {
    private static let cache = NSCache<NSURL, UIImage>()

    static func image(for game: GameInfo) -> UIImage? {
        let key = game.fileURL as NSURL
        if let cached = cache.object(forKey: key) { return cached }
        guard let data = game.iconData, let image = UIImage(data: data) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }
}

/// Battery and network state for the status bar. One shared instance; every update arrives on the main queue.
final class ConsoleStatusModel: ObservableObject {
    static let shared = ConsoleStatusModel()

    @Published private(set) var batteryLevel: Float = -1
    @Published private(set) var batteryState: UIDevice.BatteryState = .unknown
    @Published private(set) var isOnline = false
    @Published private(set) var isOnWiFi = false

    private let monitor = NWPathMonitor()
    private var observers: [NSObjectProtocol] = []

    private init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        refreshBattery()
        for name in [UIDevice.batteryLevelDidChangeNotification, UIDevice.batteryStateDidChangeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshBattery() }
            })
        }
        monitor.pathUpdateHandler = { [weak self] path in
            MainActor.assumeIsolated {
                self?.isOnline = path.status == .satisfied
                self?.isOnWiFi = path.usesInterfaceType(.wifi)
            }
        }
        // The main queue keeps every update on the main actor.
        monitor.start(queue: .main)
    }

    private func refreshBattery() {
        batteryLevel = UIDevice.current.batteryLevel
        batteryState = UIDevice.current.batteryState
    }

    var batterySymbol: String? {
        guard batteryLevel >= 0 else { return nil }
        if batteryState == .charging || batteryState == .full { return "battery.100percent.bolt" }
        switch batteryLevel {
        case 0.88...: return "battery.100percent"
        case 0.63...: return "battery.75percent"
        case 0.38...: return "battery.50percent"
        case 0.13...: return "battery.25percent"
        default: return "battery.0percent"
        }
    }
}
