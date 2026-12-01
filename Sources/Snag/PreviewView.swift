import SwiftUI
import AVKit
import WebKit

// GatherOS-style focus view: ambient blurred backdrop from the image itself,
// floating tilt-on-hover card, side peeks for prev/next, glass details panel.
/// The video playing in the preview, for the keyboard: Space plays and
/// pauses it, and plays it again from the start once it has ended.
enum PreviewPlayback {
    static weak var current: AVPlayer?

    /// False when no video is showing, so Space keeps its usual meaning.
    @discardableResult
    static func toggle() -> Bool {
        guard let p = current, let item = p.currentItem else { return false }
        if p.timeControlStatus == .paused || p.rate == 0 {
            let duration = item.duration
            let ended = duration.isNumeric && duration.seconds > 0
                && p.currentTime().seconds >= duration.seconds - 0.1
            if ended {
                p.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { _ in p.play() }
            } else {
                p.play()
            }
        } else {
            p.pause()
        }
        return true
    }
}

struct PreviewOverlay: View {
    @EnvironmentObject var state: AppState
    @State private var fullImage: NSImage? = nil
    @State private var player: AVPlayer? = nil

    var body: some View {
        if let item = state.previewItem {
            // Show the (instant) grid thumbnail while the full-res decode lands.
            let full = fullImage ?? ThumbCache.shared.cached(item, maxPixel: 640)
                ?? ThumbCache.shared.cached(item, maxPixel: 480)
                // A carousel slide the strip already decoded: no dark dip
                // in the backdrop while it is focused.
                ?? ThumbCache.shared.cached(item, maxPixel: 2400, original: item.itemType == .image)
            ZStack {
                ambientBackground(full, key: item.id)

                VStack(spacing: 0) {
                    topBar(item)
                    Spacer(minLength: 0)
                    HStack(spacing: 0) {
                        Spacer(minLength: 24)
                        Group {
                            let slides = state.members(of: item)
                            if slides.count > 1 {
                                CarouselStrip(slides: slides, focusedId: item.id, player: player)
                            } else {
                                centerCard(item, full: full)
                            }
                        }
                        .padding(.trailing, 300) // clear the details panel
                        Spacer(minLength: 24)
                    }
                    Spacer(minLength: 0)
                    slideDots(item)
                        .padding(.bottom, 10)
                        .padding(.trailing, 300)
                    navHint
                        .padding(.bottom, 14)
                        .padding(.trailing, 300)
                }

                detailsPanel(item)
            }
            // A carousel keeps one preview while its slides change focus;
            // rebuilding it per slide flashed the whole window.
            .id(item.groupId ?? item.id)
            .task(id: item.id) {
                if item.itemType == .video {
                    // One player per item — recreating it on every render
                    // (the old bug) resets playback before it starts.
                    let p = AVPlayer(url: Library.fileURL(for: item))
                    player = p
                    PreviewPlayback.current = p
                    p.play()
                } else {
                    player?.pause()
                    player = nil
                    PreviewPlayback.current = nil
                }
                let loaded = await ThumbCache.shared.load(
                    item, maxPixel: 2800, original: item.itemType == .image)
                if !Task.isCancelled { fullImage = loaded }
            }
            .onChange(of: state.previewItemId) { _, _ in
                state.previewZoom = 1.0
                fullImage = nil
                player?.pause()
                player = nil
                PreviewPlayback.current = nil
            }
            .onAppear { MultiItemDrag.shared.start() }
            .onDisappear {
                player?.pause()
                player = nil
                PreviewPlayback.current = nil
            }
            .transition(.opacity)
        }
    }

    // MARK: - Ambient backdrop (image, blur 60, saturate 1.2, scale 1.18, 62% black)

    @ViewBuilder
    private func ambientBackground(_ full: NSImage?, key: String) -> some View {
        GeometryReader { geo in
            ZStack {
                Theme.windowBG
                // Cross-fades to the next item's colours instead of cutting.
                if let full {
                    Image(nsImage: full)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .id(key)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.4), value: key)
            .saturation(1.2)
            .blur(radius: 60, opaque: true)
            .scaleEffect(1.18)
            .clipped()
            .overlay(Color.black.opacity(0.62))
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { state.previewItemId = nil }
    }

    // MARK: - Top bar

    @ViewBuilder
    private func topBar(_ item: Item) -> some View {
        let vis = state.visibleItems
        // A slide that is not its carousel's cover sits at the cover's place.
        let idx = (vis.firstIndex { $0.id == item.id }
            ?? item.groupId.flatMap { g in vis.firstIndex { $0.groupId == g } } ?? 0) + 1
        let slides = state.members(of: item)
        HStack(spacing: 12) {
            Image(systemName: "rectangle.on.rectangle")
                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.7))
            Text("\(idx) / \(vis.count)")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
            if slides.count > 1 {
                let slide = (slides.firstIndex { $0.id == item.id } ?? 0) + 1
                HStack(spacing: 4) {
                    Image(systemName: "square.stack").font(.system(size: 10.5))
                    Text("Slide \(slide) of \(slides.count)")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(.white.opacity(0.12)))
            }

            Spacer()

            Text("\(Int(state.previewZoom * 100))%")
                .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.7))
            Slider(value: $state.previewZoom, in: 0.5...3.0)
                .frame(width: 110).controlSize(.mini)

            Rectangle().fill(.white.opacity(0.22)).frame(width: 1, height: 16)

            // Share sheet: Messages, Mail, AirDrop... bookmarks share the
            // link, media shares the file itself.
            ShareLink(item: shareURL(item)) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            topIcon("square.and.arrow.down") { exportItem(item) }
            topIcon("trash") {
                // Only the slide on screen, as with the Delete key.
                state.trashItems([item.id], wholeGroups: false)
                state.previewItemId = nil
            }
            topIcon("xmark") { state.previewItemId = nil }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10).padding(.bottom, 8)
        .overlay(alignment: .bottom) {
            Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
        }
    }

    private func topIcon(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Center card (hover tilt + lift)

    @ViewBuilder
    private func centerCard(_ item: Item, full: NSImage?) -> some View {
        Group {
            if item.itemType == .video {
                PlayerHostView(player: player)
                    .aspectRatio(item.width > 0 ? CGFloat(item.width) / CGFloat(item.height) : 16/9,
                                 contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else if item.itemType == .url, let s = item.sourceURL, let url = URL(string: s) {
                LinkPreviewCard(item: item, url: url)
            } else if item.ext.lowercased() == "gif" {
                AnimatedGIFView(url: Library.fileURL(for: item))
                    .aspectRatio(item.width > 0 ? CGFloat(item.width) / CGFloat(item.height) : 1,
                                 contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else if let full {
                Image(nsImage: full)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "link").font(.system(size: 32)).foregroundStyle(.white.opacity(0.8))
                    Text(item.name).font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
                        .multilineTextAlignment(.center).frame(maxWidth: 380)
                    if let s = item.sourceURL, let url = URL(string: s) {
                        Button("Open Link") { NSWorkspace.shared.open(url) }
                    }
                }
                .padding(50)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(red: 0.078, green: 0.078, blue: 0.086).opacity(0.55)))
            }
        }
        .contextMenu {
            Button("Copy") { state.copyToClipboard([item]) }
                .keyboardShortcut("c")
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([Library.fileURL(for: item)])
            }
        }
        .onHover { MultiItemDrag.shared.previewHover(item.id, inside: $0 && item.itemType == .image) }
        .shadow(color: .black.opacity(0.2), radius: 1, y: 1)
        .shadow(color: .black.opacity(0.45), radius: 40, y: 30)
        .scaleEffect(state.previewZoom)
        .animation(.easeOut(duration: 0.15), value: state.previewZoom)
        .padding(.vertical, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Carousel dots

    /// One dot per slide of a carousel; click one to jump to it.
    @ViewBuilder
    private func slideDots(_ item: Item) -> some View {
        let slides = state.members(of: item)
        if slides.count > 1 {
            HStack(spacing: 7) {
                ForEach(slides) { s in
                    Circle()
                        .fill(.white.opacity(s.id == item.id ? 0.95 : 0.35))
                        .frame(width: 7, height: 7)
                        .contentShape(Rectangle().inset(by: -4))
                        .onTapGesture { state.previewItemId = s.id }
                }
            }
            .padding(.horizontal, 11).padding(.vertical, 7)
            .background(Capsule().fill(Color(red: 0.078, green: 0.078, blue: 0.086).opacity(0.55)))
        }
    }

    // MARK: - Bottom hint

    private var navHint: some View {
        HStack(spacing: 6) {
            keyCap("←"); keyCap("→")
            Text("to navigate")
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.65))
        }
        .padding(.horizontal, 11).padding(.vertical, 6)
        .background(Capsule().fill(Color(red: 0.078, green: 0.078, blue: 0.086).opacity(0.55)))
    }

    private func keyCap(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
            .frame(width: 17, height: 17)
            .background(RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.14)))
    }

    // MARK: - Details panel (glass, GatherOS style)

    @ViewBuilder
    private func detailsPanel(_ item: Item) -> some View {
        HStack {
            Spacer()
            Group {
                if ExternalFiles.isExternal(item.id) {
                    FileDetails(item: item, showThumb: false)
                        .background(RoundedRectangle(cornerRadius: 14).fill(.black.opacity(0.45)))
                } else {
                    DetailsPanel(item: item)
                }
            }
                .frame(width: 268)
                .padding(.top, 52).padding(.trailing, 16).padding(.bottom, 16)
        }
    }


    private func shareURL(_ item: Item) -> URL {
        if item.itemType == .url, let s = item.sourceURL, let url = URL(string: s) {
            return url
        }
        return Library.fileURL(for: item)
    }

    private func exportItem(_ item: Item) {
        Exporter.exportOne(item)
    }
}

/// A carousel in the preview: every slide in one row, the focused one centred
/// at full size and its neighbours in view on either side. Changing slides
/// glides the whole row sideways, so the next slide visibly travels in from
/// the side into the centre while the current one moves out to take its
/// neighbour's place. Neighbours are only slightly smaller and dimmer: a
/// strong dim made the move read as a cross-fade.
struct CarouselStrip: View {
    @EnvironmentObject var state: AppState
    let slides: [Item]
    let focusedId: String
    let player: AVPlayer?
    private let spacing: CGFloat = 32
    /// The slide laid out in the centre. It trails `focusedId` by one
    /// animated step: when the focus changes, the row is first drawn where it
    /// was, then moved to the new slide inside withAnimation. An implicit
    /// .animation(value:) on the row did not reliably catch the change, and
    /// the move then showed as a jump with the backdrop cross-fading.
    @State private var shownId: String?

    var body: some View {
        GeometryReader { geo in
            let maxH = max(geo.size.height - 60, 100)
            // Narrow enough that a good part of each neighbour stays on screen.
            let maxW = max(geo.size.width * 0.58, 100)
            let sizes = slides.map { size(of: $0, maxW: maxW, maxH: maxH) }
            let focus = slides.firstIndex { $0.id == (shownId ?? focusedId) } ?? 0
            // Where the focused slide's centre sits in the row.
            let before = sizes.prefix(focus).reduce(0) { $0 + $1.width + spacing }
            let shift = geo.size.width / 2 - (before + sizes[focus].width / 2)
            HStack(alignment: .center, spacing: spacing) {
                ForEach(Array(slides.enumerated()), id: \.element.id) { i, slide in
                    let focused = i == focus
                    slideView(slide, focused: focused)
                        .frame(width: sizes[i].width, height: sizes[i].height)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .shadow(color: .black.opacity(focused ? 0.45 : 0.3), radius: focused ? 40 : 20, y: focused ? 30 : 14)
                        .scaleEffect(focused ? state.previewZoom : 0.9)
                        .opacity(focused ? 1 : 0.6)
                        .contentShape(Rectangle())
                        // A click on a neighbour slides it into the centre;
                        // only the backdrop closes the preview.
                        .onTapGesture { if !focused { state.previewItemId = slide.id } }
                        // Neighbours drag through SwiftUI; the focused slide's
                        // drag is started by MultiItemDrag (see previewHover).
                        .itemDragSource(slide, enabled: !focused)
                        .onHover { MultiItemDrag.shared.previewHover(slide.id, inside: $0) }
                        .contextMenu {
                            Button("Copy") { state.copyToClipboard([slide]) }
                            Button("Show in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([Library.fileURL(for: slide)])
                            }
                        }
                }
            }
            .fixedSize()
            .offset(x: shift)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
            .animation(.easeOut(duration: 0.15), value: state.previewZoom)
        }
        .onAppear { shownId = focusedId }
        .onChange(of: focusedId) { _, new in
            // One timing for the glide, the grow and the brighten, so each
            // slide reads as one object travelling to its new place.
            withAnimation(.spring(response: 0.5, dampingFraction: 0.9)) { shownId = new }
        }
        // Fade the row out at its left and right edges so slides glide in
        // and out of view. The mask runs well past the top and bottom: a mask
        // (or clip) the size of the row cut the slides' shadows off in a
        // hard-edged band.
        .mask {
            LinearGradient(stops: [
                .init(color: .clear, location: 0), .init(color: .black, location: 0.06),
                .init(color: .black, location: 0.94), .init(color: .clear, location: 1),
            ], startPoint: .leading, endPoint: .trailing)
            .padding(.vertical, -200)
        }
    }

    private func size(of item: Item, maxW: CGFloat, maxH: CGFloat) -> CGSize {
        let aspect = item.width > 0 && item.height > 0 ? CGFloat(item.width) / CGFloat(item.height) : 0.8
        var w = min(maxW, maxH * aspect)
        w = max(w, 60)
        return CGSize(width: w, height: w / aspect)
    }

    @ViewBuilder
    private func slideView(_ slide: Item, focused: Bool) -> some View {
        if slide.itemType == .video, focused, let player {
            PlayerHostView(player: player)
        } else if slide.ext.lowercased() == "gif" {
            AnimatedGIFView(url: Library.fileURL(for: slide))
        } else {
            // Neighbours load too, so focusing one never shows a blank card.
            ThumbImage(item: slide, maxPixel: 2400, original: slide.itemType == .image) { img in
                ZStack {
                    Color.white.opacity(0.06)
                    if let img { Image(nsImage: img).resizable().aspectRatio(contentMode: .fill) }
                    else if let thumb = ThumbCache.shared.cached(slide, maxPixel: 640) {
                        Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fill)
                    }
                }
            }
        }
    }
}

struct DetailsPanel: View {
    @EnvironmentObject var state: AppState
    let item: Item
    @State private var nameDraft = ""
    @State private var noteDraft = ""
    @State private var loadedName = ""
    @State private var loadedNote = ""
    @State private var newTag = ""
    @State private var showInfo = false
    @State private var idCopied = false
    private enum Field { case name, note }
    @FocusState private var focus: Field?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Details")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                    Spacer()
                    Button { showInfo.toggle() } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(showInfo ? 0.9 : 0.5))
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showInfo, arrowEdge: .bottom) {
                        VStack(spacing: 9) {
                            infoRow("Saved", relativeSaved)
                            if item.width > 0 {
                                infoRow("Dimensions", "\(item.width) × \(item.height)")
                            }
                            infoRow("Size", ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file))
                        }
                        .padding(.horizontal, 15).padding(.vertical, 13)
                        .frame(width: 195)
                        .environment(\.colorScheme, .dark)
                    }
                }

                // Mini preview with type badge (tilts toward the mouse)
                TiltThumb(item: item)

                // Palette dots (click to copy hex)
                if !item.palette.isEmpty {
                    PaletteRow(colors: item.palette, dotSize: 15)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.06)))
                }

                // Who posted it, and where
                if let profile = state.profile(for: item), let account = state.account(for: item) {
                    accountCard(profile: profile, account: account)
                }
                if let sound = state.sound(for: item) {
                    SoundRow(sound: sound, onGlass: true, beforeShowAll: { commit(item.id) }, video: item)
                }

                fieldLabel("Name")
                glassField {
                    TextField("Name", text: $nameDraft)
                        .textFieldStyle(.plain).font(.system(size: 12))
                        .focused($focus, equals: .name)
                        .onSubmit { commit(item.id) }
                }

                fieldLabel("URL")
                glassField {
                    HStack(spacing: 5) {
                        TextField("https://...", text: .constant(item.sourceURL ?? ""))
                            .textFieldStyle(.plain).font(.system(size: 11.5))
                            .disabled(true)
                        if let s = item.sourceURL, let url = URL(string: s) {
                            Button { NSWorkspace.shared.open(url) } label: {
                                Image(systemName: "arrow.up.right.square")
                                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                            }.buttonStyle(.plain)
                        }
                    }
                }

                glassField {
                    TextField("Add a note", text: $noteDraft, axis: .vertical)
                        .textFieldStyle(.plain).font(.system(size: 11.5))
                        .lineLimit(1...4)
                        .focused($focus, equals: .note)
                        .onSubmit { commit(item.id) }
                }

                // Snag ID: one click copies `Snag item <id> "Name"` for a
                // chat with the Snag MCP connected.
                Button {
                    SnagReference.copy([item])
                    idCopied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { idCopied = false }
                } label: {
                    HStack(spacing: 6) {
                        Text("ID").font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.55))
                        Text(item.id).font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Image(systemName: idCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5))
                            .foregroundStyle(idCopied ? Color.green : .white.opacity(0.55))
                    }
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.08)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(idCopied ? "Copied" : "Copy “\(SnagReference.line(item))”")

                fieldLabel("Folders", icon: "folder")
                Menu {
                    Button("Uncategorized") { state.moveItem(item.id, to: nil) }
                    ForEach(state.folders) { f in
                        Button(f.name) { state.moveItem(item.id, to: f.id) }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(folderName)
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.85))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7, weight: .bold)).foregroundStyle(.white.opacity(0.5))
                    }
                    .padding(.horizontal, 9).padding(.vertical, 4.5)
                    .background(Capsule().fill(.white.opacity(0.08)))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()

                fieldLabel("Tags", icon: "number")
                let tags = state.tagsByItem[item.id] ?? []
                if !tags.isEmpty {
                    FlowChipsGlass(tags: tags) { state.removeTag($0, from: item) }
                }
                glassField {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
                        TextField("Add", text: $newTag)
                            .textFieldStyle(.plain).font(.system(size: 11.5))
                            .onSubmit { state.addTag(newTag, to: item); newTag = "" }
                    }
                }

                // Properties
                VStack(spacing: 6) {
                    if item.width > 0 { propRow("Dimensions", "\(item.width) × \(item.height)") }
                    propRow("Size", ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file))
                    HStack {
                        Text("Rating").font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.55))
                        Spacer()
                        HStack(spacing: 2) {
                            ForEach(1...5, id: \.self) { star in
                                Image(systemName: star <= item.rating ? "star.fill" : "star")
                                    .font(.system(size: 9))
                                    .foregroundStyle(star <= item.rating ? Theme.starYellow : .white.opacity(0.35))
                                    .onTapGesture {
                                        var it = item
                                        it.rating = (it.rating == star) ? 0 : star
                                        state.update(it)
                                    }
                            }
                        }
                    }
                }
                .padding(.top, 6)
            }
            .padding(13)
        }
        // A mouse-style scroll bar takes width. The content (whose thumbnail
        // height follows its width) sat right at the panel's height, so the
        // bar appearing made it fit, which hid the bar, which made it overflow:
        // the scroll bar flickered and the layout churned on every mouse move.
        .scrollIndicators(.never)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(red: 0.078, green: 0.078, blue: 0.086).opacity(0.55))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
        )
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.08)))
        .environment(\.colorScheme, .dark)
        .onAppear { load(item) }
        // Arrowing to the next item, closing the preview or pressing Esc
        // discarded an edit that had not been confirmed with Return.
        .onChange(of: item.id) { oldId, _ in
            commit(oldId)
            load(item)
        }
        .onChange(of: focus) { old, new in
            if old != nil && old != new { commit(item.id) }
        }
        .onDisappear { commit(item.id) }
    }

    private func load(_ it: Item) {
        nameDraft = it.name; noteDraft = it.note
        loadedName = it.name; loadedNote = it.note
    }

    private func commit(_ id: String?) {
        state.commitDrafts(itemId: id, name: nameDraft, loadedName: loadedName,
                           note: noteDraft, loadedNote: loadedNote)
        loadedName = nameDraft; loadedNote = noteDraft
    }

    private var folderName: String {
        item.folderId.flatMap { fid in state.folders.first { $0.id == fid }?.name } ?? "Uncategorized"
    }

    private var relativeSaved: String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: item.createdAt, relativeTo: Date())
    }

    /// The account the item came from: picture, name, platform and handle,
    /// with buttons to see everything from it and to open the profile.
    @ViewBuilder
    private func accountCard(profile: Profile, account: Account) -> some View {
        HStack(spacing: 9) {
            AvatarView(file: profile.avatarFile ?? state.avatarFile(of: account.id), name: account.name, size: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(account.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    PlatformBadge(platform: profile.platformInfo, height: 12)
                    Text(profile.handleLabel ?? profile.platformInfo.label)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Button {
                commit(item.id)
                state.blurTextFocus()
                state.previewItemId = nil
                state.filter = .account(account.id)
            } label: {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close and show everything from \(account.name)")
            if let u = profile.url, let url = URL(string: u) {
                Button { NSWorkspace.shared.open(url) } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open \(profile.platformInfo.label) profile")
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.08)))
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.system(size: 11.5)).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.system(size: 11.5))
        }
    }

    @ViewBuilder
    private func fieldLabel(_ text: String, icon: String? = nil) -> some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon).font(.system(size: 9)).foregroundStyle(.white.opacity(0.5))
            }
            Text(text).font(.system(size: 10)).foregroundStyle(.white.opacity(0.55))
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private func glassField<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.08)))
    }

    @ViewBuilder
    private func propRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.55))
            Spacer()
            Text(value).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.white.opacity(0.85))
        }
    }
}

/// Details-panel preview thumbnail that tilts toward the mouse (GatherOS feel).
struct TiltThumb: View {
    let item: Item
    @State private var tilt: CGPoint = .zero
    @State private var hovering = false

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topTrailing) {
                ThumbImage(item: item, maxPixel: 600) { img in
                    if let img {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                            .frame(width: geo.size.width, height: geo.size.height)
                    } else {
                        ZStack {
                            Color.white.opacity(0.06)
                            Image(systemName: "link").foregroundStyle(.white.opacity(0.6))
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                Text(item.itemType == .url ? "URL" : item.ext.uppercased())
                    .font(.system(size: 8.5, weight: .bold)).foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 5).padding(.vertical, 2.5)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.5)))
                    .padding(6)
            }
            .overlay(
                // Light sheen that follows the mouse, GatherOS-style
                RoundedRectangle(cornerRadius: 8)
                    .fill(
                        RadialGradient(
                            colors: [.white.opacity(hovering ? 0.22 : 0), .white.opacity(0)],
                            center: UnitPoint(x: 0.5 + tilt.x * 1.4, y: 0.5 + tilt.y * 1.4),
                            startRadius: 0,
                            endRadius: max(geo.size.width, 1) * 0.75
                        )
                    )
                    .allowsHitTesting(false)
            )
            .rotation3DEffect(.degrees(Double(tilt.x) * 9), axis: (x: 0, y: 1, z: 0))
            .rotation3DEffect(.degrees(Double(-tilt.y) * 9), axis: (x: 1, y: 0, z: 0))
            .shadow(color: .black.opacity(0.3), radius: 9, y: 6)
            .animation(.easeOut(duration: 0.12), value: tilt)
            .animation(.easeOut(duration: 0.18), value: hovering)
            // Mouse tracking for the tilt is off: it sat inside the details
            // scroll view and fed the hover/layout loop that pinwheeled the
            // app with a video open. `tilt` and `hovering` stay at rest.
        }
        .aspectRatio(aspect, contentMode: .fit)
    }

    private var aspect: CGFloat {
        item.width > 0 && item.height > 0 ? CGFloat(item.width) / CGFloat(item.height) : 4/3
    }
}

struct FlowChipsGlass: View {
    let tags: [String]
    let onRemove: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(chunked(), id: \.self) { row in
                HStack(spacing: 5) {
                    ForEach(row, id: \.self) { tag in
                        HStack(spacing: 4) {
                            Circle().fill(tagColor(tag)).frame(width: 6, height: 6)
                            Text(tag).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.85))
                            Image(systemName: "xmark")
                                .font(.system(size: 6.5, weight: .bold)).foregroundStyle(.white.opacity(0.5))
                                .onTapGesture { onRemove(tag) }
                        }
                        .padding(.horizontal, 7).padding(.vertical, 3.5)
                        .background(Capsule().fill(.white.opacity(0.08)))
                    }
                }
            }
        }
    }

    private func chunked() -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var width: CGFloat = 0
        for tag in tags {
            let w = CGFloat(tag.count) * 6.5 + 40
            if width + w > 235, !row.isEmpty { rows.append(row); row = []; width = 0 }
            row.append(tag); width += w
        }
        if !row.isEmpty { rows.append(row) }
        return rows
    }
}


/// AppKit AVPlayerView host. SwiftUI's VideoPlayer (_AVKit_SwiftUI) aborts in
/// class-metadata setup on this macOS build — the plain AppKit view is stable.
struct PlayerHostView: NSViewRepresentable {
    let player: AVPlayer?

    /// The preview's player, for F to take it full screen.
    static weak var current: AVPlayerView?

    /// F opens the video in its own black, screen-sized window playing the
    /// same AVPlayer. Putting the preview's own view into NSView full-screen
    /// mode kept its small frame, so the video sat in a corner.
    private static var fsWindow: NSWindow?
    private static weak var returnWindow: NSWindow?

    static var isFullScreen: Bool { fsWindow != nil }

    private final class FullScreenWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    static func toggleFullScreen(on screen: NSScreen?) {
        if let w = fsWindow {
            fsWindow = nil
            w.orderOut(nil)
            NSApp.presentationOptions = []
            returnWindow?.makeKeyAndOrderFront(nil)
            return
        }
        guard let player = current?.player, let screen = screen ?? NSScreen.main else { return }
        let w = FullScreenWindow(contentRect: screen.frame, styleMask: .borderless,
                                 backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.backgroundColor = .black
        w.collectionBehavior = [.fullScreenAuxiliary, .canJoinAllSpaces]
        let v = AVPlayerView()
        v.controlsStyle = .floating
        v.showsFullScreenToggleButton = false
        v.videoGravity = .resizeAspect
        v.player = player
        w.contentView = v
        w.setFrame(screen.frame, display: true)
        returnWindow = NSApp.keyWindow
        NSApp.presentationOptions = [.autoHideMenuBar, .autoHideDock]
        w.makeKeyAndOrderFront(nil)
        fsWindow = w
    }

    static func exitFullScreen() {
        if isFullScreen { toggleFullScreen(on: nil) }
    }

    /// Take exactly the space SwiftUI offers. Left to report its own size,
    /// AVPlayerView changed it as its controls faded in on hover, which
    /// relaid out the whole window, which re-ran hover: a loop that pinned
    /// the main thread and pinwheeled the app whenever a video was open.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PlayerContainer,
                      context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 640, height: 360))
    }

    /// SwiftUI sizes a plain container; the AVPlayerView inside fills it with
    /// ordinary autoresizing and keeps its own constraint layout to itself.
    /// Handing SwiftUI the AVPlayerView directly (with its constraints turned
    /// into autoresizing to stop the hover loop above) left its floating
    /// controls half-updated: the playhead moved but the elapsed time stayed
    /// at 00:00.
    final class PlayerContainer: NSView {
        let playerView = AVPlayerView()
        override init(frame: NSRect) {
            super.init(frame: frame)
            playerView.frame = bounds
            playerView.autoresizingMask = [.width, .height]
            playerView.controlsStyle = .floating
            playerView.showsFullScreenToggleButton = false
            addSubview(playerView)
        }
        required init?(coder: NSCoder) { fatalError("unused") }
        override var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
        }
    }

    func makeNSView(context: Context) -> PlayerContainer {
        let c = PlayerContainer()
        Self.current = c.playerView
        c.playerView.player = player
        return c
    }

    func updateNSView(_ c: PlayerContainer, context: Context) {
        if c.playerView.player !== player {
            c.playerView.player = player
        }
        // Arrowing to the next video while full screen plays it there too.
        if let fv = Self.fsWindow?.contentView as? AVPlayerView, fv.player !== player {
            fv.player = player
        }
    }
}

// MARK: - Live link preview

/// A saved link opens as the page itself, live, in a browser card: its icon,
/// title and address on top, and the way out to the real browser.
struct LinkPreviewCard: View {
    let item: Item
    let url: URL
    @State private var favicon: NSImage? = nil

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Group {
                    if let favicon {
                        Image(nsImage: favicon).resizable().interpolation(.high)
                    } else {
                        Image(systemName: "globe").resizable().foregroundStyle(.white.opacity(0.6))
                    }
                }
                .frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: 3))

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white).lineLimit(1)
                    Text(url.absoluteString).font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.5)).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 12)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                } label: {
                    Image(systemName: "link").font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Copy link")
                Button { NSWorkspace.shared.open(url) } label: {
                    HStack(spacing: 5) {
                        Text("Open in Browser")
                        Image(systemName: "arrow.up.right")
                    }
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(.white.opacity(0.16)))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color(red: 0.078, green: 0.078, blue: 0.086))

            LinkWebView(url: url)
        }
        .frame(minWidth: 480, idealWidth: 1100, maxWidth: 1400, minHeight: 300, maxHeight: .infinity)
        // A video card is the video's shape plus the header bar.
        .aspectRatio(LinkPreview.youTubeID(url.absoluteString) == nil ? 16 / 11 : 16 / 9.9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .task(id: item.id) {
            let file = LinkPreview.faviconURL(for: item)
            favicon = await Task.detached { NSImage(contentsOf: file) }.value
        }
    }
}

struct LinkWebView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let videoID = LinkPreview.youTubeID(url.absoluteString)
        // A YouTube link opens as its player, already playing. Other pages
        // stay quiet until clicked.
        config.mediaTypesRequiringUserActionForPlayback = videoID == nil ? .all : []
        config.preferences.isElementFullscreenEnabled = true
        let web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = LinkPreview.userAgent
        web.allowsBackForwardNavigationGestures = true
        if let videoID {
            web.loadHTMLString(LinkPreview.youTubePlayerHTML(videoID), baseURL: LinkPreview.playerBaseURL)
        } else {
            web.load(URLRequest(url: url))
        }
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {}

    static func dismantleNSView(_ web: WKWebView, coordinator: ()) {
        web.stopLoading()
        // Stop any audio or video the page started.
        web.loadHTMLString("", baseURL: nil)
    }
}

// MARK: - Drag out of the preview

extension View {
    /// Lets a picture in the preview be dragged into another app or onto a
    /// sidebar folder, like a card in the grid (see ItemDrag). Off for views
    /// with their own mouse handling: a playing video, a live link page.
    @ViewBuilder
    func itemDragSource(_ item: Item, enabled: Bool) -> some View {
        if enabled {
            onDrag { ItemDrag.provider(for: item) } preview: { CardDragPreview(item: item) }
        } else {
            self
        }
    }
}
