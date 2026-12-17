import Foundation
import Testing
@testable import ServerKit

@Suite struct ServerIdentityTests {
    @Test func itemsCarryTheirServer() throws {
        let json = #"""
        { "Id": "m1", "ServerId": "srv", "Name": "Howl's Moving Castle", "Type": "Movie",
          "DateCreated": "2026-09-17T10:20:30.1234567Z",
          "UserData": { "Played": false, "LastPlayedDate": "2026-12-01T08:00:00.0000000Z" } }
        """#
        let item = try JSON.decoder.decode(Item.self, from: Data(json.utf8))
        #expect(item.serverID == "srv")
        #expect(item.ref == ItemRef(serverID: "srv", id: "m1"))
        #expect(item.dateCreated != nil)
        #expect(item.userData?.lastPlayedDate != nil)
    }

    @Test func aSeriesStubKeepsTheEpisodesServer() throws {
        let json = #"{ "Id": "e1", "ServerId": "srv", "Name": "Pilot", "Type": "Episode", "SeriesId": "s1", "SeriesName": "Show" }"#
        let episode = try JSON.decoder.decode(Item.self, from: Data(json.utf8))
        #expect(episode.series?.ref == ItemRef(serverID: "srv", id: "s1"))
    }

    @Test func aSessionSavedBeforeServerIDsStillLoads() throws {
        let saved = #"""
        { "server": "http://prattle:8096", "serverName": "prattle", "user": { "id": "u1", "name": "kieran" },
          "accessToken": "t", "device": { "client": "imbue", "device": "TV", "deviceID": "d", "version": "1" } }
        """#
        let session = try JSONDecoder().decode(Session.self, from: Data(saved.utf8))
        #expect(session.serverID == nil)
        #expect(session.user.name == "kieran")
    }
}
