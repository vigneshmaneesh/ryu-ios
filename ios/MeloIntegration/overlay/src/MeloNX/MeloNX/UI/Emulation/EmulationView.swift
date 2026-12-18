//
//  EmulationView.swift
//  MeloNX
//
//  Created by Stossy11 on 23/4/2026.
//  iOS integration: keep the host menu above the gameplay layers; console-style
//  loading screen while Console Home is on.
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
                        InGameConfigView(canSwitchDockedMode: statisticsHandler.started)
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
        }
    }

    /// Console Home continues its launch fade on black with ConsoleLoadingView, which fades out on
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

    @MainActor
    private func revealMenu() {
        hideMenuTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) { isMenuVisible = true }
        hideMenuTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(6)) }
            catch { return }
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { isMenuVisible = false }
        }
    }
}
