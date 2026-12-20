//
//  ConsoleSounds.swift
//  MeloNX
//
//  Original menu cues built from a soft mallet attack and a rounded tone, written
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
}

enum ConsoleSounds {
    /// Settings > Interface > Menu Sounds (on by default).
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
    private static let version = 2

    struct Note {
        var start: Double            // seconds from the beginning
        var length: Double           // seconds
        var from: Double             // Hz at the start
        var to: Double               // pitch settles here early in the note
        var gain: Double
        var strike: Double = 0.16    // short, woody overtone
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
        // D major pentatonic. Keep the repeated taps short and dry. Confirm and
        // back share a pair of notes, with the direction and weight reversed.
        switch sound {
        case .move:
            return [Note(start: 0, length: 0.047, from: 740, to: 554, gain: 0.22, strike: 0.18),
                    Note(start: 0, length: 0.032, from: 392, to: 294, gain: 0.10)]
        case .tab:
            return [Note(start: 0, length: 0.066, from: 554, to: 440, gain: 0.27),
                    Note(start: 0.010, length: 0.044, from: 622, to: 659, gain: 0.10)]
        case .select:
            return [Note(start: 0, length: 0.079, from: 370, to: 440, gain: 0.32),
                    Note(start: 0.028, length: 0.114, from: 622, to: 659, gain: 0.24)]
        case .back:
            return [Note(start: 0, length: 0.055, from: 659, to: 622, gain: 0.19),
                    Note(start: 0.022, length: 0.103, from: 494, to: 440, gain: 0.31)]
        case .open:
            return [Note(start: 0, length: 0.110, from: 262, to: 294, gain: 0.30),
                    Note(start: 0.032, length: 0.115, from: 415, to: 440, gain: 0.23),
                    Note(start: 0.068, length: 0.156, from: 554, to: 587, gain: 0.17, strike: 0.08)]
        case .close:
            return [Note(start: 0, length: 0.082, from: 587, to: 554, gain: 0.21),
                    Note(start: 0.030, length: 0.120, from: 330, to: 294, gain: 0.34)]
        case .toggleOn:
            return [Note(start: 0, length: 0.045, from: 415, to: 370, gain: 0.22, strike: 0.25),
                    Note(start: 0.025, length: 0.076, from: 494, to: 587, gain: 0.26)]
        case .toggleOff:
            return [Note(start: 0, length: 0.042, from: 587, to: 494, gain: 0.19, strike: 0.25),
                    Note(start: 0.025, length: 0.069, from: 415, to: 370, gain: 0.28)]
        case .bump:
            return [Note(start: 0, length: 0.080, from: 220, to: 147, gain: 0.45, strike: 0.35)]
        case .error:
            return [Note(start: 0, length: 0.093, from: 330, to: 277, gain: 0.31, strike: 0.27),
                    Note(start: 0.084, length: 0.128, from: 277, to: 220, gain: 0.36, strike: 0.25)]
        case .notify:
            return [Note(start: 0, length: 0.162, from: 482, to: 494, gain: 0.22),
                    Note(start: 0.065, length: 0.229, from: 720, to: 740, gain: 0.18, strike: 0.07),
                    Note(start: 0.065, length: 0.205, from: 370, to: 370, gain: 0.11)]
        case .launch:
            return [Note(start: 0, length: 0.153, from: 277, to: 294, gain: 0.32),
                    Note(start: 0.050, length: 0.151, from: 440, to: 440, gain: 0.24),
                    Note(start: 0.101, length: 0.152, from: 494, to: 494, gain: 0.20),
                    Note(start: 0.164, length: 0.348, from: 587, to: 587, gain: 0.22, strike: 0.07),
                    Note(start: 0.164, length: 0.318, from: 294, to: 294, gain: 0.14)]
        }
    }

    private static func render(_ notes: [Note]) -> [Int16] {
        let total = (notes.map { $0.start + $0.length }.max() ?? 0) + 0.01
        var mix = [Double](repeating: 0, count: Int(total * rate))
        for note in notes {
            let first = Int(note.start * rate)
            let count = Int(note.length * rate)
            let attack = 0.002 * rate, release = 0.006 * rate
            let tau = Double(count) / 4.5
            let decay = exp(-1.0 / tau)
            let settle = exp(-1.0 / (rate * 0.006))
            var body = 1.0, transient = 1.0, phase = 0.0
            for i in 0..<count where first + i < mix.count {
                let freq = note.to + (note.from - note.to) * transient
                phase += 2 * .pi * freq / rate
                var envelope = body
                if Double(i) < attack { envelope *= Double(i) / attack }
                let remaining = Double(count - i)
                if remaining < release { envelope *= remaining / release }
                // The inharmonic part fades within a few milliseconds, leaving
                // a soft fundamental with a little octave for phone speakers.
                let tone = sin(phase) + 0.11 * sin(phase * 2)
                let tap = note.strike * transient * sin(phase * 2.73)
                mix[first + i] += (tone + tap) * envelope * note.gain
                transient *= settle
                body *= decay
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
