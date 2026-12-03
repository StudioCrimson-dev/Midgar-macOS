#if os(macOS)
import AppKit
import MidgarCore
import SwiftUI
import UniformTypeIdentifiers

/// The chapter being edited. "Unsaved" means different from what was last saved, not merely touched.
@MainActor
final class EditorState: ObservableObject {
    let bookId: String
    @Published var chapterId: String?
    @Published var title: String
    @Published var text: String
    @Published var isInfo: Bool
    @Published var showPreview = false
    private(set) var saved: (title: String, text: String, isInfo: Bool)
    var sessionImages = Set<String>()
    weak var textView: NSTextView?

    init(bookId: String, chapter: Chapter?) {
        self.bookId = bookId
        let title = chapter?.title ?? "", text = chapter?.content ?? "", isInfo = chapter?.isInfo ?? false
        chapterId = chapter?.id
        self.title = title
        self.text = text
        self.isInfo = isInfo
        saved = (title, text, isInfo)
    }

    var isDirty: Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines) != saved.title.trimmingCharacters(in: .whitespacesAndNewlines)
            || text != saved.text || isInfo != saved.isInfo
    }

    func markSaved() {
        saved = (title, text, isInfo)
        objectWillChange.send()
    }
}

struct BookSheetState: Identifiable {
    let id = UUID()
    let book: Book?
}

struct Banner: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let isError: Bool
}

@MainActor
final class LibraryModel: ObservableObject {
    static private(set) weak var shared: LibraryModel?

    let store: Store?
    let loadError: String?

    @Published private(set) var books: [Book] = []
    @Published private(set) var chapters: [Chapter] = []
    @Published private(set) var selectedBookId: String?
    @Published private(set) var selectedChapterId: String?
    @Published var editor: EditorState?
    @Published var searchText = "" { didSet { runSearch() } }
    @Published private(set) var searchHits: [SearchHit] = []
    @Published var bookSheet: BookSheetState?
    @Published var banner: Banner?
    @Published var readerZoom: Double
    @Published var readerFont: String
    @Published var columnVisibility: NavigationSplitViewVisibility = .all
    /// Opens a PDF window (set by the main window, which can reach SwiftUI's `openWindow`).
    var openPDFWindow: ((String) -> Void)?

    private var covers: [String: NSImage] = [:]
    private var bannerTask: Task<Void, Never>?

    init() {
        Diagnostics.start()
        var store: Store?
        var failure: String?
        do {
            store = try Store(path: AppPaths.library)
            Diagnostics.log("library opened")
        } catch {
            failure = error.localizedDescription
            Diagnostics.log("FATAL: \(error.localizedDescription)")
        }
        self.store = store
        loadError = failure
        readerZoom = Double(store?.setting("reader.zoom") ?? "") ?? 1.0
        readerFont = store?.setting("reader.font") ?? "serif"
        if let store {
            do {
                try store.gcImages()
                try store.snapshot(into: AppPaths.snapshots, keep: 7)
            } catch {
                Diagnostics.log("housekeeping skipped: \(error.localizedDescription)")
            }
        }
        LibraryModel.shared = self
        reloadBooks()
    }

    func shutdown() { store?.close() }

    // MARK: derived

    var selectedBook: Book? { books.first { $0.id == selectedBookId } }
    var selectedChapter: Chapter? { chapters.first { $0.id == selectedChapterId } }
    var chapterIndex: Int? { chapters.firstIndex { $0.id == selectedChapterId } }

    func chapterNumber(_ chapter: Chapter) -> Int? {
        guard !chapter.isInfo, let idx = chapters.firstIndex(of: chapter) else { return nil }
        return chapters[...idx].filter { !$0.isInfo }.count
    }

    /// The PDF a chapter consists of, if it's a PDF chapter.
    func pdfId(of chapter: Chapter) -> String? {
        guard let id = Attachments.pdfChapterId(chapter.content), store?.imageInfo(id)?.mime == Attachments.pdfMime else { return nil }
        return id
    }

    /// The title an embedded attachment was given in the open book (its alt text), for window titles.
    func attachmentTitle(_ id: String) -> String {
        let re = try? NSRegularExpression(pattern: #"!\[([^\]\n]*)\]\(img:"# + NSRegularExpression.escapedPattern(for: id) + #"\)"#)
        for text in chapters.map(\.content) + [editor?.text].compactMap({ $0 }) {
            let ns = text as NSString
            if let m = re?.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
                let t = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { return t }
            }
        }
        return "PDF"
    }

    /// Open an embedded PDF in its own window.
    func openPDF(_ id: String) {
        guard store?.imageInfo(id)?.mime == Attachments.pdfMime else { show("That PDF is missing from the library", error: true); return }
        openPDFWindow?(id)
    }

    func eyebrow(for chapter: Chapter) -> String {
        chapterNumber(chapter).map { "Chapter \($0)" } ?? "Information"
    }

    // MARK: data

    func reloadBooks() {
        guard let store else { return }
        books = (try? store.listBooks()) ?? []
        if let id = selectedBookId, !books.contains(where: { $0.id == id }) {
            selectedBookId = nil
            selectedChapterId = nil
        }
        reloadChapters()
    }

    func reloadChapters() {
        guard let store, let bookId = selectedBookId else { chapters = []; return }
        chapters = (try? store.listChapters(bookId)) ?? []
        if let id = selectedChapterId, !chapters.contains(where: { $0.id == id }) { selectedChapterId = nil }
    }

    func cover(_ imageId: String?) -> NSImage? {
        guard let imageId, let store else { return nil }
        if let cached = covers[imageId] { return cached }
        guard let img = store.image(imageId), let image = NSImage(data: img.data) else { return nil }
        if covers.count > 200 { covers.removeAll() }
        covers[imageId] = image
        return image
    }

    // MARK: selection (always asks before abandoning unsaved edits)

    func selectBook(_ id: String?) {
        guard id != selectedBookId else { return }
        guard confirmLeaveEditor() else { return }
        selectedBookId = id
        selectedChapterId = nil
        reloadChapters()
    }

    func selectChapter(_ id: String?) {
        guard id != selectedChapterId else { return }
        guard confirmLeaveEditor() else { return }
        selectedChapterId = id
    }

    func open(_ hit: SearchHit) {
        guard confirmLeaveEditor() else { return }
        selectedBookId = hit.bookId
        reloadChapters()
        selectedChapterId = hit.chapterId
        searchText = ""
    }

    func step(_ delta: Int) {
        guard !chapters.isEmpty else { return }
        let j = (chapterIndex.map { $0 + delta }) ?? 0
        if chapters.indices.contains(j) { selectChapter(chapters[j].id) }
    }

    // MARK: search

    private func runSearch() {
        searchHits = (try? store?.search(searchText, limit: 50)) ?? []
    }

    // MARK: messages

    func show(_ text: String, error: Bool = false) {
        banner = Banner(text: text, isError: error)
        bannerTask?.cancel()
        bannerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: error ? 7_000_000_000 : 3_500_000_000)
            if !Task.isCancelled { self?.banner = nil }
        }
    }

    private func attempt(_ what: String, _ body: () throws -> Void) {
        do { try body() } catch { show("\(what): \(error.localizedDescription)", error: true) }
    }

    // MARK: books

    func newBook() {
        guard confirmLeaveEditor() else { return }
        bookSheet = BookSheetState(book: nil)
    }

    func editBook(_ id: String? = nil) {
        guard let id = id ?? selectedBookId, let book = books.first(where: { $0.id == id }) else { return }
        bookSheet = BookSheetState(book: book)
    }

    func bookSaved(_ book: Book) {
        covers.removeAll()
        reloadBooks()
        if selectedBookId != book.id { selectBook(book.id) }
    }

    func deleteBook(_ id: String? = nil) {
        guard let store, let id = id ?? selectedBookId, let book = books.first(where: { $0.id == id }) else { return }
        guard Alerts.confirm("Delete “\(book.title)”?",
                             "The book, its \(plural(book.chapterCount, "chapter")) and all of its pictures will be removed "
                                + "permanently. Consider exporting it first.", action: "Delete Book") else { return }
        if selectedBookId == id { editor = nil }
        attempt("Couldn't delete the book") {
            try store.deleteBook(id)
            reloadBooks()
            show("Deleted “\(book.title)”")
        }
    }

    func moveBooks(from source: IndexSet, to destination: Int) {
        guard let store else { return }
        var ids = books.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        attempt("Couldn't reorder") { try store.reorderBooks(ids); reloadBooks() }
    }

    // MARK: chapters

    func newChapter() {
        guard let bookId = selectedBookId, confirmLeaveEditor() else { return }
        selectedChapterId = nil
        editor = EditorState(bookId: bookId, chapter: nil)
    }

    func editChapter() {
        guard let bookId = selectedBookId, let chapter = selectedChapter, editor == nil else { return }
        editor = EditorState(bookId: bookId, chapter: chapter)
    }

    func deleteChapter(_ id: String? = nil) {
        guard let store, let id = id ?? selectedChapterId, let idx = chapters.firstIndex(where: { $0.id == id }) else { return }
        let chapter = chapters[idx]
        guard Alerts.confirm("Delete “\(chapter.title)”?", "This chapter and its pictures will be removed permanently.",
                             action: "Delete") else { return }
        if editor?.chapterId == id { editor = nil }
        attempt("Couldn't delete the chapter") {
            try store.deleteChapter(id)
            let remaining = chapters.filter { $0.id != id }
            reloadBooks()
            if selectedChapterId == id { selectedChapterId = remaining.isEmpty ? nil : remaining[min(idx, remaining.count - 1)].id }
            show("Deleted “\(chapter.title)”")
        }
    }

    func moveChapters(from source: IndexSet, to destination: Int) {
        guard let store, let bookId = selectedBookId else { return }
        var ids = chapters.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        attempt("Couldn't reorder") { try store.reorderChapters(bookId: bookId, ids); reloadChapters() }
    }

    func moveCurrentChapter(_ delta: Int) {
        guard let i = chapterIndex else { return }
        let j = i + delta
        guard chapters.indices.contains(j) else { return }
        moveChapters(from: IndexSet(integer: i), to: delta > 0 ? j + 1 : j)
    }

    // MARK: editor

    @discardableResult
    func saveEditor(quiet: Bool = false) -> Bool {
        guard let store, let ed = editor else { return false }
        do {
            if let id = ed.chapterId {
                try store.updateChapter(id, title: ed.title, content: ed.text, isInfo: ed.isInfo)
            } else {
                ed.chapterId = try store.createChapter(bookId: ed.bookId, title: ed.title, content: ed.text, isInfo: ed.isInfo).id
            }
            try store.discardPending(ed.sessionImages)   // pictures removed from the text are garbage now
            ed.sessionImages.removeAll()
            ed.markSaved()
            reloadBooks()
            selectedChapterId = ed.chapterId
            if !quiet { show("Chapter saved") }
            return true
        } catch {
            show("Couldn't save: \(error.localizedDescription)", error: true)
            return false
        }
    }

    func closeEditor() {
        guard confirmLeaveEditor() else { return }
        editor = nil
    }

    /// Ask before abandoning unsaved edits. Returns false if the user chose to stay.
    func confirmLeaveEditor(allowCancel: Bool = true) -> Bool {
        guard let ed = editor else { return true }
        if ed.isDirty {
            let name = ed.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "this chapter" : "“\(ed.title)”"
            switch Alerts.saveChanges(name, allowCancel: allowCancel) {
            case .save: if !saveEditor(quiet: true) { return false }
            case .discard: break
            case .cancel: return false
            }
        }
        if let store { try? store.discardPending(ed.sessionImages) }
        if let id = ed.chapterId { selectedChapterId = id }
        editor = nil
        return true
    }

    func insertImages(_ urls: [URL]) {
        guard let store, let ed = editor else { return }
        var refs: [String] = []
        var failed = 0
        for url in urls {
            do {
                let data = try Data(contentsOf: url)
                if Attachments.isPDF(data) {                // stored untouched — never converted
                    let id = try store.addImage(mime: Attachments.pdfMime, data: data)
                    ed.sessionImages.insert(id)
                    refs.append(Attachments.embed(title: PDFService.documentTitle(data)
                                                  ?? Attachments.title(fromFileName: url.lastPathComponent), id: id))
                    continue
                }
                let (blob, mime) = try ImageService.prepare(data, name: url.lastPathComponent)
                let id = try store.addImage(mime: mime, data: blob)
                ed.sessionImages.insert(id)
                var alt = url.deletingPathExtension().lastPathComponent
                    .replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
                if ["image", "pasted"].contains(alt.lowercased()) { alt = "" }
                refs.append("![\(alt)](img:\(id))")
            } catch {
                failed += 1
            }
        }
        insertImageRefs(refs)
        if failed > 0 { show("\(plural(failed, "file")) couldn't be read as a picture or PDF", error: true) }
    }

    func insertImageData(_ data: Data) {
        guard let store, let ed = editor else { return }
        do {
            let (blob, mime) = try ImageService.prepare(data, name: "pasted.png")
            let id = try store.addImage(mime: mime, data: blob)
            ed.sessionImages.insert(id)
            insertImageRefs(["![](img:\(id))"])
        } catch {
            show("That couldn't be read as a picture", error: true)
        }
    }

    private func insertImageRefs(_ refs: [String]) {
        guard !refs.isEmpty, let tv = editor?.textView else { return }
        let sel = tv.selectedRange()
        let ns = tv.string as NSString
        let lead = sel.location == 0 || ns.substring(with: NSRange(location: sel.location - 1, length: 1)) == "\n" ? "" : "\n"
        tv.insertText(lead + refs.joined(separator: "\n\n") + "\n", replacementRange: sel)
    }

    // MARK: reader preferences

    func setZoom(_ z: Double) {
        readerZoom = min(2.2, max(0.6, (z * 100).rounded() / 100))
        try? store?.setSetting("reader.zoom", String(readerZoom))
    }

    func setFont(_ f: String) {
        readerFont = f
        try? store?.setSetting("reader.font", f)
    }

    // MARK: import / export / backup

    func importMarkdown() {
        guard let store, let bookId = selectedBookId, confirmLeaveEditor() else { return }
        let types = Transfer.markdownExtensions.compactMap { UTType(filenameExtension: $0) } + [.image]
        let urls = Panels.open(title: "Import Markdown", types: types, multiple: true)
        guard !urls.isEmpty else { return }
        let files = urls.compactMap { url in (try? Data(contentsOf: url)).map { (name: url.lastPathComponent, data: $0) } }
        let res = Transfer.importMarkdown(store, bookId: bookId, files: files) { try ImageService.prepare($0, name: $1) }
        guard let first = res.chapters.first else {
            show(res.errors.first ?? "Nothing was imported", error: true)
            return
        }
        reloadBooks()
        selectedChapterId = first.id
        var msg = "Imported \(plural(res.chapters.count, "chapter"))"
        if res.unmatchedImages > 0 {
            msg += " — \(plural(res.unmatchedImages, "picture")) not found; select the pictures together with the Markdown files"
        } else if !res.errors.isEmpty {
            msg += " — \(plural(res.errors.count, "file")) skipped"
        }
        show(msg, error: res.unmatchedImages > 0)
    }

    func importPDFs() {
        guard let store, let bookId = selectedBookId, confirmLeaveEditor() else { return }
        let urls = Panels.open(title: "Import PDFs — each becomes a chapter", types: [.pdf], multiple: true)
        guard !urls.isEmpty else { return }
        let files = urls.sorted { Transfer.naturalLess($0.lastPathComponent, $1.lastPathComponent) }
            .compactMap { url in (try? Data(contentsOf: url)).map { (name: url.lastPathComponent, data: $0) } }
        let res = Transfer.importPDFs(store, bookId: bookId, files: files) { data, _ in PDFService.documentTitle(data) }
        guard let first = res.chapters.first else {
            show(res.errors.first ?? "Nothing was imported", error: true)
            return
        }
        reloadBooks()
        selectedChapterId = first.id
        var msg = "Imported \(plural(res.chapters.count, "PDF"))"
        if !res.errors.isEmpty { msg += " — \(plural(res.errors.count, "file")) skipped (not a PDF)" }
        show(msg, error: !res.errors.isEmpty)
    }

    func export(bookIds: [String]?, name: String) {
        guard let store else { return }
        guard !books.isEmpty else { show("There's nothing to export yet"); return }
        guard let dest = Panels.save(title: "Export as Markdown", name: Transfer.safeName(name, fallback: "Midgar") + ".zip",
                                     type: .zip) else { return }
        attempt("Export failed") {
            let n = try Transfer.exportZip(store, to: dest, bookIds: bookIds)
            show("Exported \(plural(n, "book")) to \(dest.lastPathComponent)")
        }
    }

    func importZip() {
        guard let store, confirmLeaveEditor() else { return }
        guard let url = Panels.open(title: "Import Books from Export", types: [.zip], multiple: false).first else { return }
        attempt("Couldn't read that file") {
            let (imported, res) = try Transfer.importZip(store, from: url, prepare: Images.passThrough)
            guard !imported.isEmpty else { show(res.errors.first ?? "No books found in that file", error: true); return }
            reloadBooks()
            show("Imported \(plural(imported.count, "book")) (\(plural(res.chapters.count, "chapter")))")
        }
    }

    func backup() {
        guard let store else { return }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        guard let dest = Panels.save(title: "Back Up Library", name: "Midgar Backup \(f.string(from: Date())).midgar",
                                     type: UTType(filenameExtension: "midgar") ?? .data) else { return }
        attempt("Backup failed") {
            try store.backup(to: dest)
            show("Library backed up to \(dest.lastPathComponent)")
        }
    }

    func restore() {
        guard let store, confirmLeaveEditor() else { return }
        let types = [UTType(filenameExtension: "midgar"), UTType(filenameExtension: "db")].compactMap { $0 }
        guard let url = Panels.open(title: "Restore from Backup", types: types, multiple: false).first else { return }
        do { try Store.validateBackup(url) } catch { show(error.localizedDescription, error: true); return }
        guard Alerts.confirm("Replace your library?",
                             "Everything currently in Midgar will be replaced by the contents of this backup. "
                                + "A safety copy of your current library is saved first.", action: "Restore") else { return }
        attempt("Restore failed") {
            let safety = try store.restore(from: url, safetyDir: AppPaths.safety)
            covers.removeAll()
            selectedBookId = nil
            selectedChapterId = nil
            reloadBooks()
            show("Library restored. Your previous library was kept as \(safety?.lastPathComponent ?? "a safety copy")")
        }
    }

    func revealDataFolder() {
        try? FileManager.default.createDirectory(at: AppPaths.dataDir, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([AppPaths.library])
    }
}

func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

func countsLabel(_ book: Book) -> String {
    plural(book.regularCount, "chapter") + (book.infoCount > 0 ? " · \(book.infoCount) info" : "")
}
#endif
