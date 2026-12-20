import SwiftUI

struct NoJITView: View {
    let game: GameInfo
    let mirror: Bool
    @EnvironmentObject private var ryujinxController: RyujinxController
    @ObservedObject private var settings = NativeSettingsManager.shared

    init(game: GameInfo, mirror: Bool = false) {
        self.game = game
        self.mirror = mirror
    }

    private var provider: JITProvider { settings.jitProvider(JITProvider.stikdebug).value }

    private var pending: Bool {
        guard case .started(let current, .noJIT) = ryujinxController.isRunning else { return false }
        return current.id == game.id && current.titleId == game.titleId
    }

    var body: some View {
        if mirror {
            page.allowsHitTesting(false)
        } else {
            page.consoleJITInput(handle)
                .task(id: game.id) { @MainActor in
                    guard pending, !Task.isCancelled else { return }
                    EnableJIT.enableJIT(provider)
                    while !Task.isCancelled && pending {
                        if jitEnabled() {
                            sound(.launch)
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                ryujinxController.startGame(game)
                            }
                            return
                        }
                        do { try await Task.sleep(nanoseconds: 250_000_000) }
                        catch { return }
                    }
                }
        }
    }

    private func handle(_ event: MenuNavigation) {
        guard !mirror, pending, !ConsoleUIKit.isPresenting else { return }
        switch event {
        case .confirm where provider != .disabled:
            sound(.select)
            EnableJIT.enableJIT(provider, explicitRetry: true)
        case .confirm:
            sound(.bump)
        case .cancel:
            sound(.back)
            ryujinxController.lastGameLaunched = nil
            ryujinxController.isRunning = .stopped
        default: break
        }
    }

    /// Menu sounds belong to the console page only, not the classic one.
    private func sound(_ sound: ConsoleSound) {
        guard settings.consoleHome(true).value else { return }
        ConsoleSounds.play(sound)
    }

    @ViewBuilder private var page: some View {
        if settings.consoleHome(true).value {
            ConsoleJITView(game: game, provider: provider, send: handle)
        } else {
            ClassicJITView(game: game, provider: provider, handle: handle)
        }
    }
}

/// The pending game owns activation. This view only draws its status and
/// forwards explicit actions, so AirPlay can mirror it without starting a task.
struct ConsoleJITView: View {
    let game: GameInfo
    let provider: JITProvider
    let send: (MenuNavigation) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var palette: ConsolePalette { ConsolePalette(scheme) }
    private var title: String { game.titleName.isEmpty ? "Game" : game.titleName }

    var body: some View {
        ConsolePageChrome(title: "Acquiring JIT", symbol: "cpu.fill",
                          hints: provider == .disabled ? [.back()] : [.back(), .ok("Retry")],
                          palette: palette, compact: true, send: send) {
            GeometryReader { geo in
                let wide = geo.size.width >= 540 && geo.size.width > geo.size.height
                let side = max(84, min(220, wide ? geo.size.height * 0.61 : geo.size.width * 0.42))
                ScrollView {
                    Group {
                        if wide {
                            HStack(spacing: 32) {
                                cover(side)
                                details(wide: true)
                            }
                        } else {
                            VStack(spacing: 26) {
                                cover(side)
                                details(wide: false)
                            }
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .modifier(ConsoleScreenSpace(background: palette.background))
        .fontDesign(.rounded)
    }

    private func cover(_ side: CGFloat) -> some View {
        let radius = side * 0.10
        return ZStack {
            palette.tilePlaceholder
            if let image = ConsoleIconCache.image(for: game) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: side * 0.32))
                    .foregroundStyle(palette.secondaryInk)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay { ConsoleSelectionRing(cornerRadius: radius, width: 3) }
        .accessibilityHidden(true)
    }

    private func details(wide: Bool) -> some View {
        VStack(alignment: wide ? .leading : .center, spacing: 12) {
            Text(title)
                .font(.system(size: wide ? 22 : 24, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.ink)
                .lineLimit(2)
                .minimumScaleFactor(0.78)
            HStack(spacing: 9) {
                if reduceMotion {
                    Image(systemName: "hourglass")
                } else {
                    ProgressView().controlSize(.small).tint(palette.title)
                        .accessibilityHidden(true)
                }
                Text(provider == .disabled ? "Waiting for JIT" : "Waiting for \(provider.displayName)")
                    .font(.system(size: 16, weight: .semibold))
            }
            .foregroundStyle(palette.title)
            Text(provider == .disabled
                 ? "Enable JIT manually or choose a JIT enabler in System Settings."
                 : "Enable JIT in \(provider.displayName), then return here. The game will start automatically. If it stays here, select Retry.")
                .font(.system(size: 15))
                .foregroundStyle(palette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(wide ? .leading : .center)
        .frame(maxWidth: 380, alignment: wide ? .leading : .center)
    }
}
