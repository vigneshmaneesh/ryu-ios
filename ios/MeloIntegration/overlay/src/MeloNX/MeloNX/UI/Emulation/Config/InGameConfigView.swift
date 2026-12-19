//
//  InGameConfigView.swift
//  MeloNX
//
//  Created by Stossy11 on 7/7/2026.
//

import SwiftUI
import Melo_Controller
import Combine

struct InGameConfigView: View {
    let canSwitchDockedMode: Bool
    /// Set while Console Home is on: the button opens EmulationView's console menu instead of the
    /// classic menu. nil keeps the classic menu.
    let onOpenConsoleMenu: (() -> Void)?
    @EnvironmentObject var ryujinxController: RyujinxController
    @ObservedObject private var nativeSettings = NativeSettingsManager.shared
    @ObservedObject private var liveRender = LiveRenderSettings.shared
    @State var rotationlock: Bool = false
    @State var showControllerSettings: Bool = false

    init(canSwitchDockedMode: Bool, onOpenConsoleMenu: (() -> Void)? = nil) {
        self.canSwitchDockedMode = canSwitchDockedMode
        self.onOpenConsoleMenu = onOpenConsoleMenu
    }

    var body: some View {
        Group {
            if consoleStyle, let openConsoleMenu = onOpenConsoleMenu {
                // Console Home: a plain button; the menu itself is drawn by EmulationView.
                Button {
                    openConsoleMenu()
                } label: {
                    menuLabel
                }
                .buttonStyle(ConsolePressStyle())
            } else {
                Menu {
                    menuButton
                } label: {
                    menuLabel
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
            }
        }
        .accessibilityLabel("Emulation menu")
        .accessibilityIdentifier("emulation.menu")
        .sheet(isPresented: $showControllerSettings) {
            InGameControllerSelection()
        }
    }

    private var menuLabel: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(buttonFill, in: Circle())
            .overlay {
                Circle().strokeBorder(buttonStroke, lineWidth: 1)
            }
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }
    
    
    /// Console Home only recolours the button (a calm dark grey and a softer rim); its size,
    /// shape and position are unchanged.
    private var consoleStyle: Bool {
        nativeSettings.consoleHome(true).value
    }

    private var buttonFill: Color {
        consoleStyle ? Color(white: 0.13).opacity(0.82) : Color.black.opacity(0.75)
    }

    private var buttonStroke: Color {
        consoleStyle ? Color.white.opacity(0.18) : Color.white.opacity(0.3)
    }

    @ViewBuilder
    private var menuButton: some View {
        Button {
            ryujinxController.isPaused.toggle()
            ryujinxController.wasManuallyPaused = ryujinxController.isPaused
        } label: {
            Label {
                Text(ryujinxController.isPaused ? "Resume" : "Pause")
            } icon: {
                Image(systemName: ryujinxController.isPaused ? "play.circle" : "pause.circle")
            }
        }
        
        Toggle(isOn: Binding(
            get: { ryujinxController.isSessionDocked },
            set: { ryujinxController.setSessionDockedMode($0) }
        )) {
            Label("Docked Mode", systemImage: "dock.rectangle")
        }
        .disabled(!canSwitchDockedMode)

        Toggle(isOn: nativeSettings.performacehud(false).projectedValue) {
            Label("Performance Overlay", systemImage: "gauge.with.dots.needle.50percent")
        }

        if liveRender.isActive {
            resolutionMenu
                .disabled(!canSwitchDockedMode)
        }

        Button {
            _ = request_screenshot()
        } label: {
            Label("Save Screenshot to Photos", systemImage: "camera")
        }
        .disabled(!canSwitchDockedMode)

        Button {
            showControllerSettings = true
        } label: {
            Label {
                Text("Configure Controllers")
            } icon: {
                Image(systemName: "gamecontroller")
            }
        }
        
        if UIDevice.current.userInterfaceIdiom == .phone {
            Button {
                rotationlock.toggle()
                if rotationlock {
                    OrientationManager.lockCurrentOrientation(UIDevice.current.orientation)
                } else {
                    OrientationManager.lockOrientation(.all, rotateTo: UIDevice.current.orientation)
                }
            } label: {
                Label {
                    Text("Rotation Lock")
                } icon: {
                    Image(systemName: rotationlock ? "lock" : "lock.open")
                }
            }
        }
        
        
        Button(role: .destructive) {
            Ryujinx.stopEmulation()
            Ryujinx.emulationView = nil
            ryujinxController.isRunning = .stopped
        } label: {
            Label {
                Text("Stop Emulation")
            } icon: {
                Image(systemName: "x.circle")
            }
        }
         
    }
    
    /// Changes apply to the running game within a frame. Save keeps them for
    /// the next launch.
    private var resolutionMenu: some View {
        Menu {
            Picker(selection: Binding(
                get: { liveRender.selectedChoiceId },
                set: { _ = liveRender.select(choiceId: $0) }
            )) {
                ForEach(liveRender.choices) { choice in
                    Text(liveRender.label(for: choice, docked: ryujinxController.isSessionDocked))
                        .tag(choice.id)
                }
            } label: {
                Label("Render Resolution", systemImage: "square.resize")
            }
            .pickerStyle(.menu)

            Picker(selection: Binding(
                get: { liveRender.filter },
                set: { _ = liveRender.select(filter: $0) }
            )) {
                ForEach(ScalingFilter.allCases) { filter in
                    Text(filter.displayName).tag(filter)
                }
            } label: {
                Label("Upscaler", systemImage: "wand.and.stars")
            }
            .pickerStyle(.menu)

            Button {
                liveRender.save(to: ryujinxController)
            } label: {
                Label(liveRender.saveTarget(ryujinxController) == .game
                      ? "Save to This Game's Settings" : "Save to Global Settings",
                      systemImage: "square.and.arrow.down")
            }
        } label: {
            Label("Resolution & Upscaler", systemImage: "aspectratio")
        }
    }
}

/// The controller list opened from the in-game menu (classic and Console Home styles).
struct InGameControllerSelection: View {
    @ObservedObject var controllerManager: ControllerManager = .shared
    @State private var showingKeyboardConfig: Bool = false

    init() {}

    var body: some View {
        List {
            Section("Controller Selection") {
                if controllerManager.selectedControllers.isEmpty {
                    Text("No controllers selected, keyboard will be used")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(Array(controllerManager.resolvedSelection.enumerated()), id: \.offset) { index, entry in
                        ControllerRow(index: index, controllerId: entry.id, controllerManager: controllerManager)
                    }
                }
                if hasAvailableControllers {
                    Menu {
                        ForEach(controllerManager.allControllers.filter {
                            !contains(controllerManager.selectedControllers, value: $0)
                        }) { controller in
                            Button(controller.name) {
                                controllerManager.selectedControllers.append(controller.id)
                            }
                        }
                    } label: {
                        Label("Add Controller", systemImage: "plus.circle.fill")
                    }
                }
            }
            
            
            if controllerManager.selectedControllers.isEmpty {
                Section {
                    Button("Map Keyboard") {
                        showingKeyboardConfig = true
                    }
                    .sheet(isPresented: $showingKeyboardConfig) {
                        KeyboardConfigView()
                    }
                }
            }
        }
        .padding(.top)
        .onAppear {
            controllerManager.refreshControllersList()
        }
        .onDisappear {
            controllerManager.refreshControllersList(true)
        }
    }
    
    private var hasAvailableControllers: Bool {
        !ControllerManager.shared.allControllers
            .filter { !contains(ControllerManager.shared.selectedControllers, value: $0) }
            .isEmpty
    }
    
    func contains(_ array: [String], value: BaseController) -> Bool {
        array.contains { $0 == value.id }
    }
}
