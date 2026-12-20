//
//  ConsoleSounds.swift
//  MeloNX
//
//  Original menu cues built from filtered clicks and tuned resonances, written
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
    private static let version = 3

    struct Note {
        var start: Double            // seconds from the beginning
        var length: Double           // seconds
        var from: Double             // Hz at the start
        var to: Double               // pitch settles here early in the note
        var gain: Double
        var strike: Double = 0.16    // strength of the short ringing partials
        var click: Double = 0        // filtered contact noise
        var glide: Double = 0.004    // pitch settling time, seconds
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
        // The home rows step up in pitch from dock to avatar. Even the longest
        // cursor sound clears before the next 160 ms controller repeat.
        switch sound {
        case .move:
            return [Note(start: 0, length: 0.034, from: 1300, to: 988, gain: 0.19, strike: 0.30, click: 1.1),
                    Note(start: 0.002, length: 0.032, from: 758, to: 784, gain: 0.09)]
        case .tab:
            return [Note(start: 0, length: 0.044, from: 990, to: 784, gain: 0.22, strike: 0.28, click: 0.9),
                    Note(start: 0.017, length: 0.060, from: 1070, to: 1175, gain: 0.132)]
        case .adjust:
            return [Note(start: 0, length: 0.024, from: 1390, to: 1109, gain: 0.17, strike: 0.26, click: 1.3)]
        case .tile:
            return [Note(start: 0, length: 0.044, from: 1270, to: 932, gain: 0.23, strike: 0.32, click: 1.2),
                    Note(start: 0.001, length: 0.037, from: 714, to: 587, gain: 0.13),
                    Note(start: 0.009, length: 0.054, from: 1550, to: 1319, gain: 0.078)]
        case .dock:
            return [Note(start: 0, length: 0.038, from: 910, to: 740, gain: 0.23, strike: 0.42, click: 1.4),
                    Note(start: 0.003, length: 0.047, from: 580, to: 440, gain: 0.127)]
        case .avatar:
            return [Note(start: 0, length: 0.046, from: 880, to: 1175, gain: 0.19, click: 0.7, glide: 0.008),
                    Note(start: 0.009, length: 0.049, from: 740, to: 784, gain: 0.13)]
        // Confirm, back and toggles all land on the same 42 ms beat.
        case .select:
            return [Note(start: 0, length: 0.063, from: 980, to: 784, gain: 0.24, strike: 0.32, click: 1.2),
                    Note(start: 0.042, length: 0.103, from: 1047, to: 1175, gain: 0.21, glide: 0.007),
                    Note(start: 0.042, length: 0.089, from: 588, to: 587, gain: 0.11)]
        case .back:
            return [Note(start: 0, length: 0.052, from: 1175, to: 880, gain: 0.17, click: 0.85),
                    Note(start: 0.042, length: 0.089, from: 870, to: 554, gain: 0.26, strike: 0.27, click: 0.6, glide: 0.009)]
        case .toggleOn:
            return [Note(start: 0, length: 0.033, from: 915, to: 659, gain: 0.22, strike: 0.43, click: 1.7),
                    Note(start: 0.042, length: 0.066, from: 888, to: 1109, gain: 0.24, strike: 0.22, click: 0.75)]
        case .toggleOff:
            return [Note(start: 0, length: 0.033, from: 1200, to: 988, gain: 0.18, strike: 0.38, click: 1.6),
                    Note(start: 0.042, length: 0.060, from: 790, to: 587, gain: 0.27, strike: 0.30, click: 1.1)]
        // Panels swell and settle. Main pages answer a short tap with a
        // different gesture: a fan of cards, a greeting, gears or two buttons.
        case .open:
            return [Note(start: 0, length: 0.102, from: 520, to: 784, gain: 0.23, click: 0.8, glide: 0.016),
                    Note(start: 0.042, length: 0.129, from: 850, to: 988, gain: 0.19, glide: 0.010),
                    Note(start: 0.050, length: 0.101, from: 1430, to: 1480, gain: 0.07, strike: 0.04)]
        case .close:
            return [Note(start: 0, length: 0.070, from: 988, to: 784, gain: 0.17, click: 0.6, glide: 0.011),
                    Note(start: 0.042, length: 0.093, from: 680, to: 494, gain: 0.26, strike: 0.35, click: 0.9, glide: 0.009)]
        case .library:
            return [Note(start: 0, length: 0.044, from: 994, to: 784, gain: 0.21, click: 1.4),
                    Note(start: 0.027, length: 0.048, from: 1190, to: 988, gain: 0.18, click: 1.1),
                    Note(start: 0.054, length: 0.055, from: 1400, to: 1175, gain: 0.17, click: 0.8),
                    Note(start: 0.081, length: 0.122, from: 1480, to: 1319, gain: 0.15)]
        case .profiles:
            return [Note(start: 0, length: 0.079, from: 680, to: 880, gain: 0.23, click: 0.8, glide: 0.009),
                    Note(start: 0.062, length: 0.127, from: 980, to: 1319, gain: 0.16, glide: 0.012),
                    Note(start: 0.062, length: 0.150, from: 726, to: 784, gain: 0.14)]
        case .settings:
            return [Note(start: 0, length: 0.034, from: 1050, to: 740, gain: 0.22, strike: 0.45, click: 1.5),
                    Note(start: 0.021, length: 0.035, from: 1230, to: 988, gain: 0.15, click: 1.5),
                    Note(start: 0.063, length: 0.106, from: 1250, to: 1175, gain: 0.17, strike: 0.30, click: 0.9),
                    Note(start: 0.063, length: 0.094, from: 755, to: 784, gain: 0.14)]
        case .controllers:
            return [Note(start: 0, length: 0.060, from: 880, to: 587, gain: 0.27, strike: 0.43, click: 1.7),
                    Note(start: 0.063, length: 0.082, from: 1200, to: 880, gain: 0.24, strike: 0.37, click: 1.5),
                    Note(start: 0.069, length: 0.064, from: 710, to: 659, gain: 0.11)]
        case .bump:
            return [Note(start: 0, length: 0.058, from: 530, to: 330, gain: 0.30, strike: 0.55, click: 1.1),
                    Note(start: 0.009, length: 0.036, from: 685, to: 494, gain: 0.10)]
        case .error:
            return [Note(start: 0, length: 0.085, from: 622, to: 554, gain: 0.25, strike: 0.55, click: 0.8),
                    Note(start: 0.084, length: 0.125, from: 520, to: 392, gain: 0.27, strike: 0.55, click: 0.7, glide: 0.015)]
        case .notify:
            return [Note(start: 0, length: 0.126, from: 963, to: 988, gain: 0.18, strike: 0.28, click: 0.3),
                    Note(start: 0.084, length: 0.235, from: 1294, to: 1319, gain: 0.15, strike: 0.10),
                    Note(start: 0.084, length: 0.212, from: 784, to: 784, gain: 0.12)]
        case .launch:
            return [Note(start: 0, length: 0.084, from: 875, to: 587, gain: 0.27, strike: 0.35, click: 1.2),
                    Note(start: 0.042, length: 0.098, from: 730, to: 784, gain: 0.22),
                    Note(start: 0.084, length: 0.116, from: 935, to: 988, gain: 0.19),
                    Note(start: 0.168, length: 0.279, from: 1125, to: 1175, gain: 0.18, strike: 0.09),
                    Note(start: 0.168, length: 0.251, from: 580, to: 587, gain: 0.15),
                    Note(start: 0.182, length: 0.210, from: 1470, to: 1480, gain: 0.07)]
        }
    }

    private static func render(_ notes: [Note]) -> [Int16] {
        let total = (notes.map { $0.start + $0.length }.max() ?? 0) + 0.01
        var mix = [Double](repeating: 0, count: Int(total * rate))
        for note in notes {
            let first = Int(note.start * rate)
            let count = Int(note.length * rate)
            let contact = note.click > 0
            let attack = (contact ? 0.0007 : 0.002) * rate
            let gain = note.gain * (contact ? 0.90 : 1.0)
            let strike = note.strike * (contact ? 0.83 : 1.0)
            let release = 0.006 * rate
            let tau = Double(count) / 4.5
            let decay = exp(-1.0 / tau)
            let settle = exp(-1.0 / (rate * note.glide * (contact ? 0.75 : 1.0)))
            let damping = exp(-1.0 / (rate * 0.008))
            var body = 1.0, bend = 1.0, ring = 1.0, phase = 0.0
            var seed = UInt32(first + count)
            var fast = 0.0, slow = 0.0
            for i in 0..<count where first + i < mix.count {
                let freq = note.to + (note.from - note.to) * bend
                phase += 2 * .pi * freq / rate
                var envelope = body
                if Double(i) < attack { envelope *= Double(i) / attack }
                let remaining = Double(count - i)
                if remaining < release { envelope *= remaining / release }
                // Short, slightly inharmonic resonances over a clean, pitched tail.
                let tone = sin(phase) + 0.10 * sin(phase * 2)
                let tap = sin(phase * 2.41) + 0.45 * sin(phase * 3.86)
                var sample = tone + strike * ring * tap
                if contact && ring > 0.05 {
                    // Difference of two low-pass filters gives a small plastic click.
                    // Fixed seed so a regenerated cache sounds identical.
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    let noise = Double(seed) / Double(UInt32.max) * 2 - 1
                    fast += 0.52 * (noise - fast)
                    slow += 0.12 * (noise - slow)
                    sample += 1.55 * note.click * ring * ring * (fast - slow)
                }
                mix[first + i] += sample * envelope * gain
                bend *= settle
                ring *= damping
                body *= decay
            }
        }
        // A few quiet early reflections give the click some depth. Always read
        // from the dry mix so these taps cannot feed back into one another.
        let dry = mix
        let reflections: [(Double, Double)] = [(0.013, 0.13), (0.021, 0.09), (0.034, 0.065), (0.049, 0.045)]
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
