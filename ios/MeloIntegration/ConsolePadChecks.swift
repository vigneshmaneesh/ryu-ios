import Foundation

// Minimal stand-ins for the iOS package types when running the menu rules on macOS.
enum VirtualControllerButton: Hashable {
    case A, B, start, back, dPadUp, dPadDown, dPadLeft, dPadRight, leftShoulder, rightShoulder
}

enum PhysicalInput { case a, b, x, y, menu, unbound }

struct ControllerMapping {
    let buttons: [VirtualControllerButton: PhysicalInput]
    subscript(_ button: VirtualControllerButton) -> PhysicalInput { buttons[button] ?? .unbound }
}

@main
struct ConsolePadChecks {
    static func main() {
        for (withB, confirm, cancel) in [(true, VirtualControllerButton.B, VirtualControllerButton.A), (false, .A, .B)] {
            func event(_ button: VirtualControllerButton) -> MenuNavigation? {
                ConsoleMenuButtons.event(for: button, confirmsWithB: withB)
            }
            precondition(event(confirm) == .confirm && event(cancel) == .cancel)
            precondition(event(.dPadUp) == .up && event(.leftShoulder) == .left && event(.start) == .options)
            let shown = (ConsoleMenuButtons.symbol(for: .confirm, confirmsWithB: withB), ConsoleMenuButtons.symbol(for: .cancel, confirmsWithB: withB))
            precondition(shown == (withB ? ("b.circle.fill", "a.circle.fill") : ("a.circle.fill", "b.circle.fill")))
            precondition(ConsoleMenuButtons.symbol(for: .options, confirmsWithB: withB) == nil)
        }
        UserDefaults.standard.removeObject(forKey: ConsoleMenuButtons.confirmKey)
        precondition(ConsoleMenuButtons.confirmsWithB)
        UserDefaults.standard.set(false, forKey: ConsoleMenuButtons.confirmKey)
        precondition(!ConsoleMenuButtons.confirmsWithB)
        UserDefaults.standard.removeObject(forKey: ConsoleMenuButtons.confirmKey)
        let layouts: [(PhysicalInput, PhysicalInput)] = [(.a, .b), (.b, .a), (.x, .y), (.unbound, .unbound)]
        for (a, b) in layouts {
            let game = ControllerMapping(buttons: [.A: a, .B: b, .dPadLeft: .a, .back: .b, .start: .menu])
            precondition(ConsoleMenuButtons.input(for: .A, in: game) == .a)
            precondition(ConsoleMenuButtons.input(for: .B, in: game) == .b)
            precondition(ConsoleMenuButtons.targets(for: .a, in: game) == [.A])
            precondition(ConsoleMenuButtons.targets(for: .b, in: game) == [.B])
            precondition(ConsoleMenuButtons.targets(for: .menu, in: game) == [.start])
            precondition(ConsoleMenuButtons.targets(for: .x, in: game).isEmpty)
            precondition(game[.A] == a && game[.B] == b)
        }
        print("PASS menu confirm and back follow the setting, whatever the game uses: default, swapped, reassigned and unbound gameplay buttons")

        var input = ConsolePadState()
        func step(_ button: MenuNavigation? = nil, x: Float = 0, y: Float = 0,
                  at time: Double = 0) -> MenuNavigation? {
            input.sample(buttons: button?.bit ?? 0, x: x, y: y, now: time)
        }

        // The same sequence must work on every return from Files or an editor.
        for _ in 0..<100 {
            input = ConsolePadState()
            precondition(step(.confirm) == nil)
            precondition(step(.confirm) == nil)
            precondition(step() == nil)
            for key in MenuNavigation.allCases {
                precondition(step(key) == key)
                precondition(step(key) == nil)
                precondition(step() == nil)
            }
        }

        precondition(step(x: 0.4) == nil)
        precondition(step(x: 0.6) == .right)
        precondition(step(x: 0.6, at: 0.2) == nil)
        precondition(step(x: 0.7, at: 0.4) == .right)
        precondition(step(x: -0.7, at: 0.41) == .left)
        precondition(step(y: 0.9, at: 0.42) == .up)
        input = ConsolePadState()
        precondition(step(y: 0.9) == nil)
        precondition(step(y: 0.9, at: 2) == nil)
        precondition(step(y: 0.1, at: 3) == nil)
        precondition(step(y: -0.9, at: 4) == .down)
        print("PASS console pad press/release, held input on resume, directions and repeat timing")

        for button in [MenuNavigation.confirm, .cancel] {
            var paused = ConsolePadState()
            func sample(_ command: MenuNavigation?) -> MenuNavigation? {
                paused.sample(buttons: command?.bit ?? 0, x: 0, y: 0, now: 0, actionsOnRelease: true)
            }
            precondition(sample(button) == nil && sample(nil) == nil)
            precondition(sample(button) == nil && sample(button) == nil)
            precondition(sample(nil) == button && sample(nil) == nil)
            precondition(sample(button) == nil && sample(.down) == .down && sample(nil) == nil)
            precondition(sample(button) == nil)
            paused = ConsolePadState()
            precondition(sample(nil) == nil)
        }
        print("PASS pause menu actions fire once on release and reset on suspension")
    }
}
