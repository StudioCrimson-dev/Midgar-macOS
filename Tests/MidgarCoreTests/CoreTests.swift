import Foundation
import XCTest
@testable import MidgarCore

private func fixture(_ name: String) -> URL {
    Bundle.module.url(forResource: "Fixtures/" + name, withExtension: nil)!
}

private func tempDir() -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("midgar-test-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

private let png = Data([0x89, 0x50, 0x4E, 0x47, 13, 10, 26, 10, 0])

final class StoreTests: XCTestCase {
    var dir: URL!
    var store: Store!

    override func setUpWithError() throws {
        dir = tempDir()
        store = try Store(path: dir.appendingPathComponent("data/library.db"))
    }

    override func tearDown() {
        store.close()
        try? FileManager.default.removeItem(at: dir)
    }

    func testFileIsPrivate() throws {
        let fm = FileManager.default
        let file = try fm.attributesOfItem(atPath: store.path.path)[.posixPermissions] as! NSNumber
        let folder = try fm.attributesOfItem(atPath: store.path.deletingLastPathComponent().path)[.posixPermissions] as! NSNumber
        XCTAssertEqual(file.intValue & 0o777, 0o600)
        XCTAssertEqual(folder.intValue & 0o777, 0o700)
    }

    func testBooksChaptersAndCounts() throws {
        let b = try store.createBook(title: "  Dune ", description: "Sand")
        try store.createChapter(bookId: b.id, title: "One", content: "text")
        try store.createChapter(bookId: b.id, title: "Glossary", content: "words", isInfo: true)
        let got = try store.book(b.id)!
        XCTAssertEqual(got.title, "Dune")
        XCTAssertEqual([got.chapterCount, got.infoCount, got.regularCount], [2, 1, 1])
        try store.deleteBook(b.id)
        XCTAssertTrue(try store.listBooks().isEmpty)
        XCTAssertEqual(try store.stats().chapters, 0)   // cascade
    }

    func testReorder() throws {
        let a = try store.createBook(title: "a"), b = try store.createBook(title: "b"), c = try store.createBook(title: "c")
        try store.reorderBooks([c.id, a.id, b.id])
        XCTAssertEqual(try store.listBooks().map(\.title), ["c", "a", "b"])
        let ch = try ["x", "y", "z"].map { try store.createChapter(bookId: a.id, title: $0) }
        try store.reorderChapters(bookId: a.id, [ch[2].id, ch[0].id, ch[1].id])
        XCTAssertEqual(try store.listChapters(a.id).map(\.title), ["z", "x", "y"])
    }

    func testImageGcRespectsPendingAndRefs() throws {
        let b = try store.createBook(title: "B")
        let used = try store.addImage(mime: "image/png", data: Data([1]))
        let orphan = try store.addImage(mime: "image/png", data: Data([2]))
        try store.gcImages()
        XCTAssertNotNil(store.image(orphan))
        try store.createChapter(bookId: b.id, title: "c", content: "![x](img:\(used))")
        try store.discardPending([orphan])
        XCTAssertNil(store.image(orphan))
        XCTAssertNotNil(store.image(used))
    }

    func testSearch() throws {
        let b = try store.createBook(title: "Atlas", description: "maps of the world")
        try store.createChapter(bookId: b.id, title: "North", content: "The **glacier** was 100% blue")
        let hits = try store.search("glacier")
        XCTAssertEqual(hits.first?.kind, "chapter")
        XCTAssertTrue(hits.first!.snippet.contains("glacier"))
        XCTAssertNotNil(try store.search("100%").first?.chapterId)
        XCTAssertTrue(try store.search("_").isEmpty)
        XCTAssertEqual(try store.search("maps").first?.kind, "book")
    }

    func testBackupRestoreRoundtrip() throws {
        let b = try store.createBook(title: "Keep me")
        try store.createChapter(bookId: b.id, title: "c", content: "hello")
        let backup = dir.appendingPathComponent("b.midgar")
        try store.backup(to: backup)
        try store.deleteBook(b.id)
        try store.createBook(title: "Temp")
        let safety = try store.restore(from: backup, safetyDir: dir.appendingPathComponent("safety"))
        XCTAssertEqual(try store.listBooks().map(\.title), ["Keep me"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: safety!.path))
        try store.createBook(title: "after restore still writable")
        XCTAssertEqual(try store.listBooks().count, 2)
    }

    func testValidateRejectsJunk() throws {
        let p = dir.appendingPathComponent("junk")
        try Data(repeating: UInt8(ascii: "x"), count: 3000).write(to: p)
        XCTAssertThrowsError(try Store.validateBackup(p))
    }

    func testSnapshotRotation() throws {
        let d = dir.appendingPathComponent("snaps")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        for day in 1..<10 { try Data().write(to: d.appendingPathComponent("library-2020-01-0\(day).db")) }
        try store.snapshot(into: d, keep: 3)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: d.path).filter { $0.hasPrefix("library-") }.count, 3)
    }
}

final class MarkdownTests: XCTestCase {
    func testEscapesAndBlocksRemote() {
        let html = Markdown.render("<script>alert(1)</script>\n\n![x](https://evil.example/p.png)\n\n[l](javascript:alert(1))")
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertTrue(html.contains("&lt;script&gt;"))
        XCTAssertFalse(html.contains("evil.example"))
        XCTAssertTrue(html.contains("Remote image not loaded"))
        XCTAssertFalse(html.contains("href=\"javascript"))
    }

    func testFeatures() {
        let md = "# T\n\n- a\n  - b\n\n1. x\n2. y\n\n| a | b |\n|---|:-:|\n| 1 | 2 |\n\n```py\n<x>\n```\n\n> q\n\n**b** *i* ~~s~~ `c`"
        let html = Markdown.render(md) { _ in nil }
        for frag in ["<h1>T</h1>", "<ul><li>a\n<ul><li>b</li></ul></li></ul>", "<ol><li>x</li><li>y</li></ol>",
                     "style=\"text-align:center\"", "<code class=\"lang-py\">&lt;x&gt;</code>", "<blockquote>",
                     "<strong>b</strong>", "<em>i</em>", "<del>s</del>", "<code>c</code>"] {
            XCTAssertTrue(html.contains(frag), frag)
        }
        XCTAssertTrue(Markdown.render("back in\n1999. It was").contains("1999. It"))
    }

    func testLocalImages() {
        let html = Markdown.render("![cat](img:abc123)") { _ in "data:image/png;base64,AAAA" }
        XCTAssertTrue(html.contains("<img src=\"data:image/png;base64,AAAA\" alt=\"cat\">"))
    }

    /// Must produce byte-identical HTML to the Arch (Python) app.
    func testMatchesArchRenderer() throws {
        let md = try String(contentsOf: fixture("sample.md"), encoding: .utf8)
        let expected = try String(contentsOf: fixture("sample.arch.html"), encoding: .utf8)
        let got = Markdown.render(md) { $0 == "abc" ? "data:image/png;base64,QUJD" : nil }
        if got != expected {
            let a = got.components(separatedBy: "\n"), b = expected.components(separatedBy: "\n")
            for i in 0..<max(a.count, b.count) where (i < a.count ? a[i] : "") != (i < b.count ? b[i] : "") {
                XCTFail("line \(i + 1):\n  got:      \(i < a.count ? a[i] : "<none>")\n  expected: \(i < b.count ? b[i] : "<none>")")
                break
            }
        }
    }
}

final class TransferTests: XCTestCase {
    var dir: URL!
    var store: Store!

    override func setUpWithError() throws {
        dir = tempDir()
        store = try Store(path: dir.appendingPathComponent("library.db"))
    }

    override func tearDown() {
        store.close()
        try? FileManager.default.removeItem(at: dir)
    }

    func testSplitDoc() {
        let a = Transfer.splitMarkdownDoc("---\ntitle: \"A: B\"\ninfo: true\n---\n# A: B\nbody", fileName: "f.md")
        XCTAssertEqual(a.title, "A: B"); XCTAssertEqual(a.body, "body"); XCTAssertTrue(a.isInfo)
        let b = Transfer.splitMarkdownDoc("# Head\ntext", fileName: "x.md")
        XCTAssertEqual(b.title, "Head"); XCTAssertEqual(b.body, "text")
        XCTAssertEqual(Transfer.splitMarkdownDoc("text", fileName: "my-file_name.md").title, "my file name")
    }

    func testZipRoundtrip() throws {
        let w = ZipWriter()
        try w.add("a/ünï.txt", Data("hello hello hello hello".utf8))
        try w.add("b.bin", Data([0, 1, 2]))
        let r = try ZipReader(w.finish())
        XCTAssertEqual(r.names, ["a/ünï.txt", "b.bin"])
        XCTAssertEqual(String(decoding: try r.read("a/ünï.txt"), as: UTF8.self), "hello hello hello hello")
        XCTAssertEqual(try r.read("b.bin"), Data([0, 1, 2]))
    }

    func testImportExportRoundtrip() throws {
        let b = try store.createBook(title: "Book/One", description: "desc")
        let files: [(name: String, data: Data)] = [
            ("02-two.md", Data("# Two\n![p](pics/Cat.PNG)".utf8)), ("10-ten.md", Data("ten".utf8)),
            ("01-one.md", Data("one".utf8)), ("cat.png", png), ("unused.png", png),
        ]
        let res = Transfer.importMarkdown(store, bookId: b.id, files: files, prepare: Images.passThrough)
        XCTAssertEqual(res.chapters.map(\.title), ["01 one", "Two", "10 ten"])
        XCTAssertEqual(res.unmatchedImages, 0)
        XCTAssertEqual(try store.stats().images, 1)
        let zipURL = dir.appendingPathComponent("export.zip")
        XCTAssertEqual(try Transfer.exportZip(store, to: zipURL), 1)
        XCTAssertTrue(try ZipReader(Data(contentsOf: zipURL)).names.contains { $0.hasPrefix("Book One/images/") })
        let (books, r2) = try Transfer.importZip(store, from: zipURL, prepare: Images.passThrough)
        XCTAssertEqual(books.first?.title, "Book/One")
        XCTAssertEqual(books.first?.description, "desc")
        XCTAssertEqual(try store.listChapters(books[0].id).map(\.title), ["01 one", "Two", "10 ten"])
        XCTAssertTrue(try store.listChapters(books[0].id)[1].content.contains("img:"))
        XCTAssertEqual(r2.unmatchedImages, 0)
    }
}

/// Files produced by the Arch Linux app must open here unchanged.
final class ArchInteropTests: XCTestCase {
    func testRestoresArchBackup() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try Store(path: dir.appendingPathComponent("library.db"))
        defer { store.close() }
        try store.restore(from: fixture("from-arch.midgar"))
        let books = try store.listBooks()
        XCTAssertEqual(books.count, 1)
        XCTAssertEqual(books[0].title, "Arch Book: «Ünïcode»")
        XCTAssertEqual([books[0].regularCount, books[0].infoCount], [1, 1])
        XCTAssertNotNil(store.image(books[0].coverId!))
        let first = try store.listChapters(books[0].id)[0]
        let id = Store.imageRefs(first.content).first!
        XCTAssertEqual(store.image(id)?.mime, "image/png")
        XCTAssertEqual(store.setting("reader.zoom"), "1.2")
    }

    func testImportsArchExport() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try Store(path: dir.appendingPathComponent("library.db"))
        defer { store.close() }
        let (books, res) = try Transfer.importZip(store, from: fixture("from-arch.zip"), prepare: Images.passThrough)
        XCTAssertTrue(res.errors.isEmpty, "\(res.errors)")
        XCTAssertEqual(books.first?.description, "Made on Linux")
        XCTAssertNotNil(books.first?.coverId)
        let chapters = try store.listChapters(books[0].id)
        XCTAssertEqual(chapters.map(\.title), ["First", "Glossary"])
        XCTAssertTrue(chapters[1].isInfo)
        XCTAssertEqual(Store.imageRefs(chapters[0].content).count, 1)
    }

    /// Writes a backup for scripts/check_arch_interop.py to verify with the Python app.
    func testBackupIsReadableByArch() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try Store(path: dir.appendingPathComponent("library.db"))
        defer { store.close() }
        let b = try store.createBook(title: "Made on macOS", coverId: try store.addImage(mime: "image/png", data: png))
        try store.createChapter(bookId: b.id, title: "Hi", content: "Hello", isInfo: true)
        let out = ProcessInfo.processInfo.environment["MIDGAR_INTEROP_OUT"].map { URL(fileURLWithPath: $0) }
            ?? dir.appendingPathComponent("x.midgar")
        try store.backup(to: out)
        try Store.validateBackup(out)
        if let zipOut = ProcessInfo.processInfo.environment["MIDGAR_INTEROP_ZIP"] {
            try Transfer.exportZip(store, to: URL(fileURLWithPath: zipOut))
        }
    }
}
