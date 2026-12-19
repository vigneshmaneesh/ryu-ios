//
//  ConsoleSounds.swift
//  MeloNX
//
//  Ryu integration: original console-style menu sounds. Each one is a few
//  short sine "blips" synthesized here (no recorded or copied audio), written
//  once to Caches as a tiny WAV and played through System Sound Services. That
//  path never touches the app's AVAudioSession (the emulator's), mixes with
//  other audio, and follows the ring/silent switch like the old keyboard tick.
//

import Foundation
import AudioToolbox

/// What happened, not which button was pressed: each user action plays one of these.
enum ConsoleSound: String, CaseIterable {
    /// The cursor moved to another item.
    case move
    /// The settings category or another lateral section changed.
    case tab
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
    /// The start-up animation's jingle.
    case startup
}

enum ConsoleSounds {
    /// Settings > Home Menu Sounds (on by default).
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "consoleHomeSounds") as? Bool ?? true
    }

    /// The cursor-move sound; kept for the existing focus observers.
    static func tick(enabled: Bool) {
        guard enabled else { return }
        play(.move, force: true)
    }

    /// Plays a sound if menu sounds are on. Quick to call repeatedly: the WAVs are made once.
    static func play(_ sound: ConsoleSound, force: Bool = false) {
        guard force || isEnabled else { return }
        // One press, one sound. An action often also moves the cursor (a panel opens with its first row
        // focused), and that move's tick arrives a frame later; drop it. Two action sounds that close
        // together (select, then the panel it opens) also keep only the first. Cursor ticks never hide
        // an action sound.
        let now = CFAbsoluteTimeGetCurrent()
        let isCursor = sound == .move || sound == .tab
        if isCursor, now - lastPlay < 0.05 { return }
        if !isCursor, now - lastAction < 0.05 { return }
        lastPlay = now
        if !isCursor { lastAction = now }
        if let id = soundID(sound) {
            AudioServicesPlaySystemSound(id)
        } else if sound == .move || sound == .tab {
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

/// Builds the sounds from short sine notes with a fast attack and an exponential decay.
private enum ConsoleSoundSynth {
    private static let rate = 44_100.0
    /// Bump when the recipes change, so old cached files are not reused.
    private static let version = 1

    struct Note {
        var start: Double            // seconds from the beginning
        var length: Double           // seconds
        var from: Double             // Hz at the start
        var to: Double? = nil        // Hz at the end (a glide), or steady
        var gain: Double = 0.35
        var partials: [(Double, Double)] = [(1, 1)]   // (frequency multiple, level)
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
        let bell: [(Double, Double)] = [(1, 1), (2, 0.22), (3, 0.07)]
        switch sound {
        case .move:
            return [Note(start: 0, length: 0.035, from: 2100, to: 1850, gain: 0.26, partials: [(1, 1), (2, 0.12)])]
        case .tab:
            return [Note(start: 0, length: 0.045, from: 1480, to: 1360, gain: 0.30, partials: [(1, 1), (2, 0.15)])]
        case .select:
            return [Note(start: 0, length: 0.07, from: 1040, to: 1240, gain: 0.40, partials: [(1, 1), (2, 0.28), (3, 0.08)]),
                    Note(start: 0.024, length: 0.07, from: 1560, gain: 0.20, partials: bell)]
        case .back:
            return [Note(start: 0, length: 0.085, from: 920, to: 600, gain: 0.38, partials: [(1, 1), (2, 0.18)])]
        case .open:
            return [Note(start: 0, length: 0.06, from: 784, gain: 0.30, partials: bell),
                    Note(start: 0.045, length: 0.13, from: 1175, gain: 0.32, partials: bell)]
        case .close:
            return [Note(start: 0, length: 0.05, from: 1175, gain: 0.28, partials: bell),
                    Note(start: 0.04, length: 0.11, from: 784, gain: 0.30, partials: bell)]
        case .toggleOn:
            return [Note(start: 0, length: 0.04, from: 1319, gain: 0.28, partials: bell),
                    Note(start: 0.032, length: 0.08, from: 1976, gain: 0.26, partials: bell)]
        case .toggleOff:
            return [Note(start: 0, length: 0.04, from: 1568, gain: 0.28, partials: bell),
                    Note(start: 0.032, length: 0.08, from: 1047, gain: 0.28, partials: bell)]
        case .bump:
            return [Note(start: 0, length: 0.07, from: 230, to: 165, gain: 0.55, partials: [(1, 1), (2, 0.35), (3, 0.12)])]
        case .error:
            let buzz: [(Double, Double)] = [(1, 1), (3, 0.28), (5, 0.1)]
            return [Note(start: 0, length: 0.07, from: 349, gain: 0.34, partials: buzz),
                    Note(start: 0.095, length: 0.09, from: 330, gain: 0.34, partials: buzz)]
        case .notify:
            return [Note(start: 0, length: 0.09, from: 1319, gain: 0.26, partials: bell),
                    Note(start: 0.075, length: 0.22, from: 1760, gain: 0.24, partials: bell)]
        case .startup:
            return [Note(start: 0, length: 0.16, from: 784, gain: 0.22, partials: bell),
                    Note(start: 0.11, length: 0.16, from: 1047, gain: 0.22, partials: bell),
                    Note(start: 0.22, length: 0.16, from: 1319, gain: 0.22, partials: bell),
                    Note(start: 0.33, length: 0.14, from: 1175, gain: 0.20, partials: bell),
                    Note(start: 0.44, length: 0.70, from: 1568, gain: 0.24, partials: bell),
                    Note(start: 0.44, length: 0.70, from: 784, gain: 0.12, partials: bell)]
        case .launch:
            return [Note(start: 0, length: 0.12, from: 1047, gain: 0.26, partials: bell),
                    Note(start: 0.07, length: 0.12, from: 1319, gain: 0.26, partials: bell),
                    Note(start: 0.14, length: 0.12, from: 1568, gain: 0.26, partials: bell),
                    Note(start: 0.21, length: 0.38, from: 2093, gain: 0.24, partials: bell)]
        }
    }

    private static func render(_ notes: [Note]) -> [Int16] {
        let total = (notes.map { $0.start + $0.length }.max() ?? 0) + 0.01
        var mix = [Double](repeating: 0, count: Int(total * rate))
        for note in notes {
            let first = Int(note.start * rate)
            let count = Int(note.length * rate)
            let attack = 0.003 * rate, release = 0.004 * rate
            let tau = Double(count) / 4.5
            var phase = 0.0
            for i in 0..<count where first + i < mix.count {
                let progress = Double(i) / Double(count)
                let freq = note.from + ((note.to ?? note.from) - note.from) * progress
                phase += 2 * .pi * freq / rate
                var envelope = exp(-Double(i) / tau)
                if Double(i) < attack { envelope *= Double(i) / attack }
                let remaining = Double(count - i)
                if remaining < release { envelope *= remaining / release }
                var sample = 0.0
                for (multiple, level) in note.partials { sample += level * sin(phase * multiple) }
                mix[first + i] += sample * envelope * note.gain
            }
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
