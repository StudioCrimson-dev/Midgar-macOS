import CSQLite
import Foundation

/// A user-presentable storage error.
public struct LibraryError: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct Book: Identifiable, Hashable {
    public let id: String
    public var title: String
    public var description: String
    public var coverId: String?
    public var position: Int
    public var updatedAt: Double
    public var chapterCount: Int
    public var infoCount: Int
    public var regularCount: Int { chapterCount - infoCount }

    public init(id: String, title: String, description: String, coverId: String?, position: Int,
                updatedAt: Double, chapterCount: Int, infoCount: Int) {
        self.id = id; self.title = title; self.description = description; self.coverId = coverId
        self.position = position; self.updatedAt = updatedAt; self.chapterCount = chapterCount; self.infoCount = infoCount
    }
}

public struct Chapter: Identifiable, Hashable {
    public let id: String
    public let bookId: String
    public var title: String
    public var content: String
    public var isInfo: Bool
    public var position: Int
    public var updatedAt: Double

    public init(id: String, bookId: String, title: String, content: String, isInfo: Bool, position: Int, updatedAt: Double) {
        self.id = id; self.bookId = bookId; self.title = title; self.content = content
        self.isInfo = isInfo; self.position = position; self.updatedAt = updatedAt
    }
}

public struct SearchHit: Identifiable, Hashable {
    public let kind: String           // "book" or "chapter"
    public let bookId: String
    public let bookTitle: String
    public let chapterId: String?
    public let title: String
    public let snippet: String
    public var id: String { kind + ":" + (chapterId ?? bookId) }
}

public struct LibraryStats: Equatable {
    public let books: Int, chapters: Int, images: Int
    public let bytes: Int64
}

// SQLite's SQLITE_TRANSIENT isn't importable as a macro.
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// SQLite-backed storage. The schema is identical to the Arch Linux and Windows versions of Midgar,
/// so a library, a backup or a Markdown export moves freely between all three apps.
///
/// Every change is a transaction on a WAL database with `synchronous=FULL`, so a crash or power loss
/// can never leave a half-written chapter. The file is created readable only by the current user.
/// Chapter text refers to pictures as `![alt](img:<id>)`; the bytes live in the `images` table.
public final class Store {
    public static let appMarker = "midgar"
    public static let schemaVersion = 1
    public static let imgRef = try! NSRegularExpression(pattern: "img:([A-Za-z0-9]+)")

    private static let schema = """
        CREATE TABLE IF NOT EXISTS meta (
            key   TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS images (
            id         TEXT PRIMARY KEY,
            mime       TEXT NOT NULL,
            data       BLOB NOT NULL,
            created_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS books (
            id          TEXT PRIMARY KEY,
            title       TEXT NOT NULL,
            description TEXT NOT NULL DEFAULT '',
            cover_id    TEXT,
            position    INTEGER NOT NULL,
            created_at  REAL NOT NULL,
            updated_at  REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS chapters (
            id         TEXT PRIMARY KEY,
            book_id    TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
            title      TEXT NOT NULL,
            content    TEXT NOT NULL DEFAULT '',
            is_info    INTEGER NOT NULL DEFAULT 0,
            position   INTEGER NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS chapters_by_book ON chapters(book_id, position);
        """

    public let path: URL
    /// Images added during an open editor/dialog session that saved text doesn't reference yet.
    /// Garbage collection never deletes these.
    public var pending = Set<String>()
    private var db: OpaquePointer?

    public init(path: URL) throws {
        self.path = path.standardizedFileURL
        let fm = FileManager.default
        let dir = self.path.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        if !fm.fileExists(atPath: self.path.path) {
            _ = fm.createFile(atPath: self.path.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: self.path.path)
        db = try Store.open(self.path, readOnly: false)
        do {
            try exec("PRAGMA journal_mode = WAL")
            try exec("PRAGMA synchronous = FULL")
            try migrate()
        } catch {
            throw LibraryError("Could not open the library at \(self.path.path): \(error.localizedDescription)")
        }
    }

    deinit { close() }

    public func close() {
        guard let db else { return }
        sqlite3_exec(db, "PRAGMA optimize", nil, nil, nil)
        sqlite3_close_v2(db)
        self.db = nil
    }

    // MARK: plumbing

    private static func open(_ url: URL, readOnly: Bool) throws -> OpaquePointer {
        var handle: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        let rc = sqlite3_open_v2(url.path, &handle, flags | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "error \(rc)"
            sqlite3_close_v2(handle)
            throw LibraryError("Could not open \(url.lastPathComponent): \(msg)")
        }
        sqlite3_busy_timeout(handle, 5000)
        sqlite3_exec(handle, "PRAGMA foreign_keys = ON", nil, nil, nil)
        return handle
    }

    private static func message(_ db: OpaquePointer?) -> String {
        db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
    }

    private func prepare(_ sql: String, _ args: [Any?], on handle: OpaquePointer? = nil) throws -> OpaquePointer {
        let h = handle ?? db
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(h, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LibraryError(Store.message(h))
        }
        for (i, arg) in args.enumerated() {
            let idx = Int32(i + 1)
            switch arg {
            case nil: sqlite3_bind_null(stmt, idx)
            case let v as String: sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT)
            case let v as Bool: sqlite3_bind_int64(stmt, idx, v ? 1 : 0)   // before Int: Bool bridges to NSNumber on macOS
            case let v as Int: sqlite3_bind_int64(stmt, idx, Int64(v))
            case let v as Int64: sqlite3_bind_int64(stmt, idx, v)
            case let v as Double: sqlite3_bind_double(stmt, idx, v)
            case let v as Data:
                _ = v.withUnsafeBytes { buf in
                    sqlite3_bind_blob(stmt, idx, buf.baseAddress ?? UnsafeRawPointer(bitPattern: 1), Int32(buf.count), SQLITE_TRANSIENT)
                }
            default:
                sqlite3_finalize(stmt)
                throw LibraryError("Unsupported value \(String(describing: arg))")
            }
        }
        return stmt
    }

    @discardableResult
    private func exec(_ sql: String, _ args: [Any?] = [], on handle: OpaquePointer? = nil) throws -> Int32 {
        let stmt = try prepare(sql, args, on: handle)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw LibraryError(Store.message(handle ?? db)) }
        return rc
    }

    private func query<T>(_ sql: String, _ args: [Any?] = [], on handle: OpaquePointer? = nil,
                          _ row: (Row) -> T) throws -> [T] {
        let stmt = try prepare(sql, args, on: handle)
        defer { sqlite3_finalize(stmt) }
        var out: [T] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw LibraryError(Store.message(handle ?? db)) }
            out.append(row(Row(stmt: stmt)))
        }
        return out
    }

    private func scalarString(_ sql: String, _ args: [Any?] = [], on handle: OpaquePointer? = nil) throws -> String? {
        try query(sql, args, on: handle) { $0.optString(0) }.first ?? nil
    }

    private func scalarInt(_ sql: String, _ args: [Any?] = []) throws -> Int {
        try query(sql, args) { $0.int(0) }.first ?? 0
    }

    struct Row {
        let stmt: OpaquePointer
        func string(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
        func optString(_ i: Int32) -> String? {
            sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : string(i)
        }
        func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(stmt, i)) }
        func double(_ i: Int32) -> Double { sqlite3_column_double(stmt, i) }
        func data(_ i: Int32) -> Data {
            let n = Int(sqlite3_column_bytes(stmt, i))
            guard n > 0, let p = sqlite3_column_blob(stmt, i) else { return Data() }
            return Data(bytes: p, count: n)
        }
    }

    private func transaction(_ body: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do {
            try body()
            try exec("COMMIT")
        } catch {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    private func migrate() throws {
        guard sqlite3_exec(db, Store.schema, nil, nil, nil) == SQLITE_OK else { throw LibraryError(Store.message(db)) }
        try transaction {
            if let v = try scalarString("SELECT value FROM meta WHERE key='schema_version'"),
               let n = Int(v), n > Store.schemaVersion {
                throw LibraryError("This library was created by a newer version of Midgar.")
            }
            try exec("INSERT OR REPLACE INTO meta VALUES ('app', ?)", [Store.appMarker])
            try exec("INSERT OR REPLACE INTO meta VALUES ('schema_version', ?)", [String(Store.schemaVersion)])
        }
    }

    public static func newId() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }

    public static func imageRefs(_ text: String?) -> Set<String> {
        guard let text, !text.isEmpty else { return [] }
        let ns = text as NSString
        return Set(imgRef.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range(at: 1)) })
    }

    private static func now() -> Double { Date().timeIntervalSince1970 }

    private static func clean(_ title: String, _ fallback: String) -> String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? fallback : t
    }

    // MARK: settings

    public func setting(_ key: String, default value: String? = nil) -> String? {
        (try? scalarString("SELECT value FROM meta WHERE key=?", ["pref." + key])) ?? value
    }

    public func setSetting(_ key: String, _ value: String) throws {
        try transaction { try exec("INSERT OR REPLACE INTO meta VALUES (?, ?)", ["pref." + key, value]) }
    }

    // MARK: books

    private static let bookSelect = """
        SELECT b.id, b.title, b.description, b.cover_id, b.position, b.updated_at,
               (SELECT COUNT(*) FROM chapters c WHERE c.book_id = b.id),
               (SELECT COUNT(*) FROM chapters c WHERE c.book_id = b.id AND c.is_info)
        FROM books b
        """

    private static func book(_ r: Row) -> Book {
        Book(id: r.string(0), title: r.string(1), description: r.string(2), coverId: r.optString(3),
             position: r.int(4), updatedAt: r.double(5), chapterCount: r.int(6), infoCount: r.int(7))
    }

    public func listBooks() throws -> [Book] {
        try query(Store.bookSelect + " ORDER BY b.position, b.created_at", [], Store.book)
    }

    public func book(_ id: String) throws -> Book? {
        try query(Store.bookSelect + " WHERE b.id = ?", [id], Store.book).first
    }

    @discardableResult
    public func createBook(title: String, description: String = "", coverId: String? = nil) throws -> Book {
        let id = Store.newId(), now = Store.now()
        try transaction {
            let pos = try scalarInt("SELECT COALESCE(MAX(position), -1) + 1 FROM books")
            try exec("INSERT INTO books VALUES (?,?,?,?,?,?,?)",
                     [id, Store.clean(title, "Untitled Book"),
                      description.trimmingCharacters(in: .whitespacesAndNewlines), coverId, pos, now, now])
        }
        if let coverId { pending.remove(coverId) }
        return try book(id)!
    }

    public func updateBook(_ id: String, title: String, description: String, coverId: String?) throws {
        try transaction {
            try exec("UPDATE books SET title=?, description=?, cover_id=?, updated_at=? WHERE id=?",
                     [Store.clean(title, "Untitled Book"),
                      description.trimmingCharacters(in: .whitespacesAndNewlines), coverId, Store.now(), id])
        }
        if let coverId { pending.remove(coverId) }
        try gcImages()
    }

    public func deleteBook(_ id: String) throws {
        try transaction { try exec("DELETE FROM books WHERE id=?", [id]) }
        try gcImages()
    }

    public func reorderBooks(_ ids: [String]) throws {
        try transaction {
            for (i, id) in ids.enumerated() { try exec("UPDATE books SET position=? WHERE id=?", [i, id]) }
        }
    }

    // MARK: chapters

    private static let chapterSelect = "SELECT id, book_id, title, content, is_info, position, updated_at FROM chapters"

    private static func chapter(_ r: Row) -> Chapter {
        Chapter(id: r.string(0), bookId: r.string(1), title: r.string(2), content: r.string(3),
                isInfo: r.int(4) != 0, position: r.int(5), updatedAt: r.double(6))
    }

    public func listChapters(_ bookId: String) throws -> [Chapter] {
        try query(Store.chapterSelect + " WHERE book_id=? ORDER BY position, created_at", [bookId], Store.chapter)
    }

    public func chapter(_ id: String) throws -> Chapter? {
        try query(Store.chapterSelect + " WHERE id=?", [id], Store.chapter).first
    }

    @discardableResult
    public func createChapter(bookId: String, title: String, content: String = "", isInfo: Bool = false) throws -> Chapter {
        let id = Store.newId(), now = Store.now()
        try transaction {
            let pos = try scalarInt("SELECT COALESCE(MAX(position), -1) + 1 FROM chapters WHERE book_id=?", [bookId])
            try exec("INSERT INTO chapters VALUES (?,?,?,?,?,?,?,?)",
                     [id, bookId, Store.clean(title, "Untitled Chapter"), content, isInfo, pos, now, now])
            try exec("UPDATE books SET updated_at=? WHERE id=?", [now, bookId])
        }
        pending.subtract(Store.imageRefs(content))
        return try chapter(id)!
    }

    public func updateChapter(_ id: String, title: String, content: String, isInfo: Bool) throws {
        let now = Store.now()
        try transaction {
            try exec("UPDATE chapters SET title=?, content=?, is_info=?, updated_at=? WHERE id=?",
                     [Store.clean(title, "Untitled Chapter"), content, isInfo, now, id])
            try exec("UPDATE books SET updated_at=? WHERE id=(SELECT book_id FROM chapters WHERE id=?)", [now, id])
        }
        pending.subtract(Store.imageRefs(content))
        try gcImages()
    }

    public func deleteChapter(_ id: String) throws {
        try transaction { try exec("DELETE FROM chapters WHERE id=?", [id]) }
        try gcImages()
    }

    public func reorderChapters(bookId: String, _ ids: [String]) throws {
        try transaction {
            for (i, id) in ids.enumerated() {
                try exec("UPDATE chapters SET position=? WHERE id=? AND book_id=?", [i, id, bookId])
            }
        }
    }

    // MARK: images

    @discardableResult
    public func addImage(mime: String, data: Data) throws -> String {
        let id = Store.newId()
        try transaction { try exec("INSERT INTO images VALUES (?,?,?,?)", [id, mime, data, Store.now()]) }
        pending.insert(id)
        return id
    }

    public func image(_ id: String) -> (mime: String, data: Data)? {
        (try? query("SELECT mime, data FROM images WHERE id=?", [id]) { ($0.string(0), $0.data(1)) })?.first
    }

    /// Mime type and size of a stored attachment without loading its bytes.
    public func imageInfo(_ id: String) -> (mime: String, size: Int)? {
        (try? query("SELECT mime, length(data) FROM images WHERE id=?", [id]) { ($0.string(0), $0.int(1)) })?.first
    }

    /// Forget uploads from a finished/cancelled session and delete them if nothing refers to them.
    public func discardPending(_ ids: some Sequence<String>) throws {
        pending.subtract(ids)
        try gcImages()
    }

    /// Delete images no saved chapter or cover refers to. Returns the number removed.
    @discardableResult
    public func gcImages() throws -> Int {
        var keep = pending
        for content in try query("SELECT content FROM chapters", [], { $0.string(0) }) {
            keep.formUnion(Store.imageRefs(content))
        }
        keep.formUnion(try query("SELECT cover_id FROM books WHERE cover_id IS NOT NULL", [], { $0.string(0) }))
        let doomed = try query("SELECT id FROM images", [], { $0.string(0) }).filter { !keep.contains($0) }
        if !doomed.isEmpty {
            try transaction { for id in doomed { try exec("DELETE FROM images WHERE id=?", [id]) } }
        }
        return doomed.count
    }

    // MARK: search

    private static func likePattern(_ q: String) -> String {
        "%" + q.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_") + "%"
    }

    static func plain(_ md: String) -> String {
        var s = md
        func sub(_ p: String, _ t: String) {
            s = (try! NSRegularExpression(pattern: p)).stringByReplacingMatches(
                in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: t)
        }
        sub(#"!\[([^\]]*)\]\([^)]*\)"#, "$1")
        sub(#"\[([^\]]*)\]\([^)]*\)"#, "$1")
        s = (try! NSRegularExpression(pattern: #"^\s*(?:[-*+]|\d+[.)])\s+"#, options: .anchorsMatchLines))
            .stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "")
        s = (try! NSRegularExpression(pattern: #"^\s*\|?[\s:|\-]*-{3,}[\s:|\-]*$"#, options: .anchorsMatchLines))
            .stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "")
        sub(#"[`*_~#>|]+"#, " ")
        sub(#"\s+"#, " ")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func snippet(_ text: String, _ query: String, width: Int = 120) -> String {
        let plain = Store.plain(text) as NSString
        let idx = plain.range(of: query, options: .caseInsensitive).location
        if idx == NSNotFound {
            return plain.length > width ? plain.substring(to: width) + "…" : plain as String
        }
        let start = max(0, idx - width / 3)
        let end = min(plain.length, start + width)
        return (start > 0 ? "…" : "") + plain.substring(with: NSRange(location: start, length: end - start))
            + (end < plain.length ? "…" : "")
    }

    public func search(_ query: String, limit: Int = 100) throws -> [SearchHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let pat = Store.likePattern(q)
        var hits = try self.query(
            "SELECT id, title, description FROM books WHERE title LIKE ?1 ESCAPE '\\' OR description LIKE ?1 ESCAPE '\\' "
                + "ORDER BY position LIMIT ?2", [pat, limit]) { r in
            SearchHit(kind: "book", bookId: r.string(0), bookTitle: r.string(1), chapterId: nil, title: r.string(1),
                      snippet: r.string(2).isEmpty ? "" : Store.snippet(r.string(2), q))
        }
        hits += try self.query(
            "SELECT c.id, c.title, c.content, b.id, b.title FROM chapters c JOIN books b ON b.id = c.book_id "
                + "WHERE c.title LIKE ?1 ESCAPE '\\' OR c.content LIKE ?1 ESCAPE '\\' "
                + "ORDER BY b.position, c.position LIMIT ?2", [pat, limit]) { r in
            SearchHit(kind: "chapter", bookId: r.string(3), bookTitle: r.string(4), chapterId: r.string(0),
                      title: r.string(1), snippet: Store.snippet(r.string(2), q))
        }
        return hits
    }

    // MARK: backup / restore

    private static func copyDatabase(from src: OpaquePointer?, to dst: OpaquePointer?) throws {
        guard let backup = sqlite3_backup_init(dst, "main", src, "main") else { throw LibraryError(message(dst)) }
        let rc = sqlite3_backup_step(backup, -1)
        sqlite3_backup_finish(backup)
        guard rc == SQLITE_DONE else { throw LibraryError(message(dst)) }
    }

    /// Write a consistent, self-contained copy of the library to `dest`.
    public func backup(to dest: URL) throws {
        let tmp = URL(fileURLWithPath: dest.path + ".part")
        try? FileManager.default.removeItem(at: tmp)
        _ = FileManager.default.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: 0o600])
        do {
            let out = try Store.open(tmp, readOnly: false)
            defer { sqlite3_close_v2(out) }
            try Store.copyDatabase(from: db, to: out)
            sqlite3_exec(out, "PRAGMA journal_mode = DELETE", nil, nil, nil)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
        guard rename(tmp.path, dest.path) == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            throw LibraryError("Could not write \(dest.lastPathComponent)")
        }
    }

    /// Throws unless `url` is an intact Midgar library.
    public static func validateBackup(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw LibraryError("That file could not be opened.") }
        let handle: OpaquePointer
        do { handle = try open(url, readOnly: true) } catch { throw LibraryError("That file could not be opened.") }
        defer { sqlite3_close_v2(handle) }
        func value(_ sql: String) -> String? {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else { return nil }
            return String(cString: text)
        }
        guard value("SELECT value FROM meta WHERE key='app'") == appMarker else {
            throw LibraryError("That file is not a Midgar library backup.")
        }
        guard let v = value("SELECT value FROM meta WHERE key='schema_version'"), let n = Int(v), n <= schemaVersion else {
            throw LibraryError("That backup was made by a newer version of Midgar.")
        }
        guard value("PRAGMA integrity_check") == "ok" else {
            throw LibraryError("That backup is damaged and cannot be restored.")
        }
    }

    /// Replace the whole library with the backup at `src`. The current library is saved to
    /// `safetyDir` first (if given) so a mistaken restore can be undone; returns that copy's URL.
    @discardableResult
    public func restore(from src: URL, safetyDir: URL? = nil) throws -> URL? {
        try Store.validateBackup(src)
        var safety: URL?
        if let safetyDir {
            try FileManager.default.createDirectory(at: safetyDir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyyMMdd-HHmmss"
            safety = safetyDir.appendingPathComponent("before-restore-\(f.string(from: Date())).db")
            try backup(to: safety!)
        }
        let source = try Store.open(src, readOnly: true)
        defer { sqlite3_close_v2(source) }
        try Store.copyDatabase(from: source, to: db)   // atomic page-level copy into the live database
        pending.removeAll()
        try exec("PRAGMA journal_mode = WAL")
        try exec("PRAGMA foreign_keys = ON")
        try migrate()
        return safety
    }

    /// Keep one automatic snapshot per day, pruning to the newest `keep`.
    @discardableResult
    public func snapshot(into dir: URL, keep: Int = 7) throws -> URL? {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let today = dir.appendingPathComponent("library-\(f.string(from: Date())).db")
        var made: URL?
        if !fm.fileExists(atPath: today.path) {
            try backup(to: today)
            made = today
        }
        let pattern = try NSRegularExpression(pattern: #"^library-\d{4}-\d{2}-\d{2}\.db$"#)
        let snaps = (try fm.contentsOfDirectory(atPath: dir.path)).filter {
            pattern.firstMatch(in: $0, range: NSRange(location: 0, length: ($0 as NSString).length)) != nil
        }.sorted()
        for old in snaps.dropLast(keep) { try? fm.removeItem(at: dir.appendingPathComponent(old)) }
        return made
    }

    public func stats() throws -> LibraryStats {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return LibraryStats(books: try scalarInt("SELECT COUNT(*) FROM books"),
                            chapters: try scalarInt("SELECT COUNT(*) FROM chapters"),
                            images: try scalarInt("SELECT COUNT(*) FROM images"), bytes: size)
    }
}
