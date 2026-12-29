/// Finds the game that the Launch Game shortcut names.
nonisolated enum GameNameMatch {
    /// The exact name first, then the same name in other letter case, then the most similar one.
    static func index(of wanted: String, in names: [String]) -> Int? {
        if let exact = names.firstIndex(of: wanted) { return exact }
        let wanted = Array(wanted.lowercased())
        let distances = names.map { distance(wanted, Array($0.lowercased())) }
        return distances.indices.min { distances[$0] < distances[$1] }
    }

    /// Levenshtein distance; either side may be empty.
    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for (i, left) in a.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, right) in b.enumerated() {
                let substitution = diagonal + (left == right ? 0 : 1)
                diagonal = row[j + 1]
                row[j + 1] = min(substitution, row[j] + 1, diagonal + 1)
            }
        }
        return row[b.count]
    }
}
