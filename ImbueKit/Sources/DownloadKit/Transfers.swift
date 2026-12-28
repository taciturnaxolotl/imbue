import Foundation
import ServerKit
import Synchronization

/// What a transfer reports to the store, in order.
enum TransferEvent: Sendable {
    /// A task ended, for `file` in the item's folder.
    case finished(Item.ID, file: String, TransferOutcome)
    /// The system has handed over every event of the background session it woke the app for.
    case backgroundEventsDelivered
}

enum TransferOutcome: Sendable, Equatable {
    /// The file is in place.
    case completed
    /// Stopped with what was fetched kept: an original's resume data, a transcode's segments.
    case interrupted(String)
    /// The server can't be reached, or says to come back later; what was fetched is kept.
    case unavailable
    /// An error response: what this task fetched is worthless.
    case unusable(String)
}

/// The delegate of the background session that carries every download, originals and transcode segments alike,
/// on while the app is suspended. Bytes written are kept per task for the store to sample.
final class Transfers: NSObject, URLSessionDownloadDelegate, Sendable {
    let events: AsyncStream<TransferEvent>
    private let send: AsyncStream<TransferEvent>.Continuation
    private let storage: DownloadStorage
    private let written = Mutex<[Int: Int64]>([:])
    /// Placed files, from moving them into place until their task completes.
    private let placed = Mutex<[Int: TransferOutcome]>([:])

    init(storage: DownloadStorage) {
        self.storage = storage
        (events, send) = AsyncStream.makeStream()
    }

    /// Tasks carry their file's path under the root, the item id first, so a relaunch can tell whose they are.
    static func describe(_ id: Item.ID, file: String) -> String { "\(id)/\(file)" }
    static func id(of task: URLSessionTask) -> Item.ID? { task.taskDescription?.split(separator: "/").first.map(String.init) }
    static func file(of task: URLSessionTask) -> String? { task.taskDescription?.split(separator: "/").last.map(String.init) }

    /// Bytes `task` has fetched so far, until `forget` is called for it.
    func bytesWritten(_ task: URLSessionTask?) -> Int64 {
        task.flatMap { task in written.withLock { $0[task.taskIdentifier] } } ?? 0
    }

    func forget(_ task: URLSessionTask?) {
        if let task { _ = written.withLock { $0.removeValue(forKey: task.taskIdentifier) } }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite _: Int64) {
        written.withLock { $0[downloadTask.taskIdentifier] = totalBytesWritten }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let path = downloadTask.taskDescription else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let outcome: TransferOutcome
        if [502, 503, 504].contains(status) {
            outcome = .unavailable
        } else if ["text/html", "application/json"].contains(downloadTask.response?.mimeType) {
            outcome = .unusable("The server answered with something that isn't a video.")
        } else if !(200..<300).contains(status) {
            outcome = .unusable(JellyfinError.http(status: status, body: "").localizedDescription)
        } else {
            // The system deletes `location` on return. No folder means the download was deleted meanwhile.
            let destination = storage.root.appending(path: path)
            try? FileManager.default.removeItem(at: destination)
            do {
                try FileManager.default.moveItem(at: location, to: destination)
                outcome = .completed
            } catch {
                outcome = .unusable(error.localizedDescription)
            }
        }
        placed.withLock { $0[downloadTask.taskIdentifier] = outcome }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let id = Self.id(of: task), let file = Self.file(of: task) else { return }
        let outcome: TransferOutcome
        if let error {
            let resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
            if let resumeData {
                try? resumeData.write(to: storage.resumeData(id))
            } else if (error as? URLError)?.code != .cancelled, !ResponseCache.isUnreachable(error) {
                // Refused resume data would be refused again. A pause writes its own.
                try? FileManager.default.removeItem(at: storage.resumeData(id))
            }
            outcome = ResponseCache.isUnreachable(error) ? .unavailable : .interrupted(error.localizedDescription)
        } else {
            outcome = placed.withLock { $0.removeValue(forKey: task.taskIdentifier) } ?? .unusable("The download left no file.")
        }
        send.yield(.finished(id, file: file, outcome))
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        send.yield(.backgroundEventsDelivered)
    }
}
