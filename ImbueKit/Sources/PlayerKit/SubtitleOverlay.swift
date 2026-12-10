import AetherEngine
import SwiftUI

/// Draws the engine's subtitle cues over the picture, timed against the displayed frame.
public struct SubtitleOverlay: View {
    @ObservedObject private var engine: AetherEngine
    @ObservedObject private var clock: PlaybackClock
    private let settings: PlayerSettings

    public init(engine: AetherEngine, settings: PlayerSettings) {
        self.engine = engine
        clock = engine.clock
        self.settings = settings
    }

    public var body: some View {
        GeometryReader { geometry in
            let video = videoRect(in: geometry.size)
            let now = clock.sourceTime
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(engine.subtitleCues.filter { $0.startTime <= now && now < $0.endTime }) { cue in
                    switch cue.body {
                    case .image(let image):
                        bitmap(image, in: video)
                    case .text(let text):
                        caption(AttributedString(text), placement: cue.placement, in: video)
                    case .richText(let runs):
                        caption(Self.attributed(runs), placement: cue.placement, in: video)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// The aspect-fit rectangle the picture occupies.
    private func videoRect(in bounds: CGSize) -> CGRect {
        let source = engine.softwareDisplaySize ?? CGSize(width: Int(engine.sourceVideoWidth), height: Int(engine.sourceVideoHeight))
        guard source.width > 0, source.height > 0 else { return CGRect(origin: .zero, size: bounds) }
        let scale = min(bounds.width / source.width, bounds.height / source.height)
        let size = CGSize(width: source.width * scale, height: source.height * scale)
        return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    private func bitmap(_ image: SubtitleImage, in video: CGRect) -> some View {
        // The cue's canvas maps width-aligned and centred onto the picture.
        let canvas = image.canvasSize
        let height = canvas.width > 0 ? video.width * canvas.height / canvas.width : video.height
        let frame = CGRect(x: video.minX + image.position.minX * video.width,
                           y: video.midY - height / 2 + image.position.minY * height,
                           width: image.position.width * video.width,
                           height: image.position.height * height)
        return Image(decorative: image.cgImage, scale: 1)
            .resizable()
            .frame(width: frame.width, height: frame.height)
            .opacity(engine.videoFormat == .sdr ? 1 : settings.hdrBitmapSubtitleOpacity)
            .position(x: frame.midX, y: frame.midY)
    }

    private func caption(_ text: AttributedString, placement: SubtitleTextPlacement?, in video: CGRect) -> some View {
        let alignment = placement?.alignment ?? 2
        let column = (alignment - 1) % 3
        let row = (alignment - 1) / 3   // 0 bottom, 1 middle, 2 top
        let margin = video.height * 0.06
        let anchor = placement?.position.map { CGPoint(x: video.minX + $0.x * video.width, y: video.minY + $0.y * video.height) }
            ?? CGPoint(x: [video.minX + margin, video.midX, video.maxX - margin][column],
                       y: [video.maxY - margin, video.midY, video.minY + margin][row])

        return Text(text)
            .font(.system(size: max(14, video.height * 0.05 * settings.subtitleScale), weight: .medium))
            .multilineTextAlignment([.leading, .center, .trailing][column])
            .foregroundStyle(.white)
            .shadow(color: .black, radius: 0, x: 1, y: 1)
            .shadow(color: .black.opacity(0.8), radius: 3)
            .frame(width: video.width * 0.9)
            .fixedSize(horizontal: false, vertical: true)
            .alignmentGuide(.leading) { $0.width * [0, 0.5, 1][column] }
            .alignmentGuide(.top) { $0.height * [1, 0.5, 0][row] }
            .offset(x: anchor.x, y: anchor.y)
    }

    static func attributed(_ runs: [SubtitleTextRun]) -> AttributedString {
        runs.reduce(into: AttributedString()) { result, run in
            var piece = AttributedString(run.text)
            if let color = run.color {
                piece.foregroundColor = Color(red: Double(color.r) / 255, green: Double(color.g) / 255, blue: Double(color.b) / 255)
            }
            var intent: InlinePresentationIntent = []
            if run.isBold { intent.insert(.stronglyEmphasized) }
            if run.isItalic { intent.insert(.emphasized) }
            piece.inlinePresentationIntent = intent
            if run.isUnderlined { piece.underlineStyle = .single }
            if run.isStruckThrough { piece.strikethroughStyle = .single }
            result += piece
        }
    }
}
