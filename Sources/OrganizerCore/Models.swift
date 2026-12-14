import Foundation

/// Where plugin presets are read from.
public enum SourceMode: String, CaseIterable, Codable, Sendable {
    /// `.fst` files you added to FL Studio's Effects folder (plus a `Default` folder, if present).
    case favorites
    /// Every effect FL Studio has scanned (`Plugin database/Installed/Effects`).
    case installed

    public var title: String { title(for: .effects) }

    public func title(for kind: PluginKind) -> String {
        switch self {
        case .favorites: return "My \(kind.folderName == "Effects" ? "Effects" : "Generators") folder"
        case .installed: return "All installed \(kind.title.lowercased())"
        }
    }
}

/// Why a plugin ended up in a folder.
public enum Basis: String, Codable, Sendable {
    case override   // your own edit
    case existing   // where it already sits in your Effects folders
    case known      // bundled list of known plugins
    case metadata   // FL Studio scan data or the plugin bundle itself
    case keyword    // guessed from the plugin's name
    case fallback   // nothing matched

    public var title: String {
        switch self {
        case .override: return "Your edit"
        case .existing: return "Your folders"
        case .known: return "Known plugin"
        case .metadata: return "Plugin metadata"
        case .keyword: return "Name match"
        case .fallback: return "Guess"
        }
    }
}

/// A preset file found in the plugin database.
public struct PluginEntry: Hashable, Sendable {
    public let name: String
    public let fst: URL
    /// Sibling files with the same name (`.nfo`, `.png`) that FL Studio shows with the preset.
    public let companions: [URL]
    public let vendor: String?
    public let pluginPath: String?
}

/// Where one plugin will be placed.
public struct Placement: Identifiable, Hashable, Sendable {
    public var id: String { entry.fst.path }
    public let entry: PluginEntry
    public var manufacturer: String
    public var categories: [String]
    public var manufacturerBasis: Basis
    public var categoryBasis: Basis
    /// Folders (relative to Effects) that already hold a copy, e.g. "By Category/EQ". "" is the Effects folder itself.
    public var currentFolders: [String] = []
    /// Projects that use this plugin (nil until usage has been scanned).
    public var projectCount: Int?
    /// Newest project that uses it.
    public var lastUsed: Date?
    /// Songs per music app.
    public var songsByDAW: [DAW: Int] = [:]
    /// The songs that use it, newest first.
    public var songs: [SongUse] = []
    /// Disk space of the plugin's own files in every format (nil until measured, or when shared).
    public var size: Int64?
    public var sizeMeasured = false
    /// Why there's no size, or what the size is shared with ("Built into FL Studio", "Not installed"…).
    public var sizeNote: String?
    /// The files measured, so a file shared by several plugins counts once in a total.
    public var sizeFiles: [String: Int64] = [:]
    /// Formats installed on this Mac (filled in with the size).
    public var formats: Set<PluginFormat> = []
}

/// A plugin format, from its file extension.
public enum PluginFormat: String, CaseIterable, Hashable, Sendable {
    case vst3 = "VST3", au = "AU", vst = "VST", clap = "CLAP", aax = "AAX", builtIn = "FL Studio"

    public init?(fileExtension ext: String) {
        switch ext.lowercased() {
        case "vst3": self = .vst3
        case "component": self = .au
        case "vst": self = .vst
        case "clap": self = .clap
        case "aaxplugin": self = .aax
        default: return nil
        }
    }
}

/// A folder inside FL Studio's Effects folder, for showing the current layout.
public struct FolderNode: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let name: String
    /// Relative to Effects, e.g. "By Category/EQ".
    public let path: String
    public let presetCount: Int
    public var children: [FolderNode]?
}

/// A user correction for one plugin, keyed by plugin name.
public struct Override: Codable, Hashable, Sendable {
    public var categories: [String]?
    public var manufacturer: String?
    public init(categories: [String]? = nil, manufacturer: String? = nil) {
        self.categories = categories
        self.manufacturer = manufacturer
    }
}

public struct OrganizerOptions: Sendable {
    public var databaseURL: URL
    /// Effects or instruments (FL Studio's "Generators").
    public var kind: PluginKind = .effects
    public var source: SourceMode
    /// Lowercased names of newly installed plugins to list alongside the ones in your folders.
    public var newNames: Set<String> = []
    public var moveOriginalsToDefault: Bool
    public var overwrite: Bool
    public var overrides: [String: Override]
    /// Names of the two folders the presets are grouped into.
    public var categoryFolderName: String
    public var manufacturerFolderName: String

    public static let defaultCategoryFolderName = "By Category"
    public static let defaultManufacturerFolderName = "By Manufacturer"

    public init(databaseURL: URL,
                source: SourceMode = .favorites,
                moveOriginalsToDefault: Bool = false,
                overwrite: Bool = false,
                overrides: [String: Override] = [:],
                categoryFolderName: String = OrganizerOptions.defaultCategoryFolderName,
                manufacturerFolderName: String = OrganizerOptions.defaultManufacturerFolderName) {
        self.databaseURL = databaseURL
        self.categoryFolderName = categoryFolderName
        self.manufacturerFolderName = manufacturerFolderName
        self.source = source
        self.moveOriginalsToDefault = moveOriginalsToDefault
        self.overwrite = overwrite
        self.overrides = overrides
    }

    /// The folder being organized: Plugin database/Effects, or Plugin database/Generators for instruments.
    public var effectsURL: URL { databaseURL.appendingPathComponent(kind.folderName, isDirectory: true) }
    /// FL Studio's scan of installed plugins of this kind.
    public var installedEffectsURL: URL {
        databaseURL.appendingPathComponent("Installed/\(kind.folderName)", isDirectory: true)
    }
}

public struct RunReport: Sendable {
    public var copied = 0
    public var skipped = 0
    public var moved = 0
    public var removed = 0
    public var messages: [String] = []

    public var summary: String {
        var parts: [String] = []
        if copied > 0 { parts.append("\(copied) files copied") }
        if skipped > 0 { parts.append("\(skipped) already there") }
        if moved > 0 { parts.append("\(moved) originals moved") }
        if removed > 0 { parts.append("\(removed) files removed") }
        return parts.isEmpty ? "Nothing to do" : parts.joined(separator: ", ")
    }
}

public enum OrganizerError: LocalizedError {
    case databaseNotFound(URL)
    case noPresets(URL)
    case nothingToUndo

    public var errorDescription: String? {
        switch self {
        case .databaseNotFound(let url):
            return "FL Studio's plugin database wasn't found at \(url.path). Choose the \"Plugin database\" folder."
        case .noPresets(let url):
            return "No .fst presets in \(url.path). Add effects to FL Studio's Effects folder (plugin manager: Favorite), or use \"All installed effects\"."
        case .nothingToUndo:
            return "There is no previous run to undo."
        }
    }
}
