import Combine
import Foundation
import GameController
import Melo_Controller
import SwiftUI
import UIKit

// One owner for the lifetime of the console home. A page publishes where a
// press should go, without replacing the controller's valueChangedHandlers.
private nonisolated struct ConsolePadTarget: Sendable {
    let layer: Int
    let send: @MainActor (MenuNavigation) -> Void
}

private nonisolated struct ConsolePadKey: PreferenceKey {
    static let defaultValue: ConsolePadTarget? = nil

    static func reduce(value: inout ConsolePadTarget?, nextValue: () -> ConsolePadTarget?) {
        if let next = nextValue(), next.layer >= (value?.layer ?? -1) { value = next }
    }
}

extension EnvironmentValues {
    // Only the pause overlay and its sheets inherit this live binding.
    @Entry var consolePauseMenuOpen: Binding<Bool>? = nil
}

extension View {
    func consolePauseInput(open: Binding<Bool>) -> some View {
        backgroundPreferenceValue(ConsolePadKey.self) { target in
            ConsolePadHost(target: target)
        }
        .environment(\.consolePauseMenuOpen, open)
    }

    func consoleNavigation(isActive: Bool = true, panel: Bool = false,
                           _ send: @escaping @MainActor (MenuNavigation) -> Void) -> some View {
        background {
            if isActive {
                Color.clear.preference(key: ConsolePadKey.self,
                                       value: ConsolePadTarget(layer: panel ? 2 : 1, send: send))
            }
        }
    }

    func consoleInputHost(homeActive: Bool,
                          _ home: @escaping @MainActor (MenuNavigation) -> Void) -> some View {
        backgroundPreferenceValue(ConsolePadKey.self) { target in
            ConsolePadHost(target: homeActive ? ConsolePadTarget(layer: 0, send: home) : target)
        }
    }

    func consoleJITInput(_ send: @escaping @MainActor (MenuNavigation) -> Void) -> some View {
        background {
            ConsolePadHost(target: ConsolePadTarget(layer: 4, send: send), waitingForJIT: true)
        }
    }

    /// Read only the back button in a settings sheet. Never install button handlers over
    /// the mapping editor's capture handlers, or listen during a remap.
    func consoleSheetBack(_ close: @escaping @MainActor () -> Void) -> some View {
        background {
            ConsolePadHost(target: ConsolePadTarget(layer: 3) { event in
                if event == .cancel { close() }
            }, inSheet: true)
        }
    }
}

private struct ConsolePadHost: View {
    let target: ConsolePadTarget?
    var inSheet = false
    var waitingForJIT = false
    @Environment(\.consolePauseMenuOpen) private var pauseMenu
    @StateObject private var reader = ConsolePadReader()

    private var acceptsInput: Bool {
        let session = RyujinxController.shared
        if let pauseMenu {
            guard pauseMenu.wrappedValue, session.isRunning.isRunning(),
                  session.wasManuallyPaused, session.isPaused else { return false }
        } else {
            switch session.isRunning {
            case .stopped where !waitingForJIT: break
            case .started(_, .noJIT) where waitingForJIT: break
            default: return false
            }
        }
        if !inSheet { return !ConsoleUIKit.isPresenting }
        guard let sheet = MainViewController.current?.presentedViewController else { return false }
        return !sheet.isBeingDismissed && sheet.presentedViewController == nil
    }

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onReceive(reader.frames) { _ in
                guard let target, UIApplication.shared.applicationState == .active,
                      acceptsInput else {
                    reader.suspend()
                    return
                }
                if let command = reader.read(layer: target.layer, paused: pauseMenu != nil) { target.send(command) }
            }
            .onDisappear { reader.suspend() }
    }
}

@MainActor
private final class ConsolePadReader: ObservableObject {
    let frames = Timer.publish(every: 1.0 / 60.0, on: .main, in: .common).autoconnect()
    private var states: [ObjectIdentifier: ConsolePadState] = [:]
    private var layer: Int?
    private var confirmsWithB: Bool?
    private let standard = ControllerMapping.standard()

    func suspend() {
        guard layer != nil else { return }
        layer = nil
        states.removeAll(keepingCapacity: true)
    }

    func read(layer current: Int, paused: Bool) -> MenuNavigation? {
        if layer != current {
            states.removeAll(keepingCapacity: true)
            layer = current
            MainViewController.reclaimControllerInput()
        }
        // The button that changed the setting is still down: it must be released before it means something else.
        let confirmsWithB = ConsoleMenuButtons.confirmsWithB
        if self.confirmsWithB != confirmsWithB {
            states.removeAll(keepingCapacity: true)
            self.confirmsWithB = confirmsWithB
        }
        let pads = GCController.controllers()
        if states.count > pads.count {
            states = states.filter { id, _ in pads.contains { ObjectIdentifier($0) == id } }
        }
        let now = ProcessInfo.processInfo.systemUptime
        var event: MenuNavigation?
        for pad in pads {
            let profile: GCPhysicalInputProfile = pad.extendedGamepad ?? pad.physicalInputProfile
            let mapping = ControllerMappingStore.shared.mappings[pad.vendorName ?? "Unknown"] ?? standard
            let dpad = pad.extendedGamepad?.dpad ?? profile.dpads[GCInputDirectionPad]
            let elements = profile.buttons
            var pressed: UInt16 = 0
            for (button, _) in ConsoleMenuButtons.bindings {
                guard let command = ConsoleMenuButtons.event(for: button, confirmsWithB: confirmsWithB) else { continue }
                let input = ConsoleMenuButtons.input(for: button, in: mapping)
                let element: GCControllerButtonInput?
                switch input {
                case .dpadUp: element = dpad?.up
                case .dpadDown: element = dpad?.down
                case .dpadLeft: element = dpad?.left
                case .dpadRight: element = dpad?.right
                default: element = input.gcButtonName.flatMap { elements[$0] }
                }
                guard let element else { continue }
                let down = input.isTrigger ? element.value >= max(0.001, mapping.triggerThreshold) : element.isPressed
                if down { pressed |= command.bit }
            }
            let stick: GCControllerDirectionPad?
            switch mapping.leftStick.source {
            case .left: stick = pad.extendedGamepad?.leftThumbstick ?? profile.dpads[GCInputLeftThumbstick]
            case .right: stick = pad.extendedGamepad?.rightThumbstick ?? profile.dpads[GCInputRightThumbstick]
            case .unbound: stick = nil
            }
            let axes = mapping.leftStick.apply(x: stick?.xAxis.value ?? 0, y: stick?.yAxis.value ?? 0)
            let next = states[ObjectIdentifier(pad), default: ConsolePadState()]
                .sample(buttons: pressed, x: axes.x, y: axes.y, now: now, actionsOnRelease: paused)
            // Update all pads even when another controller already sent a command this frame.
            if event == nil { event = next }
        }
        return event
    }
}
