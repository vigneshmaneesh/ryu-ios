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
