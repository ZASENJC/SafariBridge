// Port of the SQLite mapping in safari_sync.py. Never open Chrome for writing.
import Foundation
import SQLite3

struct Visit: Equatable, Codable {
    let id: Int64
    let url: String
    let title: String
    let time: Double  // seconds since 2001-01-01 UTC
    var key: String { sha(Data("\(id)|\(time.bitPattern)|\(url)".utf8)) }
    var web: Bool {
        guard time.isFinite, time > -978_307_200, time < 1e11,
            url.hasPrefix("https://") || url.hasPrefix("http://"),
            !url.utf8.contains(0), let u = URL(string: url),
            u.host?.isEmpty == false
        else { return false }
        return true
    }
}
let chromeEpoch: Int64 = 12_622_780_800_000_000
let chromeSQL = """
    SELECT v.id,u.url,COALESCE(NULLIF(u.title,''),u.url),v.visit_time
    FROM visits v JOIN urls u ON v.url=u.id
    """
let safariSQL = """
    SELECT v.id,u.url,COALESCE(v.title,''),v.visit_time,v.load_successful
    FROM history_visits v JOIN history_items u ON v.history_item=u.id
    """

func chromeVisits(_ db: DB, since id: Int64, limit: Int = -1, _ work: (Visit) throws -> Void) throws {
    let s = try db.stmt(chromeSQL + " WHERE v.id > ? ORDER BY v.id LIMIT ?")
    try s.bind([.i(id), .i(Int64(limit))])
    while try s.next() {
        let (micros, overflow) = s.i(3).subtractingReportingOverflow(chromeEpoch)
        let time = overflow ? -Double.infinity : Double(micros) / 1_000_000
        try work(Visit(id: s.i(0), url: s.s(1), title: s.s(2), time: time))
    }
}
func safariVisit(_ s: Statement) -> Visit {
    Visit(id: s.i(0), url: s.s(1), title: s.s(2), time: s.d(3))
}
func lastID(_ db: DB, chrome: Bool) throws -> Int64 {
    try db.int(
        chrome ? "SELECT COALESCE(MAX(id),0) FROM visits" : "SELECT COALESCE(MAX(id),0) FROM history_visits")
}
func historySchema(_ db: DB) throws {
    let required = [
        "history_items": [
            "id", "url", "visit_count", "daily_visit_counts", "should_recompute_derived_visit_counts",
            "visit_count_score", "status_code",
        ],
        "history_visits": [
            "id", "history_item", "visit_time", "title", "load_successful", "http_non_get", "synthesized",
            "origin", "generation", "attributes", "score",
        ],
        "metadata": ["key", "value"],
    ]
    for (table, fields) in required {
        let names = Set(try db.strings("SELECT name FROM pragma_table_info('\(table)')"))
        guard names.isSuperset(of: fields) else { throw Problem("Safari 数据库版本不兼容（\(table)），未覆盖") }
    }
}
final class HistoryWriter {
    let db: DB
    let addItem: Statement
    let getItem: Statement
    let getVisit: Statement
    let addVisit: Statement
    let update: Statement
    var generation: Int64
    init(_ db: DB) throws {
        self.db = db
        generation = try db.int(
            "SELECT COALESCE((SELECT CAST(value AS INTEGER) FROM metadata WHERE key='current_generation'),0)")
        guard generation >= 0 && generation < Int64.max - 100_000_000 else { throw Problem("Safari 历史版本异常") }
        addItem = try db.stmt(
            """
            INSERT OR IGNORE INTO history_items
            (url,visit_count,daily_visit_counts,should_recompute_derived_visit_counts,visit_count_score,status_code)
            VALUES (?,0,X'',1,0,0)
            """)
        getItem = try db.stmt("SELECT id FROM history_items WHERE url=?")
        getVisit = try db.stmt(
            "SELECT 1 FROM history_visits WHERE history_item=? AND visit_time BETWEEN ? AND ? LIMIT 1")
        addVisit = try db.stmt(
            """
            INSERT INTO history_visits
            (history_item,visit_time,title,load_successful,http_non_get,synthesized,origin,generation,attributes,score)
            VALUES (?,?,?,1,0,0,1,?,0,0)
            """)
        update = try db.stmt(
            "UPDATE history_items SET visit_count=visit_count+1,should_recompute_derived_visit_counts=1 WHERE id=?"
        )
    }
    @discardableResult
    func insert(_ v: Visit, dedupe: Bool) throws -> Bool {
        try addItem.run([.s(v.url)])
        try getItem.bind([.s(v.url)])
        guard try getItem.next() else { throw Problem("Safari 无法建立访问条目") }
        let id = getItem.i(0)
        _ = try getItem.next()
        if dedupe {
            try getVisit.bind([.i(id), .d(v.time - 0.00000051), .d(v.time + 0.00000051)])
            if try getVisit.next() {
                _ = try getVisit.next()
                return false
            }
        }
        generation += 1
        try addVisit.run([.i(id), .d(v.time), .s(v.title), .i(generation)])
        try update.run([.i(id)])
        return true
    }
    func finish() throws {
        try db.stmt(
            "INSERT INTO metadata(key,value) VALUES ('current_generation',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value"
        ).run([.i(generation)])
    }
}
struct InitialHistory: Codable, Equatable {
    var imported = 0
    var skipped = 0
    var chromeID: Int64 = 0
    var safariID: Int64 = 0
}
func replaceHistory(_ source: DB, into db: DB) throws -> InitialHistory {
    try historySchema(db)
    return try db.transaction {
        try db.exec("PRAGMA defer_foreign_keys=ON")
        try db.exec("DELETE FROM history_visits")
        try db.exec("DELETE FROM history_items")
        let writer = try HistoryWriter(db)
        var stats = InitialHistory()
        try chromeVisits(source, since: 0) { v in
            stats.chromeID = v.id
            if v.web {
                try writer.insert(v, dedupe: false)
                stats.imported += 1
            } else {
                stats.skipped += 1
            }
        }
        guard stats.imported > 0 else { throw Problem("Chrome 没有可导入的网页访问，已保护 Safari") }
        guard try source.int("SELECT COUNT(*) FROM visits") == Int64(stats.imported + stats.skipped) else {
            throw Problem("Chrome 存在无法匹配的访问记录")
        }
        try writer.finish()
        stats.safariID = try lastID(db, chrome: false)
        try verifyHistory(source, db, stats)
        return stats
    }
}
func verifyHistory(_ source: DB, _ db: DB, _ stats: InitialHistory) throws {
    try db.check()
    guard try db.int("SELECT COUNT(*) FROM history_visits") == Int64(stats.imported),
        try db.int("SELECT COALESCE(SUM(visit_count),0) FROM history_items") == Int64(stats.imported),
        try db.int("SELECT COUNT(*) FROM history_items WHERE visit_count<1") == 0
    else { throw Problem("Safari 历史数量不一致") }
    let s = try db.stmt(safariSQL + " ORDER BY v.id")
    try chromeVisits(source, since: 0) { v in
        guard v.web else { return }
        guard try s.next(), s.s(1) == v.url, s.s(2) == v.title, s.d(3) == v.time else {
            throw Problem("Safari 访问记录逐条校验失败")
        }
    }
    if try s.next() { throw Problem("Safari 仍有多余的访问记录") }
}

// Chromium may retain an exclusive SQLite lock while the browser is active.
// Clone a stable database + journal set only when a normal read transaction is denied.
// SQLite recovery runs only on the private copy, never on the original Chrome files.
func withChromeHistory<T>(_ source: URL, _ p: Paths, _ body: (DB) throws -> T) throws -> T {
    var reader: DB?
    do {
        let db = try DB(source)
        try db.exec("BEGIN")
        _ = try db.int("PRAGMA schema_version")
        reader = db
    } catch let e as Problem where e.busy {
        reader = nil
    }
    if let reader { return try body(reader) }
    let staging = p.app.appendingPathComponent("ChromeSnapshot")
    try removeIfPresent(staging)
    try privateDir(staging)
    defer { try? removeIfPresent(staging) }
    let candidates = ["", "-journal", "-wal"].map { URL(fileURLWithPath: source.path + $0) }
    let before = candidates.map(SeenFiles.init)
    let copy = staging.appendingPathComponent("snapshot.sqlite")
    for (i, file) in candidates.enumerated() where before[i].size >= 0 {
        try regular(file)
        let dest = URL(fileURLWithPath: copy.path + ["", "-journal", "-wal"][i])
        if clonefile(file.path, dest.path, 0) != 0 {
            try fm.copyItem(at: file, to: dest)
        }
    }
    guard before == candidates.map(SeenFiles.init) else { throw Problem("Chrome 正在提交历史，稍后重试", busy: true) }
    let db = try DB(copy, write: true)
    try db.exec("PRAGMA query_only=ON")
    guard try db.strings("PRAGMA quick_check") == ["ok"] else {
        throw Problem("Chrome 快照不一致，稍后重试", busy: true)
    }
    return try body(db)
}
