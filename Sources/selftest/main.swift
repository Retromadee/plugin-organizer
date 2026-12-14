// Framework-free tests: run with `swift run selftest`.
// Works with only Apple's Command Line Tools (no Xcode, no XCTest, no Swift Testing).
// The same checks live in Tests/ for `swift test`, which runs on GitHub.
import Foundation
@testable import OrganizerCore

var failures = 0
var checks = 0
var current = ""

func check(_ ok: @autoclosure () throws -> Bool, _ what: String, line: Int = #line) {
    checks += 1
    do {
        if try ok() { return }
        print("  FAIL [\(current)] line \(line): \(what)")
    } catch {
        print("  FAIL [\(current)] line \(line): \(what) threw \(error)")
    }
    failures += 1
}

func test(_ name: String, _ body: () throws -> Void) {
    current = name
    let before = failures
    do { try body() } catch {
        print("  FAIL [\(name)] threw \(error)")
        failures += 1
    }
    print(failures == before ? "✓ \(name)" : "✗ \(name)")
}

/// Builds a throwaway plugin database that looks like FL Studio's.
func makeDatabase() throws -> URL {
    let fm = FileManager.default
    let db = fm.temporaryDirectory.appendingPathComponent("fl-selftest-\(UUID().uuidString)/Plugin database")
    let effects = db.appendingPathComponent("Effects")
    let installed = db.appendingPathComponent("Installed/Effects/VST3")
    try fm.createDirectory(at: effects, withIntermediateDirectories: true)
    try fm.createDirectory(at: installed, withIntermediateDirectories: true)

    func fst(_ name: String, path: String, vendor: String) -> Data {
        var d = Data("FLhd\u{0}\u{0}FLdtH\u{1}11.5.5\u{0}".utf8)
        d.append(Data("\u{7}\(name)\u{7}\u{0}\(path)\u{8}\u{0}\(vendor)".utf8))
        return d
    }
    let plugins = [
        ("Pro-Q 4", "/Library/Audio/Plug-Ins/VST3/FabFilter Pro-Q 4.vst3", "FabFilter"),
        ("Mystery Verb", "/Library/Audio/Plug-Ins/VST3/Mystery Verb.vst3", "Valhalla DSP, LLC"),
        ("Zork 9000", "/Library/Audio/Plug-Ins/VST3/Zork 9000.vst3", "AnalogObsession"),
    ]
    for (name, path, vendor) in plugins {
        try fst(name, path: path, vendor: vendor).write(to: effects.appendingPathComponent("\(name).fst"))
        try fst(name, path: path, vendor: vendor).write(to: installed.appendingPathComponent("\(name).fst"))
        try "\u{FEFF}fileversion=2\nps_name=\(name)\nps_file_filename_0=\(path)\nps_file_vendorname_0=\(vendor)\n"
            .write(to: installed.appendingPathComponent("\(name).nfo"), atomically: true, encoding: .utf8)
    }
    return db
}

/// Every file and folder under a directory, with file contents, for before/after comparisons.
func snapshot(_ dir: URL) -> [String: Data] {
    var out: [String: Data] = [:]
    let base = dir.standardizedFileURL.path
    guard let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { return out }
    for case let url as URL in walker where url.lastPathComponent != ".DS_Store" {
        let rel = String(url.standardizedFileURL.path.dropFirst(base.count))
        out[rel] = (try? Data(contentsOf: url)) ?? Data("<dir>".utf8)
    }
    return out
}

print("Plugin Organizer self-test\n")

test("reads vendor and plugin path from .fst") {
    let db = try makeDatabase()
    let strings = FST.strings(db.appendingPathComponent("Effects/Pro-Q 4.fst"))
    check(FST.pluginPath(in: strings) == "/Library/Audio/Plug-Ins/VST3/FabFilter Pro-Q 4.vst3", "plugin path")
    check(FST.embeddedVendor(in: strings) == "FabFilter", "embedded vendor")
    check(FST.embeddedVendor(in: ["FLhd", "LittleMicroShift7"], pluginName: "LittleMicroShift") == nil,
          "plugin name is not mistaken for a vendor")
}

test("reads .nfo files with a byte-order mark") {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-\(UUID()).nfo")
    try "\u{FEFF}fileversion=2\nps_name=Pro-Q 4\nps_file_vendorname_0=FabFilter\n".write(to: url, atomically: true, encoding: .utf8)
    let info = NFO.parse(url)
    check(info["fileversion"] == "2", "first key survives the BOM")
    check(info["ps_file_vendorname_0"] == "FabFilter", "vendor")
}

test("normalizes vendor names") {
    check(Classifier.normalizeVendor("Valhalla DSP, LLC") == "Valhalla DSP", "LLC suffix")
    check(Classifier.normalizeVendor("AnalogObsession") == "Analog Obsession", "alias")
    check(Classifier.normalizeVendor("Universal Audio (UADx)") == "Universal Audio", "UADx")
    check(Classifier.normalizeVendor("Soundtoys") == "Soundtoys", "unchanged")
    check(Classifier.normalizeVendor("  ") == "Unknown", "blank")
}

test("channel-layout suffixes match known plugins") {
    check(Classifier.baseName("C4 Mono") == "C4", "Mono")
    check(Classifier.baseName("Abbey Road TG Mastering Live Stereo") == "Abbey Road TG Mastering", "Live Stereo")
    check(Classifier.baseName("Volcano 2 (Mono)") == "Volcano 2", "(Mono)")
    check(Classifier.known("SSLChannel Mono")?.categories == ["Dynamics", "EQ"], "SSLChannel Mono via Stereo entry")
}

test("guesses categories from names") {
    check(Classifier.keywordCategories(for: "Super Expander") == ["Dynamics"], "expander is not Sound Field")
    check(Classifier.keywordCategories(for: "PanCake 2") == ["Sound Field"], "pan")
    check(Classifier.keywordCategories(for: "Frequency Echo") == ["Delay"], "echo")
    check(Classifier.keywordCategories(for: "Vintage Channel Strip") == ["Dynamics", "EQ"], "channel strip")
    check(Classifier.keywordCategories(for: "Lo-Fi Tape") == ["Harmonic"], "tape")
    check(Classifier.keywordCategories(for: "Zork 9000") == nil, "no match")
}

test("finds VST3 sub-categories inside a binary") {
    var bin = Data(repeating: 1, count: 100)
    bin.append(Data("\0Fx|Dynamics\0".utf8))
    bin.append(Data(repeating: 2, count: 100))
    check(Classifier.subcategoryStrings(in: bin) == ["Fx|Dynamics"], "single string")
    check(Classifier.categories(fromTags: ["Fx|Filter|EQ"]) == ["EQ"], "one category per tag")
}

test("scan classifies every plugin") {
    let db = try makeDatabase()
    let placements = try Organizer.scan(OrganizerOptions(databaseURL: db))
    let byName = Dictionary(uniqueKeysWithValues: placements.map { ($0.entry.name, $0) })
    check(placements.count == 3, "three plugins")
    check(byName["Pro-Q 4"]?.categories == ["EQ"], "Pro-Q 4 category")
    check(byName["Pro-Q 4"]?.manufacturer == "FabFilter", "Pro-Q 4 maker")
    check(byName["Mystery Verb"]?.categories == ["Reverb"], "name match")
    check(byName["Mystery Verb"]?.manufacturer == "Valhalla DSP", "vendor from FL scan, cleaned")
    check(byName["Zork 9000"]?.categories == ["Effect"], "fallback category")
    check(byName["Zork 9000"]?.categoryBasis == .fallback, "marked as a guess")
}

test("your edits win") {
    let db = try makeDatabase()
    let options = OrganizerOptions(databaseURL: db,
                                   overrides: ["zork 9000": Override(categories: ["Meter"], manufacturer: "Zork Inc")])
    let zork = try Organizer.scan(options).first { $0.entry.name == "Zork 9000" }
    check(zork?.categories == ["Meter"], "category")
    check(zork?.manufacturer == "Zork Inc", "manufacturer")
}

test("existing folders are respected") {
    let db = try makeDatabase()
    let fm = FileManager.default
    let effects = db.appendingPathComponent("Effects")
    for dir in ["By Category/Weird Stuff", "By Manufacturer/Zork Labs"] {
        try fm.createDirectory(at: effects.appendingPathComponent(dir), withIntermediateDirectories: true)
        try fm.copyItem(at: effects.appendingPathComponent("Zork 9000.fst"),
                        to: effects.appendingPathComponent("\(dir)/Zork 9000.fst"))
    }
    let options = OrganizerOptions(databaseURL: db)
    let zork = try Organizer.scan(options).first { $0.entry.name == "Zork 9000" }
    check(zork?.categories == ["Weird Stuff"], "your category folder")
    check(zork?.manufacturer == "Zork Labs", "your manufacturer folder")
    check(zork?.categoryBasis == .existing, "marked as your folders")
    check(zork?.currentFolders.contains("By Manufacturer/Zork Labs") == true, "current folders")
    check(Organizer.folderTree(effects: effects).map(\.name) == ["By Category", "By Manufacturer"], "folder tree")

    // Organizing must not touch anything that's already in place.
    let zorkCopy = effects.appendingPathComponent("By Category/Weird Stuff/Zork 9000.fst")
    let before = try Data(contentsOf: zorkCopy)
    _ = try Organizer.apply(try Organizer.scan(options), options: options)
    check(try Data(contentsOf: zorkCopy) == before, "existing copy unchanged")
    check(!fm.fileExists(atPath: effects.appendingPathComponent("By Category/Effect/Zork 9000.fst").path),
          "not re-filed into a guessed category")
}

test("organize then undo restores everything") {
    let db = try makeDatabase()
    let fm = FileManager.default
    let effects = db.appendingPathComponent("Effects")
    let before = snapshot(effects)
    let options = OrganizerOptions(databaseURL: db, moveOriginalsToDefault: true)

    let report = try Organizer.apply(try Organizer.scan(options), options: options)
    check(report.copied == 6, "6 copies (3 plugins x 2 folders), got \(report.copied)")
    check(report.moved == 3, "3 originals moved, got \(report.moved)")
    check(fm.fileExists(atPath: effects.appendingPathComponent("By Category/EQ/Pro-Q 4.fst").path), "category copy")
    check(fm.fileExists(atPath: effects.appendingPathComponent("By Manufacturer/FabFilter/Pro-Q 4.fst").path), "maker copy")
    check(fm.fileExists(atPath: effects.appendingPathComponent("Default/Pro-Q 4.fst").path), "moved to Default")
    check(!fm.fileExists(atPath: effects.appendingPathComponent("Pro-Q 4.fst").path), "root is clean")

    let again = try Organizer.apply(try Organizer.scan(options), options: options)
    check(again.copied == 0, "second run copies nothing")

    // A file and an empty folder the user made themselves must survive undo.
    let mine = effects.appendingPathComponent("By Category/EQ/My Own.fst")
    try Data("x".utf8).write(to: mine)
    let myFolder = effects.appendingPathComponent("By Manufacturer/My Empty Folder")
    try fm.createDirectory(at: myFolder, withIntermediateDirectories: true)

    _ = try Organizer.undo(databaseURL: db)
    check(fm.fileExists(atPath: mine.path), "your file survives undo")
    check(fm.fileExists(atPath: myFolder.path), "your empty folder survives undo")
    try fm.removeItem(at: mine)
    try fm.removeItem(at: myFolder)
    Organizer.pruneEmptyFolders(effects.appendingPathComponent("By Category"))
    Organizer.pruneEmptyFolders(effects.appendingPathComponent("By Manufacturer"))
    check(snapshot(effects) == before, "Effects folder identical to before")
    check(!Organizer.canUndo(databaseURL: db), "nothing left to undo")
}

test("undo takes back one run at a time") {
    let db = try makeDatabase()
    let effects = db.appendingPathComponent("Effects")
    let options = OrganizerOptions(databaseURL: db)
    let all = try Organizer.scan(options)
    let before = snapshot(effects)
    _ = try Organizer.apply([all[0]], options: options)
    let first = snapshot(effects)
    _ = try Organizer.apply(Array(all.dropFirst()), options: options)
    _ = try Organizer.apply(all, options: options)
    check(Organizer.undoInfo(databaseURL: db)?.copies == (all.count - 1) * 2, "a run that copied nothing isn't recorded")
    _ = try Organizer.undo(databaseURL: db)
    // The run list itself differs (dates and key order), so compare everything else.
    func files(_ s: [String: Data]) -> [String: Data] { s.filter { !$0.key.hasSuffix(Organizer.manifestName) } }
    check(files(snapshot(effects)) == files(first), "only the last run is undone")
    _ = try Organizer.undo(databaseURL: db)
    check(snapshot(effects) == before, "undoing again takes back the first run")
    check(!Organizer.canUndo(databaseURL: db), "nothing left")
}

test("runs from older versions stay when a newer run is undone") {
    let db = try makeDatabase()
    let effects = db.appendingPathComponent("Effects")
    let options = OrganizerOptions(databaseURL: db)
    let all = try Organizer.scan(options)
    _ = try Organizer.apply([all[0]], options: options)
    let old = Organizer.readManifest(effects)!.runs![0].created
    let json = try JSONSerialization.data(withJSONObject: ["version": 1, "created": old, "moved": []])
    try json.write(to: effects.appendingPathComponent(Organizer.manifestName))
    _ = try Organizer.apply([all[1]], options: options)
    _ = try Organizer.undo(databaseURL: db)
    func exists(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: effects.appendingPathComponent(rel).path) }
    check(old.allSatisfy(exists), "older copies stay")
    check(Organizer.undoInfo(databaseURL: db).map { $0.copies == old.count && $0.date == nil } == true, "older runs come next")
    _ = try Organizer.undo(databaseURL: db)
    check(!old.contains(where: exists) && !Organizer.canUndo(databaseURL: db), "then they can be undone")
}

test("the CLI follows the app's settings") {
    let empty = AppSettings([:])
    check(empty.categoryFolderName == "By Category" && empty.knownPlugins.isEmpty, "defaults without the app")
    let s = AppSettings(["categoryFolderName": " FX ", "manufacturerFolderName": "  ", "knownPlugins.Effects": ["a"]])
    check(s.categoryFolderName == "FX" && s.manufacturerFolderName == "By Manufacturer", "names set in the app")
    check(s.knownPlugins == ["Effects": ["a"]], "plugins already seen")
}

test("picking plugins by name") {
    let all = try Organizer.scan(OrganizerOptions(databaseURL: try makeDatabase()))
    let r = Organizer.select(["pro-q 4", "Nope"], from: all)
    check(r.found.map(\.entry.name) == ["Pro-Q 4"] && r.unknown == ["Nope"], "\(r.found.map(\.entry.name)) \(r.unknown)")
}

/// A database whose plugins are only in their folders, with nothing loose, like a sorted-by-hand one.
func filedOnlyDatabase() throws -> (db: URL, file: URL) {
    let db = FileManager.default.temporaryDirectory.appendingPathComponent("filed-\(UUID().uuidString)/Plugin database")
    let dir = db.appendingPathComponent("Effects/By Category/EQ")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("Pro-Q 4.fst")
    try Data("FLhd original".utf8).write(to: file)
    return (db, file)
}

test("replacing existing copies never loses the only copy") {
    let (db, file) = try filedOnlyDatabase()
    let options = OrganizerOptions(databaseURL: db, overwrite: true)
    for _ in 1...2 { _ = try Organizer.apply(try Organizer.scan(options), options: options) }
    check((try? Data(contentsOf: file)) == Data("FLhd original".utf8), "the original is still there")
    let copy = db.appendingPathComponent("Effects/By Manufacturer/FabFilter/Pro-Q 4.fst")
    check(FileManager.default.fileExists(atPath: copy.path), "and was copied")
    // Replacing a different, older copy still works and leaves no temporary files.
    let loose = db.appendingPathComponent("Effects/Pro-Q 4.fst")
    try Data("FLhd newer".utf8).write(to: loose)
    _ = try Organizer.apply(try Organizer.scan(options), options: options)
    check((try? Data(contentsOf: copy)) == Data("FLhd newer".utf8), "a different copy is replaced")
    check(!snapshot(db).keys.contains { $0.hasSuffix(".tmp") }, "no temporary files left")
}

test("moving a plugin's only copy to another category") {
    let (db, file) = try filedOnlyDatabase()
    let options = OrganizerOptions(databaseURL: db)
    var p = try Organizer.scan(options)[0]
    p.categories = ["Reverb"]
    var removed: [URL] = []
    let r = try Organizer.refile(p, stale: ["By Category/EQ"], options: options) { urls in
        removed = urls
        urls.forEach { try? FileManager.default.removeItem(at: $0) }
        return []
    }
    let moved = db.appendingPathComponent("Effects/By Category/Reverb/Pro-Q 4.fst")
    check((try? Data(contentsOf: moved)) == Data("FLhd original".utf8), "in the new category")
    check(removed.map(\.lastPathComponent) == ["Pro-Q 4.fst"] && !FileManager.default.fileExists(atPath: file.path), "out of the old one")
    check(r.notRemoved.isEmpty && !Organizer.canUndo(databaseURL: db), "a replacing edit isn't left half undoable")
}

test("names that can't be folder names") {
    let (db, _) = try filedOnlyDatabase()
    let options = OrganizerOptions(databaseURL: db)
    var p = try Organizer.scan(options)[0]
    p.categories = ["Mid/Side"]; p.manufacturer = "A:B"
    _ = try Organizer.apply([p], options: options)
    let targets = Organizer.targets(p, options: options)
    check(targets == ["By Category/Mid-Side", "By Manufacturer/A-B"], "\(targets)")
    check(targets.allSatisfy { FileManager.default.fileExists(atPath: options.effectsURL.appendingPathComponent($0).path) }, "match the folders made")
}

test("the first look can come before FL Studio's first scan") {
    let options = OrganizerOptions(databaseURL: try makeDatabase())
    check(NewPlugins.find(options, known: []) == NewPlugins.find(options, known: nil), "not everything is new")
}

test("custom folder names") {
    let db = try makeDatabase()
    let fm = FileManager.default
    let effects = db.appendingPathComponent("Effects")
    let options = OrganizerOptions(databaseURL: db, categoryFolderName: "FX Types", manufacturerFolderName: "Brands")
    _ = try Organizer.apply(try Organizer.scan(options), options: options)
    check(fm.fileExists(atPath: effects.appendingPathComponent("FX Types/EQ/Pro-Q 4.fst").path), "FX Types folder")
    check(fm.fileExists(atPath: effects.appendingPathComponent("Brands/FabFilter/Pro-Q 4.fst").path), "Brands folder")
    check(!fm.fileExists(atPath: effects.appendingPathComponent("By Category").path), "default name not used")
}

test("all installed effects") {
    let db = try makeDatabase()
    let placements = try Organizer.scan(OrganizerOptions(databaseURL: db, source: .installed))
    check(placements.count == 3, "three plugins")
    check(placements.allSatisfy { $0.entry.companions.contains { $0.pathExtension == "nfo" } }, ".nfo copied along")
}

test("helpful errors") {
    let missing = URL(fileURLWithPath: "/nonexistent/Plugin database")
    do {
        _ = try Organizer.scan(OrganizerOptions(databaseURL: missing))
        check(false, "should throw for a missing database")
    } catch OrganizerError.databaseNotFound {
        check(true, "databaseNotFound")
    }
    let db = try makeDatabase()
    do {
        _ = try Organizer.undo(databaseURL: db)
        check(false, "should throw with nothing to undo")
    } catch OrganizerError.nothingToUndo {
        check(true, "nothingToUndo")
    }
}

test("usage counts songs, not autosaves") {
    let db = try makeDatabase()
    let fm = FileManager.default
    let projects = db.deletingLastPathComponent().appendingPathComponent("Projects")
    try fm.createDirectory(at: projects.appendingPathComponent("Backup"), withIntermediateDirectories: true)
    // Third-party plugin: stored like a preset (name + path). FL plugin: UTF-16 name.
    var song = Data("FLhd\u{0}FLdt\u{0}\u{11}FabFilter Pro-Q 47\u{0}/Library/Audio/Plug-Ins/VST3/FabFilter Pro-Q 4.vst38\u{0}".utf8)
    song.append("Fruity Limiter".data(using: .utf16LittleEndian)!)
    try song.write(to: projects.appendingPathComponent("My Song.flp"))
    try song.write(to: projects.appendingPathComponent("Backup/My Song (autosaved on 1-12-26 at 1h09)_2.flp"))
    try Data("FLhd\u{0}nothing here\u{0}".utf8).write(to: projects.appendingPathComponent("Empty Song.flp"))

    check(UsageScanner.songName(URL(fileURLWithPath: "/x/saydam (autosaved on 14-11-26 at 20h01)_2.flp")) == "saydam",
          "autosave name")
    check(UsageScanner.songCount(in: [projects]) == 2, "two songs, autosave grouped")

    var placements = try Organizer.scan(OrganizerOptions(databaseURL: db))
    let usage = UsageScanner.scan(folders: [projects], placements: placements)
    let byName = Dictionary(uniqueKeysWithValues: placements.map { ($0.entry.name, usage[$0.id]!) })
    check(byName["Pro-Q 4"]?.projects == 1, "Pro-Q 4 used in 1 song (autosave not double-counted)")
    check(byName["Pro-Q 4"]?.lastUsed != nil, "last used date")
    check(byName["Zork 9000"]?.projects == 0, "unused plugin")

    // A file shared by many plugins (WaveShell) must not count as all of them.
    placements = placements.map { p in
        var e = p
        e = Placement(entry: PluginEntry(name: p.entry.name, fst: p.entry.fst, companions: p.entry.companions,
                                         vendor: p.entry.vendor,
                                         pluginPath: "/Library/Audio/Plug-Ins/VST3/WaveShell1-VST3 16.0.vst3"),
                      manufacturer: p.manufacturer, categories: p.categories,
                      manufacturerBasis: p.manufacturerBasis, categoryBasis: p.categoryBasis)
        return e
    }
    try Data("x\u{0}/Library/Audio/Plug-Ins/VST3/WaveShell1-VST3 16.0.vst3\u{0}".utf8)
        .write(to: projects.appendingPathComponent("Waves Song.flp"))
    let shared = UsageScanner.scan(folders: [projects], placements: placements)
    let sharedHits = placements.filter { (shared[$0.id]?.projects ?? 0) > 0 }.map(\.entry.name)
    check(sharedHits.isEmpty, "shell path alone matches nobody, got \(sharedHits)")
}

test("removal finds the right files and refuses shared bundles") {
    let db = try makeDatabase()
    let fm = FileManager.default
    let effects = db.appendingPathComponent("Effects")
    let options = OrganizerOptions(databaseURL: db)
    _ = try Organizer.apply(try Organizer.scan(options), options: options)
    let placements = try Organizer.scan(options)
    let proQ = placements.first { $0.entry.name == "Pro-Q 4" }!
    let files = Remover.presetFiles(for: proQ, effects: effects)
    check(files.count == 3, "root + category + manufacturer copies, got \(files.count)")
    check(files.allSatisfy { $0.lastPathComponent == "Pro-Q 4.fst" }, "only this plugin's files")
    check(files.allSatisfy { fm.fileExists(atPath: $0.path) }, "files exist")

    let shell = Placement(entry: PluginEntry(name: "C4 Stereo", fst: proQ.entry.fst, companions: [], vendor: "Waves",
                                             pluginPath: "/Library/Audio/Plug-Ins/VST3/WaveShell1-VST3 16.0.vst3"),
                          manufacturer: "Waves", categories: ["Dynamics"], manufacturerBasis: .known, categoryBasis: .known)
    check(Remover.pluginBundles(for: shell, all: [shell]).blocked != nil, "WaveShell refused")
    let native = Placement(entry: PluginEntry(name: "Fruity Limiter", fst: proQ.entry.fst, companions: [], vendor: "Image-Line",
                                              pluginPath: "%FLPath%/Plugins/Fruity/Effects/Fruity Limiter/x.dylib"),
                           manufacturer: "Image-Line", categories: ["Dynamics"], manufacturerBasis: .known, categoryBasis: .known)
    check(Remover.pluginBundles(for: native, all: [native]).blocked == "Built into FL Studio", "stock plugin refused")
    check(!Remover.pluginRoots().contains { $0.path.contains("Avid") }, "Pro Tools AAX folder only searched when asked")
}

test("AU and VST3 versions count as the same plugin") {
    let db = try makeDatabase()
    let fm = FileManager.default
    // FL Studio's scan of the AU version: a component code and a different internal name.
    let au = db.appendingPathComponent("Installed/Effects/AudioUnit")
    try fm.createDirectory(at: au, withIntermediateDirectories: true)
    try Data("FLhd\u{0}FLdt\u{0}11.5.5\u{0}FbaFfmuap4QF\u{0}Pro-Q 48\u{0}FabFilter\u{0}".utf8)
        .write(to: au.appendingPathComponent("Pro-Q 4.fst"))
    try "ps_name=Pro-Q 4\nps_file_vendorname_0=FabFilter\n".write(to: au.appendingPathComponent("Pro-Q 4.nfo"),
                                                                   atomically: true, encoding: .utf8)
    let projects = db.deletingLastPathComponent().appendingPathComponent("Projects")
    try fm.createDirectory(at: projects, withIntermediateDirectories: true)
    // A song that only uses the AU version.
    try Data("FLhd\u{0}junk\u{0}FbaFfmuap4QF\u{0}Pro-Q 48\u{0}".utf8).write(to: projects.appendingPathComponent("AU Song.flp"))

    let options = OrganizerOptions(databaseURL: db)
    let placements = try Organizer.scan(options)
    let withFormats = UsageScanner.scan(folders: [projects], placements: placements, installedEffects: options.installedEffectsURL)
    let proQ = placements.first { $0.entry.name == "Pro-Q 4" }!
    check(withFormats[proQ.id]?.projects == 1, "AU song counts for Pro-Q 4")
    let zork = placements.first { $0.entry.name == "Zork 9000" }!
    check(withFormats[zork.id]?.projects == 0, "no false match")
}

test("Pro Tools, Logic and Ableton projects count too") {
    let db = try makeDatabase()
    let fm = FileManager.default
    let projects = db.deletingLastPathComponent().appendingPathComponent("Projects")
    try fm.createDirectory(at: projects.appendingPathComponent("Session File Backups"), withIntermediateDirectories: true)

    // Pro Tools: scrambled session. The scheme is a symmetric XOR, so scrambling = unscrambling plain text.
    var plain = [UInt8](repeating: 0, count: 0x14)
    plain[0x12] = 0x05; plain[0x13] = 0x4E
    plain += Array("\u{1}junk\u{0}<PluginName>Pro-Q 4</PluginName>\u{0}more\u{0}".utf8)
    plain += [UInt8](repeating: 0x41, count: 5000)   // long enough to cross a key change
    let scrambled = UsageScanner.unscrambleProTools(Data(plain))
    check(scrambled != plain, "session is scrambled")
    check(UsageScanner.unscrambleProTools(Data(scrambled)) == plain, "unscrambling restores the session")
    try Data(scrambled).write(to: projects.appendingPathComponent("Mix.ptx"))
    try Data(scrambled).write(to: projects.appendingPathComponent("Session File Backups/Mix.bak.051.ptx"))

    // Logic: a package with one project per alternative.
    let alt = projects.appendingPathComponent("Beat.logicx/Alternatives/000")
    try fm.createDirectory(at: alt, withIntermediateDirectories: true)
    try Data("\u{0}\u{3}Pro-Q 4\u{0}FabFilterPluginState\u{0}".utf8).write(to: alt.appendingPathComponent("ProjectData"))

    // Ableton: gzipped XML.
    let xml = Data(#"<Ableton><PluginDesc><Vst3PluginInfo><Name Value="Pro-Q 4" /></Vst3PluginInfo></PluginDesc></Ableton>"#.utf8)
    var gz = Data([0x1F, 0x8B, 0x08, 0x00, 0, 0, 0, 0, 0x00, 0x03])
    gz.append(try (xml as NSData).compressed(using: .zlib) as Data)
    gz.append(Data(repeating: 0, count: 8))
    check(UsageScanner.gunzip(gz) == xml, "gzip decoded")
    try gz.write(to: projects.appendingPathComponent("Live Set [2024-01-01 101010].als"))

    check(UsageScanner.songName(URL(fileURLWithPath: "/x/Mix.bak.051.ptx")) == "mix", "Pro Tools backup name")
    check(UsageScanner.songName(URL(fileURLWithPath: "/x/Live Set [2024-01-01 101010].als")) == "live set", "Ableton backup name")
    let found = UsageScanner.projects(in: [projects])
    check(found.count == 4, "4 project files, got \(found.count)")
    check(Set(found.map(\.song)) == ["mix", "beat", "live set"], "3 songs")

    let placements = try Organizer.scan(OrganizerOptions(databaseURL: db))
    let usage = UsageScanner.scan(folders: [projects], placements: placements)
    let proQ = usage[placements.first { $0.entry.name == "Pro-Q 4" }!.id]!
    check(proQ.projects == 3, "Pro-Q 4 in 3 songs, got \(proQ.projects)")
    check(proQ.songsByDAW == [.proTools: 1, .logic: 1, .ableton: 1], "one song per app, got \(proQ.songsByDAW)")
    check(proQ.songs.count == 3, "lists the 3 songs, got \(proQ.songs.map(\.name))")
    check(Set(proQ.songs.map(\.name)) == ["Mix", "Beat", "Live Set"], "song names as written")
    check(proQ.songs.first { $0.daw == .logic }?.project.pathExtension == "logicx", "Logic song opens the .logicx")
    check(proQ.songs.first { $0.daw == .proTools }?.project.lastPathComponent == "Mix.ptx" ||
          proQ.songs.first { $0.daw == .proTools }?.project.lastPathComponent == "Mix.bak.051.ptx", "Pro Tools song file")
    check(usage[placements.first { $0.entry.name == "Zork 9000" }!.id]?.projects == 0, "no false match")
}

test("project folders found by Spotlight are grouped") {
    let roots = UsageScanner.projectRoots([
        "/Users/a/Documents/Mixes/Song A/Song A.ptx",
        "/Users/a/Documents/Mixes/Song B/Backups/Song B.bak.001.ptx",
        "/Users/a/Music/Logic/Beat.logicx",
        "/Users/a/Library/Caches/x.flp",
        "/Volumes/SSD/Projects/2024/Hit.flp",
        "/Users/a/Music/Prod-Packs/Afro House/Demo.als",
        "/Users/a/Music/Sample Packs/X/Demo.flp",
        "/Users/a/Music/Loose Song.flp",
        "/Users/a/Library/Mobile Documents/com~apple~CloudDocs/My Mix/My Mix.ptx",
    ], home: "/Users/a")
    check(roots.map(\.path) == ["/Users/a/Documents/Mixes", "/Users/a/Music/Logic", "/Volumes/SSD/Projects"],
          "grouped roots, sample-pack demos skipped, got \(roots.map(\.path))")
}

test("instruments are organized with their own categories") {
    let db = try makeDatabase()
    let generators = db.appendingPathComponent("Generators")
    try FileManager.default.createDirectory(at: generators, withIntermediateDirectories: true)
    for name in ["Serum2", "FPC", "Mystery Strings Ensemble", "Zork Machine"] {
        try Data("FLhd\u{0}\u{7}\(name)\u{7}\u{0}".utf8).write(to: generators.appendingPathComponent("\(name).fst"))
    }
    var options = OrganizerOptions(databaseURL: db)
    options.kind = .instruments
    check(options.effectsURL.lastPathComponent == "Generators", "instruments live in Generators")
    let placements = try Organizer.scan(options)
    let byName = Dictionary(uniqueKeysWithValues: placements.map { ($0.entry.name, $0) })
    check(placements.count == 4, "only instruments, got \(placements.count)")
    check(byName["Serum2"]?.categories == ["Synth"] && byName["Serum2"]?.manufacturer == "Xfer Records", "Serum known")
    check(byName["FPC"]?.categories == ["Drums"], "FPC is drums")
    check(byName["Mystery Strings Ensemble"]?.categories == ["Orchestral"], "strings by name")
    check(byName["Zork Machine"]?.categories == ["Instrument"], "unknown falls back to Instrument")
    let report = try Organizer.apply(placements, options: options)
    check(report.copied > 0, "copied into Generators")
    check(FileManager.default.fileExists(atPath: generators.appendingPathComponent("By Category/Synth/Serum2.fst").path),
          "Generators/By Category/Synth/Serum2.fst")
    check(!FileManager.default.fileExists(atPath: db.appendingPathComponent("Effects/By Category").path), "Effects untouched")
    _ = try Organizer.undo(databaseURL: db, kind: .instruments)
    check(!FileManager.default.fileExists(atPath: generators.appendingPathComponent("By Category").path), "undo for instruments")
}

test("plugin formats") {
    check(PluginFormat(fileExtension: "component") == .au, "AU")
    check(PluginFormat(fileExtension: "VST3") == .vst3, "VST3")
    check(PluginFormat(fileExtension: "aaxplugin") == .aax, "AAX")
    check(PluginFormat(fileExtension: "dylib") == nil, "not a plugin")
    let db = try makeDatabase()
    let options = OrganizerOptions(databaseURL: db)
    let placements = try Organizer.scan(options)
    let measured = Remover.measure(placements, installedEffects: options.installedEffectsURL)
    let proQ = placements.first { $0.entry.name == "Pro-Q 4" }!
    check(measured[proQ.id]?.formats.contains(.vst3) == true, "VST3 known from FL Studio's scan")
}

test("plugin size") {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("size-\(UUID().uuidString).vst3")
    try FileManager.default.createDirectory(at: dir.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    try Data(repeating: 7, count: 50_000).write(to: dir.appendingPathComponent("Contents/bin"))
    let size = Remover.diskSize(dir)
    check(size >= 50_000, "bundle size counts its files, got \(size)")
}

test("FL Studio's own tools are built in, not missing") {
    let db = try makeDatabase()
    var options = OrganizerOptions(databaseURL: db)
    options.kind = .instruments
    try FileManager.default.createDirectory(at: options.effectsURL, withIntermediateDirectories: true)
    try Data("FLhd".utf8).write(to: options.effectsURL.appendingPathComponent("Audio Clip.fst"))
    let p = try Organizer.scan(options).first!
    let m = Remover.measure([p], installedEffects: options.installedEffectsURL)[p.id]
    check(m?.note == "Built into FL Studio" && m?.formats == [.builtIn], "Audio Clip: \(m?.note ?? "nil"), \(p.manufacturer)")
}

test("Size matching") {
    check(Remover.squash("RF-224 RVRB") == "rf224rvrb", "squash keeps letters and digits")
    check(Remover.wavesKey("C4 Stereo") == "c4", "Waves key drops the channel layout")
    let w = ["c6": URL(fileURLWithPath: "/W/C6.bundle"), "c4": URL(fileURLWithPath: "/W/C4.bundle"),
             "sslechannel": URL(fileURLWithPath: "/W/SSL E-Channel.bundle"), "paz": URL(fileURLWithPath: "/W/PAZ.bundle")]
    check(Remover.wavesBundle(for: "C4 Stereo", in: w)?.lastPathComponent == "C4.bundle", "Waves exact name")
    check(Remover.wavesBundle(for: "C6-SideChain Stereo", in: w)?.lastPathComponent == "C6.bundle", "Waves bundle by prefix")
    check(Remover.wavesBundle(for: "SSLChannel Stereo", in: w)?.lastPathComponent == "SSL E-Channel.bundle", "Waves alias")
    check(Remover.wavesBundle(for: "PAZ- Analyzer Stereo", in: w)?.lastPathComponent == "PAZ.bundle", "Waves PAZ")
    check(Remover.wavesBundle(for: "Unrelated Stereo", in: w) == nil, "no Waves bundle for unknown names")
}

test("newly installed plugins") {
    let db = try makeDatabase()
    let fm = FileManager.default
    var options = OrganizerOptions(databaseURL: db)
    let vst3 = options.installedEffectsURL.appendingPathComponent("VST3")
    func install(_ name: String, in dir: URL) throws {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("FLhd".utf8).write(to: dir.appendingPathComponent("\(name).fst"))
    }
    try install("Old Unused", in: vst3)
    let first = NewPlugins.find(options, known: nil)
    check(first.new.isEmpty, "nothing is new on the first look")
    try install("RF Strip", in: vst3)
    let second = NewPlugins.find(options, known: first.known)
    check(second.new == ["rf strip"], "only the plugin installed since is new, got \(second.new)")
    check(NewPlugins.find(options, known: second.known).new == ["rf strip"], "still new until it's dealt with")

    let before = try Organizer.scan(options).map(\.entry.name)
    check(!before.contains("RF Strip"), "not listed without newNames")
    options.newNames = second.new
    let after = try Organizer.scan(options)
    check(after.count == before.count + 1, "only the new plugin is added")
    let p = after.first { $0.entry.name == "RF Strip" }!
    check(p.currentFolders.isEmpty, "in no folder yet")
    _ = try Organizer.apply([p], options: options)
    let third = NewPlugins.find(options, known: second.known)
    check(third.new.isEmpty && third.known.contains("rf strip"), "no longer new once in a folder")

    try install("Flagged", in: options.installedEffectsURL.appendingPathComponent("New"))
    check(NewPlugins.find(options, known: nil).new == ["flagged"], "FL Studio's New folder counts on the first look")

    let bundles = fm.temporaryDirectory.appendingPathComponent("bundles-\(UUID().uuidString)")
    let urls = ["Fresh.vst3", "Mystery Verb.vst3", "notes.txt"].map { bundles.appendingPathComponent($0) }
    for u in urls { try fm.createDirectory(at: u, withIntermediateDirectories: true) }
    func scanned(_ date: Date) throws {
        for d in try fm.contentsOfDirectory(at: options.installedEffectsURL, includingPropertiesForKeys: nil) {
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: d.path)
        }
    }
    try scanned(Date(timeIntervalSinceNow: -3600))
    check(NewPlugins.notScannedYet(databaseURL: db, bundles: urls) == ["Fresh"], "unknown plugin added after the last scan")
    try scanned(Date(timeIntervalSinceNow: 3600))
    check(NewPlugins.notScannedYet(databaseURL: db, bundles: urls).isEmpty, "nothing pending after a scan")
}

print("\n\(checks - failures)/\(checks) checks passed")
exit(failures == 0 ? 0 : 1)
