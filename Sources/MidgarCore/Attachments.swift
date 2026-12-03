import Foundation

/// Non-picture attachments (currently PDFs), handled exactly like the Arch and Windows apps.
///
/// PDFs are stored byte-for-byte in the library's `images` table and referenced from chapter text like
/// pictures — `![Title](img:<id>)` — so the library format is unchanged. A chapter whose whole text is one
/// PDF embed is a *PDF chapter* and opens in the PDF viewer; an embed inside ordinary text shows as a
/// preview card in the reader.
public enum Attachments {
    public static let pdfMime = "application/pdf"

    private static let embedRe = Re(#"^\s*!\[[^\]\n]*\]\(img:([A-Za-z0-9]+)\)\s*$"#)

    /// True if the data looks like a PDF (the header may follow a little junk, as readers allow).
    public static func isPDF(_ data: Data) -> Bool {
        let head = data.prefix(1024)
        return head.range(of: Data("%PDF-".utf8)) != nil
    }

    /// If the chapter text is exactly one embed, the attachment id (the caller checks it's a PDF).
    public static func pdfChapterId(_ content: String?) -> String? {
        embedRe.match(content ?? "")?[1]
    }

    public static func embed(title: String, id: String) -> String {
        let safe = title.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
            .replacingOccurrences(of: "\n", with: " ").stripped
        return "![\(safe)](img:\(id))"
    }

    public static func title(fromFileName name: String) -> String {
        let stem = ((name as NSString).lastPathComponent as NSString).deletingPathExtension
        let t = Re("[-_]+").sub(stem, " ").stripped
        return t.isEmpty ? "Untitled PDF" : t
    }
}
