import SwiftUI
import AVKit
import UniformTypeIdentifiers

struct MainView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                SidebarView()
                    .frame(width: 230)
                    .background(Theme.sidebarBG)
                Rectangle().fill(Theme.divider).frame(width: 1)
                if case .files(let path) = state.filter {
                    FilesNavPanel(path: path)
                        .frame(width: 210)
                        .background(Theme.sidebarBG.opacity(0.75))
                        .transition(.move(edge: .leading).combined(with: .opacity))
                    Rectangle().fill(Theme.divider).frame(width: 1)
                }
                VStack(spacing: 0) {
                    ToolbarView()
                    Rectangle().fill(Theme.divider).frame(height: 1)
                    if case .account(let id) = state.filter, let account = state.accountsById[id] {
                        AccountHeader(account: account)
                        Rectangle().fill(Theme.divider).frame(height: 1)
                    }
                    if case .sound(let id) = state.filter, let sound = state.soundsById[id] {
                        SoundHeader(sound: sound)
                        Rectangle().fill(Theme.divider).frame(height: 1)
                    }
                    if case .files(let path) = state.filter {
                        FilesHeader(path: path)
                        Rectangle().fill(Theme.divider).frame(height: 1)
                    }
                    if state.filter == .allTags {
                        TagCloudView()
                    } else if state.filter == .allAccounts {
                        AccountBrowserView()
                    } else if state.filter == .allSounds {
                        SoundBrowserView()
                    } else {
                        GridView()
                    }
                }
                .background(Theme.windowBG)
                .overlay(alignment: .bottom) {
                    if state.quickSearchOpen {
                        QuickSearchBar()
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.spring(response: 0.28, dampingFraction: 0.85), value: state.quickSearchOpen)
                Rectangle().fill(Theme.divider).frame(width: 1)
                InspectorView()
                    .frame(width: 252)
                    .background(Theme.inspectorBG)
            }
            // With an overlay open, the library behind it is out of reach anyway.
            // Leaving it hit-testable made SwiftUI walk the whole grid on every
            // mouse move, which pinwheeled the app with a video in the preview.
            .allowsHitTesting(state.previewItem == nil && state.visualSearchItem == nil)
            .animation(.spring(response: 0.3, dampingFraction: 0.9), value: state.isFilesFilter)
            if state.previewItem != nil {
                PreviewOverlay()
            }
            if state.visualSearchItem != nil {
                VisualSearchOverlay()
            }
        }
        .frame(minWidth: 1100, minHeight: 640)
        .preferredColorScheme(.dark)
        .sheet(item: $state.activeSheet) { sheet in
            switch sheet {
            case .settings:
                SettingsView().environmentObject(state)
            case .newFolder(let parent):
                NewFolderSheet(parentId: parent).environmentObject(state)
            }
        }
    }
}

// MARK: - Toolbar

struct ToolbarView: View {
    @EnvironmentObject var state: AppState
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 12) {
            // AppKit buttons: this strip sits in the window's transparent title
            // bar, which takes plain SwiftUI clicks as a window drag.
            HStack(spacing: 0) {
                NavArrowButton(symbol: "chevron.left", enabled: state.canGoBack, tip: "Back (⌘[)") { state.goBack() }
                    .frame(width: 24, height: 24)
                NavArrowButton(symbol: "chevron.right", enabled: state.canGoForward, tip: "Forward (⌘])") { state.goForward() }
                    .frame(width: 24, height: 24)
            }

            Text(state.filterTitle)
                .font(.system(size: 13, weight: .semibold))

            Spacer()

            HStack(spacing: 8) {
                Image(systemName: "minus")
                    .font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.textSecondary)
                Slider(value: $state.zoom, in: 120...340)
                    .frame(width: 110).controlSize(.mini)
                Image(systemName: "plus")
                    .font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.textSecondary)
            }

            Spacer()

            Menu {
                Picker("Layout", selection: $state.layout) {
                    ForEach(GridLayout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Picker("Sort by", selection: $state.sortBy) {
                    ForEach(SortBy.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Toggle("Show Name", isOn: $state.showName)
                Toggle("Show Star Rating", isOn: $state.showRating)
            } label: {
                Image(systemName: "squareshape.split.2x2.dotted")
                    .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            }
            .menuStyle(.borderlessButton)
            .frame(width: 28)

            Menu {
                // Flat list — no "Media Type" submenu to step through.
                ForEach(MediaFilter.allCases, id: \.self) { f in
                    Button {
                        state.mediaFilter = f
                    } label: {
                        Label(state.mediaFilter == f ? "✓ \(f.rawValue)" : f.rawValue,
                              systemImage: f.icon)
                    }
                }
            } label: {
                Image(systemName: state.mediaFilter.icon)
                    .font(.system(size: 13))
                    .foregroundStyle(state.mediaFilter == .all ? Theme.textSecondary : Theme.accent)
            }
            .menuStyle(.borderlessButton)
            .frame(width: 28)

            Menu {
                Picker("Rating", selection: $state.minRating) {
                    Text("Any rating").tag(0)
                    ForEach(1...5, id: \.self) { n in
                        Text(String(repeating: "★", count: n) + (n < 5 ? " and up" : "")).tag(n)
                    }
                }
            } label: {
                Image(systemName: state.minRating > 0 ? "star.fill" : "star")
                    .font(.system(size: 13))
                    .foregroundStyle(state.minRating > 0 ? Theme.starYellow : Theme.textSecondary)
            }
            .menuStyle(.borderlessButton)
            .frame(width: 28)

            if case .trash = state.filter {
                Button("Empty Trash") { state.emptyTrash() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                TextField("Search", text: $state.searchText)
                    .textFieldStyle(.plain).font(.system(size: 12.5))
                    .focused($searchFocused)
                    .onChange(of: state.searchFocusToken) { _, _ in searchFocused = true }
                    .onChange(of: state.searchBlurToken) { _, _ in searchFocused = false }
                    // Escape inside the field: macOS's input system eats the
                    // key before event monitors, so handle it HERE.
                    .onExitCommand {
                        searchFocused = false
                        state.blurTextFocus()
                    }
                    .onSubmit {
                        searchFocused = false
                        state.blurTextFocus()
                    }
                SemanticStatusDot()
                if !state.searchText.isEmpty {
                    Button { state.searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.fieldBG))
            .frame(width: 210)
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
    }
}

// MARK: - Grid (waterfall / grid / list)

struct GridView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        let items = state.visibleItems
        Group {
            if items.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "tray")
                        .font(.system(size: 34)).foregroundStyle(Theme.textSecondary.opacity(0.5))
                    Text(!state.searchText.isEmpty ? "No results"
                         : state.isFilesFilter ? (state.filesLoading ? "Loading…" : "No pictures or videos in this folder")
                         : "Nothing here yet. Drag anything in.")
                        .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                switch state.layout {
                case .waterfall: WaterfallView(items: items)
                case .grid: UniformGridView(items: items)
                case .list: ListLayoutView(items: items)
                }
            }
        }
        // Import surface for drops on empty grid space. It belongs HERE, not
        // as a subview of the window: an AppKit view added to the hosting view
        // sits above plain SwiftUI content and swallows every click on the
        // sidebar header, the + button and the settings gear.
        // AppKit routes a drop to the DEEPEST registered view, so the per-card
        // catchers still win over their own cards.
        .background(gridDropCatcher)
        .onAppear { MultiItemDrag.shared.start() }
    }

    /// In the Files browser, files dropped on the grid move into the folder
    /// on screen; everywhere else, drops import into the library.
    @ViewBuilder
    private var gridDropCatcher: some View {
        if case .files(let path) = state.filter {
            DropCatcher(folderId: nil, onFileURLs: { urls in
                FileOps.move(urls, to: URL(fileURLWithPath: path))
            })
        } else {
            DropCatcher(folderId: {
                if case .folder(let id) = state.filter { return id }
                return nil
            }())
        }
    }
}

struct WaterfallView: View {
    @EnvironmentObject var state: AppState
    let items: [Item]

    var body: some View {
        GeometryReader { geo in
            let spacing: CGFloat = 14
            let padding: CGFloat = 18
            let usable = geo.size.width - padding * 2
            let cols = max(2, Int((usable + spacing) / (state.zoom + spacing)))
            let colWidth = (usable - spacing * CGFloat(cols - 1)) / CGFloat(cols)
            let columns = distribute(items, into: cols, width: colWidth)
            ScrollView {
                HStack(alignment: .top, spacing: spacing) {
                    ForEach(0..<cols, id: \.self) { c in
                        LazyVStack(spacing: 18) {
                            ForEach(columns[c]) { item in
                                ItemCard(item: item, width: colWidth)
                            }
                        }
                    }
                }
                .padding(padding)
            }
        }
    }

    private func distribute(_ items: [Item], into cols: Int, width: CGFloat) -> [[Item]] {
        var columns: [[Item]] = Array(repeating: [], count: cols)
        var heights = Array(repeating: CGFloat(0), count: cols)
        for item in items {
            let aspect = item.width > 0 && item.height > 0 ? CGFloat(item.height) / CGFloat(item.width) : 0.75
            let layers = min(state.members(of: item).count, 3)
            let h = item.itemType == .url
                ? width / LinkCard.imageAspect + LinkCard.footerHeight + 12
                : layers > 1 ? ItemCard.stackHeight(item, layers: layers, width: width) + 44
                : width * min(max(aspect, 0.3), 2.5) + 44
            let target = heights.firstIndex(of: heights.min() ?? 0) ?? 0
            columns[target].append(item)
            heights[target] += h
        }
        return columns
    }
}

struct UniformGridView: View {
    @EnvironmentObject var state: AppState
    let items: [Item]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: state.zoom, maximum: state.zoom * 1.6), spacing: 16)],
                      alignment: .leading, spacing: 20) {
                ForEach(items) { item in
                    ItemCard(item: item, width: nil, fixedHeight: state.zoom * 0.72)
                }
            }
            .padding(18)
        }
    }
}

struct ListLayoutView: View {
    @EnvironmentObject var state: AppState
    let items: [Item]

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(items) { item in
                    let selected = state.selectedItemIds.contains(item.id)
                    HStack(spacing: 10) {
                        ThumbImage(item: item, maxPixel: 96) { img in
                            if let img {
                                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                            } else {
                                ZStack { Theme.cardBG; Image(systemName: "photo").font(.system(size: 11)).foregroundStyle(Theme.textSecondary) }
                            }
                        }
                        .frame(width: 36, height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: 5))

                        Text(item.name).font(.system(size: 12.5)).lineLimit(1)
                        Spacer()
                        if item.rating > 0 {
                            HStack(spacing: 1) {
                                ForEach(0..<item.rating, id: \.self) { _ in
                                    Image(systemName: "star.fill").font(.system(size: 8)).foregroundStyle(Theme.starYellow)
                                }
                            }
                        }
                        Text(item.itemType == .url ? (item.domain ?? "URL") : "\(item.width) × \(item.height)")
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                            .frame(width: 110, alignment: .trailing)
                        Text(ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file))
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                            .frame(width: 70, alignment: .trailing)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Theme.accent.opacity(0.35) : .clear))
                    .contentShape(Rectangle())
                    // One handler so a click selects at once instead of waiting
                    // out the double-click interval; the second click previews.
                    .onTapGesture {
                        if NSApp.currentEvent?.clickCount == 2 {
                            state.previewItemId = item.id
                        } else {
                            state.click(item.id)
                        }
                    }
                    .contextMenu { ItemMenu(item: item) }
                    .onHover { MultiItemDrag.shared.hover(item.id, inside: $0) }
                }
            }
            .padding(10)
        }
    }
}

/// Every drag from a grid card or list row starts here. A plain item drags
/// itself, a series (a carousel saved in one go from Instagram, X…) drags
/// every slide, and a card or row that is part of a multi-selection drags
/// every selected item, series included. SwiftUI's onDrag carries one item
/// and never started on a card at all (the AppKit drop view behind each card
/// takes the mouse), so this watches the mouse and starts an AppKit drag
/// session with one file per item, swallowing the drag events. Each file goes
/// as a plain file URL, the same as a Finder drag, so any app that takes
/// Finder files takes the set. Each also carries the pressed card's Snag id,
/// so dropping on a sidebar folder moves the whole selection (see draggedItemIds).
final class MultiItemDrag: NSObject, NSDraggingSource {
    static let shared = MultiItemDrag()

    /// The card or row under the mouse. Plain var: hover must not redraw the grid.
    private var hoveredId: String?

    func hover(_ id: String, inside: Bool) {
        if inside { hoveredId = id } else if hoveredId == id { hoveredId = nil }
    }

    /// The focused picture in the preview under the mouse. SwiftUI's onDrag
    /// never starts on it (the preview's own gestures win), so its drag starts
    /// here too, as a one-file AppKit drag.
    private var previewHoveredId: String?

    func previewHover(_ id: String, inside: Bool) {
        if inside { previewHoveredId = id } else if previewHoveredId == id { previewHoveredId = nil }
    }
    private var downId: String?
    private var downItems: [Item] = []
    private var downPoint: NSPoint = .zero
    private var monitor: Any?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            self?.handle(event) ?? event
        }
    }


    private func handle(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .leftMouseDown:
            // Armed only when the press would drag more than one file: a series,
            // or a card in a multi-selection. Not in the preview (it has its own
            // per-slide drag and covers the grid), and not on a Cmd+click,
            // which edits the selection.
            let state = AppState.shared
            // A card's tap handler runs after the press, when NSApp.currentEvent
            // may be another event: keep the press's modifiers for click().
            state.clickFlags = event.modifierFlags
            downId = nil
            downItems = []
            if state.previewItemId != nil {
                if let id = previewHoveredId, id == state.previewItemId,
                   let item = state.lookup(id), item.itemType != .video {
                    downId = id
                    downItems = [item]
                }
            } else if let id = hoveredId,
                      event.modifierFlags.isDisjoint(with: [.command, .shift]) {
                // Every card and row drag starts here, one item or many.
                // SwiftUI's onDrag never started on a card: the AppKit drop
                // view behind each card takes the mouse first.
                let items = draggedItems(from: id)
                if !items.isEmpty { downId = id; downItems = items }
            }
            if downId != nil { downPoint = event.locationInWindow }
            return event
        case .leftMouseDragged:
            guard let id = downId else { return event }
            let p = event.locationInWindow
            // Swallow small movements too, or SwiftUI starts its own drag.
            guard hypot(p.x - downPoint.x, p.y - downPoint.y) >= 3 else { return nil }
            let items = downItems
            downId = nil
            downItems = []
            begin(from: id, items: items, event: event)
            return nil
        default:
            downId = nil
            downItems = []
            return event
        }
    }

    private func begin(from id: String, items: [Item], event: NSEvent) {
        guard let view = event.window?.contentView else { return }
        let state = AppState.shared
        guard !items.isEmpty else { return }

        state.draggingItemId = id
        state.draggingFolderId = nil
        let mouse = view.convert(event.locationInWindow, from: nil)
        let side: CGFloat = 48
        let names = ItemDrag.uniqueBaseNames(items)
        let draggingItems: [NSDraggingItem] = items.enumerated().map { i, item in
            // A unique name only where it differs, so a lone Files-browser
            // file still goes as the original rather than a copy.
            let name = names[i] == ItemDrag.baseName(item) ? nil : names[i]
            let url = ItemDrag.exportURL(for: item, name: name)
            let pb = NSPasteboardItem()
            pb.setString(url.absoluteString, forType: .fileURL)
            // The pressed card's id on every file: Snag's drop targets read
            // one id and widen it to the selection (draggedItemIds).
            if let data = try? JSONEncoder().encode(["id": id]) {
                pb.setData(data, forType: NSPasteboard.PasteboardType(UTType.snagItem.identifier))
            }
            let dragItem = NSDraggingItem(pasteboardWriter: pb)
            let image = ThumbCache.shared.cached(item, maxPixel: 96)
                ?? NSWorkspace.shared.icon(forFile: url.path)
            let offset = CGFloat(min(i, 4)) * 4   // a small fanned stack under the cursor
            dragItem.setDraggingFrame(NSRect(x: mouse.x - side / 2 + offset, y: mouse.y - side / 2 - offset,
                                             width: side, height: side),
                                      contents: image)
            return dragItem
        }
        let session = view.beginDraggingSession(with: draggingItems, event: event, source: self)
        session.draggingFormation = .pile
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    /// What a drag from `id` carries: the selection when `id` is part of it,
    /// else just `id`, in screen order, each series widened to all its slides.
    private func draggedItems(from id: String) -> [Item] {
        let state = AppState.shared
        let ids = state.draggedItemIds(id)
        let onScreen = state.visibleItems.filter { ids.contains($0.id) }
        let picked = onScreen.isEmpty ? state.lookup(id).map { [$0] } ?? [] : onScreen
        var seen = Set<String>()
        return picked.flatMap { state.members(of: $0) }.filter { seen.insert($0.id).inserted }
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : [.copy, .move, .generic]
    }
}

// MARK: - Card

struct ItemCard: View {
    @EnvironmentObject var state: AppState
    let item: Item
    var width: CGFloat? = nil
    var fixedHeight: CGFloat? = nil

    private var isSelected: Bool { state.selectedItemIds.contains(item.id) }
    private var isExternal: Bool { ExternalFiles.isExternal(item.id) }
    @State private var insertTargeted = false
    @State private var hoverPlayer: AVPlayer? = nil
    @State private var videoHovering = false
    @State private var thumbWidth: CGFloat = 200
    @State private var hoverFrac: CGFloat = 0
    @State private var hoverSeconds: Double = 0

    var body: some View {
        VStack(alignment: .center, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                thumbnail
                if videoHovering, let hoverPlayer {
                    VideoScrubLayer(player: hoverPlayer)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .allowsHitTesting(false)
                    // Scrub bar along the bottom + timecode chip. Always muted.
                    VStack(spacing: 0) {
                        Spacer()
                        HStack {
                            Spacer()
                            Text(timecode(hoverSeconds))
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.95))
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.55)))
                                .padding(.trailing, 6).padding(.bottom, 7)
                        }
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.white.opacity(0.25))
                            Rectangle().fill(.white.opacity(0.9))
                                .frame(width: max(0, thumbWidth * hoverFrac))
                        }
                        .frame(height: 3)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .allowsHitTesting(false)
                }
                if isSelected {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Theme.accent, lineWidth: 2.5)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Theme.accent.opacity(0.10))
                        )
                        .allowsHitTesting(false)
                }
                if slides.count > 1 {
                    HStack(spacing: 3) {
                        Image(systemName: "square.stack").font(.system(size: 8.5, weight: .semibold))
                        Text("\(slides.count)").font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.5)))
                    .padding(5)
                } else if let chip {
                    Text(chip)
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 4.5).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.45)))
                        .padding(5)
                }
            }

            .background {
                // Geometry tracking costs a layout pass — only videos need it.
                if item.itemType == .video {
                    GeometryReader { g in
                        Color.clear.onAppear { thumbWidth = g.size.width }
                            .onChange(of: g.size.width) { _, w in thumbWidth = w }
                    }
                }
            }
            .onContinuousHover(coordinateSpace: .local) { phase in
                // Online-only files would download to scrub; leave them be.
                guard item.itemType == .video, !ExternalFiles.isDataless(item.id) else { return }
                switch phase {
                case .active(let p):
                    if hoverPlayer == nil {
                        let pl = AVPlayer(url: Library.fileURL(for: item))
                        pl.isMuted = true
                        hoverPlayer = pl
                    }
                    videoHovering = true
                    // Hover-scrub: x position maps to the timeline. Silent.
                    if let dur = hoverPlayer?.currentItem?.duration, dur.isNumeric, dur.seconds > 0 {
                        let frac = max(0, min(1, p.x / max(thumbWidth, 1)))
                        hoverFrac = frac
                        hoverSeconds = dur.seconds * frac
                        let tol = CMTime(seconds: 0.15, preferredTimescale: 600)
                        hoverPlayer?.seek(to: CMTime(seconds: dur.seconds * frac, preferredTimescale: 600),
                                          toleranceBefore: tol, toleranceAfter: tol)
                    }
                case .ended:
                    videoHovering = false
                    hoverPlayer?.pause()
                    hoverPlayer = nil
                }
            }
            if state.showRating, !isExternal {
                HStack(spacing: 1.5) {
                    ForEach(1...5, id: \.self) { star in
                        Image(systemName: star <= item.rating ? "star.fill" : "star")
                            .font(.system(size: 9))
                            .foregroundStyle(star <= item.rating
                                             ? Theme.starYellow
                                             : Theme.textSecondary.opacity(0.4))
                            .onTapGesture {
                                var it = item
                                it.rating = (it.rating == star) ? 0 : star
                                state.update(it)
                            }
                    }
                }
                .padding(.top, 1)
            }
            if state.showName, item.itemType != .url {
                Text(item.name)
                    .font(.system(size: 11.5)).lineLimit(2)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(isSelected ? Color.white : Color(white: 0.85))
                    .padding(.horizontal, 3).padding(.vertical, 1)
                    .background(isSelected ? Theme.accent.opacity(0.85) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                Text(caption)
                    .font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
            }
        }
        .contentShape(Rectangle())
        // One handler, like the list rows: a separate double-tap gesture made
        // the single tap wait, and by then the click's Cmd/Shift were lost.
        .onTapGesture {
            if NSApp.currentEvent?.clickCount == 2 {
                state.select(item.id, additive: false)
                state.previewItemId = item.id
            } else {
                state.click(item.id)
            }
        }
        .contextMenu { ItemMenu(item: item) }
        // Drags (one item or a selection) start in MultiItemDrag.
        .onHover { MultiItemDrag.shared.hover(item.id, inside: $0) }
        .overlay(alignment: .leading) {
            // Insert-before indicator for manual reordering
            if insertTargeted {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Theme.accent)
                    .frame(width: 3)
                    .offset(x: -8)
            }
        }
        // AppKit catcher so item drags (which carry file promises for
        // drag-out) land HERE for reorder instead of on the grid importer.
        // Always mounted: views added mid-drag are not reliably consulted
        // by an active drag session, and LazyVStack bounds the count anyway.
        .background(DropCatcher(
            folderId: {
                if case .folder(let id) = state.filter { return id }
                return nil
            }(),
            onTargeted: { t in if !isExternal { insertTargeted = t } },
            onInternalItem: { id in AppState.shared.reorderItem(id, before: item.id) },
            onFileURLs: isExternal ? { urls in
                FileOps.move(urls, to: ExternalFiles.url(item.id).deletingLastPathComponent())
            } : nil
        ))
    }

    private func timecode(_ s: Double) -> String {
        let m = Int(s) / 60
        let sec = s - Double(m * 60)
        return String(format: "%d:%05.2f", m, sec)
    }

    /// Every slide when this card is a carousel's cover.
    private var slides: [Item] { state.members(of: item) }

    /// How far each slide of a carousel steps up and right behind the one
    /// in front of it.
    static let stackStep: CGFloat = 10

    /// The height of a carousel's card in a waterfall column `width` wide:
    /// the cover at its own shape, plus the steps the slides behind take.
    static func stackHeight(_ cover: Item, layers: Int, width: CGFloat) -> CGFloat {
        let steps = CGFloat(max(layers - 1, 0)) * stackStep
        let aspect = cover.width > 0 && cover.height > 0 ? CGFloat(cover.height) / CGFloat(cover.width) : 1
        return (width - steps) * min(max(aspect, 0.3), 2.5) + steps
    }

    /// A carousel as a cascade inside the card's own rectangle: the cover
    /// bottom-left in front, up to two more slides stepping up and to the
    /// right behind it, each a little darker.
    @ViewBuilder
    private var stackThumbnail: some View {
        let layers = Array(slides.prefix(3))
        let step = Self.stackStep
        let steps = CGFloat(layers.count - 1) * step
        GeometryReader { g in
            let cw = max(g.size.width - steps, 0), ch = max(g.size.height - steps, 0)
            ZStack(alignment: .topLeading) {
                ForEach(Array(layers.enumerated().reversed()), id: \.element.id) { i, slide in
                    ThumbImage(item: slide, maxPixel: 640) { img in
                        ZStack {
                            Theme.cardBG
                            if let img { Image(nsImage: img).resizable().aspectRatio(contentMode: .fill) }
                        }
                    }
                    .frame(width: cw, height: ch)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                    .brightness(i == 0 ? 0 : (i == 1 ? -0.18 : -0.34))
                    // Each slide casts a little shadow onto the ones behind it.
                    .shadow(color: .black.opacity(i == layers.count - 1 ? 0 : 0.4), radius: 5, x: -2, y: 2)
                    .offset(x: CGFloat(i) * step, y: steps - CGFloat(i) * step)
                }
            }
        }
        .frame(width: width,
               height: fixedHeight ?? width.map { Self.stackHeight(item, layers: layers.count, width: $0) } ?? 160)
        .frame(maxWidth: width == nil ? .infinity : nil)
    }

    /// Subtle corner chip: real file type for media, URL only for bookmarks.
    private var chip: String? {
        switch item.itemType {
        case .url: return nil // the link card says it already
        case .video, .image:
            return (ExternalFiles.isDataless(item.id) ? "☁︎ " : "") + item.ext.uppercased()
        }
    }

    private var caption: String {
        if item.itemType == .url { return item.domain ?? "" }
        if item.width > 0 { return "\(item.width) × \(item.height)" }
        return item.ext.uppercased()
    }

    @ViewBuilder
    private var thumbnail: some View {
        // Selection is drawn on the OUTER stack instead: the hover-scrub
        // video layer sits above the thumbnail and would cover a ring drawn
        // in here, so selected videos looked unselected while hovered.
        let border = RoundedRectangle(cornerRadius: 8)
            .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
        if slides.count > 1 {
            stackThumbnail
        } else if item.itemType == .url {
            LinkCard(item: item, width: width, fixedHeight: fixedHeight)
        } else {
        ThumbImage(item: item, maxPixel: 640) { img in
            if let img {
                if let fixedHeight {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity).frame(height: fixedHeight)
                        .background(Theme.cardBG)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(border)
                } else {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                        .frame(width: width)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(border)
                }
            } else {
                ZStack {
                    Theme.cardBG
                    VStack(spacing: 6) {
                        Image(systemName: item.itemType == .url ? "link" : "photo")
                            .font(.system(size: 22)).foregroundStyle(Theme.textSecondary)
                        Text(item.itemType == .url ? (item.domain ?? "URL") : item.ext.uppercased())
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                }
                .frame(width: width, height: fixedHeight ?? placeholderHeight)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(border)
            }
        }
        // GIFs play in place, over their own still frame, so the card keeps
        // exactly the same size and position it had.
        .overlay {
            if item.ext.lowercased() == "gif" {
                AnimatedGIFView(url: Library.fileURL(for: item))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .allowsHitTesting(false)
            }
        }
        }
    }

    /// Keep waterfall placeholders at the item's real aspect so nothing jumps when decodes land.
    private var placeholderHeight: CGFloat {
        guard let width else { return 140 }
        if item.width > 0 && item.height > 0 {
            let aspect = CGFloat(item.height) / CGFloat(item.width)
            return width * min(max(aspect, 0.3), 2.5)
        }
        return width * 0.72
    }
}

/// A line to paste into a chat with Claude or ChatGPT while the Snag MCP is
/// connected: `Snag item <id> "Name"`. The MCP's get_item takes the id.
enum SnagReference {
    static func line(_ item: Item) -> String {
        let name = item.name.count > 60 ? String(item.name.prefix(60)) + "…" : item.name
        return name.isEmpty ? "Snag item \(item.id)" : "Snag item \(item.id) \"\(name)\""
    }

    static func copy(_ items: [Item]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(items.map(line).joined(separator: "\n"), forType: .string)
    }
}

struct ItemMenu: View {
    @EnvironmentObject var state: AppState
    let item: Item

    var body: some View {
        let sel = state.selectedItemIds
        let bulk = sel.count > 1 && sel.contains(item.id)
        if ExternalFiles.isExternal(item.id) {
            FileItemMenu(item: item)
        } else if item.deletedAt == nil, bulk {
            Button("Copy \(sel.count) Items") {
                state.copyToClipboard(state.items.filter { sel.contains($0.id) })
            }
            .keyboardShortcut("c")
            Button("Copy \(sel.count) Snag IDs") {
                SnagReference.copy(state.items.filter { sel.contains($0.id) })
            }
            Button("Export \(sel.count) Items…") { exportItems(Array(sel)) }
            let videos = state.items.filter { sel.contains($0.id) && $0.itemType == .video }
            if !videos.isEmpty {
                Button("Export Audio of \(videos.count) Video\(videos.count == 1 ? "" : "s")") { Sounds.exportAudio(of: videos) }
            }
            Menu("Move \(sel.count) to Folder") {
                Button("Uncategorized") { state.moveItems(sel, to: nil) }
                ForEach(state.folders) { f in
                    Button(f.name) { state.moveItems(sel, to: f.id) }
                }
            }
            Divider()
            Button("Move \(sel.count) to Trash", role: .destructive) { state.trashItems(sel) }
        } else if item.deletedAt == nil {
            Button("Preview") { state.select(item.id, additive: false); state.previewItemId = item.id }
            // The item right-clicked, even when it is not the selection.
            Button("Copy") { state.copyToClipboard([item]) }
                .keyboardShortcut("c")
            Button("Copy Snag ID") { SnagReference.copy([item]) }
            Menu("Move to Folder") {
                Button("Uncategorized") { state.moveItem(item.id, to: nil) }
                ForEach(state.folders) { f in
                    Button(f.name) { state.moveItem(item.id, to: f.id) }
                }
            }
            Button("Find Similar") {
                state.select(item.id, additive: false)
                state.visualSearchItem = item
            }
            ShareLink("Share…", item: item.itemType == .url
                      ? (item.sourceURL.flatMap { URL(string: $0) } ?? Library.fileURL(for: item))
                      : Library.fileURL(for: item))
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([Library.fileURL(for: item)])
            }
            if item.itemType == .video {
                Button("Export Audio") { Sounds.exportAudio(of: [item]) }
            }
            if let sound = state.sound(for: item) {
                Menu("Sound: \(sound.title)") { SoundMenu(sound: sound) }
            }
            if let s = item.sourceURL, let url = URL(string: s) {
                Button("Open Source Link") { NSWorkspace.shared.open(url) }
            }
            Divider()
            Button("Move to Trash", role: .destructive) { state.trashItem(item) }
        } else {
            Button("Restore") { state.restoreItem(item) }
        }
    }

    /// Copy the originals of the given items into a folder the user picks.
    private func exportItems(_ ids: [String]) {
        Exporter.exportMany(ids.compactMap { id in AppState.shared.items.first { $0.id == id } })
    }
}

// MARK: - Tag cloud (All Tags view)

struct TagCloudView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("Tags (\(state.allTags.count))")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                    .padding(.bottom, 4)
                let counts = tagCounts()
                FlowLayoutTags(tags: state.allTags.map(\.name)) { name in
                    Button {
                        state.filter = .all
                        state.searchText = name
                    } label: {
                        HStack(spacing: 5) {
                            Circle().fill(tagColor(name)).frame(width: 7, height: 7)
                            Text(name).font(.system(size: 12))
                            Text("\(counts[name] ?? 0)")
                                .font(.system(size: 10.5)).foregroundStyle(Theme.textSecondary)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 5.5)
                        .background(Capsule().fill(Theme.fieldBG))
                    }
                    .buttonStyle(.plain)
                }
                if state.allTags.isEmpty {
                    Text("No tags yet. Add one in the inspector.")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
                        .padding(.top, 30)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
    }

    private func tagCounts() -> [String: Int] {
        var out: [String: Int] = [:]
        for names in state.tagsByItem.values {
            for n in names { out[n, default: 0] += 1 }
        }
        return out
    }
}

func tagColor(_ name: String) -> Color {
    let palette: [Color] = [
        Color(hex: "#E8B93E"), Color(hex: "#5BB98C"), Color(hex: "#4DA6C9"),
        Color(hex: "#B47ADE"), Color(hex: "#E8734A"), Color(hex: "#5B7DE8"),
        Color(hex: "#C95B76"), Color(hex: "#7BC950"),
    ]
    var h = 5381
    for c in name.unicodeScalars { h = ((h << 5) &+ h) &+ Int(c.value) }
    return palette[abs(h) % palette.count]
}

struct FlowLayoutTags<Content: View>: View {
    let tags: [String]
    @ViewBuilder let content: (String) -> Content

    var body: some View {
        var rows: [[String]] = []
        var row: [String] = []
        var width: CGFloat = 0
        for tag in tags {
            let w = CGFloat(tag.count) * 7 + 60
            if width + w > 640, !row.isEmpty { rows.append(row); row = []; width = 0 }
            row.append(tag); width += w
        }
        if !row.isEmpty { rows.append(row) }
        return VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                HStack(spacing: 7) { ForEach(r, id: \.self) { content($0) } }
            }
        }
    }
}


/// Muted video layer for hover-scrub in the grid. Plain AVPlayerLayer:
/// no controls, no audio, none of the _AVKit_SwiftUI metadata crash.
final class VideoScrubNSView: NSView {
    let playerLayer = AVPlayerLayer()

    // Fully transparent to the mouse — otherwise this view eats the
    // mouse-down and video cards can no longer start drags.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { fatalError("unused") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}

struct VideoScrubLayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> VideoScrubNSView {
        let v = VideoScrubNSView(frame: .zero)
        v.playerLayer.player = player
        return v
    }

    func updateNSView(_ v: VideoScrubNSView, context: Context) {
        if v.playerLayer.player !== player {
            v.playerLayer.player = player
        }
    }
}


/// GIFs animate only in an NSImageView — SwiftUI's Image renders one frame.
/// The view is click-through: an AppKit view inside a card would otherwise
/// eat selection clicks and stop drags from starting (the same trap that
/// killed the sidebar's + button).
final class PassthroughImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    // Without this the view reports the GIF's own pixel size, and SwiftUI
    // grows the card to fit it — a GIF came out far larger than its neighbours.
    // Take whatever size the layout hands us instead.
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }
}

struct AnimatedGIFView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PassthroughImageView {
        let v = PassthroughImageView()
        v.imageScaling = .scaleProportionallyUpOrDown
        v.animates = true
        v.image = NSImage(contentsOf: url)
        v.setContentHuggingPriority(.defaultLow, for: .horizontal)
        v.setContentHuggingPriority(.defaultLow, for: .vertical)
        return v
    }

    func updateNSView(_ v: PassthroughImageView, context: Context) {
        if v.image == nil { v.image = NSImage(contentsOf: url) }
        v.animates = true
    }
}


/// What follows the cursor while a card is dragged. SwiftUI's default is the
/// whole card at grid size: a large opaque picture centred on the pointer,
/// which hid the cursor and covered the folder list you were aiming at. A
/// small, slightly see-through thumbnail keeps both in view.
struct CardDragPreview: View {
    let item: Item

    var body: some View {
        let side: CGFloat = 64
        let aspect: CGFloat = (item.width > 0 && item.height > 0)
            ? CGFloat(item.width) / CGFloat(item.height) : 1
        let w = aspect >= 1 ? side : side * aspect
        let h = aspect >= 1 ? side / aspect : side
        Group {
            if let img = ThumbCache.shared.cached(item, maxPixel: 640)
                ?? ThumbCache.shared.cached(item, maxPixel: 480) {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Theme.cardBG
                    Image(systemName: item.itemType == .url ? "link" : "photo")
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .frame(width: max(w, 28), height: max(h, 28))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
        .opacity(0.85)
    }
}

/// A saved link drawn the way a link looks when it is texted or posted: the
/// page's share image on top, then its title and site under it.
struct LinkCard: View {
    let item: Item
    var width: CGFloat?
    var fixedHeight: CGFloat?
    @State private var favicon: NSImage?

    /// The shape share images are made for (1200 × 630).
    static let imageAspect: CGFloat = 1.91
    static let footerHeight: CGFloat = 54

    var body: some View {
        VStack(spacing: 0) {
            ThumbImage(item: item, maxPixel: 640) { img in
                ZStack {
                    if let img {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        LinearGradient(colors: [Color(white: 0.2), Color(white: 0.13)],
                                       startPoint: .top, endPoint: .bottom)
                        Image(systemName: "globe")
                            .font(.system(size: 24, weight: .light))
                            .foregroundStyle(.white.opacity(0.35))
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: imageHeight)
                .clipped()
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color(white: 0.93))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 5) {
                    if let favicon {
                        Image(nsImage: favicon).resizable().interpolation(.high)
                            .frame(width: 11, height: 11)
                            .clipShape(RoundedRectangle(cornerRadius: 2.5))
                    } else {
                        Image(systemName: "link").font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Text(item.domain ?? "link")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: Self.footerHeight, maxHeight: Self.footerHeight,
                   alignment: .leading)
            .background(Color(white: 0.16))
        }
        .frame(width: width)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        .task(id: "\(item.id)|\(item.modifiedAt.timeIntervalSince1970)") {
            let file = LinkPreview.faviconURL(for: item)
            favicon = await Task.detached { NSImage(contentsOf: file) }.value
        }
    }

    private var imageHeight: CGFloat {
        if let fixedHeight { return max(fixedHeight - Self.footerHeight, 40) }
        return (width ?? 200) / Self.imageAspect
    }
}


/// A borderless AppKit button for the toolbar's back and forward arrows.
struct NavArrowButton: NSViewRepresentable {
    let symbol: String
    let enabled: Bool
    let tip: String
    let action: () -> Void

    final class Coordinator: NSObject {
        var action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        @objc func fire() { action() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(action) }

    func makeNSView(context: Context) -> NSButton {
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?.withSymbolConfiguration(config)
        let b = NSButton(image: img ?? NSImage(), target: context.coordinator, action: #selector(Coordinator.fire))
        b.isBordered = false
        b.bezelStyle = .regularSquare
        b.imagePosition = .imageOnly
        b.contentTintColor = .secondaryLabelColor
        b.toolTip = tip
        b.isEnabled = enabled
        return b
    }

    func updateNSView(_ b: NSButton, context: Context) {
        context.coordinator.action = action
        b.isEnabled = enabled
        b.alphaValue = enabled ? 1 : 0.4
    }
}

/// In the search field: a small sparkle when search by meaning is on, or its
/// progress while the model downloads or the library is being indexed.
struct SemanticStatusDot: View {
    @ObservedObject private var semantic = SemanticSearch.shared

    var body: some View {
        switch semantic.phase {
        case .off:
            EmptyView()
        case .ready:
            Image(systemName: "sparkles")
                .font(.system(size: 10)).foregroundStyle(Theme.textSecondary.opacity(0.7))
                .help("Searches by meaning and by the text in pictures too")
        case .downloading(let p):
            ProgressView(value: p).progressViewStyle(.circular).controlSize(.mini)
                .help("Downloading the search model: \(Int(p * 100))%")
        case .preparing:
            ProgressView().controlSize(.mini).help("Preparing search by meaning")
        case .indexing(let done, let total):
            ProgressView(value: Double(done), total: Double(max(total, 1))).progressViewStyle(.circular).controlSize(.mini)
                .help("Indexing for search by meaning: \(done) of \(total)")
        case .failed(let why):
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 10)).foregroundStyle(.orange)
                .help("Search by meaning is unavailable: \(why)")
        }
    }
}

/// Cmd+K: a search bar floating over the bottom of the grid. Typing filters
/// the grid live (words and meaning, like the toolbar field it shares its
/// text with). Return keeps the filter and closes it; Escape clears it.
struct QuickSearchBar: View {
    @EnvironmentObject var state: AppState
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.textSecondary)
            TextField("Search by name, tag, text or what it looks like", text: $state.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .focused($focused)
                .onSubmit { state.closeQuickSearch(clear: false) }
            SemanticStatusDot()
            if !state.searchText.isEmpty {
                Text(resultLabel)
                    .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.textSecondary)
                    .fixedSize()
            }
            HStack(spacing: 4) {
                keyHint("↩")
                Text("keep").foregroundStyle(Theme.textSecondary)
                keyHint("esc")
                Text("clear").foregroundStyle(Theme.textSecondary)
            }
            .font(.system(size: 10.5))
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: 620)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
        .padding(.horizontal, 24).padding(.bottom, 22)
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private var resultLabel: String {
        let n = state.visibleItems.count
        return n == 1 ? "1 item" : "\(n) items"
    }

    private func keyHint(_ k: String) -> some View {
        Text(k)
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 5).padding(.vertical, 1.5)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.1)))
    }
}
