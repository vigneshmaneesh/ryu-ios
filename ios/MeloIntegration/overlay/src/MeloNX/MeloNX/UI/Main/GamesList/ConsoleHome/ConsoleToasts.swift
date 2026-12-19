//
//  ConsoleToasts.swift
//  MeloNX
//
//  Ryu integration: small system notifications for the console home ("Controller Connected",
//  "Firmware Installed", ...). One rounded card at a time slides in under the home's status bar
//  from the top-trailing corner, stays about three seconds and slides out; tapping it dismisses
//  it early. The card is drawn inside the home's own view tree, so it can never cover a game,
//  and nothing here reads the controller: it is touch-only and needs no menu input.
//

import SwiftUI
import UIKit
import Combine
import Foundation
import GameController

// MARK: - Model

/// One notification card.
struct ConsoleToast: Identifiable, Equatable {
    let id: UUID
    /// An SF Symbol drawn white in a tinted circle.
    let symbol: String
    let title: String
    let detail: String?
    let tint: Color

    init(id: UUID = UUID(), symbol: String, title: String, detail: String? = nil, tint: Color) {
        self.id = id
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.tint = tint
    }
}

/// Fixed tints that keep white symbols readable on both the light and the dark palette.
enum ConsoleToastTint {
    static let green = Color(red: 0.20, green: 0.68, blue: 0.40)
    static let blue = Color(red: 0.24, green: 0.50, blue: 0.95)
    static let teal = Color(red: 0.10, green: 0.60, blue: 0.66)
    static let violet = Color(red: 0.52, green: 0.40, blue: 0.92)
    static let orange = Color(red: 0.95, green: 0.55, blue: 0.14)
    static let red = Color(red: 0.89, green: 0.26, blue: 0.28)
    static let gray = Color(white: 0.52)
}

// MARK: - Queue

/// Shows posted notifications one after another. Post from anywhere on the main actor; a
/// ConsoleToastHost on screen draws the current one.
@MainActor
final class ConsoleToastCenter: ObservableObject {
    static let shared = ConsoleToastCenter()

    /// The card on screen (nil between cards and while nothing is queued).
    @Published private(set) var current: ConsoleToast?

    /// A UIKit sheet, picker or alert is over the home (the setup sheet, the file importer, an
    /// alert...). SwiftUI cannot draw above those, so the card waits exactly as it does while held.
    @Published private(set) var coveredByUIKit = false

    /// While true nothing new is shown and the visible card's timer is paused. The host sets it
    /// (true while it is hidden or gone); it starts true so nothing runs before a host exists.
    var isHeld = true {
        didSet {
            guard isHeld != oldValue else { return }
            pauseStateChanged()
        }
    }

    private static let displayDuration: TimeInterval = 3.0
    /// The shortest time a card stays after it was paused and shown again.
    private static let minimumResume: TimeInterval = 1.5
    /// Pause between one card leaving and the next arriving, so each slide reads on its own.
    private static let gap: TimeInterval = 0.45
    private static let duplicateWindow: TimeInterval = 3.0
    private static let queueLimit = 4
    /// A card that waited longer than this (behind a sheet, say) is old news and is dropped.
    private static let maximumWait: TimeInterval = 12

    private var queue: [(toast: ConsoleToast, postedAt: TimeInterval)] = []
    /// Content key of each recent post and when it was posted, for dropping exact repeats.
    private var recentPosts: [String: TimeInterval] = [:]
    private var remaining: TimeInterval = 0
    private var shownAt: TimeInterval?
    private var timerTask: Task<Void, Never>?
    private var gapTask: Task<Void, Never>?
    private var coverTask: Task<Void, Never>?
    private var inGap = false
    private var hostCount = 0
    /// isPaused as last acted on, so pausing and resuming each happen once per change.
    private var wasPaused = true

    private init() {}

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private var isPaused: Bool { isHeld || coveredByUIKit }

    /// Queues a notification. An identical one (same symbol, title and detail) posted within the
    /// last three seconds is dropped; at most four wait, the oldest waiting one giving way.
    func post(symbol: String, title: String, detail: String? = nil, tint: Color = ConsoleToastTint.blue) {
        let time = Self.now
        let key = symbol + "|" + title + "|" + (detail ?? "")
        recentPosts = recentPosts.filter { time - $0.value < Self.duplicateWindow }
        guard recentPosts[key] == nil else { return }
        recentPosts[key] = time

        queue.append((toast: ConsoleToast(symbol: symbol, title: title, detail: detail, tint: tint), postedAt: time))
        if queue.count > Self.queueLimit {
            queue.removeFirst(queue.count - Self.queueLimit)
        }
        showNextIfPossible()
    }

    /// Removes the visible card and everything waiting.
    func clear() {
        queue.removeAll()
        timerTask?.cancel()
        timerTask = nil
        gapTask?.cancel()
        gapTask = nil
        coverTask?.cancel()
        coverTask = nil
        inGap = false
        shownAt = nil
        current = nil
        coveredByUIKit = false
        wasPaused = isPaused
    }

    /// Slides the visible card out now (a tap on it); the next waiting one follows after a short gap.
    func dismissCurrent() {
        guard current != nil else { return }
        timerTask?.cancel()
        timerTask = nil
        shownAt = nil
        current = nil
        inGap = true
        gapTask?.cancel()
        gapTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.gap * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.inGap = false
            self.showNextIfPossible()
        }
        updateCoverWatch()
    }

    // MARK: Host bookkeeping

    fileprivate func hostAppeared(visible: Bool) {
        hostCount += 1
        isHeld = !visible
        updateCoverWatch()
    }

    /// The home went away (a game started, or Console Home was switched off): drop what is left
    /// rather than showing stale news when the home comes back.
    fileprivate func hostDisappeared() {
        hostCount = max(0, hostCount - 1)
        guard hostCount == 0 else { return }
        isHeld = true
        clear()
    }

    // MARK: Pausing

    private func pauseStateChanged() {
        let paused = isPaused
        if paused != wasPaused {
            wasPaused = paused
            if paused {
                pauseTimer()
            } else {
                resumeTimer()
                showNextIfPossible()
            }
        }
        updateCoverWatch()
    }

    private func setCovered(_ covered: Bool) {
        guard covered != coveredByUIKit else { return }
        coveredByUIKit = covered
        pauseStateChanged()
    }

    /// UIKit presentations are invisible to SwiftUI, so while a card is up or waiting (and the host
    /// is showing) they are checked four times a second. Nothing polls while there is nothing to show.
    private func updateCoverWatch() {
        let needed = hostCount > 0 && !isHeld && (current != nil || !queue.isEmpty || inGap)
        guard needed else {
            coverTask?.cancel()
            coverTask = nil
            setCovered(false)
            return
        }
        guard coverTask == nil else { return }
        coverTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.setCovered(ConsoleUIKit.isPresenting)
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }

    // MARK: Showing

    private func showNextIfPossible() {
        guard current == nil, !isPaused, !inGap else { return }
        let time = Self.now
        queue.removeAll { time - $0.postedAt > Self.maximumWait }
        guard !queue.isEmpty else {
            updateCoverWatch()
            return
        }
        if ConsoleUIKit.isPresenting {
            // Waits under the sheet; the cover watch shows it once the sheet is gone.
            setCovered(true)
            return
        }
        let next = queue.removeFirst().toast
        current = next
        remaining = Self.displayDuration
        startTimer()
        announce(next)
        updateCoverWatch()
    }

    private func announce(_ toast: ConsoleToast) {
        // A moment later, so a notification caused by a button press (Add Game's select sound)
        // is not swallowed by ConsoleSounds' one-sound-per-press rule.
        let id = toast.id
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard let self, self.current?.id == id, !self.isPaused else { return }
            ConsoleSounds.play(.notify)
        }
        if UIAccessibility.isVoiceOverRunning {
            let text = [toast.title, toast.detail].compactMap { $0 }.joined(separator: ", ")
            UIAccessibility.post(notification: .announcement, argument: text)
        }
    }

    private func startTimer() {
        timerTask?.cancel()
        guard let shown = current else { return }
        shownAt = Self.now
        let delay = max(remaining, 0.1)
        let id = shown.id
        timerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self, self.current?.id == id else { return }
            self.dismissCurrent()
        }
    }

    private func pauseTimer() {
        guard current != nil else { return }
        if let shownAt {
            remaining = max(0, remaining - (Self.now - shownAt))
        }
        timerTask?.cancel()
        timerTask = nil
        shownAt = nil
    }

    private func resumeTimer() {
        guard current != nil, timerTask == nil else { return }
        remaining = max(remaining, Self.minimumResume)
        startTimer()
    }
}

// MARK: - Host

/// Draws the current notification. Place it as an overlay on top of the home, after the pages and
/// panels. Only the card itself takes touches; the rest of the area passes them through.
struct ConsoleToastHost: View {
    let palette: ConsolePalette
    let visible: Bool

    @ObservedObject private var center = ConsoleToastCenter.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(palette: ConsolePalette, visible: Bool) {
        self.palette = palette
        self.visible = visible
    }

    /// 1 on a phone, up to about 1.35 on a large iPad.
    private static func scale(for size: CGSize) -> CGFloat {
        let short = min(size.width, size.height)
        return min(max(short / 400, 0.92), 1.35)
    }

    private var animation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.84)
    }

    private var transition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: AnyTransition.offset(x: 36, y: -28)
                .combined(with: .scale(scale: 0.9, anchor: .topTrailing))
                .combined(with: .opacity),
            removal: AnyTransition.offset(x: 90, y: 0)
                .combined(with: .opacity)
        )
    }

    var body: some View {
        GeometryReader { geo in
            let metrics = ConsoleMetrics(size: geo.size)
            let scale = Self.scale(for: geo.size)
            // Same top margin as the home's status bar, then just below its row.
            let edge = max(geo.safeAreaInsets.top, geo.safeAreaInsets.bottom, 10)
            let top = (edge - geo.safeAreaInsets.top) + max(40, metrics.avatar + 4) + 8 * scale
            let maxWidth = max(160, min(geo.size.width - metrics.barInset * 2, 320 * scale))
            let minWidth = min(210 * scale, maxWidth)
            let shown: ConsoleToast? = visible && !center.coveredByUIKit ? center.current : nil

            ZStack(alignment: .topTrailing) {
                if let toast = shown {
                    ConsoleToastCard(toast: toast, palette: palette, scale: scale,
                                     minWidth: minWidth, maxWidth: maxWidth) {
                        center.dismissCurrent()
                    }
                    .id(toast.id)
                    .transition(transition)
                }
            }
            .padding(.top, top)
            .padding(.trailing, metrics.barInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .animation(animation, value: shown?.id)
        }
        .fontDesign(.rounded)
        .onAppear { center.hostAppeared(visible: visible) }
        .onChange(of: visible) { _, isVisible in center.isHeld = !isVisible }
        .onDisappear { center.hostDisappeared() }
    }
}

/// The card: tinted symbol circle, a title and an optional detail line on the panel colour.
private struct ConsoleToastCard: View {
    let toast: ConsoleToast
    let palette: ConsolePalette
    let scale: CGFloat
    let minWidth: CGFloat
    let maxWidth: CGFloat
    let dismiss: () -> Void

    private var radius: CGFloat { 18 * scale }

    var body: some View {
        HStack(spacing: 12 * scale) {
            Image(systemName: toast.symbol)
                .font(.system(size: 15 * scale, weight: .semibold))
                .foregroundStyle(Color.white)
                .frame(width: 34 * scale, height: 34 * scale)
                .background(Circle().fill(toast.tint))
            VStack(alignment: .leading, spacing: 2 * scale) {
                Text(toast.title)
                    .font(.system(size: 15 * scale, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let detail = toast.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 13 * scale, weight: .medium, design: .rounded))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(2)
                }
            }
        }
        .padding(.leading, 10 * scale)
        .padding(.trailing, 16 * scale)
        .padding(.vertical, 10 * scale)
        .frame(minWidth: minWidth, maxWidth: maxWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(palette.panel)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(palette.separator, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.18), radius: 12 * scale, y: 4 * scale)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .onTapGesture(perform: dismiss)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Dismisses the notification")
        .accessibilityAction { dismiss() }
    }
}

// MARK: - System events

extension View {
    /// Posts console notifications for controller, firmware, library, battery, JIT and LocalDevVPN
    /// changes while the home is on screen. `active`: post only while true (changes are still
    /// tracked while false, so nothing stale is announced later). `jitReady` and `vpnUp` are the
    /// home's own polled states.
    func consoleSystemNotifications(active: Bool, jitReady: Bool, vpnUp: Bool) -> some View {
        modifier(ConsoleSystemNotifications(active: active, jitReady: jitReady, vpnUp: vpnUp))
    }
}

fileprivate struct ConsoleSystemNotifications: ViewModifier {
    let active: Bool
    let jitReady: Bool
    let vpnUp: Bool

    @StateObject private var watcher = ConsoleSystemEventWatcher()

    func body(content: Content) -> some View {
        content
            .onAppear {
                watcher.active = active
                watcher.start()
            }
            .onDisappear { watcher.stop() }
            .onChange(of: active) { _, isActive in watcher.active = isActive }
            .onChange(of: jitReady) { _, ready in watcher.jitChanged(ready) }
            .onChange(of: vpnUp) { _, up in watcher.vpnChanged(up) }
    }
}

/// Follows the shared models and turns real changes into notifications. Every source keeps a
/// baseline that is updated on every change, posted or not.
@MainActor
fileprivate final class ConsoleSystemEventWatcher: ObservableObject {
    /// The home is showing with nothing in the way (no start-up screen, no launch zoom).
    var active = false {
        didSet {
            guard active != oldValue else { return }
            activeSince = active && startedAt != nil ? now : nil
        }
    }

    /// When the home appeared (system uptime); nil while stopped.
    private var startedAt: TimeInterval?
    /// When `active` last turned on; nil while inactive.
    private var activeSince: TimeInterval?
    private var subscriptions = Set<AnyCancellable>()

    /// Physical controllers as last seen: the pad's GCController (or the pad itself when it has
    /// none, as Steam pads) and its id then, for the player slot. Strong references, so an
    /// object's identity cannot be reused by a newly connected pad.
    private var knownPads: [(handle: AnyObject, id: String)] = []
    /// Pads the system already had when the home appeared that the manager had not listed yet (its
    /// first refresh after launch lands a moment later, or after a long library load): not news.
    private var preexistingPads: [GCController] = []
    private var knownSelection: [String] = []
    private var firmwareState: FirmwareInstallState = .idle
    private var gameURLs: Set<URL> = []
    private var batteryLevel: Float = -1
    private var batteryState: UIDevice.BatteryState = .unknown
    private var jitBaseline = false
    private var vpnBaseline = false

    /// The launch's first library load fills the list; that is not news, however long it takes.
    private static var libraryFilledThisLaunch = false

    /// After the home appears or becomes active again, changes are only tracked for this long: the
    /// home is rebuilt after every game and its JIT, VPN and controller state settles then.
    private static let quietPeriod: TimeInterval = 2

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Posting is allowed only on the home, with no game (or JIT/entitlement gate or crash alert)
    /// up, and not in the first seconds after the home appeared or became active.
    private var canPost: Bool {
        guard active, startedAt != nil, let activeSince, now - activeSince >= Self.quietPeriod else { return false }
        guard case .stopped = RyujinxController.shared.isRunning else { return false }
        return true
    }

    private static func handle(for pad: BaseController) -> AnyObject {
        if let native = pad.nativeController { return native }
        return pad
    }

    func start() {
        guard startedAt == nil else { return }
        startedAt = now
        activeSince = active ? now : nil

        let controllers = ControllerManager.shared
        let pads = controllers.allControllers.filter { !$0.virtual }
        knownPads = pads.map { (handle: Self.handle(for: $0), id: $0.id) }
        preexistingPads = GCController.controllers().filter { native in
            !knownPads.contains { $0.handle === native }
        }
        knownSelection = controllers.selectedControllers
        firmwareState = RyujinxController.shared.firmwareInstallState
        let games = RyujinxController.shared.games
        gameURLs = Set(games.map(\.fileURL))
        if !games.isEmpty { Self.libraryFilledThisLaunch = true }
        batteryLevel = ConsoleStatusModel.shared.batteryLevel
        batteryState = ConsoleStatusModel.shared.batteryState
        // The real current states, not the home's freshly reset flags (which start false).
        jitBaseline = jitSessionState.isReady
        vpnBaseline = LocalDevVPNLink.isConnected()

        // @Published sends before the property changes; hopping to the next main-queue turn reads
        // the settled values (allControllers is assigned just before selectedControllers).
        controllers.$selectedControllers
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { _ = self?.controllersChanged() }
            }
            .store(in: &subscriptions)

        RyujinxController.shared.$firmwareInstallState
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { _ = self?.firmwareChanged() }
            }
            .store(in: &subscriptions)

        RyujinxController.shared.$games
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { _ = self?.gamesChanged() }
            }
            .store(in: &subscriptions)

        // Level and state are published one after the other; both are read once they have settled.
        ConsoleStatusModel.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { _ = self?.batteryChanged() }
            }
            .store(in: &subscriptions)
    }

    func stop() {
        subscriptions.removeAll()
        startedAt = nil
        activeSince = nil
        knownPads = []
        preexistingPads = []
    }

    // MARK: Controllers

    private func controllersChanged() {
        guard startedAt != nil else { return }
        let manager = ControllerManager.shared
        let pads = manager.allControllers.filter { !$0.virtual }
        let selection = manager.selectedControllers

        // Compared by object, not by id: an id is a memory address and can be reused.
        var current: [(handle: AnyObject, id: String)] = []
        var added: [BaseController] = []
        for pad in pads {
            let handle = Self.handle(for: pad)
            guard !current.contains(where: { $0.handle === handle }) else { continue }
            current.append((handle: handle, id: pad.id))
            guard !knownPads.contains(where: { $0.handle === handle }) else { continue }
            if let index = preexistingPads.firstIndex(where: { $0 === handle }) {
                preexistingPads.remove(at: index)
            } else {
                added.append(pad)
            }
        }
        let removed = knownPads.filter { known in !current.contains { $0.handle === known.handle } }
        let previousSelection = knownSelection
        knownPads = current
        knownSelection = selection
        guard canPost else { return }

        for pad in removed {
            let slot = previousSelection.firstIndex(of: pad.id).map { "Player \($0 + 1)" }
            ConsoleToastCenter.shared.post(symbol: "gamecontroller", title: "Controller Disconnected",
                                           detail: slot, tint: ConsoleToastTint.orange)
        }
        for pad in added {
            let slot = selection.firstIndex(of: pad.id).map { "Player \($0 + 1)" }
            ConsoleToastCenter.shared.post(symbol: "gamecontroller.fill", title: "Controller Connected",
                                           detail: slot, tint: ConsoleToastTint.green)
        }
    }

    // MARK: Firmware

    /// Success only: a failed install already shows an alert.
    private func firmwareChanged() {
        guard startedAt != nil else { return }
        let state = RyujinxController.shared.firmwareInstallState
        let previous = firmwareState
        firmwareState = state
        guard previous == .installing, case .installed(let version) = state, canPost else { return }
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        ConsoleToastCenter.shared.post(symbol: "checkmark.seal.fill", title: "Firmware Installed",
                                       detail: trimmed.isEmpty ? nil : "Version \(trimmed)",
                                       tint: ConsoleToastTint.blue)
    }

    // MARK: Library

    private func gamesChanged() {
        guard startedAt != nil else { return }
        let games = RyujinxController.shared.games
        let previous = gameURLs
        gameURLs = Set(games.map(\.fileURL))
        // The first load after launch fills an empty list (it can take a while with a large
        // library, so this is not timed); that is not news.
        guard Self.libraryFilledThisLaunch else {
            if !games.isEmpty { Self.libraryFilledThisLaunch = true }
            return
        }
        guard canPost else { return }

        var seen = Set<URL>()
        let added = games.filter { game in
            !previous.contains(game.fileURL) && seen.insert(game.fileURL).inserted
        }
        guard let first = added.first else { return }
        if added.count == 1 {
            let name = first.titleName.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = name.isEmpty ? first.fileURL.deletingPathExtension().lastPathComponent : name
            ConsoleToastCenter.shared.post(symbol: "plus.square.fill", title: "Game Added",
                                           detail: title, tint: ConsoleToastTint.violet)
        } else {
            ConsoleToastCenter.shared.post(symbol: "square.stack.fill", title: "\(added.count) Games Added",
                                           detail: "Your library has been updated", tint: ConsoleToastTint.violet)
        }
    }

    // MARK: Battery

    private func batteryChanged() {
        guard startedAt != nil else { return }
        let status = ConsoleStatusModel.shared
        let level = status.batteryLevel
        let state = status.batteryState
        let previousLevel = batteryLevel
        let previousState = batteryState
        guard level != previousLevel || state != previousState else { return }
        batteryLevel = level
        batteryState = state
        guard canPost else { return }

        let percent = Int((level * 100).rounded())
        let charging = state == .charging || state == .full
        let wasCharging = previousState == .charging || previousState == .full

        if state == .charging && previousState == .unplugged {
            ConsoleToastCenter.shared.post(symbol: "battery.100percent.bolt", title: "Charging",
                                           detail: level >= 0 ? "\(percent)% charged" : nil,
                                           tint: ConsoleToastTint.green)
            return
        }

        guard !charging, !wasCharging, level >= 0, previousLevel >= 0 else { return }
        if previousLevel >= 0.10 && level < 0.10 {
            ConsoleToastCenter.shared.post(symbol: "battery.0percent", title: "Battery Low",
                                           detail: "\(percent)% remaining", tint: ConsoleToastTint.red)
        } else if previousLevel >= 0.20 && level < 0.20 {
            ConsoleToastCenter.shared.post(symbol: "battery.25percent", title: "Battery Low",
                                           detail: "\(percent)% remaining", tint: ConsoleToastTint.orange)
        }
    }

    // MARK: JIT and LocalDevVPN (the home's polled states)

    /// The home's first poll after it appears or becomes active (after the start-up screen, say)
    /// falls inside the quiet period, so an already-active JIT only updates the baseline.
    func jitChanged(_ ready: Bool) {
        guard startedAt != nil else { return }
        let previous = jitBaseline
        jitBaseline = ready
        guard ready, !previous, canPost else { return }
        ConsoleToastCenter.shared.post(symbol: "bolt.fill", title: "JIT Enabled",
                                       detail: "Games are ready to start", tint: ConsoleToastTint.teal)
    }

    func vpnChanged(_ up: Bool) {
        guard startedAt != nil else { return }
        let previous = vpnBaseline
        vpnBaseline = up
        guard up != previous, canPost else { return }
        if up {
            ConsoleToastCenter.shared.post(symbol: "lock.shield.fill", title: "LocalDevVPN Connected",
                                           tint: ConsoleToastTint.blue)
        } else {
            ConsoleToastCenter.shared.post(symbol: "shield.slash.fill", title: "LocalDevVPN Disconnected",
                                           tint: ConsoleToastTint.orange)
        }
    }
}
