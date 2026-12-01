import Foundation
import AppKit
import GRDB

extension Notification.Name {
    static let libraryChanged = Notification.Name("snag.libraryChanged")
}

final class Database {
    static let shared = Database()
    let dbQueue: DatabaseQueue

    private init() {
        try? FileManager.default.createDirectory(at: Library.root, withIntermediateDirectories: true)
        let dbURL = Library.root.appendingPathComponent("library.sqlite")
        do {
            dbQueue = try DatabaseQueue(path: dbURL.path)
            try migrator.migrate(dbQueue)
        } catch {
            // A damaged library or a full disk used to crash on every launch
            // with no explanation. Say what happened and where the backups are,
            // then quit without touching anything.
            Database.failAndQuit(error, dbURL: dbURL)
        }
    }

    private static func failAndQuit(_ error: Error, dbURL: URL) -> Never {
        let show = {
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "Snag can't open its library"
            alert.informativeText = """
            \(error.localizedDescription)

            Library: \(dbURL.path)
            Daily backups: \(Library.root.appendingPathComponent("backups").path)

            Nothing was changed. To restore, quit Snag, replace library.sqlite with \
            the newest backup (renamed to library.sqlite), and open Snag again.
            """
            alert.addButton(withTitle: "Show Backups")
            alert.addButton(withTitle: "Quit")
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.open(Library.root.appendingPathComponent("backups"))
            }
        }
        if Thread.isMainThread { show() } else { DispatchQueue.main.sync(execute: show) }
        exit(1)
    }

    /// A consistent copy of the live database at `url`. Copying the .sqlite
    /// file directly can capture a half-written page if a save lands mid-copy,
    /// and such a backup only reveals itself as corrupt when you need it.
    /// SQLite's online backup copies a transactionally consistent snapshot.
    func snapshot(to url: URL) throws {
        let fm = FileManager.default
        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).partial")
        try? fm.removeItem(at: tmp)
        do {
            let dest = try DatabaseQueue(path: tmp.path)
            try dbQueue.backup(to: dest)
            try dest.close()
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
        // Publish only a finished copy, so a crash never leaves a truncated
        // file under the real name.
        try? fm.removeItem(at: url)
        try fm.moveItem(at: tmp, to: url)
    }

    private var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v1") { db in
            try db.create(table: "folder") { t in
                t.column("id", .text).primaryKey()
                t.column("name", .text).notNull()
                t.column("parentId", .text)
                t.column("position", .integer).notNull().defaults(to: 0)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "item") { t in
                t.column("id", .text).primaryKey()
                t.column("name", .text).notNull()
                t.column("type", .text).notNull()
                t.column("ext", .text).notNull()
                t.column("folderId", .text)
                t.column("sizeBytes", .integer).notNull().defaults(to: 0)
                t.column("width", .integer).notNull().defaults(to: 0)
                t.column("height", .integer).notNull().defaults(to: 0)
                t.column("sourceURL", .text)
                t.column("pageURL", .text)
                t.column("note", .text).notNull().defaults(to: "")
                t.column("colors", .text).notNull().defaults(to: "[]")
                t.column("hash", .text)
                t.column("rating", .integer).notNull().defaults(to: 0)
                t.column("createdAt", .datetime).notNull()
                t.column("modifiedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
            }
            try db.create(index: "item_hash", on: "item", columns: ["hash"])
            try db.create(table: "tag") { t in
                t.column("id", .text).primaryKey()
                t.column("name", .text).notNull().unique()
            }
            try db.create(table: "item_tag") { t in
                t.column("itemId", .text).notNull()
                t.column("tagId", .text).notNull()
                t.primaryKey(["itemId", "tagId"])
            }
        }
        m.registerMigration("v2-folder-color") { db in
            try db.alter(table: "folder") { t in
                t.add(column: "color", .text)
            }
        }
        m.registerMigration("v3-item-sortindex") { db in
            try db.alter(table: "item") { t in
                t.add(column: "sortIndex", .double).notNull().defaults(to: 0)
            }
            // Seed the custom order from the default view (newest first).
            let ids = try String.fetchAll(db, sql: "SELECT id FROM item ORDER BY createdAt DESC")
            for (i, id) in ids.enumerated() {
                try db.execute(sql: "UPDATE item SET sortIndex = ? WHERE id = ?",
                               arguments: [Double(i + 1) * 1024, id])
            }
        }
        m.registerMigration("v4-accounts") { db in
            try db.create(table: "account") { t in
                t.column("id", .text).primaryKey()
                t.column("platform", .text).notNull()
                t.column("handle", .text).notNull()
                t.column("name", .text).notNull().defaults(to: "")
                t.column("url", .text)
                t.column("createdAt", .datetime).notNull()
            }
            try db.alter(table: "item") { t in
                t.add(column: "accountId", .text)
            }
            try db.create(index: "item_account", on: "item", columns: ["accountId"])
        }
        // v4's accounts were single platform presences. They become profiles,
        // grouped under accounts that can hold several (Tangle on Instagram,
        // on X, its Facebook page and its Meta ads all in one).
        m.registerMigration("v5-account-profiles") { db in
            try db.rename(table: "account", to: "profile")
            try db.alter(table: "profile") { t in
                t.add(column: "accountId", .text)
                t.add(column: "avatarFile", .text)
            }
            try db.create(table: "account") { t in
                t.column("id", .text).primaryKey()
                t.column("name", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            for row in try Row.fetchAll(db, sql: "SELECT id, handle, name FROM profile") {
                let id = UUID().uuidString
                let name: String = row["name"] ?? ""
                try db.execute(sql: "INSERT INTO account (id, name, createdAt) VALUES (?, ?, ?)",
                               arguments: [id, name.isEmpty ? row["handle"] as String : name, Date()])
                try db.execute(sql: "UPDATE profile SET accountId = ? WHERE id = ?",
                               arguments: [id, row["id"] as String])
            }
            try db.create(index: "profile_account", on: "profile", columns: ["accountId"])
            try db.alter(table: "item") { t in
                t.rename(column: "accountId", to: "profileId")
            }
            // Items saved before accounts existed name their author in the note.
            try Accounts.backfill(db)
        }
        // A carousel used to land as unrelated items named "Post (1)",
        // "Post (2)"… Slides become one group; earlier saves are grouped by
        // their shared post link and numbered names.
        m.registerMigration("v6-item-groups") { db in
            try db.alter(table: "item") { t in
                t.add(column: "groupId", .text)
                t.add(column: "groupIndex", .integer).notNull().defaults(to: 0)
            }
            try db.create(index: "item_group", on: "item", columns: ["groupId"])
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, name, pageURL FROM item
                WHERE deletedAt IS NULL AND pageURL IS NOT NULL AND pageURL != ''
                """)
            let numbered = try NSRegularExpression(pattern: #"^(.*) \((\d+)\)$"#)
            var groups: [String: [(id: String, n: Int)]] = [:]
            for row in rows {
                let name: String = row["name"]
                let ns = name as NSString
                guard let m = numbered.firstMatch(in: name, range: NSRange(location: 0, length: ns.length)),
                      let n = Int(ns.substring(with: m.range(at: 2))) else { continue }
                let key = (row["pageURL"] as String) + "\u{1}" + ns.substring(with: m.range(at: 1))
                groups[key, default: []].append((row["id"], n))
            }
            for members in groups.values where members.count > 1 {
                let gid = UUID().uuidString
                for (i, m) in members.sorted(by: { $0.n < $1.n }).enumerated() {
                    try db.execute(sql: "UPDATE item SET groupId = ?, groupIndex = ? WHERE id = ?",
                                   arguments: [gid, i, m.id])
                }
            }
        }
        // Photos saved one at a time from a tweet (x.com/<user>/status/<id>/photo/<n>)
        // carry no numbered names, so v6 missed them. Group them by tweet.
        m.registerMigration("v7-tweet-groups") { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, pageURL FROM item
                WHERE deletedAt IS NULL AND groupId IS NULL AND type != 'url' AND pageURL LIKE '%/status/%'
                """)
            var tweets: [String: [(id: String, photo: Int?)]] = [:]
            for row in rows {
                guard let post = Library.xPost(row["pageURL"]) else { continue }
                tweets[post.id, default: []].append((row["id"], post.photo))
            }
            for members in tweets.values where members.count > 1 {
                let gid = UUID().uuidString
                let ordered = members.sorted { ($0.photo ?? .max) < ($1.photo ?? .max) }
                for (i, m) in ordered.enumerated() {
                    try db.execute(sql: "UPDATE item SET groupId = ?, groupIndex = ? WHERE id = ?",
                                   arguments: [gid, i, m.id])
                }
            }
        }
        // The song or audio a reel or TikTok uses, so trending sounds can be
        // found again and reused with the platform's "Use audio".
        m.registerMigration("v8-sounds") { db in
            try db.create(table: "sound") { t in
                t.column("id", .text).primaryKey()
                t.column("platform", .text).notNull()
                t.column("title", .text).notNull()
                t.column("artist", .text).notNull().defaults(to: "")
                t.column("url", .text)
                t.column("original", .boolean).notNull().defaults(to: false)
                t.column("coverURL", .text)
                t.column("createdAt", .datetime).notNull()
            }
            try db.alter(table: "item") { t in
                t.add(column: "soundId", .text)
            }
            try db.create(index: "item_sound", on: "item", columns: ["soundId"])
        }
        // Search by meaning: each item's image vectors and the text read from
        // it (see SemanticSearch.swift).
        m.registerMigration("v9-semantic-index") { db in
            try db.create(table: "item_index") { t in
                t.column("itemId", .text).primaryKey()
                t.column("version", .text).notNull()
                t.column("vectors", .blob).notNull()
                t.column("ocr", .text).notNull().defaults(to: "")
                t.column("indexedAt", .datetime).notNull()
            }
        }
        return m
    }

    // Every write used to queue its own full reload, so moving or trashing N
    // items (or importing a batch) re-read the whole library N times on the
    // main thread. A reload reads the database as it is when it runs, so one
    // reload after a burst of writes shows all of them; later calls during the
    // burst are folded into the one already queued.
    private static let notifyLock = NSLock()
    private static var notifyPending = false

    static func notifyChanged() {
        notifyLock.lock()
        if notifyPending { notifyLock.unlock(); return }
        notifyPending = true
        notifyLock.unlock()
        DispatchQueue.main.async {
            notifyLock.lock(); notifyPending = false; notifyLock.unlock()
            NotificationCenter.default.post(name: .libraryChanged, object: nil)
        }
    }
}
