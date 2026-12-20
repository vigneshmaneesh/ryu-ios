// Shared with the classic library. Keep these input rules free of UI dependencies
// so the same transitions can be exercised by the Mac build.
nonisolated enum MenuNavigation: Int, CaseIterable, Hashable {
    case up, down, left, right, confirm, cancel, options

    var bit: UInt16 { UInt16(1) << rawValue }
}

nonisolated struct ConsolePadState {
    private var pendingAction: MenuNavigation?
    private var previous: UInt16?
    private var stick: MenuNavigation?
    private var nextRepeat = Double.infinity

    // A new controller or newly dismissed picker must see a release before a
    // held button can activate anything. Moving the stick repeats after a delay.
    mutating func sample(buttons: UInt16, x: Float, y: Float, now: Double,
                         actionsOnRelease: Bool = false) -> MenuNavigation? {
        let last = previous
        previous = buttons
        let magnitude = max(abs(x), abs(y))
        var direction = stick
        if magnitude < 0.3 {
            direction = nil
        } else if magnitude >= 0.5 {
            direction = abs(x) >= abs(y) ? (x < 0 ? .left : .right) : (y < 0 ? .down : .up)
        }

        let moved = direction != stick
        stick = direction
        guard let last else { return nil }

        let pressed = buttons & ~last
        if pressed != 0 {
            nextRepeat = .infinity
            let command = MenuNavigation.allCases.first { pressed & $0.bit != 0 }
            pendingAction = nil
            // Do not resume a paused game with the menu's A or B still down.
            if actionsOnRelease, command == .confirm || command == .cancel {
                pendingAction = command
                return nil
            }
            return command
        }
        if let pendingAction {
            guard buttons & pendingAction.bit == 0 else { return nil }
            self.pendingAction = nil
            return pendingAction
        }
        guard let direction else { return nil }
        if moved {
            nextRepeat = now + 0.36
            return direction
        }
        guard now >= nextRepeat else { return nil }
        nextRepeat = now + 0.16
        return direction
    }
}
