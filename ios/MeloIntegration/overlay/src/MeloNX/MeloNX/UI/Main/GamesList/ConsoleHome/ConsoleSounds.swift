//
//  ConsoleSounds.swift
//  MeloNX
//
//  Original menu cues built from soft wooden taps and light chords, written
//  once to Caches as a tiny WAV and played through System Sound Services. That
//  path never touches the app's AVAudioSession (the emulator's), mixes with
//  other audio, and follows the ring/silent switch like the old keyboard tick.
//

import Foundation
import AudioToolbox

/// What happened, not which button was pressed: each user action plays one of these.
enum ConsoleSound: String, CaseIterable {
    /// Cursor destinations, from a small list tick to a larger game tile.
    case move, tab, adjust, tile, dock, avatar
    /// The main pages each have their own entry sound.
    case library, profiles, settings, controllers
    /// A choice was made or a page entered.
    case select
    /// Left a page or zone with B / Back.
    case back
    /// A pop-up panel or sheet appeared.
    case open
    /// A pop-up panel was dismissed without a choice.
    case close
    /// A switch turned on / off.
    case toggleOn, toggleOff
    /// The cursor hit an edge, or the press does nothing here.
    case bump
    /// An action was refused or failed.
    case error
    /// A game is starting.
    case launch
    /// A system notification slid in (controller connected, firmware installed...).
    case notify

    var isCursor: Bool {
        switch self {
        case .move, .tab, .adjust, .tile, .dock, .avatar: return true
        default: return false
        }
    }
}

enum ConsoleSounds {
    /// Settings > Interface > Menu Sounds (on by default).
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "consoleHomeSounds") as? Bool ?? true
    }

    /// The cursor-move sound; kept for the existing focus observers.
    static func tick(_ sound: ConsoleSound = .move, enabled: Bool) {
        guard enabled else { return }
        play(sound, force: true)
    }

    /// Plays a sound if menu sounds are on. Quick to call repeatedly: the WAVs are made once.
    static func play(_ sound: ConsoleSound, force: Bool = false) {
        guard force || isEnabled else { return }
        // One press, one sound. An action often also moves the cursor (a panel opens with its first row
        // focused), and that move's tick arrives a frame later; drop it. Two action sounds that close
        // together (select, then the panel it opens) also keep only the first. Cursor ticks never hide
        // an action sound.
        let now = CFAbsoluteTimeGetCurrent()
        let isCursor = sound.isCursor
        if isCursor, now - lastPlay < 0.05 { return }
        if !isCursor, now - lastAction < 0.05 { return }
        lastPlay = now
        if !isCursor { lastAction = now }
        if let id = soundID(sound) {
            AudioServicesPlaySystemSound(id)
        } else if isCursor {
            AudioServicesPlaySystemSound(1104)
        }
    }

    private static var lastPlay: CFAbsoluteTime = 0
    private static var lastAction: CFAbsoluteTime = 0
    private static var ids: [ConsoleSound: SystemSoundID] = [:]
    private static var failed: Set<ConsoleSound> = []

    private static func soundID(_ sound: ConsoleSound) -> SystemSoundID? {
        if let id = ids[sound] { return id }
        guard !failed.contains(sound) else { return nil }
        guard let url = ConsoleSoundSynth.file(for: sound) else {
            failed.insert(sound)
            return nil
        }
        var id: SystemSoundID = 0
        guard AudioServicesCreateSystemSoundID(url as CFURL, &id) == kAudioServicesNoError else {
            failed.insert(sound)
            return nil
        }
        ids[sound] = id
        return id
    }
}

/// Mix the attack, pitch movement and reply into one file per action.
private enum ConsoleSoundSynth {
    private static let rate = 44_100.0
    /// Bump when the recipes change, so old cached files are not reused.
    private static let version = 4

    struct Note {
        let start: Double            // seconds from the beginning
        let length: Double           // seconds
        let pitch: Double            // Hz
        let gain: Double
        let wood: Double             // 0 = clear note, 1 = muted wooden tap
    }

    static func file(for sound: ConsoleSound) -> URL? {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let folder = caches.appendingPathComponent("ConsoleSounds-v\(version)", isDirectory: true)
        let url = folder.appendingPathComponent("\(sound.rawValue).wav")
        if fm.fileExists(atPath: url.path) { return url }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try wav(render(recipe(sound))).write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    private static func recipe(_ sound: ConsoleSound) -> [Note] {
        // Quiet taps for scrolling. Paired actions answer on the same 42 ms beat.
        // Reserve longer, overlapping notes for pages, notifications and launch.
        switch sound {
        case .move:
            return [Note(start: 0, length: 0.065, pitch: 988, gain: 0.197, wood: 1)]
        case .tab:
            return [Note(start: 0, length: 0.069, pitch: 746, gain: 0.203, wood: 0.9),
                    Note(start: 0.016, length: 0.077, pitch: 1120, gain: 0.052, wood: 0.47)]
        case .adjust:
            return [Note(start: 0, length: 0.048, pitch: 1100, gain: 0.142, wood: 0.97)]
        case .tile:
            return [Note(start: 0, length: 0.084, pitch: 900, gain: 0.229, wood: 1),
                    Note(start: 0.011, length: 0.076, pitch: 1175, gain: 0.052, wood: 0.42)]
        case .dock:
            return [Note(start: 0, length: 0.072, pitch: 784, gain: 0.204, wood: 0.98),
                    Note(start: 0.006, length: 0.052, pitch: 1180, gain: 0.048, wood: 0.68)]
        case .avatar:
            return [Note(start: 0, length: 0.078, pitch: 988, gain: 0.187, wood: 0.74),
                    Note(start: 0.018, length: 0.084, pitch: 1175, gain: 0.074, wood: 0.2)]
        case .select:
            return [Note(start: 0, length: 0.075, pitch: 784, gain: 0.255, wood: 0.92),
                    Note(start: 0.042, length: 0.129, pitch: 1047, gain: 0.155, wood: 0.39),
                    Note(start: 0.045, length: 0.12, pitch: 1319, gain: 0.067, wood: 0.1)]
        case .back:
            return [Note(start: 0, length: 0.07, pitch: 910, gain: 0.199, wood: 0.85),
                    Note(start: 0.042, length: 0.11, pitch: 622, gain: 0.252, wood: 0.65)]
        case .toggleOn:
            return [Note(start: 0, length: 0.056, pitch: 720, gain: 0.236, wood: 1),
                    Note(start: 0.042, length: 0.083, pitch: 988, gain: 0.215, wood: 0.71)]
        case .toggleOff:
            return [Note(start: 0, length: 0.052, pitch: 825, gain: 0.199, wood: 1),
                    Note(start: 0.042, length: 0.084, pitch: 610, gain: 0.248, wood: 0.88)]
        case .open:
            return [Note(start: 0, length: 0.11, pitch: 587, gain: 0.242, wood: 0.82),
                    Note(start: 0.032, length: 0.136, pitch: 880, gain: 0.136, wood: 0.23),
                    Note(start: 0.061, length: 0.129, pitch: 1175, gain: 0.084, wood: 0.1)]
        case .close:
            return [Note(start: 0, length: 0.085, pitch: 825, gain: 0.193, wood: 0.69),
                    Note(start: 0.034, length: 0.118, pitch: 554, gain: 0.274, wood: 0.95)]
        case .library:
            return [Note(start: 0, length: 0.07, pitch: 666, gain: 0.229, wood: 1),
                    Note(start: 0.026, length: 0.073, pitch: 882, gain: 0.199, wood: 0.85),
                    Note(start: 0.052, length: 0.08, pitch: 989, gain: 0.165, wood: 0.62),
                    Note(start: 0.078, length: 0.126, pitch: 1320, gain: 0.093, wood: 0.2)]
        case .profiles:
            return [Note(start: 0, length: 0.096, pitch: 784, gain: 0.232, wood: 0.72),
                    Note(start: 0.058, length: 0.157, pitch: 1175, gain: 0.131, wood: 0.22),
                    Note(start: 0.06, length: 0.152, pitch: 988, gain: 0.093, wood: 0.15)]
        case .settings:
            return [Note(start: 0, length: 0.055, pitch: 717, gain: 0.231, wood: 1),
                    Note(start: 0.021, length: 0.058, pitch: 959, gain: 0.135, wood: 0.98),
                    Note(start: 0.063, length: 0.12, pitch: 880, gain: 0.158, wood: 0.51),
                    Note(start: 0.066, length: 0.122, pitch: 1319, gain: 0.065, wood: 0.12)]
        case .controllers:
            return [Note(start: 0, length: 0.072, pitch: 610, gain: 0.277, wood: 1),
                    Note(start: 0.059, length: 0.098, pitch: 840, gain: 0.232, wood: 0.92),
                    Note(start: 0.063, length: 0.095, pitch: 1250, gain: 0.051, wood: 0.26)]
        case .bump:
            return [Note(start: 0, length: 0.08, pitch: 424, gain: 0.316, wood: 1)]
        case .error:
            return [Note(start: 0, length: 0.105, pitch: 587, gain: 0.278, wood: 0.79),
                    Note(start: 0.089, length: 0.149, pitch: 440, gain: 0.297, wood: 0.73)]
        case .notify:
            return [Note(start: 0, length: 0.156, pitch: 880, gain: 0.146, wood: 0.38),
                    Note(start: 0.087, length: 0.25, pitch: 1175, gain: 0.125, wood: 0.1),
                    Note(start: 0.091, length: 0.208, pitch: 1480, gain: 0.071, wood: 0.1)]
        case .launch:
            return [Note(start: 0, length: 0.11, pitch: 587, gain: 0.277, wood: 0.9),
                    Note(start: 0.054, length: 0.125, pitch: 784, gain: 0.16, wood: 0.55),
                    Note(start: 0.111, length: 0.149, pitch: 988, gain: 0.135, wood: 0.32),
                    Note(start: 0.186, length: 0.293, pitch: 1175, gain: 0.125, wood: 0.12),
                    Note(start: 0.19, length: 0.257, pitch: 784, gain: 0.106, wood: 0.19),
                    Note(start: 0.212, length: 0.218, pitch: 1480, gain: 0.057, wood: 0.1)]
        }
    }

    private static func render(_ notes: [Note]) -> [Int16] {
        let total = (notes.map { $0.start + $0.length }.max() ?? 0) + 0.01
        var mix = [Double](repeating: 0, count: Int(total * rate))
        let soften = exp(-1.0 / (rate * 0.016))
        for note in notes {
            let first = Int(note.start * rate)
            let count = Int(note.length * rate)
            let wood = note.wood
            let attack = (0.006 - 0.0025 * wood) * rate
            let release = 0.008 * rate
            let decay = exp(-(4.2 + 1.3 * wood) / Double(count))
            let step = 2 * Double.pi * note.pitch / rate
            var seed = UInt32(first + count)
            var body = 1.0, ring = 1.0, phase = 0.0
            var fast = 0.0, slow = 0.0, felt = 0.0
            for i in 0..<count where first + i < mix.count {
                // Only a hint of movement at the strike, then a stable pitch.
                phase += step * (1 + 0.025 * ring * wood)
                let envelope = body * min(1, Double(i) / attack) * min(1, Double(count - i) / release)

                // Filter the contact noise twice to round off the sharp initial click.
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let noise = Double(seed) / Double(UInt32.max) * 2 - 1
                fast += 0.155 * (noise - fast)
                slow += 0.037 * (noise - slow)
                felt += 0.31 * (fast - slow - felt)

                // Damped resonances give the taps a body that fades before the musical tail.
                let tap = 0.39 * sin(phase * 0.67) + 0.18 * sin(phase * 1.65) + 0.07 * sin(phase * 2.33)
                let tone = sin(phase) + 0.08 * sin(phase * 2.008) * ring
                let sample = (1 - wood * 0.57) * tone + wood * (tap + 4.4 * felt) * ring
                mix[first + i] += sample * envelope * note.gain
                body *= decay
                ring *= soften
            }
        }
        // A few quiet early reflections give the click some depth. Always read
        // from the dry mix so these taps cannot feed back into one another.
        let dry = mix
        let reflections: [(Double, Double)] = [(0.017, 0.075), (0.029, 0.048), (0.046, 0.031)]
        let tail = reflections.map { Int($0.0 * rate) }.max() ?? 0
        mix.append(contentsOf: repeatElement(0.0, count: tail))
        for (time, level) in reflections {
            let delay = Int(time * rate)
            for i in dry.indices { mix[i + delay] += dry[i] * level }
        }
        let peak = mix.map { Swift.abs($0) }.max() ?? 0
        let scale = peak > 0.9 ? 0.9 / peak : 1
        return mix.map { Int16(max(-1, min(1, $0 * scale)) * 32_000) }
    }

    /// 16-bit mono PCM WAV.
    private static func wav(_ samples: [Int16]) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36) + bytes)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(rate)); append(UInt32(rate) * 2); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(bytes)
        for sample in samples { append(sample) }
        return data
    }
}
