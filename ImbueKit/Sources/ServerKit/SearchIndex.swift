import Foundation

/// A whole-library index for search that reads like people type: any word order, typos, partial
/// words, and matches in overviews and genres as well as titles. Jellyfin's own `searchTerm` only
/// matches the start of names, so the library is fetched once and matched here.
public struct SearchIndex: Sendable {
    /// One item's use of a word, with how much a match in that field is worth.
    struct Posting: Sendable {
        let entry: Int
        let weight: Double
    }

    public let items: [Item]
    let titles: [String]
    /// Every distinct word in the library and where it appears, so each query word meets each word once.
    let vocabulary: [(word: String, postings: [Posting])]

    public init(items: [Item]) {
        self.items = items
        titles = items.map { Self.fold($0.name) }
        var postings: [String: [Posting]] = [:]
        for (entry, item) in items.enumerated() {
            let fields: [(text: String?, weight: Double, isTitle: Bool)] = [
                (item.name, 10, true), (item.seriesName, 6, true), (item.genres?.joined(separator: " "), 3, false),
                (item.taglines?.joined(separator: " "), 2, false), (item.productionYear.map(String.init), 4, false),
                (item.overview, 1, false),
            ]
            var weights: [String: Double] = [:]
            for case let (text?, weight, isTitle) in fields {
                let words = Self.words(text)
                // Titles also match with adjacent words run together ("spiderman", "xmen").
                let joined = isTitle ? zip(words, words.dropFirst()).map { $0 + $1 } : []
                for word in words + joined { weights[word] = max(weights[word] ?? 0, weight) }
            }
            for (word, weight) in weights { postings[word, default: []].append(Posting(entry: entry, weight: weight)) }
        }
        vocabulary = postings.map { ($0.key, $0.value) }
    }

    /// Best matches first. Every word of the query has to match somewhere.
    public func search(_ query: String, limit: Int = 60) -> [Item] {
        let terms = Self.words(query)
        guard !terms.isEmpty else { return [] }
        // Entries still in the running, with the sum of each term's best match so far.
        var totals: [Int: Double]?
        for term in terms {
            var best: [Int: Double] = [:]
            for (word, postings) in vocabulary {
                let quality = Self.match(term, word)
                guard quality > 0 else { continue }
                for posting in postings where totals == nil || totals?[posting.entry] != nil {
                    best[posting.entry] = max(best[posting.entry] ?? 0, quality * posting.weight)
                }
            }
            totals = best.reduce(into: [:]) { $0[$1.key] = $1.value + (totals?[$1.key] ?? 0) }
        }
        let phrase = Self.fold(query).trimmingCharacters(in: .whitespaces)
        return (totals ?? [:]).map { entry, total -> (entry: Int, score: Double) in
            var score = total
            if titles[entry].contains(phrase) { score += 15 }
            if titles[entry] == phrase { score += 25 }
            if items[entry].type == .episode { score *= 0.8 }
            return (entry, score)
        }
        .sorted { $0.score != $1.score ? $0.score > $1.score : $0.entry < $1.entry }
        .prefix(limit)
        .map { items[$0.entry] }
    }

    /// How well a query word matches one indexed word: whole word, start of a word, a typo, or inside a word.
    static func match(_ term: String, _ word: String) -> Double {
        if word == term { return 1 }
        if word.hasPrefix(term) { return term.count >= 3 ? 0.8 : 0.5 }
        guard term.count >= 4 else { return 0 }
        if abs(word.count - term.count) <= 2, editDistance(term, word, limit: term.count >= 8 ? 2 : 1) != nil { return 0.6 }
        return word.contains(term) ? 0.4 : 0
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
        guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
        var previous2 = [Int](repeating: 0, count: b.count + 1)
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + [Int](repeating: 0, count: b.count)
            var rowBest = current[0]
            for j in 1...b.count {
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
    /// Every movie, show and episode with the fields search reads: the first page for the count, the rest at once.
    public func searchIndex() async throws -> SearchIndex {
        let query = ItemQuery(types: [.movie, .series, .episode], recursive: true, limit: 500)
        let first = try await items(query)
        let rest = try await withThrowingTaskGroup(of: (Int, [Item]).self) { group in
            for start in stride(from: query.limit, to: first.totalRecordCount, by: query.limit) {
                var page = query
                page.startIndex = start
                group.addTask { (start, try await items(page).items) }
            }
            return try await group.reduce(into: [Int: [Item]]()) { $0[$1.0] = $1.1 }
        }
        return SearchIndex(items: first.items + rest.keys.sorted().flatMap { rest[$0] ?? [] })
    }
}
