import Foundation

/// The settings a game can have of its own. A game follows the normal settings for everything else, and
/// also for these until one is changed for that game.
///
/// The saved file still holds a whole Options, as in earlier builds, plus the names of the changed ones.
/// A file from an earlier build has no names: whatever differs from the normal settings then counts as changed.
enum GameOptions {
    struct Field {
        let name: String
        let isSame: (Options, Options) -> Bool
        let copy: (_ from: Options, _ to: inout Options) -> Void
    }

    static let fields: [Field] = [
        field("resScale", \.resScale),
        field("upscalePreset", \.upscalePreset),
        field("scalingFilter", \.scalingFilter),
        field("scalingFilterLevel", \.scalingFilterLevel),
        field("metalFxUpscaleFactor", \.metalFxUpscaleFactor),
        field("antiAliasing", \.antiAliasing),
        field("maxAnisotropy", \.maxAnisotropy),
        field("aspectRatio", \.aspectRatio),
        field("disableDockedMode", \.disableDockedMode),
        // The two always change together; see the VSync Mode row.
        Field(name: "vSyncMode",
              isSame: { $0.vSyncMode == $1.vSyncMode && $0.disableVSync == $1.disableVSync },
              copy: { from, to in
                  to.vSyncMode = from.vSyncMode
                  to.disableVSync = from.disableVSync
              }),
        field("limitSwitchVSyncTo60", \.limitSwitchVSyncTo60),
        field("customVSyncInterval", \.customVSyncInterval),
        field("enableAsyncShaderCompilation", \.enableAsyncShaderCompilation),
        field("disableMacroHLE", \.disableMacroHLE),
        field("memoryManagerMode", \.memoryManagerMode),
        field("enableHostMemoryBudgetTracking", \.enableHostMemoryBudgetTracking),
        field("enableTextureRecompression", \.enableTextureRecompression),
        field("ignoreMissingServices", \.ignoreMissingServices),
        field("expandRAM", \.expandRAM),
        field("systemLanguage", \.systemLanguage),
        field("systemRegion", \.systemRegion),
        field("enableInternetAccess", \.enableInternetAccess),
        field("ldnMitm", \.ldnMitm),
    ]

    private static func field<Value: Equatable>(_ name: String, _ path: WritableKeyPath<Options, Value>) -> Field {
        Field(name: name,
              isSame: { $0[keyPath: path] == $1[keyPath: path] },
              copy: { from, to in to[keyPath: path] = from[keyPath: path] })
    }

    /// Slider steps do not add up exactly: 2.0 one step up and down again is 1.9999999.
    private static func field(_ name: String, _ path: WritableKeyPath<Options, Float>) -> Field {
        Field(name: name,
              isSame: { abs($0[keyPath: path] - $1[keyPath: path]) < 0.001 },
              copy: { from, to in to[keyPath: path] = from[keyPath: path] })
    }

    /// The names of the settings this game has of its own: the stored ones, which stay when the normal
    /// setting happens to have the same value, and any others that differ.
    static func names(in game: Options, normal: Options) -> [String] {
        let stored = Set(game.gameOverrides ?? [])
        return fields.filter { stored.contains($0.name) || !$0.isSame(game, normal) }.map(\.name)
    }

    /// The normal settings with this game's own on top.
    static func effective(saved: Options, normal: Options) -> Options {
        var result = normal
        for field in fields where saved.gameOverrides?.contains(field.name) ?? true {
            field.copy(saved, &result)
        }
        result.gameOverrides = saved.gameOverrides
        result.gameOverrides = names(in: result, normal: normal)
        return result
    }

    /// `new` after the player changed something on the game's page. Setting an option back to the
    /// normal value makes the game follow the normal setting again.
    static func edited(from old: Options, to new: Options, normal: Options) -> Options {
        var result = new
        var stored = Set(new.gameOverrides ?? [])
        for field in fields where !field.isSame(old, new) {
            if field.isSame(new, normal) {
                stored.remove(field.name)
                field.copy(normal, &result)
            } else {
                stored.insert(field.name)
            }
        }
        result.gameOverrides = fields.map(\.name).filter(stored.contains)
        return result
    }

    static func reset(_ name: String, in game: inout Options, to normal: Options) {
        fields.first { $0.name == name }?.copy(normal, &game)
        game.gameOverrides?.removeAll { $0 == name }
    }

    /// App-wide switches that earlier builds also offered for each game. They follow Settings again, and
    /// without the marker (the bare title ID) no launch reads old values. Without a title ID the names
    /// would be those of the app's own switches.
    static func removeOldAppSwitches(titleId: String) {
        let defaults = UserDefaults.standard
        guard !titleId.isEmpty, defaults.bool(forKey: titleId) else { return }
        for key in ["disableTouch", "writeStdout", "ignoreJIT", "allowCustomResValue", "showScreenShotButton",
                    "performacehud", "showBatteryPercentage", "performanceFrameTime", "performanceRam", "performanceFIFO",
                    "horizontalorvertical", "overlayBelowScreen", "performancePosition"] {
            defaults.removeObject(forKey: key + titleId)
        }
        defaults.removeObject(forKey: titleId)
    }
}
