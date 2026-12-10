// Paper — a minimalist writing app.
// A thin native macOS shell around web/index.html using the system WebKit.
// Documents are plain Markdown files in ~/Documents/Paper.
// The Mac is the sync hub for the iOS app (see shared/Sync.swift).

import Cocoa
import WebKit

// MARK: - Storage

// PAPER_HOME (for testing) keeps documents, sync state and prefs out of the real ones.
let paperHome: URL? = ProcessInfo.processInfo.environment["PAPER_HOME"].map { URL(fileURLWithPath: $0) }

let store: DocStore = {
    let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    return DocStore(dir: paperHome?.appendingPathComponent("docs") ?? base.appendingPathComponent("Paper", isDirectory: true),
                    trashDir: nil)
}()

let prefs: UserDefaults = paperHome.flatMap { _ in UserDefaults(suiteName: "com.frankwhoee.paper.testing") } ?? .standard

let syncStateURL: URL = paperHome?.appendingPathComponent("sync.json")
    ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Paper/sync.json")

// MARK: - App

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate,
                         WKNavigationDelegate, WKScriptMessageHandlerWithReply {
    var window: NSWindow!
    var web: WKWebView!
    var flushed = false
    var hub: SyncHub!

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()

        // WebKit checks spelling as you type only if this is on (it's off by
        // default outside Safari); the page turns it on and off per field with
        // the spellcheck attribute (⌘;).
        UserDefaults.standard.set(true, forKey: "WebContinuousSpellCheckingEnabled")
        // Never turn -- into an em dash (macOS "smart dashes"): it breaks
        // Markdown and the <!-- publish: … --> line.
        UserDefaults.standard.set(false, forKey: "WebAutomaticDashSubstitutionEnabled")
        let config = WKWebViewConfiguration()
        config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "paper")
        config.setURLSchemeHandler(ImageScheme(), forURLScheme: ImageScheme.scheme)
        web = WKWebView(frame: .zero, configuration: config)
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 780),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Paper"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 420, height: 320)
        window.backgroundColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.086, green: 0.086, blue: 0.078, alpha: 1)
                : NSColor(srgbRed: 0.984, green: 0.980, blue: 0.969, alpha: 1)
        }
        window.contentView = web
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("PaperMainWindow")

        if let html = Bundle.main.url(forResource: "index", withExtension: "html") {
            web.loadFileURL(html, allowingReadAccessTo: html.deletingLastPathComponent())
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        startSync()
    }

    // MARK: Sync

    func js(_ call: String, _ args: [String: Any]) {
        web.callAsyncJavaScript(call, arguments: args, in: nil, in: .page) { result in
            if case let .failure(e) = result { syncDebug?("js failed: \(e)") }
        }
    }

    func toast(_ msg: String, _ seconds: Double) {
        js("if (window.paperToast) window.paperToast(msg, ms)", ["msg": msg, "ms": seconds * 1000])
    }

    func startSync() {
        if paperHome != nil { syncDebug = { FileHandle.standardError.write("sync: \($0)\n".data(using: .utf8)!) } }
        hub = SyncHub(store: store, stateURL: syncStateURL, name: Host.current().localizedName ?? "Mac")
        hub.flush = { [weak self] done in
            guard let web = self?.web else { done(); return }
            web.callAsyncJavaScript("if (window.paperFlush) { await window.paperFlush(); } return true;",
                                    arguments: [:], in: nil, in: .page) { _ in done() }
        }
        hub.changed = { [weak self] ids in
            self?.js("if (window.paperExternal) window.paperExternal(ids)", ["ids": ids])
        }
        hub.toast = { [weak self] msg, seconds in self?.toast(msg, seconds) }
        hub.statusChanged = { [weak self] in
            guard let self = self else { return }
            syncDebug?("status \(self.hub.status())")
            self.js("if (window.paperSync) window.paperSync(s)", ["s": self.hub.status()])
        }
        hub.start()
        // testing only: PAPER_HOME=… PAPER_PAIR=1 starts pairing at launch and prints the code
        if paperHome != nil, ProcessInfo.processInfo.environment["PAPER_PAIR"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                self.pairDevice(nil)
                FileHandle.standardError.write("pairing code \(self.lastCode)\n".data(using: .utf8)!)
            }
        }
    }

    var lastCode = ""

    @objc func pairDevice(_ sender: Any?) {
        let code = hub.startPairing()
        lastCode = code
        let spaced = code.prefix(3) + " " + code.suffix(3)
        toast("pairing code  \(spaced)\nopen Paper on your iPhone and enter it", 120)
    }

    // MARK: Publish (app/Publish.swift)

    /// File → Publish to Site: save, then publish the open document.
    @objc func publishCurrent(_ sender: Any?) {
        web.callAsyncJavaScript("if (window.paperFlush) { await window.paperFlush(); } return window.paperCurrent ? (window.paperCurrent() || '') : '';",
                                arguments: [:], in: nil, in: .page) { result in
            guard case let .success(value) = result, let id = value as? String, !id.isEmpty else {
                self.toast("open a document to publish it", 2); return
            }
            self.publish(id)
        }
    }

    func publish(_ id: String) {
        guard let text = store.read(id), let name = Publish.name(in: text) else {
            toast("to publish this document, add a line like\n<!-- publish: essay_name -->", 4); return
        }
        guard let site = siteFolder() ?? chooseSiteFolder() else { return }
        do {
            let r = try Publish.run(text: text, name: name, docsDir: store.dir, site: site)
            var msg = "published  essays/\(name).md.js"
            if !r.copied.isEmpty { msg += "\n\(r.copied.count) new picture" + (r.copied.count == 1 ? "" : "s") }
            if !r.missing.isEmpty { msg += "\nmissing: " + r.missing.joined(separator: ", ") }
            if !r.hasPage { msg += "\nno essays/\(name).html page yet" }
            if let n = r.next { msg += "\nkeep reading  \(n.title)" }
            for p in r.problems { msg += "\n" + p }
            toast(msg, r.missing.isEmpty && r.hasPage && r.problems.isEmpty ? 2.5 : 5)
        } catch {
            toast("couldn't publish: \(error.localizedDescription)", 4)
        }
    }

    /// The website folder (pref `site`), if it's still there.
    func siteFolder() -> URL? {
        guard let path = prefs.string(forKey: "pref.site") else { return nil }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
            ? URL(fileURLWithPath: path, isDirectory: true) : nil
    }

    /// File → Choose Website Folder…; also asked on the first publish.
    @discardableResult
    func chooseSiteFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose your website folder, the one with essays/ in it"
        panel.prompt = "Choose"
        if let current = siteFolder() { panel.directoryURL = current }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.appendingPathComponent("essays").path, isDirectory: &isDir), isDir.boolValue else {
            toast("\(url.lastPathComponent) has no essays folder", 3); return nil
        }
        prefs.set(url.path, forKey: "pref.site")
        toast("website folder  \(url.lastPathComponent)", 2)
        return url
    }

    @objc func chooseSiteMenu(_ sender: Any?) { chooseSiteFolder() }

    /// Quit (saving as usual) and open the app again from the same place on
    /// disk, so a freshly installed build takes over. A small shell waits for
    /// this process to exit before reopening.
    @objc func restartApp(_ sender: Any?) {
        let pid = ProcessInfo.processInfo.processIdentifier
        var open = "/usr/bin/open"
        if paperHome != nil { open += " --env PAPER_HOME=\"$1\"" }   // testing: keep using the test data
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.1; done; \(open) \"$0\"",
                       Bundle.main.bundlePath, paperHome?.path ?? ""]
        do { try p.run() } catch { toast("couldn't restart", 2); return }
        NSApp.terminate(nil)
    }

    /// View → Times New Roman: switch the editor between monospace and serif.
    @objc func toggleSerif(_ sender: NSMenuItem) {
        let serif = prefs.string(forKey: "pref.font") != "serif"
        prefs.set(serif ? "serif" : "mono", forKey: "pref.font")
        sender.state = serif ? .on : .off
        js("if (window.paperSetFont) window.paperSetFont(f)", ["f": serif ? "serif" : "mono"])
    }

    /// Edit → Spelling: which English the spell checker uses. Canadian unless
    /// US is chosen. (⌘; in the page turns checking on and off.)
    var spellingMenu: NSMenu?

    @objc func setSpelling(_ sender: NSMenuItem) {
        prefs.set(sender.representedObject as? String, forKey: "pref.spelling")
        applySpelling()
        js("if (window.paperRecheck) window.paperRecheck()", [:])
    }

    func applySpelling() {
        let us = prefs.string(forKey: "pref.spelling") == "en_US"
        let checker = NSSpellChecker.shared
        checker.automaticallyIdentifiesLanguages = false
        _ = checker.setLanguage(us ? "en" : "en_CA")   // "en" is US English
        for item in spellingMenu?.items ?? [] { item.state = (item.representedObject as? String == (us ? "en_US" : "en_CA")) ? .on : .off }
    }

    /// View → Appearance: follow the system, or stay light or dark. The page
    /// and window colours follow NSApp.appearance on their own.
    var appearanceMenu: NSMenu?

    @objc func setAppearance(_ sender: NSMenuItem) {
        prefs.set(sender.representedObject as? String, forKey: "pref.appearance")
        applyAppearance()
    }

    func applyAppearance() {
        let value = prefs.string(forKey: "pref.appearance") ?? "system"
        NSApp.appearance = value == "light" ? NSAppearance(named: .aqua)
            : value == "dark" ? NSAppearance(named: .darkAqua) : nil
        appearanceMenu?.items.forEach { $0.state = ($0.representedObject as? String) == value ? .on : .off }
    }

    // Save before quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if flushed || web == nil { return .terminateNow }
        web.callAsyncJavaScript("if (window.paperFlush) { await window.paperFlush(); } return true;",
                                arguments: [:], in: nil, in: .page) { _ in
            self.flushed = true
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        window.makeFirstResponder(webView)
    }

    // Links in rendered markdown open in the default browser.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.navigationType == .linkActivated, let url = action.request.url {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    // MARK: Bridge (JS -> native)

    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let body = message.body as? [String: Any], let op = body["op"] as? String else {
            replyHandler(nil, "bad message"); return
        }
        let id = body["id"] as? String ?? ""
        switch op {
        case "list":
            replyHandler(store.list(), nil)
        case "read":
            replyHandler(store.read(id), nil)
        case "write":
            guard let text = body["text"] as? String else { replyHandler(nil, "bad message"); return }
            do {
                try store.write(id, text)
                hub?.localChanged()
                replyHandler(true, nil)
            } catch {
                replyHandler(nil, error.localizedDescription)
            }
        case "trash":
            let ok = store.trash(id)
            if ok { hub?.localChanged() }
            replyHandler(ok, nil)
        case "addImage":
            guard let b = body["data"] as? String, let data = Data(base64Encoded: b) else { replyHandler(nil, "bad message"); return }
            if data.count > DocStore.maxImage { replyHandler(nil, "too big"); return }
            do {
                let path = try store.addImage(data, name: body["name"] as? String, ext: body["ext"] as? String ?? "")
                hub?.localChanged()
                replyHandler(path, nil)
            } catch {
                replyHandler(nil, error.localizedDescription)
            }
        case "syncStatus":
            replyHandler(hub?.status(), nil)
        case "publish":   // ⇧⌘P in the page, which has saved first
            publish(id)
            replyHandler(true, nil)
        case "getPref":
            replyHandler(prefs.string(forKey: "pref." + (body["key"] as? String ?? "")), nil)
        case "setPref":
            prefs.set(body["value"] as? String, forKey: "pref." + (body["key"] as? String ?? ""))
            replyHandler(true, nil)
        default:
            replyHandler(nil, "unknown op")
        }
    }

    // MARK: Menu

    @objc func showFolder(_ sender: Any?) {
        NSWorkspace.shared.open(store.dir)
    }

    func buildMenu() {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Paper", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Paper", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(.separator())
        let restart = appMenu.addItem(withTitle: "Restart Paper", action: #selector(restartApp(_:)), keyEquivalent: "")
        restart.target = self
        appMenu.addItem(withTitle: "Quit Paper", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: "Paper", action: nil, keyEquivalent: "").submenu = appMenu

        // ⌘N / ⌘O / ⌘S / ⌘E / ⌘. are handled by the page, so they are not menu shortcuts here.
        let fileMenu = NSMenu(title: "File")
        let show = fileMenu.addItem(withTitle: "Show Documents Folder", action: #selector(showFolder(_:)), keyEquivalent: "")
        show.target = self
        let pair = fileMenu.addItem(withTitle: "Pair iPhone…", action: #selector(pairDevice(_:)), keyEquivalent: "")
        pair.target = self
        fileMenu.addItem(.separator())
        // ⇧⌘P is handled by the page (see the note on ⌘N above).
        let publish = fileMenu.addItem(withTitle: "Publish to Site", action: #selector(publishCurrent(_:)), keyEquivalent: "")
        publish.target = self
        let site = fileMenu.addItem(withTitle: "Choose Website Folder…", action: #selector(chooseSiteMenu(_:)), keyEquivalent: "")
        site.target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(withTitle: "File", action: nil, keyEquivalent: "").submenu = fileMenu

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        let spelling = NSMenu(title: "Spelling")
        for (title, value) in [("Canadian English", "en_CA"), ("US English", "en_US")] {
            let item = spelling.addItem(withTitle: title, action: #selector(setSpelling(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
        }
        edit.addItem(withTitle: "Spelling", action: nil, keyEquivalent: "").submenu = spelling
        spellingMenu = spelling
        applySpelling()
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit

        let viewMenu = NSMenu(title: "View")
        let serif = viewMenu.addItem(withTitle: "Times New Roman", action: #selector(toggleSerif(_:)), keyEquivalent: "")
        serif.target = self
        serif.state = prefs.string(forKey: "pref.font") == "serif" ? .on : .off
        let looks = NSMenu(title: "Appearance")
        for (title, value) in [("System", "system"), ("Light", "light"), ("Dark", "dark")] {
            let item = looks.addItem(withTitle: title, action: #selector(setAppearance(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
        }
        viewMenu.addItem(withTitle: "Appearance", action: nil, keyEquivalent: "").submenu = looks
        appearanceMenu = looks
        applyAppearance()
        viewMenu.addItem(.separator())
        let fs = viewMenu.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fs.keyEquivalentModifierMask = [.command, .control]
        main.addItem(withTitle: "View", action: nil, keyEquivalent: "").submenu = viewMenu

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        main.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = windowMenu
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = main
    }
}

// MARK: - Entry point

// Top-level code runs on the main thread.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
}

/// Serves images to the page: paper-img://f/<percent-encoded path>, where the
/// path is relative to the documents folder (or, on the Mac, absolute).
final class ImageScheme: NSObject, WKURLSchemeHandler {
    static let scheme = "paper-img"

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let url = task.request.url!
        let prefix = Self.scheme + "://f/"
        let s = url.absoluteString
        guard s.hasPrefix(prefix), let (data, mime) = store.imageFile(String(s.dropFirst(prefix.count))) else {
            task.didFailWithError(URLError(.fileDoesNotExist)); return
        }
        task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}
