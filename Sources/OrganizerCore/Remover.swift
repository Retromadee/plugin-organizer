import Foundation

/// Finds what can be removed for a plugin. Everything goes to the Trash, never deleted outright.
public enum Remover {
    /// Plugin folders searched when uninstalling or measuring size.
    /// Pro Tools' AAX folder is only included when asked for.
    static func pluginRoots(includeAAX: Bool = false) -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var roots = ["VST3", "VST", "Components", "CLAP"].flatMap {
            [URL(fileURLWithPath: "/Library/Audio/Plug-Ins/\($0)"),
             home.appendingPathComponent("Library/Audio/Plug-Ins/\($0)")]
        }
        if includeAAX { roots.append(URL(fileURLWithPath: "/Library/Application Support/Avid/Audio/Plug-Ins")) }
        return roots
    }

    /// Everything inside the plugin folders, listed once.
    static func installedBundles(includeAAX: Bool) -> [URL] {
        pluginRoots(includeAAX: includeAAX).flatMap {
            (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? []
        }
    }

    /// The plugin's preset files in every Effects folder it appears in (with .nfo/.png).
    public static func presetFiles(for p: Placement, effects: URL, only folders: [String]? = nil) -> [URL] {
        let fm = FileManager.default
        let fileNames = ([p.entry.fst] + p.entry.companions).map(\.lastPathComponent)
        var out: [URL] = []
        for folder in Set(folders ?? p.currentFolders) {
            let dir = folder.isEmpty ? effects : effects.appendingPathComponent(folder)
            for name in fileNames {
                let url = dir.appendingPathComponent(name)
                if fm.fileExists(atPath: url.path) { out.append(url) }
            }
        }
        return out.sorted { $0.path < $1.path }
    }

    public struct Uninstall: Sendable {
        public var bundles: [URL] = []
        /// Why this plugin can't be uninstalled here, if it can't.
        public var blocked: String?
    }

    /// The plugin's own files (VST3 / VST / AU / CLAP). Refuses shared bundles such as WaveShell.
    public static func pluginBundles(for p: Placement, all: [Placement], includeAAX: Bool = false,
                                     installed: [URL]? = nil) -> Uninstall {
        let installed = installed ?? installedBundles(includeAAX: includeAAX)
        guard let path = p.entry.pluginPath else {
            return findByName(p, in: installed)
        }
        if !path.hasPrefix("/") {
            return Uninstall(blocked: "Built into FL Studio")
        }
        let file = ScanIndex.fileKey(path)
        if file.contains("waveshell") {
            return Uninstall(blocked: "Shared by many plugins (\((path as NSString).lastPathComponent)). Use the maker's installer.")
        }
        let sharers = all.filter { $0.entry.pluginPath.map(ScanIndex.fileKey) == file }
        if sharers.count > 1 {
            let names = sharers.prefix(3).map(\.entry.name).joined(separator: ", ")
            return Uninstall(blocked: "One file holds several plugins (\(names)…). Use the maker's installer.")
        }
        var result = findByName(p, in: installed, extraStems: [((path as NSString).lastPathComponent as NSString).deletingPathExtension])
        if FileManager.default.fileExists(atPath: path), !result.bundles.contains(URL(fileURLWithPath: path)) {
            result.bundles.insert(URL(fileURLWithPath: path), at: 0)
        }
        return result
    }

    private static func findByName(_ p: Placement, in installed: [URL], extraStems: [String] = []) -> Uninstall {
        let stems = Set(([p.entry.name] + extraStems).map { $0.lowercased() })
        var out = Uninstall()
        for url in installed where stems.contains(url.deletingPathExtension().lastPathComponent.lowercased()) {
            out.bundles.append(url)
        }
        if out.bundles.isEmpty { out.blocked = "Plugin files not found" }
        return out
    }

    /// Space a file or bundle takes on disk.
    public static func diskSize(_ url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        func size(_ u: URL) -> Int64 {
            guard let v = try? u.resourceValues(forKeys: keys) else { return 0 }
            return Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        guard isDir.boolValue else { return size(url) }
        var total: Int64 = 0
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))
        while let item = walker?.nextObject() as? URL { total += size(item) }
        return total
    }

    public static func diskSize(_ urls: [URL]) -> Int64 { urls.reduce(0) { $0 + diskSize($1) } }

    /// Disk space of each plugin's own files, every format (VST3, AU, VST, CLAP, AAX) together.
    /// Plugins whose files are shared (Waves' WaveShell) or built into FL Studio are left out.
    public static func sizes(of placements: [Placement]) -> [String: Int64] {
        measure(placements).compactMapValues(\.size)
    }

    public struct Measurement: Sendable {
        public var size: Int64?
        public var formats: Set<PluginFormat> = []
        public var note: String?
        public var files: [String: Int64] = [:]
    }

    /// Lowercase letters and digits only, so "RF-224 RVRB" and "rf224rvrb" compare equal.
    static func squash(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// Audio Units by the names they register ("UADx 1176 FET Compressor" lives in uaudio_ua_1176.component).
    static func audioUnitNames(_ installed: [URL]) -> [String: URL] {
        var out: [String: URL] = [:]
        for url in installed where url.pathExtension.lowercased() == "component" {
            guard let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
                  let comps = info["AudioComponents"] as? [[String: Any]] else { continue }
            for c in comps {
                guard let name = c["name"] as? String else { continue }
                let plain = name.split(separator: ":", maxSplits: 1).last.map(String.init) ?? name
                out[squash(plain)] = url
                out[squash(name)] = url
            }
        }
        return out
    }

    /// Waves keeps each plugin's own code in /Applications/Waves/Plug-Ins V…/<Name>.bundle.
    static func wavesBundles() -> [String: URL] {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/Applications/Waves")
        var out: [String: URL] = [:]
        for dir in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        where dir.lastPathComponent.hasPrefix("Plug-Ins") {
            for b in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            where b.pathExtension == "bundle" {
                out[squash(b.deletingPathExtension().lastPathComponent)] = b
            }
        }
        return out
    }

    /// Waves plugins whose bundle has a different name.
    static let wavesAliases = ["sslchannel": "sslechannel", "aphexvintageexciter": "aphexax"]

    /// The Waves bundle for a plugin: the same name, a known alias, or the longest bundle name it starts with
    /// ("C6-SideChain" is in C6.bundle, "PAZ- Analyzer" in PAZ.bundle).
    static func wavesBundle(for name: String, in waves: [String: URL]) -> URL? {
        let key = wavesKey(name)
        if let u = waves[key] ?? wavesAliases[key].flatMap({ waves[$0] }) { return u }
        return waves.filter { key.hasPrefix($0.key) }.max { $0.key.count < $1.key.count }?.value
    }

    /// "C4 Stereo" → "c4": Waves lists each channel layout as its own plugin.
    static func wavesKey(_ name: String) -> String {
        var n = name
        for suffix in [" Stereo", " Mono", " Mono/Stereo", " M", " S"] where n.hasSuffix(suffix) {
            n = String(n.dropLast(suffix.count))
            break
        }
        return squash(n)
    }

    /// Size and installed formats of each plugin. Pass `installedEffects` (Plugin database/Installed/Effects)
    /// so formats FL Studio knows about count too, such as the AU of a Waves plugin.
    public static func measure(_ placements: [Placement], installedEffects: URL? = nil) -> [String: Measurement] {
        let installed = installedBundles(includeAAX: true)
        let known = installedEffects.map(ScanIndex.identifiers(installedEffects:)) ?? [:]
        let auNames = audioUnitNames(installed)
        let waves = wavesBundles()
        let stems = installed.map { (squash($0.deletingPathExtension().lastPathComponent), $0) }
        let hasWavesAAX = installed.contains {
            $0.pathExtension.lowercased() == "aaxplugin" && $0.lastPathComponent.lowercased().hasPrefix("waveshell")
        }
        var results = [Measurement](repeating: Measurement(), count: placements.count)
        results.withUnsafeMutableBufferPointer { slots in
            let slots = slots
            DispatchQueue.concurrentPerform(iterations: placements.count) { i in autoreleasepool {
                let p = placements[i]
                var m = Measurement()
                if let path = p.entry.pluginPath, !path.hasPrefix("/") {
                    m.formats = [.builtIn]
                    m.note = "Built into FL Studio"
                    slots[i] = m
                    return
                }
                var u = pluginBundles(for: p, all: placements, includeAAX: true, installed: installed)
                if u.bundles.isEmpty, let path = p.entry.pluginPath {
                    if ScanIndex.fileKey(path).contains("waveshell") {
                        // Measure the plugin's own Waves bundle rather than the shared shell.
                        if let own = wavesBundle(for: p.entry.name, in: waves) {
                            u.bundles = [own]
                            m.note = "Waves plugin: its own files, not the shared WaveShell"
                        } else {
                            m.note = "Inside Waves' shared WaveShell file"
                        }
                    } else if FileManager.default.fileExists(atPath: path) {
                        // One file used by several entries (the same plugin under two names, or a suite).
                        u.bundles = [URL(fileURLWithPath: path)]
                        let others = placements.filter { $0.id != p.id && $0.entry.pluginPath == path }.map(\.entry.name)
                        m.note = "Shares its file with \(others.prefix(3).joined(separator: ", "))"
                    }
                }
                if u.bundles.isEmpty {
                    // An Audio Unit registers its own name; otherwise try a file whose name starts the plugin's name.
                    let key = squash(p.entry.name)
                    var stem: String?
                    if let au = auNames[key] { stem = au.deletingPathExtension().lastPathComponent }
                    else if let best = stems.filter({ $0.0.count >= 4 && key.hasPrefix($0.0) }).max(by: { $0.0.count < $1.0.count }) {
                        stem = best.1.deletingPathExtension().lastPathComponent
                    }
                    if let stem { u = findByName(p, in: installed, extraStems: [stem]) }
                }
                if !u.bundles.isEmpty {
                    for b in u.bundles { m.files[b.path] = diskSize(b) }
                    m.size = m.files.values.reduce(0, +)
                } else if p.entry.pluginPath == nil, ["imageline", "flstudio"].contains(squash(p.manufacturer)) {
                    // FL Studio's own tools, such as Audio Clip and the VFX modules, have no file to point to.
                    m.formats = [.builtIn]
                    m.note = "Built into FL Studio"
                    slots[i] = m
                    return
                } else if m.note == nil {
                    m.note = "Not installed on this Mac"
                }
                var files = u.bundles.map(\.lastPathComponent)
                files += known[p.entry.name.lowercased()]?.files ?? []
                if let path = p.entry.pluginPath { files.append(path) }
                m.formats = Set(files.compactMap { PluginFormat(fileExtension: ($0 as NSString).pathExtension) })
                if hasWavesAAX, files.contains(where: { $0.lowercased().contains("waveshell") }) { m.formats.insert(.aax) }
                slots[i] = m
            } }
        }
        var out: [String: Measurement] = [:]
        for (i, m) in results.enumerated() { out[placements[i].id] = m }
        return out
    }

    /// Moves files to the Trash. Returns the ones that need an administrator (owned by the system).
    public static func trash(_ urls: [URL]) -> (trashed: [URL], needsAdmin: [URL], failed: [(URL, String)]) {
        var trashed: [URL] = [], admin: [URL] = [], failed: [(URL, String)] = []
        for url in urls {
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                trashed.append(url)
            } catch let error as CocoaError where error.code == .fileWriteNoPermission {
                admin.append(url)
            } catch {
                failed.append((url, error.localizedDescription))
            }
        }
        return (trashed, admin, failed)
    }
}
