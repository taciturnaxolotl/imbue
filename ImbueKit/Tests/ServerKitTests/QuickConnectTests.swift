import Foundation
import Testing
@testable import ServerKit

/// Answers requests from a script keyed by method and path, recording what was asked.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answers: [String: [(Int, String)]] = [:]
    nonisolated(unsafe) static var requests: [URLRequest] = []
    static let lock = NSLock()
    /// A status that leaves the request unanswered.
    static let hangs = 0

    /// Waits until `path` has been asked for.
    static func asked(for path: String) async throws {
        while !lock.withLock({ requests.contains { $0.url?.path() == path } }) { try await Task.sleep(for: .milliseconds(1)) }
    }

    static func session(_ answers: [String: [(Int, String)]]) -> URLSession {
        lock.withLock { self.answers = answers; requests = [] }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let key = "\(request.httpMethod ?? "GET") \(request.url!.path())"
        let (status, body) = Self.lock.withLock {
            Self.requests.append(request)
            var queue = Self.answers[key] ?? []
            let next = queue.count > 1 ? queue.removeFirst() : queue.first ?? (404, "")
            Self.answers[key] = queue
            return next
        }
        guard status != Self.hangs else { return }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized) struct QuickConnectTests {
    let server = DiscoveredServer(address: URL(string: "http://jf.test")!, info: ServerInfo(id: "srv", serverName: "prattle", version: "12.4.0"))
    let device = DeviceIdentity(device: "Living Room", deviceID: "tv-1", version: "1.0")
    let state = #"{"Authenticated": %@, "Secret": "s3cret", "Code": "123456", "DeviceId": "tv-1"}"#
    let auth = #"{"User": {"Id": "u1", "Name": "kieran"}, "AccessToken": "tv-token", "ServerId": "srv"}"#

    @Test func startsWithTheServersCode() async throws {
        let session = StubProtocol.session(["POST /QuickConnect/Initiate": [(200, String(format: state, "false"))]])
        let code = try await JellyfinClient.startQuickConnect(on: server, device: device, urlSession: session)
        #expect(code.code == "123456")
        #expect(code.secret == "s3cret")
    }

    @Test func aTurnedOffServerSaysSo() async {
        let session = StubProtocol.session(["POST /QuickConnect/Initiate": [(401, "")]])
        await #expect(throws: JellyfinError.self) {
            do { _ = try await JellyfinClient.startQuickConnect(on: server, device: device, urlSession: session) } catch {
                guard case JellyfinError.quickConnectDisabled = error else { Issue.record("got \(error)"); return }
                throw error
            }
        }
    }

    @Test func pollsUntilApprovedThenSignsInAsThisDevice() async throws {
        let session = StubProtocol.session([
            "POST /QuickConnect/Initiate": [(200, String(format: state, "false"))],
            "GET /QuickConnect/Connect": [(200, String(format: state, "false")), (200, String(format: state, "false")), (200, String(format: state, "true"))],
            "POST /Users/AuthenticateWithQuickConnect": [(200, auth)],
        ])
        let code = try await JellyfinClient.startQuickConnect(on: server, device: device, urlSession: session)
        let signedIn = try await JellyfinClient.awaitApproval(of: code, interval: .milliseconds(1), urlSession: session)
        #expect(signedIn.accessToken == "tv-token")
        #expect(signedIn.user.name == "kieran")
        #expect(signedIn.device.deviceID == "tv-1")
        #expect(signedIn.serverName == "prattle")

        let requests = StubProtocol.lock.withLock { StubProtocol.requests }
        #expect(requests.filter { $0.url!.path() == "/QuickConnect/Connect" }.count == 3)
        #expect(requests.first { $0.url!.path() == "/QuickConnect/Connect" }?.url?.query() == "secret=s3cret")
        let body = try #require(requests.last?.httpBodyStream.map(Self.read) ?? requests.last?.httpBody)
        #expect(String(decoding: body, as: UTF8.self) == #"{"Secret":"s3cret"}"#)
    }

    @Test func anExpiredSecretSaysSo() async throws {
        let session = StubProtocol.session([
            "POST /QuickConnect/Initiate": [(200, String(format: state, "false"))],
            "GET /QuickConnect/Connect": [(404, "")],
        ])
        let code = try await JellyfinClient.startQuickConnect(on: server, device: device, urlSession: session)
        do {
            _ = try await JellyfinClient.awaitApproval(of: code, interval: .milliseconds(1), urlSession: session)
            Issue.record("expected expiry")
        } catch JellyfinError.quickConnectExpired {}
    }

    /// Between polls, and in the middle of one the server hasn't answered.
    @Test(arguments: [200, StubProtocol.hangs]) func cancellingStopsPolling(status: Int) async throws {
        let session = StubProtocol.session([
            "POST /QuickConnect/Initiate": [(200, String(format: state, "false"))],
            "GET /QuickConnect/Connect": [(status, String(format: state, "false"))],
        ])
        let code = try await JellyfinClient.startQuickConnect(on: server, device: device, urlSession: session)
        let task = Task { try await JellyfinClient.awaitApproval(of: code, interval: .seconds(60), urlSession: session) }
        try await StubProtocol.asked(for: "/QuickConnect/Connect")
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func approvesAsTheSignedInUserWithoutNamingOne() async throws {
        let urlSession = StubProtocol.session(["POST /QuickConnect/Authorize": [(200, "true")]])
        let client = JellyfinClient(session: Session(server: server.address, serverName: "prattle", user: User(id: "u1", name: "kieran"),
                                                     accessToken: "phone-token", device: device), urlSession: urlSession)
        try await client.approveQuickConnect(code: "123 456")
        let request = try #require(StubProtocol.lock.withLock { StubProtocol.requests.last })
        #expect(request.url?.query() == "code=123456")
    }

    @Test func deletesOnlyTheItemAskedFor() async throws {
        let urlSession = StubProtocol.session([
            "GET /Items/m1": [(200, #"{"Id": "m1", "Name": "Sahara", "Type": "Movie", "CanDelete": true}"#)],
            "GET /Items/s1": [(200, #"{"Id": "s1", "Name": "Pioneer One", "Type": "Series", "ChildCount": 1, "RecursiveItemCount": 6}"#)],
            "DELETE /Items/m1": [(204, "")],
            "DELETE /Items/m2": [(401, "")],
        ])
        let client = JellyfinClient(session: Session(server: server.address, serverName: "prattle", user: User(id: "u1", name: "kieran"),
                                                     accessToken: "phone-token", device: device), urlSession: urlSession)
        #expect(try await client.item("m1").canDelete == true)
        let show = try await client.item("s1")
        #expect(show.recursiveItemCount == 6 && show.canDelete == nil)
        try await client.delete("m1")
        let request = try #require(StubProtocol.lock.withLock { StubProtocol.requests.last })
        #expect(request.httpMethod == "DELETE" && request.url?.path() == "/Items/m1")
        await #expect(throws: JellyfinError.self) { try await client.delete("m2") }
    }

    static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
