#if os(macOS)
import AppKit
import MidgarCore
import SwiftUI

/// Books | Chapters | Reader (or editor), with library search in the toolbar.
struct RootView: View {
    @EnvironmentObject var model: LibraryModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let error = model.loadError {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 40)).foregroundStyle(.secondary)
                Text("Library Unavailable").font(.title2.bold())
                Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled)
            }
            .padding(40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            NavigationSplitView(columnVisibility: $model.columnVisibility) {
                BooksSidebar()
                    .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 340)
            } content: {
                ChapterColumn()
                    .navigationSplitViewColumnWidth(min: 200, ideal: 260, max: 360)
            } detail: {
                DetailView()
            }
            .searchable(text: $model.searchText, placement: .sidebar, prompt: "Search books and chapters")
            .sheet(item: $model.bookSheet) { state in BookSheet(state: state).environmentObject(model) }
            .overlay(alignment: .bottom) { BannerView() }
            .navigationTitle(model.editor.map { $0.title.isEmpty ? "New Chapter" : $0.title } ?? model.selectedBook?.title ?? "Midgar")
            .navigationSubtitle(model.editor?.isDirty == true ? "Edited" : "")
            .onAppear { model.openPDFWindow = { openWindow(id: "pdf", value: $0) } }
        }
    }
}

// MARK: - Covers

struct CoverView: View {
    @EnvironmentObject var model: LibraryModel
    let book: Book
    var width: CGFloat = 40
    var showTitle = false

    private var initials: String {
        let words = book.title.split(separator: " ").filter { $0.first?.isLetter == true || $0.first?.isNumber == true }
        let s = words.prefix(2).compactMap(\.first).map(String.init).joined()
        return (s.isEmpty ? String(book.title.prefix(1)) : s).uppercased()
    }

    var body: some View {
        let height = width * 1.5
        Group {
            if let image = model.cover(book.coverId) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    LinearGradient(colors: [Color.accentColor, Color.accentColor.opacity(0.55)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    VStack(spacing: width * 0.05) {
                        Text(initials).font(.system(size: width * 0.24, weight: .heavy)).foregroundStyle(.white)
                        if showTitle {
                            Text(book.title).font(.system(size: max(10, width * 0.085), weight: .semibold))
                                .foregroundStyle(.white.opacity(0.9)).multilineTextAlignment(.center).lineLimit(3)
                                .padding(.horizontal, width * 0.08)
                        }
                    }
                }
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: max(3, width * 0.05), style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: max(3, width * 0.05), style: .continuous).strokeBorder(.separator))
        .shadow(color: .black.opacity(width > 60 ? 0.18 : 0), radius: 8, y: 4)
    }
}

// MARK: - Sidebar: books, or search results while searching

struct BooksSidebar: View {
    @EnvironmentObject var model: LibraryModel

    var body: some View {
        Group {
            if !model.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                List {
                    if model.searchHits.isEmpty {
                        Text("No results").foregroundStyle(.secondary)
                    }
                    ForEach(model.searchHits) { hit in
                        Button { model.open(hit) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Label(hit.title, systemImage: hit.kind == "book" ? "book.closed" : "doc.text")
                                    .font(.body.weight(.medium)).lineLimit(1)
                                Text(hit.kind == "book" ? hit.snippet : "\(hit.bookTitle) — \(hit.snippet)")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            .padding(.vertical, 2)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                List(selection: Binding(get: { model.selectedBookId }, set: { model.selectBook($0) })) {
                    Section("Library") {
                        ForEach(model.books) { book in
                            HStack(spacing: 10) {
                                CoverView(book: book, width: 30)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(book.title).lineLimit(1)
                                    Text(countsLabel(book)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 3)
                            .tag(book.id)
                            .contextMenu {
                                Button("Edit Details…") { model.editBook(book.id) }
                                Button("Export as Markdown…") { model.export(bookIds: [book.id], name: book.title) }
                                Divider()
                                Button("Delete Book…", role: .destructive) { model.deleteBook(book.id) }
                            }
                        }
                        .onMove { model.moveBooks(from: $0, to: $1) }
                    }
                }
                .overlay {
                    if model.books.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "books.vertical").font(.system(size: 34)).foregroundStyle(.tertiary)
                            Text("No books yet").foregroundStyle(.secondary)
                            Button("New Book") { model.newBook() }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .toolbar {
            ToolbarItem {
                Button { model.newBook() } label: { Label("New Book", systemImage: "plus") }
                    .help("New Book (⌘N)")
            }
        }
    }
}

// MARK: - Chapters

struct ChapterColumn: View {
    @EnvironmentObject var model: LibraryModel

    var body: some View {
        Group {
            if let book = model.selectedBook {
                List(selection: Binding(get: { model.selectedChapterId }, set: { model.selectChapter($0) })) {
                    ForEach(model.chapters) { chapter in
                        HStack(spacing: 8) {
                            Text(model.chapterNumber(chapter).map { String($0) } ?? "·")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .frame(width: 22, alignment: .trailing)
                            Text(chapter.title).lineLimit(1)
                            Spacer(minLength: 4)
                            if model.pdfId(of: chapter) != nil {
                                Text("PDF").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Capsule().fill(Color.red.opacity(0.8)))
                                    .help("PDF document")
                            }
                            if chapter.isInfo {
                                Text("INFO").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Capsule().fill(Color.accentColor))
                                    .help("Information chapter")
                            }
                        }
                        .padding(.vertical, 2)
                        .tag(chapter.id)
                        .contextMenu {
                            Button("Edit") { model.selectChapter(chapter.id); model.editChapter() }
                            Divider()
                            Button("Delete Chapter…", role: .destructive) { model.deleteChapter(chapter.id) }
                        }
                    }
                    .onMove { model.moveChapters(from: $0, to: $1) }
                }
                .overlay {
                    if model.chapters.isEmpty {
                        VStack(spacing: 10) {
                            Text("No chapters").foregroundStyle(.secondary)
                            Button("New Chapter") { model.newChapter() }
                        }
                    }
                }
                .navigationTitle(book.title)
                .toolbar {
                    ToolbarItem {
                        Button { model.newChapter() } label: { Label("New Chapter", systemImage: "square.and.pencil") }
                            .help("New Chapter (⇧⌘N)")
                    }
                }
            } else {
                Text("Select a book").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

// MARK: - Detail: editor, reader, book overview or welcome

struct DetailView: View {
    @EnvironmentObject var model: LibraryModel

    var body: some View {
        if let editor = model.editor {
            EditorView(editor: editor)
        } else if let book = model.selectedBook, let chapter = model.selectedChapter, let idx = model.chapterIndex,
                  let store = model.store, let pdfId = model.pdfId(of: chapter) {
            PDFReaderView(store: store, attachmentId: pdfId, title: chapter.title)
                .id(pdfId)
                .toolbar {
                    ToolbarItemGroup {
                        ControlGroup {
                            Button { model.step(-1) } label: { Image(systemName: "chevron.up") }
                                .disabled(idx == 0).help("Previous Chapter (⌥⌘↑)")
                            Button { model.step(1) } label: { Image(systemName: "chevron.down") }
                                .disabled(idx + 1 >= model.chapters.count).help("Next Chapter (⌥⌘↓)")
                        }
                        Button { model.editChapter() } label: { Label("Edit", systemImage: "pencil") }
                            .help("Edit Chapter (⌘E) — rename it, or add notes around the PDF")
                    }
                }
                .navigationSubtitle(book.title + " · PDF")
        } else if let book = model.selectedBook, let chapter = model.selectedChapter, let idx = model.chapterIndex,
                  let store = model.store {
            let chapters = model.chapters
            ReaderWebView(html: ReaderPage.html(store: store, eyebrow: model.eyebrow(for: chapter), title: chapter.title,
                                                body: chapter.content,
                                                prev: idx > 0 ? chapters[idx - 1].title : nil,
                                                next: idx + 1 < chapters.count ? chapters[idx + 1].title : nil,
                                                zoom: model.readerZoom, font: model.readerFont),
                          model: model, onPager: { model.step($0 == "prev" ? -1 : 1) })
                .toolbar {
                    ToolbarItemGroup {
                        ControlGroup {
                            Button { model.step(-1) } label: { Image(systemName: "chevron.up") }
                                .disabled(idx == 0).help("Previous Chapter (⌥⌘↑)")
                            Button { model.step(1) } label: { Image(systemName: "chevron.down") }
                                .disabled(idx + 1 >= chapters.count).help("Next Chapter (⌥⌘↓)")
                        }
                        Menu {
                            Picker("Font", selection: Binding(get: { model.readerFont }, set: { model.setFont($0) })) {
                                Text("Serif").tag("serif")
                                Text("Sans Serif").tag("sans")
                            }
                            .pickerStyle(.inline)
                            Divider()
                            Button("Larger Text") { model.setZoom(model.readerZoom + 0.1) }
                            Button("Smaller Text") { model.setZoom(model.readerZoom - 0.1) }
                            Button("Actual Size") { model.setZoom(1.0) }
                        } label: { Image(systemName: "textformat.size") }
                            .help("Reading options")
                        Button { model.editChapter() } label: { Label("Edit", systemImage: "pencil") }
                            .help("Edit Chapter (⌘E)")
                    }
                }
                .navigationSubtitle(book.title)
        } else if let book = model.selectedBook {
            BookOverview(book: book)
        } else {
            VStack(spacing: 14) {
                Image(systemName: "books.vertical").font(.system(size: 52, weight: .light)).foregroundStyle(.tertiary)
                Text(model.books.isEmpty ? "Your library is empty" : "Choose a book").font(.title2.weight(.semibold))
                Text(model.books.isEmpty ? "Create a book to start writing. Everything stays on this Mac."
                                         : "Pick a book from the sidebar to read or write.")
                    .foregroundStyle(.secondary)
                if model.books.isEmpty {
                    Button("New Book") { model.newBook() }.buttonStyle(.borderedProminent).controlSize(.large)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct BookOverview: View {
    @EnvironmentObject var model: LibraryModel
    let book: Book

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(book.title).font(.largeTitle.bold()).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Text(countsLabel(book)).foregroundStyle(.secondary)
            if !book.description.isEmpty {
                Text(book.description).font(.title3).foregroundStyle(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 520, alignment: .leading)
            }
            HStack(spacing: 8) {
                Button("New Chapter") { model.newChapter() }.buttonStyle(.borderedProminent)
                Button("Import Markdown…") { model.importMarkdown() }
                Button("Import PDFs…") { model.importPDFs() }
                Button("Edit Details…") { model.editBook() }
            }
            .fixedSize()                      // never truncate the button labels
            .padding(.top, 8)
            if !model.chapters.isEmpty {
                Text("Pick a chapter to start reading.").foregroundStyle(.secondary).padding(.top, 4)
            }
        }
    }

    var body: some View {
        ScrollView {
            // Side by side when there's room; cover above the details in a narrow window.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 32) {
                    CoverView(book: book, width: 170, showTitle: true)
                    details.frame(minWidth: 380, alignment: .leading)
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 24) {
                    CoverView(book: book, width: 150, showTitle: true)
                    details
                }
            }
            .padding(40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct BannerView: View {
    @EnvironmentObject var model: LibraryModel

    var body: some View {
        if let banner = model.banner {
            Label(banner.text, systemImage: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(banner.isError ? Color.orange : Color.primary)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.separator))
                .shadow(radius: 8, y: 2)
                .padding(.bottom, 24)
                .onTapGesture { model.banner = nil }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(banner.id)
        }
    }
}
#endif
