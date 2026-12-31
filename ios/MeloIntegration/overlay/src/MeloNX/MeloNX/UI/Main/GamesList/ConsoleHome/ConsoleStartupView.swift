//
//  ConsoleStartupView.swift
//  MeloNX
//
//  Optional once-per-launch user picker for households with multiple profiles.
//
//  It only exists inside ConsoleHomeView, so it is never on screen while a game runs. Controller
//  input arrives through the home's own input host (.consoleNavigation); nothing here installs
//  controller handlers or polls.
//

import SwiftUI
import UIKit
import Foundation

// MARK: - Settings and gating

enum ConsoleStartup {
    /// Set by the first shouldShow() of the launch. ConsoleHomeView asks from a @State initial
    /// value, which is evaluated on every init of the view (each parent redraw), but only the first
    /// answer is kept; later answers are always false and cost nothing (no disk read).
    private static var decided = false

    static let pickerKey = "consoleStartupUserPicker"

    /// Settings > Choose User at Start-up (on by default).
    static var pickerEnabled: Bool {
        get { UserDefaults.standard.object(forKey: pickerKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: pickerKey) }
    }

    static func shouldShow() -> Bool {
        guard !decided else { return false }
        decided = true
        guard pickerEnabled, !shouldStandDown else { return false }
        return ConsoleStartupProfiles.userCount() >= 2
    }

    // Setup and automatic game launches can also arrive after the first check.
    static var shouldStandDown: Bool {
        !UserDefaults.standard.bool(forKey: "hasSetupFinished")
            || RyujinxController.shared.lastGameLaunched != nil
    }
}

/// Read-only copy of ConsoleProfilesView's loader: the same Profiles.json and base64 avatars.
private struct ConsoleStartupProfiles {
    let accounts: [Account]
    let current: String
    let images: [String: UIImage]

    static var profilePath: URL {
        URL.documentsDirectory.appendingPathComponent("system").appendingPathComponent("Profiles.json")
    }

    private static func decode() -> Profiles? {
        guard let data = try? Data(contentsOf: profilePath) else { return nil }
        return try? JSONDecoder().decode(Profiles.self, from: data)
    }

    static func userCount() -> Int {
        decode()?.profiles.count ?? 0
    }

    static func load() -> ConsoleStartupProfiles? {
        guard let decoded = decode() else { return nil }
        var images: [String: UIImage] = [:]
        for account in decoded.profiles {
            if let base64 = account.image, let imageData = Data(base64Encoded: base64),
               let image = UIImage(data: imageData) {
                images[account.id] = image
            }
        }
        return ConsoleStartupProfiles(accounts: decoded.profiles, current: decoded.last_opened, images: images)
    }
}

// MARK: - View

struct ConsoleStartupView: View {
    let palette: ConsolePalette
    let onFinished: (_ userChanged: Bool) -> Void

    init(palette: ConsolePalette, onFinished: @escaping (_ userChanged: Bool) -> Void) {
        self.palette = palette
        self.onFinished = onFinished
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Reset to false by AppRootView when the app version changed; its setup sheet then covers the
    /// home, so the start-up screen bows out silently.
    @AppStorage("hasSetupFinished") private var setupFinished = true

    @State private var finished = false
    @State private var leaving = false

    @State private var profiles: ConsoleStartupProfiles?
    @State private var focus = 0
    @State private var errorMessage: String?
    @State private var cursorMoves = 0
    @State private var bumpCount = 0
    @State private var bumpDirection: CGFloat = 1
    @Namespace private var cursorSpace

    private var cursorSpring: Animation { ConsoleMotion.cursor(reduceMotion: reduceMotion) }

    var body: some View {
        ZStack {
            palette.background
                .ignoresSafeArea()

            if profiles != nil { picker }
        }
        .opacity(leaving ? 0 : 1)
        // Keeps taking touches while it fades (every handler ignores them once finished), so a tap
        // in those few frames cannot reach a tile or dock button of the home underneath.
        .contentShape(Rectangle())
        .fontDesign(.rounded)
        .statusBarHidden(true)
        .sensoryFeedback(.selection, trigger: cursorMoves)
        .sensoryFeedback(.impact(weight: .light), trigger: bumpCount)
        .onChange(of: cursorMoves) { _, _ in ConsoleSounds.tick(enabled: ConsoleSounds.isEnabled) }
        .consoleNavigation(isActive: !finished) { event in handle(event) }
        .onAppear(perform: start)
        .onChange(of: setupFinished) { _, done in
            if !done { finish(userChanged: false) }
        }
    }

    // MARK: Flow

    private func start() {
        guard profiles == nil, !finished else { return }
        guard !ConsoleStartup.shouldStandDown, ConsoleStartup.pickerEnabled,
              let loaded = ConsoleStartupProfiles.load(), loaded.accounts.count >= 2 else {
            finished = true
            onFinished(false)
            return
        }
        profiles = loaded
        focus = loaded.accounts.firstIndex { $0.id == loaded.current } ?? 0
    }

    /// Fades the whole screen out, then reports once.
    private func finish(userChanged: Bool) {
        guard !finished else { return }
        finished = true
        let fade = reduceMotion ? 0.2 : 0.28
        withAnimation(.easeOut(duration: fade)) { leaving = true }
        let report = onFinished
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(fade * 1000)))
            report(userChanged)
        }
    }

    // MARK: Picker

    private var accounts: [Account] { profiles?.accounts ?? [] }

    private static func avatarSide(for size: CGSize) -> CGFloat {
        min(max(size.height * 0.26, 72), 150)
    }

    private var picker: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let side = Self.avatarSide(for: geo.size)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Text("Who's playing?")
                        .font(.system(size: min(max(side * 0.2, 22), 30), weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.ink)
                    pickerRow(side: side, width: geo.size.width)
                    Text(errorMessage ?? " ")
                        .font(.system(size: 15, weight: .medium, design: .rounded))
                        .foregroundStyle(palette.destructive)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 480)
                        .opacity(errorMessage == nil ? 0 : 1)
                        .accessibilityHidden(errorMessage == nil)
                    Spacer(minLength: 0)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            ConsoleHintBar(items: [.back("Skip"), .ok("Choose")], palette: palette, send: handle)
        }
    }

    private func pickerRow(side: CGFloat, width: CGFloat) -> some View {
        let list = accounts
        let current = profiles?.current ?? ""
        let focused = focus
        // keyframeAnimator's content closure is @Sendable: only plain values go in.
        let direction = bumpDirection
        let nudges = !reduceMotion

        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: side * 0.3) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, account in
                        userItem(account, index: index, side: side, isCurrent: account.id == current,
                                 focused: index == focused)
                            .id(account.id)
                    }
                }
                .padding(.horizontal, 32)
                .padding(.vertical, 24)
                .frame(minWidth: width)
                .keyframeAnimator(initialValue: CGFloat(0), trigger: bumpCount) { view, x in
                    view.offset(x: nudges ? x * direction : 0)
                } keyframes: { _ in
                    KeyframeTrack {
                        CubicKeyframe(6, duration: 0.06)
                        SpringKeyframe(0, duration: 0.2, spring: .smooth)
                    }
                }
            }
            .scrollClipDisabled()
            .onAppear { scrollToFocus(proxy, animated: false) }
            .onChange(of: focus) { _, _ in scrollToFocus(proxy, animated: true) }
        }
    }

    private func scrollToFocus(_ proxy: ScrollViewProxy, animated: Bool) {
        let list = accounts
        guard list.indices.contains(focus) else { return }
        let target = list[focus].id
        if animated {
            withAnimation(.easeOut(duration: 0.22)) { proxy.scrollTo(target, anchor: .center) }
        } else {
            proxy.scrollTo(target, anchor: .center)
        }
    }

    private func nameFont(_ side: CGFloat) -> CGFloat {
        min(max(side * 0.13, 14), 20)
    }

    private func userItem(_ account: Account, index: Int, side: CGFloat, isCurrent: Bool, focused: Bool) -> some View {
        VStack(spacing: 12) {
            ConsoleAvatar(image: profiles?.images[account.id], side: side, palette: palette)
                .overlay(alignment: .bottomTrailing) {
                    if isCurrent {
                        currentBadge(side: side)
                    }
                }
                .overlay {
                    if focused {
                        ConsoleSelectionRing(cornerRadius: side / 2)
                            .matchedGeometryEffect(id: "console-cursor", in: cursorSpace)
                    }
                }
                .scaleEffect(focused ? 1.06 : 1)
            Text(account.name)
                .font(.system(size: nameFont(side), weight: focused ? .semibold : .medium, design: .rounded))
                .foregroundStyle(focused ? palette.title : palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: side + 24)
        }
        .contentShape(Rectangle())
        .onTapGesture { tap(index) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isCurrent ? "\(account.name), current user" : account.name)
        .accessibilityAddTraits(focused ? [.isButton, .isSelected] : [.isButton])
        .accessibilityHint("Plays as this user")
    }

    private func currentBadge(side: CGFloat) -> some View {
        let badge = max(20, side * 0.22)
        return Image(systemName: "checkmark.circle.fill")
            .font(.system(size: badge, weight: .semibold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(Color.white, palette.title)
            .background(Circle().fill(palette.background).padding(-2))
            .offset(x: badge * 0.08, y: badge * 0.08)
            .accessibilityHidden(true)
    }

    /// Touch chooses straight away.
    private func tap(_ index: Int) {
        guard !finished, accounts.indices.contains(index) else { return }
        if index != focus {
            withAnimation(cursorSpring) { focus = index }
        }
        choose(index)
    }

    private func move(by step: Int) {
        let next = focus + step
        guard accounts.indices.contains(next) else {
            bump(CGFloat(step))
            return
        }
        withAnimation(cursorSpring) { focus = next }
        cursorMoves += 1
    }

    private func bump(_ direction: CGFloat) {
        bumpDirection = direction < 0 ? -1 : 1
        bumpCount += 1
        ConsoleSounds.play(.bump)
    }

    /// Same rule as ConsoleProfilesView.select: only switch when it is a different user.
    private func choose(_ index: Int) {
        guard !finished, let profiles, profiles.accounts.indices.contains(index) else { return }
        let account = profiles.accounts[index]
        var changed = false
        if account.id != profiles.current {
            guard Ryujinx.openUser(userId: account.id) else {
                ConsoleSounds.play(.error)
                withAnimation(.easeOut(duration: 0.15)) {
                    errorMessage = "Could not switch to \(account.name). Try again, or choose Skip to keep the current user."
                }
                return
            }
            changed = true
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        ConsoleSounds.play(.select)
        finish(userChanged: changed)
    }

    /// B or Skip: keep the user that is already opened.
    private func keepCurrent() {
        guard !finished else { return }
        ConsoleSounds.play(.back)
        finish(userChanged: false)
    }

    // MARK: Controller

    private func handle(_ event: MenuNavigation) {
        guard !finished, profiles != nil else { return }
        switch event {
        case .left: move(by: -1)
        case .right: move(by: 1)
        case .confirm: choose(focus)
        case .cancel: keepCurrent()
        case .up, .down, .options: ConsoleSounds.play(.bump)
        }
    }
}
