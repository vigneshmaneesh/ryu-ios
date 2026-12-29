import SwiftUI

@_silgen_name("set_game_thread_priority")
fileprivate func set_game_thread_priority(_ enabled: UInt8)

/// Tells iOS which engine threads a running game waits for. See HostThreadPriority.cs.
enum GameThreadPriority {
    static let key = "prioritizeGameThreads"
    static let title = "Prioritize Game Threads"
    static let detail = "Tells iOS to put the running game ahead of background work. May keep games steadier when the device is busy. Restart the app to apply."

    /// Read once per app run: some engine threads live as long as the app.
    private static let isEnabled = UserDefaults.standard.object(forKey: key) as? Bool ?? true

    static func apply(to emulationThread: Thread) {
        NSLog("Game thread priority: %@", isEnabled ? "on" : "off")
        set_game_thread_priority(isEnabled ? 1 : 0)
        if isEnabled { emulationThread.qualityOfService = .userInitiated }
    }
}

struct GameThreadPriorityToggle: View {
    @AppStorage(GameThreadPriority.key) private var isOn = true

    var body: some View {
        NativeToggleRow(GameThreadPriority.title, icon: "gauge.with.dots.needle.67percent", isOn: $isOn,
                        info: GameThreadPriority.detail)
    }
}
