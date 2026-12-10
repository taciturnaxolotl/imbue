import AetherEngine
import SwiftUI

/// The engine's route, formats and throughput over the picture, for the diagnostics setting.
struct Diagnostics: View {
    @ObservedObject var engine: AetherEngine
    @ObservedObject var diagnostics: EngineDiagnostics

    init(engine: AetherEngine) {
        self.engine = engine
        diagnostics = engine.diagnostics
    }

    var body: some View {
        let t = diagnostics.liveTelemetry
        let mbps = { (value: Double?) in value.map { String(format: "%.1f", $0) } ?? "-" }
        let lines = [
            "route     \(engine.videoRoute.rawValue)",
            "video     \(engine.sourceVideoCodecName ?? "-") \(engine.sourceVideoWidth)x\(engine.sourceVideoHeight) → \(String(describing: engine.videoFormat))",
            "dv        \(engine.sourceDVProfile.map { "profile \($0)" } ?? "-")",
            "decoder   \(engine.activeVideoDecoder ?? "-")",
            "audio     \(engine.audioDelivery.rawValue) · \(engine.activeAudioDecoder ?? "-")",
            "container \(engine.sourceContainerFormat ?? "-")",
            "media     \(mbps(t?.instantBitrateMbps)) Mb/s (avg \(mbps(t?.averageBitrateMbps)))",
            "network   \(mbps(t?.networkThroughputMbps)) Mb/s",
            "buffer    \(t?.forwardBufferSeconds.map { String(format: "%.0f s", $0) } ?? "-") · dropped \(t?.droppedFrameCount.map(String.init) ?? "-")",
        ]
        Text(lines.joined(separator: "\n"))
            .font(.caption2.monospaced())
            .foregroundStyle(.green)
            .padding(8)
            .background(.black.opacity(0.6), in: .rect(cornerRadius: 6))
            .padding(.top, 60).padding(.leading)
            .allowsHitTesting(false)
    }
}
