import Foundation
import Network


let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("paper-synctest-\(getpid())")
func mkStore(_ n: String) -> DocStore { DocStore(dir: root.appendingPathComponent(n), trashDir: root.appendingPathComponent(n + "-trash")) }
let hubStore = mkStore("mac"), s1 = mkStore("p1"), s2 = mkStore("p2")
let hub = SyncHub(store: hubStore, stateURL: root.appendingPathComponent("hub.json"), name: "TestMac")
hub.toast = { m, _ in print("  [mac toast] \(m)") }
var hubChanged: [String] = []
hub.changed = { hubChanged += $0 }
var code = ""
func mkPeer(_ s: DocStore, _ n: String) -> SyncPeer {
    let p = SyncPeer(store: s, stateURL: root.appendingPathComponent(n + ".json"), name: n, label: "iPhone")
    p.toast = { m, _ in print("  [\(n) toast] \(m)") }
    p.askCode = { mac, f in print("  [\(n)] asked for code from \(mac)"); f(code) }
    p.manualHost = { "127.0.0.1" }
    return p
}
let p1 = mkPeer(s1, "p1"), p2 = mkPeer(s2, "p2")

var failures = 0
func snap(_ s: DocStore) -> [String: String] { var d: [String: String] = [:]; for id in s.ids() { d[id] = s.read(id) }; return d }
func check(_ name: String, _ cond: Bool) { print(cond ? "ok   \(name)" : "FAIL \(name)"); if !cond { failures += 1 } }
func same(_ name: String) {
    let a = snap(hubStore), b = snap(s1), c = snap(s2)
    check(name + " (all equal)", a == b && b == c)
    if !(a == b && b == c) { print("   mac", a); print("   p1 ", b); print("   p2 ", c) }
}
var steps: [(String, Double, () -> Void)] = []
func step(_ n: String, wait: Double = 1.5, _ f: @escaping () -> Void) { steps.append((n, wait, f)) }
func run(_ i: Int) {
    guard i < steps.count else { print(failures == 0 ? "\nALL PASSED" : "\n\(failures) FAILED"); try? FileManager.default.removeItem(at: root); exit(failures == 0 ? 0 : 1) }
    let (n, w, f) = steps[i]; print("-- \(n)"); f()
    DispatchQueue.main.asyncAfter(deadline: .now() + w) { run(i + 1) }
}

step("start hub, seed docs") {
    hub.start()
    try! hubStore.write("2026-01-01-000000", "# Mac doc\n\nFrom the Mac.")
    try! s1.write("2026-01-02-000000", "# Phone one doc\n\nHello.")
    try! s2.write("2026-01-03-000000", "Phone two note.")
}
step("pair p1", wait: 4) { code = hub.startPairing(); p1.start() }
step("check p1 paired", wait: 0.2) { check("p1 paired", p1.isPaired); check("p1 connected", p1.isConnected) }
step("pair p2", wait: 4) { code = hub.startPairing(); p2.start() }
step("check initial sync", wait: 0.2) {
    check("p2 paired", p2.isPaired); same("initial merge"); check("3 docs", hubStore.ids().count == 3)
    let ps = p1.status()
    check("p1 status connected", ps["state"] as? String == "connected" && ps["last"] is Double && ps["paired"] as? Bool == true)
    let devs = hub.status()["devices"] as? [[String: Any]] ?? []
    check("hub lists 2 devices, connected", devs.count == 2 && devs.allSatisfy { $0["connected"] as? Bool == true })
}
step("edit on p1 propagates") { try! s1.write("2026-01-01-000000", "# Mac doc\n\nEdited on p1."); p1.localChanged() }
step("check edit", wait: 0.2) { same("edit from p1"); check("hub got edit", hubStore.read("2026-01-01-000000")!.contains("Edited on p1")); check("hub editor told", hubChanged.contains("2026-01-01-000000")) }
step("edit on mac propagates") { try! hubStore.write("2026-01-03-000000", "Phone two note, edited on Mac."); hub.localChanged() }
step("check mac edit", wait: 0.2) { same("edit from mac") }
step("delete on mac") { hubStore.trash("2026-01-02-000000"); hub.localChanged() }
step("check delete", wait: 0.2) { same("delete from mac"); check("deleted everywhere", s1.read("2026-01-02-000000") == nil) }
step("delete on p2") { s2.trash("2026-01-03-000000"); p2.localChanged() }
step("check p2 delete", wait: 0.2) { same("delete from p2"); check("gone on mac", hubStore.read("2026-01-03-000000") == nil) }
step("p2 offline; both edit same doc", wait: 0.5) {
    p2.stop()
    check("p2 status stopped", p2.status()["state"] as? String == "stopped")
    try! s2.write("2026-01-01-000000", "# Mac doc\n\nOffline edit on p2.")
    try! hubStore.write("2026-01-01-000000", "# Mac doc\n\nConcurrent edit on Mac."); hub.localChanged()
}
step("p2 back online", wait: 3) { p2.start() }
step("check conflict", wait: 0.2) {
    same("after conflict")
    check("mac version keeps id", hubStore.read("2026-01-01-000000")!.contains("Concurrent edit on Mac"))
    check("phone version kept as copy", snap(hubStore).values.contains { $0.contains("Offline edit on p2") && $0.hasPrefix("# Mac doc (from iPhone)") })
}
step("p1 offline deletes, mac edits: edit wins", wait: 0.5) {
    p1.stop()
    s1.trash("2026-01-01-000000")
    try! hubStore.write("2026-01-01-000000", "# Mac doc\n\nMac edit wins over delete."); hub.localChanged()
}
step("p1 back", wait: 3) { p1.start() }
step("check resurrect", wait: 0.2) { same("delete vs edit"); check("doc back on p1", s1.read("2026-01-01-000000")?.contains("wins over delete") == true) }
step("new doc on p1 offline, then reconnect", wait: 0.5) { p1.stop(); try! s1.write("2026-01-09-000000", "Written offline.") }
step("p1 back again", wait: 3) { p1.start() }
step("check offline new", wait: 0.2) { same("offline new doc") }
step("wrong pairing code rejected", wait: 4) {
    let p3 = mkPeer(mkStore("p3"), "p3"); code = "000000"; let real = hub.startPairing()
    if real == "000000" { code = "111111" }
    p3.start(); DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { check("p3 not paired", !p3.isPaired); p3.stop(); hub.stopPairing() }
}
step("phone holding another Mac's key is told to pair again", wait: 4) {
    // As if p4 had paired with a different Mac: right address, wrong key.
    let bogus = ["macId": "other-mac", "key": Data(repeating: 7, count: 32).base64EncodedString(),
                 "macName": "TestMac", "addrs": ["127.0.0.1"], "port": Int(hub.port), "bases": [String: String]()] as [String: Any]
    try! JSONSerialization.data(withJSONObject: bogus).write(to: root.appendingPathComponent("p4.json"))
    let p4 = mkPeer(mkStore("p4"), "p4"); code = "999999"   // a wrong code, so it doesn't re-pair
    p4.start()
    DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
        check("p4 status rejected", p4.status()["state"] as? String == "rejected"); p4.stop()
    }
}
func imgs(_ s: DocStore) -> [String: Data] { var d: [String: Data] = [:]; for n in s.imageNames() { d[n] = s.readImage(n) }; return d }
var phoneImg = "", macImg = ""
step("image added on p1 and on the mac") {
    phoneImg = try! s1.addImage(Data(repeating: 1, count: 300_000), name: "Beach Day.JPEG", ext: "jpeg")
    try! s1.write("2026-01-11-000000", "Trip\n\n![](\(phoneImg))"); p1.localChanged()
    macImg = try! hubStore.addImage(Data([0x89, 0x50, 0x4e, 0x47]), name: nil, ext: "png"); hub.localChanged()
}
step("check images", wait: 0.2) {
    check("image name cleaned up", phoneImg.hasPrefix("images/beach-day-") && phoneImg.hasSuffix(".jpg"))
    check("mac image named image-…", macImg.hasPrefix("images/image-") && macImg.hasSuffix(".png"))
    let a = imgs(hubStore), b = imgs(s1), c = imgs(s2)
    check("images on every device", a.count == 2 && a == b && b == c)
    check("image served to the page", hubStore.imageFile(phoneImg)?.1 == "image/jpeg" && hubStore.imageFile(phoneImg)?.0.count == 300_000)
    check("no reading outside the documents folder", hubStore.imageFile("../hub.json") == nil && hubStore.imageFile("images/../../x.png") == nil)
    check("bad image names refused", hubStore.imageURL("../x.png") == nil && hubStore.imageURL("a.md") == nil)
    same("doc with image")
}
step("large doc", wait: 2) { try! s1.write("2026-01-10-000000", String(repeating: "Long sentence here. ", count: 20000)); p1.localChanged() }
step("check large", wait: 0.2) { same("400k doc") }
DispatchQueue.main.async { run(0) }
dispatchMain()
