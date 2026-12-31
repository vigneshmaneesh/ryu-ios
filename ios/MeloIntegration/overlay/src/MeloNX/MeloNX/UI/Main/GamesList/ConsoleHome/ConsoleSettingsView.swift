//
//  ConsoleSettingsView.swift
//  MeloNX
//
//  Ryu integration: console-style System Settings. While Console Home is on this page replaces the
//  touch-only SettingsView (global scope) and PerGameSettingsView (game scope), which remain for the
//  classic layout.
//
//  A game's page has its own sections and accent colour, and only settings that make sense for one
//  game (GameOptions.swift). Rows with a value of the game's own say so, and + resets them.
//
//  Layout: title bar, a category rail on the left, the selected category's rows on the right, a
//  description strip for the focused row and a context-sensitive button-hint bar.
//
//  Controller: rail up/down changes the category, right/A enters the rows, B closes. In the rows
//  up/down moves, left/right adjusts sliders and choices (left on anything else returns to the
//  rail), A activates, + shows the row's explanation, B returns to the rail.
//  Touch: tap a category to select it; tap a row to focus and activate it (drag slider tracks).
//
//  Every binding, default value and side effect is copied from SettingsView.swift /
//  PerGameSettings.swift. NativeSettingsManager caches the first default it sees per key, so the
//  defaults below must stay identical to the originals.
//

import SwiftUI
import UIKit
import Combine
import Foundation
import Melo_Controller
import UniformTypeIdentifiers

// MARK: - Scope

enum ConsoleSettingsScope: Equatable {
    case global
    case game(GameInfo)
}

// MARK: - Categories

private enum ConsoleSettingsCategory: String, CaseIterable, Identifiable {
    case graphics, overlay, controllers, interface, network, data, system, advanced, about
    // A game's own settings.
    case gamePicture, gameSpeed, gameRegion, gameFixes, gameStorage

    var id: String { rawValue }

    var title: String {
        switch self {
        case .graphics: return "Graphics"
        case .overlay: return "Overlay"
        case .controllers: return "Controllers"
        case .interface: return "Interface"
        case .network: return "Network"
        case .data: return "Data Management"
        case .system: return "System"
        case .advanced: return "Advanced"
        case .about: return "About"
        case .gamePicture: return "Picture"
        case .gameSpeed: return "Speed"
        case .gameRegion: return "Language & Online"
        case .gameFixes: return "Fixes"
        case .gameStorage: return "Shaders & Reset"
        }
    }

    var symbol: String {
        switch self {
        case .graphics: return "paintbrush.fill"
        case .overlay: return "speedometer"
        case .controllers: return "gamecontroller.fill"
        case .interface: return "rectangle.3.group.fill"
        case .network: return "network"
        case .data: return "externaldrive.fill"
        case .system: return "gearshape.fill"
        case .advanced: return "terminal.fill"
        case .about: return "info.circle.fill"
        case .gamePicture: return "photo.fill"
        case .gameSpeed: return "hare.fill"
        case .gameRegion: return "globe"
        case .gameFixes: return "wrench.and.screwdriver.fill"
        case .gameStorage: return "internaldrive.fill"
        }
    }

    static let globalOrder: [ConsoleSettingsCategory] = [
        .graphics, .overlay, .controllers, .interface, .network, .data, .system, .advanced, .about,
    ]

    static let gameOrder: [ConsoleSettingsCategory] = [
        .gamePicture, .gameSpeed, .gameRegion, .gameFixes, .gameStorage,
    ]
}

/// Screens that genuinely need their own presentation (system pickers and existing editors).
private enum ConsoleSettingsSheet: Identifiable {
    case mapping(controllerId: String, playerIndex: Int)
    case keyboard
    case appIcon
    case memoryTest

    var id: String {
        switch self {
        case .mapping(let controllerId, let playerIndex): return "mapping.\(playerIndex).\(controllerId)"
        case .keyboard: return "keyboard"
        case .appIcon: return "appIcon"
        case .memoryTest: return "memoryTest"
        }
    }
}

// MARK: - Page

struct ConsoleSettingsView: View {
    let scope: ConsoleSettingsScope
    /// The home dock's Controllers page: only the Controllers rows, without the category rail.
    let controllersOnly: Bool
    @Environment(\.consolePauseMenuOpen) private var pauseMenu
    let onClose: () -> Void

    @EnvironmentObject private var ryujinxController: RyujinxController
    @StateObject private var native: NativeSettingsManager
    @ObservedObject private var controllerManager = ControllerManager.shared
    @ObservedObject private var romFolders = ROMFolderManager.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    /// Empty until chosen here; then it overrides the theme's light or dark choice (see prepare.py).
    @AppStorage("consoleAppearance") private var appearance = ""
    @AppStorage(ConsoleScreenSpace.key) private var screenPercent = ConsoleScreenSpace.full
    @AppStorage("consoleHomeSounds") private var menuSounds = true
    @AppStorage(ConsoleMenuButtons.confirmKey) private var confirmsWithB = true
    @AppStorage(ConsoleSounds.volumeKey) private var menuVolume = ConsoleSounds.defaultVolume
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage("hasSetupFinished") private var hasSetupFinished: Bool = false
    @AppStorage(MetalFxBridge.preferMetal4Key) private var preferMetal4 = false
    @AppStorage(GameThreadPriority.key) private var prioritizeGameThreads = true
    @AppStorage(SpeedReport.key) private var speedReport = true

    @State private var category: ConsoleSettingsCategory = .graphics
    @State private var zone: ConsoleZone = .rail
    @State private var focus = 0
    @State private var panel: ConsolePanelRequest?
    @State private var sheet: ConsoleSettingsSheet?
    @State private var showingLayoutEditor = false
    @State private var importing = false
    /// By title ID; loaded when a section that shows it opens.
    @State private var shaderStorage: [String: ShaderStorage] = [:]
    @State private var shaderRefresh = 0
    @State private var bumpCounter = 0
    @State private var adjustCounter = 0
    /// appear() runs again when a full-screen cover (the layout editor) closes; keep the cursor then.
    @State private var didAppear = false
    @Namespace private var cursorSpace

    init(scope: ConsoleSettingsScope = .global, controllersOnly: Bool = false, onClose: @escaping () -> Void) {
        self.scope = scope
        self.controllersOnly = controllersOnly && scope == .global
        self.onClose = onClose
        _zone = State(initialValue: self.controllersOnly ? .content : .rail)
        switch scope {
        case .global:
            _native = StateObject(wrappedValue: NativeSettingsManager.shared)
        case .game(let game):
            let titleId = game.titleId
            _native = StateObject(wrappedValue: NativeSettingsManager(titleId, true))
        }
    }

    // MARK: Derived state

    private var palette: ConsolePalette { isGlobal ? ConsolePalette(colorScheme) : .game(colorScheme) }

    private var cursorAnimation: Animation { ConsoleMotion.cursor(reduceMotion: reduceMotion) }

    private var game: GameInfo? {
        if case .game(let game) = scope { return game }
        return nil
    }

    private var isGlobal: Bool { game == nil }

    private var categories: [ConsoleSettingsCategory] {
        if controllersOnly { return [.controllers] }
        return isGlobal ? ConsoleSettingsCategory.globalOrder : ConsoleSettingsCategory.gameOrder
    }

    private var activeCategory: ConsoleSettingsCategory {
        categories.contains(category) ? category : (categories.first ?? .graphics)
    }

    private var currentRows: [ConsoleRow] { rows(for: activeCategory) }

    /// The page listens only while nothing of its own (panel, sheet, picker) is on top.
    private var isListening: Bool {
        panel == nil && sheet == nil && !showingLayoutEditor && !importing
    }

    private var pageTitle: String { controllersOnly ? "Controllers" : (game?.titleName ?? "Settings") }
    private var pageSymbol: String {
        controllersOnly ? "gamecontroller.fill" : (isGlobal ? "gearshape.fill" : "slider.horizontal.3")
    }
    private var pageTrailing: String? { isGlobal ? nil : "Only for This Game" }

    /// Same as SettingsView.config / PerGameSettingsView.config.
    private var config: Binding<Options> {
        switch scope {
        case .global:
            return Binding<Options>(
                get: { ryujinxController.settings },
                set: {
                    ryujinxController.settings = $0
                    ryujinxController.scheduleConfigSave()
                }
            )
        case .game(let game):
            let titleId = game.titleId
            return Binding<Options>(
                get: { ryujinxController.perSettings[titleId] ?? ryujinxController.settings },
                set: {
                    ryujinxController.editGameSettings(titleId, to: $0)
                }
            )
        }
    }

    private func cursorSignature(_ focusIndex: Int) -> String {
        switch zone {
        case .rail: return "rail|\(activeCategory.rawValue)"
        case .content: return "content|\(activeCategory.rawValue)|\(focusIndex)"
        }
    }

    // MARK: Body

    var body: some View {
        let rows = currentRows
        let focusIndex = ConsoleFocus.clamp(focus, in: rows)
        let signature = cursorSignature(focusIndex)
        let rowIds: [String] = rows.map { $0.id }
        let hints = hintItems(rows: rows, focus: focusIndex)

        return ConsolePageChrome(title: pageTitle, symbol: pageSymbol, trailing: pageTrailing,
                                 hints: hints, palette: palette, compact: true, send: { event in handle(event) }) {
            pageContent(rows: rows, focus: focusIndex)
        }
        .consolePanel($panel, palette: palette, cursorSpring: cursorAnimation, reduceMotion: reduceMotion)
        .sensoryFeedback(.selection, trigger: signature)
        .sensoryFeedback(.selection, trigger: adjustCounter)
        .sensoryFeedback(.impact(weight: .light), trigger: bumpCounter)
        .onChange(of: signature) { _, _ in
            ConsoleSounds.tick(zone == .rail ? .tab : .move, enabled: ConsoleSounds.isEnabled)
        }
        // One preview for a controller step, a touch drag or a VoiceOver adjustment.
        .onChange(of: [adjustCounter, menuVolume]) { _, _ in
            ConsoleSounds.tick(.adjust, enabled: menuSounds)
        }
        .onChange(of: rowIds) { previous, updated in
            // A controller connection or a conditional row can move the selected setting.
            let saved = previous.indices.contains(focus) ? previous[focus] : nil
            let index = saved.flatMap { updated.firstIndex(of: $0) } ?? focus
            focus = ConsoleFocus.clamp(index, in: rows)
        }
        .consoleNavigation(isActive: isListening) { event in handle(event) }
        .sheet(item: $sheet, onDismiss: { MainViewController.reclaimControllerInput() }) { item in
            sheetContent(item)
        }
        .fullScreenCover(isPresented: $showingLayoutEditor, onDismiss: {
            ConsoleSounds.play(.close)
            MainViewController.reclaimControllerInput()
        }) {
            ControllerView(controller: VirtualControllerManager.shared, isEditing: true, gameId: nil)
        }
        .task(id: "\(activeCategory.rawValue)|\(shaderRefresh)") { await loadShaderStorage() }
        .onAppear { appear() }
        .onDisappear { disappear() }
    }

    // MARK: Layout

    private func pageContent(rows: [ConsoleRow], focus focusIndex: Int) -> some View {
        GeometryReader { geo in
            let compact = geo.size.width < 620
            // Wide enough on an iPhone that no section name has to shrink.
            let railWidth: CGFloat = compact ? 60 : min(max(geo.size.width * 0.28, 176), 250)
            if controllersOnly {
                // One category: a centred list reads better than a full-width one on wide screens.
                contentPane(rows: rows, focus: focusIndex, narrow: geo.size.width < 385,
                            short: geo.size.height < 360)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
            } else {
                HStack(spacing: 0) {
                    rail(compact: compact)
                        .frame(width: railWidth)
                    Rectangle()
                        .fill(palette.separator)
                        .frame(width: 1)
                    contentPane(rows: rows, focus: focusIndex, narrow: geo.size.width - railWidth < 385,
                                short: geo.size.height < 360)
                }
            }
        }
    }

    private func rail(compact: Bool) -> some View {
        let order = categories
        let items: [ConsoleRailItem] = order.map { ConsoleRailItem(id: $0.id, title: $0.title, symbol: $0.symbol) }
        let selection = order.firstIndex(of: activeCategory) ?? 0
        return VStack(spacing: 0) {
            if let game { gameCard(game, compact: compact) }
            ConsoleRail(items: items, selection: selection, showsRing: zone == .rail, cursorSpace: cursorSpace,
                        palette: palette, compact: compact) { index in
                tapRail(index)
            }
        }
    }

    /// Above a game's sections: its cover and how much of it differs from the normal settings.
    private func gameCard(_ game: GameInfo, compact: Bool) -> some View {
        let side: CGFloat = 40
        let changed = categories.flatMap { rows(for: $0) }.filter(\.isChanged).count
        return HStack(spacing: 9) {
            Group {
                if let image = ConsoleIconCache.image(for: game) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "gamecontroller.fill").foregroundStyle(palette.title)
                }
            }
            .frame(width: side, height: side)
            .background(palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            if !compact {
                Text(changed == 0 ? "Follows your normal settings" : "\(changed) set for this game")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(changed == 0 ? palette.secondaryInk : palette.title)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
    }

    private func contentPane(rows: [ConsoleRow], focus focusIndex: Int, narrow: Bool, short: Bool) -> some View {
        VStack(spacing: 0) {
            ConsoleFocusList(rows: rows, focus: focusIndex, showsCursor: zone == .content,
                             cursorSpace: cursorSpace, palette: palette, rowHeight: short ? 44 : 50, narrow: narrow,
                             showsFocusedDetail: true) { index in
                tapRow(index)
            }
            // A fresh list per category, so each one starts scrolled to the top.
            .id(activeCategory.id)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func hintItems(rows: [ConsoleRow], focus focusIndex: Int) -> [ConsoleHintItem] {
        guard zone == .content else { return [.back("Close"), .ok("OK")] }
        var items: [ConsoleHintItem] = [.back(controllersOnly ? "Close" : "Back")]
        guard rows.indices.contains(focusIndex) else { return items }
        let row = rows[focusIndex]
        if row.isAdjustable {
            items.append(.adjust("Adjust"))
        }
        if row.isChanged {
            items.append(.options("Reset"))
        }
        if let title = activateTitle(for: row) {
            items.append(.ok(title))
        }
        return items
    }

    private func activateTitle(for row: ConsoleRow) -> String? {
        guard row.isEnabled else { return nil }
        switch row.kind {
        case .toggle: return "Toggle"
        case .choice: return "Select"
        case .link, .button: return "OK"
        case .slider, .info, .header: return nil
        }
    }

    // MARK: Sheets (existing editors and system pickers only)

    @ViewBuilder
    private func sheetContent(_ item: ConsoleSettingsSheet) -> some View {
        switch item {
        case .mapping(let controllerId, let playerIndex):
            if let controller = controllerManager.controllerAndIndexForString(controllerId)?.0 {
                ControllerMappingView(controller: controller, playerIndex: playerIndex, consoleClose: { closeSheet() })
                    .environmentObject(ryujinxController)
            } else {
                missingControllerSheet
            }
        case .keyboard:
            KeyboardConfigView()
                .environmentObject(ryujinxController)
                .consoleSheetBack { closeSheet() }
        case .appIcon:
            AppIconSwitcherView()
                .environmentObject(ryujinxController)
                .consoleSheetBack { closeSheet() }
        case .memoryTest:
            RamLimitTestView()
                .environmentObject(ryujinxController)
                .consoleSheetBack { closeSheet() }
        }
    }

    private var missingControllerSheet: some View {
        VStack(spacing: 16) {
            Image(systemName: "gamecontroller")
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(palette.secondaryInk)
            Text("This controller is no longer connected.")
                .font(.system(size: 17, weight: .medium, design: .rounded))
                .foregroundStyle(palette.ink)
            Button {
                closeSheet()
            } label: {
                ConsoleHint(.cancel, text: "Close", size: 15)
            }
            .buttonStyle(.plain)
            .foregroundStyle(palette.ink)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
        .consoleSheetBack { closeSheet() }
    }

    // MARK: Controller and touch input

    private func handle(_ event: MenuNavigation) {
        guard !ConsoleUIKit.isPresenting, isListening else { return }
        let rows = currentRows
        switch zone {
        case .rail: handleRail(event, rows: rows)
        case .content: handleContent(event, rows: rows)
        }
    }

    private func handleRail(_ event: MenuNavigation, rows: [ConsoleRow]) {
        let order = categories
        let index = order.firstIndex(of: activeCategory) ?? 0
        switch event {
        case .up:
            moveCategory(to: index - 1, in: order)
        case .down:
            moveCategory(to: index + 1, in: order)
        case .right:
            enterContent(rows)
        case .confirm:
            enterContent(rows, sound: .select)
        case .cancel:
            ConsoleSounds.play(.back)
            onClose()
        case .left, .options:
            bump()
        }
    }

    private func moveCategory(to index: Int, in order: [ConsoleSettingsCategory]) {
        guard order.indices.contains(index) else {
            bump()
            return
        }
        let next = order[index]
        let firstRow = ConsoleFocus.first(in: rows(for: next))
        withAnimation(cursorAnimation) {
            category = next
            focus = firstRow
        }
    }

    /// Right only moves the cursor (the focus tick); A also plays .select.
    private func enterContent(_ rows: [ConsoleRow], sound: ConsoleSound? = nil) {
        guard rows.contains(where: { $0.isFocusable }) else {
            bump()
            return
        }
        if let sound { ConsoleSounds.play(sound) }
        let target = ConsoleFocus.clamp(focus, in: rows)
        withAnimation(cursorAnimation) {
            focus = target
            zone = .content
        }
    }

    private func handleContent(_ event: MenuNavigation, rows: [ConsoleRow]) {
        guard !rows.isEmpty else {
            ConsoleSounds.play(.back)
            if controllersOnly { onClose() } else { withAnimation(cursorAnimation) { zone = .rail } }
            return
        }
        let current = ConsoleFocus.clamp(focus, in: rows)
        let row = rows[current]
        switch event {
        case .up:
            stepFocus(from: current, by: -1, rows: rows)
        case .down:
            stepFocus(from: current, by: 1, rows: rows)
        case .left:
            if row.isAdjustable {
                adjust(row, by: -1)
            } else if controllersOnly {
                bump()
            } else {
                withAnimation(cursorAnimation) { zone = .rail }
            }
        case .right:
            if row.isAdjustable {
                adjust(row, by: 1)
            } else {
                bump()
            }
        case .confirm:
            activate(row)
        case .cancel:
            ConsoleSounds.play(.back)
            if controllersOnly { onClose() } else { withAnimation(cursorAnimation) { zone = .rail } }
        case .options:
            if row.isChanged { resetToNormal(row) } else { showDetail(row) }
        }
    }

    /// The game follows the normal setting again.
    private func resetToNormal(_ row: ConsoleRow) {
        guard let name = Self.gameOptionNames[row.id] else { return }
        var options = config.wrappedValue
        GameOptions.reset(name, in: &options, to: ryujinxController.settings)
        config.wrappedValue = options
        ConsoleSounds.play(.select)
        adjustCounter += 1
    }

    private func stepFocus(from index: Int, by direction: Int, rows: [ConsoleRow]) {
        guard let next = ConsoleFocus.step(from: index, by: direction, in: rows) else {
            bump()
            return
        }
        withAnimation(cursorAnimation) { focus = next }
    }

    private func adjust(_ row: ConsoleRow, by direction: Int) {
        if row.adjust(direction) {
            adjustCounter += 1
        } else {
            bump()
        }
    }

    private func activate(_ row: ConsoleRow) {
        var wasOn: Bool?
        if case .toggle(let isOn) = row.kind { wasOn = isOn.wrappedValue }
        guard row.activate() else {
            bump()
            return
        }
        if let wasOn {
            // Played after the change: turning Menu Sounds off is silent, turning it on is heard.
            ConsoleSounds.play(wasOn ? .toggleOff : .toggleOn)
            adjustCounter += 1
        } else {
            // Rows that opened a panel or sheet already played .open; the debounce drops this then.
            ConsoleSounds.play(.select)
        }
    }

    private func showDetail(_ row: ConsoleRow) {
        guard let detail = row.detail, !detail.isEmpty else {
            bump()
            return
        }
        presentPanel(ConsolePanelRequest(title: row.title, subtitle: detail,
                                         actions: [ConsoleAction("OK", "checkmark") {}]))
    }

    private func tapRail(_ index: Int) {
        let order = categories
        guard order.indices.contains(index), isListening else { return }
        let next = order[index]
        let changed = next != activeCategory
        let firstRow = ConsoleFocus.first(in: rows(for: next))
        withAnimation(cursorAnimation) {
            if changed {
                category = next
                focus = firstRow
            }
            zone = .rail
        }
    }

    /// A tap focuses the row and then does what A does; slider rows only take focus (drag the track).
    private func tapRow(_ index: Int) {
        let rows = currentRows
        guard rows.indices.contains(index), isListening else { return }
        let row = rows[index]
        guard row.isFocusable else { return }
        withAnimation(cursorAnimation) {
            zone = .content
            focus = index
        }
        if case .slider = row.kind { return }
        if case .info = row.kind { return }
        activate(row)
    }

    private func bump() {
        ConsoleSounds.play(.bump)
        bumpCounter += 1
    }

    /// Panels play .open, or .error when they report a failure.
    private func presentPanel(_ request: ConsolePanelRequest, sound: ConsoleSound = .open) {
        ConsoleSounds.play(sound)
        withAnimation(ConsoleMotion.page(reduceMotion: reduceMotion)) { panel = request }
    }

    /// Sheets are pop-ups too: .open when shown, .close when B or Close dismisses them.
    private func openSheet(_ item: ConsoleSettingsSheet) {
        ConsoleSounds.play(.open)
        sheet = item
    }

    private func closeSheet() {
        ConsoleSounds.play(.close)
        sheet = nil
    }

    /// Passed to ConsoleRow.choice so its option list opens as a console panel.
    private var panelPresenter: (ConsolePanelRequest) -> Void {
        { request in presentPanel(request) }
    }

    // MARK: Lifecycle (same as the originals)

    private func appear() {
        if pauseMenu != nil {
            // Match InGameControllerSelection. Reloading global settings here
            // would replace configuration belonging to the running game.
            controllerManager.refreshControllersList()
            focus = ConsoleFocus.first(in: currentRows)
            return
        }
        switch scope {
        case .global:
            ryujinxController.loadConfig()
            resolveConfiguredNetworkInterface()
        case .game(let game):
            ryujinxController.loadPerGameConfig(game.titleId)
        }
        guard !didAppear else { return }
        didAppear = true
        zone = controllersOnly ? .content : .rail
        focus = ConsoleFocus.first(in: currentRows)
    }

    private func disappear() {
        if pauseMenu != nil {
            controllerManager.refreshControllersList(true)
            return
        }
        switch scope {
        case .global:
            ryujinxController.saveConfig()
        case .game(let game):
            ryujinxController.finishPerGameEditing(game.titleId)
        }
    }

    private func loadShaderStorage() async {
        let titleIds: Set<String>
        switch activeCategory {
        case .data: titleIds = Set(ryujinxController.games.map(\.titleId))
        case .gameStorage: titleIds = Set([game?.titleId].compactMap { $0 })
        default: return
        }
        var loaded: [String: ShaderStorage] = [:]
        for titleId in titleIds {
            loaded[titleId] = await ShaderStorage.load(titleId: titleId)
            if Task.isCancelled { return }
        }
        shaderStorage = loaded
    }

    private func resolveConfiguredNetworkInterface() {
        var options = config.wrappedValue
        if options.resolveMultiplayerLanInterface() {
            config.wrappedValue = options
        }
    }

    // MARK: Rows

    private func rows(for category: ConsoleSettingsCategory) -> [ConsoleRow] {
        switch category {
        case .graphics: return graphicsRows()
        case .overlay: return overlayRows()
        case .controllers: return controllerRows()
        case .interface: return interfaceRows()
        case .network: return networkRows()
        case .data: return dataRows()
        case .system: return systemRows()
        case .advanced: return advancedRows()
        case .about: return aboutRows()
        case .gamePicture: return marked(gamePictureRows())
        case .gameSpeed: return marked(gameSpeedRows())
        case .gameRegion: return marked(gameRegionRows())
        case .gameFixes: return marked(gameFixRows())
        case .gameStorage: return gameStorageRows()
        }
    }

    // MARK: A game's own settings

    /// Which of the game's options each row sets.
    private static let gameOptionNames: [String: String] = [
        "graphics.resolution.scale": "resScale",
        "graphics.filter": "scalingFilter",
        "graphics.upscale": "upscalePreset",
        "graphics.sharpness": "scalingFilterLevel",
        "graphics.metalfx.scale": "metalFxUpscaleFactor",
        "graphics.antialiasing": "antiAliasing",
        "graphics.anisotropy": "maxAnisotropy",
        "graphics.aspect": "aspectRatio",
        "graphics.docked": "disableDockedMode",
        "graphics.vsync": "vSyncMode",
        "graphics.vsync.limit60": "limitSwitchVSyncTo60",
        "graphics.vsync.custom": "customVSyncInterval",
        "graphics.asyncshaders": "enableAsyncShaderCompilation",
        "graphics.macrohle": "disableMacroHLE",
        "system.memorymanager": "memoryManagerMode",
        "graphics.memorybudget": "enableHostMemoryBudgetTracking",
        "graphics.recompression": "enableTextureRecompression",
        "advanced.missingservices": "ignoreMissingServices",
        "advanced.expandram": "expandRAM",
        "system.language": "systemLanguage",
        "system.region": "systemRegion",
        "network.internet": "enableInternetAccess",
        "network.ldnmitm": "ldnMitm",
    ]

    private func marked(_ rows: [ConsoleRow]) -> [ConsoleRow] {
        guard let game else { return rows }
        let changes = Set(ryujinxController.gameChanges(game.titleId))
        return rows.map { row in
            var row = row
            if let name = Self.gameOptionNames[row.id] { row.isChanged = changes.contains(name) }
            return row
        }
    }

    private func gamePictureRows() -> [ConsoleRow] {
        let present = panelPresenter
        let options = config.wrappedValue
        var rows = resolutionRows(options)
        rows.append(dockedRow())
        rows.append(contentsOf: scalingRows(options, present: present))
        rows.append(.header("game.detail.header", "Detail & Shape"))
        rows.append(anisotropyRow())
        rows.append(aspectRow(present: present))
        return rows
    }

    private func gameSpeedRows() -> [ConsoleRow] {
        var rows: [ConsoleRow] = [.header("game.framerate.header", "Frame Rate")]
        rows.append(contentsOf: vSyncRows(config.wrappedValue, present: panelPresenter))
        rows.append(.header("game.smoothness.header", "Smoother, but May Cause Glitches"))
        rows.append(asyncShaderRow())
        rows.append(macroRow())
        return rows
    }

    private func gameRegionRows() -> [ConsoleRow] {
        var rows = languageRows(present: panelPresenter)
        rows.append(.header("network.header", "Playing with Others"))
        rows.append(contentsOf: lanRows())
        return rows
    }

    private func gameFixRows() -> [ConsoleRow] {
        [
            .header("game.fixes.header", "Try These if the Game Has Problems"),
            memoryManagerRow(present: panelPresenter),
            memoryBudgetRow(),
            recompressionRow(),
            missingServicesRow(),
            .header("game.mods.header", "For Large Mods"),
            expandRAMRow(),
        ]
    }

    private func gameStorageRows() -> [ConsoleRow] {
        guard let game else { return [] }
        let shaders = shaderStorage[game.titleId]
        let isOff = ryujinxController.settings.disableShaderCache
        var rows: [ConsoleRow] = [.header("game.shaders.header", "Shaders")]
        rows.append(.info("game.shaders.size", "Space Used", value: shaders?.sizeText ?? "\u{2014}", symbol: "internaldrive",
                          detail: "Shaders are effects the game prepared earlier. Keeping them makes the next start smoother."))
        rows.append(.info("game.shaders.count", "Saved Shaders", value: shaders.map { $0.count.formatted() } ?? "\u{2014}",
                          symbol: "sparkles",
                          detail: isOff ? "Shader Cache is off in Settings > Graphics, so new shaders are not kept."
                                        : "Grows as you see new places and effects in the game."))
        rows.append(.button("game.shaders.clear", "Clear Shaders", symbol: "trash", destructive: true,
                            detail: "Deletes this game's saved shaders and prepared code. They are rebuilt as you play.",
                            enabled: (shaders?.bytes ?? 0) > 0) {
            confirmClearShaders(titleId: game.titleId, name: game.titleName) { ryujinxController.clearShaderCache(game) }
        })

        rows.append(.header("game.reset.header", "Reset"))
        rows.append(.button("game.reset", "Use Normal Settings", symbol: "arrow.counterclockwise", destructive: true,
                            detail: "Removes everything you changed for this game only.",
                            enabled: ryujinxController.hasPerGameConfig(game.titleId)) {
            confirmRemoveGameSettings(game)
        })
        return rows
    }

    private func confirmClearShaders(titleId: String, name: String, clear: @escaping () -> Void) {
        let actions: [ConsoleAction] = [
            ConsoleAction("Cancel", "xmark") { ConsoleSounds.play(.close) },
            ConsoleAction("Clear Shaders", "trash.fill", destructive: true) {
                clear()
                shaderRefresh += 1
            },
        ]
        let size = shaderStorage[titleId]?.sizeText ?? ""
        presentPanel(ConsolePanelRequest(title: "Clear \(name)'s shaders?",
                                         subtitle: "Frees \(size). The game rebuilds them as you play, which can stutter at first.",
                                         actions: actions))
    }

    // MARK: Graphics

    private func graphicsRows() -> [ConsoleRow] {
        let present = panelPresenter
        let options = config.wrappedValue
        var rows: [ConsoleRow] = []

        rows.append(contentsOf: resolutionRows(options))

        rows.append(.header("graphics.filtering.header", "Filtering"))
        rows.append(anisotropyRow())

        rows.append(contentsOf: scalingRows(options, present: present))
        rows.append(contentsOf: displayRows(options, present: present))

        rows.append(.header("graphics.aspect.header", "Aspect Ratio"))
        rows.append(aspectRow(present: present))
        return rows
    }

    private func anisotropyRow() -> ConsoleRow {
        .slider("graphics.anisotropy", "Max Anisotropic Filtering", symbol: "square.stack.3d.down.right",
                value: config.maxAnisotropy, in: -1...16, step: 0.1, padStep: 1,
                format: { value in ConsoleSettingsView.anisotropyText(value) },
                detail: "Adjust the internal anisotropic filtering. Higher values improve texture quality at angles. Auto lets the game decide.")
    }

    private func aspectRow(present: @escaping (ConsolePanelRequest) -> Void) -> ConsoleRow {
        let ratioOptions: [(value: AspectRatio, label: String)] = AspectRatio.allCases.map { (value: $0, label: $0.displayName) }
        return .choice("graphics.aspect", "Aspect Ratio", symbol: "aspectratio",
                       selection: config.aspectRatio, options: ratioOptions,
                       detail: "The shape of the game picture. Stretched fills the screen.",
                       present: present)
    }

    private func resolutionRows(_ options: Options) -> [ConsoleRow] {
        var rows: [ConsoleRow] = [.header("graphics.resolution.header", "Resolution")]
        let detail = "Adjust the internal rendering resolution. Higher values improve visuals but may reduce performance. Lowering is unsupported for some games and may cause crashing."
        let base: Float = options.disableDockedMode ? 720 : 1080
        let customScale: Bool = native.allowCustomResValue.value

        if options.usesUpscalePreset {
            let scale = options.effectiveRenderScale
            let value = "\u{2248}" + ConsoleSettingsView.resolutionText(base * scale) + " \u{00B7} " + String(format: "%.2f", scale) + "x"
            rows.append(.info("graphics.resolution.render", "Render Resolution", value: value, symbol: "aspectratio",
                              detail: "Set by the upscaling preset in Scaling. " + detail))
        } else if customScale {
            rows.append(.slider("graphics.resolution.scale", "Resolution Scale", symbol: "aspectratio",
                                value: config.resScale, in: 0.05...8.0, step: 0.05, padStep: 0.1,
                                format: { value in ConsoleSettingsView.scaleText(value, base: base) },
                                detail: detail))
        } else {
            rows.append(.slider("graphics.resolution.scale", "Resolution Scale", symbol: "aspectratio",
                                value: config.resScale, in: 0.1...4.0, step: 0.05, padStep: 0.25,
                                format: { value in ConsoleSettingsView.scaleText(value, base: base) },
                                detail: detail))
        }

        guard isGlobal else { return rows }
        rows.append(.toggle("graphics.resolution.custom", "Allow Any Resolution Scale", symbol: "slider.horizontal.3",
                            isOn: native.allowCustomResValue.projectedValue,
                            detail: "Unlocks a wider resolution scale range (0.05x to 8x) in finer steps."))
        return rows
    }

    private func scalingRows(_ options: Options, present: @escaping (ConsolePanelRequest) -> Void) -> [ConsoleRow] {
        var rows: [ConsoleRow] = [.header("graphics.scaling.header", "Scaling")]

        let aaOptions: [(value: AntiAliasing, label: String)] = AntiAliasing.allCases.map { (value: $0, label: $0.displayName) }
        rows.append(.choice("graphics.antialiasing", "Anti-Aliasing", symbol: "circle.grid.cross",
                            selection: config.antiAliasing, options: aaOptions,
                            detail: "Smooths jagged edges. SMAA looks better than FXAA but costs more performance.",
                            present: present))

        let vulkan = options.graphicsBackend == .vulkan
        let filters: [ScalingFilter] = ScalingFilter.allCases.filter { vulkan || $0 != .metalFx }
        let filterOptions: [(value: ScalingFilter, label: String)] = filters.map { (value: $0, label: $0.displayName) }
        rows.append(.choice("graphics.filter", "Scaling Filter", symbol: "camera.filters",
                            selection: config.scalingFilter, options: filterOptions,
                            detail: "How the rendered picture is scaled to the screen. FSR and MetalFX can upscale from a lower render resolution.",
                            present: present))

        let filter = options.scalingFilter
        if filter == .fsr || filter == .metalFx {
            let presetOptions: [(value: UpscalePreset, label: String)] = UpscalePreset.allCases.map {
                (value: $0, label: ConsoleSettingsView.presetLabel($0))
            }
            rows.append(.choice("graphics.upscale", "Upscaling Preset", symbol: "arrow.up.left.and.arrow.down.right",
                                selection: config.upscalePreset, options: presetOptions,
                                detail: "Ratios are relative to the game's native resolution. Relaunch the game to apply.",
                                present: present))
        }

        if filter == .fsr && options.upscalePreset != .native {
            let level = Binding<Float>(
                get: { Float(config.wrappedValue.scalingFilterLevel) },
                set: { config.wrappedValue.scalingFilterLevel = Int32($0) }
            )
            rows.append(.slider("graphics.sharpness", "Filter Sharpness", symbol: "wand.and.stars",
                                value: level, in: 0...100, step: 1, padStep: 5,
                                format: { value in ConsoleSettingsView.percentText(value) },
                                detail: "How strongly FSR sharpens the upscaled picture."))
        } else if filter == .metalFx {
            if options.upscalePreset == .manual {
                // Same mapping as MetalFxScaleControl: the top of the track (3.05 and above) means Host (4).
                let outputScale = Binding<Float>(
                    get: {
                        let value = config.wrappedValue.metalFxUpscaleFactor
                        return value >= 4 ? 3.1 : value
                    },
                    set: { config.wrappedValue.metalFxUpscaleFactor = $0 >= 3.05 ? 4 : ($0 * 10).rounded() / 10 }
                )
                rows.append(.slider("graphics.metalfx.scale", "MetalFX Output Scale", symbol: "arrow.up.backward.and.arrow.down.forward",
                                    value: outputScale, in: 1...3.1, step: 0.1, padStep: 0.1,
                                    format: { value in ConsoleSettingsView.metalFxScaleText(value) },
                                    detail: "1.0x bypasses upscaling; the far right (Host) scales straight to the display."))
            }
            if options.upscalePreset != .native && isGlobal {
                rows.append(metalFxBackendRow())
            }
        }
        return rows
    }

    private func metalFxBackendRow() -> ConsoleRow {
        if ConsoleSettingsView.supportsMetal4 {
            return .toggle("graphics.metalfx.metal4", "Use Metal 4 for MetalFX (Test)", symbol: "cpu",
                           isOn: $preferMetal4,
                           detail: "Relaunch the game to apply. The Metal 4 test supports up to 2\u{00D7} spatial scaling.")
        }
        return .info("graphics.metalfx.backend", "MetalFX Backend", value: "Compatible spatial", symbol: "cpu")
    }

    private func displayRows(_ options: Options, present: @escaping (ConsolePanelRequest) -> Void) -> [ConsoleRow] {
        var rows: [ConsoleRow] = [.header("graphics.display.header", "Display")]

        rows.append(.toggle("graphics.shadercache", "Shader Cache", symbol: "memorychip",
                            isOn: config.disableShaderCache.reversed,
                            detail: "Shader Cache saves shaders to a file and preloads them on game launch. Leave OFF if unsure."))
        rows.append(recompressionRow())
        rows.append(contentsOf: vSyncRows(options, present: present))
        rows.append(dockedRow())
        rows.append(macroRow())
        rows.append(asyncShaderRow())
        rows.append(memoryBudgetRow())
        return rows
    }

    private func recompressionRow() -> ConsoleRow {
        .toggle("graphics.recompression", "Texture Recompression", symbol: "arrow.down.and.line.horizontal.and.arrow.up",
                isOn: config.enableTextureRecompression,
                detail: "Re-compresses textures that your GPU can't use directly (such as BC textures on devices without BC support) instead of storing them uncompressed. Uses much less memory at a small cost in quality and texture loading time. Leave ON if unsure.")
    }

    private func vSyncRows(_ options: Options, present: @escaping (ConsolePanelRequest) -> Void) -> [ConsoleRow] {
        var rows: [ConsoleRow] = []
        // Same side effect as the original picker: Unbounded also sets disableVSync.
        let vSync = Binding<VSyncMode>(
            get: { config.wrappedValue.vSyncMode },
            set: { mode in
                var updated = config.wrappedValue
                updated.vSyncMode = mode
                updated.disableVSync = mode == .unbounded
                config.wrappedValue = updated
            }
        )
        let vSyncOptions: [(value: VSyncMode, label: String)] = VSyncMode.allCases.map {
            (value: $0, label: ConsoleSettingsView.vSyncLabel($0))
        }
        rows.append(.choice("graphics.vsync", "VSync Mode", symbol: "rectangle.on.rectangle",
                            selection: vSync, options: vSyncOptions,
                            detail: "Standard keeps the game's own frame pacing. Unbounded removes the limit; Custom targets a set framerate.",
                            present: present))

        if options.vSyncMode == .switchMode {
            rows.append(.toggle("graphics.vsync.limit60", "Limit to 60 FPS", symbol: "speedometer",
                                isOn: config.limitSwitchVSyncTo60,
                                detail: "Prevents catch-up bursts while using Standard VSync. Relaunch the game to apply."))
        }

        if options.vSyncMode == .custom {
            let customFps = Binding<Float>(
                get: { Float(config.wrappedValue.customVSyncInterval / 2) },
                set: { config.wrappedValue.customVSyncInterval = max(1, Int32($0.rounded() * 2)) }
            )
            rows.append(.slider("graphics.vsync.custom", "Custom VSync FPS", symbol: "gauge.with.needle",
                                value: customFps, in: 1...360, step: 1, padStep: 5,
                                format: { value in String(format: "%.0f FPS", value) },
                                detail: "The framerate Custom VSync aims for."))
        }

        return rows
    }

    private func dockedRow() -> ConsoleRow {
        .toggle("graphics.docked", "Docked Mode", symbol: "dock.rectangle",
                isOn: config.disableDockedMode.reversed,
                detail: "Docked mode emulates the console connected to a TV, improving graphics. Disabling emulates handheld mode. Leave OFF if unsure.")
    }

    private func macroRow() -> ConsoleRow {
        .toggle("graphics.macrohle", "Macro HLE", symbol: "gearshape",
                isOn: config.disableMacroHLE.reversed,
                detail: "High-level emulation of GPU Macro code. Improves performance but may cause graphical glitches. Leave OFF if unsure.")
    }

    private func asyncShaderRow() -> ConsoleRow {
        .toggle("graphics.asyncshaders", "Async Shader Compilation (EXPERIMENTAL)", symbol: "bolt.horizontal.circle",
                isOn: config.enableAsyncShaderCompilation,
                detail: "Compiles Vulkan shader pipelines in the background to reduce stalls. Newly seen effects may appear after compilation finishes. May break graphics or cause crashes in some games.")
    }

    private func memoryBudgetRow() -> ConsoleRow {
        .toggle("graphics.memorybudget", "Host Memory Budget Tracking", symbol: "memorychip",
                isOn: config.enableHostMemoryBudgetTracking,
                detail: "Sizes the texture and buffer caches from how much memory this app may actually use, and shrinks them when the system asks for memory back. Turn OFF if \(isGlobal ? "a" : "this") game renders a blank or white screen, or loses geometry after a few seconds.")
    }

    // MARK: Performance overlay

    private func overlayRows() -> [ConsoleRow] {
        let present = panelPresenter
        var rows: [ConsoleRow] = [.header("overlay.header", "Performance Overlay")]

        rows.append(.toggle("overlay.enabled", "Performance Overlay", symbol: "speedometer",
                            isOn: native.performacehud.projectedValue,
                            detail: "Shows framerate, frametime, memory usage, fifo (First In, First Out) and battery info while a game is running."))

        let overlayOn: Bool = native.performacehud.value
        if overlayOn {
            rows.append(.toggle("overlay.battery", "Show Battery Percentage", symbol: "battery.100percent.bolt",
                                isOn: native.showBatteryPercentage.projectedValue))
            rows.append(.toggle("overlay.frametime", "Show Frame Time", symbol: "clock.arrow.2.circlepath",
                                isOn: native.performanceFrameTime(true).projectedValue))
            rows.append(.toggle("overlay.ram", "Show Memory Usage", symbol: "memorychip",
                                isOn: native.performanceRam(true).projectedValue))
            rows.append(.toggle("overlay.fifo", "Show FIFO", symbol: "arrow.left.arrow.right",
                                isOn: native.performanceFIFO.projectedValue))
            rows.append(.toggle("overlay.horizontal", "Horizontal Layout", symbol: "rotate.right",
                                isOn: native.horizontalorvertical.projectedValue,
                                detail: "Changes the Performance Overlay to display horizontally instead of vertically."))
            rows.append(.toggle("overlay.below", "Move Overlay below Screen", symbol: "arrow.uturn.down",
                                isOn: native.overlayBelowScreen(true).projectedValue,
                                detail: "When device is in portrait, the overlay will be moved below the game screen."))
        }

        // Enum setting: take .projectedValue here, with the concrete type, so the RawRepresentable
        // storage is used (a generic Setting<V> would silently read the default).
        let position: Binding<PerformanceOverlayPosition> =
            native.performancePosition(PerformanceOverlayPosition.topRight).projectedValue
        let positionOptions: [(value: PerformanceOverlayPosition, label: String)] =
            PerformanceOverlayPosition.allCases.map { (value: $0, label: $0.displayValue) }
        rows.append(.choice("overlay.position", "Overlay Position", symbol: "rectangle.inset.topright.filled",
                            selection: position, options: positionOptions,
                            detail: "Where the overlay sits on the game screen.",
                            present: present))
        return rows
    }

    // MARK: Controllers (global only)

    private func controllerRows() -> [ConsoleRow] {
        var rows: [ConsoleRow] = [.header("controllers.players.header", "Players")]
        let typeHint = "Choose a player to change the mapping or remove the controller."

        if controllerManager.selectedControllers.isEmpty {
            rows.append(.info("controllers.none", "No Controllers Selected", value: "Keyboard", symbol: "keyboard",
                              detail: "No controllers selected, keyboard will be used."))
        } else {
            for (index, entry) in controllerManager.resolvedSelection.enumerated() {
                let controllerId = entry.id
                let controller = entry.controller
                rows.append(.link("controllers.player.\(index)", "Player \(index + 1)", symbol: "gamecontroller.fill",
                                  value: controller.name,
                                  detail: "Controller settings or remove this player. " + typeHint) {
                    openPlayerOptions(controllerId: controllerId, controller: controller, index: index)
                })
            }
        }

        let available = availableControllers
        rows.append(.link("controllers.add", "Add Controller", symbol: "plus.circle.fill",
                          value: available.isEmpty ? "None available" : nil,
                          detail: "Assigns another connected controller to the next player.",
                          enabled: !available.isEmpty) {
            openAddController()
        })

        if controllerManager.selectedControllers.isEmpty {
            rows.append(.link("controllers.keyboard", "Map Keyboard", symbol: "keyboard",
                              detail: "Choose which keys press each button.") {
                openSheet(.keyboard)
            })
        }

        if pauseMenu != nil { return rows }
        rows.append(.header("controllers.onscreen.header", "Global On-Screen Controller"))
        rows.append(.link("controllers.layout", "Edit Layout", symbol: "formfitting.gamecontroller",
                          detail: "Move and resize the on-screen controller's buttons for every game.") {
            ConsoleSounds.play(.open)
            showingLayoutEditor = true
        })

        let scale: Binding<Float> = native.setting(forKey: "On-ScreenControllerScale", default: Float(1.0)).projectedValue
        rows.append(.slider("controllers.scale", "Scale", symbol: "arrow.up.left.and.arrow.down.right",
                            value: scale, in: 0.1...3.0, step: 0.05, padStep: 0.1,
                            format: { value in String(format: "%.2fx", value) },
                            detail: "Smaller to larger on-screen buttons."))

        let opacity: Binding<Float> = native.setting(forKey: "On-ScreenControllerOpacity", default: Float(1.0)).projectedValue
        rows.append(.slider("controllers.opacity", "Opacity", symbol: "circle.lefthalf.filled",
                            value: opacity, in: 0.05...1.0, step: 0.05, padStep: 0.05,
                            format: { value in String(format: "%.0f%%", value * 100) },
                            detail: "More transparent to less transparent on-screen buttons."))

        rows.append(.toggle("controllers.stickbuttons", "Show Stick Buttons (L3/R3)", symbol: "l.joystick.press.down",
                            isOn: native.stickButton.projectedValue,
                            detail: "Shows L3 and R3 buttons (left and right joystick press) on the virtual controller."))
        rows.append(.toggle("controllers.deselected", "Deselected by Default", symbol: "formfitting.gamecontroller.fill",
                            isOn: native.virtualControllerOffDefault(ProcessInfo.processInfo.isiOSAppOnMac).projectedValue,
                            detail: "Deselects the virtual controller by default, regardless of whether a physical controller is connected."))
        return rows
    }

    private var availableControllers: [BaseController] {
        let selected = controllerManager.selectedControllers
        return controllerManager.allControllers.filter { candidate in !selected.contains(candidate.id) }
    }

    private func openPlayerOptions(controllerId: String, controller: BaseController, index: Int) {
        let actions: [ConsoleAction] = [
            ConsoleAction("Controller Settings", "slider.horizontal.3") {
                openSheet(.mapping(controllerId: controllerId, playerIndex: index))
            },
            ConsoleAction("Remove", "xmark.circle", destructive: true) {
                guard controllerManager.selectedControllers.contains(controllerId) else { return }
                controllerManager.toggleController(controller)
            },
        ]
        presentPanel(ConsolePanelRequest(title: "Player \(index + 1)", subtitle: controller.name, actions: actions))
    }

    private func openAddController() {
        let available = availableControllers
        guard !available.isEmpty else {
            bump()
            return
        }
        let player = controllerManager.selectedControllers.count + 1
        let actions: [ConsoleAction] = available.map { controller in
            ConsoleAction(controller.name, controller.virtual ? "hand.tap.fill" : "gamecontroller.fill",
                          id: "add.\(controller.id)") {
                guard availableControllers.contains(where: { $0.id == controller.id }) else { return }
                controllerManager.selectedControllers.append(controller.id)
            }
        }
        presentPanel(ConsolePanelRequest(title: "Add Controller", subtitle: "Assigns it to Player \(player).",
                                         actions: actions))
    }

    // MARK: Interface

    private func interfaceRows() -> [ConsoleRow] {
        let present = panelPresenter
        var rows: [ConsoleRow] = [.header("interface.header", "Interface")]

        // The console screens draw their own colours, so the classic themes only decided light or dark here.
        let theme = themeManager.currentTheme
        let themeAppearance = theme.backgroundStyle == .systemDefault ? "automatic" : (theme.isDark ? "dark" : "light")
        let appearanceSelection = Binding<String>(
            get: { appearance.isEmpty ? themeAppearance : appearance },
            set: { appearance = $0 }
        )
        let appearanceOptions: [(value: String, label: String)] = [
            (value: "automatic", label: "Automatic"),
            (value: "light", label: "Light"),
            (value: "dark", label: "Dark"),
        ]
        rows.append(.choice("interface.appearance", "Appearance", symbol: "circle.lefthalf.filled",
                            selection: appearanceSelection, options: appearanceOptions,
                            detail: "Light or dark menus. Automatic follows your device's appearance setting.",
                            present: present))

        let space = Binding<Float>(
            get: { Float(ConsoleScreenSpace.bounded(screenPercent)) },
            set: { screenPercent = ConsoleScreenSpace.bounded(Int($0.rounded())) }
        )
        rows.append(.slider("interface.safeScreen", "Safe Screen Space", symbol: "viewfinder",
                            value: space, in: Float(ConsoleScreenSpace.minimum)...Float(ConsoleScreenSpace.full),
                            step: 1, padStep: 1, format: { "\(Int($0))%" },
                            detail: "Lower this until all four corners are visible. Games stay the same size."))
        rows.append(.button("interface.resetSafeScreen", "Reset Screen Space", symbol: "arrow.counterclockwise",
                            enabled: screenPercent != ConsoleScreenSpace.full) {
            screenPercent = ConsoleScreenSpace.full
        })

        // Library View and Toggle Color Green only change the classic Library and Settings tabs, which the
        // console home replaces; they stay in the classic Settings.
        rows.append(.toggle("interface.disabletouch", "Disable Touch", symbol: "hand.point.up.left.fill",
                            isOn: native.disableTouch.projectedValue,
                            detail: "Disables the touch screen (not the virtual controller)."))

        // Same bindings prepare.py injects into SettingsView.
        rows.append(.toggle("interface.consolehome", "Console Home", symbol: "square.grid.3x1.below.line.grid.1x2",
                            isOn: native.consoleHome(true).projectedValue,
                            detail: "Shows your games as a console-style home screen: a row of game tiles with a button dock below. Turn off for the classic Library and Settings tabs."))
        rows.append(.toggle("interface.confirmbutton", ConsoleMenuButtons.confirmTitle, symbol: "b.circle.fill",
                            isOn: $confirmsWithB,
                            detail: ConsoleMenuButtons.confirmDetail))
        rows.append(.toggle("interface.homesounds", "Menu Sounds", symbol: "speaker.wave.2.fill",
                            isOn: $menuSounds,
                            detail: "Plays menu sounds and follows the silent switch."))
        let volume = Binding<Float>(
            get: { Float(ConsoleSounds.boundedVolume(menuVolume)) },
            set: { menuVolume = ConsoleSounds.boundedVolume(Int($0.rounded())) }
        )
        let step = Float(ConsoleSounds.volumeStep)
        rows.append(.slider("interface.menuVolume", "Menu Volume", symbol: "speaker.wave.3.fill",
                            value: volume, in: 0...100, step: step, padStep: step,
                            format: { "\(Int($0))%" },
                            detail: "Adjusts menu sounds and notifications. Game audio stays the same.",
                            enabled: menuSounds))
        rows.append(.toggle("interface.startuppicker", "Choose User at Start-up", symbol: "person.2.fill",
                            isOn: Binding(get: { UserDefaults.standard.object(forKey: "consoleStartupUserPicker") as? Bool ?? true },
                                          set: { UserDefaults.standard.set($0, forKey: "consoleStartupUserPicker") }),
                            detail: "Asks who is playing when the app opens, if there is more than one user."))

        rows.append(.header("interface.library.header", "Library"))
        let sort: Binding<GameSort> = native.gameSort(GameSort.none).projectedValue
        let sortOptions: [(value: GameSort, label: String)] = GameSort.allCases.map { (value: $0, label: $0.displayName) }
        rows.append(.choice("interface.sort", "Library Sort", symbol: "arrow.up.arrow.down",
                            selection: sort, options: sortOptions,
                            detail: "The order of All Games (View More).",
                            present: present,
                            didChange: { ryujinxController.sortGames() }))

        rows.append(.header("interface.app.header", "App"))
        rows.append(menuButtonRow())
        rows.append(.toggle("interface.background", "Keep App in Background", symbol: "location.viewfinder",
                            isOn: native.setting(forKey: "location-enabled", default: false).projectedValue,
                            detail: "Uses Location to keep the app in the background. Does NOT track or store any data."))
        rows.append(.link("interface.appicon", "App Icon Switcher", symbol: "app.badge",
                          detail: "Choose the app's Home Screen icon.") {
            openSheet(.appIcon)
        })
        return rows
    }

    private func menuButtonRow() -> ConsoleRow {
        .info("interface.menubutton", "Menu Button (in-game)", value: "Tap top edge (6 seconds)", symbol: "hand.tap",
              detail: "While a game runs, tap the top edge of the screen to show the menu button for 6 seconds.")
    }

    // MARK: Network

    private func networkRows() -> [ConsoleRow] {
        var rows: [ConsoleRow] = [.header("network.header", "Network")]

        let interfaces = availableIPv4NetworkInterfaces()
        if interfaces.isEmpty {
            rows.append(.info("network.interface", "Network Interface", value: "None found", symbol: "network",
                              detail: "No IPv4 network interface is available right now."))
        } else {
            let interfaceOptions: [(value: String, label: String)] = interfaces.map { (value: $0.name, label: $0.displayName) }
            rows.append(.choice("network.interface", "Network Interface", symbol: "network",
                                selection: networkInterfaceBinding(interfaces), options: interfaceOptions,
                                detail: "The network used for LAN play.",
                                present: panelPresenter))
        }
        return rows + lanRows()
    }

    private func lanRows() -> [ConsoleRow] {
        var rows: [ConsoleRow] = []
        rows.append(.toggle("network.internet", "Guest Internet Access / LAN Mode", symbol: "wifi.router.fill",
                            isOn: lanToggle(config.enableInternetAccess),
                            detail: "Allows the emulated app to connect to the Internet. LAN mode games can connect across devices on the same network, including real consoles. Does NOT connect to official online services. May cause crashes in some games. Leave OFF if unsure."))
        rows.append(.toggle("network.ldnmitm", "ldn_mitm", symbol: "ipad.sizes",
                            isOn: lanToggle(config.ldnMitm),
                            detail: "Modifies local wireless to function as LAN, allowing same-network connections with other Ryujinx instances and modded consoles with ldn_mitm installed. All players must be on the same game version and Wi-Fi network, and every other player must use ldn_mitm too. Allow Local Network access when iOS asks. Leave OFF if unsure."))
        return rows
    }

    /// Turning LAN play on asks for iOS's Local Network permission now rather than mid-game.
    private func lanToggle(_ binding: Binding<Bool>) -> Binding<Bool> {
        Binding(
            get: { binding.wrappedValue },
            set: { isOn in
                binding.wrappedValue = isOn
                if isOn { LocalNetworkAccess.request() }
            }
        )
    }

    /// Same as SettingsView.selectedNetworkInterfaceId.
    private func networkInterfaceBinding(_ interfaces: [IPv4NetworkInterface]) -> Binding<String> {
        Binding<String>(
            get: {
                let configuredId = config.wrappedValue.multiplayerLanInterfaceId
                return interfaces.contains(where: { $0.name == configuredId })
                    ? configuredId
                    : interfaces.first?.name ?? "0"
            },
            set: { interfaceId in
                var options = config.wrappedValue
                options.resolveMultiplayerLanInterface(preferredInterfaceId: interfaceId)
                config.wrappedValue = options
            }
        )
    }

    // MARK: Data management (global only)

    private func dataRows() -> [ConsoleRow] {
        var rows: [ConsoleRow] = [.header("data.folders.header", "External ROM Folders")]

        for (index, bookmark) in romFolders.bookmarks.enumerated() {
            let name = romFolders.getUrl(from: bookmark)?.lastPathComponent ?? "Unknown"
            rows.append(.link("data.folder.\(index)", name, symbol: "folder.fill",
                              detail: "Games in this folder appear in your library. Select it to remove the folder.") {
                confirmRemoveFolder(bookmark, name: name)
            })
        }
        rows.append(.link("data.folders.add", "Add Folder", symbol: "plus.circle.fill",
                          detail: "Adds a folder from Files; its games appear in your library.") {
            importROMFolder()
        })

        rows.append(.header("data.cache.header", "Cache"))
        rows.append(.button("data.cache.clear", "Clear All Shader Cache", symbol: "trash", destructive: true,
                            detail: "Deletes the cached shaders of every game. They are rebuilt as you play.") {
            confirmClearShaderCache()
        })

        // Every game with saved shaders, largest first. Homebrew can share a title ID; list it once.
        var listed = Set<String>()
        let games = ryujinxController.games
            .filter { (shaderStorage[$0.titleId]?.bytes ?? 0) > 0 && listed.insert($0.titleId).inserted }
            .sorted { (shaderStorage[$0.titleId]?.bytes ?? 0) > (shaderStorage[$1.titleId]?.bytes ?? 0) }
        if !games.isEmpty {
            rows.append(.header("data.shaders.header", "Shaders by Game"))
            for game in games {
                rows.append(.link("data.shaders.\(game.titleId)", game.titleName, symbol: "sparkles",
                                  value: shaderStorage[game.titleId]?.summary,
                                  detail: "Select it to clear this game's saved shaders.") {
                    confirmClearShaders(titleId: game.titleId, name: game.titleName) { ryujinxController.clearShaderCache(game) }
                })
            }
        }
        return rows
    }

    private func confirmRemoveFolder(_ bookmark: Data, name: String) {
        let actions: [ConsoleAction] = [
            ConsoleAction("Cancel", "xmark") { ConsoleSounds.play(.close) },
            ConsoleAction("Remove Folder", "folder.badge.minus", destructive: true) {
                romFolders.bookmarks.removeAll(where: { $0 == bookmark })
                ryujinxController.loadGames()
            },
        ]
        presentPanel(ConsolePanelRequest(title: "Remove \(name)?",
                                         subtitle: "The folder and its files stay in Files; its games leave the library.",
                                         actions: actions))
    }

    /// The document picker is UIKit; the page stops listening until it reports back.
    private func importROMFolder() {
        ConsoleSounds.play(.open)
        importing = true
        FileImporterManager.shared.importFiles(types: [.folder]) { result in
            importing = false
            guard case .success(let urls) = result, !urls.isEmpty else {
                ConsoleSounds.play(.close)
                return
            }
            let added = urls.filter { romFolders.addFolder(url: $0) }
            if !added.isEmpty { ryujinxController.loadGames() }
            if added.count != urls.count {
                presentPanel(ConsolePanelRequest(title: "Could not add folder",
                    subtitle: "Check that the folder is available in Files.",
                    actions: [ConsoleAction("OK", "checkmark") {}]), sound: .error)
            } else {
                ConsoleSounds.play(.select)
            }
        }
    }

    private func confirmClearShaderCache() {
        let actions: [ConsoleAction] = [
            ConsoleAction("Cancel", "xmark") { ConsoleSounds.play(.close) },
            ConsoleAction("Delete", "trash.fill", destructive: true, keepsPanel: true) {
                ryujinxController.clearShaderCache(nil, withConfirmation: false)
                shaderRefresh += 1
                presentPanel(ConsolePanelRequest(title: "Shader Cache Deleted",
                                                 subtitle: "All cached shaders have been deleted.",
                                                 actions: [ConsoleAction("OK", "checkmark") {}]))
            },
        ]
        presentPanel(ConsolePanelRequest(title: "Delete all shader cache?",
                                         subtitle: "Every game rebuilds its shaders the next time it runs.",
                                         actions: actions))
    }

    // MARK: System

    private func languageRows(present: @escaping (ConsolePanelRequest) -> Void) -> [ConsoleRow] {
        let languageOptions: [(value: SystemLanguage, label: String)] = SystemLanguage.allCases.map { (value: $0, label: $0.displayName) }
        let regionOptions: [(value: NativeRegionCode, label: String)] = NativeRegionCode.allCases.map { (value: $0, label: $0.displayName) }
        return [
            .header("system.language.header", "Language & Region"),
            .choice("system.language", "System Language", symbol: "globe",
                    selection: config.systemLanguage, options: languageOptions,
                    detail: "The language games are told the system uses.",
                    present: present),
            .choice("system.region", "Region", symbol: "map",
                    selection: config.systemRegion, options: regionOptions,
                    detail: "The region games are told the system belongs to.",
                    present: present),
        ]
    }

    private func memoryManagerRow(present: @escaping (ConsolePanelRequest) -> Void) -> ConsoleRow {
        let memoryOptions: [(value: MemoryManagerMode, label: String)] = ConsoleSettingsView.memoryManagerModes.map {
            (value: $0.0, label: $0.1)
        }
        return .choice("system.memorymanager", "Memory Manager Mode", symbol: "cpu",
                       selection: config.memoryManagerMode, options: memoryOptions,
                       detail: "How guest memory is mapped. Host modes are fast; Software is slow but safest.",
                       present: present)
    }

    private func systemRows() -> [ConsoleRow] {
        let present = panelPresenter
        var rows = languageRows(present: present)
        rows.append(.header("system.cpu.header", "CPU Configuration"))
        rows.append(memoryManagerRow(present: present))
        rows.append(.toggle("system.threadpriority", GameThreadPriority.title, symbol: "gauge.with.dots.needle.67percent",
                            isOn: $prioritizeGameThreads,
                            detail: GameThreadPriority.detail))
        rows.append(.toggle("system.speedreport", SpeedReport.title, symbol: "chart.xyaxis.line",
                            isOn: $speedReport,
                            detail: SpeedReport.detail))

        rows.append(.header("system.jit.header", "JIT & Updates"))
        let jitProvider: Binding<JITProvider> = native.jitProvider(JITProvider.stikdebug).projectedValue
        let jitOptions: [(value: JITProvider, label: String)] = JITProvider.allCases.map { (value: $0, label: $0.displayName) }
        rows.append(.choice("system.jitprovider", "JIT Enabler", symbol: "bolt.fill",
                            selection: jitProvider, options: jitOptions,
                            detail: "The app used to enable JIT when a game starts.",
                            present: present))

        let model = UIDevice.modelName
        if !model.contains("Mac") || !ProcessInfo.processInfo.isiOSAppOnMac {
            rows.append(.info("system.dualmapped", "Dual Mapped JIT", value: "Always On", symbol: "light.strip.2"))
        } else {
            rows.append(.toggle("system.dualmapped", "Dual Mapped JIT", symbol: "light.strip.2",
                                isOn: native.setting(forKey: "DUAL_MAPPED_JIT", default: false).projectedValue))
        }

        rows.append(.toggle("system.updates", "Check for Updates", symbol: "square.and.arrow.down",
                            isOn: native.checkForUpdate(true).projectedValue,
                            detail: "Automatically checks for updates on launch."))
        return rows
    }

    // MARK: Advanced

    private func advancedRows() -> [ConsoleRow] {
        var rows: [ConsoleRow] = [.header("advanced.logging.header", "Debug Logging")]

        rows.append(.toggle("advanced.debuglogs", "Debug Logs", symbol: "exclamationmark.bubble",
                            isOn: config.loggingEnableDebug,
                            detail: "Prints debug log messages. Only enable if asked by a staff member, it degrades performance and makes logs harder to read."))
        rows.append(.toggle("advanced.tracelogs", "Trace Logs", symbol: "waveform.path",
                            isOn: config.loggingEnableTrace,
                            detail: "Prints trace log messages. Does not affect performance."))
        rows.append(.toggle("advanced.stdout", "Write Logs to stdout", symbol: "hammer",
                            isOn: native.writeStdout.projectedValue,
                            detail: "Write logs to stdout, disabling the default log file output."))

        rows.append(.header("advanced.behaviour.header", "Behaviour"))
        rows.append(.toggle("advanced.fschecks", "Disable FS Integrity Checks", symbol: "checkmark.shield",
                            isOn: config.disableFsIntegrityChecks,
                            detail: "Checks for corrupt files when booting. Hash errors appear in the log if corruption is found. Leave OFF if unsure."))
        rows.append(.toggle("advanced.ignorejit", "Ignore JIT Popup", symbol: "cpu",
                            isOn: native.ignoreJIT.projectedValue,
                            detail: "Ignores the JIT popup and tries to load the game regardless."))
        rows.append(.button("advanced.setup", "Show Setup Screen", symbol: "sparkles",
                            detail: "Shows the first-launch setup again.") {
            hasSetupFinished = false
        })

        rows.append(contentsOf: memoryRows())

        rows.append(.header("advanced.systeminfo.header", "System Info"))
        rows.append(.link("advanced.memorytester", "Memory Limit Tester", symbol: "gauge.with.dots.needle.bottom.50percent",
                          detail: "Tests the memory limit of your device by allocating RAM until the app crashes; opening it again afterwards shows the result.") {
            openSheet(.memoryTest)
        })
        return rows
    }

    private func expandRAMRow() -> ConsoleRow {
        // Kept as in the originals (a byte count compared with 5723), so behaviour does not change.
        let lowMemory = ProcessInfo.processInfo.physicalMemory < 5723
        var detail = "Uses an alternative memory mode with 8 GiB DRAM to mimic a development unit. Only useful for high-res texture packs or 4K mods. Does NOT improve performance. Leave OFF if unsure."
        if lowMemory {
            detail += " Expand Guest RAM requires at least 6 GB of physical memory."
        }
        return .toggle("advanced.expandram", "Expand Guest RAM", symbol: "memorychip.fill",
                       isOn: config.expandRAM, detail: detail, enabled: !lowMemory)
    }

    private func missingServicesRow() -> ConsoleRow {
        .toggle("advanced.missingservices", "Ignore Missing Services", symbol: "waveform.path",
                isOn: config.ignoreMissingServices,
                detail: "Ignores unimplemented system services. May help bypass crashes on certain games. Leave OFF if unsure.")
    }

    private func memoryRows() -> [ConsoleRow] {
        var rows: [ConsoleRow] = [.header("advanced.memory.header", "Memory"), expandRAMRow(), missingServicesRow()]
        let donorSupported = RamDonor.isSupported
        let missingHelper = donorSupported ? "" : " Donate Guest RAM needs the memory helper, which is missing from however you sideloaded this."
        rows.append(.toggle("advanced.donateram", "Donate Guest RAM", symbol: "externaldrive.connected.to.line.below",
                            isOn: native.donateGuestMemory(true).projectedValue,
                            detail: "Holds guest RAM in helper processes so it counts against their memory limits instead of MeloNX's. Experimental: the helpers can be killed under memory pressure, which ends the game. Leave ON if unsure." + missingHelper,
                            enabled: donorSupported))
        rows.append(.toggle("advanced.donategpu", "Donate GPU Buffers", symbol: "memorychip",
                            isOn: native.donateGpuBuffers(false).projectedValue,
                            detail: "Reserves up to 512 MiB in memory helpers for eligible GPU buffers and uploads. May reduce MeloNX's memory footprint in large scenes; does not move texture allocations. Experimental, requires a game restart. Falls back to normal memory when unavailable." + missingHelper,
                            enabled: donorSupported))
        let donatingGuest: Bool = native.donateGuestMemory(true).value
        let donatingGpu: Bool = native.donateGpuBuffers(false).value
        rows.append(.toggle("advanced.killdonors", "Kill Helpers After Mapping", symbol: "xmark.octagon",
                            isOn: native.killDonorsAfterMapping(true).projectedValue,
                            detail: "Kills the memory helpers as soon as their memory has been mapped, then keeps running on it. Leave ON if unsure." + missingHelper,
                            enabled: donorSupported && (donatingGuest || donatingGpu)))
        return rows
    }

    private func systemInfoRows(prefix: String) -> [ConsoleRow] {
        var rows: [ConsoleRow] = [
            .info("\(prefix).pagesize", "Page Size", value: String(Int(getpagesize())), symbol: "doc.plaintext"),
        ]
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let bounds = scene.windows.first?.bounds {
            rows.append(.info("\(prefix).appresolution", "App Resolution",
                              value: "\(Int(bounds.width))\u{00D7}\(Int(bounds.height))", symbol: "rectangle.dashed"))
        }
        return rows
    }

    // MARK: About (global only)

    private func aboutRows() -> [ConsoleRow] {
        var rows: [ConsoleRow] = [.header("about.status.header", "Status")]
        let jit = jitStatus
        rows.append(.info("about.jit", "JIT", value: jit.text,
                          symbol: jit.enabled ? "checkmark.circle.fill" : "xmark.octagon.fill"))
        rows.append(.info("about.version", "Ryu Version", value: "\(RyuBuildInfo.version) (build \(RyuBuildInfo.build))",
                          symbol: "number",
                          detail: "This app's own release number. The build number goes up with every new IPA."))
        rows.append(.info("about.ryubing", "Ryubing Core", value: "\(RyuBuildInfo.ryubingVersion) \u{00B7} \(RyuBuildInfo.ryubingCommit)",
                          symbol: "cpu",
                          detail: RyuBuildInfo.ryubingBackports.isEmpty
                            ? "The emulator engine this build is made from."
                            : "The emulator engine this build is made from, plus " + RyuBuildInfo.ryubingBackports + "."))
        rows.append(.info("about.melonx", "MeloNX Base", value: "\(RyuBuildInfo.melonxVersion) \u{00B7} \(RyuBuildInfo.melonxCommit)",
                          symbol: "app.badge",
                          detail: "The MeloNX app this build's interface is based on."))

        rows.append(.header("about.device.header", "Device"))
        rows.append(.info("about.device", "Device", value: UIDevice.modelName, symbol: deviceIcon))
        rows.append(.info("about.system", "System", value: systemVersionString, symbol: "applelogo"))
        rows.append(.info("about.memory", "Memory", value: memoryText, symbol: "memorychip.fill"))
        rows.append(contentsOf: entitlementRows())
        rows.append(contentsOf: liveContainerRows())
        rows.append(contentsOf: systemInfoRows(prefix: "about"))

        rows.append(.header("about.credits.header", "Reference/Credits"))
        rows.append(.info("about.credits.sketchfab", "Cartridge Model", value: "crocoman2019", symbol: "cube",
                          detail: "https://skfb.ly/oL6So by crocoman2019 is licensed under Creative Commons Attribution (https://creativecommons.org/licenses/by/4.0/)."))
        rows.append(.info("about.credits.printables", "Cartridge Model", value: "@link270_69760", symbol: "cube",
                          detail: "https://www.printables.com/model/31474-nintendo-switch-cartridge by @link270_69760 is licensed under Creative Commons Attribution (https://creativecommons.org/licenses/by/4.0/)."))
        rows.append(.info("about.credits.socket", "3D Cartridge Inspiration", value: "@depmots", symbol: "sparkles",
                          detail: "Socket by @depmots (https://depmots.com/socket) was the inspiration for the 3D cartridge look."))
        return rows
    }

    private func entitlementRows() -> [ConsoleRow] {
        guard !ProcessInfo.processInfo.isiOSAppOnMac else {
            return [.info("about.memorylimit", "Increased Memory Limit", value: "Not needed (macOS)", symbol: "memorychip")]
        }
        let guideURL = "https://git.ryujinx.app/projects/MeloNX#entitlements"
        var rows: [ConsoleRow] = []

        let memoryLimit = checkAppEntitlement("com.apple.developer.kernel.increased-memory-limit")
        if memoryLimit {
            rows.append(.info("about.memorylimit", "Increased Memory Limit", value: "Enabled", symbol: "memorychip"))
        } else {
            rows.append(.link("about.memorylimit", "Increased Memory Limit", symbol: "memorychip", value: "Disabled",
                              detail: "Opens the guide to the entitlements MeloNX needs.") {
                ConsoleSettingsView.openURL(guideURL)
            })
        }

        let extended = checkAppEntitlement("com.apple.developer.kernel.extended-virtual-addressing")
        if extended {
            rows.append(.info("about.extendedva", "Extended Virtual Addressing", value: "Enabled", symbol: "memorychip"))
        } else if AppEnvironment.shared.requiresExtendedVirtualAddressing() {
            rows.append(.link("about.extendedva", "Extended Virtual Addressing", symbol: "memorychip", value: "Disabled",
                              detail: "This device needs it. Opens the guide to the entitlements MeloNX needs.") {
                ConsoleSettingsView.openURL(guideURL)
            })
        }
        return rows
    }

    private func liveContainerRows() -> [ConsoleRow] {
        let environment = AppEnvironment.shared
        guard !ProcessInfo.processInfo.isiOSAppOnMac else { return [] }
        if let bundle = environment.lcBundle, environment.isInLiveContainer, !environment.isInMultitask {
            let info = bundle.infoDictionary
            let version = info?["CFBundleShortVersionString"] as? String ?? (info?["CFBundleVersion"] as? String ?? "Unknown")
            let build = info?["LCVersionInfo"] as? String ?? ""
            return [.info("about.livecontainer", "LiveContainer", value: "v\(version) \(build)", symbol: "app.fill")]
        }
        if environment.isInMultitask {
            return [.info("about.livecontainer", "LiveContainer", value: "Multitask", symbol: "app.fill")]
        }
        return []
    }

    private func confirmRemoveGameSettings(_ game: GameInfo) {
        let actions: [ConsoleAction] = [
            ConsoleAction("Cancel", "xmark") { ConsoleSounds.play(.close) },
            ConsoleAction("Use Normal Settings", "arrow.counterclockwise", destructive: true) {
                // Same as PerGameSettingsView's Remove button.
                if ryujinxController.removePerGameConfig(game.titleId) {
                    native.reset()
                    ConsoleSounds.play(.select)
                    onClose()
                } else {
                    ConsoleSounds.play(.error)
                }
            },
        ]
        presentPanel(ConsolePanelRequest(title: "Use Normal Settings?",
                                         subtitle: "Everything you changed for \(game.titleName) only is removed. This cannot be undone.",
                                         actions: actions))
    }

    // MARK: Device information (same text as SettingsView)

    private var jitStatus: (text: String, enabled: Bool) {
        let enabled = ryujinxController.isJITEnabled
        if ProcessInfo.processInfo.isiOSAppOnMac && !checkAppEntitlement("get-task-allow") {
            return ("JIT Enabled (macOS)", enabled)
        }
        if !checkAppEntitlement("get-task-allow") &&
            !checkAppEntitlement("com.apple.security.cs.allow-jit") &&
            !checkAppEntitlement("dynamic-codesigning") &&
            !enabled {
            return ("No JIT Support", false)
        }
        return (enabled ? "JIT Enabled" : "JIT Not Acquired", enabled)
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"
    }

    private var deviceIcon: String {
        let model = UIDevice.modelName
        if model.contains("iPad") { return "ipad" }
        if model.contains("iPhone") { return "iphone" }
        return "desktopcomputer"
    }

    private var memoryText: String {
        let totalMemory = ProcessInfo.processInfo.physicalMemory
        let divisor = ProcessInfo.processInfo.isiOSAppOnMac ? (1024 * 1024 * 1024) : 1_000_000_000
        return String(format: "%.0f GB", Double(totalMemory) / Double(divisor))
    }

    private var systemVersionString: String {
        let versionPart = ProcessInfo.processInfo.operatingSystemVersionString
            .replacingOccurrences(of: "Version ", with: "")
        let parts = versionPart.components(separatedBy: " (Build ")
        let osName = ProcessInfo.processInfo.isiOSAppOnMac ? "macOS" : UIDevice.current.systemName
        if parts.count == 2 {
            let build = parts[1].replacingOccurrences(of: ")", with: "")
            return "\(osName) \(parts[0]) (\(build))"
        }
        return "\(osName) \(UIDevice.current.systemVersion)"
    }

    // MARK: Static helpers

    private static let supportsMetal4: Bool = MetalFxBridge.supportsMetal4

    private static let memoryManagerModes: [(MemoryManagerMode, String)] = [
        (.hostMapped, "Host (fast)"),
        (.hostMappedUnsafe, "Host Unchecked (fast, unstable / unsafe)"),
        (.softwarePageTable, "Software (slow)"),
    ]

    private static func openURL(_ string: String) {
        guard let url = URL(string: string) else { return }
        UIApplication.shared.open(url)
    }

    private static func resolutionText(_ lines: Float) -> String {
        lines.toOneDecimalString() + "p"
    }

    private static func scaleText(_ scale: Float, base: Float) -> String {
        String(format: "%.2fx", scale) + " \u{00B7} " + resolutionText(base * scale)
    }

    private static func anisotropyText(_ value: Float) -> String {
        if value < 0 { return "Auto" }
        if value == 0 { return "Off" }
        return String(format: "%.1fx", value)
    }

    private static func percentText(_ value: Float) -> String {
        String(format: "%.0f%%", value)
    }

    private static func metalFxScaleText(_ value: Float) -> String {
        if value >= 3.05 { return "Host" }
        return String(format: "%.1fx", value)
    }

    private static func presetLabel(_ preset: UpscalePreset) -> String {
        if preset == .manual { return preset.name }
        return preset.name + " \u{00B7} " + String(format: "%.1f", preset.ratio) + "x"
    }

    /// VSyncMode.displayName names the console; the page uses a neutral label for that mode.
    private static func vSyncLabel(_ mode: VSyncMode) -> String {
        switch mode {
        case .switchMode: return "Standard"
        case .unbounded: return mode.displayName
        case .custom: return mode.displayName
        }
    }
}
