import Foundation

/// (data, file name) → (prepared data, mime). Throws for anything that isn't a picture.
public typealias PrepareImage = (Data, String) throws -> (Data, String)

public struct ImportResult {
    public var chapters: [Chapter] = []
    public var unmatchedImages = 0
    public var errors: [String] = []
}

/// Moving writing in and out of the library as plain Markdown. The zip layout is identical to the
/// Arch and Windows apps: one folder per book with numbered chapter `.md` files (front matter
/// `title:` / `info: true`), an `images/` folder, the cover and a `book.json`.
public enum Transfer {
    public static let markdownExtensions = ["md", "markdown", "mdown", "txt"]

    public static func isMarkdown(_ name: String) -> Bool {
        markdownExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// Natural ("human") ordering: "2" before "10".
    public static func naturalLess(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.numeric, .caseInsensitive], range: nil, locale: nil) == .orderedAscending
    }

    /// Split a Markdown file into (title, body, isInfo).
    public static func splitMarkdownDoc(_ text: String, fileName: String) -> (title: String, body: String, isInfo: Bool) {
        var body = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if body.hasPrefix("\u{FEFF}") { body.removeFirst() }
        var title = ""
        var isInfo = false
        if let fm = Re(#"^---\n([\s\S]*?)\n---[ \t]*(?:\n|$)"#).match(body) {
            let block = fm[1]
            if let t = Re(#"^title:[ \t]*(.+)$"#, [.anchorsMatchLines, .caseInsensitive]).search(block) {
                let raw = t[1].stripped
                title = Re(#"^(['"])(.*)\1$"#).sub(raw, "$2")
                if raw.hasPrefix("\""), let data = raw.data(using: .utf8),
                   let decoded = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) as? String {
                    title = decoded
                }
            }
            if let info = Re(#"^info:[ \t]*(\S+)"#, [.anchorsMatchLines, .caseInsensitive]).search(block) {
                isInfo = ["true", "yes", "1"].contains(info[1].lowercased())
            }
            body = body.utf16Suffix(from: fm.end)
        }
        if let h1 = Re(#"^\s*#[ \t]+(.+?)(?:[ \t]+#+)?[ \t]*(?:\n|$)"#).match(body) {
            let heading = Re("[*`]").sub(h1[1].stripped, "")
            if title.isEmpty || heading.lowercased() == title.lowercased() {
                if title.isEmpty { title = heading }
                body = body.utf16Suffix(from: h1.end)       // shown separately — drop the duplicate heading
            }
        }
        if title.isEmpty {
            let stem = fileName.contains(".") ? (fileName as NSString).deletingPathExtension : fileName
            title = Re("[-_]+").sub(stem, " ").stripped
            if title.isEmpty { title = "Untitled Chapter" }
        }
        while body.hasPrefix("\n") { body.removeFirst() }
        return (title, body, isInfo)
    }

    /// Point `![](dir/pic.png)` at the imported picture of the same name.
    public static func rewriteImageRefs(_ text: String, _ imageMap: [String: String]) -> (String, Int) {
        var missing = 0
        let out = Re(#"(!\[[^\]]*\]\(\s*)((?:[^()\s]|\([^()\s]*\))+)"#).sub(text) { m in
            let url = m[2]
            if Re("^(https?:|data:|img:)", .caseInsensitive).match(url) != nil { return m[0] }
            var name = String(url.split(whereSeparator: { $0 == "?" || $0 == "#" }).first ?? "")
            name = String(name.split(separator: "/").last ?? "")
            name = name.removingPercentEncoding ?? name
            if let id = imageMap[name.lowercased()] { return m[1] + "img:" + id }
            missing += 1
            return m[0]
        }
        return (out, missing)
    }

    public static func importMarkdown(_ store: Store, bookId: String, files: [(name: String, data: Data)],
                                      prepare: PrepareImage) -> ImportResult {
        var result = ImportResult()
        let md = files.filter { isMarkdown($0.name) }.sorted { naturalLess($0.name, $1.name) }
        let imgs = files.filter { Images.mime(forName: $0.name) != nil }
        // PDFs are recognised by content, so files other apps exported as "<id>.bin" still match.
        let pdfs = files.filter { !isMarkdown($0.name) && Images.mime(forName: $0.name) == nil && Attachments.isPDF($0.data) }
        guard !md.isEmpty else {
            result.errors.append("Pick at least one Markdown file.")
            return result
        }
        var map: [String: String] = [:]
        var session = Set<String>()
        for (name, data) in imgs {
            let base = (name as NSString).lastPathComponent
            do {
                let (blob, mime) = try prepare(data, name)
                let id = try store.addImage(mime: mime, data: blob)
                session.insert(id)
                map[base.lowercased()] = id
            } catch {
                result.errors.append("\(base): \(error.localizedDescription)")
            }
        }
        for (name, data) in pdfs {                 // stored untouched — never re-encoded
            let base = (name as NSString).lastPathComponent
            do {
                let id = try store.addImage(mime: Attachments.pdfMime, data: data)
                session.insert(id)
                map[base.lowercased()] = id
            } catch {
                result.errors.append("\(base): \(error.localizedDescription)")
            }
        }
        for (name, data) in md {
            let base = (name as NSString).lastPathComponent
            do {
                let text = String(decoding: data, as: UTF8.self)
                let doc = splitMarkdownDoc(text, fileName: base)
                let (body, missing) = rewriteImageRefs(doc.body, map)
                result.unmatchedImages += missing
                result.chapters.append(try store.createChapter(bookId: bookId, title: doc.title, content: body, isInfo: doc.isInfo))
            } catch {
                result.errors.append("\(base): \(error.localizedDescription)")
            }
        }
        try? store.discardPending(session)   // pictures no imported chapter refers to are dropped
        return result
    }

    /// Add each PDF as its own chapter (title from `titleOf`, e.g. the document's own title, or the file name).
    public static func importPDFs(_ store: Store, bookId: String, files: [(name: String, data: Data)],
                                  titleOf: ((Data, String) -> String?)? = nil) -> ImportResult {
        var result = ImportResult()
        var session = Set<String>()
        for (name, data) in files {
            let base = (name as NSString).lastPathComponent
            guard Attachments.isPDF(data) else {
                result.errors.append("\(base): not a PDF")
                continue
            }
            do {
                let title = titleOf?(data, base) ?? Attachments.title(fromFileName: base)
                let id = try store.addImage(mime: Attachments.pdfMime, data: data)
                session.insert(id)
                result.chapters.append(try store.createChapter(bookId: bookId, title: title,
                                                               content: Attachments.embed(title: title, id: id)))
            } catch {
                result.errors.append("\(base): \(error.localizedDescription)")
            }
        }
        try? store.discardPending(session)
        return result
    }

    // MARK: export

    public static func safeName(_ name: String, fallback: String) -> String {
        var cleaned = Re(#"[\x00-\x1f<>:"/\\|?*]+"#).sub(name, " ").stripped
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        while cleaned.hasSuffix(".") { cleaned.removeLast() }
        cleaned = Re(#"\s+"#).sub(cleaned.stripped, " ")
        if cleaned.count > 80 { cleaned = String(cleaned.prefix(80)) }
        return cleaned.isEmpty ? fallback : cleaned
    }

    private static func jsonString(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    private static func pad(_ n: Int, _ width: Int) -> String {
        let s = String(n)
        return String(repeating: "0", count: max(0, width - s.count)) + s
    }

    private static func writeBook(_ zip: ZipWriter, _ store: Store, _ book: Book, root: String) throws {
        var written: [String: String] = [:]
        func addImage(_ id: String) throws -> String? {
            if let rel = written[id] { return rel }
            guard let img = store.image(id) else { return nil }
            let rel = "images/\(id)\(Images.fileExtension(forMime: img.mime))"
            try zip.add("\(root)/\(rel)", img.data)
            written[id] = rel
            return rel
        }
        var meta: [String: Any] = ["title": book.title, "description": book.description, "cover": NSNull()]
        if let coverId = book.coverId, let cover = store.image(coverId) {
            let name = "cover" + Images.fileExtension(forMime: cover.mime)
            meta["cover"] = name
            try zip.add("\(root)/\(name)", cover.data)
        }
        let chapters = try store.listChapters(book.id)
        let width = max(2, String(chapters.count).count)
        var list: [[String: Any]] = []
        for (n, ch) in chapters.enumerated() {
            var failure: Error?
            let rewritten = Re("img:([A-Za-z0-9]+)").sub(ch.content) { m in
                do { return try addImage(m[1]) ?? m[0] } catch { failure = error; return m[0] }
            }
            if let failure { throw failure }
            let fname = "\(pad(n + 1, width)) - \(safeName(ch.title, fallback: "Chapter")).md"
            var front = "---\ntitle: \(jsonString(ch.title))\n"
            if ch.isInfo { front += "info: true\n" }
            front += "---\n\n"
            var text = rewritten
            while text.hasSuffix("\n") { text.removeLast() }
            try zip.add("\(root)/\(fname)", Data((front + text + "\n").utf8))
            list.append(["file": fname, "title": ch.title, "info": ch.isInfo])
        }
        meta["chapters"] = list
        let json = try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try zip.add("\(root)/book.json", json + Data("\n".utf8))
    }

    /// Export the given books (default: all) to a zip at `dest`. Returns the number of books.
    @discardableResult
    public static func exportZip(_ store: Store, to dest: URL, bookIds: [String]? = nil) throws -> Int {
        var books = try store.listBooks()
        if let bookIds { books = books.filter { bookIds.contains($0.id) } }
        let zip = ZipWriter()
        var used = Set<String>()
        let width = max(2, String(books.count).count)
        for (n, book) in books.enumerated() {
            let base = safeName(book.title, fallback: "Book")
            var folder = books.count == 1 ? base : "\(pad(n + 1, width)) - \(base)"
            while used.contains(folder.lowercased()) { folder += " (2)" }
            used.insert(folder.lowercased())
            try writeBook(zip, store, book, root: folder)
        }
        let tmp = URL(fileURLWithPath: dest.path + ".part")
        try zip.finish().write(to: tmp)
        guard rename(tmp.path, dest.path) == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            throw LibraryError("Could not write \(dest.lastPathComponent)")
        }
        return books.count
    }

    /// Re-create books from a zip made by any Midgar app's export (always as new books).
    public static func importZip(_ store: Store, from src: URL, prepare: PrepareImage) throws -> ([Book], ImportResult) {
        let zip = try ZipReader(try Data(contentsOf: src))
        let names = zip.names
        var books: [Book] = []
        var total = ImportResult()
        let roots = Set(names.filter { ($0 as NSString).lastPathComponent == "book.json" }
            .map { $0.contains("/") ? ($0 as NSString).deletingLastPathComponent : "" })
            .sorted(by: naturalLess)
        guard !roots.isEmpty else {
            total.errors.append("That zip doesn't contain a Midgar export (no book.json found).")
            return (books, total)
        }
        for root in roots {
            let prefix = root.isEmpty ? "" : root + "/"
            guard let metaData = try? zip.read(prefix + "book.json"),
                  let meta = try? JSONSerialization.jsonObject(with: metaData) as? [String: Any] else {
                total.errors.append("\(root.isEmpty ? "book" : root): unreadable book.json")
                continue
            }
            var coverId: String?
            if let coverName = meta["cover"] as? String, !coverName.isEmpty, names.contains(prefix + coverName),
               let data = try? zip.read(prefix + coverName), let (blob, mime) = try? prepare(data, coverName) {
                coverId = try store.addImage(mime: mime, data: blob)
            }
            let title = (meta["title"] as? String).flatMap { $0.stripped.isEmpty ? nil : $0 } ?? (root.isEmpty ? "Imported Book" : root)
            let book = try store.createBook(title: title, description: meta["description"] as? String ?? "", coverId: coverId)

            let order = (meta["chapters"] as? [[String: Any]] ?? []).compactMap { $0["file"] as? String }
            var rank: [String: Int] = [:]
            for (i, f) in order.enumerated() where rank[f] == nil { rank[f] = i }
            let members = names.filter { $0.hasPrefix(prefix) && $0 != prefix + "book.json" }.filter { n in
                var rel = String(n.dropFirst(prefix.count))
                if rel.hasPrefix("images/") { rel = String(rel.dropFirst("images/".count)) }
                return !rel.contains("/")
            }
            let md = members.filter(isMarkdown).sorted { a, b in
                let ra = rank[String(a.dropFirst(prefix.count))] ?? rank.count
                let rb = rank[String(b.dropFirst(prefix.count))] ?? rank.count
                return ra != rb ? ra < rb : naturalLess(a, b)
            }
            let imgs = members.filter { String($0.dropFirst(prefix.count)).hasPrefix("images/") }
            var payload: [(name: String, data: Data)] = []
            for (i, n) in md.enumerated() {
                payload.append((String(format: "%06d-", i) + (n as NSString).lastPathComponent, try zip.read(n)))
            }
            for n in imgs { payload.append(((n as NSString).lastPathComponent, try zip.read(n))) }
            if !md.isEmpty {
                let res = importMarkdown(store, bookId: book.id, files: payload, prepare: prepare)
                total.chapters += res.chapters
                total.unmatchedImages += res.unmatchedImages
                total.errors += res.errors.filter { !$0.hasPrefix("Pick at least") }
            }
            if let b = try store.book(book.id) { books.append(b) }
        }
        return (books, total)
    }
}
