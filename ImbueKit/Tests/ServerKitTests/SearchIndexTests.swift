import Testing
@testable import ServerKit

@Suite struct SearchIndexTests {
    static func item(_ id: String, _ name: String, _ type: Item.Kind = .movie, overview: String, genres: [String] = [],
                     year: Int? = nil, series: String? = nil) -> Item {
        var item = Item(id: id, name: name, type: type)
        item.overview = overview
        item.genres = genres
        item.productionYear = year
        item.seriesName = series
        return item
    }

    let index = SearchIndex(items: [
        item("1", "Captain Marvel", overview: "Carol Danvers becomes one of the universe's most powerful heroes.", genres: ["Action", "Science Fiction"], year: 2019),
        item("2", "The Imitation Game", overview: "Alan Turing cracks the Enigma code.", genres: ["Drama"], year: 2014),
        item("3", "Spider-Man: Brand New Day", overview: "Peter Parker swings again.", genres: ["Action"], year: 2026),
        item("4", "Pilot", .episode, overview: "Turing's early life.", series: "Codebreakers"),
    ])

    @Test(arguments: [
        ("captain marvel", "1"), ("marvel captain", "1"), ("capatin", "1"), ("spiderman", "3"), ("spider man", "3"),
        ("enigma", "2"), ("turing", "2"), ("danvers", "1"), ("2014", "2"), ("codebreakers", "4"), ("imit", "2"),
    ])
    func findsTheRightItemFirst(query: String, id: String) {
        #expect(index.search(query).first?.id == id, "\(query) -> \(index.search(query).map(\.name))")
    }

    @Test func editDistanceCopesWithEmptyWords() {
        #expect(SearchIndex.editDistance("", "", limit: 1) == 0)
        #expect(SearchIndex.editDistance("a", "", limit: 1) == 1)
        #expect(SearchIndex.editDistance("", "ab", limit: 1) == nil)
        #expect(SearchIndex.editDistance("capatin", "captain", limit: 1) == 1)
    }

    @Test func requiresEveryWord() {
        #expect(index.search("marvel enigma").isEmpty)
        #expect(index.search("").isEmpty)
    }
}
