import Foundation
import OrganizerCore
import SwiftUI

// MARK: - Sheets

struct FolderNamesSheet: View {
    @Binding var category: String
    @Binding var manufacturer: String
    var existing: [String] = []
    let onDone: () -> Void

    private func missing(_ name: String, _ fallback: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespaces)
        return !existing.isEmpty && !existing.contains(n.isEmpty ? fallback : n)
    }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Folder names").font(.title3.bold())
            Text("Plugins are sorted into these two folders inside FL Studio's Effects and Generators (instruments) folders. If you already have folders with other names, type those names so they're recognised.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Categories folder", text: $category, prompt: Text(OrganizerOptions.defaultCategoryFolderName))
                TextField("Manufacturers folder", text: $manufacturer, prompt: Text(OrganizerOptions.defaultManufacturerFolderName))
            }
            if missing(category, OrganizerOptions.defaultCategoryFolderName)
                || missing(manufacturer, OrganizerOptions.defaultManufacturerFolderName) {
                Label("A folder named here doesn't exist yet, so your plugins will look unorganized. Folders you have: \(existing.joined(separator: ", ")).",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Use defaults") {
                    category = OrganizerOptions.defaultCategoryFolderName
                    manufacturer = OrganizerOptions.defaultManufacturerFolderName
                }
                Spacer()
                Button("Done") { onDone(); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

struct EditSheet: View {
    let placement: Placement
    let categories: [String]
    let onSave: (String, [String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var manufacturer = ""
    @State private var selected: Set<String> = []
    @State private var extra: [String] = []
    @State private var newCategory = ""

    private var options: [String] { categories + extra.filter { !categories.contains($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(placement.name).font(.title3.bold())
            if let path = placement.entry.pluginPath {
                Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            if placement.manufacturer == "Unknown" {
                TextField("Manufacturer", text: $manufacturer, prompt: Text("Who makes this plugin?"))
            } else {
                LabeledContent("Manufacturer") {
                    Text(manufacturer).foregroundStyle(.secondary).textSelection(.disabled)
                }
            }
            Text("Categories").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), alignment: .leading)], alignment: .leading) {
                ForEach(options, id: \.self) { cat in
                    Toggle(cat, isOn: Binding(
                        get: { selected.contains(cat) },
                        set: { on in if on { selected.insert(cat) } else { selected.remove(cat) } }
                    ))
                }
            }
            HStack {
                TextField("New category name", text: $newCategory)
                    .onSubmit(addCategory)
                Button("Add", action: addCategory)
                    .disabled(newCategory.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("Saving puts the plugin in these folders right away. A copy in a category or manufacturer folder it no longer belongs to goes to the Trash. The manufacturer comes from the plugin itself and can only be set when it's unknown. Your edits are remembered for next time.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    onSave(manufacturer.trimmingCharacters(in: .whitespaces), options.filter(selected.contains))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selected.isEmpty || manufacturer.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            manufacturer = placement.manufacturer
            selected = Set(placement.categories)
            extra = placement.categories
        }
    }

    private func addCategory() {
        guard !newCategory.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let name = Classifier.folderName(newCategory)
        if !options.contains(name) { extra.append(name) }
        selected.insert(name)
        newCategory = ""
    }
}

struct ProjectFoldersSheet: View {
    @ObservedObject var model: ViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Project folders").font(.title3.bold())
            Text("Usage is worked out by reading your projects from FL Studio (.flp), Pro Tools (.ptx), Logic Pro (.logicx) and Ableton Live (.als). Add every folder where you keep projects, iCloud Drive included. Autosaves and backups count toward their song. Projects are only read, never changed.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List {
                ForEach(model.projectFolders, id: \.self) { url in
                    HStack {
                        Image(systemName: "folder")
                        Text((url.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button(role: .destructive) {
                            model.projectFolders.removeAll { $0 == url }
                        } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                    }
                }
            }
            .frame(minHeight: 140)
            if !model.cloudOnly.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "icloud.and.arrow.down").foregroundStyle(Theme.accent)
                    Text("\(model.cloudOnly.count) projects are only in iCloud, so they aren't counted yet. Downloading them uses space on this Mac.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(model.downloading ? "Downloading…" : "Download from iCloud") { model.downloadFromICloud() }
                        .disabled(model.downloading)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.accent.opacity(0.08)))
            }
            HStack {
                Button("Add Folder…") { model.addProjectFolder() }
                Button(model.findingProjects ? "Searching…" : "Find Automatically") { model.findProjectFolders() }
                    .disabled(model.findingProjects)
                    .help("Uses Spotlight to find folders with projects from any of these apps")
                if !model.songsPerDAW.isEmpty {
                    Text(DAW.allCases.compactMap { d in model.songsPerDAW[d].map { "\(d.rawValue) \($0)" } }
                        .joined(separator: " • "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button("Done") { model.scanUsage(); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

struct RemoveSheet: View {
    let plan: ViewModel.RemovalPlan
    let onConfirm: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var includeAAX = false

    private var shownFiles: [URL] { plan.files + (includeAAX ? plan.aaxFiles : []) }
    private var bytes: Int64 { plan.bytes + (includeAAX ? plan.aaxBytes : 0) }

    private var title: String {
        plan.mode == .presets ? "Remove from FL Studio's lists" : "Uninstall plugins"
    }
    private var explanation: String {
        plan.mode == .presets
            ? "These preset files will be moved to the Trash, so the plugins disappear from your folders in FL Studio's browser. The plugins stay installed and can still be found in FL Studio's plugin database."
            : "These plugin files will be moved to the Trash. The plugins will no longer load in FL Studio or other apps that use VST, AU or CLAP. Projects that use them will show them as missing."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: plan.mode == .presets ? "minus.circle" : "trash")
                .font(.title3.bold())
            Text(explanation).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !plan.aaxFiles.isEmpty {
                Toggle("Also remove the Pro Tools (AAX) versions (\(plan.aaxFiles.count), \(byteFormat.string(fromByteCount: plan.aaxBytes)))",
                       isOn: $includeAAX)
            }
            if !shownFiles.isEmpty {
                Text("\(shownFiles.count) \(shownFiles.count == 1 ? "file" : "files") from \(plan.plugins.count) \(plan.plugins.count == 1 ? "plugin" : "plugins"), freeing \(byteFormat.string(fromByteCount: bytes)):")
                    .font(.headline)
                List(shownFiles, id: \.self) { url in
                    Text((url.path as NSString).abbreviatingWithTildeInPath)
                        .font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                }
                .frame(minHeight: 120, maxHeight: 220)
            }
            if !plan.blocked.isEmpty {
                Text("Skipped:").font(.headline)
                ForEach(plan.blocked, id: \.name) { item in
                    Text("\(item.name): \(item.reason)").font(.caption).foregroundStyle(.orange)
                }
            }
            Text("Everything goes to the Trash. To undo, open the Trash and choose Put Back.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Move to Trash", role: .destructive) { onConfirm(includeAAX); dismiss() }
                    .disabled(shownFiles.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}

/// Review before organizing: exactly which plugins get copied, and into which folders.
struct OrganizeSheet: View {
    let plan: ViewModel.OrganizePlan
    let targets: (Placement) -> [String]
    let onConfirm: ([Placement]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<Placement.ID> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Organize \(plan.items.count) \(plan.items.count == 1 ? "plugin" : "plugins")").font(.title3.bold())
            Text("Each plugin's preset is copied into its category and manufacturer folders. Folders it's already in are left as they are, and nothing is moved or deleted. Untick any you don't want.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List(plan.items) { p in
                HStack(alignment: .top, spacing: 10) {
                    Toggle("", isOn: Binding(
                        get: { chosen.contains(p.id) },
                        set: { if $0 { chosen.insert(p.id) } else { chosen.remove(p.id) } }
                    ))
                    .labelsHidden()
                    VStack(alignment: .leading, spacing: 3) {
                        Text(p.entry.name).fontWeight(.medium)
                        ForEach(targets(p), id: \.self) { folder in
                            let done = p.currentFolders.contains(folder)
                            Label(folder, systemImage: done ? "checkmark.circle" : "plus.circle")
                                .font(.caption)
                                .foregroundStyle(done ? Color.secondary : Theme.accent)
                                .help(done ? "Already there" : "Will be added")
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(minHeight: 220, maxHeight: 380)
            HStack {
                Button(chosen.count == plan.items.count ? "Untick All" : "Tick All") {
                    chosen = chosen.count == plan.items.count ? [] : Set(plan.items.map(\.id))
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Organize \(chosen.count)") {
                    onConfirm(plan.items.filter { chosen.contains($0.id) })
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear { chosen = Set(plan.items.map(\.id)) }
    }
}
