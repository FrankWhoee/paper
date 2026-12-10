// Paper for iPhone and iPad: the same editor (web/index.html) in a WKWebView.
// Documents are .md files in the app's Documents folder (visible in Files),
// and sync directly with Paper on the Mac (see shared/Sync.swift).

import UIKit
import WebKit

let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
let supportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
let store = DocStore(dir: docsDir, trashDir: supportDir.appendingPathComponent("Trash"))

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        true
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    let editor = EditorController()

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let w = UIWindow(windowScene: scene)
        w.rootViewController = editor
        w.makeKeyAndVisible()
        window = w
    }

    func sceneDidBecomeActive(_ scene: UIScene) { editor.activate() }
    func sceneDidEnterBackground(_ scene: UIScene) { editor.background() }
}

final class EditorController: UIViewController, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
    var web: WKWebView!
    var loaded = false
    var bgTask: UIBackgroundTaskIdentifier = .invalid
    lazy var peer: SyncPeer = {
        #if DEBUG
        syncDebug = { NSLog("paper-sync %@", $0) }
        #endif
        let model = UIDevice.current.model   // "iPhone" or "iPad"
        let p = SyncPeer(store: store, stateURL: supportDir.appendingPathComponent("sync.json"),
                         name: UIDevice.current.name, label: model)
        p.manualHost = { UserDefaults.standard.string(forKey: "syncHost") }
        p.flush = { [weak self] done in
            guard let web = self?.web, self?.loaded == true else { done(); return }
            web.callAsyncJavaScript("if (window.paperFlush) { await window.paperFlush(); } return true;",
                                    arguments: [:], in: nil, in: .page) { _ in done() }
        }
        p.changed = { [weak self] ids in
            self?.js("if (window.paperExternal) window.paperExternal(ids)", ["ids": ids])
        }
        p.toast = { [weak self] msg, seconds in
            self?.js("if (window.paperToast) window.paperToast(msg, ms)", ["msg": msg, "ms": seconds * 1000])
        }
        p.statusChanged = { [weak self, weak p] in
            guard let p = p else { return }
            self?.js("if (window.paperSync) window.paperSync(s)", ["s": p.status()])
        }
        p.askCode = { [weak self] mac, reply in
            guard let web = self?.web else { reply(nil); return }
            web.callAsyncJavaScript("return window.paperAskCode ? await window.paperAskCode(name) : null",
                                    arguments: ["name": mac], in: nil, in: .page) { result in
                if case let .success(value) = result { reply(value as? String) } else { reply(nil) }
            }
        }
        return p
    }()

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        let bg = UIColor { t in
            t.userInterfaceStyle == .dark
                ? UIColor(red: 0.086, green: 0.086, blue: 0.078, alpha: 1)
                : UIColor(red: 0.984, green: 0.980, blue: 0.969, alpha: 1)
        }
        view.backgroundColor = bg

        let config = WKWebViewConfiguration()
        config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "paper")
        config.setURLSchemeHandler(ImageScheme(), forURLScheme: ImageScheme.scheme)
        web = WKWebView(frame: view.bounds, configuration: config)
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        web.isOpaque = false
        web.backgroundColor = bg
        web.scrollView.backgroundColor = bg
        web.scrollView.contentInsetAdjustmentBehavior = .never   // the page pads itself with env(safe-area-inset-*)
        web.scrollView.showsVerticalScrollIndicator = false
        web.scrollView.showsHorizontalScrollIndicator = false
        web.navigationDelegate = self
        #if DEBUG
        if #available(iOS 16.4, *) { web.isInspectable = true }
        #endif
        view.addSubview(web)
        hideKeyboardBar(web)

        if let html = Bundle.main.url(forResource: "index", withExtension: "html") {
            web.loadFileURL(html, allowingReadAccessTo: html.deletingLastPathComponent())
        }
    }

    /// WKWebView puts a bar with ∧ ∨ ✓ above the keyboard for text fields.
    /// Paper shows nothing but the text, so its content view gets a subclass
    /// whose inputAccessoryView is nil.
    func hideKeyboardBar(_ web: WKWebView) {
        guard let content = web.scrollView.subviews.first(where: { String(describing: type(of: $0)).hasPrefix("WKContent") }),
              let base = object_getClass(content) else { return }
        let name = "\(NSStringFromClass(base))_PaperNoBar"
        var cls: AnyClass? = NSClassFromString(name)
        if cls == nil, let c = objc_allocateClassPair(base, name, 0) {
            let none: @convention(block) (AnyObject) -> AnyObject? = { _ in nil }
            class_addMethod(c, #selector(getter: UIResponder.inputAccessoryView), imp_implementationWithBlock(none), "@@:")
            objc_registerClassPair(c)
            cls = c
        }
        if let cls = cls { object_setClass(content, cls) }
    }

    func js(_ call: String, _ args: [String: Any]) {
        guard loaded else { return }
        web.callAsyncJavaScript(call, arguments: args, in: nil, in: .page, completionHandler: nil)
    }

    // MARK: Lifecycle

    var active = false

    func activate() {
        active = true
        // Light, dark or the system's, from Settings → Paper; the page follows the window.
        let look = UserDefaults.standard.string(forKey: "pref.appearance")
        view.window?.overrideUserInterfaceStyle = look == "light" ? .light : look == "dark" ? .dark : .unspecified
        guard loaded else { return }   // didFinish calls this again
        endBackground()
        peer.onIdle = nil
        if UserDefaults.standard.bool(forKey: "syncForget") {
            UserDefaults.standard.set(false, forKey: "syncForget")
            peer.forget()
        }
        peer.start()
        // The font is chosen in Settings → Paper, which can change while Paper is in the background.
        js("if (window.paperSetFont) window.paperSetFont(f)", ["f": UserDefaults.standard.string(forKey: "pref.font") ?? "mono"])
        js("if (window.paperSetSpell) window.paperSetSpell(v)", ["v": UserDefaults.standard.string(forKey: "pref.spell") ?? "1"])
    }

    /// Going to the background: push the last edits, then let go of the network.
    func background() {
        active = false
        guard loaded else { return }
        bgTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            self?.peer.stop()
            self?.endBackground()
        }
        let finish = { [weak self] in
            guard let self = self, self.bgTask != .invalid else { return }
            self.peer.onIdle = nil
            self.peer.stop()
            self.endBackground()
        }
        peer.onIdle = finish
        if peer.isConnected { peer.requestSync() } else { finish() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { finish() }
    }

    func endBackground() {
        if bgTask != .invalid { UIApplication.shared.endBackgroundTask(bgTask) }
        bgTask = .invalid
    }

    // MARK: Web view

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        if active { activate() }
    }

    // Links in rendered markdown open in Safari.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        if action.navigationType == .linkActivated, let url = action.request.url {
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    // MARK: Bridge (JS -> native), the same ops as the Mac app

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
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
                peer.localChanged()
                replyHandler(true, nil)
            } catch {
                replyHandler(nil, error.localizedDescription)
            }
        case "trash":
            let ok = store.trash(id)
            if ok { peer.localChanged() }
            replyHandler(ok, nil)
        case "addImage":
            guard let b = body["data"] as? String, let data = Data(base64Encoded: b) else { replyHandler(nil, "bad message"); return }
            if data.count > DocStore.maxImage { replyHandler(nil, "too big"); return }
            do {
                let path = try store.addImage(data, name: body["name"] as? String, ext: body["ext"] as? String ?? "")
                peer.localChanged()
                replyHandler(path, nil)
            } catch {
                replyHandler(nil, error.localizedDescription)
            }
        case "syncStatus":
            replyHandler(peer.status(), nil)
        case "getPref":
            replyHandler(UserDefaults.standard.string(forKey: "pref." + (body["key"] as? String ?? "")), nil)
        case "setPref":
            UserDefaults.standard.set(body["value"] as? String, forKey: "pref." + (body["key"] as? String ?? ""))
            replyHandler(true, nil)
        default:
            replyHandler(nil, "unknown op")
        }
    }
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
