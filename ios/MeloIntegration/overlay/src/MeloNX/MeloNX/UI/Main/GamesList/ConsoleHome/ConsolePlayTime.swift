//
//  ConsolePlayTime.swift
//  MeloNX
//
//  Ryu integration: play-time tracking for the console home.
//
//  Fed from StatisticsHandler's push_statistics block, on main. The engine (WindowBase.cs) sends one
//  sample every 15 render-loop ticks of at least 1/60 s, so about four a second, and slower only
//  while a single loop iteration takes longer than a frame (15 x that iteration time).
//  Time only counts while the engine reports its first frame has run, the game is really running
//  (.started(game, .none)), it is not paused, and it is not a built-in applet (title ID "0").
//  Each sample adds the time since the previous one on the monotonic clock, capped at `maxStep`.
//  Pausing, resigning active and entering the background also restart the clock, so those gaps add
//  nothing; loading screens before the first frame and the JIT and entitlement gates send no
//  counted samples.
//
//  Stored in UserDefaults:
//    "consolePlayTime"            [gameKey: seconds]
//    "consolePlayTimeLastPlayed"  [gameKey: epoch seconds]   (last time counted play was saved)
//    "consolePlayTimeByUser"      [userId: [gameKey: seconds]]
//    "consoleLastPlayedByUser"    [userId: [gameKey: epoch seconds]]
//  gameKey is ConsoleRecents.key(for:). The user is Profiles.json's last_opened, read once while the
//  game loads (the user cannot be switched while a game runs).
//
//  Unsaved time is written every 30 s, when the app resigns active or enters the background, when
//  the game is paused and when it stops. Everything here runs on the main thread.
//

import Foundation
import UIKit
import Combine

@MainActor
final class ConsolePlayTime {
    static let shared = ConsolePlayTime()

    private static let totalsKey = "consolePlayTime"
    private static let lastPlayedKey = "consolePlayTimeLastPlayed"
    private static let byUserKey = "consolePlayTimeByUser"
    private static let lastPlayedByUserKey = "consoleLastPlayedByUser"
    /// ConsoleRecents' launch stamps (epoch seconds), written at every launch.
    private static let recentsKey = "consoleHomeLastPlayed"
    /// The longest gap one sample may add. Samples normally arrive every 0.25-0.5 s; a longer gap is
    /// a render stall (shader compilation and the like). Pauses and backgrounding restart the clock
    /// explicitly, so this only bounds what an unexpected gap can add.
    private static let maxStep: TimeInterval = 3
    /// Unsaved time is written once it reaches this.
    private static let flushThreshold: TimeInterval = 30

    /// The game being timed, and who it is attributed to.
    private var sessionKey: String?
    private var sessionUser: String?
    /// The opened user, read while the game loads so gameplay never waits on the file.
    private var launchUser: String?
    /// Monotonic time of the previous counted sample; nil until the clock starts.
    private var lastSample: TimeInterval?
    /// Time counted for the session but not yet written.
    private var pending: TimeInterval = 0

    private var observers: [NSObjectProtocol] = []
    private var cancellables = Set<AnyCancellable>()

    private init() {
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.interrupt() }
            })
        }
        let controller = RyujinxController.shared
        // Delivered on main after the new value is stored (@Published sends in willSet).
        controller.$isRunning
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.runningStateChanged() }
            }
            .store(in: &cancellables)
        // Manual pause and the scene's own pause: the render loop stops sending samples, so the
        // first sample after resuming must not bridge the pause.
        controller.$_isPaused
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.interrupt() }
            }
            .store(in: &cancellables)
    }

    // MARK: Recording

    /// One statistics sample from the engine. `statisticsStarted` is the sample's started flag.
    func record(statisticsStarted: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        let controller = RyujinxController.shared
        guard statisticsStarted,
              controller.isRunning.isRunning(),
              !controller.isPaused,
              case .started(let game, _) = controller.isRunning,
              game.titleId != "0" else {
            // The next counted sample starts the clock again instead of bridging this gap.
            lastSample = nil
            return
        }

        let key = ConsoleRecents.key(for: game)
        if key != sessionKey {
            flush()
            sessionKey = key
            sessionUser = launchUser ?? Self.openedUserID()
            lastSample = now
            return
        }

        guard let previous = lastSample else {
            lastSample = now
            return
        }
        lastSample = now
        let delta = now - previous
        guard delta > 0 else { return }
        pending += min(delta, Self.maxStep)
        if pending >= Self.flushThreshold { flush() }
    }

    /// Writes any unsaved time. Safe to call at any moment.
    func flush() {
        guard pending > 0, let key = sessionKey else {
            pending = 0
            return
        }
        let amount = pending
        pending = 0
        let now = Date().timeIntervalSince1970

        let defaults = UserDefaults.standard
        var totals = Self.numberMap(defaults.object(forKey: Self.totalsKey))
        totals[key, default: 0] += amount
        defaults.set(totals, forKey: Self.totalsKey)

        var lastPlayed = Self.numberMap(defaults.object(forKey: Self.lastPlayedKey))
        lastPlayed[key] = now
        defaults.set(lastPlayed, forKey: Self.lastPlayedKey)

        guard let user = sessionUser else { return }
        var byUser = Self.nestedNumberMap(defaults.object(forKey: Self.byUserKey))
        byUser[user, default: [:]][key, default: 0] += amount
        defaults.set(byUser, forKey: Self.byUserKey)

        var lastByUser = Self.nestedNumberMap(defaults.object(forKey: Self.lastPlayedByUserKey))
        lastByUser[user, default: [:]][key] = now
        defaults.set(lastByUser, forKey: Self.lastPlayedByUserKey)
    }

    /// A pause, resign or background: save, and do not let the gap count.
    private func interrupt() {
        flush()
        lastSample = nil
    }

    private func runningStateChanged() {
        if RyujinxController.shared.isRunning.isRunning() {
            // Before the first frame: a good moment for the small file read.
            if launchUser == nil { launchUser = Self.openedUserID() }
            return
        }
        flush()
        sessionKey = nil
        sessionUser = nil
        launchUser = nil
        lastSample = nil
    }

    /// Profiles.json's last_opened: the user the engine opens when a game starts.
    private static func openedUserID() -> String? {
        let url = URL.documentsDirectory.appendingPathComponent("system").appendingPathComponent("Profiles.json")
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let user = root["last_opened"] as? String, !user.isEmpty else { return nil }
        return user
    }

    /// Unsaved time of the running session, for readers that want an up-to-date figure.
    private func pendingSeconds(for key: String, user: String? = nil) -> TimeInterval {
        guard pending > 0, sessionKey == key else { return 0 }
        if let user, user != sessionUser { return 0 }
        return pending
    }

    // MARK: Stored values

    /// A stored [String: number] map. Entries that are not numbers are dropped one by one, so a
    /// single bad value never discards (and, on the next write, erases) the whole map.
    private static func numberMap(_ value: Any?) -> [String: Double] {
        guard let raw = value as? [String: Any] else { return [:] }
        var result: [String: Double] = [:]
        for (key, entry) in raw {
            if let number = entry as? NSNumber {
                let seconds = number.doubleValue
                if seconds.isFinite, seconds >= 0 { result[key] = seconds }
            }
        }
        return result
    }

    private static func nestedNumberMap(_ value: Any?) -> [String: [String: Double]] {
        guard let raw = value as? [String: Any] else { return [:] }
        var result: [String: [String: Double]] = [:]
        for (key, entry) in raw where entry is [String: Any] {
            result[key] = numberMap(entry)
        }
        return result
    }

    // MARK: Reading

    /// Total time played, across every user. 0 when never played.
    static func seconds(for game: GameInfo) -> TimeInterval {
        let key = ConsoleRecents.key(for: game)
        let totals = numberMap(UserDefaults.standard.object(forKey: totalsKey))
        return (totals[key] ?? 0) + shared.pendingSeconds(for: key)
    }

    /// When the game was last played: the last time counted play was saved, else its last launch
    /// (ConsoleRecents' stamp, for time tracked before that key existed), else nil.
    static func lastPlayed(for game: GameInfo) -> Date? {
        let key = ConsoleRecents.key(for: game)
        let defaults = UserDefaults.standard
        let played = numberMap(defaults.object(forKey: lastPlayedKey))[key]
        let launched = numberMap(defaults.object(forKey: recentsKey))[key]
        guard let stamp = played ?? launched, stamp > 0 else { return nil }
        return Date(timeIntervalSince1970: stamp)
    }

    /// A rounded-down play time for a value column, e.g. "Less than a minute", "1 minute",
    /// "1 hour 5 minutes", "12 hours".
    static func amountText(seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? max(seconds, 0) : 0
        let minutes = Int(total / 60)
        if minutes < 1 { return "Less than a minute" }
        if minutes < 60 { return count(minutes, "minute") }
        let hours = minutes / 60
        let rest = minutes % 60
        // Minutes stop mattering past ten hours.
        if hours >= 10 || rest == 0 { return count(hours, "hour") }
        return count(hours, "hour") + " " + count(rest, "minute")
    }

    private static func count(_ value: Int, _ unit: String) -> String {
        "\(value) \(unit)" + (value == 1 ? "" : "s")
    }

    /// "Last played today", "Last played yesterday", "Last played 3 days ago", or a short date.
    static func lastPlayedText(_ date: Date) -> String {
        switch daysAgo(date) {
        case 0: return "Last played today"
        case 1: return "Last played yesterday"
        case let days where days <= 6: return "Last played \(days) days ago"
        default: return "Last played " + shortDate(date)
        }
    }

    /// The same day without the lead-in, for a value column: "Today", "Yesterday", "3 days ago", or a short date.
    static func lastPlayedDay(_ date: Date) -> String {
        switch daysAgo(date) {
        case 0: return "Today"
        case 1: return "Yesterday"
        case let days where days <= 6: return "\(days) days ago"
        default: return shortDate(date)
        }
    }

    /// Whole calendar days since `date`; a future date (clock changes) counts as today.
    private static func daysAgo(_ date: Date) -> Int {
        let calendar = Calendar.current
        let then = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: Date())
        return max(calendar.dateComponents([.day], from: then, to: today).day ?? 0, 0)
    }

    private static func shortDate(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }

    /// One user's played games (only those with time), most recently played first.
    static func history(forUser userId: String) -> [(key: String, seconds: TimeInterval, lastPlayed: Date?)] {
        let defaults = UserDefaults.standard
        var totals = nestedNumberMap(defaults.object(forKey: byUserKey))[userId] ?? [:]
        let userLast = nestedNumberMap(defaults.object(forKey: lastPlayedByUserKey))[userId] ?? [:]
        let recents = numberMap(defaults.object(forKey: recentsKey))

        // Include the running session's unsaved time.
        if let key = shared.sessionKey {
            let extra = shared.pendingSeconds(for: key, user: userId)
            if extra > 0 { totals[key, default: 0] += extra }
        }

        let entries: [(key: String, seconds: TimeInterval, lastPlayed: Date?)] = totals.compactMap { key, value in
            guard value > 0 else { return nil }
            let stamp = userLast[key] ?? recents[key]
            return (key: key, seconds: value, lastPlayed: stamp.map { Date(timeIntervalSince1970: $0) })
        }
        return entries.sorted { lhs, rhs in
            let left = lhs.lastPlayed?.timeIntervalSince1970 ?? 0
            let right = rhs.lastPlayed?.timeIntervalSince1970 ?? 0
            if left != right { return left > right }
            if lhs.seconds != rhs.seconds { return lhs.seconds > rhs.seconds }
            return lhs.key < rhs.key
        }
    }
}
