import AppKit
import Darwin
import OrganizerCore
import SwiftUI

@main
struct FLPluginOrganizerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        WindowGroup("Plugin Organizer") {
            ContentView()
                .frame(minWidth: 1080, minHeight: 640)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Task { await Updater.shared.check(userInitiated: true) } }
            }
            CommandGroup(replacing: .newItem) {
                Button("Rescan Plugins") { NotificationCenter.default.post(name: .rescanPlugins, object: nil) }
                    .keyboardShortcut("r")
            }
        }
    }
}

extension Notification.Name {
    static let rescanPlugins = Notification.Name("rescanPlugins")
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare executable (swift run) instead of an .app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@MainActor
final class ViewModel: ObservableObject {
    @Published var databaseURL: URL? = Organizer.defaultDatabaseURL()
    @Published var source: SourceMode = .favorites { didSet { scan() } }
    /// Effects or instruments; remembered between launches.
    @Published var kind: PluginKind = PluginKind(rawValue: UserDefaults.standard.string(forKey: "kind") ?? "") ?? .effects {
        didSet {
            guard kind != oldValue else { return }
            UserDefaults.standard.set(kind.rawValue, forKey: "kind")
            placements = []
            tree = []
            usageScanned = false
            sizesMeasured = false
            didFallBack = false
            if source == .favorites { scan() } else { source = .favorites }
        }
    }
    @Published var moveOriginals = false
    @Published var overwrite = false
    @Published var placements: [Placement] = []
    @Published var busy = false
    @Published var status = ""
    @Published var errorMessage: String?
    @Published var canUndo = false
    @Published var editing: Placement?
    @Published var tree: [FolderNode] = []
    @Published var usageStatus = ""
    @Published var usageScanned = false
    @Published var projectFolders: [URL] = (UserDefaults.standard.stringArray(forKey: "projectFolders")?
        .map { URL(fileURLWithPath: $0) }) ?? UsageScanner.defaultProjectFolders {
        didSet { UserDefaults.standard.set(projectFolders.map(\.path), forKey: "projectFolders") }
    }
    private var usageTask: Task<Void, Never>?
    @Published var categoryFolderName = UserDefaults.standard.string(forKey: "categoryFolderName")
        ?? OrganizerOptions.defaultCategoryFolderName {
        didSet { UserDefaults.standard.set(categoryFolderName, forKey: "categoryFolderName") }
    }
    @Published var manufacturerFolderName = UserDefaults.standard.string(forKey: "manufacturerFolderName")
        ?? OrganizerOptions.defaultManufacturerFolderName {
        didSet { UserDefaults.standard.set(manufacturerFolderName, forKey: "manufacturerFolderName") }
    }

    private var overrides = Organizer.loadOverrides()
    private var didFallBack = false

    var options: OrganizerOptions? {
        databaseURL.map {
            var o = OrganizerOptions(databaseURL: $0, source: source, moveOriginalsToDefault: moveOriginals,
                                     overwrite: overwrite, overrides: overrides,
                                     categoryFolderName: clean(categoryFolderName, OrganizerOptions.defaultCategoryFolderName),
                                     manufacturerFolderName: clean(manufacturerFolderName, OrganizerOptions.defaultManufacturerFolderName))
            o.kind = kind
            return o
        }
    }

    /// Top-level folders that exist in FL Studio's Effects (or Generators) folder.
    var existingTopFolders: [String] {
        guard let url = options?.effectsURL,
              let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return [] }
        return names.filter { n in
            var dir: ObjCBool = false
            return !n.hasPrefix(".") && FileManager.default.fileExists(atPath: url.appendingPathComponent(n).path, isDirectory: &dir) && dir.boolValue
        }.sorted()
    }

    /// Folder names from the settings that don't exist on disk (empty when nothing has been organized yet).
    var missingFolderNames: [String] {
        guard let o = options else { return [] }
        let have = existingTopFolders
        guard !have.isEmpty else { return [] }
        // The usual names are simply made on the first organize; only a name you typed can be a mistake.
        let usual = [OrganizerOptions.defaultCategoryFolderName, OrganizerOptions.defaultManufacturerFolderName]
        return [o.categoryFolderName, o.manufacturerFolderName].filter { !have.contains($0) && !usual.contains($0) }
    }

    private func clean(_ name: String, _ fallback: String) -> String {
        let t = name.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? fallback : t
    }

    /// The folders a plugin should end up in, relative to Effects.
    func targets(_ p: Placement) -> [String] {
        guard let o = options else { return [] }
        return p.categories.map { "\(o.categoryFolderName)/\($0)" } + ["\(o.manufacturerFolderName)/\(p.manufacturer)"]
    }

    /// Plugins that aren't in any category folder yet (shown red).
    var missing: [Placement] {
        placements.filter { !inCategory($0) }
    }

    /// Plugins not yet in every folder they could go in (including ones you've only partly sorted).
    var incomplete: [Placement] {
        placements.filter { status($0) != .complete }
    }

    enum FolderStatus { case complete, partial, none }

    /// Whether a plugin is in your folders: in all the folders it fits, in some of them, or in none.
    /// A plugin you've put in only some (say, just its manufacturer folder) counts as organized:
    /// your own layout wins.
    func status(_ p: Placement) -> FolderStatus {
        let t = targets(p)
        if t.allSatisfy(p.currentFolders.contains) { return .complete }
        guard let o = options else { return .none }
        let mine = p.currentFolders.contains {
            $0.hasPrefix(o.categoryFolderName + "/") || $0.hasPrefix(o.manufacturerFolderName + "/")
        }
        return mine ? .partial : .none
    }

    /// Categories you added yourself, kept separately for effects and instruments.
    @Published var customCategories: [String] = []
    private var customKey: String { "customCategories.\(kind.folderName)" }

    func loadCustomCategories() {
        customCategories = UserDefaults.standard.stringArray(forKey: customKey) ?? []
    }

    /// Adds a category of your own. Its folder is made when the first plugin goes in.
    @discardableResult
    func addCustomCategory(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "-")
        guard !name.isEmpty else { return nil }
        if let existing = allCategories.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { return existing }
        customCategories.append(name)
        UserDefaults.standard.set(customCategories, forKey: customKey)
        return name
    }

    func removeCustomCategory(_ name: String) {
        customCategories.removeAll { $0 == name }
        UserDefaults.standard.set(customCategories, forKey: customKey)
    }

    /// Adds plugins to a category (they keep their other categories) and puts them in its folder.
    func add(_ ids: [String], to category: String) {
        var changed: [Placement] = []
        for id in ids {
            guard let i = placements.firstIndex(where: { $0.id == id }),
                  !categoryFolders(placements[i]).contains(category) else { continue }
            // A plugin in no category folder only has a suggestion, so your choice replaces it.
            var cats = inCategory(placements[i]) ? placements[i].categories : []
            if placements[i].categoryBasis == .fallback { cats.removeAll() }
            if !cats.contains(category) { cats.append(category) }
            placements[i].categories = cats
            placements[i].categoryBasis = .override
            overrides[placements[i].entry.name] = Override(categories: cats, manufacturer: placements[i].manufacturer)
            changed.append(placements[i])
        }
        guard !changed.isEmpty else { return }
        do { try Organizer.saveOverrides(overrides) } catch { errorMessage = error.localizedDescription }
        organize(changed)
    }

    /// True when the plugin sits in at least one of your category folders.
    func inCategory(_ p: Placement) -> Bool {
        guard let o = options else { return false }
        return p.currentFolders.contains { $0.hasPrefix(o.categoryFolderName + "/") }
    }

    /// Category folders the plugin is in.
    func categoryFolders(_ p: Placement) -> [String] {
        guard let o = options else { return [] }
        return p.currentFolders.filter { $0.hasPrefix(o.categoryFolderName + "/") }
            .map { String($0.dropFirst(o.categoryFolderName.count + 1)) }
    }

    /// Every category name in use, including your own folder names.
    var allCategories: [String] {
        var out = kind.categories
        for c in customCategories where !out.contains(c) { out.append(c) }
        let catRoot = options?.categoryFolderName
        for node in tree where node.name == catRoot { for c in node.children ?? [] where !out.contains(c.name) { out.append(c.name) } }
        for p in placements { for c in p.categories where !out.contains(c) { out.append(c) } }
        return out
    }

    /// Plugins to look at: not in any category folder yet, or the app couldn't tell their category or maker.
    func needsCheck(_ p: Placement) -> Bool {
        !inCategory(p) || p.categoryBasis == .fallback || p.manufacturer == "Unknown"
    }

    var needsReview: Int { placements.filter(needsCheck).count }

    func chooseDatabase() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose FL Studio's \"Plugin database\" folder (Documents › Image-Line › FL Studio › Presets)"
        panel.directoryURL = databaseURL
        if panel.runModal() == .OK, let url = panel.url {
            databaseURL = ["Effects", "Generators"].contains(url.lastPathComponent) ? url.deletingLastPathComponent() : url
            scan()
        }
    }

    /// Newly installed plugins (lowercased names), listed even though they aren't in your folders yet.
    @Published var newNames: Set<String> = []
    /// Plugins on this Mac that FL Studio hasn't scanned yet.
    @Published var notScannedYet: [String] = []
    private func knownKey(_ kind: PluginKind) -> String { "knownPlugins.\(kind.folderName)" }

    func isNew(_ p: Placement) -> Bool { newNames.contains(p.entry.name.lowercased()) }

    /// Takes plugins off the New list without putting them in a folder.
    func dismissNew(_ ids: Set<Placement.ID>) {
        let names = placements.filter { ids.contains($0.id) }.map { $0.entry.name.lowercased() }
        let known = Set(UserDefaults.standard.stringArray(forKey: knownKey(kind)) ?? []).union(names)
        UserDefaults.standard.set(known.sorted(), forKey: knownKey(kind))
        scan()
    }

    /// Looks for newly installed plugins and says what it found.
    func rescan() {
        announceNew = true
        scan()
    }
    private var announceNew = false

    func scan() {
        guard let options else { errorMessage = "Choose FL Studio's Plugin database folder first."; return }
        loadCustomCategories()
        busy = true
        status = "Scanning…"
        let knownKey = knownKey(options.kind)
        let known = UserDefaults.standard.stringArray(forKey: knownKey).map(Set.init)
        Task.detached { [options] in
            var options = options
            let found = NewPlugins.find(options, known: known)
            options.newNames = found.new
            let notScanned = NewPlugins.notScannedYet(databaseURL: options.databaseURL)
            let result = Result { [options] in try Organizer.scan(options) }
            await MainActor.run { [options] in
                // Switched between effects and instruments meanwhile: that scan will report instead.
                guard options.kind == self.kind else { return }
                if FileManager.default.fileExists(atPath: options.installedEffectsURL.path) {
                    UserDefaults.standard.set(found.known.sorted(), forKey: knownKey)
                }
                self.newNames = found.new
                self.notScannedYet = notScanned
                self.busy = false
                self.canUndo = Organizer.canUndo(databaseURL: options.databaseURL, kind: options.kind)
                self.tree = Organizer.folderTree(effects: options.effectsURL)
                switch result {
                case .success(let p):
                    self.placements = p
                    self.scanUsage()
                    self.autoFindProjectFoldersOnce()
                    self.measureSizes()
                    let todo = self.missing.count
                    self.status = todo == 0
                        ? "\(p.count) \(options.kind.title.lowercased()), all in a category"
                        : "\(p.count) \(options.kind.title.lowercased()), \(todo) with no category yet"
                    if self.announceNew {
                        let n = found.new.count
                        self.status = (n == 0 ? "No new plugins. " : "\(n) new plugin\(n == 1 ? "" : "s"). ") + self.status
                    }
                    self.announceNew = false
                case .failure(OrganizerError.noPresets) where options.source == .favorites && !self.didFallBack:
                    // Nothing loose in Effects yet: show everything FL Studio has scanned instead.
                    self.didFallBack = true
                    self.source = .installed
                case .failure(let e):
                    self.placements = []
                    self.status = ""
                    self.errorMessage = e.localizedDescription
                }
            }
        }
    }

    // MARK: Usage

    func scanUsage() {
        usageTask?.cancel()
        let folders = projectFolders
        let placements = self.placements
        let installed = options?.installedEffectsURL
        guard !placements.isEmpty else { return }
        usageScanned = false
        usageStatus = folders.isEmpty ? "Add a projects folder to see usage" : "Reading projects…"
        guard !folders.isEmpty else { return }
        usageTask = Task.detached(priority: .utility) {
            let report = UsageScanner.report(folders: folders, placements: placements,
                                             installedEffects: installed) { done, total in
                if done % 10 == 0 || done == total {
                    Task { @MainActor in self.usageStatus = "Reading projects \(done)/\(total)…" }
                }
            }
            let usage = report.usage, songs = report.songs, perDAW = report.songsByDAW, cloudOnly = report.cloudOnly
            if Task.isCancelled { return }
            await MainActor.run {
                for i in self.placements.indices {
                    let u = usage[self.placements[i].id] ?? PluginUsage()
                    self.placements[i].projectCount = u.projects
                    self.placements[i].lastUsed = u.lastUsed
                    self.placements[i].songsByDAW = u.songsByDAW
                    self.placements[i].songs = u.songs
                }
                self.usageScanned = true
                releaseFreedMemory()
                self.songsPerDAW = perDAW
                self.cloudOnly = cloudOnly
                self.usageStatus = "Usage from \(songs) songs"
                    + (cloudOnly.isEmpty ? "" : ", \(cloudOnly.count) projects only in iCloud")
            }
        }
    }

    func addProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.message = "Choose folders with your projects: FL Studio, Pro Tools, Logic or Ableton Live"
        if panel.runModal() == .OK {
            for url in panel.urls where !projectFolders.contains(url) { projectFolders.append(url) }
            scanUsage()
        }
    }

    @Published var songsPerDAW: [DAW: Int] = [:]
    /// iCloud projects not downloaded to this Mac, so not counted yet.
    @Published var cloudOnly: [URL] = []
    @Published var downloading = false

    /// Asks iCloud to download the projects, then reads them again once they've arrived.
    func downloadFromICloud() {
        let files = cloudOnly
        guard !files.isEmpty else { return }
        downloading = true
        for url in files { try? FileManager.default.startDownloadingUbiquitousItem(at: url) }
        Task {
            // Check every few seconds for up to five minutes.
            for _ in 0..<100 {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                let waiting = files.filter {
                    (try? $0.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?
                        .ubiquitousItemDownloadingStatus != .current
                }
                self.usageStatus = "Downloading from iCloud: \(files.count - waiting.count) of \(files.count)…"
                if waiting.isEmpty { break }
            }
            self.downloading = false
            self.scanUsage()
        }
    }
    @Published var findingProjects = false

    /// The first time the app runs, adds project folders of every music app it can find,
    /// so Pro Tools, Logic and Ableton songs count without setting anything up.
    func autoFindProjectFoldersOnce() {
        let key = "didAutoFindProjectFolders"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        findProjectFolders(quiet: true)
    }

    /// Uses Spotlight to find folders with projects from any supported music app.
    func findProjectFolders(quiet: Bool = false) {
        findingProjects = true
        Task.detached(priority: .userInitiated) {
            let found = UsageScanner.findProjectFolders()
            await MainActor.run {
                self.findingProjects = false
                let existing = self.projectFolders.map(\.standardizedFileURL.path)
                let new = found.filter { url in
                    !existing.contains { url.path == $0 || url.path.hasPrefix($0 + "/") }
                }
                if new.isEmpty {
                    if !quiet { self.errorMessage = "No new project folders found." }
                } else {
                    // A found folder that contains one already listed replaces it.
                    self.projectFolders.removeAll { old in new.contains { old.path.hasPrefix($0.path + "/") } }
                    self.projectFolders += new
                    self.scanUsage()
                }
            }
        }
    }

    // MARK: Size

    @Published var sizesMeasured = false

    /// Every measured file counted once, even when several plugins share it.
    var totalSize: Int64 {
        var files: [String: Int64] = [:]
        for p in placements { files.merge(p.sizeFiles) { a, _ in a } }
        return files.values.reduce(0, +)
    }

    func measureSizes() {
        let placements = self.placements
        let installed = options?.installedEffectsURL
        sizesMeasured = false
        Task.detached(priority: .utility) {
            let measured = Remover.measure(placements, installedEffects: installed)
            await MainActor.run {
                for i in self.placements.indices {
                    let m = measured[self.placements[i].id]
                    self.placements[i].size = m?.size
                    self.placements[i].formats = m?.formats ?? []
                    self.placements[i].sizeNote = m?.note
                    self.placements[i].sizeFiles = m?.files ?? [:]
                    self.placements[i].sizeMeasured = true
                }
                self.sizesMeasured = true
                releaseFreedMemory()
            }
        }
    }

    // MARK: Organizing selected plugins

    struct OrganizePlan: Identifiable {
        let id = UUID()
        let items: [Placement]
    }

    @Published var organizePlan: OrganizePlan?

    /// Plugins to organize: the selected ones (only those not yet in place), or every one not yet in place.
    func planOrganize(_ ids: Set<Placement.ID>) {
        // Without a selection: the plugins with no category yet. With one: fill in any folder they're missing from.
        let items = ids.isEmpty ? missing : incomplete.filter { ids.contains($0.id) }
        guard !items.isEmpty else {
            errorMessage = ids.isEmpty ? "Every plugin is already in a category."
                : "The selected plugins are already in their folders."
            return
        }
        organizePlan = OrganizePlan(items: items)
    }

    // MARK: Removing

    enum RemoveMode: String, Identifiable {
        case presets, uninstall
        var id: String { rawValue }
    }

    struct RemovalPlan: Identifiable {
        let id = UUID()
        let mode: RemoveMode
        var files: [URL] = []
        /// Pro Tools (AAX) versions, removed only if asked for.
        var aaxFiles: [URL] = []
        var bytes: Int64 = 0
        var aaxBytes: Int64 = 0
        var blocked: [(name: String, reason: String)] = []
        var plugins: [String] = []
    }

    @Published var removalPlan: RemovalPlan?

    func planRemoval(_ ids: Set<Placement.ID>, mode: RemoveMode) {
        guard let effects = options?.effectsURL else { return }
        let chosen = placements.filter { ids.contains($0.id) }
        var plan = RemovalPlan(mode: mode)
        for p in chosen {
            switch mode {
            case .presets:
                let files = Remover.presetFiles(for: p, effects: effects)
                if files.isEmpty { plan.blocked.append((p.entry.name, "Not in your \(kind.folderName) folder")) }
                plan.files += files
            case .uninstall:
                let u = Remover.pluginBundles(for: p, all: placements, includeAAX: true)
                if let reason = u.blocked, u.bundles.isEmpty { plan.blocked.append((p.entry.name, reason)); continue }
                plan.files += u.bundles.filter { $0.pathExtension.lowercased() != "aaxplugin" }
                plan.aaxFiles += u.bundles.filter { $0.pathExtension.lowercased() == "aaxplugin" }
                // Also clear its presets so FL Studio doesn't list a plugin that's gone.
                plan.files += Remover.presetFiles(for: p, effects: effects)
            }
            plan.plugins.append(p.entry.name)
        }
        plan.bytes = Remover.diskSize(plan.files)
        plan.aaxBytes = Remover.diskSize(plan.aaxFiles)
        removalPlan = plan
    }

    func performRemoval(_ plan: RemovalPlan, includeAAX: Bool = false) {
        var result = Remover.trash(plan.files + (includeAAX ? plan.aaxFiles : []))
        if !result.needsAdmin.isEmpty {
            // System plugin folders: let Finder move them, which asks for your password.
            let list = result.needsAdmin.map { "POSIX file \"\($0.path.replacingOccurrences(of: "\"", with: "\\\""))\"" }
                .joined(separator: ", ")
            var error: NSDictionary?
            NSAppleScript(source: "tell application \"Finder\" to delete {\(list)}")?.executeAndReturnError(&error)
            if let error {
                result.failed += result.needsAdmin.map { ($0, error[NSAppleScript.errorMessage] as? String ?? "Permission denied") }
            } else {
                result.trashed += result.needsAdmin
            }
        }
        let note = "Moved \(result.trashed.count) files to the Trash. To undo, open the Trash, select them and choose Put Back."
        errorMessage = result.failed.isEmpty ? note
            : note + "\n\nCouldn't move:\n" + result.failed.map { "\($0.0.lastPathComponent): \($0.1)" }.joined(separator: "\n")
        scan()
    }

    func organize(_ placements: [Placement]) {
        guard let options else { return }
        busy = true
        status = "Copying…"
        Task.detached {
            let result = Result { try Organizer.apply(placements, options: options) }
            await MainActor.run {
                self.busy = false
                switch result {
                case .success(let r):
                    self.status = "Done: \(r.summary). Restart FL Studio to see the new folders."
                    if !r.messages.isEmpty { self.errorMessage = r.messages.joined(separator: "\n") }
                    self.scan()
                    self.status = "Done: \(r.summary). Restart FL Studio to see the new folders."
                case .failure(let e):
                    self.errorMessage = e.localizedDescription
                }
            }
        }
    }

    /// What Undo is about to take back, for the confirmation.
    var undoDescription: String {
        guard let db = databaseURL, let info = Organizer.undoInfo(databaseURL: db, kind: kind) else { return "" }
        let copies = info.copies == 1 ? "1 copied file" : "\(info.copies) copied files"
        var text: String
        if let date = info.date {
            text = "This removes the \(copies) added on \(date.formatted(date: .abbreviated, time: .shortened)). Earlier runs stay."
        } else {
            text = "This removes all \(copies) added before version 1.3, because older versions didn't record runs separately."
        }
        if info.moved > 0 { text += " Presets moved to “Default” go back to where they were." }
        return text + " Your original presets and plugins aren't touched."
    }

    func undo() {
        guard let db = databaseURL else { return }
        do {
            let r = try Organizer.undo(databaseURL: db, kind: kind)
            scan()
            status = "Undone: \(r.summary)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reveal() {
        guard let url = options?.effectsURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func save(_ placement: Placement, manufacturer: String, categories: [String]) {
        overrides[placement.entry.name] = Override(categories: categories, manufacturer: manufacturer)
        do { try Organizer.saveOverrides(overrides) } catch { errorMessage = error.localizedDescription }
        if let i = placements.firstIndex(where: { $0.id == placement.id }) {
            placements[i].manufacturer = manufacturer
            placements[i].categories = categories
            placements[i].manufacturerBasis = .override
            placements[i].categoryBasis = .override
            applyEdit(placements[i])
        }
    }

    /// Puts an edited plugin where it now belongs: copies it into its new folders, and moves copies in
    /// category or manufacturer folders it no longer belongs to into the Trash. Other folders are untouched.
    private func applyEdit(_ p: Placement) {
        guard let o = options else { return }
        let targets = targets(p)
        let stale = p.currentFolders.filter { folder in
            (folder.hasPrefix(o.categoryFolderName + "/") || folder.hasPrefix(o.manufacturerFolderName + "/"))
                && !targets.contains(folder)
        }
        if !stale.isEmpty {
            let files = Remover.presetFiles(for: p, effects: o.effectsURL, only: stale)
            let result = Remover.trash(files)
            if !result.failed.isEmpty || !result.needsAdmin.isEmpty {
                errorMessage = "Couldn't remove \(p.entry.name) from \(stale.joined(separator: ", "))."
            }
        }
        if targets.allSatisfy(p.currentFolders.contains) {
            scan()
        } else {
            organize([p])
        }
    }
}

/// Scans read many files at once; hand the memory they freed back to macOS so the app stays small.
func releaseFreedMemory() {
    malloc_zone_pressure_relief(nil, 0)
}
