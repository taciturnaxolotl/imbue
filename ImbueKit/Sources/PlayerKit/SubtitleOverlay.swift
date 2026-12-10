import AVFoundation
import AetherEngine
import Combine
import SwiftUI

/// Draws the engine's subtitle cues over the picture, timed against the displayed frame.
public struct SubtitleOverlay: View {
    private let engine: AetherEngine
    @ObservedObject private var clock: PlaybackClock
    private let settings: PlayerSettings
    @State private var cues: [SubtitleCue] = []
    @State private var isHDR = false
    @State private var picture = Picture()

    /// What the overlay needs to know about the frame: its displayed shape and its coded size.
    struct Picture: Equatable {
        var presentation: CGSize = .zero
        var coded: CGSize = .zero
    }

    public init(engine: AetherEngine, settings: PlayerSettings) {
        self.engine = engine
        clock = engine.clock
        self.settings = settings
    }

    public var body: some View {
        GeometryReader { geometry in
            let video = PictureFillGeometry.fitPlane(presentationSize: picture.presentation, bounds: geometry.size)
                ?? CGRect(origin: .zero, size: geometry.size)
            let now = clock.sourceTime
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(cues.filter { $0.startTime <= now && now < $0.endTime }) { cue in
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
        .onReceive(engine.$subtitleCues) { cues = $0 }
        .onReceive(engine.$videoFormat) { isHDR = $0 != .sdr }
        .onReceive(pictureChanges) { picture = $0 }
    }

    /// The software route reports its displayed size; the native route's comes from the AVPlayer item.
    private var pictureChanges: AnyPublisher<Picture, Never> {
        let native = engine.$currentAVPlayerItem
            .map { item in item?.publisher(for: \.presentationSize).eraseToAnyPublisher() ?? Just(.zero).eraseToAnyPublisher() }
            .switchToLatest()
        return engine.$softwareDisplaySize
            .combineLatest(native, engine.$sourceVideoWidth, engine.$sourceVideoHeight)
            .map { software, native, width, height in
                let coded = CGSize(width: Int(width), height: Int(height))
                let presentation = software ?? (native.width > 0 ? native : coded)
                return Picture(presentation: presentation, coded: coded)
            }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .eraseToAnyPublisher()
    }

    private func bitmap(_ image: SubtitleImage, in video: CGRect) -> some View {
        // The canvas maps width-aligned and centred onto the coded frame, which then scales per axis onto the picture.
        let coded = picture.coded.width > 0 ? picture.coded : video.size
        let canvas = image.canvasSize.width > 0 ? image.canvasSize : coded
        let canvasHeight = coded.width * canvas.height / canvas.width
        let scale = CGSize(width: video.width / coded.width, height: video.height / coded.height)
        let frame = CGRect(x: video.minX + image.position.minX * coded.width * scale.width,
                           y: video.midY + (image.position.minY * canvasHeight - canvasHeight / 2) * scale.height,
                           width: image.position.width * coded.width * scale.width,
                           height: image.position.height * canvasHeight * scale.height)
        return Image(decorative: image.cgImage, scale: 1)
            .resizable()
            .frame(width: frame.width, height: frame.height)
            .opacity(isHDR ? settings.hdrBitmapSubtitleOpacity : 1)
            .position(x: frame.midX, y: frame.midY)
    }

    /// Text sits in the picture by its ASS numpad alignment (2, bottom centre, by default) or at its `\pos` anchor.
    @ViewBuilder
    private func caption(_ text: AttributedString, placement: SubtitleTextPlacement?, in video: CGRect) -> some View {
        let alignment = placement?.alignment ?? 2
        let column = (alignment - 1) % 3
        let row = (alignment - 1) / 3   // 0 bottom, 1 middle, 2 top
        let margin = video.height * 0.06
        let label = Text(text)
            .font(.system(size: max(14, video.height * 0.05 * settings.subtitleScale), weight: .medium))
            .multilineTextAlignment([.leading, .center, .trailing][column])
            .foregroundStyle(.white)
            .shadow(color: .black, radius: 0, x: 1, y: 1)
            .shadow(color: .black.opacity(0.8), radius: 3)
            .frame(maxWidth: video.width * 0.9)
            .fixedSize(horizontal: false, vertical: true)
        if let anchor = placement?.position {
            label.position(x: video.minX + anchor.x * video.width, y: video.minY + anchor.y * video.height)
        } else {
            label
                .frame(width: video.width - 2 * margin, height: video.height - 2 * margin,
                       alignment: Alignment(horizontal: [.leading, .center, .trailing][column], vertical: [.bottom, .center, .top][row]))
                .position(x: video.midX, y: video.midY)
        }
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
