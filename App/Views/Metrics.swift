import Foundation

/// Every per-platform size the browse UI uses, so tvOS and iOS differ in one place.
enum Metrics {
    static let detailMaxWidth: CGFloat = 900
    static let sectionSpacing: CGFloat = 32
    static let heroImageWidth: CGFloat = 900
    static let headerImageMaxWidth: CGFloat = 1000

    #if os(tvOS)
    static let formWidth: CGFloat = 900
    static let screenPadding: CGFloat = 80
    static let posterWidth: CGFloat = 230
    static let wideWidth: CGFloat = 420
    static let cardCorner: CGFloat = 20
    static let cardSpacing: CGFloat = 48
    static let gridRowSpacing: CGFloat = 48
    static let posterGridMinimum: CGFloat = posterWidth
    static let wideGridMinimum: CGFloat = wideWidth
    static let unwatchedCorner: CGFloat = 30
    static let progressHeight: CGFloat = 8
    static let heroCorner: CGFloat = 28
    static let heroSpacing: CGFloat = 48
    /// How much of the next hero card shows past the last column.
    static let heroPeek: CGFloat = 0
    static let heroColumns = 2
    static let playGlyph: CGFloat = 96
    static let playButtonHeight: CGFloat = 76
    static let playButtonMaxWidth: CGFloat = 640
    static let actionSpacing: CGFloat = 40
    static let roundButton: CGFloat = 80
    static let headerFraction: CGFloat = 0.62
    static let titleLogo = CGSize(width: 560, height: 200)
    static let episodeThumbWidth: CGFloat = 400
    static let downloadThumbWidth: CGFloat = 240
    static let quickConnectDigits: CGFloat = 76
    #else
    static let formWidth: CGFloat = 540
    static let screenPadding: CGFloat = 16
    static let posterWidth: CGFloat = 104
    static let wideWidth: CGFloat = 250
    static let cardCorner: CGFloat = 14
    static let cardSpacing: CGFloat = 12
    static let gridRowSpacing: CGFloat = 20
    static let posterGridMinimum: CGFloat = 100
    static let wideGridMinimum: CGFloat = 160
    static let unwatchedCorner: CGFloat = 18
    static let progressHeight: CGFloat = 4
    static let heroCorner: CGFloat = 24
    static let heroSpacing: CGFloat = 12
    static let heroPeek: CGFloat = 12
    static let heroColumns = 1
    static let playGlyph: CGFloat = 64
    static let playButtonHeight: CGFloat = 52
    static let playButtonMaxWidth: CGFloat = .infinity
    static let actionSpacing: CGFloat = 22
    static let roundButton: CGFloat = 52
    static let headerFraction: CGFloat = 0.6
    static let titleLogo = CGSize(width: 280, height: 110)
    static let episodeThumbWidth: CGFloat = 150
    static let downloadThumbWidth: CGFloat = 112
    static let quickConnectDigits: CGFloat = 34
    #endif
}

/// What the platform can do, as opposed to how big things are.
enum Platform {
    #if os(tvOS)
    static let isTV = true
    /// No browser to hand a trailer or web link to.
    static let opensLinks = false
    /// A TV is always landscape, so headers use backdrops.
    static let headerPrefersPoster = false
    #else
    static let isTV = false
    static let opensLinks = true
    /// Phones head movies and shows with the portrait poster.
    static let headerPrefersPoster = true
    #endif

    /// Where a trailer link can go on this device. tvOS has no browser and won't route https links to other
    /// apps, but the YouTube app takes its own scheme with the full watch URL (shorter forms open its home screen).
    static func trailerURL(_ url: URL) -> URL? {
        #if os(tvOS)
        guard let host = url.host()?.lowercased() else { return nil }
        let id: String? = if host.hasSuffix("youtu.be") {
            url.pathComponents.dropFirst().first
        } else if host.hasSuffix("youtube.com") {
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
        } else {
            nil
        }
        return id.flatMap { URL(string: "youtube://www.youtube.com/watch?v=\($0)") }
        #else
        url
        #endif
    }
}
