//
//  PerformanceOverlay.swift
//  MeloNX
//
//  Created by Stossy11 on 21/12/2024.
//  iOS integration: the memory poller and battery observer end with the
//  overlay, and the overlay observes only its own statistics. Console Home
//  draws it as a rounded card.
//

import SwiftUI
import Combine

@MainActor
class MemoryUsageMonitor: ObservableObject {
    @Published private(set) var memoryUsage: UInt64 = 0
    @Published private(set) var donatedMemory: UInt64 = 0
    private var task: Task<Void, Never>?

    private static let formatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .memory
        return formatter
    }()

    deinit {
        task?.cancel()
    }

    func start() {
        guard task == nil else { return }
        // Hold the monitor weakly so a closed overlay can be released and
        // its polling loop ends, instead of running for the rest of the app.
        task = Task { [weak self] in
            while !Task.isCancelled {
                if let monitor = self { monitor.updateMemoryUsage() } else { return }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func updateMemoryUsage() {
        var taskInfo = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride) / 4

        let result: kern_return_t = withUnsafeMutablePointer(to: &taskInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }

        let usage = result == KERN_SUCCESS ? taskInfo.phys_footprint : 0
        if usage != memoryUsage { memoryUsage = usage }

        let donated = MLXRamDonor.sharedIfExists?.donatedBytes() ?? 0
        if donated != donatedMemory { donatedMemory = donated }
    }

    func formatMemorySize(_ bytes: UInt64) -> String {
        Self.formatter.string(fromByteCount: Int64(bytes))
    }
}

struct PerformanceOverlayView: View {
    @StateObject private var memorymonitor = MemoryUsageMonitor()
    @StateObject private var nativeSettings: NativeSettingsManager = .shared
    @ObservedObject var statistics: PerformanceStatistics

    @State private var batteryLevel: Int = Int(UIDevice.current.batteryLevel * 100)
    @State private var batteryObserver: NSObjectProtocol?

    @ViewBuilder
    var content: some View {
        if nativeSettings.horizontalorvertical(false).bool {
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 8) { overlayText }
                upscalerLabel
            }
            .padding(10)
        } else {
            VStack(alignment: .trailing, spacing: 8) {
                overlayText
                upscalerLabel
            }
            .padding(10)
            .frame(minWidth: 150)
        }
    }

    @ViewBuilder
    var overlayText: some View {
        if nativeSettings.showBatteryPercentage(false).bool {
            Text("Battery: \(batteryLevel)%")
                .foregroundStyle(.white)
        }

        Text(nativeSettings.performanceFrameTime(true).bool ? statistics.formatFPS() + (" (\(statistics.frameTime)ms)") : statistics.formatFPS())
            .foregroundStyle(.white)

        if nativeSettings.performanceRam(true).bool {
            Text("RAM: " + memorymonitor.formatMemorySize(memorymonitor.memoryUsage))
                .foregroundStyle(.white)

            if memorymonitor.donatedMemory > 0 {
                Text("Donated: " + memorymonitor.formatMemorySize(memorymonitor.donatedMemory))
                    .foregroundStyle(.white)
            }
        }

        if nativeSettings.performanceFIFO(false).bool {
            Text("FIFO: \(statistics.fifo, specifier: "%.2f")%")
                .foregroundStyle(.white)
        }
    }

    /// Console Home draws the HUD as a rounded card in SF Pro Rounded; every metric and
    /// position option is unchanged.
    private var consoleStyle: Bool {
        nativeSettings.consoleHome(true).value
    }

    @ViewBuilder
    private var styledContent: some View {
        if consoleStyle {
            content
                .font(.system(.caption, design: .rounded).monospacedDigit())
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.black.opacity(0.55))
                )
        } else {
            content
                .background(Color.black.opacity(0.7))
        }
    }

    private var upscalerLabel: some View {
        Text("Upscaler: " + statistics.upscaler)
            .font(consoleStyle ? Font.system(.caption2, design: .rounded) : Font.caption2)
            .foregroundStyle(.white)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("emulation.upscaler")
    }

    var body: some View {
        styledContent
            .onAppear {
                memorymonitor.start()
                UIDevice.current.isBatteryMonitoringEnabled = true
                batteryLevel = Int(UIDevice.current.batteryLevel * 100)

                if batteryObserver == nil {
                    batteryObserver = NotificationCenter.default.addObserver(
                        forName: UIDevice.batteryLevelDidChangeNotification,
                        object: nil,
                        queue: .main
                    ) { _ in
                        batteryLevel = Int(UIDevice.current.batteryLevel * 100)
                    }
                }
            }
            .onDisappear {
                memorymonitor.stop()
                if let batteryObserver {
                    NotificationCenter.default.removeObserver(batteryObserver)
                }
                batteryObserver = nil
            }
    }
}
