import Foundation

public enum Organizer {
    public static let defaultFolder = "Default"
    static let manifestName = ".fl-plugin-organizer.json"

    // MARK: Locations

    /// FL Studio's plugin database, e.g. ~/Documents/Image-Line/FL Studio/Presets/Plugin database.
    public static func defaultDatabaseURL() -> URL? {
        let fm = FileManager.default
        let imageLine = fm.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Image-Line")
        let preferred = imageLine.appendingPathComponent("FL Studio/Presets/Plugin database")
        if fm.fileExists(atPath: preferred.path) { return preferred }
        let others = (try? fm.contentsOfDirectory(at: imageLine, includingPropertiesForKeys: nil)) ?? []
        return others
            .map { $0.appendingPathComponent("Presets/Plugin database") }
            .filter { fm.fileExists(atPath: $0.path) }
            .sorted { $0.path > $1.path }
            .first
    }

    /// Where your corrections are saved; shared by the app and the CLI.
    public static var overridesURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("FL Plugin Organizer/overrides.json")
    }

    public static func loadOverrides(from url: URL = overridesURL) -> [String: Override] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Override].self, from: data)) ?? [:]
    }

    public static func saveOverrides(_ overrides: [String: Override], to url: URL = overridesURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(overrides).write(to: url, options: .atomic)
    }

    // MARK: Scan

    public static func scan(_ options: OrganizerOptions) throws -> [Placement] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: options.effectsURL.path) else {
            throw OrganizerError.databaseNotFound(options.databaseURL)
        }
        let index = ScanIndex(installedEffects: options.installedEffectsURL)
        let entries = findEntries(options, index: index)
        if entries.isEmpty {
            throw OrganizerError.noPresets(options.source == .favorites ? options.effectsURL : options.installedEffectsURL)
        }
        let overrides = Dictionary(options.overrides.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        let layout = ExistingLayout(options)
        // Classifying reads each plugin's bundle, so do it in parallel.
        var results = [Placement?](repeating: nil, count: entries.count)
        results.withUnsafeMutableBufferPointer { slots in
            let slots = slots
            DispatchQueue.concurrentPerform(iterations: entries.count) { i in
                var p = classify(entries[i], index: index, overrides: overrides, layout: layout, kind: options.kind)
                p.currentFolders = layout.folders[entries[i].name.lowercased()] ?? []
                slots[i] = p
            }
        }
        return results.compactMap { $0 }
        .sorted { $0.entry.name.localizedCaseInsensitiveCompare($1.entry.name) == .orderedAscending }
    }

    /// Where each preset already sits inside the Effects folder.
    struct ExistingLayout {
        /// Lowercased plugin name -> folders holding it, relative to Effects ("" = Effects itself).
        var folders: [String: [String]] = [:]
        var categories: [String: [String]] = [:]
        var manufacturer: [String: String] = [:]

        init(_ options: OrganizerOptions) {
            let effects = options.effectsURL.standardizedFileURL
            let base = effects.path.hasSuffix("/") ? effects.path : effects.path + "/"
            guard let walker = FileManager.default.enumerator(at: effects, includingPropertiesForKeys: nil) else { return }
            for case let url as URL in walker where url.pathExtension.lowercased() == "fst" {
                let dir = url.deletingLastPathComponent().standardizedFileURL.path
                let rel = dir.hasPrefix(base) ? String(dir.dropFirst(base.count)) : ""
                let key = url.deletingPathExtension().lastPathComponent.lowercased()
                if !(folders[key]?.contains(rel) ?? false) { folders[key, default: []].append(rel) }
                let parts = rel.split(separator: "/").map(String.init)
                guard parts.count >= 2 else { continue }
                if parts[0] == options.categoryFolderName {
                    if !(categories[key]?.contains(parts[1]) ?? false) { categories[key, default: []].append(parts[1]) }
                } else if parts[0] == options.manufacturerFolderName {
                    manufacturer[key] = manufacturer[key] ?? parts[1]
                }
            }
        }
    }

    /// The folders currently inside Effects, two levels deep, with preset counts.
    public static func folderTree(effects: URL) -> [FolderNode] {
        let fm = FileManager.default
        func fstCount(_ dir: URL) -> Int {
            guard let walker = fm.enumerator(at: dir, includingPropertiesForKeys: nil) else { return 0 }
            var n = 0
            for case let url as URL in walker where url.pathExtension.lowercased() == "fst" { n += 1 }
            return n
        }
        func subfolders(_ dir: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                          options: [.skipsHiddenFiles])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
        }
        return subfolders(effects).map { top in
            let kids = subfolders(top).map {
                FolderNode(name: $0.lastPathComponent, path: "\(top.lastPathComponent)/\($0.lastPathComponent)",
                           presetCount: fstCount($0), children: nil)
            }
            return FolderNode(name: top.lastPathComponent, path: top.lastPathComponent,
                              presetCount: fstCount(top), children: kids.isEmpty ? nil : kids)
        }
    }

    static func findEntries(_ options: OrganizerOptions, index: ScanIndex) -> [PluginEntry] {
        var dirs: [URL]
        // First format wins when a plugin exists in several.
        let installedDirs = ["VST3", "CLAP", "VST", "AudioUnit", "Fruity", "New"]
            .map { options.installedEffectsURL.appendingPathComponent($0) }
        switch options.source {
        case .favorites:
            // Loose presets first, then Default, then everything already sorted into folders.
            dirs = [options.effectsURL, options.effectsURL.appendingPathComponent(defaultFolder)]
            if let walker = FileManager.default.enumerator(at: options.effectsURL, includingPropertiesForKeys: [.isDirectoryKey],
                                                           options: [.skipsHiddenFiles]) {
                var nested: [URL] = []
                for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    nested.append(url)
                }
                dirs += nested.sorted { $0.path < $1.path }
            }
        case .installed:
            dirs = installedDirs
        }
        let ownDirs = dirs.count
        if options.source == .favorites && !options.newNames.isEmpty { dirs += installedDirs }
        var seen = Set<String>()
        var out: [PluginEntry] = []
        let fm = FileManager.default
        for (n, dir) in dirs.enumerated() {
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for fst in files.sorted(by: { $0.path < $1.path }) where fst.pathExtension.lowercased() == "fst" {
                let stem = fst.deletingPathExtension().lastPathComponent
                // Past your own folders, only the newly installed plugins are wanted.
                guard n < ownDirs || options.newNames.contains(stem.lowercased()) else { continue }
                guard seen.insert(stem.lowercased()).inserted else { continue }
                let companions = ["nfo", "png"]
                    .map { dir.appendingPathComponent(stem).appendingPathExtension($0) }
                    .filter { fm.fileExists(atPath: $0.path) }
                let strings = FST.strings(fst)
                var path = FST.pluginPath(in: strings)
                var vendor: String?
                if let nfo = companions.first(where: { $0.pathExtension == "nfo" }) {
                    let info = NFO.parse(nfo)
                    vendor = info["ps_file_vendorname_0"]
                    path = path ?? info["ps_file_filename_0"]
                }
                if vendor == nil, let path { vendor = index.vendorByFile[ScanIndex.fileKey(path)] }
                vendor = vendor ?? index.vendorByName[stem.lowercased()] ?? FST.embeddedVendor(in: strings, pluginName: stem)
                path = path ?? index.fileByName[stem.lowercased()]
                out.append(PluginEntry(name: stem, fst: fst, companions: companions, vendor: vendor, pluginPath: path))
            }
        }
        return out
    }

    static func classify(_ entry: PluginEntry, index: ScanIndex, overrides: [String: Override],
                         layout: ExistingLayout? = nil, kind: PluginKind = .effects) -> Placement {
        let key = entry.name.lowercased()
        let base = Classifier.baseName(entry.name).lowercased()
        let override = overrides[key] ?? overrides[base]
        let known: (manufacturer: String?, categories: [String]?)? = kind == .effects
            ? Classifier.known(entry.name).map { ($0.manufacturer, $0.categories) }
            : InstrumentCategories.known(entry.name).map { ($0.manufacturer, $0.categories) }

        var manufacturer = "Unknown"
        var mBasis = Basis.fallback
        if let m = override?.manufacturer, !m.isEmpty {
            manufacturer = m; mBasis = .override
        } else if let m = layout?.manufacturer[key] {
            manufacturer = m; mBasis = .existing
        } else if let m = known?.manufacturer, !m.isEmpty {
            manufacturer = m; mBasis = .known
        } else if let v = entry.vendor, !v.isEmpty {
            manufacturer = Classifier.normalizeVendor(v); mBasis = .metadata
        } else if let v = Classifier.vendorFromName(entry.name) {
            manufacturer = v; mBasis = .keyword
        }

        var categories: [String] = []
        var cBasis = Basis.fallback
        if let c = override?.categories, !c.isEmpty {
            categories = c; cBasis = .override
        } else if let c = layout?.categories[key], !c.isEmpty {
            categories = c; cBasis = .existing
        } else if let c = known?.categories, !c.isEmpty {
            categories = c; cBasis = .known
        } else if let path = entry.pluginPath, path.hasPrefix("/"),
                  case let c = Classifier.metadataCategories(bundlePath: path, kind: kind), !c.isEmpty {
            categories = c; cBasis = .metadata
        } else if let c = kind == .effects ? Classifier.keywordCategories(for: entry.name)
                    : InstrumentCategories.keywordCategories(for: entry.name) {
            categories = c; cBasis = .keyword
        } else {
            categories = [kind.fallbackCategory]
        }
        return Placement(entry: entry, manufacturer: manufacturer, categories: categories,
                         manufacturerBasis: mBasis, categoryBasis: cBasis)
    }

    // MARK: Apply / undo

    /// What one run changed, so it can be undone on its own.
    struct Run: Codable {
        var created: [String] = []          // paths relative to Effects
        var moved: [[String]] = []          // [from, to], relative to Effects
        var date: Date?
    }

    /// Versions before 1.3 kept every run in one list (`created` and `moved`). That list can only be undone as a
    /// whole, after all newer runs.
    struct Manifest: Codable {
        var version = 2
        var created: [String] = []
        var moved: [[String]] = []
        var runs: [Run]?

        var last: Run? {
            if let run = runs?.last { return run }
            return created.isEmpty && moved.isEmpty ? nil : Run(created: created, moved: moved)
        }

        mutating func removeLast() {
            if runs?.isEmpty == false { runs?.removeLast() } else { created = []; moved = [] }
        }
    }

    /// What Undo would take back.
    public struct UndoInfo: Sendable {
        public let copies: Int
        public let moved: Int
        /// nil for runs made before version 1.3, which can only be undone all together.
        public let date: Date?

        /// Plain words for the confirmation in the app and the CLI.
        public var explanation: String {
            let files = copies == 1 ? "1 copied file" : "\(copies) copied files"
            var text: String
            if let date {
                text = "This removes the \(files) added on \(date.formatted(date: .abbreviated, time: .shortened)). Earlier runs stay."
            } else {
                text = "This removes all \(files) added before version 1.3, because older versions didn't record runs separately."
            }
            if moved > 0 { text += " Presets moved to “Default” go back to where they were." }
            return text + " Your original presets and plugins aren't touched."
        }
    }

    /// The folders a plugin belongs in, relative to Effects, spelled the way `apply` makes them.
    public static func targets(_ p: Placement, options: OrganizerOptions) -> [String] {
        let catRoot = Classifier.folderName(options.categoryFolderName)
        let makerRoot = Classifier.folderName(options.manufacturerFolderName)
        return p.categories.map { "\(catRoot)/\(Classifier.folderName($0))" }
            + ["\(makerRoot)/\(Classifier.folderName(p.manufacturer))"]
    }

    /// Puts an edited plugin in its new folders, then removes its copies from the `stale` ones. In that order,
    /// because a stale copy can be the only one there is to copy from; if copying fails, nothing is removed.
    /// Returns the files that `trash` couldn't remove.
    public static func refile(_ p: Placement, stale: [String], options: OrganizerOptions,
                              trash: ([URL]) -> [URL] = { let r = Remover.trash($0); return r.needsAdmin + r.failed.map(\.0) })
        throws -> (report: RunReport, notRemoved: [URL]) {
        // Not recorded for Undo when it replaces copies: undoing would take the new ones without restoring the old.
        let report = try apply([p], options: options, record: stale.isEmpty)
        guard !stale.isEmpty else { return (report, []) }
        return (report, trash(Remover.presetFiles(for: p, effects: options.effectsURL, only: stale)))
    }

    private static func sameFile(_ a: URL, _ b: URL) -> Bool {
        if a.standardizedFileURL.path == b.standardizedFileURL.path { return true }
        let key: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        guard let x = try? a.resourceValues(forKeys: key).fileResourceIdentifier,
              let y = try? b.resourceValues(forKeys: key).fileResourceIdentifier else { return false }
        return x.isEqual(y)
    }

    /// Copies each preset into `By Category/<category>` and `By Manufacturer/<maker>`.
    /// Never deletes anything; existing files are kept unless `overwrite` is set.
    public static func apply(_ placements: [Placement], options: OrganizerOptions, record: Bool = true) throws -> RunReport {
        let fm = FileManager.default
        let effects = options.effectsURL
        var created = Set<String>()
        var moved: [[String]] = []
        var report = RunReport()
        func saveRun() throws {
            guard record, !created.isEmpty || !moved.isEmpty else { return }
            var manifest = readManifest(effects) ?? Manifest()
            manifest.version = 2
            manifest.runs = (manifest.runs ?? []) + [Run(created: created.sorted(), moved: moved, date: Date())]
            try writeManifest(manifest, effects)
        }
        // If it stops halfway, what was done so far can still be undone.
        var finished = false
        defer { if !finished { try? saveRun() } }

        for p in placements {
            for folder in targets(p, options: options) {
                let dir = effects.appendingPathComponent(folder, isDirectory: true)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                for file in [p.entry.fst] + p.entry.companions {
                    let dest = dir.appendingPathComponent(file.lastPathComponent)
                    let rel = "\(folder)/\(file.lastPathComponent)"
                    if fm.fileExists(atPath: dest.path) {
                        // A plugin's only copy can be the very file to replace.
                        guard options.overwrite, !sameFile(file, dest) else { report.skipped += 1; continue }
                        // Copy first, then swap, so the old file is never gone without a new one.
                        let temp = dir.appendingPathComponent(".\(UUID().uuidString).tmp")
                        do {
                            try fm.copyItem(at: file, to: temp)
                            _ = try fm.replaceItemAt(dest, withItemAt: temp)
                        } catch {
                            try? fm.removeItem(at: temp)
                            throw error
                        }
                    } else {
                        try fm.copyItem(at: file, to: dest)
                        created.insert(rel)
                    }
                    report.copied += 1
                }
            }
        }

        if options.moveOriginalsToDefault && options.source == .favorites {
            let defaultDir = effects.appendingPathComponent(defaultFolder, isDirectory: true)
            try fm.createDirectory(at: defaultDir, withIntermediateDirectories: true)
            for p in placements where p.entry.fst.deletingLastPathComponent().standardizedFileURL == effects.standardizedFileURL {
                for file in [p.entry.fst] + p.entry.companions {
                    let dest = defaultDir.appendingPathComponent(file.lastPathComponent)
                    if fm.fileExists(atPath: dest.path) {
                        report.messages.append("Kept \(file.lastPathComponent) in place: Default already has one.")
                        continue
                    }
                    try fm.moveItem(at: file, to: dest)
                    moved.append([file.lastPathComponent, "\(defaultFolder)/\(file.lastPathComponent)"])
                    report.moved += 1
                }
            }
        }

        finished = true
        try saveRun()
        return report
    }

    public static func canUndo(databaseURL: URL, kind: PluginKind = .effects) -> Bool {
        undoInfo(databaseURL: databaseURL, kind: kind) != nil
    }

    public static func undoInfo(databaseURL: URL, kind: PluginKind = .effects) -> UndoInfo? {
        readManifest(databaseURL.appendingPathComponent(kind.folderName))?.last.map {
            UndoInfo(copies: $0.created.count, moved: $0.moved.count, date: $0.date)
        }
    }

    /// Takes back the last run: removes only the files it created and moves originals back. Earlier runs stay.
    public static func undo(databaseURL: URL, kind: PluginKind = .effects) throws -> RunReport {
        let fm = FileManager.default
        let effects = databaseURL.appendingPathComponent(kind.folderName, isDirectory: true)
        guard var manifest = readManifest(effects), let run = manifest.last else { throw OrganizerError.nothingToUndo }
        var report = RunReport()
        for rel in run.created {
            let url = effects.appendingPathComponent(rel)
            if fm.fileExists(atPath: url.path) {
                try fm.removeItem(at: url)
                report.removed += 1
            }
        }
        for pair in run.moved where pair.count == 2 {
            let from = effects.appendingPathComponent(pair[1])
            let to = effects.appendingPathComponent(pair[0])
            if fm.fileExists(atPath: from.path) && !fm.fileExists(atPath: to.path) {
                try fm.moveItem(at: from, to: to)
                report.moved += 1
            }
        }
        // Remove folders emptied by the undo, walking up toward Effects. Your own empty folders are left alone.
        var dirs = Set(run.created.map { ($0 as NSString).deletingLastPathComponent })
        if !run.moved.isEmpty { dirs.insert(defaultFolder) }
        for dir in dirs.sorted(by: { $0.count > $1.count }) {
            var rel = dir
            while !rel.isEmpty {
                let url = effects.appendingPathComponent(rel)
                let rest = ((try? fm.contentsOfDirectory(atPath: url.path)) ?? ["?"]).filter { $0 != ".DS_Store" }
                guard rest.isEmpty else { break }
                try? fm.removeItem(at: url)
                rel = (rel as NSString).deletingLastPathComponent
            }
        }
        manifest.removeLast()
        if manifest.last == nil {
            try? fm.removeItem(at: effects.appendingPathComponent(manifestName))
        } else {
            try writeManifest(manifest, effects)
        }
        return report
    }

    static func readManifest(_ effects: URL) -> Manifest? {
        guard let data = try? Data(contentsOf: effects.appendingPathComponent(manifestName)) else { return nil }
        return try? JSONDecoder().decode(Manifest.self, from: data)
    }

    static func writeManifest(_ manifest: Manifest, _ effects: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(manifest).write(to: effects.appendingPathComponent(manifestName), options: .atomic)
    }

    /// Deletes folders that hold nothing but Finder's .DS_Store.
    static func pruneEmptyFolders(_ dir: URL) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        for item in items where (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            pruneEmptyFolders(item)
        }
        let rest = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0 != ".DS_Store" }
        if rest.isEmpty { try? fm.removeItem(at: dir) }
    }
}
