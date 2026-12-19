//
//  ConsoleStartupView.swift
//  MeloNX
//
//  Ryu integration: the once-per-launch start-up screen drawn over the console home. An original
//  short intro (a rounded tile with an orbit mark pops in with a soft ring pulse, then the word
//  "Ryu" rises beneath it), followed by a "Who's playing?" user picker when there is more than one
//  user. Both parts can be turned off in Settings > Interface.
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
    /// Set once the start-up screen has appeared; lives for the process, not the view.
    static var shownThisLaunch = false
    /// Set by the first shouldShow() of the launch. ConsoleHomeView asks from a @State initial
    /// value, which is evaluated on every init of the view (each parent redraw), but only the first
    /// answer is kept; later answers are always false and cost nothing (no disk read).
    private static var decided = false

    static let introKey = "consoleStartupIntro"
    static let pickerKey = "consoleStartupUserPicker"

    /// Settings > Start-up Animation (on by default).
    static var introEnabled: Bool {
        get { UserDefaults.standard.object(forKey: introKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: introKey) }
    }

    /// Settings > Choose User at Start-up (on by default).
    static var pickerEnabled: Bool {
        get { UserDefaults.standard.object(forKey: pickerKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: pickerKey) }
    }

    /// Whether the start-up screen should be put up now. False once it has shown this launch, when
    /// both parts are off, while a game is about to start on its own (lastGameLaunched), before
    /// first-time setup has finished, or when only the picker is on and there are fewer than 2 users.
    static func shouldShow() -> Bool {
        guard !decided, !shownThisLaunch else { return false }
        decided = true
        let intro = introEnabled
        let picker = pickerEnabled
        guard intro || picker else { return false }
        guard RyujinxController.shared.lastGameLaunched == nil else { return false }
        guard UserDefaults.standard.bool(forKey: "hasSetupFinished") else { return false }
        if !intro && ConsoleStartupProfiles.userCount() < 2 { return false }
        return true
    }

    /// Checked again once the screen is up: hasSetupFinished is only reset for a new app version
    /// in AppRootView.onAppear (after the home was built, so its setup sheet would cover the intro),
    /// and a URL can ask for a game to start on its own (lastGameLaunched) a moment after launch.
    @MainActor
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

private enum ConsoleStartupPhase: Equatable {
    /// Before onAppear has read the settings and the user list.
    case loading
    case intro
    case picker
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

    @State private var phase: ConsoleStartupPhase = .loading
    @State private var finished = false
    @State private var leaving = false

    // Intro
    /// 0 hidden, 1 mark shown, 2 word shown.
    @State private var introStep = 0
    @State private var ringPulse = false

    // Picker
    @State private var profiles: ConsoleStartupProfiles?
    @State private var focus = 0
    @State private var pickerShown = false
    @State private var errorMessage: String?
    @State private var cursorMoves = 0
    @State private var bumpCount = 0
    @State private var bumpDirection: CGFloat = 1
    @Namespace private var cursorSpace

    private var cursorSpring: Animation { ConsoleMotion.cursor(reduceMotion: reduceMotion) }

    private var phaseAnimation: Animation {
        reduceMotion ? Animation.easeOut(duration: 0.2) : Animation.spring(response: 0.4, dampingFraction: 0.9)
    }

    var body: some View {
        ZStack {
            palette.background
                .ignoresSafeArea()

            switch phase {
            case .loading:
                Color.clear
            case .intro:
                intro
                    .transition(.opacity)
            case .picker:
                picker
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
            }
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
        .task(id: phase) { await runIntro() }
    }

    // MARK: Flow

    private func start() {
        guard phase == .loading, !finished else { return }
        ConsoleStartup.shownThisLaunch = true
        if ConsoleStartup.shouldStandDown {
            finish(userChanged: false)
        } else if ConsoleStartup.introEnabled {
            phase = .intro
        } else if let loaded = pickerProfiles() {
            showPicker(loaded, animated: false)
        } else {
            finish(userChanged: false)
        }
    }

    /// The user list, only when the picker is on and there is a choice to make.
    private func pickerProfiles() -> ConsoleStartupProfiles? {
        guard ConsoleStartup.pickerEnabled, let loaded = ConsoleStartupProfiles.load(),
              loaded.accounts.count >= 2 else { return nil }
        return loaded
    }

    private func runIntro() async {
        guard phase == .intro, !finished else { return }
        if reduceMotion {
            try? await Task.sleep(for: .milliseconds(120))
            guard phase == .intro, !finished, !Task.isCancelled else { return }
            if ConsoleStartup.shouldStandDown {
                finish(userChanged: false)
                return
            }
            ConsoleSounds.play(.startup)
            withAnimation(.easeOut(duration: 0.35)) { introStep = 2 }
            try? await Task.sleep(for: .milliseconds(1250))
        } else {
            try? await Task.sleep(for: .milliseconds(150))
            guard phase == .intro, !finished, !Task.isCancelled else { return }
            // The setup sheet or a URL-started game may have arrived since onAppear: no jingle then.
            if ConsoleStartup.shouldStandDown {
                finish(userChanged: false)
                return
            }
            // The jingle starts as the mark appears.
            ConsoleSounds.play(.startup)
            withAnimation(.spring(response: 0.45, dampingFraction: 0.62)) { introStep = 1 }
            withAnimation(.easeOut(duration: 0.9)) { ringPulse = true }
            try? await Task.sleep(for: .milliseconds(400))
            guard phase == .intro, !finished, !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) { introStep = 2 }
            try? await Task.sleep(for: .milliseconds(850))
        }
        guard phase == .intro, !finished, !Task.isCancelled else { return }
        endIntro()
    }

    /// The intro's natural end, or a skip (any tap or controller press).
    private func endIntro() {
        guard phase == .intro, !finished else { return }
        if !ConsoleStartup.shouldStandDown, let loaded = pickerProfiles() {
            showPicker(loaded, animated: true)
        } else {
            finish(userChanged: false)
        }
    }

    private func showPicker(_ loaded: ConsoleStartupProfiles, animated: Bool) {
        profiles = loaded
        // The currently opened user starts focused.
        focus = loaded.accounts.firstIndex { $0.id == loaded.current } ?? 0
        errorMessage = nil
        if animated {
            withAnimation(phaseAnimation) { phase = .picker }
        } else {
            phase = .picker
        }
        withAnimation(reduceMotion ? Animation.easeOut(duration: 0.2)
                      : Animation.spring(response: 0.5, dampingFraction: 0.86).delay(0.08)) {
            pickerShown = true
        }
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

    // MARK: Intro

    private var intro: some View {
        GeometryReader { geo in
            let side = min(max(min(geo.size.width, geo.size.height) * 0.22, 84), 150)
            VStack(spacing: side * 0.22) {
                mark(side: side)
                Text("Ryu")
                    .font(.system(size: min(max(side * 0.36, 32), 52), weight: .bold, design: .rounded))
                    .foregroundStyle(palette.ink)
                    .opacity(introStep >= 2 ? 1 : 0)
                    .offset(y: introStep >= 2 || reduceMotion ? 0 : side * 0.12)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .contentShape(Rectangle())
        .onTapGesture { endIntro() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ryu")
        .accessibilityHint("Double-tap to skip")
        .accessibilityAddTraits(.isButton)
    }

    private func mark(side: CGFloat) -> some View {
        let radius = side * 0.26
        let shown = introStep >= 1
        return ZStack {
            // A soft ring that spreads out once as the tile lands.
            if !reduceMotion && introStep >= 1 {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(palette.title, lineWidth: 3)
                    .frame(width: side, height: side)
                    .scaleEffect(ringPulse ? 1.75 : 1)
                    .opacity(ringPulse ? 0 : 0.55)
            }
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(LinearGradient(colors: [palette.title, Color(red: 0.56, green: 0.42, blue: 1.0)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: side, height: side)
                .overlay {
                    // An abstract orbit: a ring with one small moon.
                    ZStack {
                        Circle()
                            .strokeBorder(Color.white, lineWidth: side * 0.07)
                            .frame(width: side * 0.46, height: side * 0.46)
                        Circle()
                            .fill(Color.white)
                            .frame(width: side * 0.14, height: side * 0.14)
                            .offset(x: side * 0.2, y: -side * 0.2)
                    }
                }
                .shadow(color: palette.title.opacity(0.35), radius: side * 0.12, y: side * 0.04)
                .scaleEffect(shown || reduceMotion ? 1 : 0.55)
                .rotationEffect(.degrees(shown || reduceMotion ? 0 : -8))
                .opacity(shown ? 1 : 0)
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
                        .opacity(pickerShown ? 1 : 0)
                        .offset(y: pickerShown || reduceMotion ? 0 : -10)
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
                .opacity(pickerShown ? 1 : 0)
        }
    }

    private func pickerRow(side: CGFloat, width: CGFloat) -> some View {
        let list = accounts
        let current = profiles?.current ?? ""
        let focused = focus
        let shown = pickerShown
        // keyframeAnimator's content closure is @Sendable: only plain values go in.
        let direction = bumpDirection
        let nudges = !reduceMotion

        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: side * 0.3) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, account in
                        userItem(account, index: index, side: side, isCurrent: account.id == current,
                                 focused: index == focused)
                            .opacity(shown ? 1 : 0)
                            .offset(y: shown || reduceMotion ? 0 : 22)
                            .animation(reduceMotion ? Animation.easeOut(duration: 0.2)
                                       : Animation.spring(response: 0.5, dampingFraction: 0.82).delay(0.05 * Double(index)),
                                       value: shown)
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
                    errorMessage = "Could not switch to \(account.name). Try again, or press B to keep the current user."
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
        guard !finished else { return }
        switch phase {
        case .loading:
            break
        case .intro:
            // Any press skips the intro.
            endIntro()
        case .picker:
            switch event {
            case .left:
                move(by: -1)
            case .right:
                move(by: 1)
            case .confirm:
                choose(focus)
            case .cancel:
                keepCurrent()
            case .up, .down, .options:
                ConsoleSounds.play(.bump)
            }
        }
    }
}
