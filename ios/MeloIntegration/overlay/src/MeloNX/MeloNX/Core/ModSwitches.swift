import Foundation

/// The Mod Manager keeps its on/off choices in a file of its own, which the engine never reads.
/// This writes them where the engine looks (games/<title>/mods.json), in its format and with full
/// folder paths. It runs at every launch, because iOS can move the app's folder with an update.
nonisolated enum ModSwitches {
    nonisolated struct EngineFile: Codable, Equatable {
        nonisolated struct Mod: Codable, Equatable {
            var name: String
            var path: String
            var enabled: Bool
        }
        var mods: [Mod]
    }

    /// - Parameters:
    ///   - documents: the app's Documents folder.
    ///   - disabled: names of the items in the game's mod folder that are switched off.
    static func publish(documents: String, titleId: String, disabled: [String]) throws {
        let folder = documents + "/games/" + titleId.lowercased()
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let file = engineFile(modsFolder: documents + "/mods/contents/" + titleId, disabled: disabled)
        try encoder.encode(file).write(to: URL(fileURLWithPath: folder + "/mods.json"), options: .atomic)
    }

    /// Only mods that are off need an entry: the engine loads every other one.
    static func engineFile(modsFolder: String, disabled: [String]) -> EngineFile {
        var mods: [EngineFile.Mod] = []
        // The engine compares text exactly, so use the spelling of accents that is on disk.
        let onDisk = (try? FileManager.default.contentsOfDirectory(atPath: modsFolder)) ?? []
        for saved in disabled {
            let name = onDisk.first { $0 == saved } ?? saved
            for path in enginePaths(of: name, in: modsFolder) {
                for spelling in spellings(of: path) {
                    mods.append(.init(name: name, path: spelling, enabled: false))
                }
            }
        }
        return EngineFile(mods: mods)
    }

    /// The engine matches the folder that holds "romfs", "exefs" or "cheats", which can lie deeper than the mod's
    /// own folder. Listing the folders in between as well is harmless.
    private static func enginePaths(of name: String, in modsFolder: String) -> [String] {
        let path = modsFolder + "/" + name
        guard isFolder(path) else { return [path] }
        // A bare "romfs" folder added as a mod of its own; see IsEnabled in ModLoader.cs.
        guard !isContent(name) else { return [path + "/"] }
        return [path] + subfolders(of: path)
    }

    private static func subfolders(of path: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        return names.sorted().filter { !isContent($0) }.map { path + "/" + $0 }.filter(isFolder)
            .flatMap { [$0] + subfolders(of: $0) }
    }

    private static func isContent(_ name: String) -> Bool {
        ["romfs", "exefs", "cheats"].contains(name.lowercased())
    }

    private static func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// iOS names the same folder both /var/... and /private/var/...; the engine compares plain text.
    private static func spellings(of path: String) -> [String] {
        let prefix = "/private"
        if path.hasPrefix(prefix + "/var/") { return [path, String(path.dropFirst(prefix.count))] }
        return path.hasPrefix("/var/") ? [path, prefix + path] : [path]
    }
}
