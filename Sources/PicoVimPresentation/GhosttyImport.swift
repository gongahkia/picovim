import Foundation

/// Reads the appearance settings a Ghostty user expects to carry over: font,
/// size, weight, padding, opacity, blur and the theme's background. Only
/// reads files. Unknown keys and malformed lines are ignored.
package struct GhosttyImport: Equatable, Sendable {
    package var fontName: String?
    package var fontSize: Double?
    package var fontWeight: Preferences.FontWeight?
    package var padding: Double?
    package var opacity: Double?
    package var blur: Bool?
    package var background: String?
    package var theme: String?
    package var optionKey: Preferences.OptionKey?

    package init() {}

    /// The usual configuration locations, newest convention first.
    package static func configurationFiles(home: URL) -> [URL] {
        [
            home.appendingPathComponent(".config/ghostty/config"),
            home.appendingPathComponent(".config/ghostty/config.ghostty"),
            home.appendingPathComponent("Library/Application Support/com.mitchellh.ghostty/config"),
            home.appendingPathComponent("Library/Application Support/com.mitchellh.ghostty/config.ghostty"),
        ]
    }

    package static func themeDirectories(home: URL) -> [URL] {
        [
            home.appendingPathComponent(".config/ghostty/themes"),
            home.appendingPathComponent("Library/Application Support/com.mitchellh.ghostty/themes"),
            URL(fileURLWithPath: "/Applications/Ghostty.app/Contents/Resources/ghostty/themes"),
            home.appendingPathComponent("Applications/Ghostty.app/Contents/Resources/ghostty/themes"),
        ]
    }

    /// Splits `key = value` lines. Later lines win, as in Ghostty.
    package static func entries(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#"), let equals = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<equals].trimmingCharacters(in: .whitespaces)
            var value = trimmed[trimmed.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
            }
            if !key.isEmpty { result[key] = value }
        }
        return result
    }

    package init(configuration text: String, theme: (String) -> String? = { _ in nil }) {
        let values = Self.entries(text)
        if let family = values["font-family"], !family.isEmpty { fontName = family }
        if let size = values["font-size"].flatMap(Double.init), Preferences.fontSizes.contains(size) {
            fontSize = size
        }
        if let style = values["font-style"]?.lowercased() {
            fontWeight =
                switch style {
                case _ where style.contains("semibold") || style.contains("semi bold"): .semibold
                case _ where style.contains("medium"): .medium
                case _ where style.contains("light"): .light
                case _ where style.contains("bold"): .bold
                default: .regular
                }
        }
        // Ghostty accepts "4" or "4,8". Use the first value for every side.
        if let raw = values["window-padding-x"] ?? values["window-padding-y"],
            let first = raw.split(separator: ",").first.flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }),
            Preferences.paddings.contains(first)
        {
            padding = first
        }
        if let value = values["background-opacity"].flatMap(Double.init) {
            opacity = min(max(value, Preferences.opacities.lowerBound), 1)
        }
        if let value = values["macos-option-as-alt"]?.lowercased() {
            optionKey =
                switch value {
                case "true": .both
                case "left": .left
                case "right": .right
                default: .off
                }
        }
        if let value = values["background-blur"] ?? values["background-blur-radius"] {
            blur = !["false", "0"].contains(value.lowercased())
        }
        // An explicit background wins over the theme's.
        if let name = values["theme"], !name.isEmpty {
            // "light:A,dark:B" pairs: take the dark theme, as an editor usually runs dark.
            let pairs = name.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let dark = pairs.first { $0.hasPrefix("dark:") }.map { String($0.dropFirst(5)) }
            let chosen = dark ?? pairs.first.map { $0.hasPrefix("light:") ? String($0.dropFirst(6)) : $0 } ?? name
            self.theme = chosen
            if let file = theme(chosen), let color = Self.entries(file)["background"], Preferences.rgb(color) != nil {
                background = Self.normalized(color)
            }
        }
        if let color = values["background"], Preferences.rgb(color) != nil { background = Self.normalized(color) }
    }

    /// Reads the first configuration file found under `home`.
    package static func load(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> GhosttyImport? {
        guard
            let file = configurationFiles(home: home).first(where: { FileManager.default.fileExists(atPath: $0.path) }),
            let text = try? String(contentsOf: file, encoding: .utf8)
        else { return nil }
        return GhosttyImport(configuration: text) { name in
            // A theme name is a file name. Refuse anything that could leave the folder.
            guard !name.contains("/"), !name.hasPrefix(".") else { return nil }
            for folder in themeDirectories(home: home) {
                if let text = try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) {
                    return text
                }
            }
            return nil
        }
    }

    package var isEmpty: Bool { self == GhosttyImport() }

    /// Applies only what Ghostty set.
    package func apply(to preferences: inout Preferences) {
        if let fontName { preferences.fontName = fontName }
        if let fontSize { preferences.fontSize = fontSize }
        if let fontWeight { preferences.fontWeight = fontWeight }
        if let padding { preferences.padding = padding }
        if let opacity { preferences.opacity = opacity }
        if let blur { preferences.blur = blur }
        if let background { preferences.background = background }
        if let optionKey { preferences.optionKey = optionKey }
    }

    /// A set font, opacity or background means the user chose an appearance.
    private static let appearanceKeys = ["FontName", "FontSize", "FontWeight", "Padding", "Opacity", "Background"]
    static let sourceKey = "AppearanceSource"

    fileprivate static func shouldAdopt(_ defaults: UserDefaults) -> Bool {
        defaults.object(forKey: sourceKey) == nil && appearanceKeys.allSatisfy { defaults.object(forKey: $0) == nil }
    }

    private static func normalized(_ color: String) -> String {
        let hex = color.trimmingCharacters(in: .whitespaces)
        return (hex.hasPrefix("#") ? hex : "#" + hex).lowercased()
    }
}

extension Preferences {
    /// On the first launch with no saved appearance, takes Ghostty's font,
    /// opacity, padding, theme background and Option key, then saves them.
    /// It runs once: afterwards Settings ▸ Import from Ghostty repeats it.
    /// Returns true when preferences were written from Ghostty.
    @discardableResult
    package mutating func adoptGhosttyOnce(defaults: UserDefaults, import imported: GhosttyImport?) -> Bool {
        guard GhosttyImport.shouldAdopt(defaults) else { return false }
        guard let imported, !imported.isEmpty else {
            defaults.set("defaults", forKey: GhosttyImport.sourceKey)
            return false
        }
        imported.apply(to: &self)
        save(to: defaults)
        defaults.set("ghostty", forKey: GhosttyImport.sourceKey)
        return true
    }
}
