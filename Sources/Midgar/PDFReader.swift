#if os(macOS)
import AppKit
import Combine
import MidgarCore
import PDFKit
import SwiftUI

/// Shows a PDF exactly as it is stored in the library, with Apple's PDFKit (the engine behind Preview):
/// continuous scrolling, page thumbnails and outline, zoom and fit modes, find, text selection and copy,
/// internal links, password-protected files. Like Obsidian's PDF viewer, but native to macOS.
/// The page and zoom you left a PDF at are remembered (same settings as the Arch Linux app).
@MainActor
final class PDFController: NSObject, ObservableObject, PDFViewDelegate {
    struct OutlineEntry: Identifiable {
        let id: Int
        let title: String
        let depth: Int
        let destination: PDFDestination?
    }

    enum LoadState { case loading, ready, locked, failed }

    let pdfView = PDFView()
    let thumbnails = PDFThumbnailView()
    let attachmentId: String
    let title: String
    private let store: Store
    private(set) var data: Data?
    private var document: PDFDocument?

    @Published private(set) var state = LoadState.loading
    @Published var wrongPassword = false
    @Published private(set) var pageIndex = 0
    @Published private(set) var pageCount = 0
    @Published private(set) var outline: [OutlineEntry] = []
    @Published private(set) var zoomLabel = "Fit Width"
    @Published private(set) var matchCount = 0
    @Published private(set) var matchIndex = -1
    @Published var sidebarVisible: Bool {
        didSet { try? store.setSetting("pdf.sidebar", sidebarVisible ? "1" : "0") }
    }

    private var zoomMode = "fit-width"           // "fit-width", "fit-page" or "custom"
    private var matches: [PDFSelection] = []
    private var lastQuery = ""
    private var observers: [NSObjectProtocol] = []
    private var saveTask: Task<Void, Never>?

    /// When any PDF last finished opening (used by the CI smoke test).
    static var lastLoaded = Date.distantPast

    init(store: Store, attachmentId: String, title: String) {
        self.store = store
        self.attachmentId = attachmentId
        self.title = title
        sidebarVisible = store.setting("pdf.sidebar", default: "1") == "1"
        super.init()

        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true
        pdfView.pageShadowsEnabled = true
        pdfView.autoScales = true
        pdfView.backgroundColor = .underPageBackgroundColor
        pdfView.delegate = self
        pdfView.postsFrameChangedNotifications = true
        thumbnails.pdfView = pdfView
        thumbnails.thumbnailSize = NSSize(width: 110, height: 150)
        thumbnails.backgroundColor = .clear
        thumbnails.maximumNumberOfColumns = 1

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .PDFViewPageChanged, object: pdfView, queue: .main) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.pageChanged() }
        })
        observers.append(nc.addObserver(forName: .PDFViewScaleChanged, object: pdfView, queue: .main) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.scaleChanged() }
        })
        observers.append(nc.addObserver(forName: NSView.frameDidChangeNotification, object: pdfView, queue: .main) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in if self.zoomMode == "fit-page" { self.fitPage() } }
        })

        if let img = store.image(attachmentId), img.mime == Attachments.pdfMime { data = img.data }
        guard let data, let doc = PDFDocument(data: data) else {
            Diagnostics.log("pdf: could not open \(attachmentId)")
            state = .failed
            return
        }
        document = doc
        if doc.isLocked {
            state = .locked
        } else {
            open(doc)
        }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    // MARK: opening

    func unlock(_ password: String) {
        guard let doc = document else { return }
        if doc.unlock(withPassword: password) {
            wrongPassword = false
            open(doc)
        } else {
            wrongPassword = true
        }
    }

    private func open(_ doc: PDFDocument) {
        pdfView.document = doc
        pageCount = doc.pageCount
        outline = Self.flatten(doc)
        state = .ready
        let mode = store.setting("pdf.\(attachmentId).zoom", default: "fit-width") ?? "fit-width"
        let start = min(max(0, Int(store.setting("pdf.\(attachmentId).page") ?? "") ?? 0), max(0, doc.pageCount - 1))
        // Let the view lay out first, so fitting and jumping use its real size.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard let self else { return }
            switch mode {
            case "fit-page": self.fitPage()
            case "fit-width": self.fitWidth()
            default:
                if let z = Double(mode), z > 0 { self.setScale(CGFloat(z)) } else { self.fitWidth() }
            }
            if start > 0, let page = doc.page(at: start) { self.pdfView.go(to: page) }
            self.pageChanged()
            PDFController.lastLoaded = Date()
        }
    }

    private static func flatten(_ doc: PDFDocument) -> [OutlineEntry] {
        var out: [OutlineEntry] = []
        func walk(_ node: PDFOutline, _ depth: Int) {
            for i in 0..<node.numberOfChildren {
                guard let child = node.child(at: i) else { continue }
                out.append(OutlineEntry(id: out.count, title: child.label ?? "Untitled", depth: depth,
                                        destination: child.destination))
                walk(child, depth + 1)
            }
        }
        if let root = doc.outlineRoot { walk(root, 0) }
        return out
    }

    // MARK: navigation and zoom

    func go(to entry: OutlineEntry) {
        if let dest = entry.destination { pdfView.go(to: dest) }
    }

    func goToPage(_ number: Int) {
        guard let doc = pdfView.document, let page = doc.page(at: min(max(1, number), doc.pageCount) - 1) else { return }
        pdfView.go(to: page)
    }

    func fitWidth() {
        zoomMode = "fit-width"
        pdfView.autoScales = true
        scaleChanged()
    }

    func fitPage() {
        guard let page = pdfView.currentPage else { return }
        let box = page.bounds(for: pdfView.displayBox)
        let rotated = page.rotation % 180 != 0
        let w = rotated ? box.height : box.width, h = rotated ? box.width : box.height
        let size = pdfView.bounds.size
        guard w > 0, h > 0, size.width > 40, size.height > 40 else { return }
        pdfView.autoScales = false
        pdfView.scaleFactor = min((size.width - 24) / w, (size.height - 24) / h)
        zoomMode = "fit-page"
        scaleChanged()
    }

    func setScale(_ scale: CGFloat) {
        pdfView.autoScales = false
        pdfView.scaleFactor = min(max(scale, pdfView.minScaleFactor), pdfView.maxScaleFactor)
        zoomMode = "custom"
        scaleChanged()
    }

    func zoomIn() { setScale(pdfView.scaleFactor * 1.2) }
    func zoomOut() { setScale(pdfView.scaleFactor / 1.2) }

    private func pageChanged() {
        guard let doc = pdfView.document, let page = pdfView.currentPage else { return }
        pageIndex = doc.index(for: page)
        scheduleSave()
    }

    private func scaleChanged() {
        if pdfView.autoScales && zoomMode != "fit-page" { zoomMode = "fit-width" }
        zoomLabel = zoomMode == "fit-width" ? "Fit Width" : zoomMode == "fit-page" ? "Fit Page"
            : "\(Int((pdfView.scaleFactor * 100).rounded()))%"
        scheduleSave()
    }

    private func scheduleSave() {
        guard state == .ready else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard let self, !Task.isCancelled else { return }
            try? self.store.setSetting("pdf.\(self.attachmentId).page", String(self.pageIndex))
            try? self.store.setSetting("pdf.\(self.attachmentId).zoom",
                                       self.zoomMode == "custom" ? String(format: "%.3f", Double(self.pdfView.scaleFactor)) : self.zoomMode)
        }
    }

    // MARK: find

    func find(_ query: String, backwards: Bool = false) {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard let doc = pdfView.document else { return }
        if q.isEmpty {
            matches = []; lastQuery = ""; matchCount = 0; matchIndex = -1
            pdfView.highlightedSelections = nil
            return
        }
        if q != lastQuery {
            lastQuery = q
            matches = doc.findString(q, withOptions: [.caseInsensitive, .diacriticInsensitive])
            for m in matches { m.color = .findHighlightColor.withAlphaComponent(0.45) }
            pdfView.highlightedSelections = matches
            matchCount = matches.count
            // Start at the first match on or after the page being read.
            matchIndex = matches.firstIndex { sel in sel.pages.contains { doc.index(for: $0) >= pageIndex } } ?? 0
            if backwards { matchIndex = (matchIndex - 1 + max(1, matches.count)) % max(1, matches.count) }
        } else if !matches.isEmpty {
            matchIndex = (matchIndex + (backwards ? -1 : 1) + matches.count) % matches.count
        }
        guard matches.indices.contains(matchIndex) else { return }
        let sel = matches[matchIndex]
        pdfView.setCurrentSelection(sel, animate: false)
        pdfView.go(to: sel)
    }

    // MARK: files

    private var fileName: String { Transfer.safeName(title, fallback: "Document") + ".pdf" }

    func saveCopy() {
        guard let data, let dest = Panels.save(title: "Save a copy of the original PDF", name: fileName, type: .pdf) else { return }
        do {
            try data.write(to: dest, options: .atomic)        // the original bytes, unchanged
            LibraryModel.shared?.show("Saved \(dest.lastPathComponent)")
        } catch {
            LibraryModel.shared?.show("Couldn't save: \(error.localizedDescription)", error: true)
        }
    }

    func openExternally() {
        guard let data else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Midgar", isDirectory: true)
        let url = dir.appendingPathComponent(fileName)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            NSWorkspace.shared.open(url)
        } catch {
            LibraryModel.shared?.show("Couldn't open: \(error.localizedDescription)", error: true)
        }
    }

    // MARK: PDFViewDelegate — web links open in the browser only when clicked; nothing else leaves the app

    nonisolated func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
        if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            Task { @MainActor in NSWorkspace.shared.open(url) }
        }
    }
}

// MARK: - Views

private struct PDFKitView: NSViewRepresentable {
    let view: PDFView
    func makeNSView(context: Context) -> PDFView { view }
    func updateNSView(_ nsView: PDFView, context: Context) {}
}

private struct ThumbnailsView: NSViewRepresentable {
    let view: PDFThumbnailView
    func makeNSView(context: Context) -> PDFThumbnailView { view }
    func updateNSView(_ nsView: PDFThumbnailView, context: Context) {}
}

struct PDFReaderView: View {
    @StateObject private var pdf: PDFController
    @State private var query = ""
    @State private var pageText = ""
    @State private var password = ""
    @State private var showOutline = false

    init(store: Store, attachmentId: String, title: String) {
        _pdf = StateObject(wrappedValue: PDFController(store: store, attachmentId: attachmentId, title: title))
    }

    var body: some View {
        VStack(spacing: 0) {
            if pdf.state == .ready { bar; Divider() }
            switch pdf.state {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed:
                VStack(spacing: 10) {
                    Image(systemName: "doc.questionmark").font(.system(size: 40, weight: .light)).foregroundStyle(.secondary)
                    Text("This PDF can't be opened").font(.title3.weight(.semibold))
                    if pdf.data != nil {
                        Text("It may be damaged. You can still save a copy of the file.").foregroundStyle(.secondary)
                        Button("Save a Copy…") { pdf.saveCopy() }
                    } else {
                        Text("It's missing from the library.").foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .locked:
                VStack(spacing: 12) {
                    Image(systemName: "lock.doc").font(.system(size: 40, weight: .light)).foregroundStyle(.secondary)
                    Text("This PDF is protected with a password").font(.title3.weight(.semibold))
                    HStack {
                        SecureField("Password", text: $password).frame(width: 220).onSubmit { pdf.unlock(password) }
                        Button("Unlock") { pdf.unlock(password) }.keyboardShortcut(.defaultAction)
                    }
                    if pdf.wrongPassword { Text("Wrong password").foregroundStyle(.red).font(.callout) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .ready:
                HStack(spacing: 0) {
                    if pdf.sidebarVisible {
                        sidebar.frame(width: 170)
                        Divider()
                    }
                    PDFKitView(view: pdf.pdfView)
                }
            }
        }
        .onChange(of: pdf.pageIndex) { pageText = String($0 + 1) }
        .onAppear { pageText = String(pdf.pageIndex + 1) }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            Picker("", selection: $showOutline) {
                Text("Pages").tag(false)
                Text("Outline").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(8)
            .disabled(pdf.outline.isEmpty)
            if showOutline && !pdf.outline.isEmpty {
                List(pdf.outline) { entry in
                    Button { pdf.go(to: entry) } label: {
                        Text(entry.title).lineLimit(2).padding(.leading, CGFloat(entry.depth) * 12)
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.sidebar)
            } else {
                ThumbnailsView(view: pdf.thumbnails)
            }
        }
        .background(.background)
    }

    private var bar: some View {
        HStack(spacing: 10) {
            Button { pdf.sidebarVisible.toggle() } label: { Image(systemName: "sidebar.left") }
                .help(pdf.sidebarVisible ? "Hide pages and outline" : "Show pages and outline")
            HStack(spacing: 4) {
                TextField("", text: $pageText)
                    .textFieldStyle(.roundedBorder).frame(width: 44).multilineTextAlignment(.center)
                    .onSubmit { pdf.goToPage(Int(pageText) ?? 1) }
                Text("of \(pdf.pageCount)").foregroundStyle(.secondary).monospacedDigit()
            }
            Divider().frame(height: 16)
            ControlGroup {
                Button { pdf.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }.help("Zoom Out")
                Menu(pdf.zoomLabel) {
                    Button("Fit Width") { pdf.fitWidth() }
                    Button("Fit Page") { pdf.fitPage() }
                    Button("Actual Size") { pdf.setScale(1) }
                }
                .help("Zoom")
                Button { pdf.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }.help("Zoom In")
            }
            .fixedSize()
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                TextField("Find in PDF", text: $query)
                    .textFieldStyle(.roundedBorder).frame(minWidth: 120, maxWidth: 200)
                    .onSubmit { pdf.find(query) }
                    .onChange(of: query) { if $0.isEmpty { pdf.find("") } }
                if pdf.matchCount > 0 || !query.isEmpty && pdf.matchIndex >= 0 {
                    Text(pdf.matchCount == 0 ? "No matches" : "\(pdf.matchIndex + 1) of \(pdf.matchCount)")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                }
                ControlGroup {
                    Button { pdf.find(query, backwards: true) } label: { Image(systemName: "chevron.left") }.help("Previous match")
                    Button { pdf.find(query) } label: { Image(systemName: "chevron.right") }.help("Next match")
                }
                .fixedSize()
                .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Menu {
                Button("Save a Copy…") { pdf.saveCopy() }
                Button("Open in Another App") { pdf.openExternally() }
            } label: { Image(systemName: "square.and.arrow.up") }
                .menuIndicator(.hidden).fixedSize()
                .help("Save the original file, or open it in your PDF app")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(.bar)
    }
}

/// An embedded PDF opened from its card, in its own window (keep it beside the chapter you're reading).
struct PDFWindowView: View {
    @EnvironmentObject var model: LibraryModel
    let attachmentId: String?

    var body: some View {
        if let id = attachmentId, let store = model.store {
            PDFReaderView(store: store, attachmentId: id, title: model.attachmentTitle(id))
                .navigationTitle(model.attachmentTitle(id))
        } else {
            Text("No PDF").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Previews for embed cards

/// First page of a PDF, rendered with PDFKit for the reader's embed cards (cached per run; main thread only,
/// like all other library access).
enum PDFPreview {
    private static var cache: [String: (png: Data?, pages: Int, locked: Bool)] = [:]

    static func info(_ id: String, store: Store) -> (png: Data?, pages: Int, locked: Bool)? {
        if let hit = cache[id] { return hit }
        guard let img = store.image(id), img.mime == Attachments.pdfMime else { return nil }
        guard let doc = PDFDocument(data: img.data) else { return (nil, 0, false) }
        var png: Data?
        if !doc.isLocked, let page = doc.page(at: 0) {
            let box = page.bounds(for: .cropBox)
            let rotated = page.rotation % 180 != 0
            let ratio = rotated ? box.width / max(1, box.height) : box.height / max(1, box.width)
            let thumb = page.thumbnail(of: NSSize(width: 480, height: 480 * ratio), for: .cropBox)
            if let tiff = thumb.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                png = rep.representation(using: .png, properties: [:])
            }
        }
        let entry = (png, doc.pageCount, doc.isLocked)
        if cache.count > 64 { cache.removeAll() }
        cache[id] = entry
        return entry
    }

    static func card(_ id: String, store: Store) -> Markdown.EmbedCard? {
        guard store.imageInfo(id)?.mime == Attachments.pdfMime else { return nil }
        let i = info(id, store: store)
        let caption: String
        if i?.locked == true {
            caption = "PDF (password protected) — open"
        } else if let n = i?.pages, n > 0 {
            caption = "PDF · \(n) page\(n == 1 ? "" : "s") — open"
        } else {
            caption = "PDF — open"
        }
        return Markdown.EmbedCard(previewSrc: i?.png == nil ? nil : "midgar-img://pdfpreview/\(id)",
                                  href: "midgar-pdf:\(id)", caption: caption)
    }
}

/// The document's own title, if it has a sensible one (used when importing).
enum PDFService {
    static func documentTitle(_ data: Data) -> String? {
        guard let doc = PDFDocument(data: data), !doc.isLocked,
              let t = (doc.documentAttributes?[PDFDocumentAttribute.titleAttribute.rawValue] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !t.isEmpty, t.lowercased() != "untitled", !t.lowercased().hasSuffix(".pdf") else { return nil }
        return t
    }
}
#endif
