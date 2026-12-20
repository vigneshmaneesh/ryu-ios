//
//  EmulationView.swift
//  MeloNX
//
//  Created by Stossy11 on 23/4/2026.
//  iOS integration: keep the host menu above the gameplay layers; console-style
//  loading screen and in-game menu while Console Home is on.
//

import SwiftUI
import Melo_Controller
import Combine

struct EmulationView: View {
    var game: GameInfo
    @EnvironmentObject var ryujinxController: RyujinxController
    @StateObject var controllerManager: ControllerManager = .shared
    @StateObject var statisticsHandler: StatisticsHandler = .init()
    @StateObject private var nativeSettingsManager: NativeSettingsManager = .shared

    @State var isConnected = false
    @State private var isMenuVisible = false
    @State private var hideMenuTask: Task<Void, Never>?
    /// Only a touch opens this menu. Pad navigation ends before the game resumes.
    @State private var isConsoleMenuOpen = false
    @State private var consoleRotationLock = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    func emulationView(_ airplay: Bool = false) -> some View {
        if airplay {
            MetalViewRepresentable(showView: true)
                .ignoresSafeArea()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            MetalViewContainer(showView: !isConnected, airplay: airplay,
                               ryujinxController: ryujinxController,
                               statisticsHandler: statisticsHandler,
                               nativeSettingsManager: nativeSettingsManager)
                .overlay {
                    if controllerManager.hasVirtualController() {
                        ControllerView(controller: VirtualControllerManager.shared,
                                       isEditing: false, gameId: game.titleId,
                                       gameName: game.titleName)
                            .opacity(nativeSettingsManager.setting(forKey: "On-ScreenControllerOpacity", default: 1.0).value)
                            .ignoresSafeArea(.all, edges: .vertical)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    var body: some View {
        GeometryReader { geometry in
            emulationView()
                .onAppear {
                    statisticsHandler.registerPush()
                    isConnected = Air.shared.connected
                    // This view is the only AirPlay subscriber. Replace rather
                    // than append, so earlier sessions' callbacks are released.
                    Air.shared.connectionCallbacks = [{ self.isConnected = $0 }]
                    Air.play(AnyView(emulationView(true)))
                }
                .onDisappear {
                    Air.shared.connectionCallbacks.removeAll()
                    hideMenuTask?.cancel()
                    hideMenuTask = nil
                    isMenuVisible = false
                    if isConsoleMenuOpen {
                        // Never leave a running game held by a menu that is gone.
                        isConsoleMenuOpen = false
                        releaseConsoleMenuPause()
                    }
                }
                // The console menu closes itself when the game stops or crashes.
                .onChange(of: ryujinxController.isRunning.isRunning()) { _, running in
                    guard !running, isConsoleMenuOpen else { return }
                    isConsoleMenuOpen = false
                }
                .overlay {
                    loadingOverlay
                }
                // Keep the menu mounted so fading its button doesn't destroy an
                // open native menu or controller settings sheet.
                .overlayPreferenceValue(GameViewportPreferenceKey.self) { viewportAnchor in
                    let bounds = CGRect(origin: .zero, size: geometry.size)
                    let viewport = viewportAnchor.map { geometry[$0] } ?? bounds
                    let layout = GameMenuLayout(bounds: bounds, safeInsets: geometry.safeAreaInsets,
                                                viewport: viewport,
                                                hasTouchControls: controllerManager.hasVirtualController())
                    ZStack(alignment: .topLeading) {
                        InGameConfigView(canSwitchDockedMode: statisticsHandler.started,
                                         onOpenConsoleMenu: consoleMenuOpener)
                            .opacity(isMenuVisible ? 1 : 0)
                            .allowsHitTesting(isMenuVisible)
                            .accessibilityHidden(!isMenuVisible)
                            .position(layout.buttonCenter)
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height,
                           alignment: .topLeading)
                    .background {
                        GameMenuTapObserver(revealRegion: layout.revealRegion,
                                            buttonRegion: layout.buttonFrame,
                                            isButtonVisible: isMenuVisible, onTap: revealMenu)
                    }
                }
                // Above the game, the touch controls and the menu button. Only in this view, never in
                // emulationView(true), so the AirPlay copy shows the game alone.
                .overlay {
                    consoleMenuLayer
                }
        }
    }

    @ViewBuilder
    private var consoleMenuLayer: some View {
        ZStack {
            if isConsoleMenuOpen {
                ConsoleInGameMenu(game: game,
                                  canSwitchDockedMode: statisticsHandler.started,
                                  rotationLocked: $consoleRotationLock,
                                  ryujinxController: ryujinxController,
                                  onExit: { handleConsoleMenuExit($0) })
                    .consolePauseInput(open: $isConsoleMenuOpen)
                    .transition(.opacity)
            }
        }
    }

    /// Console Home continues its launch fade with ConsoleLoadingView, which fades out on
    /// the first frame; otherwise the classic overlay is shown exactly as before. Only one of the
    /// two is mounted, so only one registers the shader/PTC progress callback.
    @ViewBuilder
    private var loadingOverlay: some View {
        if usesConsoleLoading {
            ZStack {
                if !statisticsHandler.started {
                    ConsoleLoadingView(game: game)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.3), value: statisticsHandler.started)
        } else if !statisticsHandler.started {
            LoadingOverlayView(game: game, showLogs: false)
        }
    }

    private var usesConsoleLoading: Bool {
        nativeSettingsManager.consoleHome(true).value
    }

    /// Console Home swaps the classic menu for ConsoleInGameMenu; the reveal button stays the same.
    private var usesConsoleMenu: Bool {
        nativeSettingsManager.consoleHome(true).value
    }

    /// nil keeps the classic menu.
    private var consoleMenuOpener: (() -> Void)? {
        guard usesConsoleMenu else { return nil }
        return { openConsoleMenu() }
    }

    private var consoleMenuAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .easeOut(duration: 0.22)
    }

    @MainActor
    private func revealMenu() {
        withAnimation(.easeInOut(duration: 0.2)) { isMenuVisible = true }
        if isConsoleMenuOpen {
            hideMenuTask?.cancel()
            hideMenuTask = nil
        } else {
            scheduleMenuHide()
        }
    }

    /// Hides the reveal button after 6 s, but never while the console menu is open.
    @MainActor
    private func scheduleMenuHide() {
        hideMenuTask?.cancel()
        hideMenuTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(6)) }
            catch { return }
            guard !Task.isCancelled, !isConsoleMenuOpen else { return }
            withAnimation(.easeOut(duration: 0.2)) { isMenuVisible = false }
        }
    }

    // MARK: - Console menu

    /// Pauses the game and shows the menu. Counts as a manual pause, so the scene delegate leaves
    /// the game paused when the app goes to the background and comes back with the menu still open.
    @MainActor
    private func openConsoleMenu() {
        guard !isConsoleMenuOpen, ryujinxController.isRunning.isRunning() else { return }
        if !ryujinxController.isPaused {
            ryujinxController.isPaused = true
        }
        ryujinxController.wasManuallyPaused = true
        hideMenuTask?.cancel()
        hideMenuTask = nil
        ConsoleSounds.play(.open)
        withAnimation(consoleMenuAnimation) { isConsoleMenuOpen = true }
    }

    /// Every way out of the menu except Close Game goes back to a running game. Console Home has no
    /// other pause control, and an earlier pause can only have been the app's own (scene inactive),
    /// so keeping it would leave a frozen game with nothing on screen to resume it.
    @MainActor
    private func closeConsoleMenu() {
        guard isConsoleMenuOpen else { return }
        withAnimation(consoleMenuAnimation) { isConsoleMenuOpen = false }
        releaseConsoleMenuPause()
        if isMenuVisible {
            scheduleMenuHide()
        }
    }

    @MainActor
    private func releaseConsoleMenuPause() {
        guard ryujinxController.isRunning.isRunning() else { return }
        if ryujinxController.isPaused {
            ryujinxController.isPaused = false
        }
        ryujinxController.wasManuallyPaused = false
    }

    @MainActor
    private func handleConsoleMenuExit(_ exit: ConsoleInGameMenu.Exit) {
        switch exit {
        case .resume, .dismiss:
            closeConsoleMenu()
        case .screenshot:
            closeConsoleMenu()
            // The engine captures its own next rendered frame, never the screen, so the menu cannot
            // appear in the picture. Ask now so the shot is the first frame after resuming.
            _ = request_screenshot()
        case .closeGame:
            // The same as the classic menu's Stop Emulation. The game stays paused while it stops;
            // the engine resumes it internally before tearing down, and startGame resets the flags.
            isConsoleMenuOpen = false
            Ryujinx.stopEmulation()
            Ryujinx.emulationView = nil
            ryujinxController.isRunning = .stopped
        }
    }
}
