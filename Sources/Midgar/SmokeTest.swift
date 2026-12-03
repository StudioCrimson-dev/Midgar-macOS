#if os(macOS)
import AppKit
import CoreGraphics
import MidgarCore

/// Automated walk-through used by CI (only when `MIDGAR_SMOKE=1`; never in normal use).
/// Seeds a sample library, visits each screen and saves a picture of the window after each step
/// (`step-N-name.png` in the data folder). Capturing your own window needs no screen-recording permission.
@MainActor
enum SmokeTest {
    static var enabled: Bool { ProcessInfo.processInfo.environment["MIDGAR_SMOKE"] == "1" }
    private static var dir: URL { AppPaths.dataDir }

    private static func log(_ s: String) { Diagnostics.log("smoke: " + s) }

    static func run() {
        Task { @MainActor in
            do {
                try await walk()
                try "ok".write(to: dir.appendingPathComponent("smoke-finished"), atomically: true, encoding: .utf8)
                log("finished")
            } catch {
                log("FAILED: \(error)")
                try? "\(error)".write(to: dir.appendingPathComponent("smoke-failed"), atomically: true, encoding: .utf8)
            }
        }
    }

    private static func walk() async throws {
        try await Task.sleep(nanoseconds: 2_000_000_000)
        guard let model = LibraryModel.shared, let store = model.store else { throw LibraryError("no model") }
        let (bookId, chapterId) = try seed(store)
        model.reloadBooks()

        try await step(1, "library") { model.selectBook(bookId) }
        try await step(2, "reader", waitForPage: true) { model.selectChapter(chapterId) }
        try await step(3, "editor") { model.editChapter() }
        try await step(4, "preview", waitForPage: true) { model.editor?.showPreview = true }
        try await step(5, "back-to-reader", waitForPage: true) {
            model.closeEditor()
            if model.editor != nil { throw LibraryError("editor refused to close (it thinks there are unsaved changes)") }
        }
        try await step(6, "search") { model.searchText = "ice" }
        model.searchText = ""
        if let pdf = try seedPDF(store, bookId: bookId) {
            model.reloadChapters()
            try await step(7, "pdf-chapter", waitForPDF: true) { model.selectChapter(pdf.chapter) }
            try await step(8, "pdf-card", waitForPage: true) { model.selectChapter(pdf.embedChapter) }
            try await step(9, "pdf-window", waitForPDF: true) { model.openPDF(pdf.attachment) }
        }
    }

    /// A PDF chapter plus a chapter that embeds the same PDF, from `MIDGAR_SMOKE_PDF`.
    private static func seedPDF(_ store: Store, bookId: String) throws -> (chapter: String, embedChapter: String, attachment: String)? {
        guard let path = ProcessInfo.processInfo.environment["MIDGAR_SMOKE_PDF"], !path.isEmpty,
              let data = FileManager.default.contents(atPath: path) else {
            log("no MIDGAR_SMOKE_PDF; skipping PDF steps")
            return nil
        }
        let res = Transfer.importPDFs(store, bookId: bookId, files: [((path as NSString).lastPathComponent, data)]) { d, _ in
            PDFService.documentTitle(d)
        }
        guard let chapter = res.chapters.first, let id = Attachments.pdfChapterId(chapter.content) else {
            throw LibraryError("PDF import failed: \(res.errors.joined(separator: "; "))")
        }
        let embed = try store.createChapter(bookId: bookId, title: "Charts and Maps", content: """
            The expedition's atlas is kept with the ship's papers:

            \(Attachments.embed(title: chapter.title, id: id))

            Open it to follow the route.
            """)
        return (chapter.id, embed.id, id)
    }

    private static func step(_ n: Int, _ name: String, waitForPage: Bool = false, waitForPDF: Bool = false,
                             _ action: () throws -> Void) async throws {
        log("step \(n): \(name)")
        let before = ReaderWebView.lastLoaded
        let pdfBefore = PDFController.lastLoaded
        try action()
        if waitForPDF {
            for _ in 0..<60 where PDFController.lastLoaded == pdfBefore { try await Task.sleep(nanoseconds: 250_000_000) }
            log(PDFController.lastLoaded == pdfBefore ? "  PDF did not open within 15 s" : "  PDF opened")
        }
        if waitForPage {
            for _ in 0..<40 where ReaderWebView.lastLoaded == before { try await Task.sleep(nanoseconds: 250_000_000) }
            log(ReaderWebView.lastLoaded == before ? "  page did not finish loading within 10 s" : "  page loaded")
        }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        try capture(to: dir.appendingPathComponent(String(format: "step-%d-%@.png", n, name)))
    }

    private static func capture(to url: URL) throws {
        // The frontmost window: the main one, or a PDF window the step just opened.
        guard let window = NSApp.orderedWindows.first(where: { $0.isVisible && $0.canBecomeMain }) else {
            throw LibraryError("no window to capture")
        }
        guard let image = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(window.windowNumber),
                                                  [.boundsIgnoreFraming, .bestResolution]) else {
            throw LibraryError("window capture failed")
        }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw LibraryError("png encode failed") }
        try png.write(to: url)
    }

    private static func seed(_ store: Store) throws -> (String, String) {
        if let book = try store.listBooks().first, let ch = try store.listChapters(book.id).first {
            return (book.id, ch.id)
        }
        let cover = try store.addImage(mime: "image/png",
                                       data: ImageService.solidPNG(width: 400, height: 600, red: 0.17, green: 0.31, blue: 0.47))
        let map = try store.addImage(mime: "image/png",
                                     data: ImageService.solidPNG(width: 600, height: 240, red: 0.12, green: 0.47, blue: 0.35))
        let book = try store.createBook(title: "The Northern Reach",
                                        description: "A saga of ice, ships and the people who chart the edge of the world.",
                                        coverId: cover)
        let ch = try store.createChapter(bookId: book.id, title: "The Harbour at Dawn", content: """
            The fog lifted *slowly* over the harbour, and **Ingrid** watched the masts appear one by one.

            > The sea keeps no promises.

            ## The Ship

            - Forty oars
            - One sail
              - patched twice

            | Crew | Count |
            |---|:-:|
            | Rowers | 40 |
            | Navigators | 2 |

            ---

            She stepped aboard.

            ![The route north](img:\(map))
            """)
        try store.createChapter(bookId: book.id, title: "Into the White", content: "The ice came on the third day.")
        try store.createChapter(bookId: book.id, title: "Glossary", content: "**Reach** — the northern waters.", isInfo: true)
        for t in ["Letters to Nobody", "Field Notes"] {
            try store.createChapter(bookId: try store.createBook(title: t).id, title: "One", content: "Hello.")
        }
        return (book.id, ch.id)
    }
}
#endif
