import Foundation

/// Platform-independent picture helpers. Decoding and downscaling happen in the app (ImageIO).
public enum Images {
    public static let extensions = ["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "heic", "tif", "tiff"]

    public static func mime(forName name: String) -> String? {
        switch (name as NSString).pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "bmp": return "image/bmp"
        case "heic": return "image/heic"
        case "tif", "tiff": return "image/tiff"
        default: return nil
        }
    }

    /// Identify a picture from its first bytes; nil if it isn't one we support.
    public static func sniff(_ data: Data) -> String? {
        let b = [UInt8](data.prefix(512))
        func at(_ i: Int, _ s: String) -> Bool {
            let u = Array(s.utf8)
            return b.count >= i + u.count && Array(b[i..<(i + u.count)]) == u
        }
        if b.count >= 8 && b[0] == 0x89 && at(1, "PNG") { return "image/png" }
        if b.count >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF { return "image/jpeg" }
        if at(0, "GIF8") { return "image/gif" }
        if at(0, "RIFF") && at(8, "WEBP") { return "image/webp" }
        if at(0, "BM") { return "image/bmp" }
        if at(4, "ftypheic") || at(4, "ftypheix") || at(4, "ftypmif1") { return "image/heic" }
        if at(0, "II*\u{0}") || at(0, "MM\u{0}*") { return "image/tiff" }
        let head = String(decoding: b, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF} \t\r\n"))
        if head.lowercased().hasPrefix("<svg") || (head.lowercased().hasPrefix("<?xml") && head.lowercased().contains("<svg")) {
            return "image/svg+xml"
        }
        return nil
    }

    public static func fileExtension(forMime mime: String) -> String {
        switch mime {
        case "image/jpeg": return ".jpg"
        case "image/png": return ".png"
        case "image/gif": return ".gif"
        case "image/webp": return ".webp"
        case "image/svg+xml": return ".svg"
        case "image/bmp": return ".bmp"
        case "image/heic": return ".heic"
        case "image/tiff": return ".tiff"
        case Attachments.pdfMime: return ".pdf"
        default: return ".bin"
        }
    }

    public static func dataURI(mime: String, data: Data) -> String { "data:\(mime);base64,\(data.base64EncodedString())" }

    /// Validation-only preparation (no resizing): accepts any recognisable picture unchanged.
    public static func passThrough(_ data: Data, _ name: String) throws -> (Data, String) {
        guard let mime = sniff(data) else { throw LibraryError("not a supported picture") }
        return (data, mime)
    }
}
