import Foundation

/// How much room a game's saved shaders take, and how many there are. The engine keeps them in
/// games/<title>/cache: "shader" holds the game's own shaders, "vulkan" the ones made for this device.
nonisolated struct ShaderStorage: Equatable, Sendable {
    var bytes: Int64 = 0
    var count = 0

    /// Reads file sizes only, but there can be many files; call it off the main thread.
    static func load(documents: String, titleId: String) -> ShaderStorage {
        let cache = URL(fileURLWithPath: documents + "/games/" + titleId.lowercased() + "/cache", isDirectory: true)
        var result = ShaderStorage()
        for folder in ["shader", "vulkan"] {
            let files = FileManager.default.enumerator(at: cache.appendingPathComponent(folder, isDirectory: true),
                                                       includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
            while let file = files?.nextObject() as? URL {
                let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard values?.isRegularFile == true, let size = values?.fileSize else { continue }
                result.bytes += Int64(size)
                // Same sum as DiskCacheHostStorage.GetProgramCount: a 32-byte header, then 8 bytes for each.
                if folder == "shader", file.lastPathComponent == "shared.toc" {
                    result.count += max(size - 32, 0) / 8
                }
            }
        }
        return result
    }

    @MainActor static func load(titleId: String) async -> ShaderStorage {
        let documents = URL.documentsDirectory.path
        return await Task.detached(priority: .utility) { load(documents: documents, titleId: titleId) }.value
    }

    var sizeText: String {
        bytes == 0 ? "None" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var countText: String {
        count == 1 ? "1 shader" : "\(count.formatted()) shaders"
    }

    /// One line for lists: "128 MB · 3,412 shaders".
    var summary: String {
        count == 0 ? sizeText : sizeText + " \u{00B7} " + countText
    }
}
