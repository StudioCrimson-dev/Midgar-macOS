#if os(macOS)
import AppKit
import MidgarCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        Diagnostics.log("launched")
        if SmokeTest.enabled { SmokeTest.run() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Never lose unsaved edits on quit. If the window is already gone there's nothing to return to,
    /// so only Save / Don't Save are offered.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = LibraryModel.shared else { return .terminateNow }
        let hasWindow = NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
        return model.confirmLeaveEditor(allowCancel: hasWindow) ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        LibraryModel.shared?.shutdown()
    }
}

@main
struct MidgarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = LibraryModel()

    var body: some Scene {
        Window("Midgar", id: "main") {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 860, minHeight: 540)
        }
        .defaultSize(width: 1260, height: 820)
        .commands { MidgarCommands(model: model) }

        // Embedded PDFs open in their own window, so they can sit beside the chapter.
        WindowGroup("PDF", id: "pdf", for: String.self) { $id in
            PDFWindowView(attachmentId: id)
                .environmentObject(model)
                .frame(minWidth: 520, minHeight: 420)
        }
        .defaultSize(width: 900, height: 1000)
    }
}

@MainActor
struct MidgarCommands: Commands {
    @ObservedObject var model: LibraryModel

    private var editing: Bool { model.editor != nil }
    private var hasBook: Bool { model.selectedBookId != nil }
    private var hasChapter: Bool { model.selectedChapterId != nil }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Book…") { model.newBook() }.keyboardShortcut("n")
            Button("New Chapter") { model.newChapter() }
                .keyboardShortcut("n", modifiers: [.command, .shift]).disabled(!hasBook)
            Divider()
            Button("Import Markdown into Book…") { model.importMarkdown() }
                .keyboardShortcut("i", modifiers: [.command, .option]).disabled(!hasBook)
            Button("Import PDFs into Book…") { model.importPDFs() }
                .keyboardShortcut("i", modifiers: [.command, .option, .shift]).disabled(!hasBook)
            Button("Import Books from Export…") { model.importZip() }
            Divider()
            Button("Export Book as Markdown…") {
                if let b = model.selectedBook { model.export(bookIds: [b.id], name: b.title) }
            }.disabled(!hasBook)
            Button("Export Library as Markdown…") { model.export(bookIds: nil, name: "Midgar Library") }
            Divider()
            Button("Back Up Library…") { model.backup() }.keyboardShortcut("b", modifiers: [.command, .shift])
            Button("Restore from Backup…") { model.restore() }
            Button("Show Library in Finder") { model.revealDataFolder() }
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { model.saveEditor() }.keyboardShortcut("s").disabled(!editing)
            Button("Close Editor") { model.closeEditor() }.keyboardShortcut(.escape, modifiers: []).disabled(!editing)
        }
        CommandMenu("Book") {
            Button("Edit Book Details…") { model.editBook() }.keyboardShortcut("d", modifiers: [.command, .option]).disabled(!hasBook)
            Button("Delete Book…") { model.deleteBook() }.disabled(!hasBook || editing)
            Divider()
            Button("Edit Chapter") { model.editChapter() }.keyboardShortcut("e").disabled(!hasChapter || editing)
            Button("Previous Chapter") { model.step(-1) }.keyboardShortcut(.upArrow, modifiers: [.command, .option]).disabled(editing)
            Button("Next Chapter") { model.step(1) }.keyboardShortcut(.downArrow, modifiers: [.command, .option]).disabled(editing)
            Button("Move Chapter Up") { model.moveCurrentChapter(-1) }.keyboardShortcut(.upArrow, modifiers: [.command, .control]).disabled(!hasChapter || editing)
            Button("Move Chapter Down") { model.moveCurrentChapter(1) }.keyboardShortcut(.downArrow, modifiers: [.command, .control]).disabled(!hasChapter || editing)
            Divider()
            Button("Delete Chapter…") { model.deleteChapter() }.disabled(!hasChapter || editing)
        }
        CommandMenu("Format") {
            Button("Bold") { model.wrapSelection("**", "**", placeholder: "bold text") }.keyboardShortcut("b").disabled(!editing)
            Button("Italic") { model.wrapSelection("*", "*", placeholder: "italic text") }.keyboardShortcut("i").disabled(!editing)
            Button("Strikethrough") { model.wrapSelection("~~", "~~", placeholder: "text") }.disabled(!editing)
            Divider()
            Button("Heading") { model.prefixLines("# ") }.keyboardShortcut("1", modifiers: [.command, .option]).disabled(!editing)
            Button("Subheading") { model.prefixLines("## ") }.keyboardShortcut("2", modifiers: [.command, .option]).disabled(!editing)
            Button("Quote") { model.prefixLines("> ") }.keyboardShortcut("'", modifiers: [.command]).disabled(!editing)
            Button("Bulleted List") { model.prefixLines("- ") }.disabled(!editing)
            Button("Numbered List") { model.prefixLines("1. ") }.disabled(!editing)
            Button("Scene Break") { model.insertBlock("---") }.disabled(!editing)
            Divider()
            Button("Link…") { model.insertLink() }.keyboardShortcut("k").disabled(!editing)
            Button("Insert Pictures or PDFs…") { model.pickImages() }.keyboardShortcut("i", modifiers: [.command, .shift]).disabled(!editing)
            Divider()
            Button(model.editor?.showPreview == true ? "Show Editor" : "Show Preview") { model.editor?.showPreview.toggle() }
                .keyboardShortcut("p", modifiers: [.command, .shift]).disabled(!editing)
            Button(model.store?.setting("editor.mono") == "1" ? "Use Proportional Font" : "Use Monospaced Font") { model.toggleMonospace() }
                .disabled(!editing)
        }
        CommandGroup(after: .toolbar) {
            Button("Larger Text") { model.setZoom(model.readerZoom + 0.1) }.keyboardShortcut("+")
            Button("Smaller Text") { model.setZoom(model.readerZoom - 0.1) }.keyboardShortcut("-")
            Button("Actual Size") { model.setZoom(1.0) }.keyboardShortcut("0")
            Picker("Reading Font", selection: Binding(get: { model.readerFont }, set: { model.setFont($0) })) {
                Text("Serif").tag("serif")
                Text("Sans Serif").tag("sans")
            }
            Divider()
        }
        CommandGroup(after: .textEditing) {
            Button("Search Library") { focusToolbarSearch() }.keyboardShortcut("f", modifiers: [.command, .option])
        }
    }

    private func focusToolbarSearch() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        for item in window.toolbar?.items ?? [] {
            if let field = item.view as? NSSearchField ?? item.view?.subviews.compactMap({ $0 as? NSSearchField }).first {
                window.makeFirstResponder(field)
                return
            }
            if let search = item as? NSSearchToolbarItem {
                window.makeFirstResponder(search.searchField)
                return
            }
        }
    }
}
#endif
