import Foundation

/// "01:18:09", the way the resume button shows a position.
public func formatClock(_ seconds: TimeInterval, padsHours: Bool = true) -> String {
    guard seconds.isFinite else { return "--:--" }
    let total = Int(max(0, seconds))
    let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
    if padsHours { return String(format: "%02d:%02d:%02d", h, m, s) }
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

/// "2 hr 4 min", "46 min".
public func formatRuntime(_ seconds: TimeInterval) -> String {
    let minutes = Int((seconds / 60).rounded())
    guard minutes >= 60 else { return "\(minutes) min" }
    return minutes % 60 == 0 ? "\(minutes / 60) hr" : "\(minutes / 60) hr \(minutes % 60) min"
}

extension Item {
    public var yearText: String? { productionYear.map(String.init) }

    /// The show for an episode or season, the item itself otherwise.
    public var showTitle: String { seriesName ?? name }

    /// "S1:E4" for episodes, nil otherwise.
    public var episodeLabel: String? {
        guard type == .episode, let episode = indexNumber else { return nil }
        return parentIndexNumber.map { "S\($0):E\(episode)" } ?? "E\(episode)"
    }

    /// "S1:E4 · Pilot" for episodes, nil otherwise.
    public var episodeTitle: String? { episodeLabel.map { "\($0) · \(name)" } }

    /// The line under an item's own name: "Show · S1:E4" for episodes, the year otherwise.
    public var byline: String? {
        guard let seriesName else { return yearText }
        return [seriesName, episodeLabel].compactMap { $0 }.joined(separator: " · ")
    }

    /// "46 min left" once started.
    public var remainingText: String? { remaining.map { "\(formatRuntime($0)) left" } }

    /// A stub of the series above an episode or season, to navigate to.
    public var series: Item? {
        guard type.belongsToSeries, let seriesID else { return nil }
        return Item(id: seriesID, name: seriesName ?? "Series", type: .series)
    }

    /// Landscape art: an episode's own still first, then thumbs and backdrops.
    public var wideImageKinds: [ImageKind] {
        if type == .episode {
            return hasImage(.primary) ? [.primary, .thumb, .backdrop] : [.thumb, .backdrop, .primary]
        }
        return [.backdrop, .thumb, .primary]
    }
}

extension MediaSource {
    public var videoStream: MediaStream? { streams(.video).first }

    public var audioStream: MediaStream? {
        streams(.audio).first { $0.index == defaultAudioStreamIndex } ?? streams(.audio).first
    }

    /// "4K" or "HD" from the video stream's size.
    public var resolutionLabel: String? {
        guard let height = videoStream?.height else { return nil }
        let width = videoStream?.width ?? 0
        if height >= 2000 || width >= 3800 { return "4K" }
        return height >= 700 || width >= 1260 ? "HD" : nil
    }

    public var dynamicRangeLabel: String? {
        let range = videoStream?.videoRangeType ?? ""
        if range.contains("DOVI") { return "Dolby Vision" }
        if range.contains("HDR10Plus") { return "HDR10+" }
        if range.contains("HDR") { return "HDR" }
        return range.contains("HLG") ? "HLG" : nil
    }

    public var immersiveAudioLabel: String? {
        let audio = streams(.audio)
        if audio.contains(where: { $0.audioSpatialFormat == "DolbyAtmos" || $0.describes("Atmos") }) { return "Atmos" }
        return audio.contains(where: { $0.audioSpatialFormat == "DTSX" || $0.describes("DTS:X") }) ? "DTS:X" : nil
    }

    /// Resolution, dynamic range and immersive audio, as the badges Infuse shows.
    public var qualityBadges: [String] {
        [resolutionLabel, dynamicRangeLabel, immersiveAudioLabel].compactMap { $0 }
    }
}

extension MediaStream {
    /// "HEVC", "Dolby Digital Plus": the codec as people know it.
    public var codecName: String? {
        guard let codec else { return nil }
        return switch codec.lowercased() {
        case "hevc", "h265": "HEVC"
        case "h264", "avc": "H.264"
        case "mpeg2video": "MPEG-2"
        case "mpeg4": "MPEG-4"
        case "vc1": "VC-1"
        case "truehd": "TrueHD"
        case "eac3": "Dolby Digital Plus"
        case "ac3": "Dolby Digital"
        case "dts": "DTS"
        case "flac": "FLAC"
        case "opus": "Opus"
        case "vorbis": "Vorbis"
        default: codec.uppercased()
        }
    }

    /// "7.1", "5.1", "2.0" from the layout name or channel count.
    public var channelLabel: String? {
        if let layout = channelLayout?.lowercased() {
            if layout == "stereo" { return "2.0" }
            if layout == "mono" { return "1.0" }
            let trimmed = layout.split(separator: "(").first.map(String.init) ?? layout
            if trimmed.first?.isNumber == true { return trimmed }
        }
        guard let channels, channels > 0 else { return nil }
        return channels > 2 ? "\(channels - 1).1" : "\(channels).0"
    }

    fileprivate func describes(_ word: String) -> Bool {
        [title, displayTitle].contains { $0?.localizedCaseInsensitiveContains(word) == true }
    }
}
