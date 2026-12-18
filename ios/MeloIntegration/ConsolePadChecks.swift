@main
struct ConsolePadChecks {
    static func main() {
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
    }
}
