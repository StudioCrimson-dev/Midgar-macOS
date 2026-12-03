#if os(macOS)
import AppKit
import MidgarCore
import SwiftUI
import WebKit

/// Builds the reading page. Pictures are referenced as `midgar-img://image/<id>` and served from the
/// library by `ImageSchemeHandler`, so nothing is ever fetched from the network.
enum ReaderPage {
    static let csp = "default-src 'none'; img-src midgar-img: data:; style-src 'unsafe-inline'; font-src 'none'"

    static func html(store: Store, eyebrow: String, title: String, body: String, prev: String?, next: String?,
                     zoom: Double, font: String) -> String {
        let content = body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "<p class=\"empty\">This chapter is empty.</p>"
            : Markdown.render(body, resolver: { id in store.imageInfo(id) == nil ? nil : "midgar-img://image/\(id)" },
                              embeds: { id in PDFPreview.card(id, store: store) })
        var pager = ""
        if prev != nil || next != nil {
            pager = "<nav class=\"pager\">"
            if let prev { pager += "<a class=\"prev\" href=\"midgar-nav://prev\"><small>Previous</small>\(Markdown.esc(prev))</a>" }
            if let next { pager += "<a class=\"next\" href=\"midgar-nav://next\"><small>Next</small>\(Markdown.esc(next))</a>" }
            pager += "</nav>"
        }
        return "<!doctype html><html><head><meta charset=\"utf-8\">"
            + "<meta http-equiv=\"Content-Security-Policy\" content=\"\(csp)\">"
            + "<style>\(css(zoom: zoom, font: font))</style></head><body><main>"
            + "<p class=\"eyebrow\">\(Markdown.esc(eyebrow))</p>"
            + "<h1 class=\"chapter-title\">\(Markdown.esc(title))</h1>"
            + content + pager + "</main></body></html>"
    }

    private static func hex(_ c: NSColor) -> String {
        guard let rgb = c.usingColorSpace(.sRGB) else { return "#0a84ff" }
        return String(format: "#%02x%02x%02x", Int(rgb.redComponent * 255), Int(rgb.greenComponent * 255), Int(rgb.blueComponent * 255))
    }

    static func css(zoom: Double, font: String) -> String {
        let accent = hex(NSColor.controlAccentColor)
        let family = font == "sans"
            ? "-apple-system, 'SF Pro Text', 'Helvetica Neue', sans-serif"
            : "'New York', 'Iowan Old Style', 'Charter', Georgia, serif"
        let size = String(format: "%.1f", 17 * zoom)
        return """
        :root { color-scheme: light dark; --fg: #1f1f24; --dim: #6e6e73; --rule: #e0e0e3; --code: #f2f2f5; --quote: #3a3a3f; }
        @media (prefers-color-scheme: dark) { :root { --fg: #ececee; --dim: #98989d; --rule: #3a3a3e; --code: #2a2a2e; --quote: #c7c7cc; } }
        html { font-size: \(size)px; }
        body { margin: 0; padding: 40px 36px 96px; background: transparent; color: var(--fg);
          font-family: \(family); line-height: 1.7; -webkit-font-smoothing: antialiased; hyphens: auto; }
        main { max-width: 38em; margin: 0 auto; }
        ::selection { background: \(accent)55; }
        .eyebrow { font: 600 .72rem -apple-system, sans-serif; letter-spacing: .14em; text-transform: uppercase;
          color: \(accent); margin: 0 0 .6rem; }
        h1.chapter-title { font-size: 2.3rem; line-height: 1.15; margin: 0 0 2.4rem; font-weight: 700;
          padding-bottom: 1.4rem; border-bottom: 1px solid var(--rule); }
        h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 2.2em 0 .7em; font-weight: 700; }
        h1 { font-size: 1.9rem; } h2 { font-size: 1.5rem; } h3 { font-size: 1.25rem; } h4, h5, h6 { font-size: 1.05rem; }
        p { margin: 0 0 1.1em; }
        a { color: \(accent); text-decoration-thickness: 1px; text-underline-offset: 3px; }
        blockquote { margin: 1.6em 0; padding: .1em 0 .1em 1.3em; border-left: 3px solid \(accent); color: var(--quote); font-style: italic; }
        hr { border: 0; text-align: center; margin: 2.6em 0; }
        hr::before { content: "\\2042"; color: var(--dim); font-size: 1.2rem; }
        code { font-family: 'SF Mono', Menlo, monospace; font-size: .86em; background: var(--code); padding: .12em .38em; border-radius: 5px; }
        pre { background: var(--code); padding: 1em 1.2em; border-radius: 8px; overflow-x: auto; line-height: 1.5; }
        pre code { background: none; padding: 0; }
        ul, ol { padding-left: 1.6em; margin: 0 0 1.1em; } li { margin: .25em 0; }
        img { display: block; max-width: 100%; height: auto; margin: 1.8em auto; border-radius: 8px; }
        .table-wrap { overflow-x: auto; margin: 1.6em 0; }
        table { border-collapse: collapse; width: 100%; font: .92em -apple-system, sans-serif; }
        th, td { border-bottom: 1px solid var(--rule); padding: .55em .8em; text-align: left; }
        th { font-weight: 600; }
        .img-note { display: inline-block; font: .8rem -apple-system, sans-serif; color: var(--dim);
          border: 1px dashed var(--rule); border-radius: 6px; padding: .3em .7em; }
        .empty { color: var(--dim); font-style: italic; }
        a.embed { display: block; width: fit-content; max-width: 100%; margin: 1.8em auto; padding: 14px 14px 10px;
          border: 1px solid var(--rule); border-radius: 12px; background: var(--code); text-decoration: none; color: inherit; }
        a.embed img { margin: 0 auto 10px; max-height: 380px; border-radius: 3px; box-shadow: 0 1px 4px rgba(0,0,0,.28); }
        .embed-caption { display: block; text-align: center; font: .82rem -apple-system, sans-serif; color: \(accent); }
        nav.pager { display: flex; justify-content: space-between; gap: 16px; margin-top: 4rem; padding-top: 1.4rem;
          border-top: 1px solid var(--rule); font: .9rem -apple-system, sans-serif; }
        nav.pager a { text-decoration: none; display: flex; flex-direction: column; max-width: 48%; }
        nav.pager a.next { margin-left: auto; text-align: right; }
        nav.pager small { color: var(--dim); font-size: .72rem; text-transform: uppercase; letter-spacing: .1em; }
        """
    }
}

/// Serves `midgar-img://image/<id>` from the library, and `midgar-img://pdfpreview/<id>` (the first page of
/// an embedded PDF, for its card).
final class ImageSchemeHandler: NSObject, WKURLSchemeHandler {
    private let store: Store?     // WebKit calls this on the main thread, like all other store access

    init(store: Store?) { self.store = store }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        if let url = task.request.url, url.host == "pdfpreview", let store,
           let png = PDFPreview.info(url.lastPathComponent, store: store)?.png {
            task.didReceive(URLResponse(url: url, mimeType: "image/png", expectedContentLength: png.count, textEncodingName: nil))
            task.didReceive(png)
            task.didFinish()
            return
        }
        guard let url = task.request.url, url.host == "image", let img = store?.image(url.lastPathComponent),
              img.mime != Attachments.pdfMime else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        task.didReceive(URLResponse(url: url, mimeType: img.mime, expectedContentLength: img.data.count, textEncodingName: nil))
        task.didReceive(img.data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

/// Locked-down WebKit view: no JavaScript, non-persistent data store, every network URL blocked by a
/// content rule, links open in the default browser only when clicked.
@MainActor
struct ReaderWebView: NSViewRepresentable {
    let html: String
    let model: LibraryModel
    var onPager: (String) -> Void = { _ in }

    private static let blockNetwork = """
        [{"trigger": {"url-filter": "^(https?|wss?|ftp|file):"}, "action": {"type": "block"}}]
        """

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML = ""
        var onPager: (String) -> Void = { _ in }
        var onOpenPDF: (String) -> Void = { _ in }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { decisionHandler(.cancel); return }
            if action.navigationType == .other && (url.absoluteString == "about:blank" || url.scheme == nil) {
                decisionHandler(.allow)        // our own loadHTMLString
                return
            }
            decisionHandler(.cancel)
            guard action.navigationType == .linkActivated else { return }
            if url.scheme == "midgar-pdf" {
                onOpenPDF(String(url.absoluteString.dropFirst("midgar-pdf:".count)))
            } else if url.scheme == "midgar-nav" {
                onPager(url.host ?? "")
            } else if ["http", "https", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "") {
                NSWorkspace.shared.open(url)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ReaderWebView.lastLoaded = Date()
        }
    }

    /// When any reader last finished loading (used by the CI smoke test).
    static var lastLoaded = Date.distantPast

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.setURLSchemeHandler(ImageSchemeHandler(store: model.store), forURLScheme: "midgar-img")
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.setValue(false, forKey: "drawsBackground")     // let the window background show through
        web.allowsMagnification = false
        web.allowsBackForwardNavigationGestures = false
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "midgar-block-network",
                                                                encodedContentRuleList: Self.blockNetwork) { list, _ in
            if let list { web.configuration.userContentController.add(list) }
        }
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.onPager = onPager
        context.coordinator.onOpenPDF = { [model] id in model.openPDF(id) }
        if context.coordinator.lastHTML != html {
            context.coordinator.lastHTML = html
            web.loadHTMLString(html, baseURL: nil)
        }
    }
}
#endif
