import Foundation
import PicoVimMac
import Testing

struct PressAndHoldTests {
    @Test func holdToRepeatOutranksAStoredSettingWithoutWritingIt() throws {
        let suite = "picovim.tests.press-and-hold.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // As if the user's own defaults asked for the accent menu.
        defaults.set(true, forKey: "ApplePressAndHoldEnabled")
        #expect(PressAndHold.accentMenu(defaults))
        PressAndHold.apply(holdToRepeat: true, defaults: defaults)
        #expect(!PressAndHold.accentMenu(defaults))
        // The stored value is untouched; only this process's view changed.
        #expect(defaults.persistentDomain(forName: suite)?["ApplePressAndHoldEnabled"] as? Bool == true)
        PressAndHold.apply(holdToRepeat: false, defaults: defaults)
        #expect(PressAndHold.accentMenu(defaults))
    }
}
