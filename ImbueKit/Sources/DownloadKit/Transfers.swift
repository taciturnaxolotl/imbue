import Foundation
import ServerKit
import Synchronization

/// What a transfer reports to the store, in order.
enum TransferEvent: Sendable {
    /// How far an original has come, 0...1.
    case progress(Item.ID, Double)
    /// A transcode wrote another whole fragment.
    case checkpoint(Item.ID, TranscodeCheckpoint)
    case finished(Item.ID, TransferOutcome)
    /// The system has handed over every event of the background session it woke the app for.
    case backgroundEventsDelivered
}

enum TransferOutcome: Sendable, Equatable {
    /// The file is in place.
    case completed
    /// Stopped with its progress kept: resume data, or a transcode's checkpoint.
    case interrupted(String)
    /// Nothing worth keeping: an error response, or a transcode that can't be stitched on.
    case unusable(String)

    var reason: String {
        switch self {
        case .completed: DownloadError.endedEarly.localizedDescription
        case .interrupted(let reason), .unusable(let reason): reason
        }
    }
}

/// The delegate of both download sessions. Originals are background download tasks, which the system carries
/// on while the app is suspended and resumes from their resume data. Transcodes are data tasks in an ordinary
/// session, written through a `FragmentWriter` as they arrive: Jellyfin sends no length and honours no ranges
/// for them, so a background task's partial file would be thrown away, and a background session can't run data tasks.
final class Transfers: NSObject, URLSessionDataDelegate, URLSessionDownloadDelegate, Sendable {
    /// A running transcode, owned by the delegate queue.
    private final class Job {
        let id: Item.ID
        let writer: FragmentWriter
        var failure: TransferOutcome?

        init(id: Item.ID, writer: FragmentWriter) {
            self.id = id
            self.writer = writer
        }
    }

    let events: AsyncStream<TransferEvent>
    private let send: AsyncStream<TransferEvent>.Continuation
    private let storage: DownloadStorage
    private let jobs = Mutex<[Int: Job]>([:])
    /// Original downloads' placed files, from moving them into place until their task completes.
    private let placed = Mutex<[Int: TransferOutcome]>([:])
    /// The last progress step sent per task, so an original reports every half percent, not every packet.
    private let steps = Mutex<[Int: Int]>([:])

    init(storage: DownloadStorage) {
        self.storage = storage
        (events, send) = AsyncStream.makeStream()
    }

    /// Tasks carry their file's path under the root, the item id first, so a relaunch can tell whose they are.
    static func describe(_ id: Item.ID, file: String) -> String { "\(id)/\(file)" }
    static func id(of task: URLSessionTask) -> Item.ID? { task.taskDescription?.split(separator: "/").first.map(String.init) }

    func startTranscode(_ request: URLRequest, id: Item.ID, file: String, from checkpoint: TranscodeCheckpoint,
                        in session: URLSession) throws -> URLSessionTask {
        let url = storage.file(id, file)
        let task = session.dataTask(with: request)
        task.taskDescription = Self.describe(id, file: file)
        do {
            try jobs.withLock { $0[task.taskIdentifier] = Job(id: id, writer: try FragmentWriter(file: url, from: checkpoint)) }
        } catch {
            task.cancel()
            throw error
        }
        task.resume()
        return task
    }

    // MARK: transcodes

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            jobs.withLock { $0[dataTask.taskIdentifier]?.failure = .unusable(Self.message(status: status)) }
            return completionHandler(.cancel)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let update = jobs.withLock { jobs -> (Item.ID, TranscodeCheckpoint)? in
            guard let job = jobs[dataTask.taskIdentifier], job.failure == nil else { return nil }
            let before = job.writer.checkpoint
            do {
                try job.writer.append(data)
            } catch {
                job.failure = .unusable("The server's transcode can't be resumed.")
                dataTask.cancel()
            }
            return job.writer.checkpoint == before ? nil : (job.id, job.writer.checkpoint)
        }
        if let update { send.yield(.checkpoint(update.0, update.1)) }
    }

    // MARK: originals

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten written: Int64, totalBytesExpectedToWrite expected: Int64) {
        guard expected > 0, let id = Self.id(of: downloadTask) else { return }
        let fraction = Double(written) / Double(expected)
        let step = Int(fraction * 200)
        guard steps.withLock({ $0.updateValue(step, forKey: downloadTask.taskIdentifier) != step }) else { return }
        send.yield(.progress(id, fraction))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let path = downloadTask.taskDescription else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let outcome: TransferOutcome
        if !(200..<300).contains(status) {
            outcome = .unusable(Self.message(status: status))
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

    // MARK: both

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let id = Self.id(of: task) else { return }
        steps.withLock { $0[task.taskIdentifier] = nil }
        let outcome: TransferOutcome
        if let job = jobs.withLock({ $0.removeValue(forKey: task.taskIdentifier) }) {
            let clean = job.writer.isAtBoxBoundary
            job.writer.close()
            outcome = job.failure ?? error.map { .interrupted($0.localizedDescription) } ?? (clean ? .completed : .interrupted("The transcode stopped mid-fragment."))
        } else if let error {
            let resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
            try? resumeData?.write(to: storage.resumeData(id))
            outcome = .interrupted(error.localizedDescription)
        } else {
            outcome = placed.withLock { $0.removeValue(forKey: task.taskIdentifier) } ?? .unusable("The download left no file.")
        }
        send.yield(.finished(id, outcome))
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        send.yield(.backgroundEventsDelivered)
    }

    private static func message(status: Int) -> String {
        JellyfinError.http(status: status, body: "").localizedDescription
    }
}
