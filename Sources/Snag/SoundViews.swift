import SwiftUI
import AppKit

extension Sound {
    /// Where to reuse it: the sound's own page, or for a sound known only by
    /// name, a TikTok search for it.
    var pageURL: URL? {
        if let url, let u = URL(string: url) { return u }
        guard platform == "tiktok" else { return nil }
        var c = URLComponents(string: "https://www.tiktok.com/search")!
        c.queryItems = [URLQueryItem(name: "q", value: label)]
        return c.url
    }

    var openHelp: String {
        url != nil ? "Open the sound on \(platformInfo.label), where “Use audio” is"
                   : "Search \(platformInfo.label) for this sound"
    }
}

/// "♪ Song – Artist" with buttons to open the sound's page and to show every
/// saved video that uses it. In the inspector and in the spotlight's details.
struct SoundRow: View {
    @EnvironmentObject var state: AppState
    let sound: Sound
    /// The spotlight's darker glass, rather than the inspector's fields.
    var onGlass = false
    /// Runs before leaving for the sound's videos (the spotlight saves edits).
    var beforeShowAll: () -> Void = {}
    /// The video it's shown for, which adds an Export Audio button.
    var video: Item? = nil

    var body: some View {
        let count = state.count(for: .sound(sound.id))
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color(hex: sound.platformInfo.color).opacity(0.22))
                Image(systemName: sound.original ? "waveform" : "music.note")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(hex: sound.platformInfo.color))
            }
            .frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(sound.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92)).lineLimit(1)
                HStack(spacing: 4) {
                    PlatformBadge(platform: sound.platformInfo, height: 12)
                    Text(sound.artist.isEmpty ? (sound.original ? "Original audio" : "Sound") : sound.artist)
                        .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if count > 1 {
                Button {
                    beforeShowAll()
                    state.blurTextFocus()
                    state.previewItemId = nil
                    state.filter = .sound(sound.id)
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "square.grid.2x2").font(.system(size: 11))
                        Text("\(count)").font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show the \(count) saved videos that use this sound")
            }
            if let video, video.itemType == .video {
                ExportAudioButton(video: video, tint: .white.opacity(0.6))
            }
            if let page = sound.pageURL {
                Button { NSWorkspace.shared.open(page) } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(sound.openHelp)
            }
        }
        .padding(.horizontal, onGlass ? 9 : 8).padding(.vertical, onGlass ? 8 : 7)
        .background(RoundedRectangle(cornerRadius: onGlass ? 8 : 7)
            .fill(onGlass ? Color.white.opacity(0.08) : Theme.fieldBG))
        .contextMenu { SoundMenu(sound: sound) }
    }
}

struct SoundMenu: View {
    @EnvironmentObject var state: AppState
    let sound: Sound

    var body: some View {
        if let page = sound.pageURL {
            Button(sound.url != nil ? "Open Sound on \(sound.platformInfo.label)" : "Search \(sound.platformInfo.label)") {
                NSWorkspace.shared.open(page)
            }
        }
        if let url = sound.url {
            Button("Copy Sound Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url, forType: .string)
            }
        }
        Button("Copy Name") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(sound.label, forType: .string)
        }
        Divider()
        Button("Show Videos Using It") {
            state.blurTextFocus()
            state.previewItemId = nil
            state.filter = .sound(sound.id)
        }
        let videos = state.items(using: sound.id).filter { $0.itemType == .video }
        if let latest = videos.first {
            Button("Export Audio") { Sounds.exportAudio(of: [latest]) }
        }
    }
}

/// Above the grid when showing one sound's videos.
struct SoundHeader: View {
    @EnvironmentObject var state: AppState
    let sound: Sound

    var body: some View {
        let count = state.count(for: .sound(sound.id))
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(Color(hex: sound.platformInfo.color).opacity(0.22))
                Image(systemName: sound.original ? "waveform" : "music.note")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Color(hex: sound.platformInfo.color))
            }
            .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(sound.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    PlatformBadge(platform: sound.platformInfo, height: 13)
                    Text([sound.artist.isEmpty ? nil : sound.artist,
                          "\(count) saved video\(count == 1 ? "" : "s")"].compactMap { $0 }.joined(separator: "  ·  "))
                        .font(.system(size: 11)).foregroundStyle(Color(white: 0.7)).lineLimit(1)
                }
            }
            Spacer()
            if let page = sound.pageURL {
                Button { NSWorkspace.shared.open(page) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.right")
                        Text(sound.url != nil ? "Open Sound" : "Search \(sound.platformInfo.label)")
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(Theme.accent.opacity(0.85)))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .help(sound.openHelp)
            }
            Menu { SoundMenu(sound: sound) } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 15)).foregroundStyle(Theme.textSecondary)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }
}

/// Every sound the saved videos use, most used first: the trends you keep
/// saving rise to the top. Click a row for its videos.
struct SoundBrowserView: View {
    @EnvironmentObject var state: AppState

    enum Sort: String, CaseIterable, Identifiable {
        case most = "Most Used"
        case recent = "Recently Saved"
        case name = "Name"
        var id: String { rawValue }
    }

    @AppStorage("snag.sounds.sort") private var sortRaw = Sort.most.rawValue
    @AppStorage("snag.sounds.songsOnly") private var songsOnly = false
    @State private var query = ""
    @State private var platform: Platform? = nil
    @State private var hovered: String? = nil

    private var sort: Sort { Sort(rawValue: sortRaw) ?? .most }

    var body: some View {
        let bySound = itemsBySound()
        let present = Platform.tabOrder.filter { p in state.sounds.contains { $0.platformInfo == p } }
        let shown = filtered(bySound)
        VStack(spacing: 0) {
            controls(present: present, count: shown.count)
            Rectangle().fill(Theme.divider).frame(height: 1)
            if shown.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "music.note.list")
                        .font(.system(size: 30)).foregroundStyle(Theme.textSecondary.opacity(0.5))
                    Text(state.sounds.isEmpty
                         ? "No sounds yet. Reels and TikToks you save from now on keep the song they use."
                         : "No sounds match")
                        .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                .frame(maxWidth: .infinity).padding(30)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(shown) { s in row(s, items: bySound[s.id] ?? []) }
                    }
                    .padding(18)
                }
            }
        }
    }

    private func itemsBySound() -> [String: [Item]] {
        var out: [String: [Item]] = [:]
        for item in state.items where item.soundId != nil && state.isCover(item) {
            out[item.soundId!, default: []].append(item)
        }
        return out   // state.items is newest first already
    }

    private func filtered(_ bySound: [String: [Item]]) -> [Sound] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        var list = state.sounds.filter { s in
            if let platform, s.platformInfo != platform { return false }
            if songsOnly, s.original { return false }
            return q.isEmpty || s.title.lowercased().contains(q) || s.artist.lowercased().contains(q)
        }
        switch sort {
        case .most: break   // state.sounds is most used first
        case .recent:
            list.sort { (bySound[$0.id]?.first?.createdAt ?? .distantPast) > (bySound[$1.id]?.first?.createdAt ?? .distantPast) }
        case .name:
            list.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }
        return list
    }

    @ViewBuilder
    private func controls(present: [Platform], count: Int) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                TextField("Search sounds", text: $query).textFieldStyle(.plain).font(.system(size: 12))
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.fieldBG))
            .frame(maxWidth: 240)

            HStack(spacing: 5) {
                chip(nil, label: "All")
                ForEach(present, id: \.self) { p in chip(p, label: p.label) }
            }
            Toggle("Songs only", isOn: $songsOnly)
                .toggleStyle(.checkbox).font(.system(size: 11.5))
                .help("Hide “original audio”: sounds the poster recorded themselves")

            Spacer(minLength: 6)
            Text("\(count) sound\(count == 1 ? "" : "s")")
                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary).fixedSize()
            Menu {
                Picker("Sort", selection: $sortRaw) {
                    ForEach(Sort.allCases) { s in Text(s.rawValue).tag(s.rawValue) }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.arrow.down").font(.system(size: 10))
                    Text(sort.rawValue).font(.system(size: 11.5))
                }
                .foregroundStyle(Color(white: 0.85))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
    }

    private func chip(_ p: Platform?, label: String) -> some View {
        let on = platform == p
        return Button { platform = p } label: {
            HStack(spacing: 5) {
                if let p { Circle().fill(Color(hex: p.color)).frame(width: 6, height: 6) }
                Text(label).font(.system(size: 11.5))
            }
            .foregroundStyle(on ? .white : Color(white: 0.8))
            .padding(.horizontal, 9).padding(.vertical, 4.5)
            .background(Capsule().fill(on ? Theme.accent.opacity(0.85) : Theme.fieldBG))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func row(_ sound: Sound, items: [Item]) -> some View {
        let isHovered = hovered == sound.id
        HStack(spacing: 12) {
            // The latest videos that use it.
            HStack(spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    Group {
                        if i < items.count {
                            ThumbImage(item: items[i], maxPixel: 160) { img in
                                ZStack {
                                    Theme.fieldBG
                                    if let img { Image(nsImage: img).resizable().aspectRatio(contentMode: .fill) }
                                }
                            }
                        } else {
                            Theme.fieldBG
                        }
                    }
                    .frame(width: 38, height: 56).clipped()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: sound.original ? "waveform" : "music.note")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(hex: sound.platformInfo.color))
                    Text(sound.title).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(white: 0.93)).lineLimit(1)
                }
                HStack(spacing: 6) {
                    PlatformBadge(platform: sound.platformInfo, height: 12)
                    if !sound.artist.isEmpty {
                        Text(sound.artist).font(.system(size: 11)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                    if sound.original {
                        Text("Original audio").font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 5).padding(.vertical, 1.5)
                            .background(Capsule().strokeBorder(Theme.textSecondary.opacity(0.4)))
                    }
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                Text("\(items.count) video\(items.count == 1 ? "" : "s")")
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color(white: 0.85))
                if let last = items.first?.createdAt {
                    Text(Self.relative(last)).font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                }
            }
            if let page = sound.pageURL {
                Button { NSWorkspace.shared.open(page) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.right")
                        Text(sound.url != nil ? "Open Sound" : "Search")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 9).padding(.vertical, 4.5)
                    .background(Capsule().fill(isHovered ? Theme.accent.opacity(0.85) : Theme.fieldBG))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .help(sound.openHelp)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 9).fill(Theme.cardBG))
        .overlay(RoundedRectangle(cornerRadius: 9)
            .strokeBorder(isHovered ? Theme.accent.opacity(0.7) : Color.white.opacity(0.06), lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? sound.id : (hovered == sound.id ? nil : hovered) }
        .onTapGesture {
            state.blurTextFocus()
            state.filter = .sound(sound.id)
        }
        .contextMenu { SoundMenu(sound: sound).environmentObject(state) }
        .help("Show the videos that use \(sound.title)")
    }

    private static func relative(_ d: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: d, relativeTo: Date())
    }
}

/// Saves the video's sound as an .m4a in the library's Exports/Audio and
/// shows it in Finder (see Sounds.exportAudio).
struct ExportAudioButton: View {
    let video: Item
    var tint: Color = Theme.textSecondary

    var body: some View {
        Button { Sounds.exportAudio(of: [video]) } label: {
            Image(systemName: "square.and.arrow.down")
                .font(.system(size: 12)).foregroundStyle(tint)
                .frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Export Audio: save this video's sound as an .m4a")
    }
}
