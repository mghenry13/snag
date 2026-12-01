import SwiftUI
import UniformTypeIdentifiers
import GRDB

struct SidebarView: View {
    @EnvironmentObject var state: AppState
    @State private var expanded: Set<String> = []
    @State private var dropTarget: String? = nil   // folder id, or "" for the root header
    @State private var renameDraft = ""
    @FocusState private var renameFocused: Bool
    @AppStorage("snag.sidebar.accountsOpen") private var accountsOpen = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Library header
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 24, height: 24)
                Text("Snag").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button {
                    state.activeSheet = .newFolder(parent: nil)
                } label: {
                    Image(systemName: "plus").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                        // A bare 12pt glyph is a near-unhittable target; give
                        // the button real area to click.
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("New Folder")
            }
            .padding(.horizontal, 14).padding(.top, 38).padding(.bottom, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    smartRow(.all, icon: "square.grid.2x2", label: "All")
                    smartRow(.uncategorized, icon: "tray", label: "Uncategorized")
                    smartRow(.untagged, icon: "tag.slash", label: "Untagged")
                    smartRow(.recent, icon: "clock", label: "Recently Used")
                    smartRow(.random, icon: "shuffle", label: "Random")
                    smartRow(.allTags, icon: "tag", label: "All Tags")
                    smartRow(.allSounds, icon: "music.note.list", label: "Sounds")
                    smartRow(.trash, icon: "trash", label: "Trash")

                    Text(dropTarget == "" ? "Move to top level" : "Folders (\(state.folders.count))")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(dropTarget == "" ? Theme.accent : Theme.textSecondary)
                        .padding(.horizontal, 14).padding(.top, 16).padding(.bottom, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(dropTarget == "" ? Theme.accent.opacity(0.18) : .clear)
                                .padding(.horizontal, 8).padding(.top, 11)
                        )
                        .contentShape(Rectangle())
                        .onDrop(of: [UTType.snagFolder],
                                isTargeted: Binding(get: { dropTarget == "" },
                                                    set: { dropTarget = $0 ? "" : (dropTarget == "" ? nil : dropTarget) })) { providers in
                            // Drop a folder here to move it back to the top level.
                            for p in providers {
                                DragDecode.payloadId(p, type: .snagFolder) { id in
                                    guard let id else { return }
                                    DispatchQueue.main.async { AppState.shared.nestFolder(id, under: nil) }
                                }
                            }
                            return true
                        }

                    folderTree(parent: nil, depth: 0)

                    FilesSidebarSection(dropTarget: $dropTarget)

                    if !state.accounts.isEmpty { accountsSection }

                    // Empty space below the tree: right-click target for New Folder.
                    Color.clear
                        .frame(maxWidth: .infinity, minHeight: 160)
                        .contentShape(Rectangle())
                }
                .padding(.bottom, 12)
                // Folder drag-and-drop feel: rows spring into their new order,
                // expand/collapse eases, drop highlights fade quickly.
                .animation(.spring(response: 0.32, dampingFraction: 0.85), value: state.folders)
                .animation(.spring(response: 0.28, dampingFraction: 0.9), value: expanded)
                .animation(.easeOut(duration: 0.13), value: dropTarget)
            }
            .contextMenu {
                Button("New Folder") { state.activeSheet = .newFolder(parent: nil) }
            }

            Spacer(minLength: 0)

            HStack {
                Button { state.activeSheet = .settings } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Settings (⌘,)")
                Spacer()
            }
            .padding(10)
        }
        // A newly created subfolder must be visible: open its ancestors.
        .onChange(of: state.filter) { _, f in
            if case .folder(let id) = f {
                var cursor = state.folders.first { $0.id == id }?.parentId
                while let p = cursor {
                    expanded.insert(p)
                    cursor = state.folders.first { $0.id == p }?.parentId
                }
            }
        }
    }

    // MARK: - Accounts

    /// Who the library's items came from, most saved first.
    @ViewBuilder
    private var accountsSection: some View {
        Button {
            accountsOpen.toggle()
        } label: {
            HStack(spacing: 4) {
                Text("Accounts (\(state.accounts.count))")
                    .font(.system(size: 10.5, weight: .semibold))
                Image(systemName: accountsOpen ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                Spacer()
            }
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 14).padding(.top, 16).padding(.bottom, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        if accountsOpen {
            smartRow(.allAccounts, icon: "person.2", label: "All Accounts")
            ForEach(state.accounts) { account in accountRow(account) }
        }
    }

    @ViewBuilder
    private func accountRow(_ account: Account) -> some View {
        let filter = SidebarFilter.account(account.id)
        let selected = state.filter == filter
        let target = dropTarget == "acct:" + account.id
        let platforms = state.profiles(of: account.id).map(\.platformInfo)
        Button {
            state.blurTextFocus()
            state.filter = filter
        } label: {
            HStack(spacing: 8) {
                AvatarView(file: state.avatarFile(of: account.id), name: account.name, size: 18)
                Text(account.name).font(.system(size: 12.5))
                    .foregroundStyle(selected ? .white : Color(white: 0.85))
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                // Where they post, as small logos in each platform's color.
                HStack(spacing: 3) {
                    ForEach(Array(Set(platforms)).sorted { (Platform.tabOrder.firstIndex(of: $0) ?? 99) < (Platform.tabOrder.firstIndex(of: $1) ?? 99) }, id: \.self) { p in
                        if let icon = p.icon {
                            Image(nsImage: icon).renderingMode(.template).resizable()
                                .aspectRatio(contentMode: .fit).frame(width: 9, height: 9)
                                .foregroundStyle(selected ? .white : Color(hex: p.color))
                        } else {
                            Circle().fill(Color(hex: p.color)).frame(width: 5, height: 5)
                        }
                    }
                }
                Text("\(state.count(for: filter))")
                    .font(.system(size: 11))
                    .foregroundStyle(selected ? .white.opacity(0.8) : Theme.textSecondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(
                target ? Theme.accent.opacity(0.35) : selected ? Theme.accent.opacity(0.85) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .help(state.profiles(of: account.id).map { "\($0.platformInfo.label): \($0.handleLabel ?? $0.displayName)" }.joined(separator: "\n"))
        // Drag one account onto another to merge them.
        .onDrag {
            let provider = NSItemProvider()
            let id = account.id
            provider.registerDataRepresentation(forTypeIdentifier: UTType.snagAccount.identifier, visibility: .ownProcess) { done in
                done(try? JSONEncoder().encode(["id": id]), nil)
                return nil
            }
            return provider
        }
        .onDrop(of: [UTType.snagAccount],
                isTargeted: Binding(get: { target },
                                    set: { dropTarget = $0 ? "acct:" + account.id : (target ? nil : dropTarget) })) { providers in
            for p in providers {
                DragDecode.payloadId(p, type: .snagAccount) { id in
                    DispatchQueue.main.async {
                        guard let id, id != account.id, let from = state.accountsById[id] else { return }
                        AccountActions.confirmMerge(from, into: account)
                    }
                }
            }
            return true
        }
        .contextMenu { AccountMenu(account: account).environmentObject(state) }
    }

    @ViewBuilder
    private func smartRow(_ filter: SidebarFilter, icon: String, label: String) -> some View {
        let selected = state.filter == filter
        Button {
            state.blurTextFocus()
            state.filter = filter
            if filter == .random { state.randomSeed &+= 1 }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .frame(width: 16)
                    .foregroundStyle(selected ? .white : Theme.textSecondary)
                Text(label).font(.system(size: 12.5))
                    .foregroundStyle(selected ? .white : Color(white: 0.85))
                Spacer()
                Text("\(state.count(for: filter))")
                    .font(.system(size: 11))
                    .foregroundStyle(selected ? .white.opacity(0.8) : Theme.textSecondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 5.5)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Theme.accent.opacity(0.85) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
    }

    @ViewBuilder
    private func folderTree(parent: String?, depth: Int) -> some View {
        let q = state.folderFilterText.trimmingCharacters(in: .whitespaces).lowercased()
        let children = state.childFolders(of: parent)
        ForEach(Array(children.enumerated()), id: \.element.id) { idx, folder in
            let visible = q.isEmpty || subtreeMatches(folder, q: q)
            if visible {
                if q.isEmpty {
                    insertionSlot(parent: parent, index: idx, depth: depth)
                }
                // The first nine top-level folders carry their Cmd+number.
                folderRow(folder, depth: depth, number: parent == nil && idx < 9 ? idx + 1 : nil)
                if expanded.contains(folder.id) || !q.isEmpty {
                    AnyView(folderTree(parent: folder.id, depth: depth + 1))
                }
            }
        }
        if q.isEmpty, !children.isEmpty {
            insertionSlot(parent: parent, index: children.count, depth: depth)
        }
    }

    /// Thin gap between folder rows. Dragging a folder over it shows an accent
    /// line; dropping reorders the folder to that spot (same parent as the list).
    private func insertionSlot(parent: String?, index: Int, depth: Int) -> some View {
        let slotId = "slot:\(parent ?? "root"):\(index)"
        let active = dropTarget == slotId
        return HStack(spacing: 3) {
            Circle()
                .fill(Theme.accent)
                .frame(width: 5, height: 5)
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Theme.accent)
                .frame(height: 2.5)
        }
        .opacity(active ? 1 : 0)
        .scaleEffect(x: active ? 1 : 0.5, y: 1, anchor: .leading)
        .padding(.leading, 18 + CGFloat(depth) * 14)
        .padding(.trailing, 14)
        .frame(height: active ? 10 : 7)
        .contentShape(Rectangle())
            .onDrop(of: [UTType.snagFolder],
                    isTargeted: Binding(get: { dropTarget == slotId },
                                        set: { dropTarget = $0 ? slotId : (dropTarget == slotId ? nil : dropTarget) })) { providers in
                for p in providers {
                    DragDecode.payloadId(p, type: .snagFolder) { id in
                        guard let id else { return }
                        DispatchQueue.main.async {
                            AppState.shared.reorderFolder(id, parent: parent, index: index)
                        }
                    }
                }
                return true
            }
    }

    private func subtreeMatches(_ folder: Folder, q: String) -> Bool {
        if folder.name.lowercased().contains(q) { return true }
        return state.childFolders(of: folder.id).contains { subtreeMatches($0, q: q) }
    }

    @ViewBuilder
    private func folderRow(_ folder: Folder, depth: Int, number: Int? = nil) -> some View {
        let selected = state.filter == .folder(folder.id)
        let hasChildren = !state.childFolders(of: folder.id).isEmpty
        let isExpanded = expanded.contains(folder.id)
        HStack(spacing: 5) {
            // No arrows: the folder glyph itself is the disclosure.
            // A filled folder = has children; click it (or double-click the row) to expand.
            Image(systemName: hasChildren ? (isExpanded ? "folder.fill" : "folder.fill.badge.plus") : "folder")
                .font(.system(size: 12))
                .foregroundStyle(selected ? .white : (folder.color.map { Color(hex: $0) } ?? Theme.textSecondary))
                .onTapGesture {
                    if hasChildren {
                        if isExpanded { expanded.remove(folder.id) } else { expanded.insert(folder.id) }
                    } else {
                        state.filter = .folder(folder.id)
                    }
                }
            if state.renamingFolderId == folder.id {
                // Return saves, clicking away saves, Escape cancels.
                TextField("", text: $renameDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 3)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.3)))
                    .focused($renameFocused)
                    .onSubmit { finishRename(folder.id) }
                    .onChange(of: renameFocused) { _, focused in
                        if !focused { finishRename(folder.id) }
                    }
                    .onAppear { DispatchQueue.main.async { renameFocused = true } }
            } else {
                // One tap handler, not count:1 + count:2: a double-tap gesture makes
                // SwiftUI hold every single click for the double-click interval
                // (0.5s by default) before opening the folder.
                Text(folder.name).font(.system(size: 12.5)).lineLimit(1)
                    .foregroundStyle(selected ? .white : Color(white: 0.85))
                    .onTapGesture {
                        if NSApp.currentEvent?.clickCount == 2 {
                            startRename(folder)
                        } else {
                            state.blurTextFocus()
                            state.filter = .folder(folder.id)
                        }
                    }
            }
            Spacer()
            if let number {
                Text("⌘\(number)")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(selected ? .white.opacity(0.6) : Theme.textSecondary.opacity(0.7))
                    .help("Press ⌘\(number) to open this folder")
            }
            let n = state.count(for: .folder(folder.id))
            if n > 0 {
                Text("\(n)").font(.system(size: 11))
                    .foregroundStyle(selected ? .white.opacity(0.8) : Theme.textSecondary)
            }
        }
        .padding(.vertical, 5)
        .padding(.leading, 10 + CGFloat(depth) * 14)
        .padding(.trailing, 10)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(selected ? Theme.accent.opacity(0.85)
                      : (dropTarget == folder.id ? Theme.accent.opacity(0.28) : .clear))
        )
        .overlay(
            // Selection rectangle: this folder is the drop target.
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Theme.accent, lineWidth: dropTarget == folder.id ? 1.8 : 0)
        )
        .contentShape(Rectangle())
        // Opens on the first click; the second click of a double-click
        // expands or collapses. See the folder name's tap handler for why
        // this is not a separate onTapGesture(count: 2).
        .onTapGesture {
            if NSApp.currentEvent?.clickCount == 2 {
                guard hasChildren else { return }
                if isExpanded { expanded.remove(folder.id) } else { expanded.insert(folder.id) }
            } else {
                state.blurTextFocus()
                state.filter = .folder(folder.id)
            }
        }
        .onDrag {
            AppState.shared.draggingFolderId = folder.id
            AppState.shared.draggingItemId = nil
            let provider = NSItemProvider()
            let id = folder.id
            provider.registerDataRepresentation(forTypeIdentifier: UTType.snagFolder.identifier,
                                                visibility: .all) { completion in
                completion(try? JSONEncoder().encode(["id": id]), nil)
                return nil
            }
            return provider
        }
        .padding(.horizontal, 8)
        .contextMenu {
            Button("New Subfolder") {
                expanded.insert(folder.id)
                state.activeSheet = .newFolder(parent: folder.id)
            }
            Button("Rename") { startRename(folder) }
            Menu("Color") {
                ForEach(FolderColor.allCases, id: \.self) { fc in
                    Button {
                        setColor(folder, fc.rawValue)
                    } label: {
                        Label {
                            Text(fc.label)
                        } icon: {
                            Image(nsImage: Self.swatchImage(hex: fc.rawValue))
                        }
                        .labelStyle(.titleAndIcon)
                    }
                }
                Divider()
                Button("None") { setColor(folder, nil) }
            }
            Button("Delete Folder", role: .destructive) { deleteFolder(folder) }
        }
        .background(DropCatcher(
            folderId: folder.id,
            onTargeted: { t in dropTarget = t ? folder.id : (dropTarget == folder.id ? nil : dropTarget) },
            onInternalItem: { id in AppState.shared.moveItems(AppState.shared.draggedItemIds(id), to: folder.id) },
            onInternalFolder: { id in AppState.shared.nestFolder(id, under: folder.id) }
        ))
    }

    /// Colored dot for the Color menu. Menus render template images monochrome,
    /// so this draws a real bitmap with isTemplate false.
    static func swatchImage(hex: String) -> NSImage {
        var h = hex; if h.hasPrefix("#") { h.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: h).scanHexInt64(&v)
        let color = NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255.0,
                            green: CGFloat((v >> 8) & 0xFF) / 255.0,
                            blue: CGFloat(v & 0xFF) / 255.0, alpha: 1)
        let img = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5)).fill()
            return true
        }
        img.isTemplate = false
        return img
    }

    private func setColor(_ folder: Folder, _ hex: String?) {
        var f = folder
        f.color = hex
        try? Database.shared.dbQueue.write { db in try f.update(db) }
        Database.notifyChanged()
    }

    private func startRename(_ folder: Folder) {
        renameDraft = folder.name
        state.renamingFolderId = folder.id
    }

    private func finishRename(_ id: String) {
        // Escape clears renamingFolderId first, so a cancelled edit is not saved
        // when the field then loses focus.
        guard state.renamingFolderId == id else { return }
        state.renamingFolderId = nil
        state.renameFolder(id, to: renameDraft)
    }

    private func deleteFolder(_ folder: Folder) {
        let ids = state.descendantIds(of: folder.id)
        try? Database.shared.dbQueue.write { db in
            // Items fall back to Uncategorized; subfolders are deleted too.
            try Item.filter(ids.contains(Column("folderId"))).updateAll(db, Column("folderId").set(to: nil as String?))
            try Folder.filter(ids.contains(Column("id"))).deleteAll(db)
        }
        if case .folder(let cur) = state.filter, ids.contains(cur) { state.filter = .all }
        Database.notifyChanged()
    }
}


/// New folder / new subfolder prompt. Presented by MainView's single sheet
/// presenter — see SnagSheet.
struct NewFolderSheet: View {
    @EnvironmentObject var state: AppState
    let parentId: String?
    @State private var name = ""
    @FocusState private var focused: Bool

    private var parentName: String? {
        parentId.flatMap { id in state.folders.first { $0.id == id }?.name }
    }

    var body: some View {
        VStack(spacing: 14) {
            Text(parentName.map { "New Folder in \($0)" } ?? "New Folder")
                .font(.headline)
            TextField("Folder name", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
                .focused($focused)
                .onSubmit(create)
            HStack {
                Button("Cancel") { state.activeSheet = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Create", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(22)
        .onAppear { focused = true }
    }

    private func create() {
        let clean = name.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { return }
        let folder = state.createFolder(name: clean, parentId: parentId)
        state.activeSheet = nil
        state.filter = .folder(folder.id)
    }
}
