// Paper sync, shared by the Mac and iOS apps.
//
// The Mac is the hub and the source of truth. Phones connect to it directly,
// with no server in between: found nearby with Bonjour (including Apple's
// peer-to-peer Wi-Fi, so no shared network is needed), or reached at a fixed
// address such as the Mac's ZeroTier IP.
//
// Connections are TLS with a pre-shared key and an ephemeral ECDH exchange
// (TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256). Pairing uses a key derived
// from a 6-digit code shown on the Mac; the paired phone then receives the
// long-term random key over that connection.
//
// Sync is decided on the phone. It remembers each document's hash at the last
// sync (its "base"). Whichever side changed since then wins; if both did, the
// Mac's version keeps the document and the phone's becomes a new document, so
// nothing is lost. The Mac only applies a write if the document still has the
// base hash the phone saw (compare-and-swap).

import Foundation
import Network
import CryptoKit

// MARK: - Documents

func docTitle(of text: String) -> String {
    for raw in text.split(separator: "\n", maxSplits: 200, omittingEmptySubsequences: true) {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("<!--") && s.hasSuffix("-->") { continue }   // hidden lines (e.g. the publish marker) aren't titles
        while let c = s.first, "#>-*+".contains(c) { s.removeFirst() }
        s = s.replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespaces)
        if !s.isEmpty { return String(s.prefix(80)) }
    }
    return "untitled"
}

func contentHash(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
}

/// Plain .md files in one folder; the id is the filename stem.
final class DocStore {
    let dir: URL
    /// Where deleted documents go. nil means the system Trash (macOS).
    let trashDir: URL?
    private var hashCache: [String: (Date, Int, String)] = [:]

    init(dir: URL, trashDir: URL?) {
        self.dir = dir
        self.trashDir = trashDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let t = trashDir { try? FileManager.default.createDirectory(at: t, withIntermediateDirectories: true) }
    }

    func url(for id: String) -> URL? {
        guard !id.isEmpty, id.count < 240, !id.contains("/"), !id.contains(":"), !id.hasPrefix(".") else { return nil }
        return dir.appendingPathComponent(id).appendingPathExtension("md")
    }

    func ids() -> [String] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                                                                 options: [.skipsHiddenFiles])) ?? []
        return urls.filter { $0.pathExtension.lowercased() == "md" }.map { $0.deletingPathExtension().lastPathComponent }
    }

    func list() -> [[String: Any]] {
        ids().compactMap { id in
            guard let url = url(for: id) else { return nil }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            return ["id": id, "title": docTitle(of: read(id) ?? ""), "modified": modified.timeIntervalSince1970 * 1000]
        }
    }

    func read(_ id: String) -> String? {
        guard let url = url(for: id) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    func write(_ id: String, _ text: String) throws {
        guard let url = url(for: id) else { throw CocoaError(.fileWriteInvalidFileName) }
        try text.write(to: url, atomically: true, encoding: .utf8)
        hashCache[id] = nil
    }

    @discardableResult
    func trash(_ id: String) -> Bool {
        guard let url = url(for: id), FileManager.default.fileExists(atPath: url.path) else { return false }
        hashCache[id] = nil
        if let t = trashDir {
            let dest = t.appendingPathComponent("\(id)-\(Int(Date().timeIntervalSince1970)).md")
            return (try? FileManager.default.moveItem(at: url, to: dest)) != nil
        }
        #if os(macOS)
        return (try? FileManager.default.trashItem(at: url, resultingItemURL: nil)) != nil
        #else
        return (try? FileManager.default.removeItem(at: url)) != nil
        #endif
    }

    /// Content hash, cached by modification date and size.
    func hash(_ id: String) -> String? {
        guard let url = url(for: id),
              let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let date = v.contentModificationDate, let size = v.fileSize else { return nil }
        if let c = hashCache[id], c.0 == date, c.1 == size { return c.2 }
        guard let text = read(id) else { return nil }
        let h = contentHash(text)
        hashCache[id] = (date, size, h)
        return h
    }

    func hashes() -> [String: String] {
        var out: [String: String] = [:]
        for id in ids() { if let h = hash(id) { out[id] = h } }
        return out
    }
}

// MARK: - Images

/// Images live in `images/` beside the documents. A name is set once, made
/// unique when the image is added, and the file never changes afterwards, so
/// syncing images is only ever "copy what the other side lacks".
extension DocStore {
    static let imageTypes = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
                             "webp": "image/webp", "heic": "image/heic", "tif": "image/tiff", "tiff": "image/tiff",
                             "bmp": "image/bmp"]
    static let maxImage = 32 << 20

    var imagesDir: URL { dir.appendingPathComponent("images", isDirectory: true) }

    func imageURL(_ name: String) -> URL? {
        let ext = (name as NSString).pathExtension.lowercased()
        guard Self.imageTypes[ext] != nil, name.count < 200, !name.hasPrefix("."),
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }) else { return nil }
        return imagesDir.appendingPathComponent(name)
    }

    func imageNames() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: imagesDir.path)) ?? []
        return names.filter { imageURL($0) != nil }.sorted()
    }

    func readImage(_ name: String) -> Data? { imageURL(name).flatMap { try? Data(contentsOf: $0) } }

    func writeImage(_ name: String, _ data: Data) throws {
        guard let url = imageURL(name), data.count <= Self.maxImage else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// Saves a new image and returns its path for Markdown (`images/…`).
    /// The name keeps a cleaned-up form of the original one plus a random tag,
    /// so images added on two devices never collide.
    func addImage(_ data: Data, name original: String?, ext: String) throws -> String {
        var ext = ext.lowercased()
        if ext == "jpeg" { ext = "jpg" }
        guard Self.imageTypes[ext] != nil else { throw CocoaError(.fileWriteInvalidFileName) }
        let stem = ((original ?? "") as NSString).deletingPathExtension
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
            .map { $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0).lowercased() : "-" }.joined()
            .split(separator: "-").joined(separator: "-")
        var name: String
        repeat {
            let tag = String(format: "%06x", UInt32.random(in: 0..<0x1000000))
            name = (stem.isEmpty || stem.count > 60 ? "image" : stem) + "-" + tag + "." + ext
        } while imageURL(name).map { FileManager.default.fileExists(atPath: $0.path) } == true
        try writeImage(name, data)
        return "images/" + name
    }

    /// Bytes and MIME type for a path the page asked for: relative to the
    /// documents folder (normally `images/…`), or on the Mac an absolute path.
    func imageFile(_ path: String) -> (Data, String)? {
        let path = path.removingPercentEncoding ?? path
        var url: URL
        if path.hasPrefix("/") || path.hasPrefix("~") {
            #if os(macOS)
            url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            #else
            return nil
            #endif
        } else {
            url = dir.appendingPathComponent(path)
            guard url.standardizedFileURL.path.hasPrefix(dir.standardizedFileURL.path + "/") else { return nil }
        }
        url = url.standardizedFileURL
        guard let mime = Self.imageTypes[url.pathExtension.lowercased()] ?? (url.pathExtension.lowercased() == "svg" ? "image/svg+xml" : nil),
              let data = try? Data(contentsOf: url) else { return nil }
        return (data, mime)
    }
}

// MARK: - Network

enum SyncNet {
    static let service = "_paper._tcp"
    static let pairService = "_paper-pair._tcp"
    static let port: UInt16 = 47913
    static let pairPort: UInt16 = 47914

    static func params(key: Data) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        let psk = key.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("paper".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(sec, psk as __DispatchData, identity as __DispatchData)
        // TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256: the ECDH exchange means a
        // recorded pairing session can't be brute-forced offline.
        sec_protocol_options_append_tls_ciphersuite(sec, tls_ciphersuite_t(rawValue: 0xCCAC)!)
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(sec, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 15
        tcp.connectionTimeout = 8
        let p = NWParameters(tls: tls, tcp: tcp)
        p.includePeerToPeer = true
        return p
    }

    static func pairKey(_ code: String) -> Data {
        Data(SHA256.hash(data: Data("paper-pair:\(code)".utf8)))
    }

    /// This machine's IPv4 addresses (LAN, ZeroTier, …), for phones to try
    /// when Bonjour can't see the Mac.
    static func addresses() -> [String] {
        var out: [String] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return out }
        defer { freeifaddrs(ifap) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let i = p.pointee
            guard let sa = i.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  i.ifa_flags & UInt32(IFF_UP) != 0, i.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let s = String(cString: host)
                if !s.hasPrefix("169.254."), !out.contains(s) { out.append(s) }
            }
        }
        return out
    }
}

/// Set to print connection events while debugging.
var syncDebug: ((String) -> Void)?

/// Length-prefixed JSON messages over an NWConnection. Callbacks run on main.
final class Wire {
    let conn: NWConnection
    var onReady: (() -> Void)?
    var onMessage: (([String: Any]) -> Void)?
    var onClose: (() -> Void)?
    private(set) var isReady = false
    private(set) var closed = false
    private(set) var error: NWError?
    var name = ""

    init(_ conn: NWConnection) { self.conn = conn }

    func start() {
        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            syncDebug?("\(self.conn.endpoint) \(state)")
            switch state {
            case .ready:
                self.isReady = true
                self.onReady?()
                self.readHeader()
            case .failed(let e), .waiting(let e):
                self.error = e
                self.close()
            case .cancelled:
                self.close()
            default: break
            }
        }
        conn.start(queue: .main)
    }

    func send(_ msg: [String: Any]) {
        guard !closed, let body = try? JSONSerialization.data(withJSONObject: msg) else { return }
        var n = UInt32(body.count).bigEndian
        var data = Data(bytes: &n, count: 4)
        data.append(body)
        conn.send(content: data, completion: .contentProcessed { [weak self] error in
            if error != nil { DispatchQueue.main.async { self?.close() } }
        })
    }

    private func readHeader() {
        conn.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, done, error in
            guard let self = self else { return }
            guard error == nil, let data = data, data.count == 4 else { self.close(); return }
            let n = Int(data.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            if n > 64 << 20 { self.close(); return }
            if done && n > 0 { self.close(); return }
            self.readBody(n)
        }
    }

    private func readBody(_ n: Int) {
        conn.receive(minimumIncompleteLength: n, maximumLength: n) { [weak self] data, _, _, error in
            guard let self = self else { return }
            guard error == nil, let data = data, data.count == n,
                  let msg = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { self.close(); return }
            self.onMessage?(msg)
            if !self.closed { self.readHeader() }
        }
    }

    func close() {
        if closed { return }
        closed = true
        conn.cancel()
        onClose?()
    }
}

private func loadJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(type, from: data)
}

private func saveJSON<T: Encodable>(_ value: T, to url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let data = try? JSONEncoder().encode(value) else { return }
    try? data.write(to: url, options: [.atomic])
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}

private func randomKey() -> String {
    SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString()
}

// MARK: - Hub (Mac)

final class SyncHub {
    struct State: Codable {
        var id: String
        var key: String
        /// When each device (by name) last talked to this Mac, ms since 1970.
        var seen: [String: Double]? = nil
    }

    let store: DocStore
    let stateURL: URL
    let name: String
    /// Save the editor before a phone's write is checked against the file.
    var flush: (@escaping () -> Void) -> Void = { $0() }
    /// Documents changed by a phone, so the editor can reload them.
    var changed: ([String]) -> Void = { _ in }
    /// A transient message and how many seconds to show it.
    var toast: (String, Double) -> Void = { _, _ in }
    /// Something in status() changed.
    var statusChanged: () -> Void = {}

    private var state: State
    private var listener: NWListener?
    private var clients: [Wire] = []
    private(set) var port: UInt16 = SyncNet.port
    private var pokeWork: DispatchWorkItem?
    private var pairListener: NWListener?
    private var pairEnd: DispatchWorkItem?
    private var pairFailures = 0
    private var pairWires: [Wire] = []

    init(store: DocStore, stateURL: URL, name: String) {
        self.store = store
        self.stateURL = stateURL
        self.name = name
        if let s = loadJSON(State.self, from: stateURL) {
            state = s
        } else {
            state = State(id: UUID().uuidString, key: randomKey())
            saveJSON(state, to: stateURL)
        }
    }

    private var key: Data { Data(base64Encoded: state.key) ?? Data() }

    func start(fixedPort: Bool = true) {
        let p = SyncNet.params(key: key)
        guard let l = fixedPort ? try? NWListener(using: p, on: NWEndpoint.Port(rawValue: SyncNet.port)!)
                                : try? NWListener(using: p) else { return }
        l.service = NWListener.Service(name: nil, type: SyncNet.service, domain: nil,
                                       txtRecord: NWTXTRecord(["id": state.id]))
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.stateUpdateHandler = { [weak self, weak l] s in
            guard let self = self, let l = l else { return }
            switch s {
            case .ready:
                self.port = l.port?.rawValue ?? SyncNet.port
            case .failed:
                // the fixed port is taken (another copy of Paper?): use any port
                l.cancel()
                if fixedPort, self.listener === l { self.start(fixedPort: false) }
            default: break
            }
        }
        listener = l
        l.start(queue: .main)
    }

    func stop() {
        listener?.cancel(); listener = nil
        clients.forEach { $0.close() }
        stopPairing()
    }

    /// The Mac's own editor saved or deleted something: tell connected phones.
    func localChanged() {
        pokeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.clients.forEach { $0.send(["op": "poke"]) } }
        pokeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    var connectedCount: Int { clients.count }

    /// For the documents list: each device that has synced, newest first,
    /// whether it's connected now and when it last talked to this Mac.
    func status() -> [String: Any] {
        let live = Set(clients.map(\.name).filter { !$0.isEmpty })
        let devices = (state.seen ?? [:]).sorted { $0.value > $1.value }.prefix(3).map {
            ["name": $0.key, "connected": live.contains($0.key), "last": $0.value] as [String: Any]
        }
        return ["role": "mac", "devices": Array(devices)]
    }

    private func saw(_ name: String, save: Bool) {
        guard !name.isEmpty else { return }
        var seen = state.seen ?? [:]
        seen[name] = Date().timeIntervalSince1970 * 1000
        state.seen = seen
        if save { saveJSON(state, to: stateURL) }
    }

    private func accept(_ c: NWConnection) {
        let w = Wire(c)
        w.onMessage = { [weak self, weak w] m in if let self = self, let w = w { self.handle(m, from: w) } }
        w.onClose = { [weak self, weak w] in
            guard let self = self else { return }
            self.clients.removeAll { $0 === w }
            if let w = w, !w.name.isEmpty { self.saw(w.name, save: true); self.statusChanged() }
        }
        clients.append(w)
        w.start()
    }

    private func manifest() -> [String: Any] {
        ["op": "manifest", "docs": store.hashes(), "images": store.imageNames(), "addrs": SyncNet.addresses(), "port": Int(port), "name": name]
    }

    private func handle(_ m: [String: Any], from w: Wire) {
        let rid = m["rid"] ?? NSNull()
        let reply: ([String: Any]) -> Void = { r in var r = r; r["rid"] = rid; w.send(r) }
        let id = m["id"] as? String ?? ""
        let base = m["base"] as? String
        let op = m["op"] as? String
        if op == "hello", let n = m["name"] as? String { w.name = n }
        saw(w.name, save: op == "hello")
        if op == "hello" { statusChanged() }
        switch op {
        case "hello", "manifest":
            flush { reply(self.manifest()) }
        case "get":
            reply(["op": "doc", "text": store.read(id) ?? NSNull()])
        case "put":
            guard let text = m["text"] as? String, store.url(for: id) != nil else { reply(["op": "error"]); return }
            flush {
                let cur = self.store.hash(id)
                guard cur == base || cur == contentHash(text) else { reply(["op": "conflict"]); return }
                do { try self.store.write(id, text) } catch { reply(["op": "error"]); return }
                reply(["op": "ok"])
                self.changed([id])
                self.poke(except: w)
            }
        case "getimg":
            reply(["op": "img", "data": store.readImage(id)?.base64EncodedString() ?? NSNull()])
        case "putimg":
            guard let b = m["data"] as? String, let data = Data(base64Encoded: b),
                  (try? store.writeImage(id, data)) != nil else { reply(["op": "error"]); return }
            reply(["op": "ok"])
            changed(["images/" + id])
        case "del":
            flush {
                let cur = self.store.hash(id)
                if cur == nil { reply(["op": "ok"]); return }
                guard cur == base else { reply(["op": "conflict"]); return }
                self.store.trash(id)
                reply(["op": "ok"])
                self.changed([id])
                self.poke(except: w)
            }
        default:
            reply(["op": "error"])
        }
    }

    private func poke(except w: Wire) {
        for c in clients where c !== w { c.send(["op": "poke"]) }
    }

    // MARK: Pairing

    var isPairing: Bool { pairListener != nil }

    /// Advertises a pairing service for two minutes and returns its code.
    @discardableResult
    func startPairing() -> String {
        stopPairing()
        let code = String(format: "%06d", Int.random(in: 0..<1_000_000))
        pairFailures = 0
        openPairing(code, fixedPort: true)
        let end = DispatchWorkItem { [weak self] in
            guard let self = self, self.isPairing else { return }
            self.stopPairing()
            self.toast("pairing ended", 1.6)
        }
        pairEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: end)
        return code
    }

    /// The fixed port lets a phone that knows the Mac's address (ZeroTier)
    /// pair without Bonjour; it's in the TXT record for Bonjour users too.
    private func openPairing(_ code: String, fixedPort: Bool) {
        let params = SyncNet.params(key: SyncNet.pairKey(code))
        guard let l = fixedPort ? try? NWListener(using: params, on: NWEndpoint.Port(rawValue: SyncNet.pairPort)!)
                                : try? NWListener(using: params) else { return }
        var txt = ["id": state.id]
        if fixedPort { txt["port"] = String(SyncNet.pairPort) }
        l.service = NWListener.Service(name: nil, type: SyncNet.pairService, domain: nil, txtRecord: NWTXTRecord(txt))
        l.stateUpdateHandler = { [weak self, weak l] s in
            syncDebug?("pairing listener \(s)")
            guard case .failed = s, let self = self, let l = l, self.pairListener === l else { return }
            l.cancel()
            if fixedPort { self.openPairing(code, fixedPort: false) }   // port taken: any port
        }
        l.newConnectionHandler = { [weak self] c in self?.acceptPairing(c) }
        pairListener = l
        l.start(queue: .main)
    }

    func stopPairing() {
        if pairListener != nil { syncDebug?("stop pairing") }
        pairEnd?.cancel(); pairEnd = nil
        pairListener?.cancel(); pairListener = nil
    }

    var pairPort: UInt16? { pairListener?.port?.rawValue }

    private func acceptPairing(_ c: NWConnection) {
        let w = Wire(c)
        var done = false
        w.onMessage = { [weak self, weak w] m in
            guard let self = self, let w = w, m["op"] as? String == "pair" else { return }
            done = true
            let who = (m["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "a device"
            w.send(["op": "paired", "key": self.state.key, "id": self.state.id, "name": self.name,
                    "addrs": SyncNet.addresses(), "port": Int(self.port)])
            self.stopPairing()
            self.saw(who, save: true)
            self.statusChanged()
            self.toast("paired with \(who)", 2.6)
        }
        pairWires.append(w)
        w.onClose = { [weak self, weak w] in
            self?.pairWires.removeAll { $0 === w }
            // A wrong code fails the TLS handshake (bad record MAC). A phone
            // checking whether pairing is open just connects and hangs up.
            guard let self = self, !done, w?.isReady != true, self.isPairing,
                  case let .tls(status)? = w?.error, ![errSSLClosedAbort, errSSLClosedGraceful, errSSLClosedNoNotify].contains(status) else { return }
            self.pairFailures += 1
            if self.pairFailures >= 5 { self.stopPairing(); self.toast("pairing stopped after too many wrong codes", 2.6) }
        }
        w.start()
    }
}

// MARK: - Peer (iPhone)

final class SyncPeer {
    struct State: Codable {
        var macId: String?
        var key: String?
        var macName: String?
        var addrs: [String] = []
        var port: UInt16 = SyncNet.port
        var bases: [String: String] = [:]
        /// When the last full sync finished, ms since 1970.
        var lastSync: Double? = nil
    }

    let store: DocStore
    let stateURL: URL
    let name: String
    /// Added to the first line of a conflicting copy: "(from iPhone)".
    let label: String
    /// An address to try first, e.g. the Mac's ZeroTier IP from Settings.
    var manualHost: () -> String? = { nil }
    /// Save the editor before comparing files.
    var flush: (@escaping () -> Void) -> Void = { $0() }
    var changed: ([String]) -> Void = { _ in }
    /// A transient message and how many seconds to show it.
    var toast: (String, Double) -> Void = { _, _ in }
    /// Ask for the pairing code shown on the Mac (macName); nil cancels.
    var askCode: (String, @escaping (String?) -> Void) -> Void = { _, f in f(nil) }
    /// Called when a sync round finishes (or the connection drops mid-way).
    var onIdle: (() -> Void)?
    /// Something in status() changed.
    var statusChanged: () -> Void = {}

    private(set) var state: State
    private var running = false
    private var browser: NWBrowser?
    private var pairBrowser: NWBrowser?
    private var candidates: [String: Wire] = [:]
    private(set) var wire: Wire?
    private var retry: DispatchWorkItem?
    private var pending: [Int: ([String: Any]?) -> Void] = [:]
    private var nextRid = 1
    private(set) var syncing = false
    private var again = false
    private var localWork: DispatchWorkItem?
    private var asking = false
    private var pairWires: [Wire] = []
    /// Connection rounds since the last connection; after the first one fails
    /// the Mac counts as unreachable rather than still being looked for.
    private var attempts = 0
    /// The Mac turned down this phone's key (it was paired with another Mac,
    /// or the Mac's sync state was reset): only pairing again will help.
    private var rejected = false
    private var needsPairing: Bool { !isPaired || rejected }

    init(store: DocStore, stateURL: URL, name: String, label: String) {
        self.store = store
        self.stateURL = stateURL
        self.name = name
        self.label = label
        state = loadJSON(State.self, from: stateURL) ?? State()
    }

    var isPaired: Bool { state.key != nil }
    var isConnected: Bool { wire != nil }

    /// For the documents list.
    func status() -> [String: Any] {
        var s: [String: Any] = ["role": "phone", "paired": isPaired, "mac": state.macName ?? "your Mac"]
        if let t = state.lastSync { s["last"] = t }
        s["state"] = !running ? "stopped" : wire == nil && rejected ? "rejected" : wire != nil ? (syncing ? "syncing" : "connected")
            : attempts <= 1 ? "connecting" : "offline"
        return s
    }

    func start() {
        if running { requestSync(); return }
        running = true
        attempts = 0
        browsePairing()
        if isPaired { connect() }
        statusChanged()
    }

    func stop() {
        running = false
        retry?.cancel(); retry = nil
        probeWork?.cancel(); probeWork = nil
        browser?.cancel(); browser = nil
        pairBrowser?.cancel(); pairBrowser = nil
        candidates.values.forEach { $0.close() }
        candidates = [:]
        pairWires.forEach { $0.close() }
        wire?.close()
        statusChanged()
    }

    func forget() {
        stop()
        state = State()
        saveJSON(state, to: stateURL)
        statusChanged()
    }

    /// The editor saved or deleted something here.
    func localChanged() {
        localWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.requestSync() }
        localWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
    }

    // MARK: Connecting

    private func bonjourParams() -> NWParameters {
        let p = NWParameters.tcp
        p.includePeerToPeer = true
        return p
    }

    private func connect() {
        guard running, isPaired, wire == nil else { return }
        attempts += 1
        if attempts == 2 { statusChanged() }
        if browser == nil {
            let b = NWBrowser(for: .bonjourWithTXTRecord(type: SyncNet.service, domain: nil), using: bonjourParams())
            b.browseResultsChangedHandler = { [weak self] results, _ in self?.tryResults(results) }
            b.stateUpdateHandler = { [weak self] s in
                if case .failed = s { self?.browser?.cancel(); self?.browser = nil }
            }
            browser = b
            b.start(queue: .main)
        } else {
            tryResults(browser!.browseResults)
        }
        for (host, port) in hostCandidates() {
            guard let nwPort = NWEndpoint.Port(rawValue: port) else { continue }
            tryEndpoint(.hostPort(host: NWEndpoint.Host(host), port: nwPort))
        }
        scheduleRetry()
    }

    private func scheduleRetry() {
        retry?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.connect() }
        retry = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: w)
    }

    private func txtID(_ r: NWBrowser.Result) -> String? {
        if case let .bonjour(txt) = r.metadata { return txt["id"] }
        return nil
    }

    private func tryResults(_ results: Set<NWBrowser.Result>) {
        for r in results where txtID(r) == state.macId { tryEndpoint(r.endpoint) }
    }

    private func tryEndpoint(_ ep: NWEndpoint) {
        guard running, wire == nil, let k = state.key, let key = Data(base64Encoded: k) else { return }
        let tag = "\(ep)"
        if candidates[tag] != nil { return }
        let w = Wire(NWConnection(to: ep, using: SyncNet.params(key: key)))
        candidates[tag] = w
        w.onReady = { [weak self, weak w] in
            guard let self = self, let w = w else { return }
            self.candidates[tag] = nil
            if self.wire != nil || !self.running { w.close(); return }
            self.wire = w
            self.attempts = 0
            self.rejected = false
            self.retry?.cancel()
            self.candidates.values.forEach { $0.close() }
            self.candidates = [:]
            self.requestSync(hello: true)
        }
        w.onMessage = { [weak self] m in self?.receive(m) }
        w.onClose = { [weak self, weak w] in
            guard let self = self else { return }
            // A wrong pre-shared key fails the handshake with a "bad MAC"
            // alert from the Mac (errSSLPeerBadRecordMac, -9820). Checked
            // before dropping the candidate, the wire's only strong reference.
            if w?.isReady != true, case let .tls(status)? = w?.error,
               [errSSLPeerBadRecordMac, errSSLBadRecordMac].contains(status), !self.rejected {
                self.rejected = true
                self.statusChanged()
                self.probePairing()
            }
            if self.candidates[tag] === w { self.candidates[tag] = nil }
            if let w = w, self.wire === w {
                self.wire = nil
                let p = self.pending; self.pending = [:]
                p.values.forEach { $0(nil) }
                if self.running { self.scheduleRetry() }
                self.statusChanged()
            }
        }
        w.start()
    }

    private func receive(_ m: [String: Any]) {
        if m["op"] as? String == "poke" { requestSync(); return }
        if let rid = m["rid"] as? Int, let f = pending.removeValue(forKey: rid) { f(m) }
    }

    private func request(_ m: [String: Any], _ f: @escaping ([String: Any]?) -> Void) {
        guard let w = wire else { f(nil); return }
        let rid = nextRid; nextRid += 1
        pending[rid] = f
        var m = m; m["rid"] = rid
        w.send(m)
    }

    // MARK: Pairing

    private var probeWork: DispatchWorkItem?

    /// Not paired yet but given the Mac's address (e.g. over ZeroTier, where
    /// Bonjour doesn't reach): check whether the Mac has pairing open there.
    private func probePairing() {
        probeWork?.cancel()
        guard running, needsPairing else { return }
        if !asking, pairWires.isEmpty, let port = NWEndpoint.Port(rawValue: SyncNet.pairPort) {
            for host in candidateHosts() {
                let ep = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: port)
                let c = NWConnection(to: ep, using: .tcp)
                c.stateUpdateHandler = { [weak self, weak c] s in
                    switch s {
                    case .ready:
                        c?.cancel()
                        guard let self = self, self.running, self.needsPairing, !self.asking, self.pairWires.isEmpty else { return }
                        self.ask(macName: "your Mac", endpoints: [ep])
                    case .failed, .waiting:
                        c?.cancel()
                    default: break
                    }
                }
                c.start(queue: .main)
            }
        }
        let w = DispatchWorkItem { [weak self] in self?.probePairing() }
        probeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: w)
    }

    private func ask(macName: String, endpoints: [NWEndpoint]) {
        asking = true
        askCode(macName) { [weak self] code in
            guard let self = self else { return }
            self.asking = false
            guard let code = code?.filter(\.isNumber), code.count == 6 else { return }
            self.pair(endpoints, code: code)
        }
    }

    private func browsePairing() {
        probePairing()
        guard pairBrowser == nil else { return }
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: SyncNet.pairService, domain: nil), using: bonjourParams())
        b.browseResultsChangedHandler = { [weak self] results, _ in self?.offerPairing(results) }
        pairBrowser = b
        b.start(queue: .main)
    }

    private func offerPairing(_ results: Set<NWBrowser.Result>) {
        syncDebug?("pairing services: \(results.map { "\($0.endpoint) id=\(txtID($0) ?? "-")" }) running=\(running) asking=\(asking) busy=\(!pairWires.isEmpty)")
        guard running, !asking, pairWires.isEmpty else { return }
        // Already paired with this Mac: nothing to do. (A Mac that lost its
        // sync state comes back with a new id, so the phone can pair again.)
        guard let r = results.first(where: { txtID($0) != nil && txtID($0) != state.macId }) else { return }
        var macName = "your Mac"
        if case let .service(name, _, _, _) = r.endpoint { macName = name }
        var eps = [r.endpoint]
        if case let .bonjour(txt) = r.metadata, let p = txt["port"].flatMap(UInt16.init), let port = NWEndpoint.Port(rawValue: p) {
            for host in candidateHosts() { eps.append(.hostPort(host: NWEndpoint.Host(host), port: port)) }
        }
        ask(macName: macName, endpoints: eps)
    }

    /// Addresses to try besides Bonjour: the one from Settings, then those
    /// the Mac reported (LAN, ZeroTier, …), each "host" or "host:port". A bare
    /// host gets the port the Mac last reported and the standard one: the Mac
    /// uses another port only while the standard one is taken.
    private func hostCandidates() -> [(String, UInt16)] {
        var hosts: [String] = []
        if let h = manualHost()?.trimmingCharacters(in: .whitespaces), !h.isEmpty { hosts.append(h) }
        hosts += state.addrs
        var out: [(String, UInt16)] = []
        func add(_ h: String, _ p: UInt16) { if !out.contains(where: { $0 == (h, p) }) { out.append((h, p)) } }
        for h in hosts {
            if let i = h.lastIndex(of: ":"), !h.contains("::"), let p = UInt16(h[h.index(after: i)...]) {
                add(String(h[..<i]), p)
            } else {
                add(h, state.port)
                add(h, SyncNet.port)
            }
        }
        return out
    }

    /// The hosts alone, once each (for pairing, which has its own port).
    private func candidateHosts() -> [String] {
        var seen = Set<String>()
        return hostCandidates().map(\.0).filter { seen.insert($0).inserted }
    }

    /// Tries each endpoint with the code-derived key; the first to complete
    /// the TLS handshake (so the code was right) does the pairing.
    func pair(_ eps: [NWEndpoint], code: String) {
        var ok = false
        var winner: Wire?
        var wires: [Wire] = []
        for ep in eps {
            let w = Wire(NWConnection(to: ep, using: SyncNet.params(key: SyncNet.pairKey(code))))
            wires.append(w)
            w.onReady = { [weak self, weak w] in
                guard let self = self, let w = w else { return }
                if winner != nil { w.close(); return }
                winner = w
                self.pairWires.filter { $0 !== w }.forEach { $0.close() }
                w.send(["op": "pair", "name": self.name])
            }
            w.onMessage = { [weak self, weak w] m in
                guard let self = self, m["op"] as? String == "paired",
                      let key = m["key"] as? String, let id = m["id"] as? String else { return }
                ok = true
                if self.state.macId != id { self.state.bases = [:] }   // a different Mac: start fresh
                self.state.macId = id
                self.state.key = key
                self.state.macName = m["name"] as? String
                self.learn(m)
                w?.close()
                self.toast("paired with \(self.state.macName ?? "your Mac")", 2.2)
                self.wire?.close()
                self.attempts = 0
                self.rejected = false
                self.connect()
                self.statusChanged()
            }
            w.onClose = { [weak self, weak w] in
                guard let self = self else { return }
                self.pairWires.removeAll { $0 === w }
                guard self.pairWires.isEmpty else { return }
                if !ok && self.running {
                    self.toast("that code didn’t work", 2.2)
                    if let b = self.pairBrowser { self.offerPairing(b.browseResults) }
                }
            }
        }
        pairWires = wires
        wires.forEach { $0.start() }
    }

    private func learn(_ m: [String: Any]) {
        if let a = m["addrs"] as? [String] { state.addrs = a }
        if let p = m["port"] as? Int, let p16 = UInt16(exactly: p) { state.port = p16 }
        if let n = m["name"] as? String { state.macName = n }
        saveJSON(state, to: stateURL)
    }

    // MARK: Syncing

    func requestSync(hello: Bool = false) {
        guard wire != nil else { return }
        if syncing { again = true; return }
        syncing = true
        again = false
        statusChanged()
        flush { [weak self] in
            guard let self = self else { return }
            self.request(hello ? ["op": "hello", "name": self.name] : ["op": "manifest"]) { m in
                guard let m = m, let docs = m["docs"] as? [String: String] else { self.finish(aborted: true); return }
                self.learn(m)
                self.remoteImages = m["images"] as? [String]
                self.reconcile(docs)
            }
        }
    }

    private func setBase(_ id: String, _ h: String?) { state.bases[id] = h }

    private var touched: [String] = []
    private func touch(_ ids: String...) { for id in ids where !touched.contains(id) { touched.append(id) } }

    private var remoteImages: [String]?

    private func reconcile(_ remote: [String: String]) {
        let local = store.hashes()
        let ids = Array(Set(local.keys).union(remote.keys).union(state.bases.keys)).sorted()
        var i = 0
        func next() {
            guard i < ids.count else { syncImages { self.finish(aborted: $0) }; return }
            let id = ids[i]; i += 1
            step(id, local[id], remote[id], state.bases[id]) { aborted in
                if aborted { self.finish(aborted: true) } else { next() }
            }
        }
        next()
    }

    /// Copies images each side lacks (a Mac too old to list images is skipped).
    /// Images are never deleted by sync.
    private func syncImages(_ done: @escaping (Bool) -> Void) {
        guard let theirs = remoteImages.map(Set.init) else { done(false); return }
        let mine = Set(store.imageNames())
        var work = mine.subtracting(theirs).sorted().map { (true, $0) } + theirs.subtracting(mine).sorted().map { (false, $0) }
        func next() {
            guard !work.isEmpty else { done(false); return }
            let (up, name) = work.removeFirst()
            if up {
                guard let data = store.readImage(name) else { next(); return }
                request(["op": "putimg", "id": name, "data": data.base64EncodedString()]) { m in
                    if m == nil { done(true) } else { next() }
                }
            } else {
                request(["op": "getimg", "id": name]) { m in
                    guard let m = m else { done(true); return }
                    if let b = m["data"] as? String, let data = Data(base64Encoded: b), (try? self.store.writeImage(name, data)) != nil {
                        self.touch("images/" + name)
                    }
                    next()
                }
            }
        }
        next()
    }

    /// done(true) means the connection dropped.
    private func pull(_ id: String, _ done: @escaping (Bool) -> Void) {
        request(["op": "get", "id": id]) { m in
            guard let m = m else { done(true); return }
            if let text = m["text"] as? String {
                try? self.store.write(id, text)
                self.setBase(id, contentHash(text))
            } else {
                self.store.trash(id)
                self.setBase(id, nil)
            }
            self.touch(id)
            done(false)
        }
    }

    private func push(_ id: String, base: String?, _ done: @escaping (Bool) -> Void) {
        guard let text = store.read(id) else { done(false); return }
        request(["op": "put", "id": id, "base": base ?? NSNull(), "text": text]) { m in
            guard let m = m else { done(true); return }
            if m["op"] as? String == "ok" { self.setBase(id, contentHash(text)) } else { self.again = true }
            done(false)
        }
    }

    private func step(_ id: String, _ L: String?, _ R: String?, _ B: String?, _ done: @escaping (Bool) -> Void) {
        if L == R { setBase(id, L); done(false); return }
        if R == B {
            // only this phone changed it
            if L != nil { push(id, base: R, done); return }
            request(["op": "del", "id": id, "base": R ?? NSNull()]) { m in
                guard let m = m else { done(true); return }
                if m["op"] as? String == "ok" { self.setBase(id, nil) } else { self.again = true }
                done(false)
            }
            return
        }
        if L == B {
            // only the Mac changed it
            if R != nil { pull(id, done) } else { store.trash(id); setBase(id, nil); touch(id); done(false) }
            return
        }
        // Both changed. A delete loses to an edit; two edits keep both, with
        // the Mac's version keeping the id and ours becoming a new document.
        if L == nil { pull(id, done); return }
        if R == nil { push(id, base: nil, done); return }
        guard let mine = store.read(id) else { pull(id, done); return }
        request(["op": "get", "id": id]) { m in
            guard let m = m else { done(true); return }
            guard let theirs = m["text"] as? String else { self.push(id, base: nil, done); return }
            try? self.store.write(id, theirs)
            self.setBase(id, contentHash(theirs))
            let copyId = self.freshId()
            try? self.store.write(copyId, Self.mark(mine, "(from \(self.label))"))
            self.touch(id, copyId)
            self.toast("kept both versions of “\(docTitle(of: theirs))”", 3.2)
            self.push(copyId, base: nil, done)
        }
    }

    private func finish(aborted: Bool) {
        if !aborted { state.lastSync = Date().timeIntervalSince1970 * 1000 }
        saveJSON(state, to: stateURL)
        let ids = touched
        touched = []
        syncing = false
        statusChanged()
        if !ids.isEmpty { changed(ids) }
        if again && !aborted && wire != nil { requestSync() } else { onIdle?() }
    }

    private func freshId() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        var d = Date()
        var id = f.string(from: d)
        while store.url(for: id).map({ FileManager.default.fileExists(atPath: $0.path) }) == true
                || state.bases[id] != nil {
            d.addTimeInterval(1); id = f.string(from: d)
        }
        return id
    }

    /// Appends a note to the first non-empty line, which is the title.
    static func mark(_ text: String, _ note: String) -> String {
        var lines = text.components(separatedBy: "\n")
        if let i = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            lines[i] += " " + note
            return lines.joined(separator: "\n")
        }
        return note + "\n" + text
    }
}
