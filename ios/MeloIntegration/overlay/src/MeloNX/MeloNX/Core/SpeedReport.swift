import Foundation

/// What slowed a game down in its last session. Written by the engine; see SpeedReport.cs.
nonisolated struct SpeedReport: Codable, Equatable {
    nonisolated struct Causes: Codable, Equatable {
        var shaders, graphics, code, memory, processor: Double

        var total: Double { shaders + graphics + code + memory + processor }

        /// The cause behind most of it, or nil when no single one stands out.
        var main: String? {
            let named = [(shaders, "preparing effects"), (graphics, "the graphics chip"), (code, "loading game code"),
                         (memory, "memory clean-up"), (processor, "the processor")]
            guard let top = named.max(by: { $0.0 < $1.0 }), top.0 > 0, top.0 >= total / 2 else { return nil }
            return top.1
        }
    }

    static let key = "speedReport"
    static let title = "Speed Report"
    static let detail = "Notes what slows each game down and shows it in Game Info on Console Home. Applies the next time a game starts."

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    var date, playedSeconds, averageFps, targetFps, startFps, endFps: Double
    var hitches, lostMs: Causes
    var hottest: Int
    var hotSeconds: Double

    static func load(documents: String, titleId: String) -> SpeedReport? {
        let path = "\(documents)/games/\(titleId.lowercased())/speed-report.json"
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return try? JSONDecoder().decode(SpeedReport.self, from: data)
    }

    var speedText: String { "\(Int(averageFps.rounded())) of \(Int(targetFps)) FPS" }

    var stuttersText: String {
        let count = Int(hitches.total)
        guard count > 0 else { return "None" }
        return "\(count)" + (hitches.main.map { ", mostly \($0)" } ?? "")
    }

    var slowdownsText: String {
        let percent = lostMs.total / max(playedSeconds * 10, 1)
        guard percent >= 1 else { return "Almost none" }
        return "\(Int(percent.rounded()))% of the time" + (lostMs.main.map { ", mostly \($0)" } ?? "")
    }

    var heatText: String {
        switch hottest {
        case ...0: return "Stayed cool"
        case 1: return "Got warm"
        default:
            let minutes = Int((hotSeconds / 60).rounded())
            return minutes > 0 ? "Hot for \(minutes) min" : "Got hot"
        }
    }
}
