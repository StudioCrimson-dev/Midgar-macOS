#if os(macOS)
import AppKit
import ImageIO
import MidgarCore
import UniformTypeIdentifiers

/// A small local log (`~/Library/Application Support/Midgar/midgar.log`, rewritten each start) recording
/// start-up steps and errors, for bug reports. It never leaves the Mac.
enum Diagnostics {
    private static let lock = NSLock()
    private static var url: URL { AppPaths.dataDir.appendingPathComponent("midgar.log") }

    static func start() {
        try? FileManager.default.createDirectory(at: AppPaths.dataDir, withIntermediateDirectories: true)
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        try? "Midgar \(v) — \(Date())\nmacOS \(os)\n".write(to: url, atomically: true, encoding: .utf8)
    }

    static func log(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        let line = "\(f.string(from: Date())) \(message)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(Data(line.utf8))
            try? h.close()
        }
    }
}

enum SaveChoice { case save, discard, cancel }

/// Native alerts (app-modal, so they work from any code path, including quitting).
@MainActor
enum Alerts {
    static func confirm(_ title: String, _ message: String, action: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.alertStyle = .warning
        let ok = a.addButton(withTitle: action)
        ok.hasDestructiveAction = true
        a.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        return a.runModal() == .alertFirstButtonReturn
    }

    static func saveChanges(_ name: String, allowCancel: Bool) -> SaveChoice {
        let a = NSAlert()
        a.messageText = "Do you want to save the changes you made to \(name)?"
        a.informativeText = "Your changes will be lost if you don't save them."
        a.addButton(withTitle: "Save")
        let discard = a.addButton(withTitle: "Don't Save")
        discard.hasDestructiveAction = true
        if allowCancel { a.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}" }
        switch a.runModal() {
        case .alertFirstButtonReturn: return .save
        case .alertSecondButtonReturn: return .discard
        default: return .cancel
        }
    }
}

@MainActor
enum Panels {
    static func open(title: String, types: [UTType], multiple: Bool) -> [URL] {
        let p = NSOpenPanel()
        p.message = title
        p.prompt = "Choose"
        p.allowedContentTypes = types
        p.allowsMultipleSelection = multiple
        p.canChooseDirectories = false
        return p.runModal() == .OK ? p.urls : []
    }

    static func save(title: String, name: String, type: UTType) -> URL? {
        let p = NSSavePanel()
        p.message = title
        p.nameFieldStringValue = name
        p.allowedContentTypes = [type]
        p.canCreateDirectories = true
        return p.runModal() == .OK ? p.url : nil
    }
}

/// Picture validation and downscaling with ImageIO. HEIC/TIFF/BMP are converted to JPEG/PNG so the
/// library stays readable by the Windows and Arch apps.
enum ImageService {
    static func prepare(_ data: Data, name: String, maxDim: Int = 1600) throws -> (Data, String) {
        let sniffed = Images.sniff(data)
        if let s = sniffed, s == "image/gif" || s == "image/svg+xml" { return (data, s) }
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else {
            throw LibraryError("not a supported picture")
        }
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let hasAlpha = props[kCGImagePropertyHasAlpha] as? Bool ?? false
        let portable = ["image/png", "image/jpeg", "image/webp"].contains(sniffed ?? "")
        if portable && max(w, h) <= maxDim && data.count < 800_000 { return (data, sniffed!) }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, min(maxDim, max(w, h))),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            throw LibraryError("not a supported picture")
        }
        let out = NSMutableData()
        let type = (hasAlpha ? UTType.png : UTType.jpeg).identifier as CFString
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, type, 1, nil) else {
            throw LibraryError("couldn't encode picture")
        }
        let props2: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.86]
        CGImageDestinationAddImage(dest, image, hasAlpha ? nil : props2 as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw LibraryError("couldn't encode picture") }
        let mime = hasAlpha ? "image/png" : "image/jpeg"
        if !portable || out.length < data.count { return (out as Data, mime) }
        return (data, sniffed!)
    }

    /// A solid-colour PNG (seeds the CI smoke test).
    static func solidPNG(width: Int, height: Int, red: CGFloat, green: CGFloat, blue: CGFloat) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(red: red, green: green, blue: blue, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }
}
#endif
