// File → Publish to Site (Mac only): copy a document into a website folder.
//
// A document opts in with a hidden marker line, anywhere in it (the bottom
// keeps it out of the title):
//     <!-- publish: how_to_get_skinny -->
// and can name the essay its "Keep reading" card points to:
//     <!-- next: what_beauty_feels_like -->
//
// Publishing writes the text, minus those lines, as a script:
//     <site>/essays/<name>.md.js
//         window.essayMarkdown = "…";
//         window.essayNext = {"name": …, "title": …, "cover": …};   (or null)
// which the page loads with a <script> tag (so it also works opened straight
// from disk, where browsers block fetch()). The next essay's title comes from
// the Paper document marked `publish: <next>` (or, failing that, from the
// site's essays/<next>.md.js), and its cover from the site's
// essayAssets/ folder (<next>.jpg, or <next>_cover.jpg; png/webp/gif too, any
// case). It copies every picture the text shows from the documents' images/
// folder to <site>/images/ (pictures are never changed once added, so ones
// already there are left alone). Image paths stay as Paper writes them
// (images/…); the site points them at its own images/ folder when it shows
// the page. The site folder is chosen once (File → Choose Website Folder…)
// and must have an essays/ folder.

import Foundation

enum Publish {
    struct Next: Equatable {
        let name: String
        let title: String
        let cover: String?      // relative to the essay page, e.g. ../essayAssets/x.jpg
    }

    struct Result {
        let file: URL           // the .md.js written
        let copied: [String]    // image names copied this time
        let missing: [String]   // images the text shows that aren't in the documents folder
        let hasPage: Bool       // essays/<name>.html exists
        let next: Next?         // the Keep reading card, if any
        let problems: [String]  // things to mention in the toast (next essay not found, no cover)
    }

    enum Failure: LocalizedError {
        case noEssaysFolder(URL)
        var errorDescription: String? {
            switch self {
            case .noEssaysFolder(let site): return "\(site.lastPathComponent) has no essays folder"
            }
        }
    }

    /// `<!-- key: name -->` on a line of its own. Names are letters, digits,
    /// - and _, so files can't land outside essays/.
    static func markerRE(_ key: String) -> NSRegularExpression {
        try! NSRegularExpression(
            pattern: #"^[ \t]*<!--[ \t]*"# + key + #":[ \t]*([A-Za-z0-9_-]+)[ \t]*-->[ \t]*$"#,
            options: [.anchorsMatchLines, .caseInsensitive])
    }
    static let publishRE = markerRE("publish")
    static let nextRE = markerRE("next")

    static func first(_ re: NSRegularExpression, in text: String) -> String? {
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    static func name(in text: String) -> String? { first(publishRE, in: text) }
    static func next(in text: String) -> String? { first(nextRE, in: text) }

    /// The text as published: marker lines removed, ending in one newline.
    static func body(of text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let kept = lines.filter { line in
            let r = NSRange(location: 0, length: (line as NSString).length)
            return publishRE.firstMatch(in: line, range: r) == nil && nextRE.firstMatch(in: line, range: r) == nil
        }
        var out = kept.joined(separator: "\n")
        while let c = out.last, c == "\n" || c == " " || c == "\t" { out.removeLast() }
        return out + "\n"
    }

    static func json(_ value: Any) -> String {
        let data = try! JSONSerialization.data(withJSONObject: value,
                                               options: [.fragmentsAllowed, .withoutEscapingSlashes, .sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    /// The text as a script (`essays/<name>.md.js`), so the page can load it
    /// with a <script> tag even when opened straight from disk (file://),
    /// where browsers block fetch().
    static func script(for md: String, next: Next? = nil) -> String {
        var card: Any = NSNull()
        if let n = next {
            var d: [String: Any] = ["name": n.name, "title": n.title]
            if let c = n.cover { d["cover"] = c }
            card = d
        }
        return "window.essayMarkdown = \(json(md));\nwindow.essayNext = \(json(card));\n"
    }

    /// The title of the Paper document marked `publish: <name>`.
    static func title(ofEssay name: String, docsDir: URL) -> String? {
        let files = (try? FileManager.default.contentsOfDirectory(at: docsDir, includingPropertiesForKeys: nil)) ?? []
        for f in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where f.pathExtension == "md" {
            guard let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
            if self.name(in: text)?.lowercased() == name.lowercased() { return docTitle(of: text) }
        }
        return nil
    }

    /// The title of an essay already on the site (essays/<name>.md.js), for
    /// one whose Paper document isn't marked.
    static func title(ofPublished name: String, site: URL) -> String? {
        let f = site.appendingPathComponent("essays/\(name).md.js")
        guard let js = try? String(contentsOf: f, encoding: .utf8),
              let line = js.components(separatedBy: "\n").first,
              line.hasPrefix("window.essayMarkdown = "), line.hasSuffix(";"),
              let md = try? JSONSerialization.jsonObject(
                  with: Data(line.dropFirst("window.essayMarkdown = ".count).dropLast().utf8),
                  options: [.fragmentsAllowed]) as? String else { return nil }
        return docTitle(of: md)
    }

    /// The essay's cover in <site>/essayAssets: <name>.<ext> or <name>_cover.<ext>.
    static func cover(ofEssay name: String, site: URL) -> String? {
        let dir = site.appendingPathComponent("essayAssets")
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
        let exts: Set<String> = ["jpg", "jpeg", "png", "webp", "gif"]
        for stem in [name.lowercased(), name.lowercased() + "_cover"] {
            if let f = files.first(where: {
                let ns = $0 as NSString
                return ns.deletingPathExtension.lowercased() == stem && exts.contains(ns.pathExtension.lowercased())
            }) {
                return "../essayAssets/" + f
            }
        }
        return nil
    }

    /// Image file names the text shows from images/: ![…](images/x.png) and <img src="images/x.png">.
    static let imageRE = try! NSRegularExpression(
        pattern: #"(?:\]\(|src=["'])images/([A-Za-z0-9._-]+)"#)

    static func images(in text: String) -> [String] {
        let ns = text as NSString
        var seen = Set<String>(), out: [String] = []
        for m in imageRE.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: m.range(at: 1))
            if !name.hasPrefix("."), seen.insert(name).inserted { out.append(name) }
        }
        return out
    }

    static func run(text: String, name: String, docsDir: URL, site: URL) throws -> Result {
        let fm = FileManager.default
        let essays = site.appendingPathComponent("essays", isDirectory: true)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: essays.path, isDirectory: &isDir), isDir.boolValue else {
            throw Failure.noEssaysFolder(site)
        }

        // The Keep reading card.
        var next: Next? = nil, problems: [String] = []
        if let n = self.next(in: text) {
            if let title = title(ofEssay: n, docsDir: docsDir) ?? title(ofPublished: n, site: site) {
                let cover = cover(ofEssay: n, site: site)
                if cover == nil { problems.append("no cover for \(n) in essayAssets") }
                next = Next(name: n, title: title, cover: cover)
            } else {
                problems.append("next: no essay called \(n)")
            }
        }

        let file = essays.appendingPathComponent(name + ".md.js")
        try script(for: body(of: text), next: next).write(to: file, atomically: true, encoding: .utf8)

        var copied: [String] = [], missing: [String] = []
        let names = images(in: text)
        if !names.isEmpty {
            let dest = site.appendingPathComponent("images", isDirectory: true)
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            for n in names {
                let from = docsDir.appendingPathComponent("images").appendingPathComponent(n)
                let to = dest.appendingPathComponent(n)
                guard fm.fileExists(atPath: from.path) else { missing.append(n); continue }
                if fm.fileExists(atPath: to.path) { continue }
                try fm.copyItem(at: from, to: to)
                copied.append(n)
            }
        }
        let hasPage = fm.fileExists(atPath: essays.appendingPathComponent(name + ".html").path)
        if let n = next, !fm.fileExists(atPath: essays.appendingPathComponent(n.name + ".html").path) {
            problems.append("next: no essays/\(n.name).html page yet")
        }
        return Result(file: file, copied: copied, missing: missing, hasPage: hasPage, next: next, problems: problems)
    }
}
