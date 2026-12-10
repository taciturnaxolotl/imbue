import ServerKit
import SwiftUI

/// Community and critic scores, each behind a small mark drawn in SwiftUI.
struct RatingsRow: View {
    let item: Item

    var body: some View {
        if item.communityRating != nil || item.criticRating != nil {
            HStack(spacing: 28) {
                if let score = item.communityRating {
                    HStack(spacing: 6) {
                        CommunityMark()
                        Text(score, format: .number.precision(.fractionLength(1)))
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Community rating \(score, format: .number.precision(.fractionLength(1)))")
                }
                if let critic = item.criticRating {
                    let percent = Int(critic.rounded())
                    HStack(spacing: 6) {
                        CriticMark(fresh: percent >= 60)
                        Text("\(percent)%")
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Critics \(percent) percent")
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
        }
    }
}

/// A purple-to-blue rounded triangle, in the spirit of the server's own colours.
private struct CommunityMark: View {
    @ScaledMetric(relativeTo: .subheadline) private var size: CGFloat = 18

    var body: some View {
        Image(systemName: "triangle.fill")
            .font(.system(size: size * 0.85, weight: .black))
            .foregroundStyle(LinearGradient(colors: [Color(red: 0.67, green: 0.36, blue: 0.76), Color(red: 0, green: 0.64, blue: 0.86)],
                                            startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
    }
}

/// A red tomato with a green leaf when fresh, a green splat when not.
private struct CriticMark: View {
    let fresh: Bool
    @ScaledMetric(relativeTo: .subheadline) private var size: CGFloat = 18

    var body: some View {
        ZStack {
            if fresh {
                Circle()
                    .fill(RadialGradient(colors: [Color(red: 1, green: 0.36, blue: 0.24), Color(red: 0.86, green: 0.12, blue: 0.06)],
                                         center: UnitPoint(x: 0.35, y: 0.35), startRadius: 0, endRadius: size * 0.6))
                    .frame(width: size * 0.9, height: size * 0.82)
                    .offset(y: size * 0.07)
                Image(systemName: "leaf.fill")
                    .font(.system(size: size * 0.38))
                    .foregroundStyle(Color(red: 0.2, green: 0.62, blue: 0.2))
                    .rotationEffect(.degrees(-35))
                    .offset(x: size * 0.06, y: -size * 0.36)
            } else {
                Image(systemName: "seal.fill")
                    .font(.system(size: size * 0.9))
                    .foregroundStyle(Color(red: 0.35, green: 0.7, blue: 0.25))
            }
        }
        .frame(width: size, height: size)
    }
}

/// Infuse's small print: where the file lives, its name, and what's inside it.
struct FileInfoFooter: View {
    @Environment(\.client) private var client
    let source: MediaSource

    var body: some View {
        VStack(spacing: 4) {
            Text("on \(client.session.serverName)")
            if let name = source.path.map({ ($0 as NSString).lastPathComponent }), !name.isEmpty {
                Text(name).lineLimit(2)
            }
            line(fileLine)
            line(rateLine)
        }
        .font(.caption)
        .foregroundStyle(Color.imbueSecondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Metrics.screenPadding)
    }

    @ViewBuilder private func line(_ parts: [String]) -> some View {
        if !parts.isEmpty { Text(parts.joined(separator: "   ")) }
    }

    /// "22.7 GB   HEVC   (4K HDR)   TrueHD 7.1"
    private var fileLine: [String] {
        var parts: [String] = []
        if let size = source.size, size > 0 { parts.append(size.formatted(.byteCount(style: .file))) }
        if let codec = source.videoStream?.codecName { parts.append(codec) }
        let quality = [source.resolutionLabel, source.dynamicRangeLabel].compactMap { $0 }
        if !quality.isEmpty { parts.append("(\(quality.joined(separator: " ")))") }
        if let audio = source.audioStream {
            parts.append([audio.codecName, audio.channelLabel].compactMap { $0 }.joined(separator: " "))
        }
        return parts.filter { !$0.isEmpty }
    }

    /// "26.3 Mbps   23.976 fps"
    private var rateLine: [String] {
        var parts: [String] = []
        if let bitrate = source.bitrate, bitrate > 0 {
            parts.append((Double(bitrate) / 1_000_000).formatted(.number.precision(.fractionLength(1))) + " Mbps")
        }
        if let fps = source.videoStream?.realFrameRate ?? source.videoStream?.averageFrameRate, fps > 0 {
            parts.append(fps.formatted(.number.precision(.fractionLength(0...3))) + " fps")
        }
        return parts
    }
}
