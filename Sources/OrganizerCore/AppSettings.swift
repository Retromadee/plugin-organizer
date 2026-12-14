import Foundation

/// The app's saved settings that the CLI follows too, so both give the same result. Read only.
public struct AppSettings: Sendable {
    public static let domain = "io.github.retromadee.fl-plugin-organizer"

    public var categoryFolderName: String
    public var manufacturerFolderName: String
    /// Plugin names the app has already seen, by folder name; nil until the app has looked once.
    public var knownPlugins: [String: Set<String>]

    public init(_ values: [String: Any]) {
        func name(_ key: String, _ fallback: String) -> String {
            let v = (values[key] as? String ?? "").trimmingCharacters(in: .whitespaces)
            return v.isEmpty ? fallback : Classifier.folderName(v)
        }
        categoryFolderName = name("categoryFolderName", OrganizerOptions.defaultCategoryFolderName)
        manufacturerFolderName = name("manufacturerFolderName", OrganizerOptions.defaultManufacturerFolderName)
        knownPlugins = [:]
        for kind in PluginKind.allCases {
            if let names = values[Self.knownKey(kind)] as? [String] { knownPlugins[kind.folderName] = Set(names) }
        }
    }

    public static func load() -> AppSettings {
        AppSettings(UserDefaults.standard.persistentDomain(forName: domain) ?? [:])
    }

    public static func knownKey(_ kind: PluginKind) -> String { "knownPlugins.\(kind.folderName)" }
}

extension Organizer {
    /// The plugins with these names (capitals don't matter), and the names that matched nothing.
    public static func select(_ names: [String], from placements: [Placement]) -> (found: [Placement], unknown: [String]) {
        let wanted = Set(names.map { $0.lowercased() })
        let found = placements.filter { wanted.contains($0.entry.name.lowercased()) }
        let have = Set(found.map { $0.entry.name.lowercased() })
        return (found, names.filter { !have.contains($0.lowercased()) })
    }
}
