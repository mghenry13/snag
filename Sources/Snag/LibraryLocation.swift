import Foundation
import AppKit

// Where the library lives, and moving it.
//
// New installs keep the library in ~/Snag. Libraries made before that are in
// ~/Pictures/Snag and stay there until moved from Settings. The location is
// remembered in the "snag.libraryPath" default (snag-mcp reads it too).
//
// A move never happens while the library is open: Settings records the
// destination and restarts Snag, and the new process moves the folder the
// first time anything asks for Library.root, before the database opens.

enum LibraryLocation {
    static let pathKey = "snag.libraryPath"
    static let pendingKey = "snag.libraryPendingMove"
    static let moveResultKey = "snag.libraryMoveResult"

    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    static var legacy: URL { home.appendingPathComponent("Pictures/Snag", isDirectory: true) }
    static var standard: URL { home.appendingPathComponent("Snag", isDirectory: true) }

    /// The library folder for this run. Read once, by Library.root.
    static func resolve() -> URL {
        let d = UserDefaults.standard
        let fm = FileManager.default
        var root: URL
        if let p = d.string(forKey: pathKey), !p.isEmpty {
            root = URL(fileURLWithPath: p, isDirectory: true)
        } else {
            root = fm.fileExists(atPath: legacy.path) ? legacy : standard
            d.set(root.path, forKey: pathKey)
        }
        if let dest = d.string(forKey: pendingKey) {
            d.removeObject(forKey: pendingKey)
            let to = URL(fileURLWithPath: dest, isDirectory: true)
            do {
                try move(from: root, to: to)
                root = to
                d.set(root.path, forKey: pathKey)
                d.set("ok:" + to.path, forKey: moveResultKey)
            } catch {
                d.set("Couldn't move the library to \(to.path). It is still at \(root.path).\n\n\(error.localizedDescription)",
                      forKey: moveResultKey)
            }
        }
        return root
    }

    /// On one disk this is a rename, instant and all-or-nothing. Across disks
    /// the library is copied to a scratch name first, and the original is
    /// removed only once the copy is complete.
    private static func move(from: URL, to: URL) throws {
        let fm = FileManager.default
        if let why = problem(with: to, current: from) { throw message(why) }
        try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard fm.fileExists(atPath: from.path) else {
            try fm.createDirectory(at: to, withIntermediateDirectories: true)
            return
        }
        if sameVolume(from, to.deletingLastPathComponent()) {
            try fm.moveItem(at: from, to: to)
        } else {
            let tmp = to.deletingLastPathComponent().appendingPathComponent(".\(to.lastPathComponent).moving")
            try? fm.removeItem(at: tmp)
            do {
                try fm.copyItem(at: from, to: tmp)
                try fm.moveItem(at: tmp, to: to)
            } catch {
                try? fm.removeItem(at: tmp)
                throw error
            }
            try? fm.removeItem(at: from)
        }
    }

    /// Why the library can't go to `to`, or nil when it can.
    static func problem(with to: URL, current: URL) -> String? {
        let fm = FileManager.default
        let t = to.standardizedFileURL.path, c = current.standardizedFileURL.path
        if t == c { return "The library is already there." }
        if t.hasPrefix(c + "/") { return "The library can't go inside itself." }
        if fm.fileExists(atPath: t) { return "There's already a folder at \(t). Pick another place." }
        // iCloud syncing a live database corrupts it, and it can evict files.
        if t.contains("/Library/Mobile Documents/") || t.contains("/Library/CloudStorage/") {
            return "Cloud-synced folders (iCloud Drive, Dropbox, Google Drive) can corrupt the library while Snag writes to it. Pick a local folder."
        }
        if !fm.isWritableFile(atPath: to.deletingLastPathComponent().path)
            && fm.fileExists(atPath: to.deletingLastPathComponent().path) {
            return "Snag can't write to \(to.deletingLastPathComponent().path)."
        }
        return nil
    }

    private static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        let va = try? a.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        let vb = try? b.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        guard let va, let vb else { return false }
        return va.isEqual(vb)
    }

    private static func message(_ s: String) -> NSError {
        NSError(domain: "Snag.Library", code: 1, userInfo: [NSLocalizedDescriptionKey: s])
    }

    // MARK: From Settings

    /// Ask where to, confirm, then restart Snag to move it.
    @MainActor
    static func chooseAndMove() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = home
        panel.prompt = "Move Here"
        panel.message = "Choose where the Snag folder should go. Your home folder is a good place."
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        let to = parent.appendingPathComponent("Snag", isDirectory: true)
        if let why = problem(with: to, current: Library.root) {
            let a = NSAlert()
            a.messageText = "Can't move the library there"
            a.informativeText = why
            a.runModal()
            return
        }
        let size = ByteCountFormatter.string(fromByteCount: folderSize(Library.root), countStyle: .file)
        let a = NSAlert()
        a.messageText = "Move the library to \(to.path)?"
        a.informativeText = """
        Snag will quit, move the library (\(size)) from \(Library.root.path), and open again. \
        Everything comes along: pictures, videos, folders, tags and backups.
        """
        a.addButton(withTitle: "Move and Restart")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        UserDefaults.standard.set(to.path, forKey: pendingKey)
        UserDefaults.standard.synchronize()
        relaunch()
    }

    /// Opens Snag again once this process has quit.
    @MainActor
    static func relaunch() {
        let pid = ProcessInfo.processInfo.processIdentifier
        let app = Bundle.main.bundlePath.replacingOccurrences(of: "'", with: "'\\''")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; open '\(app)'"]
        try? p.run()
        NSApp.terminate(nil)
    }

    /// After a launch that moved the library: say how it went, once.
    @MainActor
    static func reportMove() {
        let d = UserDefaults.standard
        guard let result = d.string(forKey: moveResultKey) else { return }
        d.removeObject(forKey: moveResultKey)
        let a = NSAlert()
        if result.hasPrefix("ok:") {
            a.messageText = "Library moved"
            a.informativeText = "Your library is now in \(result.dropFirst(3))."
        } else {
            a.alertStyle = .warning
            a.messageText = "The library wasn't moved"
            a.informativeText = result
        }
        a.runModal()
    }

    static func folderSize(_ url: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in e {
            total += Int64((try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }
}
