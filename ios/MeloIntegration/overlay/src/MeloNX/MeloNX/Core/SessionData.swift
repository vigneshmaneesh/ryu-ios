import SwiftUI
import UIKit

@_silgen_name("save_session_data")
nonisolated fileprivate func save_session_data()

@_silgen_name("set_device_heat")
nonisolated fileprivate func set_device_heat(_ level: UInt8)

@_silgen_name("set_speed_report")
nonisolated fileprivate func set_speed_report(_ enabled: UInt8)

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

    /// Call right before the engine starts a game.
    static func begin() {
        set_speed_report(SpeedReport.isEnabled ? 1 : 0)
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

struct SpeedReportToggle: View {
    @AppStorage(SpeedReport.key) private var isOn = true

    var body: some View {
        NativeToggleRow(SpeedReport.title, icon: "chart.xyaxis.line", isOn: $isOn, info: SpeedReport.detail)
    }
}
