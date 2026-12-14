import AppKit
import Foundation
import OrganizerCore
import SwiftUI

/// Sortable text for the plugin list.
extension Placement {
    var name: String { entry.name }
    var categoryText: String { categories.joined(separator: ", ") }
    var basisText: String { categoryBasis.title }
}

let dateFormat: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "d MMM yyyy"
    return f
}()

/// What the sidebar has selected.
enum Scope: Hashable {
    case all, newlyInstalled, mostUsed, rarelyUsed, neverUsed, needsCheck, largest
    case folder(String)
    case format(PluginFormat)
    case daw(DAW)
    case category(String)

    var title: String {
        switch self {
        case .all: return "All plugins"
        case .mostUsed: return "Most used"
        case .rarelyUsed: return "Rarely used"
        case .neverUsed: return "Not in any project"
        case .needsCheck: return "Needs a check"
        case .newlyInstalled: return "New"
        case .largest: return "Largest plugins"
        case .folder(let path): return (path as NSString).lastPathComponent
        case .format(let f): return f == .builtIn ? "Built into FL Studio" : "\(f.rawValue) plugins"
        case .daw(let d): return "Used in \(d.rawValue)"
        case .category(let c): return c
        }
    }
}

enum SortKey: String, CaseIterable {
    case name = "Plugin", maker = "Manufacturer", category = "Category", usage = "Used in", lastUsed = "Last used",
         size = "Size", status = "Status"
}

/// Plugins at least this big show under "Largest plugins".
let largeSize: Int64 = 100_000_000

let byteFormat: ByteCountFormatter = {
    let f = ByteCountFormatter()
    f.countStyle = .file
    return f
}()

enum Layout { case list, grid }

struct ContentView: View {
    @StateObject private var model = ViewModel()
    @ObservedObject private var updater = Updater.shared
    @State private var search = ""
    /// What was typed, without spaces around it.
    private var query: String { search.trimmingCharacters(in: .whitespaces) }
    @State private var selection = Set<Placement.ID>()
    @State private var scope: Scope = .all
    @State private var sortKey: SortKey = .name
    @State private var ascending = true
    @State private var layout: Layout = .list
    @State private var showSidebar = true
    @State private var showProjects = false
    @State private var confirmUndo = false
    @State private var showFolderNames = false
    @State private var songsFor: Placement?
    /// Finder-style selection: the row shift-selection extends from, and the row the arrow keys move.
    @State private var anchor: Placement.ID?
    @State private var cursor: Placement.ID?
    @State private var wide = true
    @AppStorage("appearance") private var appearance = "light"
    /// Each folder or list remembers its sort and how far down you scrolled.
    @State private var views = ViewMemory()
    @State private var shownScope: Scope = .all

    // MARK: Data for the current view

    private func inScope(_ p: Placement, _ scope: Scope) -> Bool {
        switch scope {
        case .all: return true
        case .mostUsed: return (p.projectCount ?? 0) >= 10
        case .rarelyUsed: return (1...2).contains(p.projectCount ?? -1)
        case .neverUsed: return p.projectCount == 0
        case .needsCheck: return model.needsCheck(p)
        case .newlyInstalled: return model.isNew(p)
        case .largest: return (p.size ?? 0) >= largeSize
        case .folder(let path): return p.currentFolders.contains { $0 == path || $0.hasPrefix(path + "/") }
        case .format(let f): return p.formats.contains(f)
        case .daw(let d): return (p.songsByDAW[d] ?? 0) > 0
        case .category(let c): return model.categoryFolders(p).contains(c)
        }
    }

    private func count(_ scope: Scope) -> Int { model.placements.filter { inScope($0, scope) }.count }

    private var rows: [Placement] {
        var list = model.placements.filter { inScope($0, scope) }
        if !query.isEmpty {
            list = list.filter {
                $0.name.localizedCaseInsensitiveContains(query)
                    || $0.manufacturer.localizedCaseInsensitiveContains(query)
                    || $0.categoryText.localizedCaseInsensitiveContains(query)
            }
        }
        let rank = { (p: Placement) -> Int in
            (model.inCategory(p) ? 4 : 0) + (model.status(p) == .complete ? 1 : 0)
        }
        list.sort { a, b in
            let order: ComparisonResult
            switch sortKey {
            case .name: order = a.name.localizedStandardCompare(b.name)
            case .maker: order = a.manufacturer.localizedStandardCompare(b.manufacturer)
            case .category: order = a.categoryText.localizedStandardCompare(b.categoryText)
            case .usage: order = compare(a.projectCount ?? -1, b.projectCount ?? -1)
            case .lastUsed: order = compare(a.lastUsed ?? .distantPast, b.lastUsed ?? .distantPast)
            case .size: order = compare(a.size ?? -1, b.size ?? -1)
            case .status: order = compare(rank(a), rank(b))
            }
            if order == .orderedSame { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
        return list
    }

    private func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
    }

    private var allNodes: [FolderNode] {
        func walk(_ nodes: [FolderNode]) -> [FolderNode] { nodes.flatMap { [$0] + walk($0.children ?? []) } }
        return walk(model.tree)
    }

    /// Folders shown as cards: the selected folder's subfolders, or the top level.
    private var cardFolders: [FolderNode] {
        if case .folder(let path) = scope {
            return allNodes.first { $0.path == path }?.children ?? []
        }
        return scope == .all ? model.tree : []
    }

    // MARK: Body

    var body: some View {
        HStack(spacing: 0) {
            if showSidebar {
                Sidebar(model: model, scope: $scope, count: count, showSidebar: $showSidebar,
                        showProjects: $showProjects, showFolderNames: $showFolderNames)
                    .frame(width: 256)
                    .transition(.move(edge: .leading))
            }
            panel
                .padding(.vertical, 10)
                .padding(.trailing, 10)
                .padding(.leading, showSidebar ? 0 : 10)
        }
        .background(Theme.canvas.ignoresSafeArea())
        .foregroundStyle(Theme.ink)
        .preferredColorScheme(appearance == "light" ? .light : (appearance == "dark" ? .dark : nil))
        .onAppear {
            model.scan()
            updater.checkInBackground()
        }
        .alert("Undo the last run?", isPresented: $confirmUndo) {
            Button("Undo", role: .destructive) { model.undo() }
            Button("Cancel", role: .cancel) {}
        } message: { Text(model.undoDescription) }
        .onReceive(NotificationCenter.default.publisher(for: .rescanPlugins)) { _ in
            if !model.busy { model.rescan() }
        }
        .sheet(isPresented: $updater.showSheet) { UpdateSheet(updater: updater) }
        .onChange(of: model.kind) { _ in
            scope = .all
            selection.removeAll()
        }
        .onChange(of: scope) { _ in selection.removeAll() }
        .sheet(item: $songsFor) { p in SongsSheet(placement: p) }
        .sheet(item: $model.organizePlan) { plan in
            OrganizeSheet(plan: plan, targets: model.targets) { chosen in
                model.organize(chosen)
                selection.removeAll()
            }
        }
        .sheet(item: $model.editing) { placement in
            EditSheet(placement: placement, categories: model.allCategories) { maker, cats in
                for c in cats where !model.allCategories.contains(c) { model.addCustomCategory(c) }
                model.save(placement, manufacturer: maker, categories: cats)
            }
        }
        .sheet(item: $model.removalPlan) { plan in
            RemoveSheet(plan: plan) { includeAAX in model.performRemoval(plan, includeAAX: includeAAX); selection.removeAll() }
        }
        .sheet(isPresented: $showProjects) { ProjectFoldersSheet(model: model) }
        .sheet(isPresented: $showFolderNames) {
            FolderNamesSheet(category: $model.categoryFolderName, manufacturer: $model.manufacturerFolderName,
                             existing: model.existingTopFolders) {
                model.scan()
            }
        }
        .alert("Heads up", isPresented: Binding(
            get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    /// Shown when a folder name in the settings doesn't exist, which makes organized plugins look unorganized.
    private var folderNameWarning: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text("No folder named \(model.missingFolderNames.map { "“\($0)”" }.joined(separator: " or ")) in FL Studio's \(model.kind.folderName) folder, so plugins look unorganized. Check the folder names.")
                .font(.callout)
            Spacer()
            Button("Folder names…") { showFolderNames = true }.buttonStyle(SoftButtonStyle())
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Color.orange.opacity(0.1))
    }

    /// Plugins installed since FL Studio's last scan: only FL Studio can add them to its list.
    private var notScannedNotice: some View {
        let names = model.notScannedYet
        let shown = names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " and \(names.count - 3) more" : "")
        return HStack(spacing: 10) {
            Image(systemName: "sparkles").foregroundStyle(Theme.accent)
            Text("\(shown): installed, but FL Studio hasn't scanned \(names.count == 1 ? "it" : "them") yet. In FL Studio, open Options → Manage plugins and click Find installed plugins, then click Rescan here.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
                .help(names.joined(separator: ", "))
            Spacer()
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Theme.accent.opacity(0.08))
    }

    private var panel: some View {
        VStack(spacing: 0) {
            topBar
            Divider().overlay(Theme.hairline)
            titleRow
            Divider().overlay(Theme.hairline)
            if !model.missingFolderNames.isEmpty { folderNameWarning }
            if !model.notScannedYet.isEmpty { notScannedNotice }
            ScrollViewReader { proxy in
            ScrollView {
                // The column header stays pinned at the top while the list scrolls.
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Color.clear.frame(height: 20).id(ViewMemory.top)  // the top padding, so scrolling here shows it
                    if !cardFolders.isEmpty { folderCards.padding(.bottom, 22) }
                    Section {
                        if layout == .list { listRows } else { gridRows }
                    } header: {
                        pinnedHeader
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
            }
            .coordinateSpace(name: ViewMemory.space)
            .onChange(of: cursor) { id in
                if let id { withAnimation(.easeOut(duration: 0.1)) { proxy.scrollTo(id) } }
            }
            .onChange(of: scope) { new in
                // Remember how the folder you're leaving looked, then put the new one back as you left it.
                views.saved[shownScope] = .init(sortKey: sortKey, ascending: ascending, topRow: views.top(in: shownScope))
                shownScope = new
                let state = views.saved[new]
                if let state {
                    sortKey = state.sortKey; ascending = state.ascending
                } else if new == .largest {
                    sortKey = .size; ascending = false
                }
                DispatchQueue.main.async {
                    proxy.scrollTo(state?.topRow ?? ViewMemory.top, anchor: .top)
                }
            }
            }
            .background(KeyCatcher(handler: handleKey))
            .overlay {
                if model.busy && model.placements.isEmpty { ProgressView() }
            }
            footer
        }
        .environment(\.noProjectFolders, model.projectFolders.isEmpty)
        .background(GeometryReader { g in
            Color.clear.onAppear { wide = g.size.width > Columns.wideFrom }
                .onChange(of: g.size.width) { wide = $0 > Columns.wideFrom }
        })
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.panel))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.04), radius: 10, y: 2)
    }

    // MARK: Breadcrumb bar

    private var crumbs: [(title: String, scope: Scope)] {
        var out: [(String, Scope)] = [(model.kind.title, .all)]
        switch scope {
        case .all: break
        case .folder(let path):
            var built = ""
            for part in path.split(separator: "/") {
                built += built.isEmpty ? String(part) : "/" + part
                out.append((String(part), .folder(built)))
            }
        default: out.append((scope.title, scope))
        }
        return out
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            if !showSidebar {
                Button { withAnimation(.easeOut(duration: 0.2)) { showSidebar = true } } label: {
                    Image(systemName: "sidebar.left")
                }
                .buttonStyle(.plain).foregroundStyle(Theme.muted)
                .help("Show sidebar")
                .padding(.leading, 64)
            }
            Image(systemName: "doc.on.doc").foregroundStyle(Theme.muted)
            ForEach(Array(crumbs.enumerated()), id: \.offset) { i, crumb in
                if i > 0 { Circle().fill(Theme.faint).frame(width: 3, height: 3) }
                Button(crumb.title) { scope = crumb.scope }
                    .buttonStyle(.plain)
                    .foregroundStyle(i == crumbs.count - 1 ? Theme.ink : Theme.muted)
                    .fontWeight(i == crumbs.count - 1 ? .medium : .regular)
            }
            Spacer(minLength: 16)
            if let r = updater.available {
                Button { updater.showSheet = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.circle.fill")
                        Text("Update to \(r.version)").fontWeight(.medium)
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(Capsule().fill(Theme.accent))
                }
                .buttonStyle(.plain)
                .help("A new version of Plugin Organizer is available")
                .transition(.scale.combined(with: .opacity))
            }
            Button { model.rescan() } label: {
                HStack(spacing: 6) {
                    if model.busy { ProgressView().controlSize(.mini) } else { Image(systemName: "arrow.clockwise") }
                    Text("Rescan")
                }
                .font(.system(size: 13))
                .padding(.horizontal, 11).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 9).fill(Theme.chip))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.busy)
            .help("Look for newly installed plugins (⌘R)")
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                TextField("Search plugins", text: $search).textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(Theme.faint)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(width: 220)
            .background(RoundedRectangle(cornerRadius: 9).fill(Theme.chip))
        }
        .font(.system(size: 13.5))
        .padding(.horizontal, 22)
        .frame(height: 54)
    }

    // MARK: Title row

    private var titleRow: some View {
        HStack(spacing: 14) {
            Text(scope.title).font(.system(size: 21, weight: .semibold))
            Rectangle().fill(Theme.hairline).frame(width: 1, height: 18)
            HStack(spacing: 2) {
                layoutButton(.list, "List", "list.bullet")
                layoutButton(.grid, "Grid", "square.grid.2x2.fill")
            }
            Spacer()
            Picker("Show", selection: $model.source) {
                ForEach(SourceMode.allCases, id: \.self) { Text($0.title(for: model.kind)).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            Menu {
                Toggle("Move loose presets into “Default”", isOn: $model.moveOriginals)
                    .disabled(model.source != .favorites)
                Toggle("Replace existing copies", isOn: $model.overwrite)
                Divider()
                Button("Folder names…") { showFolderNames = true }
                Button("Project folders…") { showProjects = true }
                Button("Choose plugin database…") { model.chooseDatabase() }
                Picker("Appearance", selection: $appearance) {
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                    Text("Match system").tag("system")
                }
                Divider()
                Button("Undo last run…") { confirmUndo = true }.disabled(!model.canUndo || model.busy)
                Button("Show in Finder") { model.reveal() }.disabled(model.databaseURL == nil)
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Options")
        }
        .padding(.horizontal, 24)
        .frame(height: 64)
    }

    private func layoutButton(_ value: Layout, _ title: String, _ icon: String) -> some View {
        Button { layout = value } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 13.5, weight: .medium))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .foregroundStyle(layout == value ? Theme.ink : Theme.muted)
                .background(RoundedRectangle(cornerRadius: 9).fill(layout == value ? Theme.chip : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Folder cards

    private var folderCards: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text("Folders").font(.system(size: 15, weight: .semibold))
                Text("\(cardFolders.count)").font(.system(size: 15)).foregroundStyle(Theme.muted)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(cardFolders) { node in
                        FolderCard(node: node) { scope = .folder(node.path) }
                    }
                }
                .padding(.vertical, 6).padding(.horizontal, 2)
            }
        }
    }

    // MARK: List and grid

    /// Title, count and column headers: pinned while scrolling.
    private var pinnedHeader: some View {
        let list = rows
        let allSelected = !list.isEmpty && list.allSatisfy { selection.contains($0.id) }
        let someSelected = list.contains { selection.contains($0.id) }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text("Plugins").font(.system(size: 15, weight: .semibold))
                Text("\(list.count)").font(.system(size: 15)).foregroundStyle(Theme.muted)
                Spacer()
                if layout == .grid {
                    Menu {
                        ForEach(SortKey.allCases, id: \.self) { key in
                            Button(key.rawValue) { sortKey = key }
                        }
                        Divider()
                        Button(ascending ? "Descending" : "Ascending") { ascending.toggle() }
                    } label: {
                        Text("Sort: \(sortKey.rawValue)").font(.system(size: 13))
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                }
            }
            if layout == .list {
                HStack(spacing: 12) {
                    CheckBox(state: allSelected ? .on : (someSelected ? .mixed : .off)) {
                        if someSelected { list.forEach { selection.remove($0.id) } }
                        else { list.forEach { selection.insert($0.id) } }
                    }
                    header(.name).frame(minWidth: 130, maxWidth: .infinity, alignment: .leading)
                    header(.maker).frame(width: Columns.maker(wide), alignment: .leading)
                    header(.category).frame(width: Columns.category(wide), alignment: .leading)
                    header(.usage).frame(width: Columns.usage(wide), alignment: .leading)
                    if wide { header(.lastUsed).frame(width: Columns.lastUsed, alignment: .leading) }
                    header(.size).frame(width: Columns.size(wide), alignment: .leading)
                    header(.status).frame(width: Columns.status(wide), alignment: .leading)
                }
                .padding(.horizontal, 16)
                .frame(height: 44)
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.rowHover))
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 10)
        .background(Theme.panel)
    }

    @ViewBuilder
    private var listRows: some View {
        let list = rows
        if list.isEmpty { emptyState.padding(.vertical, 40) }
        ForEach(Array(list.enumerated()), id: \.element.id) { index, p in
            PluginRow(placement: p, wide: wide, isNew: model.isNew(p), status: model.status(p), inCategory: model.categoryFolders(p), missingFolders: model.targets(p).filter { !p.currentFolders.contains($0) },
                      selected: selection.contains(p.id),
                      toggle: { toggle(p.id) }, click: { click(p.id, in: list) },
                      open: { model.editing = p }, showSongs: { songsFor = p })
                .id(p.id)
                .contextMenu { menu(for: p.id) }
                .draggable(dragPayload(p.id)) { dragPreview(p) }
                .background(RowTracker(id: p.id, index: index, scope: scope, memory: views))
            Divider().overlay(Theme.hairline).padding(.leading, 45)
        }
    }

    private func header(_ key: SortKey) -> some View {
        Button {
            if sortKey == key { ascending.toggle() } else {
                sortKey = key
                ascending = ![.usage, .lastUsed, .size].contains(key)
            }
        } label: {
            HStack(spacing: 4) {
                Text(key.rawValue)
                Image(systemName: sortKey == key ? (ascending ? "chevron.up" : "chevron.down") : "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(sortKey == key ? Theme.ink : Theme.faint)
            }
            .font(.system(size: 13, weight: sortKey == key ? .medium : .regular))
            .foregroundStyle(sortKey == key ? Theme.ink : Theme.muted)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Sort by \(key.rawValue.lowercased())")
    }

    @ViewBuilder
    private var gridRows: some View {
        let list = rows
        if list.isEmpty { emptyState.padding(.vertical, 40) }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 14)], spacing: 14) {
            ForEach(Array(list.enumerated()), id: \.element.id) { index, p in
                PluginCard(placement: p, isNew: model.isNew(p), status: model.status(p), inCategory: model.categoryFolders(p), missingFolders: model.targets(p).filter { !p.currentFolders.contains($0) },
                           selected: selection.contains(p.id),
                           toggle: { toggle(p.id) }, click: { click(p.id, in: list) },
                           open: { model.editing = p }, showSongs: { songsFor = p })
                    .id(p.id)
                    .contextMenu { menu(for: p.id) }
                    .draggable(dragPayload(p.id)) { dragPreview(p) }
                    .background(RowTracker(id: p.id, index: index, scope: scope, memory: views))
            }
        }
    }

    /// Dragging a selected plugin drags the whole selection.
    private func dragPayload(_ id: String) -> String {
        let ids = selection.contains(id) ? rows.map(\.id).filter(selection.contains) : [id]
        return pluginDragPrefix + ids.joined(separator: "\n")
    }

    private func dragPreview(_ p: Placement) -> some View {
        let n = selection.contains(p.id) ? selection.count : 1
        return Text(n > 1 ? "\(n) plugins" : p.name)
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pill))
    }

    private var emptyHint: String {
        if case .category = scope { return "Drag plugins onto this category in the sidebar to add them." }
        return "Pick another folder in the sidebar."
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Text(query.isEmpty ? "No plugins here" : "No plugins match “\(query)”")
                .font(.system(size: 14, weight: .medium))
            Text(query.isEmpty ? emptyHint : "Try a manufacturer or category name.")
                .font(.system(size: 13)).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func menu(for id: Placement.ID) -> some View {
        let ids = selection.contains(id) ? selection : [id]
        if ids.count == 1, let p = model.placements.first(where: { $0.id == id }) {
            Button("Edit…") { model.editing = p }
            Button("Show Songs Using It…") { songsFor = p }.disabled((p.projectCount ?? 0) == 0)
        }
        if model.placements.contains(where: { ids.contains($0.id) && model.isNew($0) }) {
            Button("Dismiss from New") { model.dismissNew(ids); selection.removeAll() }
        }
        Divider()
        Button("Remove from FL Studio's lists…") { model.planRemoval(ids, mode: .presets) }
        Button("Uninstall plugin…") { model.planRemoval(ids, mode: .uninstall) }
    }

    private func toggle(_ id: Placement.ID) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        anchor = id
        cursor = id
    }

    // MARK: Finder-style selection

    /// Click: select only this. ⌘-click: add or remove it. ⇧-click: select everything from the anchor to it.
    private func click(_ id: Placement.ID, in list: [Placement]) {
        // Take the keyboard from the search field so the arrow keys move through the list.
        NSApp.keyWindow?.makeFirstResponder(nil)
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift), let anchor, let range = span(anchor, id, in: list) {
            selection = flags.contains(.command) ? selection.union(range) : range
            cursor = id
        } else if flags.contains(.command) {
            toggle(id)
        } else {
            selection = [id]
            anchor = id
            cursor = id
        }
    }

    private func span(_ a: Placement.ID, _ b: Placement.ID, in list: [Placement]) -> Set<Placement.ID>? {
        guard let i = list.firstIndex(where: { $0.id == a }), let j = list.firstIndex(where: { $0.id == b }) else { return nil }
        return Set(list[min(i, j)...max(i, j)].map(\.id))
    }

    /// Keys, as in Finder: ↑↓ (←→ in grid) move, ⇧ extends, ⌘A selects all, Esc clears.
    private func handleKey(_ event: NSEvent) -> Bool {
        let list = rows
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 125, 126, 123, 124:   // down, up, left, right
            if layout == .list && (event.keyCode == 123 || event.keyCode == 124) { return false }
            guard !list.isEmpty else { return true }
            let step = (event.keyCode == 125 || event.keyCode == 124) ? 1 : -1
            let current = cursor.flatMap { id in list.firstIndex { $0.id == id } }
            let next = current.map { max(0, min(list.count - 1, $0 + step)) } ?? (step > 0 ? 0 : list.count - 1)
            let id = list[next].id
            if flags.contains(.shift) {
                if anchor == nil { anchor = cursor ?? id }
                selection = span(anchor!, id, in: list) ?? [id]
            } else {
                selection = [id]
                anchor = id
            }
            cursor = id
            return true
        case 0 where flags.contains(.command):   // ⌘A
            selection = Set(list.map(\.id))
            return true
        case 53:   // Esc
            selection.removeAll()
            return true
        default:
            return false
        }
    }

    // MARK: Footer

    private var footer: some View {
        let todo = selection.isEmpty ? model.missing.count
            : model.incomplete.filter { selection.contains($0.id) }.count
        return HStack(spacing: 10) {
            if selection.isEmpty {
                if model.busy { ProgressView().controlSize(.small) }
                Text(model.status).foregroundStyle(Theme.muted)
                if !model.usageStatus.isEmpty {
                    Text(model.usageStatus).foregroundStyle(Theme.muted)
                }
            } else {
                Text("\(selection.count) selected").fontWeight(.medium)
                Button("Clear") { selection.removeAll() }.buttonStyle(.plain).foregroundStyle(Theme.accent)
            }
            Spacer()
            if !selection.isEmpty {
                Button("Remove from lists…") { model.planRemoval(selection, mode: .presets) }
                    .buttonStyle(SoftButtonStyle())
                Button("Uninstall…") { model.planRemoval(selection, mode: .uninstall) }
                    .buttonStyle(SoftButtonStyle())
            }
            if selection.isEmpty && model.needsReview > 0 && scope != .needsCheck {
                Button { scope = .needsCheck } label: {
                    HStack(spacing: 6) {
                        Circle().fill(Theme.bad).frame(width: 7, height: 7)
                        Text("\(model.needsReview) need a check")
                    }
                }
                .buttonStyle(.plain).foregroundStyle(Theme.bad)
                .help("Show the plugins with no category yet, or that the app wasn't sure about")
            }
            Button(todo == 0 ? (selection.isEmpty ? "All in a category" : "Already organized")
                   : (selection.isEmpty ? "Organize \(todo)…" : "Organize \(todo) selected…")) {
                model.planOrganize(selection)
            }
            .buttonStyle(SoftButtonStyle(prominent: todo > 0))
            .disabled(todo == 0 || model.busy)
            .help(selection.isEmpty
                  ? "Review and copy the plugins with no category into their category and manufacturer folders"
                  : "Review and copy only the selected plugins into their folders")
        }
        .font(.system(size: 12.5))
        .lineLimit(1)
        .padding(.horizontal, 22)
        .frame(height: 52)
        .overlay(alignment: .top) { Divider().overlay(Theme.hairline) }
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    @ObservedObject var model: ViewModel
    @Binding var scope: Scope
    let count: (Scope) -> Int
    @Binding var showSidebar: Bool
    @Binding var showProjects: Bool
    @Binding var showFolderNames: Bool
    @State private var expanded: Set<String> = []
    @State private var addingCategory = false
    @State private var newCategory = ""
    @FocusState private var categoryFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "waveform")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(LinearGradient(colors: [Theme.folderTop, Theme.accent], startPoint: .top, endPoint: .bottom))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Plugin Organizer").font(.system(size: 16, weight: .semibold))
                    Text("by Retromade").font(.system(size: 11)).foregroundStyle(Theme.muted)
                }
                Spacer()
                Button { withAnimation(.easeOut(duration: 0.2)) { showSidebar = false } } label: {
                    Image(systemName: "sidebar.left")
                }
                .buttonStyle(.plain).foregroundStyle(Theme.muted)
                .help("Hide sidebar")
            }
            .padding(.horizontal, 22)
            .padding(.top, 44)
            .padding(.bottom, 14)

            // Effects or instruments: each has its own folders in FL Studio.
            Picker("Plugins", selection: $model.kind) {
                ForEach(PluginKind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 18)
            .padding(.bottom, 6)

            ScrollViewReader { proxy in ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(order, id: \.self) { part in
                        SidebarSectionView(
                            title: part.title,
                            collapsed: collapsed.contains(part),
                            isFirst: order.first == part, isLast: order.last == part,
                            onToggle: { toggleCollapsed(part) },
                            onMove: { move(part, by: $0) },
                            onDrop: { dropped in moveSection(named: dropped, before: part) },
                            onReset: { orderRaw = ""; collapsedRaw = "" }
                        ) {
                            content(for: part)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
            .onChange(of: addingCategory) { adding in
                // The name field can open below the visible part of the sidebar.
                if adding { DispatchQueue.main.async { withAnimation { proxy.scrollTo("newCategory", anchor: .center) } } }
            } }

            VStack(alignment: .leading, spacing: 2) {
                action("Project folders", "music.note.list", "\(model.projectFolders.count)") { showProjects = true }
                action("Folder names", "folder.badge.gearshape", nil) { showFolderNames = true }
            }
            .padding(12)
        }
        .background(.ultraThinMaterial)
    }

    // MARK: Sections you can rearrange

    @AppStorage("sidebarOrder") private var orderRaw = ""
    @AppStorage("sidebarCollapsed") private var collapsedRaw = ""

    /// Saved order, with any section missing from it added at the end.
    private var order: [SidebarPart] {
        let saved = orderRaw.split(separator: ",").compactMap { SidebarPart(rawValue: String($0)) }
        return saved + SidebarPart.allCases.filter { !saved.contains($0) }
    }

    private var collapsed: Set<SidebarPart> {
        Set(collapsedRaw.split(separator: ",").compactMap { SidebarPart(rawValue: String($0)) })
    }

    private func save(_ parts: [SidebarPart]) {
        withAnimation(.easeOut(duration: 0.2)) { orderRaw = parts.map(\.rawValue).joined(separator: ",") }
    }

    private func move(_ part: SidebarPart, by offset: Int) {
        var parts = order
        guard let i = parts.firstIndex(of: part), parts.indices.contains(i + offset) else { return }
        parts.swapAt(i, i + offset)
        save(parts)
    }

    /// Drag and drop: puts the dragged section just before the one it was dropped on.
    private func moveSection(named raw: String, before target: SidebarPart) -> Bool {
        guard let dragged = SidebarPart(rawValue: raw), dragged != target else { return false }
        var parts = order
        parts.removeAll { $0 == dragged }
        let i = parts.firstIndex(of: target) ?? parts.endIndex
        // Dropping on the section right below moves it down past that section.
        let wasJustAbove = order.firstIndex(of: dragged).map { $0 + 1 == order.firstIndex(of: target) } ?? false
        parts.insert(dragged, at: wasJustAbove ? min(i + 1, parts.endIndex) : i)
        save(parts)
        return true
    }

    private func toggleCollapsed(_ part: SidebarPart) {
        var set = collapsed
        if set.contains(part) { set.remove(part) } else { set.insert(part) }
        withAnimation(.easeOut(duration: 0.15)) {
            collapsedRaw = SidebarPart.allCases.filter(set.contains).map(\.rawValue).joined(separator: ",")
        }
    }

    @ViewBuilder
    private func content(for part: SidebarPart) -> some View {
        switch part {
        case .library:
            row("All plugins", "square.grid.2x2", .all)
            if count(.newlyInstalled) > 0 || scope == .newlyInstalled {
                row("New", "sparkles", .newlyInstalled)
                    .help("Newly installed plugins. Drag them onto a category to put them in your folders")
            }
            if count(.needsCheck) > 0 {
                row("Needs a check", "exclamationmark.circle", .needsCheck)
                    .help("Plugins with no category yet, or that the app wasn't sure about. Drag them onto a category, or right-click and choose Edit…")
            }
        case .usage:
            Group {
                row("Most used", "flame", .mostUsed)
                row("Rarely used", "tortoise", .rarelyUsed)
                row("Not in any project", "moon.zzz", .neverUsed).help("Not found in the projects in your Project folders. Projects kept only in iCloud aren't read.")
            }
            .disabled(!model.usageScanned)
            .opacity(model.usageScanned ? 1 : 0.5)
        case .storage:
            Group {
                row("Largest (100 MB+)", "externaldrive", .largest)
                if model.sizesMeasured {
                    Text("Plugin files use \(byteFormat.string(fromByteCount: model.totalSize))")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                        .padding(.horizontal, 12).padding(.top, 4)
                }
            }
            .disabled(!model.sizesMeasured)
            .opacity(model.sizesMeasured ? 1 : 0.5)
        case .daws:
            if !model.usageScanned {
                Text(model.projectFolders.isEmpty ? "Add a project folder" : "Reading projects…")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
                    .padding(.horizontal, 12).padding(.vertical, 6)
            }
            ForEach(DAW.allCases, id: \.self) { d in
                if model.usageScanned, let songs = model.songsPerDAW[d], songs > 0 {
                    SidebarRow(title: d.rawValue, icon: d.icon, count: count(.daw(d)), selected: scope == .daw(d)) {
                        scope = .daw(d)
                    }
                    .help("\(count(.daw(d))) plugins used across \(songs) \(d.rawValue) songs")
                }
            }
        case .formats:
            if !model.sizesMeasured {
                Text("Checking…").font(.system(size: 13)).foregroundStyle(Theme.muted)
                    .padding(.horizontal, 12).padding(.vertical, 6)
            }
            ForEach(PluginFormat.allCases, id: \.self) { f in
                if model.sizesMeasured, count(.format(f)) > 0 {
                    row(f == .builtIn ? "Built into FL Studio" : f.rawValue, f.icon, .format(f))
                }
            }
        case .categories:
            ForEach(model.allCategories, id: \.self) { c in
                let custom = model.customCategories.contains(c)
                // Empty ones are shown too, so there's always somewhere to drop a plugin.
                if count(.category(c)) > 0 || custom || model.kind.categories.contains(c) {
                    CategoryDropRow(title: c, icon: custom ? "tag" : Categories.icon(for: c),
                                    count: count(.category(c)), selected: scope == .category(c),
                                    select: { scope = .category(c) },
                                    drop: { ids in model.add(ids, to: c) })
                        .contextMenu {
                            if custom && count(.category(c)) == 0 {
                                Button("Remove Category") {
                                    if scope == .category(c) { scope = .all }
                                    model.removeCustomCategory(c)
                                }
                            }
                        }
                }
            }
            if addingCategory {
                TextField("Category name", text: $newCategory)
                    .focused($categoryFocused)
                    .id("newCategory")
                    .onAppear { categoryFocused = true }
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, 12).padding(.vertical, 4)
                    .onSubmit {
                        if let c = model.addCustomCategory(newCategory) { scope = .category(c) }
                        newCategory = ""; addingCategory = false
                    }
                    .onExitCommand { newCategory = ""; addingCategory = false }
            } else {
                action("New Category", "plus", nil) { addingCategory = true }
                    .help("Add your own category, then drag plugins onto it")
            }
        case .folders:
            if model.tree.isEmpty {
                Text("No folders yet").font(.system(size: 13)).foregroundStyle(Theme.muted)
                    .padding(.horizontal, 12).padding(.vertical, 6)
            }
            ForEach(model.tree) { node in tree(node, depth: 0) }
        }
    }

    private func row(_ title: String, _ icon: String, _ value: Scope) -> some View {
        SidebarRow(title: title, icon: icon, count: count(value), selected: scope == value) { scope = value }
    }

    private func action(_ title: String, _ icon: String, _ detail: String?, _ run: @escaping () -> Void) -> some View {
        SidebarRow(title: title, icon: icon, countText: detail, selected: false, action: run)
    }

    private func tree(_ node: FolderNode, depth: Int) -> AnyView {
        let hasKids = !(node.children ?? []).isEmpty
        let open = expanded.contains(node.path)
        return AnyView(VStack(alignment: .leading, spacing: 2) {
            let row = SidebarRow(title: node.name, icon: depth == 0 ? "folder" : "folder.fill",
                       count: node.presetCount, selected: scope == .folder(node.path),
                       disclosure: hasKids ? open : nil,
                       toggle: { withAnimation(.easeOut(duration: 0.15)) {
                           if open { expanded.remove(node.path) } else { expanded.insert(node.path) }
                       } }) {
                scope = .folder(node.path)
                if hasKids { expanded.insert(node.path) }
            }
            // A folder inside the categories folder takes dropped plugins, like the Categories section.
            if depth == 1, let root = model.options?.categoryFolderName, node.path == root + "/" + node.name {
                row.modifier(PluginDropTarget(category: node.name) { ids in model.add(ids, to: node.name) })
            } else {
                row
            }
            if hasKids && open {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(node.children ?? []) { child in tree(child, depth: depth + 1) }
                }
                .padding(.leading, 20)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Theme.hairline).frame(width: 1).padding(.leading, 21).padding(.vertical, 4)
                }
            }
        })
    }
}

/// A sidebar section that can be dragged to a new place and collapsed.
enum SidebarPart: String, CaseIterable {
    case library, usage, daws, storage, formats, categories, folders

    var title: String {
        switch self {
        case .library: return "Library"
        case .usage: return "Usage"
        case .storage: return "Storage"
        case .daws: return "DAWs"
        case .formats: return "Formats"
        case .categories: return "Categories"
        case .folders: return "Your folders"
        }
    }
}

struct SidebarSectionView<Content: View>: View {
    let title: String
    let collapsed: Bool
    let isFirst: Bool
    let isLast: Bool
    let onToggle: () -> Void
    let onMove: (Int) -> Void
    let onDrop: (String) -> Bool
    let onReset: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovering = false
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Shows where a dragged section will land.
            RoundedRectangle(cornerRadius: 1)
                .fill(Theme.accent)
                .frame(height: 2)
                .opacity(targeted ? 1 : 0)
                .padding(.horizontal, 12)
            HStack(spacing: 6) {
                Text(title)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
                    .opacity(hovering || collapsed ? 1 : 0)
                Spacer()
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11))
                    .opacity(hovering ? 1 : 0)
                    .help("Drag to rearrange")
            }
            .font(.system(size: 13))
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 12)
            .padding(.top, 14).padding(.bottom, 6)
            .contentShape(Rectangle())
            .onTapGesture(perform: onToggle)
            .onHover { hovering = $0 }
            .draggable(id) {
                Text(title).font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pill))
            }
            .contextMenu {
                Button("Move Up") { onMove(-1) }.disabled(isFirst)
                Button("Move Down") { onMove(1) }.disabled(isLast)
                Divider()
                Button(collapsed ? "Expand" : "Collapse", action: onToggle)
                Button("Reset Sidebar Order", action: onReset)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(title) section")
            .accessibilityHint("Click to \(collapsed ? "expand" : "collapse"). Drag, or use the context menu, to move it.")
            .accessibilityAddTraits(.isHeader)

            if !collapsed { content() }
        }
        .dropDestination(for: String.self) { items, _ in
            items.first.map(onDrop) ?? false
        } isTargeted: { targeted = $0 }
    }

    private var id: String { SidebarPart.allCases.first { $0.title == title }?.rawValue ?? title }
}

let pluginDragPrefix = "plugin-organizer/plugins\n"

/// A category in the sidebar that plugins can be dropped onto.
struct CategoryDropRow: View {
    let title: String
    let icon: String
    let count: Int
    let selected: Bool
    let select: () -> Void
    let drop: ([String]) -> Void

    var body: some View {
        SidebarRow(title: title, icon: icon, count: count, selected: selected, action: select)
            .modifier(PluginDropTarget(category: title, drop: drop))
    }
}

/// Accepts plugins dragged from the list and hands over their ids.
struct PluginDropTarget: ViewModifier {
    let category: String
    let drop: ([String]) -> Void
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Theme.accent, lineWidth: 2)
                    .opacity(targeted ? 1 : 0)
            )
            .dropDestination(for: String.self) { items, _ in
                let ids = items.filter { $0.hasPrefix(pluginDragPrefix) }
                    .flatMap { $0.dropFirst(pluginDragPrefix.count).split(separator: "\n").map(String.init) }
                guard !ids.isEmpty else { return false }
                drop(ids)
                return true
            } isTargeted: { targeted = $0 }
            .help("Drop plugins here to add them to \(category)")
    }
}

struct SidebarRow: View {
    let title: String
    let icon: String
    var count: Int? = nil
    var countText: String? = nil
    let selected: Bool
    var disclosure: Bool? = nil
    var toggle: (() -> Void)? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            if let disclosure {
                Button { toggle?() } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(disclosure ? 90 : 0))
                        .frame(width: 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(Theme.muted)
                .accessibilityLabel(disclosure ? "Collapse" : "Expand")
            }
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(selected ? Theme.ink : Theme.muted)
                .frame(width: 18)
            Text(title).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 6)
            if let text = countText ?? count.map(String.init) {
                Text(text).font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.muted)
            }
        }
        .font(.system(size: 14, weight: selected ? .medium : .regular))
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? Theme.pill : (hovering ? Theme.pill.opacity(0.5) : .clear))
                .shadow(color: .black.opacity(selected ? 0.06 : 0), radius: 3, y: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Cards and rows

struct FolderCard: View {
    let node: FolderNode
    let open: () -> Void
    @State private var hovering = false

    private var detail: String {
        let subs = node.children?.count ?? 0
        let presets = "\(node.presetCount) \(node.presetCount == 1 ? "preset" : "presets")"
        return subs == 0 ? presets : "\(subs) \(subs == 1 ? "folder" : "folders") • \(presets)"
    }

    var body: some View {
        Button(action: open) {
            VStack(spacing: 0) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.rowHover)
                    FolderGlyph(size: 68)
                }
                .frame(height: 118)
                .padding(6)
                VStack(spacing: 3) {
                    Text(node.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                    Text(detail).font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 8)
            }
            .frame(width: 210)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Theme.panel)
                    .shadow(color: .black.opacity(hovering ? 0.08 : 0), radius: 10, y: 3)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: hovering ? 0 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .help("Open \(node.name)")
    }
}

private struct NoProjectFoldersKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// True until a project folder is added, so "used in" has nothing to count.
    var noProjectFolders: Bool {
        get { self[NoProjectFoldersKey.self] }
        set { self[NoProjectFoldersKey.self] = newValue }
    }
}

struct UsageText: View {
    @Environment(\.noProjectFolders) private var noProjects
    let placement: Placement
    var onShow: (() -> Void)? = nil
    @State private var hovering = false

    /// "FL Studio: 140 songs, Pro Tools: 12 songs"
    private var breakdown: String {
        DAW.allCases.compactMap { daw in
            placement.songsByDAW[daw].map { "\(daw.rawValue): \($0) \($0 == 1 ? "song" : "songs")" }
        }.joined(separator: "\n")
    }

    var body: some View {
        switch placement.projectCount {
        case nil:
            // Nothing is being read until there's a project folder.
            Text(noProjects ? "–" : "…").foregroundStyle(Theme.faint)
                .help(noProjects ? "Add a project folder to see where plugins are used" : "Reading projects…")
        case 0?: Text("None").foregroundStyle(Theme.muted).help("Not found in the projects in your Project folders")
        case let n?:
            Button(action: { onShow?() }) {
                Text(n == 1 ? "1 song" : "\(n) songs")
                    .underline(hovering, color: Theme.accent)
                    .foregroundStyle(hovering ? Theme.accent : Theme.ink)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(breakdown + "\nClick to see the songs")
        }
    }
}

struct StatusTag: View {
    let status: ViewModel.FolderStatus
    let inCategory: [String]
    var missingFolders: [String] = []

    var body: some View {
        let ok = !inCategory.isEmpty
        HStack(spacing: 6) {
            Circle().fill(ok ? Theme.good : Theme.bad).frame(width: 7, height: 7)
            Text(ok ? "In category" : "No category").lineLimit(1)
        }
        .foregroundStyle(ok ? Theme.ink : Theme.bad)
        .help(ok
              ? "In \(inCategory.joined(separator: ", "))"
              : "Not in any category folder. Drag it onto a category in the sidebar, or select it and click Organize.")
    }
}

/// Column widths; narrower ones keep every column on screen in a small window.
enum Columns {
    /// Panel width from which Last used fits too.
    static let wideFrom: CGFloat = 1060
    static let lastUsed: CGFloat = 120
    static func maker(_ wide: Bool) -> CGFloat { wide ? 170 : 130 }
    static func category(_ wide: Bool) -> CGFloat { wide ? 150 : 112 }
    static func usage(_ wide: Bool) -> CGFloat { wide ? 80 : 70 }
    static func size(_ wide: Bool) -> CGFloat { wide ? 80 : 72 }
    static func status(_ wide: Bool) -> CGFloat { wide ? 112 : 96 }
}

struct SizeText: View {
    let placement: Placement
    var body: some View {
        if let size = placement.size {
            Text(byteFormat.string(fromByteCount: size))
                .foregroundStyle(size >= largeSize ? Theme.ink : Theme.muted)
                .fontWeight(size >= largeSize ? .medium : .regular)
                .help(placement.sizeNote ?? "All formats together")
        } else if !placement.sizeMeasured {
            Text("…").foregroundStyle(Theme.faint).help("Measuring…")
        } else {
            let note = placement.sizeNote ?? ""
            Text(note.hasPrefix("Built") ? "Built-in" : note.hasPrefix("Not installed") ? "Not installed" : "Shared")
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(Theme.faint)
                .help(note)
        }
    }
}

/// Marks a newly installed plugin.
struct NewTag: View {
    var body: some View {
        Text("New").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accent)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(Theme.accent.opacity(0.12)))
            .fixedSize()
    }
}

struct PluginRow: View {
    let placement: Placement
    let wide: Bool
    let isNew: Bool
    let status: ViewModel.FolderStatus
    let inCategory: [String]
    let missingFolders: [String]
    let selected: Bool
    let toggle: () -> Void
    let click: () -> Void
    let open: () -> Void
    let showSongs: () -> Void
    @State private var hovering = false

    private var guess: Bool { placement.categoryBasis == .fallback }
    private var unknownMaker: Bool { placement.manufacturer == "Unknown" }

    var body: some View {
        HStack(spacing: 12) {
            CheckBox(state: selected ? .on : .off, action: toggle)
            HStack(spacing: 7) {
                Text(placement.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                if isNew { NewTag() }
            }
                .frame(minWidth: 130, maxWidth: .infinity, alignment: .leading)
                .help(placement.name)
            HStack(spacing: 8) {
                MakerBadge(name: placement.manufacturer)
                Text(placement.manufacturer).lineLimit(1)
                    .foregroundStyle(unknownMaker ? Theme.warn : Theme.ink)
            }
            .frame(width: Columns.maker(wide), alignment: .leading)
            Text(placement.categoryText).lineLimit(1)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(guess ? Theme.warn.opacity(0.12) : Theme.chip))
                .foregroundStyle(guess ? Theme.warn : Theme.ink)
                .frame(width: Columns.category(wide), alignment: .leading)
                .help(guess ? "A guess: right-click and choose Edit to fix it" : "From \(placement.basisText.lowercased())")
            UsageText(placement: placement, onShow: showSongs).frame(width: Columns.usage(wide), alignment: .leading)
            if wide {
                Text(placement.lastUsed.map(dateFormat.string(from:)) ?? "—")
                    .foregroundStyle(Theme.muted).frame(width: Columns.lastUsed, alignment: .leading)
            }
            SizeText(placement: placement).frame(width: Columns.size(wide), alignment: .leading)
            StatusTag(status: status, inCategory: inCategory, missingFolders: missingFolders).frame(width: Columns.status(wide), alignment: .leading)
        }
        .font(.system(size: 13.5))
        .padding(.horizontal, 16)
        .frame(height: 54)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(selected ? Theme.accent.opacity(0.13) : (hovering ? Theme.rowHover : .clear))
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // Clicking only selects; editing is in the right-click menu.
        .onTapGesture(perform: click)
    }
}

struct PluginCard: View {
    let placement: Placement
    let isNew: Bool
    let status: ViewModel.FolderStatus
    let inCategory: [String]
    let missingFolders: [String]
    let selected: Bool
    let toggle: () -> Void
    let click: () -> Void
    let open: () -> Void
    let showSongs: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                MakerBadge(name: placement.manufacturer, size: 34)
                Spacer()
                CheckBox(state: selected ? .on : .off, action: toggle)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(placement.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                    if isNew { NewTag() }
                }
                Text(placement.manufacturer).font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Text(placement.categoryText).font(.system(size: 12)).lineLimit(1)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(Theme.chip))
            HStack {
                UsageText(placement: placement, onShow: showSongs)
                Text("·").foregroundStyle(Theme.faint)
                SizeText(placement: placement)
                Spacer()
                StatusTag(status: status, inCategory: inCategory, missingFolders: missingFolders)
            }
            .font(.system(size: 12.5))
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(selected ? Theme.accent.opacity(0.06) : Theme.panel)
                .shadow(color: .black.opacity(hovering ? 0.07 : 0), radius: 8, y: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(selected ? Theme.accent.opacity(0.4) : Theme.hairline, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // Clicking only selects; editing is in the right-click menu.
        .onTapGesture(perform: click)
    }
}

// MARK: - Songs using a plugin

extension DAW {
    var shortName: String {
        switch self {
        case .flStudio: return "FL"
        case .proTools: return "Pro Tools"
        case .logic: return "Logic"
        case .ableton: return "Live"
        }
    }

    var tint: Color {
        switch self {
        case .flStudio: return Color(hex: 0xE8851A)
        case .proTools: return Color(hex: 0x6E56CF)
        case .logic: return Color(hex: 0x2F8F6B)
        case .ableton: return Color(hex: 0x3B3F46)
        }
    }
}

struct SongsSheet: View {
    let placement: Placement
    @Environment(\.dismiss) private var dismiss
    @State private var filter: DAW?
    @State private var search = ""

    private var songs: [SongUse] {
        placement.songs.filter { (filter == nil || $0.daw == filter) && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(placement.name).font(.system(size: 18, weight: .semibold))
                    Text("Used in \(placement.projectCount ?? 0) \((placement.projectCount ?? 0) == 1 ? "song" : "songs")")
                        .foregroundStyle(Theme.muted)
                }
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                    TextField("Search songs", text: $search).textFieldStyle(.plain)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .frame(width: 190)
                .background(RoundedRectangle(cornerRadius: 9).fill(Theme.chip))
            }
            // One chip per app, with its count: click to show only that app's songs.
            HStack(spacing: 6) {
                chip("All", count: placement.songs.count, selected: filter == nil) { filter = nil }
                ForEach(DAW.allCases, id: \.self) { daw in
                    let n = placement.songs.filter { $0.daw == daw }.count
                    if n > 0 { chip(daw.rawValue, count: n, selected: filter == daw, tint: daw.tint) { filter = daw } }
                }
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(songs) { song in
                        SongRow(song: song)
                        Divider().overlay(Theme.hairline)
                    }
                }
            }
            .frame(minHeight: 260, maxHeight: 420)
            HStack {
                Text("Double-click a song to open it.").font(.caption).foregroundStyle(Theme.muted)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 600)
        .background(Theme.panel)
        .foregroundStyle(Theme.ink)
    }

    private func chip(_ title: String, count: Int, selected: Bool, tint: Color = Theme.accent,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                Text("\(count)").foregroundStyle(selected ? .white.opacity(0.8) : Theme.muted)
            }
            .font(.system(size: 12.5, weight: .medium))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .foregroundStyle(selected ? Color.white : Theme.ink)
            .background(Capsule().fill(selected ? tint : Theme.chip))
        }
        .buttonStyle(.plain)
    }
}

struct SongRow: View {
    let song: SongUse
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Text(song.daw.shortName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(Capsule().fill(song.daw.tint))
                .frame(width: 72, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.name).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                Text((song.project.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(song.date.map(dateFormat.string(from:)) ?? "").foregroundStyle(Theme.muted).font(.system(size: 12.5))
            HStack(spacing: 4) {
                Button { NSWorkspace.shared.activateFileViewerSelecting([song.project]) } label: {
                    Image(systemName: "folder")
                }
                .help("Show in Finder")
                Button { NSWorkspace.shared.open(song.project) } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                .help("Open in \(song.daw.rawValue)")
            }
            .buttonStyle(.borderless)
            .opacity(hovering ? 1 : 0.35)
        }
        .padding(.horizontal, 8)
        .frame(height: 48)
        .background(RoundedRectangle(cornerRadius: 8).fill(hovering ? Theme.rowHover : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { NSWorkspace.shared.open(song.project) }
    }
}

extension PluginFormat {
    var icon: String {
        switch self {
        case .vst3: return "cube"
        case .au: return "waveform.path"
        case .vst: return "cube.transparent"
        case .clap: return "hands.clap"
        case .aax: return "slider.vertical.3"
        case .builtIn: return "app.badge"
        }
    }
}

extension Categories {
    static func icon(for category: String) -> String {
        switch category {
        case "Dynamics": return "waveform.path.ecg"
        case "EQ": return "slider.horizontal.3"
        case "Reverb": return "dot.radiowaves.left.and.right"
        case "Delay": return "repeat"
        case "Modulation": return "waveform"
        case "Harmonic": return "flame"
        case "Pitch Shift": return "music.note"
        case "Sound Field": return "headphones"
        case "Noise Reduction": return "speaker.slash"
        case "DeEss": return "mouth"
        case "Meter": return "gauge.medium"
        default: return "square.stack"
        }
    }
}

/// Receives key presses for the plugin list while the main window is in front and no text field
/// or sheet has the keyboard.
struct KeyCatcher: NSViewRepresentable {
    let handler: (NSEvent) -> Bool

    final class Coordinator {
        var handler: (NSEvent) -> Bool = { _ in false }
        var monitor: Any?
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.handler = handler
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            guard let window = view?.window, event.window === window, window.isKeyWindow,
                  window.attachedSheet == nil, !(window.firstResponder is NSText) else { return event }
            return coordinator.handler(event) ? nil : event
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.handler = handler
    }
}

extension DAW {
    var icon: String {
        switch self {
        case .flStudio: return "square.grid.3x3.square"
        case .proTools: return "slider.vertical.3"
        case .logic: return "waveform.circle"
        case .ableton: return "rectangle.split.3x1"
        }
    }
}


/// Remembers, for each folder or list, its sort and the row at the top of the screen. A class, so tracking
/// rows as they scroll past doesn't redraw the view.
final class ViewMemory {
    struct State {
        var sortKey: SortKey
        var ascending: Bool
        var topRow: String?
    }

    static let top = "plugin-list-top"
    static let space = "plugin-list"
    var saved: [Scope: State] = [:]
    /// Rows on screen: id → (position in the list, distance from the top of the list view).
    private var rows: [Scope: [String: (index: Int, y: CGFloat)]] = [:]
    private var lastTop: [Scope: String] = [:]

    func moved(_ id: String, _ index: Int, _ y: CGFloat, in scope: Scope) {
        rows[scope, default: [:]][id] = (index, y)
        note(scope)
    }

    func gone(_ id: String, in scope: Scope) {
        rows[scope]?[id] = nil
    }

    /// The row to scroll back to. Kept when every row disappears at once (leaving the folder).
    func top(in scope: Scope) -> String? { lastTop[scope] }

    private func note(_ scope: Scope) {
        // The row crossing the top edge of the list (its top at or just above it). Scrolling back puts its top
        // on the edge, so every row you could see is on screen again.
        guard let all = rows[scope],
              let nearest = all.filter({ $0.value.y <= 1 }).max(by: { $0.value.y < $1.value.y })
                ?? all.min(by: { $0.value.y < $1.value.y }) else { return }
        lastTop[scope] = nearest.value.index == 0 ? ViewMemory.top : nearest.key
    }
}

/// Reports where a row is on screen as the list scrolls.
struct RowTracker: View {
    let id: String
    let index: Int
    let scope: Scope
    let memory: ViewMemory

    var body: some View {
        GeometryReader { g in
            let y = g.frame(in: .named(ViewMemory.space)).minY
            Color.clear
                .onAppear { memory.moved(id, index, y, in: scope) }
                .onChange(of: y) { memory.moved(id, index, $0, in: scope) }
                .onDisappear { memory.gone(id, in: scope) }
        }
    }
}
