#if os(macOS)
import AppKit
import MidgarCore
import SwiftUI
import UniformTypeIdentifiers

/// New / Edit Book sheet: cover, title, description.
struct BookSheet: View {
    @EnvironmentObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    let state: BookSheetState

    @State private var title = ""
    @State private var description = ""
    @State private var coverId: String?
    @State private var session = Set<String>()
    @FocusState private var titleFocused: Bool

    private var preview: Book {
        Book(id: "", title: title.isEmpty ? "New Book" : title, description: "", coverId: coverId,
             position: 0, updatedAt: 0, chapterCount: 0, infoCount: 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(state.book == nil ? "New Book" : "Edit Book").font(.title2.bold())
            HStack(alignment: .top, spacing: 22) {
                VStack(spacing: 10) {
                    CoverView(book: preview, width: 132, showTitle: true)
                    Button("Choose Cover…") { chooseCover() }
                    if coverId != nil {
                        Button("Remove Cover") { coverId = nil }.buttonStyle(.link)
                    }
                }
                Form {
                    TextField("Title", text: $title, prompt: Text("Book title"))
                        .focused($titleFocused)
                    LabeledContent("Description") {
                        TextEditor(text: $description)
                            .font(.body)
                            .frame(minHeight: 120)
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
                    }
                    Text("Optional — shown on the book's page.").font(.caption).foregroundStyle(.secondary)
                }
                .formStyle(.columns)
                .frame(width: 340)
            }
            HStack {
                Spacer()
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                Button(state.book == nil ? "Create" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .onAppear {
            title = state.book?.title ?? ""
            description = state.book?.description ?? ""
            coverId = state.book?.coverId
            titleFocused = true
        }
    }

    private func chooseCover() {
        guard let store = model.store,
              let url = Panels.open(title: "Choose Cover", types: [.image], multiple: false).first else { return }
        do {
            let (blob, mime) = try ImageService.prepare(Data(contentsOf: url), name: url.lastPathComponent, maxDim: 1200)
            let id = try store.addImage(mime: mime, data: blob)
            session.insert(id)
            coverId = id
        } catch {
            model.show("That file couldn't be read as a picture", error: true)
        }
    }

    private func save() {
        guard let store = model.store else { return }
        do {
            let book: Book
            if let existing = state.book {
                try store.updateBook(existing.id, title: title, description: description, coverId: coverId)
                book = try store.book(existing.id) ?? existing
            } else {
                book = try store.createBook(title: title, description: description, coverId: coverId)
            }
            try? store.discardPending(session)       // keeps whichever upload became the cover
            dismiss()
            model.bookSaved(book)
        } catch {
            model.show("Couldn't save the book: \(error.localizedDescription)", error: true)
        }
    }

    private func close() {
        try? model.store?.discardPending(session)
        dismiss()
    }
}
#endif
