import Foundation

/// A small, dependency-free Markdown → HTML renderer. Its output is byte-for-byte identical to the
/// Arch Linux and Windows versions of Midgar (checked against a fixture made by the Arch app).
///
/// Safety model:
///  * all text is HTML-escaped — raw HTML in a chapter is shown, never rendered;
///  * link URLs are limited to http(s)/mailto/tel;
///  * images may only come from the local library (`img:<id>`) or inline `data:image/…` URIs.
///    Remote http(s) images are never loaded, so reading can't cause a network request.
public enum Markdown {
    /// Image id → URL to use in `<img src>` (or nil when the picture is missing).
    public typealias ImageResolver = (String) -> String?

    /// A non-picture attachment (e.g. a PDF) shown as a card that opens it.
    public struct EmbedCard {
        public var previewSrc: String?
        public var href: String
        public var caption: String
        public init(previewSrc: String?, href: String, caption: String) {
            self.previewSrc = previewSrc; self.href = href; self.caption = caption
        }
    }

    /// Image id → a card if the attachment isn't a picture (e.g. a PDF), else nil.
    public typealias EmbedResolver = (String) -> EmbedCard?

    public static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    public static func render(_ md: String?, resolver: ImageResolver? = nil, embeds: EmbedResolver? = nil) -> String {
        let text = (md ?? "").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{0}", with: "")
        let lines = text.components(separatedBy: "\n").map { line -> String in
            let tabs = line.prefix { $0 == "\t" }.count
            return tabs == 0 ? line : String(repeating: "    ", count: tabs) + line.dropFirst(tabs)
        }
        return Renderer(resolver: resolver, embeds: embeds).blocks(lines)
    }
}

// MARK: - Regex helpers (NSRegularExpression, UTF-16 based like the other ports' engines)

final class Re {
    let re: NSRegularExpression
    init(_ pattern: String, _ options: NSRegularExpression.Options = []) {
        re = try! NSRegularExpression(pattern: pattern, options: options)
    }

    private static func full(_ s: String) -> NSRange { NSRange(location: 0, length: (s as NSString).length) }

    /// Match anchored at the start of `s` (like Python's re.match).
    func match(_ s: String) -> Match? {
        re.firstMatch(in: s, options: .anchored, range: Re.full(s)).map { Match($0, s) }
    }

    func search(_ s: String) -> Match? { re.firstMatch(in: s, range: Re.full(s)).map { Match($0, s) } }

    func test(_ s: String) -> Bool { re.firstMatch(in: s, range: Re.full(s)) != nil }

    func sub(_ s: String, _ template: String) -> String {
        re.stringByReplacingMatches(in: s, range: Re.full(s), withTemplate: template)
    }

    func sub(_ s: String, count: Int = 0, _ fn: (Match) -> String) -> String {
        let ns = s as NSString
        var out = ""
        var last = 0
        var n = 0
        for m in re.matches(in: s, range: Re.full(s)) {
            if count > 0 && n >= count { break }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += fn(Match(m, s))
            last = m.range.location + m.range.length
            n += 1
        }
        return out + ns.substring(from: last)
    }

    struct Match {
        let result: NSTextCheckingResult
        let ns: NSString
        init(_ r: NSTextCheckingResult, _ s: String) { result = r; ns = s as NSString }
        subscript(_ i: Int) -> String {
            let r = result.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
        var end: Int { result.range.location + result.range.length }   // UTF-16 offset
        var start: Int { result.range.location }
    }
}

extension String {
    var utf16Count: Int { (self as NSString).length }
    func utf16Suffix(from offset: Int) -> String { (self as NSString).substring(from: offset) }
    /// Python's str.strip(): trims whitespace (including newlines).
    var stripped: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - Renderer

private let fenceRe = Re(#"^\s{0,3}(`{3,}|~{3,})([^`]*)$"#)
private let headingRe = Re(#"^\s{0,3}(#{1,6})[ \t]+(.*?)(?:[ \t]+#+)?[ \t]*$"#)
private let hrRe = Re(#"^\s{0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$"#)
private let quoteRe = Re(#"^\s{0,3}>"#)
private let itemRe = Re(#"^(\s*)([-*+]|\d{1,9}[.)])[ \t]+(.*)$"#)
private let sepCellRe = Re(#"^:?-+:?$"#)
private let firstPRe = Re(#"^<p>([\s\S]*?)</p>"#)
private let quotePrefixRe = Re(#"^\s{0,3}>[ \t]?"#)
private let langCleanRe = Re(#"[^\w+\-]"#)
private let markerRe = Re("\u{0}(\\d+)\u{0}")
private let codeSpanRe = Re(#"(`+)([\s\S]*?[^`])\1(?!`)"#)
private let escapeRe = Re(#"\\([\\`*_\{\}\[\]\(\)\#\+\-\.\!\~\|\>])"#)
private let urlRe = #"((?:[^()\s]|\([^()\s]*\))+)"#
private let titleRe = #"(?:\s+&quot;[\s\S]*?&quot;)?"#
private let imageRe = Re(#"!\[([^\]]*)\]\(\s*"# + urlRe + titleRe + #"\s*\)"#)
private let linkRe = Re(#"\[((?:[^\[\]]|\[[^\[\]]*\])+)\]\(\s*"# + urlRe + titleRe + #"\s*\)"#)
private let autoLinkRe = Re(#"&lt;((?:https?://|mailto:)\S*?)&gt;"#)
private let emphasis: [(Re, String)] = [
    (Re(#"\*\*\*(?=\S)([\s\S]*?\S)\*\*\*"#), "<strong><em>$1</em></strong>"),
    (Re(#"\*\*(?=\S)([\s\S]*?\S)\*\*"#), "<strong>$1</strong>"),
    (Re(#"\*(?=\S)([\s\S]*?\S)\*"#), "<em>$1</em>"),
    (Re(#"(^|[^\w])__(?=\S)([\s\S]*?\S)__(?!\w)"#), "$1<strong>$2</strong>"),
    (Re(#"(^|[^\w])_(?=\S)([\s\S]*?\S)_(?!\w)"#), "$1<em>$2</em>"),
    (Re(#"~~(?=\S)([\s\S]*?\S)~~"#), "<del>$1</del>"),
]
private let schemeRe = Re(#"^([a-z][a-z0-9+.\-]*):"#, .caseInsensitive)
private let ctrlRe = Re(#"[\x00-\x20\x7f]"#)
private let imgIdRe = Re(#"^img:([a-z0-9]+)$"#, .caseInsensitive)
private let dataImgRe = Re(#"^data:image/(png|jpe?g|gif|webp);base64,[a-z0-9+/=]+$"#, .caseInsensitive)

private func indent(_ line: String) -> Int { line.prefix { $0 == " " }.count }

private struct Renderer {
    let resolver: Markdown.ImageResolver?
    let embeds: Markdown.EmbedResolver?

    static func isBlockStart(_ line: String, inParagraph: Bool) -> Bool {
        if fenceRe.match(line) != nil || headingRe.match(line) != nil || hrRe.match(line) != nil
            || quoteRe.match(line) != nil { return true }
        guard let m = itemRe.match(line) else { return false }
        let marker = m[2]
        // Inside a paragraph only "1." may start a numbered list ("…back in\n1999. It was…" stays prose).
        return !inParagraph || !marker.first!.isNumber || Int(marker.dropLast()) == 1
    }

    static func splitRow(_ line: String) -> [String] {
        var s = line.stripped
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") && !s.hasSuffix("\\|") { s.removeLast() }
        return s.replacingOccurrences(of: "\\|", with: "\u{1}").components(separatedBy: "|")
            .map { $0.replacingOccurrences(of: "\u{1}", with: "|").stripped }
    }

    func blocks(_ lines: [String]) -> String {
        var out: [String] = []
        var i = 0
        let n = lines.count
        while i < n {
            let line = lines[i]
            if line.stripped.isEmpty { i += 1; continue }

            if let m = fenceRe.match(line) {
                let ch = m[1].first == "`" ? "`" : "~"
                let closer = Re(#"^\s{0,3}"# + NSRegularExpression.escapedPattern(for: ch) + "{\(m[1].count),}" + #"\s*$"#)
                let words = m[2].stripped.split(whereSeparator: { $0.isWhitespace })
                let lang = langCleanRe.sub(words.first.map(String.init) ?? "", "")
                var buf: [String] = []
                i += 1
                while i < n && closer.match(lines[i]) == nil { buf.append(lines[i]); i += 1 }
                i += 1
                let cls = lang.isEmpty ? "" : " class=\"lang-\(lang)\""
                out.append("<pre><code\(cls)>\(Markdown.esc(buf.joined(separator: "\n")))</code></pre>")
                continue
            }

            if let m = headingRe.match(line) {
                let lvl = m[1].count
                out.append("<h\(lvl)>\(inline(m[2]))</h\(lvl)>")
                i += 1
                continue
            }

            if hrRe.match(line) != nil { out.append("<hr>"); i += 1; continue }

            if quoteRe.match(line) != nil {
                var buf: [String] = []
                while i < n && quoteRe.match(lines[i]) != nil { buf.append(quotePrefixRe.sub(lines[i], "")); i += 1 }
                out.append("<blockquote>\(blocks(buf))</blockquote>")
                continue
            }

            if line.contains("|") && i + 1 < n && lines[i + 1].contains("|") && lines[i + 1].contains("-") {
                let head = Renderer.splitRow(line), sep = Renderer.splitRow(lines[i + 1])
                if head.count == sep.count && sep.allSatisfy({ sepCellRe.match($0) != nil }) {
                    let aligns = sep.map { c -> String in
                        if c.hasPrefix(":") && c.hasSuffix(":") { return "center" }
                        if c.hasSuffix(":") { return "right" }
                        if c.hasPrefix(":") { return "left" }
                        return ""
                    }
                    func cell(_ tag: String, _ text: String, _ a: String) -> String {
                        "<\(tag)\(a.isEmpty ? "" : " style=\"text-align:\(a)\"")>\(inline(text))</\(tag)>"
                    }
                    var rows: [[String]] = []
                    i += 2
                    while i < n && !lines[i].stripped.isEmpty && lines[i].contains("|") {
                        rows.append(Renderer.splitRow(lines[i])); i += 1
                    }
                    let thead = head.enumerated().map { cell("th", $1, aligns[$0]) }.joined()
                    let tbody = rows.map { r in
                        "<tr>" + (0..<head.count).map { cell("td", $0 < r.count ? r[$0] : "", aligns[$0]) }.joined() + "</tr>"
                    }.joined()
                    out.append("<div class=\"table-wrap\"><table><thead><tr>\(thead)</tr></thead>"
                               + "<tbody>\(tbody)</tbody></table></div>")
                    continue
                }
            }

            if let m = itemRe.match(line) {
                let base = m[1].count
                let ordered = m[2].first!.isNumber
                let start = ordered ? Int(m[2].dropLast()) ?? 1 : 1
                func sameList(_ lm: Re.Match?) -> Bool {
                    guard let lm else { return false }
                    return lm[1].count == base && lm[2].first!.isNumber == ordered
                }
                var items: [[String]] = []
                while i < n {
                    let l = lines[i]
                    let lm = itemRe.match(l)
                    if sameList(lm) && hrRe.match(l) == nil {
                        items.append([lm![3]]); i += 1; continue
                    }
                    if l.stripped.isEmpty {
                        var j = i
                        while j < n && lines[j].stripped.isEmpty { j += 1 }
                        if j < n && (indent(lines[j]) > base || sameList(itemRe.match(lines[j]))) {
                            for _ in i..<j { items[items.count - 1].append("") }
                            i = j
                            continue
                        }
                        break
                    }
                    if indent(l) > base {
                        items[items.count - 1].append(String(l.dropFirst(min(indent(l), base + 2))))
                        i += 1
                        continue
                    }
                    if !Renderer.isBlockStart(l, inParagraph: true) {
                        items[items.count - 1].append(l.stripped)   // lazy continuation
                        i += 1
                        continue
                    }
                    break
                }
                let tag = ordered ? "ol" : "ul"
                let startAttr = ordered && start != 1 ? " start=\"\(start)\"" : ""
                let lis = items.map { "<li>" + firstPRe.sub(blocks($0), count: 1) { $0[1] } + "</li>" }.joined()
                out.append("<\(tag)\(startAttr)>\(lis)</\(tag)>")
                continue
            }

            var para = [line.stripped]
            i += 1
            while i < n && !lines[i].stripped.isEmpty && !Renderer.isBlockStart(lines[i], inParagraph: true) {
                para.append(lines[i].stripped); i += 1
            }
            out.append("<p>\(inline(para.joined(separator: "\n")))</p>")
        }
        return out.joined(separator: "\n")
    }

    private func inline(_ raw: String) -> String {
        var stash: [String] = []
        func hold(_ html: String) -> String {
            stash.append(html)
            return "\u{0}\(stash.count - 1)\u{0}"
        }
        var s = codeSpanRe.sub(raw) { hold("<code>\(Markdown.esc($0[2].stripped))</code>") }
        s = escapeRe.sub(s) { hold(Markdown.esc($0[1])) }
        s = formatInline(Markdown.esc(s), &stash)
        var guardCount = 0
        while guardCount < 10 && markerRe.test(s) {
            s = markerRe.sub(s) { stash[Int($0[1])!] }
            guardCount += 1
        }
        return s.replacingOccurrences(of: "\n", with: "<br>\n")
    }

    private func formatInline(_ input: String, _ stash: inout [String]) -> String {
        func hold(_ html: String, _ stash: inout [String]) -> String {
            stash.append(html)
            return "\u{0}\(stash.count - 1)\u{0}"
        }
        var s = input
        var local = stash
        s = imageRe.sub(s) { hold(imageHTML($0[1], $0[2]), &local) }
        s = linkRe.sub(s) { m in
            let label = formatInline(m[1], &local)
            return hold(linkHTML(label, m[2]), &local)
        }
        s = autoLinkRe.sub(s) { hold(linkHTML($0[1], $0[1]), &local) }
        for (re, template) in emphasis { s = re.sub(s, template) }
        stash = local
        return s
    }

    private func safeURL(_ url: String, kind: String) -> String? {
        if url.contains("\u{0}") { return nil }
        let clean = ctrlRe.sub(url, "")
        guard let m = schemeRe.match(clean) else { return kind == "link" ? url : nil }
        let scheme = m[1].lowercased()
        if kind == "link" { return ["http", "https", "mailto", "tel"].contains(scheme) ? url : nil }
        if scheme == "img" { return imgIdRe.match(clean) != nil ? clean : nil }
        if scheme == "data" { return dataImgRe.match(clean) != nil ? clean : nil }
        if scheme == "http" || scheme == "https" { return "remote" }
        return nil
    }

    private func imageHTML(_ alt: String, _ url: String) -> String {
        guard var u = safeURL(url, kind: "image") else { return alt }
        if u == "remote" {
            return "<span class=\"img-note\" title=\"Remote images are never loaded\">Remote image not loaded"
                + (alt.isEmpty ? "" : ": " + alt) + "</span>"
        }
        if let stored = imgIdRe.match(u) {
            if let card = embeds?(stored[1]) {     // a PDF: preview card that opens the viewer
                return "<a class=\"embed\" href=\"\(Markdown.esc(card.href))\" title=\"Open\">"
                    + (card.previewSrc.map { "<img src=\"\($0)\" alt=\"\(alt)\">" } ?? "")
                    + "<span class=\"embed-caption\">\(Markdown.esc(card.caption))</span></a>"
            }
            guard let src = resolver?(stored[1]), !src.isEmpty else {
                return "<span class=\"img-note\">Missing image" + (alt.isEmpty ? "" : ": " + alt) + "</span>"
            }
            u = src
        }
        return "<img src=\"\(u)\" alt=\"\(alt)\">"
    }

    private func linkHTML(_ labelHTML: String, _ url: String) -> String {
        guard let u = safeURL(url, kind: "link") else { return labelHTML }
        return "<a href=\"\(u)\" title=\"\(u)\">\(labelHTML)</a>"
    }
}
