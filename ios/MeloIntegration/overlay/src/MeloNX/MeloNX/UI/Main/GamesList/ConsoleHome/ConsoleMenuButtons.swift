import Foundation
#if canImport(Melo_Controller)
import Melo_Controller
#endif

// Shared by the console reader and classic library. A gameplay remap must
// neither reverse these actions nor fire another menu command on A or B.
enum ConsoleMenuButtons {
    static let bindings: [(VirtualControllerButton, MenuNavigation)] = [
        (.dPadUp, .up), (.dPadDown, .down), (.dPadLeft, .left), (.dPadRight, .right),
        (.leftShoulder, .left), (.rightShoulder, .right),
        (.A, .confirm), (.B, .cancel), (.start, .options), (.back, .options)
    ]

    // The player's choice for all menus: B (the right-hand button) confirms and A goes back, or the reverse.
    static let confirmKey = "menuConfirmWithB"
    static let confirmTitle = "Confirm with B"
    static let confirmDetail = "In menus, B confirms and A goes back. Turn off to confirm with A and go back with B. Games keep their own controls."

    static var confirmsWithB: Bool { UserDefaults.standard.object(forKey: confirmKey) as? Bool ?? true }

    /// What a button does in a menu. Ask at each press, so that a change of the setting applies at once.
    static func event(for button: VirtualControllerButton, confirmsWithB: Bool) -> MenuNavigation? {
        switch button {
        case .A: return confirmsWithB ? .cancel : .confirm
        case .B: return confirmsWithB ? .confirm : .cancel
        default: return bindings.first { $0.0 == button }?.1
        }
    }

    /// The button shown next to "OK" or "Back". Other commands have a symbol of their own.
    static func symbol(for event: MenuNavigation, confirmsWithB: Bool) -> String? {
        switch event {
        case .confirm: return confirmsWithB ? "b.circle.fill" : "a.circle.fill"
        case .cancel: return confirmsWithB ? "a.circle.fill" : "b.circle.fill"
        default: return nil
        }
    }

    static func input(for button: VirtualControllerButton, in mapping: ControllerMapping) -> PhysicalInput {
        switch button {
        case .A: return .a
        case .B: return .b
        default:
            let input = mapping[button]
            return input == .a || input == .b ? .unbound : input
        }
    }

    static func targets(for physical: PhysicalInput, in mapping: ControllerMapping) -> [VirtualControllerButton] {
        guard physical != .unbound else { return [] }
        return bindings.compactMap { button, _ in
            input(for: button, in: mapping) == physical ? button : nil
        }
    }
}
