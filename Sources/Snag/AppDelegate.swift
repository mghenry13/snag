import AppKit
import WebKit
import SwiftUI
import ServiceManagement
import Carbon.HIToolbox
import Sparkle
import VideoToolbox

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var statusItem: NSStatusItem!
    var dragMonitor: DragMonitor!
    var panelController: DropPanelController!
    let apiServer = APIServer()
    var keyMonitor: Any?
    var gestureMonitor: Any?
    var navMonitor: Any?
    var swipeAccum: CGPoint = .zero
    var swipeFired = false
    var previewScrollMonitor: Any?
    private var previewScrollAccum: CGFloat = 0
    var magnifyMonitor: Any?
    var renameClickMonitor: Any?
    let updaterController = SPUStandardUpdaterController(startingUpdater: true,
                                                         updaterDelegate: nil,
                                                         userDriverDelegate: nil)
    private var gestureAccum = CGPoint.zero
    private var gestureAxis = 0 // 0 undecided, 1 horizontal (switch), 2 vertical (zoom)

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Dock icon straight from the bundle, sidestepping any stale icon cache.
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
        }
        // Facebook serves some reels as VP9, which AVFoundation refuses (no
        // playback, no thumbnail) until an app asks for the system's decoder.
        VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)
        Library.bootstrap()
        // After a restart that moved the library, say how it went.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { LibraryLocation.reportMove() }
        Library.refreshVideoThumbnailsOnce()
        Library.fillMissingVideoThumbnailsOnce()
        LinkPreview.backfillOnce()
        _ = Database.shared
        _ = AppState.shared
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
            self.backupDatabase()
            AppDelegate.installExtensionCopy()
            // Pictures for accounts saved before they had one.
            Accounts.fetchMissingAvatars()
        }

        // Search by meaning: loads (or first downloads) the model, then
        // indexes anything not indexed yet, in the background.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { SemanticSearch.shared.start() }

        // Optional cloud backup: only runs when R2 credentials are saved.
        if R2Sync.Config.load().isComplete {
            Task.detached(priority: .background) {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                await R2Sync.shared.syncNow()
                // From here the Mac picks up phone saves on its own.
                R2Sync.shared.startPolling()
            }
        }

        // First run: enable launch-at-login so the drop panel is always
        // there. (The app being quit looks like "drag stopped working".)
        if !UserDefaults.standard.bool(forKey: "snag.loginItemOffered") {
            UserDefaults.standard.set(true, forKey: "snag.loginItemOffered")
            try? SMAppService.mainApp.register()
        }

        // Main window
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = "Snag"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = NSColor(red: 0.09, green: 0.102, blue: 0.145, alpha: 1)
        window.isReleasedWhenClosed = false
        // Cmd+W hides rather than destroys this window, so close overlays
        // explicitly; otherwise a previewed video keeps playing unseen.
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                               object: window, queue: .main) { _ in
            AppState.shared.previewItemId = nil
            AppState.shared.visualSearchItem = nil
        }
        let host = NSHostingView(rootView: MainView().environmentObject(AppState.shared))
        window.contentView = host
        // Remember where the window was left, including which display.
        // Order matters: setFrameAutosaveName writes the CURRENT frame the
        // moment it is called, so restore first, then adopt the name.
        if !window.setFrameUsingName("SnagMainWindow") {
            window.center()
        }
        window.setFrameAutosaveName("SnagMainWindow")
        window.makeKeyAndOrderFront(nil)
        // The search field must not swallow keystrokes by default — typing
        // there happens only after a click or Cmd+K.
        DispatchQueue.main.async { self.window.makeFirstResponder(nil) }

        // Menu bar
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: "Snag")
        }
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Snag", action: #selector(openMain), keyEquivalent: "o")
        let updateItem = NSMenuItem(title: "Check for Updates…",
                                    action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                                    keyEquivalent: "")
        updateItem.target = updaterController
        menu.addItem(updateItem)
        menu.addItem(withTitle: "Show Drop Panel  ⌃⌥⌘B", action: #selector(showPanel), keyEquivalent: "")
        menu.addItem(.separator())
        let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(loginItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Snag", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu

        // Drop panel + macOS-wide drag watcher
        panelController = DropPanelController()
        dragMonitor = DragMonitor(panel: panelController)
        dragMonitor.mainWindow = window
        registerPanelHotkey()

        // Local API
        apiServer.start()

        // "Save to Snag" in the macOS Services (right-click) menu
        NSApp.servicesProvider = self
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
            NSUpdateDynamicServices()
        }

        // App menu (so cmd+Q, cmd+W, copy/paste work)
        buildMainMenu()

        // A click anywhere outside an inline folder rename ends it and saves
        // it, the way Finder does. Clicking empty space never moves focus on
        // its own, so without this the field stayed open.
        renameClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, AppState.shared.renamingFolderId != nil,
                  event.window === self.window else { return event }
            if let editor = self.window.firstResponder as? NSTextView,
               let field = editor.delegate as? NSView,
               field.convert(field.bounds, to: nil).contains(event.locationInWindow) {
                return event   // a click inside the field: keep editing
            }
            DispatchQueue.main.async { self.window.makeFirstResponder(self.window) }
            return event
        }

        // Right-hold mouse gestures in the preview: drag left/right switches
        // items, drag up/down zooms (Eagle's "right-click gesture").
        gestureMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .rightMouseDragged, .rightMouseUp]) { [weak self] event in
            guard let self, self.window.isKeyWindow,
                  AppState.shared.previewItemId != nil else { return event }
            let state = AppState.shared
            switch event.type {
            case .rightMouseDown:
                self.gestureAccum = .zero
                self.gestureAxis = 0
            case .rightMouseDragged:
                self.gestureAccum.x += event.deltaX
                self.gestureAccum.y += event.deltaY
                if self.gestureAxis == 0,
                   hypot(self.gestureAccum.x, self.gestureAccum.y) > 10 {
                    self.gestureAxis = abs(self.gestureAccum.x) > abs(self.gestureAccum.y) ? 1 : 2
                }
                if self.gestureAxis == 1, abs(self.gestureAccum.x) > 70 {
                    state.previewStep(self.gestureAccum.x > 0 ? 1 : -1)
                    self.gestureAccum = .zero
                } else if self.gestureAxis == 2 {
                    // Drag up (negative deltaY) zooms in.
                    state.previewZoom = min(3.0, max(0.5, state.previewZoom - event.deltaY * 0.012))
                }
            default:
                self.gestureAxis = 0
            }
            return nil // swallow right-clicks while the preview is open
        }

        // Sideways scrolling in the preview moves through a carousel's slides:
        // two fingers on a trackpad (a flick runs on through several with its
        // momentum), a Magic Mouse, a tilt wheel, or Shift + scroll wheel.
        // Vertical scrolling passes through (the details panel scrolls).
        previewScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
            guard let self, event.window === self.window,
                  let current = AppState.shared.previewItem,
                  AppState.shared.members(of: current).count > 1 else { return event }
            let state = AppState.shared
            if event.hasPreciseScrollingDeltas {
                if event.phase == .began { self.previewScrollAccum = 0 }
                let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
                guard abs(dx) > abs(dy) else { return event }
                self.previewScrollAccum += dx
                // One slide per ~120 pt of travel. Content follows the
                // fingers: moving left (negative) brings in the next slide.
                let step: CGFloat = 120
                while abs(self.previewScrollAccum) >= step {
                    let delta = self.previewScrollAccum < 0 ? 1 : -1
                    self.previewScrollAccum += CGFloat(delta) * step
                    if !state.previewSlideStep(delta) { self.previewScrollAccum = 0; break }
                }
                return nil
            }
            // A notched wheel: one slide per click. Shift turns vertical into sideways.
            let dx = event.deltaX != 0 ? event.deltaX
                : (event.modifierFlags.contains(.shift) ? event.deltaY : 0)
            guard dx != 0 else { return event }
            state.previewSlideStep(dx < 0 ? 1 : -1)
            return nil
        }

        // Trackpad pinch zooms the previewed image.
        magnifyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify]) { [weak self] event in
            guard let self, self.window.isKeyWindow,
                  AppState.shared.previewItemId != nil else { return event }
            let state = AppState.shared
            state.previewZoom = min(3.0, max(0.5, state.previewZoom * (1 + event.magnification)))
            return nil
        }

        // Back and forward: a mouse's side buttons, a Magic Mouse or
        // three-finger swipe, and a two-finger horizontal swipe on a trackpad
        // (when "Swipe between pages" is on in System Settings).
        navMonitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseUp, .swipe, .scrollWheel]) { [weak self] event in
            guard let self, event.window === self.window,
                  AppState.shared.previewItemId == nil,
                  AppState.shared.visualSearchItem == nil else { return event }
            let state = AppState.shared
            switch event.type {
            case .otherMouseUp:
                if event.buttonNumber == 3 { state.goBack(); return nil }
                if event.buttonNumber == 4 { state.goForward(); return nil }
            case .swipe:
                if event.deltaX > 0 { state.goBack(); return nil }
                if event.deltaX < 0 { state.goForward(); return nil }
            case .scrollWheel:
                // Trackpad two-finger and Magic Mouse one-finger swipes both
                // arrive as precise, phased scrolls. The grid only scrolls up
                // and down, so a clearly sideways one means back or forward.
                guard event.hasPreciseScrollingDeltas else { return event }
                if event.phase == .began {
                    self.swipeAccum = .zero
                    self.swipeFired = false
                }
                guard event.phase == .began || event.phase == .changed else { return event }
                self.swipeAccum.x += event.scrollingDeltaX
                self.swipeAccum.y += event.scrollingDeltaY
                // Mostly sideways and far enough: one step per gesture.
                if !self.swipeFired, abs(self.swipeAccum.x) > 90,
                   abs(self.swipeAccum.x) > abs(self.swipeAccum.y) * 2.5 {
                    self.swipeFired = true
                    // Fingers moving right (content follows) = back, as in Safari.
                    if self.swipeAccum.x > 0 { state.goBack() } else { state.goForward() }
                }
            default: break
            }
            return event
        }

        // Keyboard: space preview, arrows, esc
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            // A video in full screen lives in its own window, and its keys
            // (F, Escape, arrows) still belong to Snag.
            guard let self, self.window.isKeyWindow || PlayerHostView.isFullScreen else { return event }
            let state = AppState.shared
            // Escape closes overlays even while a text field is focused:
            // visual search first, then the preview.
            if event.keyCode == 53 {
                // A full-screen video steps back to the preview first.
                if PlayerHostView.isFullScreen {
                    PlayerHostView.exitFullScreen()
                    return nil
                }
                // Escape closes the Cmd+K search bar and clears its search.
                if state.quickSearchOpen {
                    state.closeQuickSearch(clear: true)
                    return nil
                }
                // Escape cancels an inline folder rename, leaving the old name.
                if state.renamingFolderId != nil {
                    state.renamingFolderId = nil
                    self.window.makeFirstResponder(nil)
                    return nil
                }
                if self.isTextEditing {
                    state.blurTextFocus()
                    return nil
                }
                if state.visualSearchItem != nil {
                    self.window.makeFirstResponder(nil)
                    state.visualSearchItem = nil
                    return nil
                }
                if state.previewItemId != nil {
                    self.window.makeFirstResponder(nil)
                    state.previewItemId = nil
                    return nil
                }
                return event
            }
            // Find Similar covers the grid. Its keys belong to it, so none of
            // the grid shortcuts (trash, rate, copy, undo) may act behind it.
            if state.visualSearchItem != nil { return event }
            let typing = self.isTextEditing
            // Command shortcuts we own: Cmd+Z undoes a grid reorder, Cmd+K focuses search.
            if event.modifierFlags.contains(.command) {
                if event.keyCode == 6, !typing, state.canUndoReorder { // z
                    state.undoReorder(); return nil
                }
                if event.keyCode == 8, !typing { // c — copy asset(s)
                    if state.copySelectionToClipboard() > 0 { return nil }
                    return event
                }
                if event.keyCode == 33, !typing { state.goBack(); return nil }    // [ — back
                if event.keyCode == 30, !typing { state.goForward(); return nil } // ] — forward
                if event.keyCode == 40 { // k — the search bar over the grid, on and off
                    if state.quickSearchOpen {
                        state.closeQuickSearch(clear: false)
                    } else {
                        state.openQuickSearch()
                    }
                    return nil
                }
                return event
            }
            if typing { return event } // typing in a field
            switch event.keyCode {
            case 49: // space
                // A video in the preview: play and pause it (from the start
                // again once it has ended). Escape or G closes the preview.
                if state.previewItemId != nil, state.previewItem?.itemType == .video,
                   PreviewPlayback.toggle() {
                    return nil
                }
                state.togglePreview(); return nil
            case 5: // g — back to the grid
                if state.previewItemId != nil {
                    PlayerHostView.exitFullScreen()
                    state.previewItemId = nil
                    return nil
                }
                return event
            case 3: // f — video full screen on and off
                if state.previewItem?.itemType == .video {
                    PlayerHostView.toggleFullScreen(on: self.window.screen)
                    return nil
                }
                return event
            case 123: state.previewStep(-1); return nil // left
            case 124: state.previewStep(1); return nil  // right
            case 51, 117: // delete / forward delete -> trash the selection
                // In the preview, only the item on screen. Trashing the rest
                // of a multi-selection you cannot see was a trap.
                let ids: Set<String> = state.previewItemId.map { [$0] }
                    ?? (state.selectedItemIds.isEmpty
                        ? (state.selectedItem.map { Set([$0.id]) } ?? [])
                        : state.selectedItemIds)
                guard !ids.isEmpty else { return event }
                // From the grid a carousel goes as a whole; in the preview
                // only the slide on screen.
                let inPreview = state.previewItemId != nil
                if let pid = state.previewItemId, ids.contains(pid) {
                    state.previewItemId = nil
                }
                state.trashItems(ids, wholeGroups: !inPreview)
                return nil
            case 18: state.setRating(1); return nil // 1-5 = star rating
            case 19: state.setRating(2); return nil
            case 20: state.setRating(3); return nil
            case 21: state.setRating(4); return nil
            case 23: state.setRating(5); return nil
            default: return event
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMain(); return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false // keep living in the menu bar
    }

    /// macOS Services handler: right-click a file, image, or URL anywhere → Save to Snag.
    @objc func saveToSnag(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        var saved = 0
        if let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            // Hashing and thumbnailing a large video takes seconds; never on main.
            DispatchQueue.global(qos: .userInitiated).async {
                for url in urls { _ = try? Library.importFile(at: url, folderId: nil) }
            }
            saved = urls.count
        } else if let str = pboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  str.hasPrefix("http") {
            Task { _ = try? await Library.importRemote(urlString: str, pageURL: nil, folderId: nil) }
            saved = 1
        }
        if saved == 0 {
            error.pointee = "Nothing Snag can save was selected" as NSString
        }
    }

    /// One dated copy of the index per day, kept two weeks. The files are
    /// content-addressed and never overwritten, so the DB is the fragile part.
    private func backupDatabase() {
        let fm = FileManager.default
        let dir = Library.root.appendingPathComponent("backups")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let today = dir.appendingPathComponent("library-\(df.string(from: Date())).sqlite")
        if !fm.fileExists(atPath: today.path) {
            do {
                try Database.shared.snapshot(to: today)
            } catch {
                NSLog("Snag daily backup failed: \(error)")
            }
        }
        if let old = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey]) {
            let cutoff = Date().addingTimeInterval(-14 * 86400)
            // Only dated database copies expire. r2-manifest.json lives in this
            // folder too; deleting it made the next sync re-upload everything.
            for url in old where url.lastPathComponent.hasPrefix("library-")
                                && url.pathExtension == "sqlite" {
                if let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate,
                   created < cutoff {
                    try? fm.removeItem(at: url)
                }
            }
        }
    }

    /// SwiftUI's field editors are private classes (e.g.
    /// _SystemTextFieldFieldEditor) that are NOT NSTextView — detect text
    /// editing by class name so shortcuts never fire while typing.
    private var isTextEditing: Bool {
        guard let fr = NSApp.keyWindow?.firstResponder ?? window.firstResponder else { return false }
        if fr is NSText { return true }
        // Keys typed into a web page (Pinterest's search box in Find Similar)
        // belong to the page. Before this, Backspace there trashed a library item.
        var view = fr as? NSView
        while let v = view {
            if v is WKWebView { return true }
            view = v.superview
        }
        let name = String(describing: type(of: fr))
        return name.contains("Text") || name.contains("Editor")
    }

    /// Stable on-disk copy of the Chrome extension for "Load unpacked" —
    /// survives app updates, unlike a path inside the .app bundle.
    static var extensionInstallURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Snag/extension")
    }

    static func installExtensionCopy() {
        guard let bundled = Bundle.main.url(forResource: "extension", withExtension: nil) else { return }
        let dest = extensionInstallURL
        let fm = FileManager.default
        try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: dest)
        try? fm.copyItem(at: bundled, to: dest)
    }

    @objc func openSettings() {
        openMain()
        AppState.shared.activeSheet = .settings
    }

    @objc func openMain() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc func showPanel() {
        panelController.show(sticky: true)
    }

    @objc func toggleStickyPanel() {
        panelController.toggleSticky()
    }

    /// Global hotkey ⌃⌥⌘B via Carbon — works everywhere, needs no permissions.
    private func registerPanelHotkey() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, _, userData in
            guard let userData else { return noErr }
            let me = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { me.toggleStickyPanel() }
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), nil)
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x534E_4147), id: 1) // 'SNAG'
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_B),
                                         UInt32(controlKey | optionKey | cmdKey),
                                         id, GetEventDispatcherTarget(), 0, &ref)
        NSLog("Snag hotkey register status: \(status)")
    }

    /// Read the real login-item state each time a menu opens, so a change
    /// made in Settings shows here too.
    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleLogin) {
            item.state = SMAppService.mainApp.status == .enabled ? .on : .off
        }
        if item.action == #selector(jumpToFolder(_:)) {
            return item.tag <= AppState.shared.numberedFolders.count
        }
        return true
    }

    @objc func jumpToFolder(_ sender: NSMenuItem) {
        window.makeKeyAndOrderFront(nil)
        AppState.shared.jumpToFolder(number: sender.tag)
    }

    @objc func toggleLogin(_ sender: NSMenuItem) {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
                sender.state = .off
            } else {
                try SMAppService.mainApp.register()
                sender.state = .on
            }
        } catch {
            NSLog("Launch at login toggle failed: \(error)")
        }
    }

    private func buildMainMenu() {
        let main = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Snag", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        let appUpdateItem = NSMenuItem(title: "Check for Updates…",
                                       action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                                       keyEquivalent: "")
        appUpdateItem.target = updaterController
        appMenu.addItem(appUpdateItem)
        appMenu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Snag", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Snag", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        main.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        main.addItem(editMenuItem)

        // Cmd+1 through Cmd+9 open the first nine top-level folders. The
        // sidebar shows each folder's number; titles here are filled in when
        // the menu opens, since folders change.
        let goMenuItem = NSMenuItem()
        let goMenu = NSMenu(title: "Go")
        goMenu.delegate = self
        for n in 1...9 {
            let item = NSMenuItem(title: "Folder \(n)", action: #selector(jumpToFolder(_:)),
                                  keyEquivalent: "\(n)")
            item.keyEquivalentModifierMask = .command
            item.tag = n
            item.target = self
            goMenu.addItem(item)
        }
        goMenuItem.submenu = goMenu
        main.addItem(goMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu
        main.addItem(windowMenuItem)

        NSApp.mainMenu = main
        // Registering it lets macOS add its own Window items (Fill, Center,
        // Move & Resize) with their shortcuts, such as Ctrl+Opt+Cmd+arrows.
        // Without it those shortcuts do nothing in Snag.
        NSApp.windowsMenu = windowMenu
    }
}

extension AppDelegate: NSMenuDelegate {
    /// The Go menu names each shortcut after the folder it opens right now.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu.title == "Go" else { return }
        let folders = AppState.shared.numberedFolders
        for item in menu.items where item.action == #selector(jumpToFolder(_:)) {
            item.title = item.tag <= folders.count ? folders[item.tag - 1].name : "Folder \(item.tag)"
        }
    }
}
