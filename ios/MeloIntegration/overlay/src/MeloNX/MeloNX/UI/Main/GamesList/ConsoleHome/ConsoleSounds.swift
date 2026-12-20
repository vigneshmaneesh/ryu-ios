//
//  ConsoleSounds.swift
//  MeloNX
//
//  Original menu pings, cached as small WAVs at the selected volume
//  and played through System Sound Services. That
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
    static let volumeKey = "consoleMenuVolume"
    /// Match the previous launch ping at 80%, with some room to turn it up.
    static let defaultVolume = 80
    static let volumeStep = 5

    static func boundedVolume(_ value: Int) -> Int {
        let clamped = min(100, max(0, value))
        return ((clamped + volumeStep / 2) / volumeStep) * volumeStep
    }

    /// Settings > Interface > Menu Sounds (on by default).
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "consoleHomeSounds") as? Bool ?? true
    }

    /// The cursor-move sound; kept for the existing focus observers.
    static func tick(_ sound: ConsoleSound = .move, enabled: Bool) {
        guard enabled else { return }
        play(sound, force: true)
    }

    /// Volume is applied to menu samples only, leaving the game's audio session alone.
    static func play(_ sound: ConsoleSound, force: Bool = false) {
        guard force || isEnabled else { return }
        let volume = boundedVolume(UserDefaults.standard.object(forKey: volumeKey) as? Int ?? defaultVolume)
        guard volume > 0 else { return }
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
        if let id = soundID(sound, volume: volume) {
            AudioServicesPlaySystemSound(id)
        }
    }

    private static var lastPlay: CFAbsoluteTime = 0
    private static var lastAction: CFAbsoluteTime = 0
    private static var ids: [ConsoleSound: (volume: Int, id: SystemSoundID)] = [:]
    private static var failed: [ConsoleSound: Int] = [:]

    private static func soundID(_ sound: ConsoleSound, volume: Int) -> SystemSoundID? {
        if let cached = ids[sound], cached.volume == volume { return cached.id }
        guard failed[sound] != volume else { return nil }
        guard let url = ConsoleSoundSynth.file(for: sound, volume: volume) else {
            failed[sound] = volume
            return nil
        }
        var id: SystemSoundID = 0
        guard AudioServicesCreateSystemSoundID(url as CFURL, &id) == kAudioServicesNoError else {
            failed[sound] = volume
            return nil
        }
        failed[sound] = nil
        // Keep at most one live sound ID per cue, even after a long slider drag.
        if let old = ids.updateValue((volume, id), forKey: sound) {
            AudioServicesDisposeSystemSoundID(old.id)
        }
        return id
    }
}

/// Mix the attack, pitch movement and reply into one file per action.
private enum ConsoleSoundSynth {
    private static let rate = 44_100.0
    /// Bump when the recipes change, so old cached files are not reused.
    private static let version = 5

    struct Note {
        let start: Double            // seconds from the beginning
        let length: Double           // seconds
        let pitch: Double            // Hz
        let gain: Double
        let wood: Double             // 0 = clear note, 1 = muted wooden tap
    }

    static func file(for sound: ConsoleSound, volume: Int) -> URL? {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let folder = caches.appendingPathComponent("ConsoleSounds-v\(version)", isDirectory: true)
        let url = folder.appendingPathComponent("\(sound.rawValue)-\(volume).wav")
        if fm.fileExists(atPath: url.path) { return url }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let notes = recipe(sound).flatMap { $0.notes }
            try wav(render(notes, volume: volume)).write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    /// Keep the three voices of the launch ending together as one instrument.
    /// Shorter pings bring the two supporting notes in earlier, too.
    private struct Ping {
        let start: Double
        let pitch: Double
        let length: Double
        let gain: Double

        var notes: [Note] {
            let tune = pitch / 1175
            let duration = length / 0.293
            return [
                Note(start: start, length: length, pitch: pitch, gain: 0.125 * gain, wood: 0.12),
                Note(start: start + 0.004 * duration, length: 0.257 * duration,
                     pitch: 784 * tune, gain: 0.106 * gain, wood: 0.19),
                Note(start: start + 0.026 * duration, length: 0.218 * duration,
                     pitch: 1480 * tune, gain: 0.057 * gain, wood: 0.1)
            ]
        }
    }

    private static func recipe(_ sound: ConsoleSound) -> [Ping] {
        // Cursor pings finish within the 160 ms repeat interval, including reflections.
        switch sound {
        case .move:
            return [Ping(start: 0, pitch: 1175, length: 0.092, gain: 0.54)]
        case .tab:
            return [Ping(start: 0, pitch: 1109, length: 0.101, gain: 0.63)]
        case .adjust:
            return [Ping(start: 0, pitch: 1175, length: 0.097, gain: 0.62)]
        case .tile:
            return [Ping(start: 0, pitch: 1175, length: 0.103, gain: 0.67)]
        case .dock:
            return [Ping(start: 0, pitch: 1047, length: 0.099, gain: 0.6)]
        case .avatar:
            return [Ping(start: 0, pitch: 1319, length: 0.103, gain: 0.63)]
        case .select:
            return [Ping(start: 0, pitch: 988, length: 0.102, gain: 0.59),
                    Ping(start: 0.055, pitch: 1175, length: 0.175, gain: 0.88)]
        case .back:
            return [Ping(start: 0, pitch: 1175, length: 0.1, gain: 0.58),
                    Ping(start: 0.055, pitch: 988, length: 0.155, gain: 0.77)]
        case .toggleOn:
            return [Ping(start: 0, pitch: 1047, length: 0.08, gain: 0.46),
                    Ping(start: 0.055, pitch: 1319, length: 0.119, gain: 0.68)]
        case .toggleOff:
            return [Ping(start: 0, pitch: 1175, length: 0.08, gain: 0.49),
                    Ping(start: 0.055, pitch: 880, length: 0.124, gain: 0.71)]
        case .open:
            return [Ping(start: 0, pitch: 880, length: 0.121, gain: 0.57),
                    Ping(start: 0.073, pitch: 1175, length: 0.215, gain: 0.83)]
        case .close:
            return [Ping(start: 0, pitch: 1175, length: 0.114, gain: 0.52),
                    Ping(start: 0.073, pitch: 880, length: 0.165, gain: 0.74)]
        case .library:
            return [Ping(start: 0, pitch: 880, length: 0.105, gain: 0.46),
                    Ping(start: 0.052, pitch: 988, length: 0.111, gain: 0.54),
                    Ping(start: 0.104, pitch: 1175, length: 0.2, gain: 0.84)]
        case .profiles:
            return [Ping(start: 0, pitch: 988, length: 0.139, gain: 0.62),
                    Ping(start: 0.08, pitch: 1319, length: 0.205, gain: 0.81)]
        case .settings:
            return [Ping(start: 0, pitch: 1047, length: 0.123, gain: 0.59),
                    Ping(start: 0.07, pitch: 1175, length: 0.181, gain: 0.82)]
        case .controllers:
            return [Ping(start: 0, pitch: 880, length: 0.112, gain: 0.6),
                    Ping(start: 0.064, pitch: 1047, length: 0.176, gain: 0.79)]
        case .bump:
            return [Ping(start: 0, pitch: 880, length: 0.096, gain: 0.56)]
        case .error:
            return [Ping(start: 0, pitch: 988, length: 0.142, gain: 0.69),
                    Ping(start: 0.118, pitch: 784, length: 0.192, gain: 0.76)]
        case .notify:
            return [Ping(start: 0, pitch: 1175, length: 0.293, gain: 1)]
        case .launch:
            return [Ping(start: 0, pitch: 784, length: 0.102, gain: 0.5),
                    Ping(start: 0.054, pitch: 988, length: 0.115, gain: 0.58),
                    Ping(start: 0.111, pitch: 1047, length: 0.133, gain: 0.6),
                    Ping(start: 0.186, pitch: 1175, length: 0.293, gain: 1)]
        }
    }

    private static func render(_ notes: [Note], volume: Int) -> [Int16] {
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
        let gain = Double(volume) / Double(ConsoleSounds.defaultVolume)
        let scale = peak * gain > 0.9 ? 0.9 / peak : gain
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
