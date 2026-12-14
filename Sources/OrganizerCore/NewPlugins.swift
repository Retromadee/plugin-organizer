import Foundation

/// Finds plugins installed since the last look.
///
/// Most people keep only some of their installed plugins in the Effects folder, so "installed but not in a
/// folder" isn't the same as new. A plugin is new when its name wasn't there before, or when FL Studio itself
/// lists it under Installed/…/New. It stays new until it's put in a folder or dismissed.
public enum NewPlugins {
    public struct Result: Sendable, Equatable {
        /// Lowercased names of plugins FL Studio has scanned that are new.
        public var new: Set<String>
        /// Lowercased names seen so far; save this and pass it in next time.
        public var known: Set<String>
    }

    public static func find(_ options: OrganizerOptions, known: Set<String>?) -> Result {
        let installed = presetNames(in: options.installedEffectsURL)
        let placed = presetNames(in: options.effectsURL)
        let flaggedByFL = presetNames(in: options.installedEffectsURL.appendingPathComponent("New"))
        // First look: everything already there is old news, except what FL Studio marks as new.
        // (An empty list means the last look was before FL Studio's first scan, so this is still the first look.)
        var seen = (known?.isEmpty == false ? known : nil) ?? installed.subtracting(flaggedByFL)
        // Once it's in a folder it has been dealt with, even if it's taken out again later.
        seen.formUnion(installed.intersection(placed))
        return Result(new: installed.subtracting(seen), known: seen)
    }

    static func presetNames(in dir: URL) -> Set<String> {
        guard let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { return [] }
        var out = Set<String>()
        for case let url as URL in walker where url.pathExtension.lowercased() == "fst" {
            let name = url.deletingPathExtension().lastPathComponent.lowercased()
            if !name.isEmpty { out.insert(name) }
        }
        return out
    }

    /// Plugins on this Mac that were added after FL Studio last scanned, so it doesn't list them yet.
    /// Updates of plugins FL Studio already knows are left out.
    public static func notScannedYet(databaseURL: URL) -> [String] {
        notScannedYet(databaseURL: databaseURL, bundles: Remover.installedBundles(includeAAX: false))
    }

    static func notScannedYet(databaseURL: URL, bundles: [URL]) -> [String] {
        let roots = PluginKind.allCases.map { databaseURL.appendingPathComponent("Installed/\($0.folderName)") }
        guard let lastScan = roots.compactMap(lastScan(in:)).max() else { return [] }
        let recent = bundles.filter { url in
            guard let format = PluginFormat(fileExtension: url.pathExtension), format != .builtIn,
                  let v = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey]),
                  let added = v.addedToDirectoryDate ?? v.creationDate else { return false }
            return added > lastScan
        }
        guard !recent.isEmpty else { return [] }

        var files = Set<String>(), names = Set<String>()
        for root in roots {
            for (name, ids) in ScanIndex.identifiers(installedEffects: root) {
                names.insert(Remover.squash(name))
                files.formUnion(ids.files)
            }
        }
        // An Audio Unit is listed by the name it registers, not by its file name.
        var auNames: [URL: [String]] = [:]
        for (name, url) in Remover.audioUnitNames(recent) { auNames[url, default: []].append(name) }
        let unknown = recent.filter { url in
            let stem = url.deletingPathExtension().lastPathComponent
            return !files.contains(url.lastPathComponent.lowercased())
                && !names.contains(Remover.squash(stem))
                && !(auNames[url] ?? []).contains(where: names.contains)
        }
        return Set(unknown.map { $0.deletingPathExtension().lastPathComponent })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// FL Studio rewrites its format folders on every scan.
    private static func lastScan(in installed: URL) -> Date? {
        let dirs = (try? FileManager.default.contentsOfDirectory(
            at: installed, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return dirs.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max()
    }
}
