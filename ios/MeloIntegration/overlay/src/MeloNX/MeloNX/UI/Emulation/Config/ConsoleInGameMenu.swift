//
//  ConsoleInGameMenu.swift
//  MeloNX
//
//  Ryu integration: the in-game menu used while Console Home is on. The game is paused
//  underneath, dimmed, with one calm card in the middle. Touch only: nothing here reads a
//  controller, so the game keeps every button press (owner rule: no menu listeners during play).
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

    /// The menu always uses the dark console look, whatever the system appearance.
    private var palette: ConsolePalette { ConsolePalette(.dark) }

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
        .environment(\.colorScheme, .dark)
        .fontDesign(.rounded)
        .accessibilityAction(.escape) { goBack() }
        .onAppear {
            withAnimation(reduceMotion ? Animation.easeOut(duration: 0.15) : Animation.spring(response: 0.3, dampingFraction: 0.85)) {
                appeared = true
            }
        }
        // Outside the dark environment and the rounded font, so the controller list keeps the app's
        // usual look (the same sheet as the classic menu's Configure Controllers).
        .sheet(isPresented: $showControllers) {
            InGameControllerSelection()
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
                ScrollView {
                    pageContent(s)
                }
                .scrollBounceBehavior(.basedOnSize)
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
        let note: String = page == .confirmClose ? "Choose an option" : "Tap to choose"
        let backTitle: String = page == .main ? "Back to Game" : "Back"
        return HStack(spacing: 12 * s) {
            Text(note)
                .font(.system(size: 13 * s, weight: .medium, design: .rounded))
                .foregroundStyle(palette.secondaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 8 * s)
            Button {
                goBack()
            } label: {
                // Not a controller glyph: the menu is touch only and never reads a controller.
                ConsoleHint(symbol: "chevron.backward.circle.fill", text: backTitle, size: 13 * s)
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
            mainRows(s)
                .transition(.opacity)
        case .resolution:
            resolutionRows(s)
                .transition(.opacity)
        case .confirmClose:
            confirmClose(s)
                .transition(.opacity)
        }
    }

    private func mainRows(_ s: CGFloat) -> some View {
        let hudOn = nativeSettings.performacehud(false).projectedValue.wrappedValue
        return VStack(spacing: 6 * s) {
            row("resume", "Resume", symbol: "play.fill", s: s) {
                ConsoleSounds.play(.select)
                onExit(.resume)
            }

            row("docked", "Docked Mode", symbol: "dock.rectangle",
                detail: canSwitchDockedMode ? nil : Self.notReady,
                trailing: .toggle(ryujinxController.isSessionDocked),
                enabled: canSwitchDockedMode, s: s) {
                toggleDocked()
            }

            if liveRender.isActive {
                row("resolution", "Resolution & Upscaler", symbol: "aspectratio",
                    detail: canSwitchDockedMode ? nil : Self.notReady,
                    trailing: .chevron, enabled: canSwitchDockedMode, s: s) {
                    ConsoleSounds.play(.open)
                    savedRender = false
                    show(.resolution)
                }
            }

            row("performance", "Performance Overlay", symbol: "gauge.with.dots.needle.50percent",
                trailing: .toggle(hudOn), s: s) {
                togglePerformanceOverlay()
            }

            row("screenshot", "Save Screenshot", symbol: "camera",
                detail: canSwitchDockedMode ? "Saves the game screen to Photos" : Self.notReady,
                enabled: canSwitchDockedMode, s: s) {
                ConsoleSounds.play(.select)
                onExit(.screenshot)
            }

            row("controllers", "Controllers", symbol: "gamecontroller", trailing: .chevron, s: s) {
                ConsoleSounds.play(.open)
                showControllers = true
            }

            if UIDevice.current.userInterfaceIdiom == .phone {
                row("rotation", "Rotation Lock", symbol: rotationLocked ? "lock" : "lock.open",
                    trailing: .toggle(rotationLocked), s: s) {
                    toggleRotationLock()
                }
            }

            row("close", "Close Game", symbol: "xmark.circle", destructive: true, s: s) {
                ConsoleSounds.play(.open)
                show(.confirmClose)
            }
        }
        .padding(.horizontal, 12 * s)
        .padding(.vertical, 10 * s)
    }

    /// Mirrors the classic Resolution & Upscaler menu: changes apply to the running game, Save keeps them.
    private func resolutionRows(_ s: CGFloat) -> some View {
        let docked = ryujinxController.isSessionDocked
        let selected = liveRender.selectedChoiceId
        let currentFilter = liveRender.filter
        let saveTitle = liveRender.saveTarget(ryujinxController) == .game
            ? "Save to This Game's Settings" : "Save to Global Settings"
        return VStack(alignment: .leading, spacing: 6 * s) {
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

            sectionLabel("Render Resolution", s)
            ForEach(liveRender.choices) { choice in
                row("resolution.\(choice.id)", liveRender.label(for: choice, docked: docked),
                    trailing: .check(choice.id == selected), s: s) {
                    pickResolution(choice.id)
                }
            }

            sectionLabel("Upscaler", s)
            ForEach(ScalingFilter.allCases) { filter in
                row("upscaler.\(filter.id)", filter.displayName,
                    trailing: .check(filter == currentFilter), s: s) {
                    pickFilter(filter)
                }
            }

            Spacer().frame(height: 4 * s)
            row("resolution.save", savedRender ? "Saved" : saveTitle, symbol: "square.and.arrow.down",
                trailing: savedRender ? .check(true) : .plain, s: s) {
                liveRender.save(to: ryujinxController)
                ConsoleSounds.play(.select)
                withAnimation(.easeOut(duration: 0.15)) { savedRender = true }
            }
        }
        .padding(.horizontal, 12 * s)
        .padding(.vertical, 10 * s)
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
                Button {
                    ConsoleSounds.play(.back)
                    show(.main)
                } label: {
                    Text("Cancel")
                        .font(.system(size: 16 * s, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.ink)
                }
                .buttonStyle(PillStyle(fill: palette.surfaceFocused, scale: s, reduceMotion: reduceMotion))
                .accessibilityIdentifier("emulation.console-menu.close.cancel")

                Button {
                    ConsoleSounds.play(.select)
                    onExit(.closeGame)
                } label: {
                    Text("Close Game")
                        .font(.system(size: 16 * s, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white)
                }
                .buttonStyle(PillStyle(fill: palette.destructive.opacity(0.85), scale: s, reduceMotion: reduceMotion))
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

    private func row(_ id: String, _ title: String, symbol: String? = nil, detail: String? = nil,
                     trailing: RowLabel.Trailing = .plain, destructive: Bool = false,
                     enabled: Bool = true, s: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            RowLabel(title: title, symbol: symbol, detail: detail, trailing: trailing,
                     destructive: destructive, palette: palette, scale: s)
        }
        .buttonStyle(RowStyle(palette: palette, scale: s, reduceMotion: reduceMotion))
        .disabled(!enabled)
        .accessibilityValue(trailing.accessibilityValue)
        .accessibilityAddTraits(trailing.isSelected ? .isSelected : [])
        .accessibilityIdentifier("emulation.console-menu.\(id)")
    }

    // MARK: - Actions

    private func show(_ next: Page) {
        withAnimation(ConsoleMotion.page(reduceMotion: reduceMotion)) { page = next }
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
