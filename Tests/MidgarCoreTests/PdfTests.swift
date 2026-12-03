import Foundation
import XCTest
@testable import MidgarCore

final class PdfTests: XCTestCase {
    var dir: URL!
    var store: Store!
    let pdf = try! Data(contentsOf: Bundle.module.url(forResource: "Fixtures/sample.pdf", withExtension: nil)!)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("midgar-pdf-" + UUID().uuidString)
        store = try Store(path: dir.appendingPathComponent("data/library.db"))
    }

    override func tearDown() {
        store.close()
        try? FileManager.default.removeItem(at: dir)
    }

    func testDetectionAndEmbed() {
        XCTAssertTrue(Attachments.isPDF(pdf))
        XCTAssertFalse(Attachments.isPDF(Data([0x89, 0x50, 0x4E, 0x47, 13, 10])))
        XCTAssertEqual(Attachments.pdfChapterId("  ![Atlas](img:abc123)\n"), "abc123")
        XCTAssertNil(Attachments.pdfChapterId("Intro\n\n![Atlas](img:abc123)"))
        XCTAssertEqual(Attachments.embed(title: "A [draft]\nmap", id: "x1"), "![A (draft) map](img:x1)")
        XCTAssertEqual(Attachments.title(fromFileName: "field_notes-2024.pdf"), "field notes 2024")
    }

    func testImportPDFsKeepsBytesAndMakesChapters() throws {
        let b = try store.createBook(title: "B")
        let res = Transfer.importPDFs(store, bookId: b.id,
                                     files: [("b.pdf", pdf), ("a-atlas.pdf", pdf), ("note.txt", Data("hi".utf8))],
                                     titleOf: { _, name in name == "b.pdf" ? "From metadata" : nil })
        XCTAssertEqual(res.chapters.map(\.title), ["From metadata", "a atlas"])   // in the order given
        XCTAssertEqual(res.errors.count, 1)
        let id = try XCTUnwrap(Attachments.pdfChapterId(res.chapters[1].content))
        let img = try XCTUnwrap(store.image(id))
        XCTAssertEqual(img.mime, Attachments.pdfMime)
        XCTAssertEqual(img.data, pdf)                                             // byte-for-byte
        XCTAssertEqual(store.imageInfo(id)?.size, pdf.count)
        try store.gcImages()
        XCTAssertNotNil(store.image(id))
    }

    func testPDFSurvivesExportAndImport() throws {
        let b = try store.createBook(title: "Atlas")
        _ = Transfer.importPDFs(store, bookId: b.id, files: [("atlas.pdf", pdf)])
        let zipURL = dir.appendingPathComponent("export.zip")
        try Transfer.exportZip(store, to: zipURL)
        let zip = try ZipReader(Data(contentsOf: zipURL))
        let entry = try XCTUnwrap(zip.names.first { $0.hasSuffix(".pdf") })
        XCTAssertEqual(try zip.read(entry), pdf)
        let (books, res) = try Transfer.importZip(store, from: zipURL, prepare: Images.passThrough)
        let id = try XCTUnwrap(Attachments.pdfChapterId(try store.listChapters(books[0].id)[0].content))
        XCTAssertEqual(store.image(id)?.data, pdf)
        XCTAssertEqual(res.unmatchedImages, 0)
    }

    func testPDFNamedBinIsMatchedByContent() throws {
        let b = try store.createBook(title: "B")
        let res = Transfer.importMarkdown(store, bookId: b.id,
                                          files: [("01.md", Data("# Notes\n![Atlas](images/abc.bin)".utf8)), ("abc.bin", pdf)],
                                          prepare: Images.passThrough)
        XCTAssertEqual(res.unmatchedImages, 0)
        let id = try XCTUnwrap(Store.imageRefs(res.chapters[0].content).first)
        XCTAssertEqual(store.image(id)?.mime, Attachments.pdfMime)
    }

    func testEmbedRendersAsCard() {
        let html = Markdown.render("Text\n\n![Atlas](img:abc)", resolver: { _ in "x" }, embeds: { id in
            id == "abc" ? Markdown.EmbedCard(previewSrc: "midgar-img://p/1", href: "midgar-pdf:abc", caption: "Atlas — open") : nil
        })
        XCTAssertTrue(html.contains("<a class=\"embed\" href=\"midgar-pdf:abc\" title=\"Open\"><img src=\"midgar-img://p/1\" alt=\"Atlas\">"
                                    + "<span class=\"embed-caption\">Atlas — open</span></a>"), html)
    }
}
