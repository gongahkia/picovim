import Foundation

/// macOS opens an accent menu when a letter key is held, so holding `j`
/// moves one line and stops. PicoVim sets `ApplePressAndHoldEnabled` in its
/// own process's argument domain, which outranks the global setting and is
/// never written to disk, so other apps and the user's defaults are untouched.
package enum PressAndHold {
    private static let key = "ApplePressAndHoldEnabled"

    package static func apply(holdToRepeat: Bool, defaults: UserDefaults = .standard) {
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments[key] = !holdToRepeat
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    /// Whether held letter keys currently open the accent menu.
    package static func accentMenu(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
    }
}
