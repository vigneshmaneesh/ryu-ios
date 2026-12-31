import Foundation

@main
struct ModAndShortcutChecks {
    static func main() throws {
        // The Launch Game shortcut.
        let names = ["Puzzle World", "Racing & Friends", "", "Star Farm"]
        precondition(GameNameMatch.index(of: "Racing & Friends", in: names) == 1)
        precondition(GameNameMatch.index(of: "star farm", in: names) == 3)
        precondition(GameNameMatch.index(of: "Puzle Wrld", in: names) == 0)
        precondition(GameNameMatch.index(of: "", in: names) == 2, "An untitled game must not crash the match.")
        precondition(GameNameMatch.index(of: "Star Farm", in: []) == nil)
        precondition(GameNameMatch.distance(Array("kitten"), Array("sitting")) == 3)
        print("PASS Launch Game picks the named game: exact, other letter case, misspelt, untitled and empty library.")

        // The Mod Manager switches.
        let files = FileManager.default
        let documents = NSTemporaryDirectory() + "mod-checks-" + UUID().uuidString
        defer { try? files.removeItem(atPath: documents) }
        let folder = documents + "/mods/contents/0100ABCDEF000000"
        for path in ["/Plain/romfs/deep/data", "/Nested/v2/exefs", "/Kept/romfs", "/romfs"] {
            try files.createDirectory(atPath: folder + path, withIntermediateDirectories: true)
        }
        func paths(_ disabled: String...) -> Set<String> {
            let mods = ModSwitches.engineFile(modsFolder: folder, disabled: disabled).mods
            precondition(mods.allSatisfy { !$0.enabled })
            // The temporary folder has two names as well; keep the one used here.
            return Set(mods.map(\.path).filter { $0.hasPrefix(folder) }.map { String($0.dropFirst(folder.count)) })
        }
        precondition(paths() == [])
        precondition(paths("Plain") == ["/Plain"], "Game files inside a mod must not be listed.")
        precondition(paths("Nested") == ["/Nested", "/Nested/v2"])
        precondition(paths("romfs") == ["/romfs/"], "A bare folder must not switch off its neighbours.")
        precondition(paths("romfs.bin") == ["/romfs.bin"])
        let moved = ModSwitches.engineFile(modsFolder: "/var/mobile/X/mods", disabled: ["romfs.bin"]).mods.map(\.path)
        precondition(moved == ["/var/mobile/X/mods/romfs.bin", "/private/var/mobile/X/mods/romfs.bin"])

        try ModSwitches.publish(documents: documents, titleId: "0100ABCDEF000000", disabled: ["Plain"])
        let written = documents + "/games/0100abcdef000000/mods.json"
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: written))) as? [String: Any]
        let first = (json?["mods"] as? [[String: Any]])?.first
        // The engine reads exactly these lower-case names; MemoryChecks/ModSwitchChecks.cs covers its side.
        precondition(first?["name"] as? String == "Plain" && first?["enabled"] as? Bool == false && first?["path"] is String)
        try ModSwitches.publish(documents: documents, titleId: "0100ABCDEF000000", disabled: [])
        let cleared = try JSONDecoder().decode(ModSwitches.EngineFile.self, from: Data(contentsOf: URL(fileURLWithPath: written)))
        precondition(cleared.mods.isEmpty, "Switching a mod back on must clear its entry.")
        let gameFolder = documents + "/games/0100abcdef000000"
        try FileManager.default.copyItem(atPath: "ios/MeloIntegration/speed-report-sample.json", toPath: gameFolder + "/speed-report.json")
        guard let speed = SpeedReport.load(documents: documents, titleId: "0100ABCDEF000000") else { fatalError("The speed report was not read.") }
        precondition(speed.speedText == "52 of 60 FPS")
        precondition(speed.stuttersText == "14, mostly preparing effects")
        precondition(speed.slowdownsText == "8% of the time, mostly the processor")
        precondition(speed.heatText == "Hot for 4 min")
        precondition(SpeedReport.load(documents: documents, titleId: "0100000000000000") == nil)
        print("PASS speed report is read and described.")

        // Shader storage: 3 shaders are a 32-byte header and 3 x 8 bytes; saved game code is not counted.
        precondition(ShaderStorage.load(documents: documents, titleId: "0100ABCDEF000000") == ShaderStorage())
        for (path, size) in [("shader/shared.toc", 56), ("shader/shared.data", 1000), ("vulkan/pipeline.vkpc", 500), ("cpu/0/code", 9000)] {
            let file = gameFolder + "/cache/" + path
            try files.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data(count: size).write(to: URL(fileURLWithPath: file))
        }
        let shaders = ShaderStorage.load(documents: documents, titleId: "0100ABCDEF000000")
        precondition(shaders == ShaderStorage(bytes: 1556, count: 3))
        precondition(shaders.summary.hasSuffix(" \u{00B7} 3 shaders") && ShaderStorage().summary == "None")
        print("PASS shader storage: none, size and number of shaders.")
        print("PASS Mod Manager switches: plain, nested, bare and single-file mods; both folder spellings; off and on again.")
    }
}
