import Foundation

/// A whole-library index for search that reads like people type: any word order, typos, partial
/// words, and matches in overviews and genres as well as titles. Jellyfin's own `searchTerm` only
/// matches the start of names, so the library is fetched once and matched here.
public struct SearchIndex: Sendable {
    struct Entry: Sendable {
        let item: Item
        /// Each field's words, with how much a match there is worth.
        let fields: [(words: [String], weight: Double)]
        let title: String
    }

    let entries: [Entry]
    public var items: [Item] { entries.map(\.item) }

    public init(items: [Item]) {
        entries = items.map { item in
            let fields: [(String?, Double)] = [
                (item.name, 10), (item.seriesName, 6), (item.genres?.joined(separator: " "), 3),
                (item.taglines?.joined(separator: " "), 2), (item.productionYear.map(String.init), 4), (item.overview, 1),
            ]
            return Entry(item: item,
                         fields: fields.compactMap { text, weight in
                             text.map { text in
                                 // Titles also match with adjacent words run together ("spiderman", "xmen").
                                 let words = Self.words(text)
                                 let joined = weight >= 6 ? zip(words, words.dropFirst()).map { $0 + $1 } : []
                                 return (words + joined, weight)
                             }
                         },
                         title: Self.fold(item.name))
        }
    }

    /// Best matches first. Every word of the query has to match somewhere.
    public func search(_ query: String, limit: Int = 60) -> [Item] {
        let terms = Self.words(query)
        guard !terms.isEmpty else { return [] }
        let phrase = Self.fold(query).trimmingCharacters(in: .whitespaces)
        return entries.compactMap { entry -> (Item, Double)? in
            var total = 0.0
            for term in terms {
                let best = entry.fields.map { field in field.weight * Self.match(term, in: field.words) }.max() ?? 0
                guard best > 0 else { return nil }
                total += best
            }
            if entry.title.contains(phrase) { total += 15 }
            if entry.title == phrase { total += 25 }
            if entry.item.type == .episode { total *= 0.8 }
            return (entry.item, total)
        }
        .sorted { $0.1 > $1.1 }
        .prefix(limit)
        .map(\.0)
    }

    /// How well one query word matches a field: whole word, start of a word, a typo, or inside a word.
    static func match(_ term: String, in words: [String]) -> Double {
        var best = 0.0
        for word in words {
            if word == term { return 1 }
            if word.hasPrefix(term) { best = max(best, term.count >= 3 ? 0.8 : 0.5); continue }
            if term.count >= 4, best < 0.6, abs(word.count - term.count) <= 2,
               editDistance(term, word, limit: term.count >= 8 ? 2 : 1) != nil {
                best = max(best, 0.6)
                continue
            }
            if term.count >= 4, best < 0.4, word.contains(term) { best = 0.4 }
        }
        return best
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    static func words(_ text: String) -> [String] {
        fold(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Damerau-Levenshtein distance when it is at most `limit`, so swapped letters count as one typo.
    static func editDistance(_ a: String, _ b: String, limit: Int) -> Int? {
        let a = Array(a), b = Array(b)
        guard abs(a.count - b.count) <= limit else { return nil }
        var previous2 = [Int](repeating: 0, count: b.count + 1)
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + [Int](repeating: 0, count: b.count)
            var rowBest = current[0]
            for j in 1...max(b.count, 1) where j <= b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    current[j] = min(current[j], previous2[j - 2] + 1)
                }
                rowBest = min(rowBest, current[j])
            }
            if rowBest > limit { return nil }
            previous2 = previous
            previous = current
        }
        return previous[b.count] <= limit ? previous[b.count] : nil
    }
}

extension JellyfinClient {
    /// Every movie, show and episode, paged, with the fields search reads.
    public func searchIndex() async throws -> SearchIndex {
        var items: [Item] = []
        while true {
            let page = try await self.items(ItemQuery(types: [.movie, .series, .episode], recursive: true,
                                                      startIndex: items.count, limit: 500))
            items += page.items
            if page.items.isEmpty || items.count >= page.totalRecordCount { break }
        }
        return SearchIndex(items: items)
    }
}
