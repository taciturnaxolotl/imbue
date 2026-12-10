import Foundation
import Testing
@testable import PlayerKit

@Suite struct PlayerSettingsTests {
    @Test func keepsSavedValuesWhenANewSettingAppears() throws {
        let defaults = try #require(UserDefaults(suiteName: "PlayerSettingsTests"))
        defer { defaults.removePersistentDomain(forName: "PlayerSettingsTests") }
        defaults.set(Data(#"{"losslessAudio":true,"subtitleScale":1.5}"#.utf8), forKey: "playerSettings")
        let settings = PlayerSettings.load(from: defaults)
        #expect(settings.losslessAudio)
        #expect(settings.subtitleScale == 1.5)
        #expect(settings.segmentSkipping == .ask)
    }
}
