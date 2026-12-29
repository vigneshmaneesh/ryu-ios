import UIKit

@_silgen_name("save_session_data")
nonisolated fileprivate func save_session_data()

@_silgen_name("set_device_heat")
nonisolated fileprivate func set_device_heat(_ level: UInt8)

/// Keeps the running game's graphics cache and speed report from being lost, and tells the engine how
/// hot the device is.
@MainActor
enum SessionData {
    private static var saveTask = UIBackgroundTaskIdentifier.invalid
    private static var heatObserver: NSObjectProtocol?

    /// Call when a game is paused or leaves the screen. iOS is asked for time to finish, because the app
    /// may be closed right after.
    static func save() {
        guard saveTask == .invalid else { return }
        saveTask = UIApplication.shared.beginBackgroundTask(withName: "Save session data") {
            MainActor.assumeIsolated { finishSaving() }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            save_session_data()
            DispatchQueue.main.async { MainActor.assumeIsolated { finishSaving() } }
        }
    }

    private static func finishSaving() {
        guard saveTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(saveTask)
        saveTask = .invalid
    }

    static func watchHeat() {
        sendHeat()
        guard heatObserver == nil else { return }
        heatObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { sendHeat() }
        }
    }

    private static func sendHeat() {
        set_device_heat(UInt8(clamping: ProcessInfo.processInfo.thermalState.rawValue))
    }
}
