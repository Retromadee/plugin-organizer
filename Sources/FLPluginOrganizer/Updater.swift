import AppKit
import Foundation
import SwiftUI

/// Checks GitHub for a newer release and installs it: downloads the DMG, swaps the app in place and reopens it.
/// The only request is for the latest release's public details; nothing about the user is sent.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    struct Release: Identifiable, Equatable {
        var id: String { version }
        let version: String
        let notes: String
        let dmg: URL?
        let page: URL
    }

    enum Phase: Equatable {
        case idle, checking, upToDate, downloading(Double), installing
        case failed(String)
    }

    @Published var available: Release?
    @Published var phase: Phase = .idle
    /// Shows the update window (from the menu, or the notice in the sidebar).
    @Published var showSheet = false

    static let repo = "https://github.com/Retromadee/plugin-organizer"
    /// Redirects to the newest release's page (…/releases/tag/v1.2.1). Not the GitHub API, which limits
    /// requests from shared networks; the API is only asked for the release notes, which are optional.
    static let latestPage = URL(string: repo + "/releases/latest")!
    static let latestAPI = URL(string: "https://api.github.com/repos/Retromadee/plugin-organizer/releases/latest")!
    static func dmgURL(tag: String) -> URL { URL(string: repo + "/releases/download/\(tag)/Plugin-Organizer.dmg")! }

    private let skippedKey = "skippedUpdateVersion"

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// Quietly, each time the app opens and every four hours while it stays open. An update found earlier isn't
    /// remembered after quitting, so every launch has to look. A version you chose to skip isn't offered again.
    func checkInBackground() {
        guard timer == nil else { return }
        quietCheck()
        timer = Timer.scheduledTimer(withTimeInterval: 4 * 3600, repeats: true) { _ in
            Task { @MainActor in Updater.shared.quietCheck() }
        }
    }
    private var timer: Timer?

    private func quietCheck() {
        // Not while the update window is open or an update is being installed.
        guard !showSheet else { return }
        switch phase {
        case .checking, .downloading, .installing: return
        case .idle, .upToDate, .failed: break
        }
        Task { await check(userInitiated: false) }
    }

    func check(userInitiated: Bool) async {
        if userInitiated { phase = .checking; showSheet = true }
        do {
            var request = URLRequest(url: Self.latestPage, timeoutInterval: 20)
            request.httpMethod = "HEAD"
            request.setValue("PluginOrganizer/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            let (_, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200, let final = response.url,
                  let tag = Self.tag(fromReleasePage: final) else { throw URLError(.badServerResponse) }
            let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            if Self.isNewer(version, than: currentVersion) {
                let skipped = UserDefaults.standard.string(forKey: skippedKey) == version
                if userInitiated || !skipped {
                    available = Release(version: version, notes: await notes(), dmg: Self.dmgURL(tag: tag), page: final)
                }
                if userInitiated { phase = .idle }
            } else {
                available = nil
                if userInitiated { phase = .upToDate }
            }
        } catch {
            // A quiet check never touches the phase: an install may have been started meanwhile.
            if userInitiated { phase = .failed("Couldn't reach GitHub. Check your internet connection and try again.") }
        }
    }

    func skip() {
        if let v = available?.version { UserDefaults.standard.set(v, forKey: skippedKey) }
        available = nil
        showSheet = false
    }

    // MARK: Installing

    func install() {
        guard let release = available else { return }
        guard let dmg = release.dmg else { NSWorkspace.shared.open(release.page); return }
        let appURL = Bundle.main.bundleURL
        // Can't replace an app we can't write over (or one run from the DMG): download it in the browser instead.
        guard appURL.pathExtension == "app",
              FileManager.default.isWritableFile(atPath: appURL.deletingLastPathComponent().path),
              !appURL.path.hasPrefix("/Volumes/") else {
            NSWorkspace.shared.open(dmg)
            return
        }
        phase = .downloading(0)
        Task {
            do {
                let file = try await download(dmg)
                phase = .installing
                let staged = try await Task.detached { try Self.stage(dmg: file, expectedVersion: release.version) }.value
                try relaunch(replacing: appURL, with: staged)
            } catch {
                phase = .failed("The update couldn't be installed (\(error.localizedDescription)). You can download it from GitHub instead.")
            }
        }
    }

    private func download(_ url: URL) async throws -> URL {
        let (bytes, response) = try await URLSession.shared.bytes(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let total = max(response.expectedContentLength, 1)
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("Plugin-Organizer-update.dmg")
        try? FileManager.default.removeItem(at: dest)
        FileManager.default.createFile(atPath: dest.path, contents: nil)
        let handle = try FileHandle(forWritingTo: dest)
        defer { try? handle.close() }
        var buffer = Data(capacity: 1 << 20)
        var written: Int64 = 0
        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= 1 << 20 {
                try handle.write(contentsOf: buffer)
                written += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                phase = .downloading(Double(written) / Double(total))
            }
        }
        try handle.write(contentsOf: buffer)
        return dest
    }

    /// Mounts the DMG, checks the app inside is this app at the expected version, and copies it out.
    nonisolated static func stage(dmg: URL, expectedVersion: String) throws -> URL {
        let mount = FileManager.default.temporaryDirectory.appendingPathComponent("plugin-organizer-mount-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path])
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }
        let apps = (try FileManager.default.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil))
            .filter { $0.pathExtension == "app" }
        guard let app = apps.first, let info = Bundle(url: app)?.infoDictionary,
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              info["CFBundleShortVersionString"] as? String == expectedVersion else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent("Plugin Organizer \(expectedVersion).app")
        try? FileManager.default.removeItem(at: staged)
        try run("/usr/bin/ditto", [app.path, staged.path])
        try? FileManager.default.removeItem(at: dmg)
        return staged
    }

    /// Puts the app at $2 in the place of $1. The old one is only deleted once the new one is there.
    nonisolated static let swapScript = """
        rm -rf "$1.old"
        if mv "$1" "$1.old"; then
            if mv "$2" "$1"; then rm -rf "$1.old"; xattr -dr com.apple.quarantine "$1" 2>/dev/null
            else rm -rf "$1"; mv "$1.old" "$1"; fi
        fi
        """

    /// Hands over to a small script that waits for this app to quit, swaps in the new one and opens it.
    private func relaunch(replacing old: URL, with new: URL) throws {
        let script = """
        while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done
        \(Self.swapScript)
        open "$1"
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sh", old.path, new.path]
        try p.run()
        // Close the update window first: an open sheet can hold up quitting. If macOS still hasn't let the
        // app quit after two seconds, exit anyway so the swap can go ahead.
        showSheet = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { exit(0) }
    }

    @discardableResult
    nonisolated private static func run(_ tool: String, _ args: [String]) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
        return p.terminationStatus
    }

    // MARK: Parsing

    /// "…/releases/tag/v1.2.1" → "v1.2.1".
    nonisolated static func tag(fromReleasePage url: URL) -> String? {
        let parts = url.pathComponents
        guard let i = parts.lastIndex(of: "tag"), i + 1 < parts.count else { return nil }
        return parts[i + 1]
    }

    /// The release notes, if GitHub's API answers; the update works without them.
    private func notes() async -> String {
        var request = URLRequest(url: Self.latestAPI, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let release = try? Self.parse(data) else { return "" }
        return release.notes
    }

    nonisolated static func parse(_ data: Data) throws -> Release {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let page = (json["html_url"] as? String).flatMap(URL.init(string:)) else {
            throw CocoaError(.coderReadCorrupt)
        }
        let assets = json["assets"] as? [[String: Any]] ?? []
        let dmg = assets.lazy
            .compactMap { $0["browser_download_url"] as? String }
            .first { $0.lowercased().hasSuffix(".dmg") }
            .flatMap(URL.init(string:))
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return Release(version: version, notes: json["body"] as? String ?? "", dmg: dmg, page: page)
    }

    /// "1.10.0" is newer than "1.9.2".
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }
}

/// The update window: what's new, and a button to install it.
struct UpdateSheet: View {
    @ObservedObject var updater: Updater
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let r = updater.available {
                Text("Plugin Organizer \(r.version) is available").font(.title3.bold())
                Text("You have version \(updater.currentVersion).").foregroundStyle(.secondary)
                if !Self.readable(r.notes).characters.isEmpty {
                    ScrollView {
                        Text(Self.readable(r.notes))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 220)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
                }
                status
                HStack {
                    Button("Skip This Version") { updater.skip() }
                    Spacer()
                    Button("Later") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Install and Relaunch") { updater.install() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(busy)
                }
            } else {
                Text("Software Update").font(.title3.bold())
                status
                HStack {
                    Spacer()
                    Button("OK") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    /// Release notes for this window: without the download instructions, and with headings and bullets shown as such.
    static func readable(_ notes: String) -> AttributedString {
        var lines: [String] = []
        for line in notes.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if line.lowercased().hasPrefix("## install") { break }
            if line.hasPrefix("#") {
                lines.append("**" + line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) + "**")
            } else if line.hasPrefix("- ") {
                lines.append("• " + line.dropFirst(2))
            } else {
                lines.append(line)
            }
        }
        let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    private var busy: Bool {
        switch updater.phase {
        case .downloading, .installing, .checking: return true
        default: return false
        }
    }

    @ViewBuilder private var status: some View {
        switch updater.phase {
        case .checking: HStack { ProgressView().controlSize(.small); Text("Checking for updates…") }
        case .upToDate: Text("You're up to date. Version \(updater.currentVersion) is the newest.")
        case .downloading(let f): ProgressView("Downloading…", value: f)
        case .installing: HStack { ProgressView().controlSize(.small); Text("Installing… the app will reopen.") }
        case .failed(let message): Text(message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        case .idle: EmptyView()
        }
    }
}
