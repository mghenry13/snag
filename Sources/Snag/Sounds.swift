import Foundation
import AppKit
import AVFoundation
import GRDB

// Sounds: the song or audio a reel or TikTok uses.
//
// Joining a trend means posting with the platform's own "Use audio" button,
// which attaches the licensed track and links your post to the sound's page.
// So what matters is the sound's page, and Snag keeps one record per sound
// (title, artist, link) that every video using it points at. The browser
// extension reads the sound from the post's data; links sent from the phone
// get theirs from yt-dlp, which knows the track name but not the sound's id.

struct Sound: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable {
    static let databaseTableName = "sound"
    /// "<platform>:<the platform's sound id>", or "<platform>:name:<title|artist>"
    /// when only the name is known.
    var id: String
    var platform: String
    var title: String
    var artist: String
    /// The sound's page, where "Use audio" is.
    var url: String?
    /// The poster's own audio ("Original audio", "original sound"), not a
    /// released song.
    var original: Bool
    var coverURL: String?
    var createdAt: Date

    var platformInfo: Platform { Platform(rawValue: platform) ?? .other }

    /// "Romantic – Sugartapes", or "Original audio – @someone".
    var label: String { artist.isEmpty ? title : "\(title) – \(artist)" }
}

struct SoundInfo {
    var platform: String
    var soundId: String?
    var title: String
    var artist: String
    var url: String?
    var original: Bool
    var coverURL: String?

    var key: String {
        if let soundId, !soundId.isEmpty { return "\(platform):\(soundId)" }
        return "\(platform):name:\(title.lowercased())|\(artist.lowercased())"
    }

    /// The `sound` object the browser extension sends:
    /// {platform, id, title, artist, url, original, cover}.
    init?(json: Any?) {
        guard let d = json as? [String: Any] else { return nil }
        let platform = ((d["platform"] as? String) ?? "").lowercased()
        let title = ((d["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !platform.isEmpty, !title.isEmpty else { return nil }
        self.platform = platform
        self.title = title
        self.artist = ((d["artist"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let id = d["id"].map { "\($0)" } ?? ""
        self.soundId = id.isEmpty || id == "<null>" ? nil : id
        self.url = (d["url"] as? String).flatMap { $0.hasPrefix("https://") ? $0 : nil }
        self.original = (d["original"] as? Bool) ?? false
        self.coverURL = (d["cover"] as? String).flatMap { $0.hasPrefix("https://") ? $0 : nil }
    }

    /// From a yt-dlp info file: TikTok and others name the track and artist,
    /// but not the sound's id, so these group by name and have no page link.
    static func from(ytdlp info: [String: Any], link: String) -> SoundInfo? {
        let track = ((info["track"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !track.isEmpty else { return nil }
        let artists = (info["artists"] as? [String]) ?? []
        let artist = artists.isEmpty ? ((info["artist"] as? String) ?? "") : artists.joined(separator: ", ")
        let host = URL(string: link)?.host?.lowercased() ?? ""
        let platform = host.contains("tiktok") ? "tiktok" : host.contains("instagram") ? "instagram"
            : host.contains("youtube") || host.contains("youtu.be") ? "youtube" : host
        guard !platform.isEmpty else { return nil }
        return SoundInfo(json: ["platform": platform, "title": track, "artist": artist,
                                "original": track.lowercased().hasPrefix("original")])
    }
}

enum Sounds {
    /// Insert or refresh the sound, returning its id.
    @discardableResult
    static func upsert(_ info: SoundInfo, _ db: GRDB.Database) throws -> String {
        let id = info.key
        if var s = try Sound.fetchOne(db, key: id) {
            s.title = info.title
            s.artist = info.artist
            s.url = info.url ?? s.url
            s.original = info.original
            s.coverURL = info.coverURL ?? s.coverURL
            try s.update(db)
        } else {
            try Sound(id: id, platform: info.platform, title: info.title, artist: info.artist,
                      url: info.url, original: info.original, coverURL: info.coverURL,
                      createdAt: Date()).insert(db)
        }
        return id
    }

    static func attach(_ info: SoundInfo?, toItem itemId: String) {
        guard let info else { return }
        try? Database.shared.dbQueue.write { db in
            let id = try upsert(info, db)
            try db.execute(sql: "UPDATE item SET soundId = ? WHERE id = ?", arguments: [id, itemId])
        }
        Database.notifyChanged()
    }

    // MARK: - Audio out of a video

    enum ExportError: LocalizedError {
        case noAudio, failed(String)
        var errorDescription: String? {
            switch self {
            case .noAudio: return "This video has no sound."
            case .failed(let why): return why
            }
        }
    }

    /// Copy the video's sound into an .m4a. The track is already AAC, so it
    /// is rewrapped without re-encoding: instant, and no quality lost. Only
    /// when that is refused is it re-encoded.
    static func exportAudio(from video: URL, to out: URL) async throws {
        let asset = AVURLAsset(url: video)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw ExportError.noAudio }
        let duration = try await asset.load(.duration)
        // The sound alone: a passthrough of the whole file would carry the picture.
        let mix = AVMutableComposition()
        for t in tracks {
            let range = try await t.load(.timeRange)
            let ct = mix.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            try ct?.insertTimeRange(CMTimeRange(start: range.start, duration: min(range.duration, duration)),
                                    of: t, at: range.start)
        }
        var lastError: Error?
        for preset in [AVAssetExportPresetPassthrough, AVAssetExportPresetAppleM4A] {
            try? FileManager.default.removeItem(at: out)
            guard let session = AVAssetExportSession(asset: mix, presetName: preset),
                  session.supportedFileTypes.contains(.m4a) else { continue }
            session.outputURL = out
            session.outputFileType = .m4a
            await session.export()
            if session.status == .completed { return }
            lastError = session.error
        }
        try? FileManager.default.removeItem(at: out)
        throw ExportError.failed(lastError?.localizedDescription ?? "Export failed")
    }

    /// Export the sound of each video into ~/Downloads/Snag Audio, named after
    /// its sound when known, and show the files in Finder.
    @MainActor
    static func exportAudio(of items: [Item]) {
        let videos = items.filter { $0.itemType == .video }
        guard !videos.isEmpty else { return }
        let state = AppState.shared
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Snag Audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Task {
            var made: [URL] = []
            var failures: [String] = []
            var used = Set<String>()
            for item in videos {
                var base = state.sound(for: item).map { "\($0.label) – \(item.name)" } ?? item.name
                base = base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                base = String(base.prefix(120)).trimmingCharacters(in: .whitespaces)
                var name = base, n = 2
                while used.contains(name) || FileManager.default.fileExists(atPath: dir.appendingPathComponent(name + ".m4a").path) {
                    name = "\(base) \(n)"; n += 1
                }
                used.insert(name)
                let out = dir.appendingPathComponent(name + ".m4a")
                do {
                    try await exportAudio(from: Library.fileURL(for: item), to: out)
                    made.append(out)
                } catch {
                    failures.append("\(item.name): \(error.localizedDescription)")
                }
            }
            if !made.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(made) }
            if !failures.isEmpty {
                let alert = NSAlert()
                alert.messageText = made.isEmpty ? "Couldn't export the audio" : "Some audio couldn't be exported"
                alert.informativeText = failures.prefix(8).joined(separator: "\n")
                alert.runModal()
            }
        }
    }
}
