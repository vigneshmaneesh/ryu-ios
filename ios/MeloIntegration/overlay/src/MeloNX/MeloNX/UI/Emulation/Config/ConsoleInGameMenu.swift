//
//  ConsoleInGameMenu.swift
//  MeloNX
//
//  Ryu integration: the in-game menu used while Console Home is on. The game is paused
//  underneath. Touch opens it. The pause-only input host routes the controller
//  to the visible page while the menu owns the pause.
//  EmulationView owns pausing, resuming and closing the game; this view only reports the choice.
//

import SwiftUI
import UIKit
import Combine

struct ConsoleInGameMenu: View {
    /// How the menu was left. EmulationView decides what happens to the pause state.
    enum Exit {
        /// Resume: close and unpause.
        case resume
        /// Back, or a tap outside the card: close and unpause (only the sound differs from Resume).
        case dismiss
        /// Close and unpause; the engine saves its first frame after resuming (never the menu).
        case screenshot
        /// Confirmed Close Game: stop emulation.
        case closeGame
    }

    let game: GameInfo
    let canSwitchDockedMode: Bool
    @Binding var rotationLocked: Bool
    let onExit: (Exit) -> Void

    @ObservedObject private var ryujinxController: RyujinxController
    @ObservedObject private var nativeSettings = NativeSettingsManager.shared
    @ObservedObject private var liveRender = LiveRenderSettings.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.colorScheme) private var scheme
    @State private var focus = "resume"
    @State private var page: Page = .main
    @State private var showControllers = false
    @State private var appeared = false
    @State private var savedRender = false

    private enum Page {
        case main
        case resolution
        case confirmClose
    }

    init(game: GameInfo, canSwitchDockedMode: Bool, rotationLocked: Binding<Bool>,
         ryujinxController: RyujinxController, onExit: @escaping (Exit) -> Void) {
        self.game = game
        self.canSwitchDockedMode = canSwitchDockedMode
        self._rotationLocked = rotationLocked
        self._ryujinxController = ObservedObject(wrappedValue: ryujinxController)
        self.onExit = onExit
    }

    private var palette: ConsolePalette { ConsolePalette(scheme) }

    private static let notReady = "Available once the game has loaded"

    var body: some View {
        ZStack {
            Color.black.opacity(0.5)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { dismissMenu() }
                .accessibilityLabel("Close menu")
                .accessibilityAddTraits(.isButton)

            GeometryReader { geo in
                let layout = MenuLayout(size: geo.size)
                card(layout)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .consoleNavigation(isActive: !showControllers) { handle($0) }
        .allowsHitTesting(!showControllers)
        .accessibilityHidden(showControllers)
        .fontDesign(.rounded)
        .accessibilityAction(.escape) { goBack() }
        .onAppear {
            withAnimation(reduceMotion ? Animation.easeOut(duration: 0.15) : Animation.spring(response: 0.3, dampingFraction: 0.85)) {
                appeared = true
            }
        }
        .overlay {
            if showControllers {
                ConsoleSettingsView(controllersOnly: true) { showControllers = false }
            }
        }
    }

    // MARK: - Layout

    /// Scaled from the space available, like ConsolePanelView: larger on iPad, tighter on a short
    /// iPhone landscape screen, where the rows scroll if they still do not fit.
    private struct MenuLayout {
        let scale: CGFloat
        let width: CGFloat
        let margin: CGFloat
        let maxHeight: CGFloat

        init(size: CGSize) {
            let s = min(max(min(size.height / 400, size.width / 640), 0.85), 1.35)
            scale = s
            margin = 16 * s
            width = max(min(440 * s, size.width - 2 * margin), 200)
            maxHeight = max(size.height - 2 * margin, 200)
        }
    }

    private func card(_ layout: MenuLayout) -> some View {
        let s = layout.scale
        let shape = RoundedRectangle(cornerRadius: 22 * s, style: .continuous)
        return VStack(spacing: 0) {
            header(s)
            Rectangle()
                .fill(palette.separator)
                .frame(height: 1)
            ViewThatFits(in: .vertical) {
                pageContent(s)
                ScrollViewReader { proxy in
                    ScrollView {
                        pageContent(s)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .contentMargins(.vertical, 6, for: .scrollContent)
                    .task(id: focus) {
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                            proxy.scrollTo(focus)
                        }
                    }
                }
            }
            Rectangle()
                .fill(palette.separator)
                .frame(height: 1)
            footer(s)
        }
        .frame(width: layout.width)
        .frame(maxHeight: layout.maxHeight)
        .background { shape.fill(palette.panel) }
        .overlay { shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1) }
        .clipShape(shape)
        .contentShape(shape)
        .shadow(color: .black.opacity(0.35), radius: 24 * s, y: 8 * s)
        .scaleEffect(appeared || reduceMotion ? 1 : 0.94)
        .opacity(appeared ? 1 : 0)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("emulation.console-menu")
    }

    // MARK: - Header and footer

    private func header(_ s: CGFloat) -> some View {
        HStack(spacing: 12 * s) {
            gameIcon(side: 52 * s)
            VStack(alignment: .leading, spacing: 5 * s) {
                Text(game.titleName)
                    .font(.system(size: 18 * s, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.ink)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                HStack(spacing: 5 * s) {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 10 * s, weight: .bold, design: .rounded))
                    Text("Paused")
                        .font(.system(size: 13 * s, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(palette.title)
                .padding(.horizontal, 9 * s)
                .padding(.vertical, 3 * s)
                .background { Capsule().fill(palette.title.opacity(0.16)) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18 * s)
        .padding(.top, 16 * s)
        .padding(.bottom, 12 * s)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func gameIcon(side: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.2, style: .continuous)
        return Group {
            if let image = ConsoleIconCache.image(for: game) {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                ZStack {
                    palette.tilePlaceholder
                    Image(systemName: "gamecontroller.fill")
                        .font(.system(size: side * 0.4))
                        .foregroundStyle(palette.ink.opacity(0.7))
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1) }
        .accessibilityHidden(true)
    }

    private func footer(_ s: CGFloat) -> some View {
        let backTitle: String = page == .main ? "Back to Game" : "Back"
        return HStack(spacing: 12 * s) {
            Button { handle(.confirm) } label: {
                ConsoleHint(symbol: "a.circle.fill", text: "Select", size: 13 * s)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(palette.ink)
            Spacer(minLength: 8 * s)
            Button {
                goBack()
            } label: {
                ConsoleHint(symbol: "b.circle.fill", text: backTitle, size: 13 * s)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(palette.ink)
            .accessibilityLabel(backTitle)
            .accessibilityIdentifier("emulation.console-menu.back")
        }
        .padding(.horizontal, 18 * s)
        .padding(.vertical, 2 * s)
    }

    // MARK: - Pages

    @ViewBuilder
    private func pageContent(_ s: CGFloat) -> some View {
        switch page {
        case .main:
            itemList(mainItems, scale: s)
                .transition(.opacity)
        case .resolution:
            itemList(resolutionItems, scale: s)
                .transition(.opacity)
        case .confirmClose:
            confirmClose(s)
                .transition(.opacity)
        }
    }

    // Touch and controller selection use the same ordered list and actions.
    private struct Item: Identifiable {
        let id: String
        let title: String
        var symbol: String? = nil
        var detail: String? = nil
        var trailing: RowLabel.Trailing = .plain
        var destructive = false
        var enabled = true
        var section: String? = nil
        let action: () -> Void
    }

    private var mainItems: [Item] {
        let hudOn = nativeSettings.performacehud(false).projectedValue.wrappedValue
        var items: [Item] = []
        func add(_ id: String, _ title: String, symbol: String, detail: String? = nil,
                 trailing: RowLabel.Trailing = .plain, destructive: Bool = false,
                 enabled: Bool = true, action: @escaping () -> Void) {
            items.append(Item(id: id, title: title, symbol: symbol, detail: detail,
                              trailing: trailing, destructive: destructive, enabled: enabled, action: action))
        }

        add("resume", "Resume", symbol: "play.fill") {
            ConsoleSounds.play(.select)
            onExit(.resume)
        }

        add("docked", "Docked Mode", symbol: "dock.rectangle",
            detail: canSwitchDockedMode ? nil : Self.notReady,
            trailing: .toggle(ryujinxController.isSessionDocked),
            enabled: canSwitchDockedMode) {
            toggleDocked()
        }

        if liveRender.isActive {
            add("resolution", "Resolution & Upscaler", symbol: "aspectratio",
                detail: canSwitchDockedMode ? nil : Self.notReady,
                trailing: .chevron, enabled: canSwitchDockedMode) {
                ConsoleSounds.play(.open)
                savedRender = false
                show(.resolution)
            }
        }

        add("performance", "Performance Overlay", symbol: "gauge.with.dots.needle.50percent",
            trailing: .toggle(hudOn)) {
            togglePerformanceOverlay()
        }

        add("screenshot", "Save Screenshot", symbol: "camera",
            detail: canSwitchDockedMode ? "Saves the game screen to Photos" : Self.notReady,
            enabled: canSwitchDockedMode) {
            ConsoleSounds.play(.select)
            onExit(.screenshot)
        }

        add("controllers", "Controllers", symbol: "gamecontroller", trailing: .chevron) {
            ConsoleSounds.play(.open)
            showControllers = true
        }

        if UIDevice.current.userInterfaceIdiom == .phone {
            add("rotation", "Rotation Lock", symbol: rotationLocked ? "lock" : "lock.open",
                trailing: .toggle(rotationLocked)) {
                toggleRotationLock()
            }
        }

        add("close", "Close Game", symbol: "xmark.circle", destructive: true) {
            ConsoleSounds.play(.open)
            show(.confirmClose)
        }

        return items
    }

    private var resolutionItems: [Item] {
        let docked = ryujinxController.isSessionDocked
        let selected = liveRender.selectedChoiceId
        var items: [Item] = []
        for (index, choice) in liveRender.choices.enumerated() {
            items.append(Item(id: "resolution.\(choice.id)", title: liveRender.label(for: choice, docked: docked),
                              trailing: .check(choice.id == selected), section: index == 0 ? "Render Resolution" : nil,
                              action: { pickResolution(choice.id) }))
        }
        for (index, filter) in ScalingFilter.allCases.enumerated() {
            items.append(Item(id: "upscaler.\(filter.id)", title: filter.displayName,
                              trailing: .check(filter == liveRender.filter), section: index == 0 ? "Upscaler" : nil,
                              action: { pickFilter(filter) }))
        }
        let title = liveRender.saveTarget(ryujinxController) == .game
            ? "Save to This Game's Settings" : "Save to Global Settings"
        items.append(Item(id: "resolution.save", title: savedRender ? "Saved" : title,
                          symbol: "square.and.arrow.down", trailing: savedRender ? .check(true) : .plain, action: {
            liveRender.save(to: ryujinxController)
            ConsoleSounds.play(.select)
            withAnimation(.easeOut(duration: 0.15)) { savedRender = true }
        }))
        return items
    }

    private func itemList(_ items: [Item], scale s: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6 * s) {
            if page == .resolution {
                VStack(alignment: .leading, spacing: 3 * s) {
                    Text("Resolution & Upscaler")
                        .font(.system(size: 17 * s, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text("Changes show as soon as the game resumes. Save keeps them for next time.")
                        .font(.system(size: 13 * s, design: .rounded))
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 6 * s)
                .padding(.bottom, 2 * s)
            }
            ForEach(items) { item in
                VStack(spacing: 6 * s) {
                    if let section = item.section { sectionLabel(section, s) }
                    row(item, scale: s)
                }
                .id(item.id)
            }
        }
        .padding(.horizontal, 12 * s)
        .padding(.vertical, 10 * s)
        .onChange(of: items.filter(\.enabled).map(\.id)) { _, ids in
            if !ids.contains(focus), let first = ids.first { focus = first }
        }
    }

    private func confirmClose(_ s: CGFloat) -> some View {
        VStack(spacing: 12 * s) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 34 * s, weight: .semibold))
                .foregroundStyle(palette.destructive)
                .accessibilityHidden(true)
            VStack(spacing: 4 * s) {
                Text("Close this game?")
                    .font(.system(size: 18 * s, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.ink)
                Text("Unsaved progress will be lost.")
                    .font(.system(size: 15 * s, design: .rounded))
                    .foregroundStyle(palette.secondaryInk)
            }
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine)

            HStack(spacing: 10 * s) {
                Button { goBack() } label: {
                    Text("Cancel")
                        .font(.system(size: 16 * s, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.ink)
                }
                .buttonStyle(PillStyle(fill: palette.surfaceFocused, scale: s, reduceMotion: reduceMotion))
                .overlay { if focus == "cancel" { ConsoleSelectionRing(cornerRadius: 18 * s, width: 3) } }
                .id("cancel")
                .accessibilityIdentifier("emulation.console-menu.close.cancel")

                Button { confirmExit() } label: {
                    Text("Close Game")
                        .font(.system(size: 16 * s, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white)
                }
                .buttonStyle(PillStyle(fill: palette.destructive.opacity(0.85), scale: s, reduceMotion: reduceMotion))
                .overlay { if focus == "confirm" { ConsoleSelectionRing(cornerRadius: 18 * s, width: 3) } }
                .id("confirm")
                .accessibilityIdentifier("emulation.console-menu.close.confirm")
            }
            .padding(.top, 4 * s)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 18 * s)
        .padding(.vertical, 16 * s)
    }

    private func sectionLabel(_ text: String, _ s: CGFloat) -> some View {
        Text(text.uppercased())
            .font(.system(size: 12 * s, weight: .semibold, design: .rounded))
            .foregroundStyle(palette.secondaryInk)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6 * s)
            .padding(.top, 6 * s)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Rows

    private func row(_ item: Item, scale s: CGFloat) -> some View {
        Button {
            focus = item.id
            item.action()
        } label: {
            RowLabel(title: item.title, symbol: item.symbol, detail: item.detail, trailing: item.trailing,
                     destructive: item.destructive, palette: palette, scale: s)
        }
        .buttonStyle(RowStyle(palette: palette, scale: s, reduceMotion: reduceMotion))
        .overlay {
            if focus == item.id && item.enabled {
                ConsoleSelectionRing(cornerRadius: 14 * s, width: 3)
                    .allowsHitTesting(false)
            }
        }
        .disabled(!item.enabled)
        .accessibilityValue(item.trailing.accessibilityValue)
        .accessibilityAddTraits(item.trailing.isSelected ? .isSelected : [])
        .accessibilityIdentifier("emulation.console-menu.\(item.id)")
    }

    // MARK: - Actions

    private func handle(_ event: MenuNavigation) {
        guard !showControllers, !ConsoleUIKit.isPresenting, ryujinxController.isPaused,
              ryujinxController.wasManuallyPaused else { return }
        if event == .cancel { goBack(); return }
        if page == .confirmClose {
            switch event {
            case .left, .up: move(to: "cancel")
            case .right, .down: move(to: "confirm")
            case .confirm:
                if focus == "confirm" { confirmExit() } else { goBack() }
            default: break
            }
            return
        }
        let items = (page == .main ? mainItems : resolutionItems).filter(\.enabled)
        guard let index = items.firstIndex(where: { $0.id == focus }) else {
            if let first = items.first { move(to: first.id) }
            return
        }
        switch event {
        case .up, .down:
            let next = index + (event == .up ? -1 : 1)
            guard items.indices.contains(next) else { ConsoleSounds.play(.bump); return }
            move(to: items[next].id)
        case .left, .right:
            if case .toggle(let on) = items[index].trailing, on != (event == .right) {
                items[index].action()
            }
        case .confirm: items[index].action()
        default: break
        }
    }

    private func move(to id: String) {
        guard focus != id else { return }
        focus = id
        ConsoleSounds.play(.move)
    }

    private func confirmExit() {
        ConsoleSounds.play(.select)
        onExit(.closeGame)
    }

    private func show(_ next: Page) {
        let previous = page
        withAnimation(ConsoleMotion.page(reduceMotion: reduceMotion)) {
            page = next
            switch next {
            case .main: focus = previous == .resolution ? "resolution" : "close"
            case .resolution: focus = "resolution.\(liveRender.selectedChoiceId)"
            case .confirmClose: focus = "cancel"
            }
        }
    }

    /// Footer Back and the VoiceOver escape gesture: one step back, or out of the menu from the first list.
    private func goBack() {
        switch page {
        case .main:
            dismissMenu()
        case .resolution, .confirmClose:
            ConsoleSounds.play(.back)
            show(.main)
        }
    }

    private func dismissMenu() {
        ConsoleSounds.play(.close)
        onExit(.dismiss)
    }

    private func toggleDocked() {
        let target = !ryujinxController.isSessionDocked
        ryujinxController.setSessionDockedMode(target)
        if ryujinxController.isSessionDocked == target {
            ConsoleSounds.play(target ? .toggleOn : .toggleOff)
        } else {
            ConsoleSounds.play(.error)
        }
    }

    private func togglePerformanceOverlay() {
        let hud: Binding<Bool> = nativeSettings.performacehud(false).projectedValue
        let next = !hud.wrappedValue
        hud.wrappedValue = next
        ConsoleSounds.play(next ? .toggleOn : .toggleOff)
    }

    private func toggleRotationLock() {
        let next = !rotationLocked
        rotationLocked = next
        if next {
            OrientationManager.lockCurrentOrientation(UIDevice.current.orientation)
        } else {
            OrientationManager.lockOrientation(.all, rotateTo: UIDevice.current.orientation)
        }
        ConsoleSounds.play(next ? .toggleOn : .toggleOff)
    }

    private func pickResolution(_ id: String) {
        if liveRender.select(choiceId: id) {
            ConsoleSounds.play(.select)
            savedRender = false
        } else {
            ConsoleSounds.play(.error)
        }
    }

    private func pickFilter(_ filter: ScalingFilter) {
        if liveRender.select(filter: filter) {
            ConsoleSounds.play(.select)
            savedRender = false
        } else {
            ConsoleSounds.play(.error)
        }
    }
}

// MARK: - Row drawing

/// One menu row: icon, title, an optional explanation, and a switch, chevron or tick on the right.
private struct RowLabel: View {
    enum Trailing {
        case plain
        case toggle(Bool)
        case chevron
        case check(Bool)

        var accessibilityValue: String {
            switch self {
            case .toggle(let isOn): return isOn ? "On" : "Off"
            case .check(let on): return on ? "Selected" : ""
            case .plain, .chevron: return ""
            }
        }

        var isSelected: Bool {
            if case .check(let on) = self { return on }
            return false
        }
    }

    let title: String
    let symbol: String?
    let detail: String?
    let trailing: Trailing
    let destructive: Bool
    let palette: ConsolePalette
    let scale: CGFloat

    var body: some View {
        HStack(spacing: 12 * scale) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 16 * scale, weight: .semibold, design: .rounded))
                    .foregroundStyle(destructive ? palette.destructive : palette.secondaryInk)
                    .frame(width: 24 * scale)
            }
            VStack(alignment: .leading, spacing: 2 * scale) {
                Text(title)
                    .font(.system(size: 16 * scale, weight: .medium, design: .rounded))
                    .foregroundStyle(destructive ? palette.destructive : palette.ink)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 12 * scale, design: .rounded))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailingView
        }
        .padding(.horizontal, 14 * scale)
        .padding(.vertical, 6 * scale)
        .frame(minHeight: max(44, 46 * scale))
    }

    @ViewBuilder
    private var trailingView: some View {
        switch trailing {
        case .plain:
            EmptyView()
        case .toggle(let isOn):
            ConsoleToggleKnob(isOn: isOn, palette: palette, compact: scale < 1)
                .accessibilityHidden(true)
        case .chevron:
            Image(systemName: "chevron.right")
                .font(.system(size: 13 * scale, weight: .semibold))
                .foregroundStyle(palette.secondaryInk)
        case .check(let on):
            Image(systemName: "checkmark")
                .font(.system(size: 15 * scale, weight: .bold))
                .foregroundStyle(palette.title)
                .opacity(on ? 1 : 0)
        }
    }
}

/// A row card that lights up and settles slightly while pressed.
private struct RowStyle: ButtonStyle {
    let palette: ConsolePalette
    let scale: CGFloat
    let reduceMotion: Bool

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14 * scale, style: .continuous)
        return configuration.label
            .background {
                shape.fill(configuration.isPressed ? palette.surfaceFocused : palette.surface)
            }
            .overlay {
                if configuration.isPressed {
                    shape.strokeBorder(palette.title.opacity(0.7), lineWidth: 2)
                }
            }
            .contentShape(shape)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .opacity(isEnabled ? 1 : 0.45)
            .animation(reduceMotion ? nil : Animation.spring(response: 0.2, dampingFraction: 0.75),
                       value: configuration.isPressed)
    }
}

/// The wide Cancel / Close Game buttons on the confirmation.
private struct PillStyle: ButtonStyle {
    let fill: Color
    let scale: CGFloat
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 12 * scale)
            .frame(maxWidth: .infinity, minHeight: max(44, 46 * scale))
            .background {
                Capsule().fill(fill)
                    .opacity(configuration.isPressed ? 0.75 : 1)
            }
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : Animation.spring(response: 0.2, dampingFraction: 0.75),
                       value: configuration.isPressed)
    }
}
