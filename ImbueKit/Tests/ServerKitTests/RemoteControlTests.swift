import Foundation
import Testing
@testable import ServerKit

@Suite struct RemoteControlTests {
    private let sampleSession = Session(
        server: URL(string: "https://media.example.com/jellyfin")!,
        serverName: "Home",
        user: User(id: "u1", name: "kieran"),
        accessToken: "tok123",
        device: DeviceIdentity(device: "Living Room", deviceID: "dev-tv-1", version: "1.0")
    )

    @Test func socketRequestConvertsSchemeAndKeepsBasePath() {
        let req = SessionSocket.socketRequest(for: sampleSession)
        #expect(req?.url?.scheme == "wss")
        #expect(req?.url?.path == "/jellyfin/socket")
        let query = URLComponents(url: req!.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.first(where: { $0.name == "api_key" })?.value == "tok123")
        #expect(query.first(where: { $0.name == "deviceId" })?.value == "dev-tv-1")
        #expect(req?.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"tok123\"") == true)

        let httpSession = Session(
            server: URL(string: "http://192.168.1.5:8096")!,
            serverName: "LAN",
            user: User(id: "u1", name: "kieran"),
            accessToken: "tok123",
            device: sampleSession.device
        )
        #expect(SessionSocket.socketRequest(for: httpSession)?.url?.scheme == "ws")
    }

    @Test func parsesPlaystateCommands() {
        let pauseJSON = #"{"MessageType":"Playstate","Data":{"Command":"Pause"}}"#
        #expect(SessionSocket.parseMessage(Data(pauseJSON.utf8)) == .playstate(.pause, seekPosition: nil))

        let seekJSON = #"{"MessageType":"Playstate","Data":{"Command":"Seek","SeekPositionTicks":1250000000}}"#
        #expect(SessionSocket.parseMessage(Data(seekJSON.utf8)) == .playstate(.seek, seekPosition: 125))
    }

    @Test func parsesPlayRequest() {
        let json = """
        {
          "MessageType": "Play",
          "Data": {
            "ItemIds": ["abc", "def"],
            "StartPositionTicks": 600000000,
            "PlayCommand": "PlayNow",
            "MediaSourceId": "ms1",
            "AudioStreamIndex": 2,
            "SubtitleStreamIndex": 4
          }
        }
        """
        let expected = RemotePlayRequest(
            itemIDs: ["abc", "def"],
            startPosition: 60,
            command: .playNow,
            mediaSourceID: "ms1",
            audioStreamIndex: 2,
            subtitleStreamIndex: 4
        )
        #expect(SessionSocket.parseMessage(Data(json.utf8)) == .play(expected))
    }

    @Test func playWithoutAStartPositionMeansTheBeginning() {
        let json = #"{"MessageType":"Play","Data":{"ItemIds":["abc"],"PlayCommand":"PlayNow"}}"#
        #expect(SessionSocket.parseMessage(Data(json.utf8)) == .play(RemotePlayRequest(itemIDs: ["abc"], startPosition: 0)))
    }

    @Test(arguments: [("PlayNow", PlayCommand.playNow), ("PlayNext", PlayCommand.playNext), ("PlayLast", PlayCommand.playLast)])
    func parsesPlayCommand(wire: String, command: PlayCommand) {
        let json = #"{"MessageType":"Play","Data":{"ItemIds":["abc"],"PlayCommand":"\#(wire)"}}"#
        #expect(SessionSocket.parseMessage(Data(json.utf8)) == .play(RemotePlayRequest(itemIDs: ["abc"], command: command)))
    }

    @Test func ignoresPlayWithoutItemsOrWithAnUnknownCommand() {
        for data in [#"{"ItemIds":[],"PlayCommand":"PlayNow"}"#, #"{"ItemIds":["abc"],"PlayCommand":"PlaySomeday"}"#] {
            let json = #"{"MessageType":"Play","Data":\#(data)}"#
            #expect(SessionSocket.parseMessage(Data(json.utf8)) == .ignored)
        }
    }

    @Test func playStatePositionWritesTicks() {
        var state = RemotePlayState()
        state.position = 125
        #expect(state.positionTicks == 1_250_000_000)
        state.position = nil
        #expect(state.positionTicks == nil)
    }

    @Test func heartbeatsBeatTheServersTimeoutAndTheSocketsOwn() {
        #expect(SessionSocket.heartbeatInterval(serverSeconds: 60) == 30)
        #expect(SessionSocket.heartbeatInterval(serverSeconds: 5) == 10)
        let longest = SessionSocket.heartbeatInterval(serverSeconds: 3600)
        #expect(longest == 60)
        #expect(SessionSocket.silenceLimit(interval: longest) < SessionSocket.idleTimeout)
    }

    @Test func parsesSessionsSnapshot() throws {
        let json = """
        {
          "MessageType": "Sessions",
          "Data": [
            {
              "Id": "sess-tv",
              "UserId": "u1",
              "Client": "imbue",
              "DeviceId": "dev-tv-1",
              "DeviceName": "Living Room Apple TV",
              "SupportsMediaControl": true,
              "SupportsRemoteControl": true,
              "PlayableMediaTypes": ["Video"],
              "NowPlayingItem": {
                "Id": "item-42",
                "Name": "Severance",
                "Type": "Episode",
                "SeriesName": "Severance",
                "ParentIndexNumber": 2,
                "IndexNumber": 1,
                "RunTimeTicks": 30000000000
              },
              "PlayState": {
                "PositionTicks": 6000000000,
                "CanSeek": true,
                "IsPaused": false
              }
            }
          ]
        }
        """
        let parsed = SessionSocket.parseMessage(Data(json.utf8))
        guard case .sessions(let sessions) = parsed, let tv = sessions.first else {
            Issue.record("expected sessions event, got \(String(describing: parsed))")
            return
        }
        #expect(tv.id == "sess-tv")
        #expect(tv.displayName == "Living Room Apple TV")
        #expect(tv.isControllable)
        #expect(tv.isPlaying)
        #expect(!tv.isPaused)
        #expect(tv.position == 600)
        #expect(tv.duration == 3000)
        #expect(tv.nowPlayingItem?.id == "item-42")
    }

    @Test func parsesKeepAliveAndIgnoresUnknownMessages() {
        let force = #"{"MessageType":"ForceKeepAlive","Data":60}"#
        #expect(SessionSocket.parseMessage(Data(force.utf8)) == .forceKeepAlive(60))

        let keepAlive = #"{"MessageType":"KeepAlive"}"#
        #expect(SessionSocket.parseMessage(Data(keepAlive.utf8)) == .keepAlive)

        let unknown = #"{"MessageType":"LibraryChanged","Data":{}}"#
        #expect(SessionSocket.parseMessage(Data(unknown.utf8)) == .ignored)
    }

    @Test func parsesGeneralTrackCommands() {
        let audioJSON = #"{"MessageType":"GeneralCommand","Data":{"Name":"SetAudioStreamIndex","Arguments":{"Index":"2"}}}"#
        #expect(SessionSocket.parseMessage(Data(audioJSON.utf8)) == .generalCommand(.setAudioStreamIndex(2)))

        let subOffJSON = #"{"MessageType":"GeneralCommand","Data":{"Name":"SetSubtitleStreamIndex","Arguments":{"Index":"-1"}}}"#
        #expect(SessionSocket.parseMessage(Data(subOffJSON.utf8)) == .generalCommand(.setSubtitleStreamIndex(-1)))
    }

    @Test func encodesCapabilitiesInPascalCase() throws {
        let data = try JSON.encoder.encode(ClientCapabilities.videoReceiver)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(object?["SupportsMediaControl"] as? Bool == true)
        #expect(object?["SupportsPersistentIdentifier"] as? Bool == true)
        #expect(object?["PlayableMediaTypes"] as? [String] == ["Video"])
    }
}
