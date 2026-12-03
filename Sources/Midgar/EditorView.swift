#if os(macOS)
import AppKit
import MidgarCore
import SwiftUI
import UniformTypeIdentifiers

/// NSTextView that turns pasted or dropped pictures into library images.
final class MarkdownTextView: NSTextView {
    var onImageFiles: ([URL]) -> Void = { _ in }
    var onImageData: (Data) -> Void = { _ in }

    private static func imageURLs(_ pb: NSPasteboard) -> [URL] {
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { Images.mime(forName: $0.lastPathComponent) != nil || $0.pathExtension.lowercased() == "pdf" }
    }

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        let files = Self.imageURLs(pb)
        if !files.isEmpty { onImageFiles(files); return }
        if pb.string(forType: .string) == nil,
           let data = pb.data(forType: .png) ?? pb.data(forType: .tiff) {
            onImageData(data)
            return
        }
        pasteAsPlainText(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let files = Self.imageURLs(sender.draggingPasteboard)
        if !files.isEmpty {
            onImageFiles(files)
            return true
        }
        return super.performDragOperation(sender)
    }
}

@MainActor
struct MarkdownEditor: NSViewRepresentable {
    @ObservedObject var editor: EditorState
    let model: LibraryModel

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        let editor: EditorState
        init(editor: EditorState) { self.editor = editor }

        func textDidChange(_ note: Notification) {
            guard let tv = note.object as? NSTextView else { return }
            editor.text = tv.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(editor: editor) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let tv = MarkdownTextView(frame: .zero)
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = true
        scroll.documentView = tv

        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isContinuousSpellCheckingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false      // Markdown wants plain quotes
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 0, height: 14)
        tv.font = model.editorFont
        tv.textColor = .textColor
        tv.string = editor.text
        tv.registerForDraggedTypes([.fileURL])
        tv.onImageFiles = { urls in model.insertImages(urls) }
        tv.onImageData = { data in model.insertImageData(data) }
        editor.textView = tv
        DispatchQueue.main.async {
            tv.window?.makeFirstResponder(editor.title.isEmpty ? nil : tv)
            tv.setSelectedRange(NSRange(location: 0, length: 0))
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        if tv.string != editor.text { tv.string = editor.text }
        if tv.font != model.editorFont { tv.font = model.editorFont }
    }
}

extension LibraryModel {
    var editorFont: NSFont {
        store?.setting("editor.mono") == "1"
            ? NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
            : (NSFont(name: "New York", size: 16) ?? NSFont(name: "Georgia", size: 16) ?? .systemFont(ofSize: 16))
    }

    // MARK: formatting (all edits go through the text view, so they're undoable)

    private var tv: NSTextView? { editor?.textView }

    func wrapSelection(_ before: String, _ after: String, placeholder: String) {
        guard let tv, editor?.showPreview == false else { return }
        let sel = tv.selectedRange()
        let ns = tv.string as NSString
        let inner = sel.length > 0 ? ns.substring(with: sel) : placeholder
        tv.insertText(before + inner + after, replacementRange: sel)
        tv.setSelectedRange(NSRange(location: sel.location + (before as NSString).length, length: (inner as NSString).length))
        tv.window?.makeFirstResponder(tv)
    }

    func prefixLines(_ prefix: String) {
        guard let tv, editor?.showPreview == false else { return }
        let ns = tv.string as NSString
        let range = ns.lineRange(for: tv.selectedRange())
        var block = ns.substring(with: range)
        let trailingNewline = block.hasSuffix("\n")
        if trailingNewline { block.removeLast() }
        let strip = try! NSRegularExpression(pattern: #"^(#{1,6} |> |- |\d+\. )"#)
        let lines = block.components(separatedBy: "\n").map { line -> String in
            if line.hasPrefix(prefix) { return String(line.dropFirst(prefix.count)) }
            return prefix + strip.stringByReplacingMatches(in: line, range: NSRange(location: 0, length: (line as NSString).length), withTemplate: "")
        }
        let replacement = lines.joined(separator: "\n") + (trailingNewline ? "\n" : "")
        tv.insertText(replacement, replacementRange: range)
        tv.window?.makeFirstResponder(tv)
    }

    func insertBlock(_ block: String) {
        guard let tv, editor?.showPreview == false else { return }
        let sel = tv.selectedRange()
        let ns = tv.string as NSString
        let lead = sel.location == 0 || ns.substring(with: NSRange(location: sel.location - 1, length: 1)) == "\n" ? "" : "\n"
        tv.insertText("\(lead)\n\(block)\n\n", replacementRange: sel)
        tv.window?.makeFirstResponder(tv)
    }

    func insertLink() {
        guard let tv, editor?.showPreview == false else { return }
        let sel = tv.selectedRange()
        guard sel.length > 0 else { wrapSelection("[", "](https://)", placeholder: "link text"); return }
        let label = (tv.string as NSString).substring(with: sel)
        tv.insertText("[\(label)](https://)", replacementRange: sel)
        tv.setSelectedRange(NSRange(location: sel.location + (label as NSString).length + 3, length: 8))
        tv.window?.makeFirstResponder(tv)
    }

    func pickImages() {
        guard editor != nil else { return }
        let urls = Panels.open(title: "Insert Pictures or PDFs", types: [.image, .pdf], multiple: true)
        if !urls.isEmpty { insertImages(urls) }
    }

    func toggleMonospace() {
        try? store?.setSetting("editor.mono", store?.setting("editor.mono") == "1" ? "0" : "1")
        objectWillChange.send()
    }
}

struct EditorView: View {
    @EnvironmentObject var model: LibraryModel
    @ObservedObject var editor: EditorState
    @FocusState private var titleFocused: Bool

    private var wordCount: Int {
        let stripped = editor.text.replacingOccurrences(of: #"!\[[^\]]*\]\([^)]*\)"#, with: "", options: .regularExpression)
        return stripped.split { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "’" || $0 == "-") }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            if editor.showPreview {
                ReaderWebView(html: ReaderPage.html(store: model.store!, eyebrow: editor.isInfo ? "Information" : "Preview",
                                                    title: editor.title.isEmpty ? "Untitled Chapter" : editor.title,
                                                    body: editor.text, prev: nil, next: nil,
                                                    zoom: model.readerZoom, font: model.readerFont),
                              model: model)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Chapter title", text: $editor.title)
                        .textFieldStyle(.plain)
                        .font(.system(size: 26, weight: .bold))
                        .focused($titleFocused)
                        .onSubmit { editor.textView?.window?.makeFirstResponder(editor.textView) }
                    Toggle("Information chapter", isOn: $editor.isInfo)
                        .toggleStyle(.checkbox)
                        .help("Notes, glossaries, worldbuilding — listed and counted separately from story chapters")
                    Divider().padding(.top, 6)
                    MarkdownEditor(editor: editor, model: model)
                }
                .frame(maxWidth: 760)
                .padding(.horizontal, 32)
                .padding(.top, 20)
                .frame(maxWidth: .infinity)
            }
            Divider()
            HStack {
                if editor.isDirty {
                    Label("Unsaved changes", systemImage: "circle.fill")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(.orange)
                        .imageScale(.small)
                } else {
                    Text(model.selectedBook?.title ?? "").foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(plural(wordCount, "word"))  ·  \(plural(editor.text.count, "character"))")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .font(.caption)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
        .onAppear { if editor.chapterId == nil { titleFocused = true } }
        .toolbar {
            ToolbarItemGroup(placement: .principal) {
                Picker("Mode", selection: $editor.showPreview) {
                    Text("Write").tag(false)
                    Text("Preview").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 160)
                .help("Write / Preview (⇧⌘P)")
            }
            ToolbarItemGroup {
                ControlGroup {
                    Button { model.wrapSelection("**", "**", placeholder: "bold text") } label: { Image(systemName: "bold") }
                        .help("Bold (⌘B)")
                    Button { model.wrapSelection("*", "*", placeholder: "italic text") } label: { Image(systemName: "italic") }
                        .help("Italic (⌘I)")
                    Button { model.wrapSelection("~~", "~~", placeholder: "text") } label: { Image(systemName: "strikethrough") }
                        .help("Strikethrough")
                }
                Menu {
                    Button("Heading") { model.prefixLines("# ") }
                    Button("Subheading") { model.prefixLines("## ") }
                    Divider()
                    Button("Quote") { model.prefixLines("> ") }
                    Button("Bulleted List") { model.prefixLines("- ") }
                    Button("Numbered List") { model.prefixLines("1. ") }
                    Button("Scene Break") { model.insertBlock("---") }
                } label: { Image(systemName: "textformat") }
                    .help("Paragraph style")
                Button { model.insertLink() } label: { Image(systemName: "link") }.help("Link (⌘K)")
                Button { model.pickImages() } label: { Image(systemName: "photo.on.rectangle") }
                    .help("Insert pictures or PDFs (⇧⌘I) — you can also paste or drop them")
                Button("Done") { model.closeEditor() }.help("Close the editor (⎋)")
                Button("Save") { model.saveEditor() }
                    .buttonStyle(.borderedProminent)
                    .help("Save (⌘S)")
            }
        }
    }
}
#endif
