import AetherEngine
import Foundation

/// Mirrors the engine's log into `Library/Caches/engine.log`, one file per launch, so a session on a
/// device can be read back afterwards (`devicectl device copy from --domain-type appDataContainer`).
public enum EngineLogFile {
    static let url = URL.cachesDirectory.appending(path: "engine.log")

    public static func install() {
        try? Data().write(to: url)
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        let queue = DispatchQueue(label: "sh.dunkirk.imbue.engine-log")
        let start = Date()
        EngineLog.handler = { line in
            queue.async {
                let stamp = String(format: "%9.3f ", Date().timeIntervalSince(start))
                handle.write(Data((stamp + line + "\n").utf8))
            }
        }
    }
}
