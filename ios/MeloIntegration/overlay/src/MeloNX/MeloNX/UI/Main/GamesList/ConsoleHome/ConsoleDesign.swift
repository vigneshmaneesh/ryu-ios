//
//  ConsoleDesign.swift
//  MeloNX
//
//  Shared pieces for console-style pages (Settings, Profiles, Game Info, …) so every screen has
//  the same calm surfaces, one glowing cursor, a title bar and a bottom button-hint bar.
//  Pages are drawn inside the app's own view hierarchy, never as UIKit sheets, so controller
//  input keeps working (see ControllerFocus.swift).
//
//  Controller model used by every page: up/down moves, A confirms, B goes back, + opens options,
//  left/right adjusts sliders and choices. Hints in the bottom bar are also touch buttons and send
//  the same events, so touch and controller always behave the same way.
//

import SwiftUI
import UIKit

// The app uses a child UIHostingController inside a GCEventViewController.
// Update SwiftUI immediately and let UIKit presentations inherit the same style.
struct ConsoleAppearance: ViewModifier {
    let scheme: ColorScheme?
    @Environment(\.colorScheme) private var inherited

    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, scheme ?? inherited)
            .background {
                WindowStyle(scheme: scheme)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    private struct WindowStyle: UIViewRepresentable {
        let scheme: ColorScheme?

        final class Anchor: UIView {
            var style: UIUserInterfaceStyle = .unspecified

            override func didMoveToWindow() {
                super.didMoveToWindow()
                apply()
            }

            func apply() {
                guard let window, window.overrideUserInterfaceStyle != style else { return }
                window.overrideUserInterfaceStyle = style
            }
        }

        func makeUIView(context: Context) -> Anchor { Anchor(frame: .zero) }

        func updateUIView(_ view: Anchor, context: Context) {
            view.style = scheme == .light ? .light : scheme == .dark ? .dark : .unspecified
            view.apply()
        }
    }
}

// MARK: - Console screen space

/// Apply once around the console stack and once on the separate pre-launch JIT page.
/// A transform preserves each page's layout, scroll position and touch coordinates.
struct ConsoleScreenSpace: ViewModifier {
    static let key = "consoleSafeScreenPercent"
    static let minimum = 90
    static let full = 100

    static func bounded(_ percent: Int) -> Int {
        min(full, max(minimum, percent))
    }

    let background: Color
    var guideColor: Color? = nil
    @AppStorage(ConsoleScreenSpace.key) private var percent = ConsoleScreenSpace.full
    @State private var showingGuide = false
    /// Measured outside the transform, which would change what the pages measure themselves.
    @State private var edges = EdgeInsets()

    func body(content: Content) -> some View {
        let scale = CGFloat(Self.bounded(percent)) / CGFloat(Self.full)
        content
            .environment(\.consoleEdges, edges)
            // Keep scrolling tiles inside the new margins, which the guide shows: the whole window,
            // scaled. At full size allow the original edge bleed, without replacing the view during a drag.
            .clipShape(ConsoleScreenClip(edges: edges, scale: scale < 1 ? 1 : 3))
            .scaleEffect(scale)
            .background(background.ignoresSafeArea())
            // Measure the guide against the entire window, outside the menu's
            // clip and transform. Buttons still respect the system safe area.
            .onChange(of: percent) { _, _ in showingGuide = guideColor != nil }
            .overlay {
                if showingGuide, let guideColor {
                    ConsoleScreenGuide(scale: scale, phone: UIDevice.current.userInterfaceIdiom == .phone)
                        .stroke(guideColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .ignoresSafeArea(.container)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .task(id: percent) {
                            do { try await Task.sleep(nanoseconds: 1_500_000_000) }
                            catch { return }
                            showingGuide = false
                        }
                }
            }
            .onChange(of: guideColor == nil) { _, hidden in
                if hidden { showingGuide = false }
            }
            .onGeometryChange(for: EdgeInsets.self, of: { $0.safeAreaInsets }) { edges = $0 }
    }
}

extension EnvironmentValues {
    /// The system's margins around the console screens.
    @Entry var consoleEdges = EdgeInsets()
}

/// The window, for content that is laid out inside its safe area.
private struct ConsoleScreenClip: Shape {
    let edges: EdgeInsets
    let scale: CGFloat

    func path(in rect: CGRect) -> Path {
        let window = CGRect(x: rect.minX - edges.leading, y: rect.minY - edges.top,
                            width: rect.width + edges.leading + edges.trailing,
                            height: rect.height + edges.top + edges.bottom)
        return Path(window.insetBy(dx: window.width * (1 - scale) / 2, dy: window.height * (1 - scale) / 2))
    }
}

/// How far a page's title and button bars reach past the safe area on an iPhone held sideways, so the page
/// fills the frame that Safe Screen Space shows. The camera cut-out is beside the lists, which stay inside
/// the safe area, and the button bar stays above the Home indicator.
struct ConsolePageReach {
    let leading: CGFloat
    let trailing: CGFloat
    let bottom: CGFloat

    init(_ edges: EdgeInsets) {
        let sideways = edges.leading > 0 || edges.trailing > 0
        leading = max(0, edges.leading - 40)
        trailing = max(0, edges.trailing - 40)
        // More than this is a keyboard.
        bottom = sideways && edges.bottom <= 40 ? max(0, edges.bottom - 8) : 0
    }
}

/// Follow rounded display corners at full size and tighten the arcs as the frame shrinks.
private struct ConsoleScreenGuide: Shape {
    let scale: CGFloat
    let phone: Bool

    func path(in rect: CGRect) -> Path {
        let inset = (1 - scale) / 2
        let bounds = rect.insetBy(dx: 4 + rect.width * inset, dy: 4 + rect.height * inset)
        var path = Path()
        guard bounds.width > 0, bounds.height > 0 else { return path }
        let radius = max(12, (phone ? 51 : 20) - min(rect.width, rect.height) * inset)
        let r = min(radius, min(bounds.width, bounds.height) / 3)
        for x in [bounds.minX, bounds.maxX] {
            for y in [bounds.minY, bounds.maxY] {
                let dx = x == bounds.minX ? r : -r
                let dy = y == bounds.minY ? r : -r
                path.move(to: CGPoint(x: x + dx, y: y))
                path.addCurve(to: CGPoint(x: x, y: y + dy),
                              control1: CGPoint(x: x + 0.45 * dx, y: y),
                              control2: CGPoint(x: x, y: y + 0.45 * dy))
            }
        }
        return path
    }
}

// MARK: - Motion

enum ConsoleMotion {
    /// The cursor's quick, lightly damped glide (same as the home screen).
    static func cursor(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.22, dampingFraction: 0.88)
    }

    /// Pages sliding in over the home.
    static func page(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.32, dampingFraction: 0.9)
    }

    static func pageTransition(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97))
    }
}

/// UIKit alerts and pickers are invisible to SwiftUI; controller presses must not act behind them.
enum ConsoleUIKit {
    static var isPresenting: Bool {
        guard let presented = MainViewController.current?.presentedViewController else { return false }
        return presented.isBeingPresented || presented.isBeingDismissed || presented.viewIfLoaded?.window != nil
    }
}

// MARK: - Hint bar and title bar

/// One button hint, e.g. "+ Options". Tapping it sends the same event the controller button would.
struct ConsoleHintItem: Identifiable {
    /// Nil for OK and Back, whose button is the player's choice.
    let symbol: String?
    let title: String
    let event: MenuNavigation

    var id: String { "\(event)|" + title }

    init(symbol: String? = nil, title: String, event: MenuNavigation) {
        self.symbol = symbol
        self.title = title
        self.event = event
    }

    static func back(_ title: String = "Back") -> ConsoleHintItem {
        ConsoleHintItem(title: title, event: .cancel)
    }

    static func ok(_ title: String = "OK") -> ConsoleHintItem {
        ConsoleHintItem(title: title, event: .confirm)
    }

    static func options(_ title: String = "Options") -> ConsoleHintItem {
        ConsoleHintItem(symbol: "plus.circle.fill", title: title, event: .options)
    }

    static func adjust(_ title: String = "Adjust") -> ConsoleHintItem {
        ConsoleHintItem(symbol: "arrow.left.and.right.circle.fill", title: title, event: .right)
    }
}

/// A hairline rule with the hints right-aligned, OK furthest right (list them Back, +, OK).
struct ConsoleHintBar: View {
    let items: [ConsoleHintItem]
    let palette: ConsolePalette
    var size: CGFloat = 15
    var compact = false
    let send: (MenuNavigation) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(palette.separator)
                .frame(height: 1)
            HStack(spacing: 14) {
                Spacer(minLength: 0)
                ForEach(items) { item in
                    Button {
                        send(item.event)
                    } label: {
                        ConsoleHint(item.event, symbol: item.symbol, text: item.title, size: size)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 16)
            .padding(.vertical, compact ? 0 : 2)
        }
    }
}

/// Symbol in a filled circle, the page title, an optional trailing note, and a hairline below.
struct ConsoleTitleBar: View {
    let title: String
    let symbol: String
    let palette: ConsolePalette
    var trailing: String? = nil
    var compact = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: compact ? 8 : 12) {
                Image(systemName: symbol)
                    .font(.system(size: compact ? 13 : 16, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: compact ? 28 : 34, height: compact ? 28 : 34)
                    .background(Circle().fill(palette.title))
                Text(title)
                    .font(.system(size: compact ? 18 : 22, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                if let trailing {
                    Text(trailing)
                        .font(.system(size: compact ? 13 : 15, weight: .medium))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(palette.ink)
            .padding(.horizontal, compact ? 16 : 28)
            .padding(.top, compact ? 10 : 14)
            .padding(.bottom, compact ? 7 : 12)
            Rectangle()
                .fill(palette.separator)
                .frame(height: 1)
        }
    }
}

/// Title bar + content + hint bar. Each page publishes its controller destination
/// and pass the same handler as `send`, so a tapped hint and a button press do the same thing.
struct ConsolePageChrome<Content: View>: View {
    let title: String
    let symbol: String
    var trailing: String? = nil
    let hints: [ConsoleHintItem]
    let palette: ConsolePalette
    let send: (MenuNavigation) -> Void
    let content: Content
    private let prefersCompact: Bool
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.consoleEdges) private var edges

    init(title: String, symbol: String, trailing: String? = nil, hints: [ConsoleHintItem],
         palette: ConsolePalette, compact: Bool = false, send: @escaping (MenuNavigation) -> Void,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.trailing = trailing
        self.hints = hints
        self.palette = palette
        self.send = send
        self.content = content()
        self.prefersCompact = compact
    }

    var body: some View {
        // Every page uses the same sizes on an iPhone held sideways.
        let compact = prefersCompact || verticalSizeClass == .compact
        let reach = ConsolePageReach(edges)
        VStack(spacing: 0) {
            ConsoleTitleBar(title: title, symbol: symbol, palette: palette, trailing: trailing, compact: compact)
                .padding(.leading, -reach.leading)
                .padding(.trailing, -reach.trailing)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            ConsoleHintBar(items: hints, palette: palette, size: compact ? 13 : 15, compact: compact, send: send)
                .padding(.leading, -reach.leading)
                .padding(.trailing, -reach.trailing)
        }
        .padding(.bottom, -reach.bottom)
        .background(palette.background.ignoresSafeArea())
        .statusBarHidden(true)
    }
}

// MARK: - Option panels

/// A request to show a ConsolePanelView (an option list or a confirmation) over a page.
struct ConsolePanelRequest: Identifiable {
    let id = UUID()
    let title: String
    var subtitle: String? = nil
    let actions: [ConsoleAction]
    var initialFocus: Int = 0
}

/// Owns the panel's cursor so a request only has to say where it starts.
struct ConsolePanelPresenter: View {
    let request: ConsolePanelRequest
    let palette: ConsolePalette
    let cursorSpring: Animation
    let close: () -> Void

    @State private var focus: Int

    init(request: ConsolePanelRequest, palette: ConsolePalette, cursorSpring: Animation, close: @escaping () -> Void) {
        self.request = request
        self.palette = palette
        self.cursorSpring = cursorSpring
        self.close = close
        let start = request.actions.indices.contains(request.initialFocus) ? request.initialFocus : 0
        _focus = State(initialValue: start)
    }

    var body: some View {
        // ConsolePanelView plays .close on a dismiss and .select after a choice; `close` stays silent.
        ConsolePanelView(title: request.title, subtitle: request.subtitle, actions: request.actions,
                         focus: $focus, palette: palette, cursorSpring: cursorSpring, close: close)
            .sensoryFeedback(.selection, trigger: focus)
            .onChange(of: focus) { _, _ in ConsoleSounds.tick(enabled: ConsoleSounds.isEnabled) }
    }
}

extension View {
    /// Shows a console panel over this view. The page's own controller destination must be
    /// inactive while a panel is up (include `request == nil` in its isActive).
    func consolePanel(_ request: Binding<ConsolePanelRequest?>, palette: ConsolePalette,
                      cursorSpring: Animation, reduceMotion: Bool) -> some View {
        overlay {
            if let current = request.wrappedValue {
                ConsolePanelPresenter(request: current, palette: palette, cursorSpring: cursorSpring) {
                    withAnimation(.easeOut(duration: 0.15)) { request.wrappedValue = nil }
                }
                .id(current.id)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
            }
        }
    }
}

// MARK: - Rows

/// One settings-style row. Pages build arrays of these from existing bindings; ConsoleRowCard
/// draws them and ConsoleFocus moves the cursor over them.
struct ConsoleRow: Identifiable {
    enum Kind {
        case toggle(Binding<Bool>)
        /// `padStep` is the controller's left/right step (coarser than the touch `step`).
        case slider(value: Binding<Double>, range: ClosedRange<Double>, step: Double, padStep: Double,
                    format: (Double) -> String)
        /// `cycle` moves the value by ±1 and returns false at an end; `open` shows the full option panel.
        case choice(value: String, cycle: ((Int) -> Bool)?, open: () -> Void)
        case link(value: String?, open: () -> Void)
        case button(destructive: Bool, run: () -> Void)
        case info(value: String)
        case header
    }

    let id: String
    let title: String
    var symbol: String? = nil
    /// Longer explanation shown under the list while the cursor is on the row.
    var detail: String? = nil
    var isEnabled: Bool = true
    /// On a game's settings page: this game does not follow the normal setting.
    var isChanged = false
    let kind: Kind

    var isFocusable: Bool {
        if case .header = kind { return false }
        return true
    }

    /// Whether left/right change this row's value (otherwise left returns to the category rail).
    var isAdjustable: Bool {
        switch kind {
        case .slider: return isEnabled
        case .choice(_, let cycle, _): return isEnabled && cycle != nil
        default: return false
        }
    }

    /// A on the row. Returns false when nothing happened (disabled or read-only), so the page can bump.
    @discardableResult
    func activate() -> Bool {
        guard isEnabled else { return false }
        switch kind {
        case .toggle(let isOn):
            isOn.wrappedValue.toggle()
            return true
        case .choice(_, _, let open):
            open()
            return true
        case .link(_, let open):
            open()
            return true
        case .button(_, let run):
            run()
            return true
        case .slider, .info, .header:
            return false
        }
    }

    /// Left (-1) or right (+1). Returns false at a limit so the page can bump.
    @discardableResult
    func adjust(_ direction: Int) -> Bool {
        guard isEnabled else { return false }
        switch kind {
        case .slider(let value, let range, _, let padStep, _):
            // A value saved outside the range (e.g. a wider limit that was later turned off) only
            // moves back towards it, never jumps to the far bound.
            if value.wrappedValue < range.lowerBound && direction < 0 { return false }
            if value.wrappedValue > range.upperBound && direction > 0 { return false }
            let next = min(max(value.wrappedValue + Double(direction) * padStep, range.lowerBound), range.upperBound)
            guard next != value.wrappedValue else { return false }
            value.wrappedValue = next
            return true
        case .choice(_, let cycle, _):
            return cycle?(direction) ?? false
        default:
            return false
        }
    }

    // MARK: Factories

    static func toggle(_ id: String, _ title: String, symbol: String? = nil, isOn: Binding<Bool>,
                       detail: String? = nil, enabled: Bool = true) -> ConsoleRow {
        ConsoleRow(id: id, title: title, symbol: symbol, detail: detail, isEnabled: enabled, kind: .toggle(isOn))
    }

    /// Bridges the Float bindings used throughout MeloNX's settings.
    static func slider(_ id: String, _ title: String, symbol: String? = nil, value: Binding<Float>,
                       in range: ClosedRange<Float>, step: Float, padStep: Float,
                       format: @escaping (Float) -> String, detail: String? = nil, enabled: Bool = true) -> ConsoleRow {
        let double = Binding<Double>(
            get: { Double(value.wrappedValue) },
            set: { value.wrappedValue = Float($0) }
        )
        let doubleRange = Double(range.lowerBound)...Double(range.upperBound)
        return ConsoleRow(id: id, title: title, symbol: symbol, detail: detail, isEnabled: enabled,
                          kind: .slider(value: double, range: doubleRange, step: Double(step),
                                        padStep: Double(padStep), format: { format(Float($0)) }))
    }

    /// A choice from a fixed list. Left/right step through it; A opens every option in a panel.
    static func choice<Value: Hashable>(_ id: String, _ title: String, symbol: String? = nil,
                                        selection: Binding<Value>, options: [(value: Value, label: String)],
                                        detail: String? = nil, enabled: Bool = true,
                                        present: @escaping (ConsolePanelRequest) -> Void,
                                        didChange: (() -> Void)? = nil) -> ConsoleRow {
        let current = options.firstIndex { $0.value == selection.wrappedValue }
        let label = current.map { options[$0].label } ?? "—"
        let cycle: (Int) -> Bool = { direction in
            guard !options.isEmpty else { return false }
            let index = options.firstIndex { $0.value == selection.wrappedValue } ?? 0
            let next = index + direction
            guard options.indices.contains(next) else { return false }
            selection.wrappedValue = options[next].value
            didChange?()
            return true
        }
        let open: () -> Void = {
            let actions = options.enumerated().map { index, option in
                ConsoleAction(option.label, nil, id: "\(id).\(index)",
                              checked: option.value == selection.wrappedValue) {
                    selection.wrappedValue = option.value
                    didChange?()
                }
            }
            present(ConsolePanelRequest(title: title, subtitle: detail, actions: actions, initialFocus: current ?? 0))
        }
        return ConsoleRow(id: id, title: title, symbol: symbol, detail: detail, isEnabled: enabled,
                          kind: .choice(value: label, cycle: cycle, open: open))
    }

    static func link(_ id: String, _ title: String, symbol: String? = nil, value: String? = nil,
                     detail: String? = nil, enabled: Bool = true, open: @escaping () -> Void) -> ConsoleRow {
        ConsoleRow(id: id, title: title, symbol: symbol, detail: detail, isEnabled: enabled,
                   kind: .link(value: value, open: open))
    }

    static func button(_ id: String, _ title: String, symbol: String? = nil, destructive: Bool = false,
                       detail: String? = nil, enabled: Bool = true, run: @escaping () -> Void) -> ConsoleRow {
        ConsoleRow(id: id, title: title, symbol: symbol, detail: detail, isEnabled: enabled,
                   kind: .button(destructive: destructive, run: run))
    }

    static func info(_ id: String, _ title: String, value: String, symbol: String? = nil,
                     detail: String? = nil) -> ConsoleRow {
        ConsoleRow(id: id, title: title, symbol: symbol, detail: detail, kind: .info(value: value))
    }

    static func header(_ id: String, _ title: String) -> ConsoleRow {
        ConsoleRow(id: id, title: title, kind: .header)
    }
}

/// Cursor arithmetic over a row list (headers are skipped).
enum ConsoleFocus {
    static func first(in rows: [ConsoleRow]) -> Int {
        rows.firstIndex { $0.isFocusable } ?? 0
    }

    /// The next focusable row in `direction`, or nil at an end.
    static func step(from index: Int, by direction: Int, in rows: [ConsoleRow]) -> Int? {
        var next = index + direction
        while rows.indices.contains(next) {
            if rows[next].isFocusable { return next }
            next += direction
        }
        return nil
    }

    /// Keeps a saved index valid after rows appear or disappear.
    static func clamp(_ index: Int, in rows: [ConsoleRow]) -> Int {
        guard !rows.isEmpty else { return 0 }
        let bounded = min(max(index, 0), rows.count - 1)
        if rows[bounded].isFocusable { return bounded }
        return step(from: bounded, by: 1, in: rows) ?? step(from: bounded, by: -1, in: rows) ?? 0
    }
}

/// Which side of a rail page the cursor is on.
enum ConsoleZone: Hashable {
    case rail, content
}

// MARK: - Row drawing

/// VoiceOver swipe up/down steps sliders and choices the same way the D-pad does.
private struct ConsoleRowAccessibilityAdjust: ViewModifier {
    let row: ConsoleRow

    @ViewBuilder
    func body(content: Content) -> some View {
        if row.isAdjustable {
            content.accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 1 : (direction == .decrement ? -1 : 0)
                if step != 0 { row.adjust(step) }
            }
        } else {
            content
        }
    }
}

struct ConsoleRowCard: View {
    let row: ConsoleRow
    let focused: Bool
    let cursorSpace: Namespace.ID
    let palette: ConsolePalette
    var height: CGFloat = 60
    var dense = false
    var narrow = false
    /// Shown under the title (the focused setting's explanation).
    var detail: String? = nil
    let onTap: () -> Void

    var body: some View {
        if case .header = row.kind {
            Text(row.title.uppercased())
                .font(.system(size: dense ? 11 : 13, weight: .semibold))
                .foregroundStyle(palette.secondaryInk)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                .padding(.top, dense ? 5 : 14)
                .padding(.bottom, 2)
        } else {
            card
        }
    }

    private var titleColor: Color {
        if case .button(let destructive, _) = row.kind, destructive { return palette.destructive }
        return palette.ink
    }

    private var sliderValue: (binding: Binding<Double>, range: ClosedRange<Double>, step: Double)? {
        if case .slider(let value, let range, let step, _, _) = row.kind { return (value, range, step) }
        return nil
    }

    private var stackValue: Bool {
        guard narrow else { return false }
        switch row.kind {
        case .choice, .info, .slider: return true
        case .link(let value, _): return value != nil
        default: return false
        }
    }

    private var card: some View {
        HStack(spacing: dense ? 8 : 14) {
            if let symbol = row.symbol, !narrow {
                Image(systemName: symbol)
                    .font(.system(size: dense ? 14 : 17, weight: .semibold))
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: dense ? 18 : 26)
            }
            VStack(alignment: .leading, spacing: dense ? 3 : 8) {
                Text(row.title)
                    .font(.system(size: dense ? 14 : 17, weight: .medium, design: .rounded))
                    .foregroundStyle(titleColor)
                    .lineLimit(2)
                if row.isChanged {
                    Text("Set for this game")
                        .font(.system(size: dense ? 11 : 13, weight: .semibold))
                        .foregroundStyle(palette.title)
                }
                if stackValue { trailing }
                if let slider = sliderValue {
                    ConsoleSliderTrack(value: slider.binding, range: slider.range, step: slider.step, palette: palette)
                        .allowsHitTesting(row.isEnabled)
                }
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: dense ? 12 : 14))
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                        // VoiceOver reads every row's explanation as its hint instead.
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !stackValue { trailing }
        }
        .padding(.horizontal, dense ? 12 : 16)
        .padding(.vertical, dense ? 6 : 10)
        .frame(minHeight: height)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(focused ? palette.surfaceFocused : palette.surface)
        )
        .overlay {
            if focused {
                ConsoleSelectionRing(cornerRadius: 14, width: 3)
                    .matchedGeometryEffect(id: "console-cursor", in: cursorSpace)
            }
        }
        .opacity(row.isEnabled ? 1 : 0.45)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .modifier(ConsoleRowAccessibilityAdjust(row: row))
    }

    @ViewBuilder
    private var trailing: some View {
        switch row.kind {
        case .toggle(let isOn):
            ConsoleToggleKnob(isOn: isOn.wrappedValue, palette: palette, compact: dense)
        case .slider(let value, _, _, _, let format):
            Text(format(value.wrappedValue))
                .font(.system(size: dense ? 13 : 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(palette.title)
                .fixedSize(horizontal: true, vertical: false)
        case .choice(let value, _, _):
            HStack(spacing: 6) {
                Text(value)
                    .foregroundStyle(palette.title)
                    .lineLimit(dense ? 2 : 1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.secondaryInk)
            }
            .font(.system(size: dense ? 13 : 16, weight: .medium))
        case .link(let value, _):
            HStack(spacing: 6) {
                if let value {
                    Text(value)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.secondaryInk)
            }
            .font(.system(size: dense ? 13 : 16, weight: .medium))
        case .info(let value):
            Text(value)
                .font(.system(size: dense ? 13 : 16, weight: .medium))
                .foregroundStyle(palette.secondaryInk)
                .multilineTextAlignment(narrow ? .leading : .trailing)
                .lineLimit(3)
        case .button, .header:
            EmptyView()
        }
    }
}

/// A console-style switch: the whole row card is the tap target, so this is drawing only.
struct ConsoleToggleKnob: View {
    let isOn: Bool
    let palette: ConsolePalette
    var compact = false

    var body: some View {
        Capsule()
            .fill(isOn ? palette.title : palette.toggleOff)
            .frame(width: compact ? 40 : 50, height: compact ? 24 : 30)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(Color.white)
                    .padding(3)
                    .shadow(color: .black.opacity(0.15), radius: 1, y: 1)
            }
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isOn)
            .accessibilityValue(isOn ? "On" : "Off")
    }
}

/// A slider track for touch (drag anywhere on it); the controller uses left/right instead.
struct ConsoleSliderTrack: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let palette: ConsolePalette

    private var fraction: Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(max((value - range.lowerBound) / span, 0), 1)
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let knob: CGFloat = 22
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(palette.toggleOff.opacity(0.6))
                    .frame(height: 6)
                Capsule()
                    .fill(palette.title)
                    .frame(width: max(6, width * CGFloat(fraction)), height: 6)
                Circle()
                    .fill(Color.white)
                    .frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                    .offset(x: max(0, width - knob) * CGFloat(fraction))
            }
            .frame(height: 24)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard width > 0 else { return }
                        let position = Double(min(max(gesture.location.x / width, 0), 1))
                        let raw = range.lowerBound + position * (range.upperBound - range.lowerBound)
                        let snapped = step > 0
                            ? range.lowerBound + ((raw - range.lowerBound) / step).rounded() * step
                            : raw
                        value = min(max(snapped, range.lowerBound), range.upperBound)
                    }
            )
        }
        .frame(height: 24)
    }
}

/// A scrolling column of row cards that keeps the focused row in view.
struct ConsoleFocusList: View {
    let rows: [ConsoleRow]
    let focus: Int
    let showsCursor: Bool
    let cursorSpace: Namespace.ID
    let palette: ConsolePalette
    var rowHeight: CGFloat = 50
    var narrow = false
    /// Settings-style lists show the focused row's explanation inside its card.
    var showsFocusedDetail = false
    let onTap: (Int) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        let focused = showsCursor && index == focus
                        ConsoleRowCard(row: row, focused: focused, cursorSpace: cursorSpace,
                                       palette: palette, height: rowHeight, dense: true, narrow: narrow,
                                       detail: focused && showsFocusedDetail ? row.detail : nil) {
                            onTap(index)
                        }
                        .accessibilityHint(showsFocusedDetail ? (row.detail ?? "") : "")
                        // Include room for the ring in the scroll target itself. The last
                        // setting grows when its multi-line explanation is revealed.
                        .padding(.bottom, index == rows.count - 1 ? 16 : 0)
                        .id(row.id)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .contentMargins(.vertical, 6, for: .scrollContent)
            .task(id: showsCursor && rows.indices.contains(focus) ? rows[focus].id : nil) {
                guard showsCursor, rows.indices.contains(focus) else { return }
                // Wait for the expanded row to participate in layout. Rapid moves
                // cancel older requests before they can scroll the wrong row.
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo(rows[focus].id, anchor: focus == rows.count - 1 ? .bottom : nil)
                }
            }
        }
    }
}

// MARK: - Category rail

struct ConsoleRailItem: Identifiable, Hashable {
    let id: String
    let title: String
    let symbol: String
}

/// The left category list of a settings-style page. The selected category has an accent bar and
/// accent text; the cursor ring sits on it while the rail has focus.
struct ConsoleRail: View {
    let items: [ConsoleRailItem]
    let selection: Int
    let showsRing: Bool
    let cursorSpace: Namespace.ID
    let palette: ConsolePalette
    /// Icons only (narrow portrait screens).
    var compact: Bool = false
    let onSelect: (Int) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 3) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        railRow(item, selected: index == selection)
                            .onTapGesture { onSelect(index) }
                            .padding(.bottom, index == items.count - 1 ? 8 : 0)
                            .id(item.id)
                    }
                }
                .padding(.top, 6)
                .padding(.horizontal, 7)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: selection) { _, index in
                guard items.indices.contains(index) else { return }
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(items[index].id) }
            }
        }
    }

    private func railRow(_ item: ConsoleRailItem, selected: Bool) -> some View {
        HStack(spacing: compact ? 3 : 7) {
            Capsule()
                .fill(selected ? palette.title : Color.clear)
                .frame(width: 4, height: 24)
            Image(systemName: item.symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 20)
            if !compact {
                Text(item.title)
                    .font(.system(size: 14, weight: selected ? .semibold : .medium, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(selected ? palette.title : palette.ink)
        .padding(.horizontal, compact ? 6 : 8)
        .frame(height: 44)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? palette.surface : Color.clear)
        )
        .overlay {
            if selected && showsRing {
                ConsoleSelectionRing(cornerRadius: 12, width: 3)
                    .matchedGeometryEffect(id: "console-cursor", in: cursorSpace)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
