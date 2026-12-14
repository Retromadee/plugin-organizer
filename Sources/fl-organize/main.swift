import Foundation
import OrganizerCore

let usage = """
fl-organize: sort FL Studio effect presets into Pro Tools-style folders.

Creates "By Category" and "By Manufacturer" folders inside FL Studio's
Plugin database/Effects folder. Without --apply it only shows the plan.

USAGE
  fl-organize [options]

OPTIONS
  --apply             Create the folders (default: preview only)
  --new               Only plugins installed since you last looked in the app.
                      Also names plugins FL Studio hasn't scanned yet
  --only NAME         Only this plugin (repeatable), e.g. --only "Pro-Q 4"
  --instruments       Organize instruments (FL Studio's Generators) instead of effects
  --installed         Use every effect FL Studio has scanned, not just the
                      presets in your Effects folder
  --move-to-default   After copying, move the loose presets in Effects into
                      Effects/Default so the top level stays clean
  --overwrite         Replace copies that already exist
  --undo              Remove what the last run created and put moved files back.
                      Asks first; add --yes to skip the question
  --category-folder NAME      Name of the categories folder
  --manufacturer-folder NAME  Name of the manufacturers folder
                      (default: the names set in the app, or "By Category" and
                      "By Manufacturer")
  --db PATH           Plugin database folder (default: auto-detected)
  --overrides FILE    JSON of corrections, e.g.
                      {"My Plugin": {"categories": ["EQ"], "manufacturer": "Acme"}}
                      (default: the app's overrides, if any)
  --list              Print every plugin with its folders
  --usage             Count how many songs use each plugin (FL Studio, Pro Tools,
                      Logic and Ableton projects). Reads FL Studio's own
                      Projects folder, or the ones given with --projects
  --projects PATH     A projects folder to read for --usage (repeatable)
  --sizes             List plugins by disk space (all formats, AAX included)
  --version           Show the version
  -h, --help          Show this help
"""

var args = Array(CommandLine.arguments.dropFirst())
func flag(_ name: String) -> Bool {
    if let i = args.firstIndex(of: name) { args.remove(at: i); return true }
    return false
}
func value(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

if flag("-h") || flag("--help") { print(usage); exit(0) }
if flag("--version") {
    // The build script puts the version inside the program.
    print("fl-organize \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "(development build)")")
    exit(0)
}
let apply = flag("--apply")
let onlyNew = flag("--new")
let yes = flag("--yes")
var only: [String] = []
while let name = value("--only") { only.append(name) }
let installed = flag("--installed")
let kind: PluginKind = flag("--instruments") ? .instruments : .effects
let moveToDefault = flag("--move-to-default")
let overwrite = flag("--overwrite")
let undo = flag("--undo")
let list = flag("--list")
let showUsage = flag("--usage")
let showSizes = flag("--sizes")
var projectFolders: [URL] = []
while let p = value("--projects") { projectFolders.append(URL(fileURLWithPath: (p as NSString).expandingTildeInPath)) }
let dbPath = value("--db")
let overridesPath = value("--overrides")
let settings = AppSettings.load()
let categoryFolder = value("--category-folder") ?? settings.categoryFolderName
let manufacturerFolder = value("--manufacturer-folder") ?? settings.manufacturerFolderName
if !args.isEmpty { fail("unknown option \(args[0]). See --help.") }

guard let db = dbPath.map({ URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }) ?? Organizer.defaultDatabaseURL() else {
    fail("couldn't find FL Studio's Plugin database. Pass it with --db.")
}

do {
    if undo {
        guard let info = Organizer.undoInfo(databaseURL: db, kind: kind) else { throw OrganizerError.nothingToUndo }
        if !yes {
            guard isatty(STDIN_FILENO) == 1 else { fail("--undo asks first. Add --yes to run it from a script.") }
            print("\(info.explanation)\nUndo? [y/N] ", terminator: "")
            fflush(stdout)
            guard ["y", "yes"].contains((readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased()) else {
                print("Nothing changed.")
                exit(0)
            }
        }
        let report = try Organizer.undo(databaseURL: db, kind: kind)
        print("Undone: \(report.summary)")
        exit(0)
    }

    let overrides = overridesPath.map { Organizer.loadOverrides(from: URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)) }
        ?? Organizer.loadOverrides()
    var options = OrganizerOptions(databaseURL: db, source: installed ? .installed : .favorites,
                                   moveOriginalsToDefault: moveToDefault, overwrite: overwrite,
                                   overrides: overrides, categoryFolderName: categoryFolder,
                                   manufacturerFolderName: manufacturerFolder)
    options.kind = kind
    // New plugins are listed even though they aren't in your folders yet, as in the app.
    let found = NewPlugins.find(options, known: settings.knownPlugins[kind.folderName])
    options.newNames = found.new

    print("Plugin database: \(db.path)")
    if onlyNew {
        let waiting = NewPlugins.notScannedYet(databaseURL: db)
        if !waiting.isEmpty {
            print("Installed, but FL Studio hasn't scanned yet: \(waiting.joined(separator: ", "))")
            print("In FL Studio, open Options > Manage plugins and click Find installed plugins, then run this again.")
        }
        if found.new.isEmpty { print("No new plugins."); exit(0) }
    }

    var placements = try Organizer.scan(options)
    if onlyNew { placements = placements.filter { found.new.contains($0.entry.name.lowercased()) } }
    if !only.isEmpty {
        let picked = Organizer.select(only, from: placements)
        if !picked.unknown.isEmpty {
            fail("no plugin called \(picked.unknown.joined(separator: ", ")). See the names with --list"
                + (installed || onlyNew ? "." : ", or add --installed to look in everything FL Studio has scanned."))
        }
        placements = picked.found
    }
    print("Presets: \(placements.count)\n")

    if list || onlyNew || !only.isEmpty {
        for p in placements {
            print("\(p.entry.name)\t\(p.categories.joined(separator: ", "))\t\(p.manufacturer)\t(\(p.categoryBasis.title))")
        }
        print("")
    }

    if showSizes {
        let measured = Remover.measure(placements, installedEffects: options.installedEffectsURL)
        var files: [String: Int64] = [:]
        for m in measured.values { files.merge(m.files) { a, _ in a } }
        let total = files.values.reduce(0, +)
        let fmt = ByteCountFormatter()
        print("Plugin files take \(fmt.string(fromByteCount: total)) (\(measured.values.filter { $0.size != nil }.count) plugins measured):")
        for p in placements.sorted(by: { (measured[$0.id]?.size ?? -1) > (measured[$1.id]?.size ?? -1) }) {
            let m = measured[p.id]
            let note = m?.note.map { "\t(\($0))" } ?? ""
            print("  \(m?.size.map(fmt.string(fromByteCount:)) ?? "-")\t\(p.entry.name)\(note)")
        }
        print("")
    }

    if showUsage {
        let folders = projectFolders.isEmpty ? UsageScanner.defaultProjectFolders : projectFolders
        let report = UsageScanner.report(folders: folders, placements: placements,
                                         installedEffects: options.installedEffectsURL)
        let usage = report.usage
        let files = report.songs
        let perDAW = report.songsByDAW.sorted { $0.value > $1.value }
            .map { "\($0.key.rawValue) \($0.value)" }.joined(separator: ", ")
        let df = DateFormatter(); df.dateStyle = .medium
        print("Usage across \(files) songs (\(perDAW)):")
        for p in placements.sorted(by: { (usage[$0.id]?.projects ?? 0) > (usage[$1.id]?.projects ?? 0) }) {
            let u = usage[p.id] ?? PluginUsage()
            print("  \(u.projects)\t\(u.lastUsed.map(df.string(from:)) ?? "never")\t\(p.entry.name)")
        }
        print("")
    }

    func table(_ title: String, _ counts: [String: Int]) {
        print(title)
        for (name, n) in counts.sorted(by: { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }) {
            print("  \(name): \(n)")
        }
        print("")
    }
    var cats: [String: Int] = [:], makers: [String: Int] = [:]
    for p in placements {
        p.categories.forEach { cats[$0, default: 0] += 1 }
        makers[p.manufacturer, default: 0] += 1
    }
    table("By Category", cats)
    table("By Manufacturer", makers)

    let missing = placements.filter { p in
        let targets = p.categories.map { "\(categoryFolder)/\($0)" } + ["\(manufacturerFolder)/\(p.manufacturer)"]
        return !targets.allSatisfy(p.currentFolders.contains)
    }
    print(missing.isEmpty ? "Everything is already in its folders.\n"
                          : "\(placements.count - missing.count) already in place, \(missing.count) to add.\n")

    let guesses = placements.filter { $0.categoryBasis == .fallback || $0.manufacturer == "Unknown" }
    if !guesses.isEmpty {
        print("Worth checking (no match found): " + guesses.map(\.entry.name).joined(separator: ", "))
        print("")
    }

    if apply {
        let report = try Organizer.apply(placements, options: options)
        report.messages.forEach { print($0) }
        print("Done: \(report.summary). Restart FL Studio or refresh the plugin browser to see the folders.")
    } else {
        print("Preview only. Run again with --apply to create the folders.")
    }
} catch {
    fail(error.localizedDescription)
}
