import Foundation

/// fzf-style matching: space-separated terms, each an in-order subsequence (case-insensitive).
enum Fuzzy {
    /// Higher is better; nil = no match. Empty query matches everything with score 0.
    static func match(_ query: String, in text: String) -> Int? {
        let terms = query.lowercased().split(separator: " ")
        let hay = Array(text.lowercased())
        var total = 0
        for term in terms {
            guard let s = score(Array(term), hay) else { return nil }
            total += s
        }
        return total
    }

    /// Indices in `text` hit by the query terms, for highlighting.
    static func positions(_ query: String, in text: String) -> Set<Int> {
        let hay = Array(text.lowercased())
        var hits = Set<Int>()
        for term in query.lowercased().split(separator: " ") {
            var i = 0
            let needle = Array(term)
            var found: [Int] = []
            for (j, c) in hay.enumerated() where i < needle.count && c == needle[i] {
                found.append(j); i += 1
            }
            if i == needle.count { hits.formUnion(found) }
        }
        return hits
    }

    private static func score(_ needle: [Character], _ hay: [Character]) -> Int? {
        var i = 0, total = 0, prev = -2
        for (j, c) in hay.enumerated() where i < needle.count && c == needle[i] {
            total += 10
            if j == prev + 1 { total += 15 }                                   // consecutive run
            if j == 0 || !(hay[j - 1].isLetter || hay[j - 1].isNumber) { total += 12 }  // word start
            total -= min(j, 20) / 4                                            // earlier is better
            prev = j; i += 1
        }
        return i == needle.count ? total : nil
    }
}
