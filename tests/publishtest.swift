// Tests for app/Publish.swift (File → Publish to Site). Run with tests/publish.sh.
// Builds a throwaway documents folder and website folder under $TMPDIR.

import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print((ok ? "ok    " : "FAIL  ") + what)
    if !ok { failures += 1 }
}

let fm = FileManager.default
let tmp = ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()
let root = URL(fileURLWithPath: tmp).appendingPathComponent("paper-publishtest-\(getpid())")
let docs = root.appendingPathComponent("docs"), site = root.appendingPathComponent("site")
try! fm.createDirectory(at: docs.appendingPathComponent("images"), withIntermediateDirectories: true)
try! fm.createDirectory(at: site.appendingPathComponent("essays"), withIntermediateDirectories: true)
try! fm.createDirectory(at: site.appendingPathComponent("images"), withIntermediateDirectories: true)
try! Data("A".utf8).write(to: docs.appendingPathComponent("images/a-111111.png"))
try! Data("B".utf8).write(to: docs.appendingPathComponent("images/b-222222.jpg"))
try! Data("old".utf8).write(to: site.appendingPathComponent("images/b-222222.jpg"))
try! Data().write(to: site.appendingPathComponent("essays/my_essay.html"))

let text = """
# My Essay

Some words.

| ![](images/a-111111.png) | ![](images/b-222222.jpg) |
| one | two |

<img src="images/a-111111.png"> and ![](images/gone-333333.png) and ![](https://x.org/images/web.png)

<!-- publish: my_essay -->


"""

// The marker
check(Publish.name(in: text) == "my_essay", "finds the marker")
check(Publish.name(in: "  <!--publish:Name-2_x-->  ") == "Name-2_x", "marker spacing and case are loose")
check(Publish.name(in: "<!-- publish: ../etc -->") == nil, "names can't leave essays/")
check(Publish.name(in: "text <!-- publish: inline --> text") == nil, "marker must be on its own line")
check(Publish.name(in: "# no marker") == nil, "no marker, no name")
check(docTitle(of: "<!-- publish: x -->\n# Real Title") == "Real Title", "marker on top isn't the title")

// The body
let body = Publish.body(of: text)
check(!body.contains("publish:"), "marker line removed")
check(body.hasSuffix("https://x.org/images/web.png)\n"), "ends in exactly one newline")
check(body.hasPrefix("# My Essay\n\nSome words."), "text kept as written")
check(Publish.body(of: "a\r\nb\r\n") == "a\nb\n", "CRLF becomes LF")

// Images
check(Publish.images(in: text) == ["a-111111.png", "b-222222.jpg", "gone-333333.png"], "images found once each, web images ignored")

// The Keep reading card
try! Data("# The Other One\n\n<!-- publish: other_one -->\n".utf8).write(to: docs.appendingPathComponent("2026-01-01-000000.md"))
try! fm.createDirectory(at: site.appendingPathComponent("essayAssets"), withIntermediateDirectories: true)
try! Data().write(to: site.appendingPathComponent("essayAssets/Other_One_Cover.JPG"))
try! Data().write(to: site.appendingPathComponent("essays/other_one.html"))
check(Publish.next(in: "x\n<!-- next: other_one -->\n") == "other_one", "finds the next marker")
check(!Publish.body(of: "a\n<!-- next: other_one -->\n<!-- publish: a -->\n").contains("<!--"), "both markers removed")
check(Publish.title(ofEssay: "other_one", docsDir: docs) == "The Other One", "next title comes from its Paper document")
check(Publish.cover(ofEssay: "other_one", site: site) == "../essayAssets/Other_One_Cover.JPG", "finds <name>_cover.* in any case")
do {
    let r = try Publish.run(text: "# Card\n<!-- next: other_one -->\n<!-- publish: card -->", name: "card", docsDir: docs, site: site)
    check(r.next == Publish.Next(name: "other_one", title: "The Other One", cover: "../essayAssets/Other_One_Cover.JPG") && r.problems.isEmpty, "card filled in")
    let js = try String(contentsOf: r.file, encoding: .utf8)
    check(js.hasSuffix(#"window.essayNext = {"cover":"../essayAssets/Other_One_Cover.JPG","name":"other_one","title":"The Other One"};"# + "\n"), "card written to the script")
    let none = try Publish.run(text: "# No card\n<!-- publish: nocard -->", name: "nocard", docsDir: docs, site: site)
    check(try String(contentsOf: none.file, encoding: .utf8).hasSuffix("window.essayNext = null;\n"), "no next line, essayNext is null")
    let bad = try Publish.run(text: "# Bad\n<!-- next: nobody -->\n<!-- publish: bad -->", name: "bad", docsDir: docs, site: site)
    check(bad.next == nil && bad.problems == ["next: no essay called nobody"], "unknown next essay reported, no card")
    // An essay already on the site whose Paper document isn't marked: title from its script.
    try Publish.script(for: "# Site Only Title\n\nText.\n").write(to: site.appendingPathComponent("essays/site_only.md.js"), atomically: false, encoding: .utf8)
    let fromSite = try Publish.run(text: "# X\n<!-- next: site_only -->\n<!-- publish: x -->", name: "x", docsDir: docs, site: site)
    check(fromSite.next?.title == "Site Only Title", "next title falls back to the site's published essay")
} catch {
    check(false, "card run threw \(error)")
}

// A full run
do {
    let r = try Publish.run(text: text, name: "my_essay", docsDir: docs, site: site)
    let js = try String(contentsOf: site.appendingPathComponent("essays/my_essay.md.js"), encoding: .utf8)
    check(r.file.lastPathComponent == "my_essay.md.js" && js == Publish.script(for: body), "writes essays/<name>.md.js")
    check(!fm.fileExists(atPath: site.appendingPathComponent("essays/my_essay.md").path), "writes no .md")
    // The script holds the text: strip the assignment and decode the JSON string.
    let literal = js.components(separatedBy: "\n")[0].dropFirst("window.essayMarkdown = ".count).dropLast(1)
    let decoded = try JSONSerialization.jsonObject(with: Data(literal.utf8), options: [.fragmentsAllowed]) as? String
    check(decoded == body, "the script holds the published text")
    let tricky = "quotes \" and \\ backslash, </script>, \u{2028} line sep, é, 😀\n"
    let back = try JSONSerialization.jsonObject(with: Data(Publish.script(for: tricky).components(separatedBy: "\n")[0].dropFirst("window.essayMarkdown = ".count).dropLast(1).utf8), options: [.fragmentsAllowed]) as? String
    check(back == tricky, "the script survives quotes, backslashes and unicode")
    check(r.copied == ["a-111111.png"], "copies new pictures")
    check((try? String(contentsOf: site.appendingPathComponent("images/b-222222.jpg"), encoding: .utf8)) == "old", "leaves pictures already there")
    check(r.missing == ["gone-333333.png"], "reports missing pictures")
    check(r.hasPage, "sees the existing page")
    let again = try Publish.run(text: text, name: "my_essay", docsDir: docs, site: site)
    check(again.copied.isEmpty, "publishing again copies nothing new")
    let other = try Publish.run(text: "# New\n<!-- publish: brand_new -->", name: "brand_new", docsDir: docs, site: site)
    check(!other.hasPage, "notices when there's no page yet")
} catch {
    check(false, "run threw \(error)")
}

do {
    _ = try Publish.run(text: text, name: "my_essay", docsDir: docs, site: root)
    check(false, "refuses a folder with no essays/")
} catch {
    check(error.localizedDescription.contains("no essays folder"), "refuses a folder with no essays/")
}

// Real documents, if a folder is given: publishing must reproduce the site's
// current essays/<name>.md.js exactly.
let args = CommandLine.arguments
if args.count == 3 {
    let paperDir = URL(fileURLWithPath: args[1]), siteDir = URL(fileURLWithPath: args[2])
    let ids = ["2026-12-02-145132": "how_to_get_skinny", "2026-11-27-002037": "what_beauty_feels_like"]
    let out = root.appendingPathComponent("real")
    try! fm.createDirectory(at: out.appendingPathComponent("essays"), withIntermediateDirectories: true)
    for (id, name) in ids {
        let src = try! String(contentsOf: paperDir.appendingPathComponent(id + ".md"), encoding: .utf8)
        let marked = src + "\n\n<!-- publish: \(name) -->\n"
        let r = try! Publish.run(text: marked, name: Publish.name(in: marked)!, docsDir: paperDir, site: out)
        let mine = try! String(contentsOf: r.file, encoding: .utf8)
        let theirs = try? String(contentsOf: siteDir.appendingPathComponent("essays/\(name).md.js"), encoding: .utf8)
        let text = { (s: String?) in s?.components(separatedBy: "\n").first }   // the essayMarkdown line
        check(text(mine) == text(theirs), "real \(name): same text as the site's essays/\(name).md.js")
        check(r.missing.isEmpty, "real \(name): every picture found (\(r.copied.count) copied)")
    }
}

try? fm.removeItem(at: root)
print(failures == 0 ? "all passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
