//
//  StatisticsHandler.swift
//  MeloNX
//
//  Created by Stossy11 on 26/5/2026.
//  iOS integration: separate the one-time "started" signal from the HUD
//  numbers so frame statistics only refresh the performance overlay.
//

import SwiftUI
import Foundation
import Combine

/// Values shown by the performance overlay. Only the overlay observes this.
final class PerformanceStatistics: ObservableObject {
    @Published private(set) var fps: Double = 0
    @Published private(set) var frameTime: Double = 0
    @Published private(set) var fifo: Double = 0
    @Published private(set) var upscaler = "Waiting for renderer"

    func formatFPS() -> String {
        String(format: "FPS: %.2f", fps)
    }

    fileprivate func update(fps: Double, frameTime: Double, fifo: Double) {
        if self.fps != fps { self.fps = fps }
        if self.frameTime != frameTime { self.frameTime = frameTime }
        if self.fifo != fifo { self.fifo = fifo }
    }

    fileprivate func setUpscaler(_ value: String) {
        if upscaler != value { upscaler = value }
    }
}

/// Owned by the gameplay view. Publishes only when the first frame arrives,
/// so routine statistics do not re-evaluate the gameplay hierarchy.
final class StatisticsHandler: ObservableObject {
    @Published private(set) var started: Bool = false
    let performance = PerformanceStatistics()

    // The engine keeps one registration per callback name. Register once per
    // process and route each sample to the handler of the current session,
    // instead of retaining a new callback box for every gameplay view.
    private static let routeLock = NSLock()
    private static weak var current: StatisticsHandler?
    private static var registered = false

    private static var currentHandler: StatisticsHandler? {
        routeLock.lock()
        defer { routeLock.unlock() }
        return current
    }

    func registerPush() {
        // Ryu integration: create the play-time tracker while the game loads, so it reads the
        // opened user before the first frame instead of during gameplay.
        _ = ConsolePlayTime.shared

        Self.routeLock.lock()
        Self.current = self
        let needsRegistration = !Self.registered
        Self.registered = true
        Self.routeLock.unlock()

        guard needsRegistration else { return }

        CallbackManager.register(name: "upscaler_status") { data in
            guard let ptr = data.ptr, data.len > 0, data.len < 512,
                  let handler = StatisticsHandler.currentHandler else { return }
            let message = String(decoding: Data(bytes: ptr, count: Int(data.len)), as: UTF8.self)
            DispatchQueue.main.async {
                handler.performance.setUpscaler(message.hasPrefix("MetalFX")
                    ? message + " · OS " + UIDevice.current.systemVersion : message)
            }
        }
        CallbackManager.register(name: "push_statistics") { data in
            guard let ptr = data.ptr, data.len >= 33,
                  let handler = StatisticsHandler.currentHandler else { return }

            let fps = ptr.loadUnaligned(fromByteOffset: 0, as: Double.self)
            let frameTime = ptr.loadUnaligned(fromByteOffset: 8, as: Double.self)
            let started = ptr.load(fromByteOffset: 16, as: UInt8.self) != 0
            let fifo = ptr.loadUnaligned(fromByteOffset: 17, as: Double.self)

            DispatchQueue.main.async {
                if handler.started != started {
                    handler.started = started
                }
                handler.performance.update(fps: fps, frameTime: frameTime, fifo: fifo)
                // Ryu integration: console home play time (counts only real, unpaused gameplay).
                ConsolePlayTime.shared.record(statisticsStarted: started)
            }
        }
    }

    func formatFPS() -> String {
        performance.formatFPS()
    }
}
