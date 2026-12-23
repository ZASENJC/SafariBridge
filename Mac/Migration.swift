import Foundation

struct FirstRequest: Codable {
    let profile: String
    let action: String
    var direction: SyncDirection?
}
struct Echo: Codable {
    var hash: String
    var time: Double
}
struct PendingVisit: Codable {
    var id: Int64
    var key: String
}
struct SyncState: Codable {
    var version = 1
    let profile: String
    let sourceFile: String
    let started: Double
    let initial: InitialHistory
    let initialBookmarks: Int
    var baseline: String
    var bookmarkCount: Int
    var chromeID: Int64
    var safariID: Int64
    var pending = [PendingVisit]()
    var echoes = [Echo]()
    var instance: String?
    var lastCommand: String?
    var forwarded = 0
    var returned = 0
    var lastSync = Date().timeIntervalSince1970
    var direction: SyncDirection?
    var incrementalStart: Bool?
    var safariSince: Double?
    var chromeSince: Double?
    var mode: SyncDirection { direction ?? .both }
}
struct Archive: Codable {
    let bookmarkSHA: String
    let historySHA: String
    let oldDigest: String
    let discarded: Set<String>
    let visits: Int64
    let bookmarks: Int
    let created: Double
    static func make(_ paths: Paths, into dir: URL, db: DB, data: Data, source: Tree? = nil) throws -> Archive {
        guard !exists(dir) else { throw Problem("已有恢复副本，未覆盖") }
        try privateDir(dir)
        let history = dir.appendingPathComponent("History.db")
        do {
            let copy = try DB(history, write: true, create: true)
            try db.copy(to: copy)
            try copy.exec("PRAGMA journal_mode=DELETE")
            try copy.check()
        }
        let plist = dir.appendingPathComponent("Bookmarks.plist")
        try writeData(data, to: plist)
        let old = try SafariDocument(data).tree
        let result = Archive(
            bookmarkSHA: sha(data), historySHA: sha(try Data(contentsOf: history, options: .mappedIfSafe)),
            oldDigest: try digest(old), discarded: source.map { old.tokens.subtracting($0.tokens) } ?? [],
            visits: try db.int("SELECT COUNT(*) FROM history_visits"), bookmarks: old.count,
            created: Date().timeIntervalSince1970)
        try save(result, dir.appendingPathComponent("manifest.json"))
        try result.verify(dir)
        return result
    }
    func verify(_ dir: URL) throws {
        let a = dir.appendingPathComponent("Bookmarks.plist")
        let b = dir.appendingPathComponent("History.db")
        try regular(a)
        try regular(b)
        guard sha(try Data(contentsOf: a)) == bookmarkSHA,
            sha(try Data(contentsOf: b, options: .mappedIfSafe)) == historySHA
        else { throw Problem("恢复副本校验失败，请检查本地备份") }
    }
    func putBack(_ paths: Paths, from dir: URL) throws {
        try verify(dir)
        let db = try DB(paths.history, write: true)
        let original = try DB(dir.appendingPathComponent("History.db"))
        try original.copy(to: db)
        try db.check()
        guard try db.int("SELECT COUNT(*) FROM history_visits") == visits else { throw Problem("历史恢复数量不一致") }
        let bytes = try Data(contentsOf: dir.appendingPathComponent("Bookmarks.plist"))
        try writeData(bytes, to: paths.bookmarks)
        guard try Data(contentsOf: paths.bookmarks) == bytes else { throw Problem("书签恢复校验失败") }
    }
}
struct CommitJournal: Codable {
    var digest: String
    var phase: String
}
func lockout(_ p: Paths) throws {
    try writeData(Data(), to: p.paused)
}
func removeIfPresent(_ url: URL) throws {
    if exists(url) { try fm.removeItem(at: url) }
}
func ensureSpace(_ p: Paths, source: URL) throws {
    func size(_ url: URL) throws -> Int64 {
        (try fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }
    let free =
        (try fm.attributesOfFileSystem(forPath: p.app.path)[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
    let need = try (size(source) + size(p.history)) * 5 + 150_000_000
    if free < need { throw Problem("剩余空间不足，无法创建完整恢复副本") }
}
final class Migration {
    let p: Paths
    let running: () -> Bool
    var checkpoint: (String) throws -> Void = { _ in }
    init(_ paths: Paths, safariRunning: @escaping () -> Bool) {
        p = paths
        running = safariRunning
    }
    func run(_ req: FirstRequest) throws -> SyncState {
        guard req.action == "replace-safari-from-chrome-once", req.direction != .toChrome,
            !exists(p.state), !exists(p.initialDone),
            !exists(p.journal), !exists(p.backup), !exists(p.nativePlan)
        else { throw Problem("首次导入保护已生效，禁止重复覆盖") }
        guard !running() else { throw Problem("首次导入前，请用 ⌘Q 退出 Safari") }
        let names = try p.profiles()
        guard
            names == [req.profile]
                || (names.contains(req.profile)
                    && exists(p.app.appendingPathComponent("selected-" + req.profile)))
        else { throw Problem("Chrome 个人资料不唯一，请在菜单中选择来源") }
        let src = try ChromeSource(p, name: req.profile)
        try regular(p.bookmarks)
        let oldBytes = try Data(contentsOf: p.bookmarks)
        _ = try SafariDocument(oldBytes)
        _ = try SafariHTML.export(src.tree)
        let sourceDigest = try digest(src.tree)
        try ensureSpace(p, source: src.history)
        let live = try DB(p.history, write: true)
        try historySchema(live)
        let originalVersion = try live.int("PRAGMA data_version")
        try removeIfPresent(p.scratch)
        try privateDir(p.scratch)
        defer { try? removeIfPresent(p.scratch) }
        let chrome = try DB(p.scratch.appendingPathComponent("source.sqlite"), write: true, create: true)
        try withChromeHistory(src.history, p) { try $0.copy(to: chrome) }
        guard try chrome.strings("PRAGMA quick_check") == ["ok"] else { throw Problem("Chrome 历史库完整性检查未通过") }
        let backupDir = p.scratch.appendingPathComponent("Original")
        let archive = try Archive.make(p, into: backupDir, db: live, data: oldBytes, source: src.tree)
        let staged = try DB(p.scratch.appendingPathComponent("candidate.sqlite"), write: true, create: true)
        try live.copy(to: staged)
        let stats = try replaceHistory(chrome, into: staged)
        let state = SyncState(
            profile: req.profile, sourceFile: src.file.lastPathComponent,
            started: Date().timeIntervalSinceReferenceDate, initial: stats, initialBookmarks: src.tree.count,
            baseline: sourceDigest, bookmarkCount: src.tree.count, chromeID: stats.chromeID,
            safariID: stats.safariID, direction: req.direction)
        try checkpoint("prepared")
        guard !running(), try live.int("PRAGMA data_version") == originalVersion,
            try Data(contentsOf: p.bookmarks) == oldBytes,
            try ChromeSource(p, name: req.profile).tree == src.tree
        else { throw Problem("准备期间浏览器数据发生变化，稍后重新检查") }
        try fm.moveItem(at: backupDir, to: p.backup)
        try save(CommitJournal(digest: sha(oldBytes), phase: "prepared"), p.journal)
        var wroteDB = false
        do {
            guard !running(), try live.int("PRAGMA data_version") == originalVersion else {
                throw Problem("Safari 正在使用历史记录")
            }
            try staged.copy(to: live)
            wroteDB = true
            try save(CommitJournal(digest: sha(oldBytes), phase: "history"), p.journal)
            try checkpoint("history")
            guard !running(), try Data(contentsOf: p.bookmarks) == oldBytes else {
                throw Problem("Safari 书签同时被修改")
            }
            let snapshot = try Snapshot(p, state)
            guard snapshot.bytes == oldBytes, snapshot.c == sourceDigest else {
                throw Problem("准备书签时来源或目标发生变化")
            }
            try NativePlan.prepare(p, snapshot, reason: "initial")
            try checkpoint("bookmarks")
            try verifyHistory(chrome, live, stats)
            try checkpoint("verified")
            try save(state, p.state)
        } catch {
            try lockout(p)
            if wroteDB {
                try archive.verify(p.backup)
                try DB(p.backup.appendingPathComponent("History.db")).copy(to: live)
                try live.check()
            }
            try NativePlan.clear(p)
            try removeIfPresent(p.journal)
            throw Problem("首次导入中止，已回滚并暂停 · " + safeMessage(error))
        }
        try finish(state)
        return state
    }
    func finish(_ state: SyncState) throws {
        try save(state.initial, p.initialDone)
        try removeIfPresent(p.request)
        try removeIfPresent(p.journal)
        try removeIfPresent(p.scratch)
    }
    func recover() throws {
        guard exists(p.journal) else { return }
        if exists(p.state) {
            try finish(read(SyncState.self, p.state))
            return
        }
        let j = try read(CommitJournal.self, p.journal)
        if j.phase == "connect" {
            // Connecting never modifies either store. Never restore over active browsers.
            if exists(p.backup) {
                try fm.moveItem(
                    at: p.backup, to: p.app.appendingPathComponent("BeforeSetup-" + UUID().uuidString))
            }
            try removeIfPresent(p.scratch)
            try removeIfPresent(p.journal)
            return
        }
        try lockout(p)
        guard !running() else { throw Problem("导入被中断，请退出 Safari 后恢复") }
        let a = try read(Archive.self, p.backup.appendingPathComponent("manifest.json"))
        let hash = sha(try Data(contentsOf: p.bookmarks))
        guard hash == j.digest || hash == a.bookmarkSHA else { throw Problem("中断期间书签有新变化，请手动恢复备份") }
        let safe = p.app.appendingPathComponent("BeforeRecovery-" + UUID().uuidString)
        _ = try Archive.make(p, into: safe, db: DB(p.history), data: Data(contentsOf: p.bookmarks))
        try a.putBack(p, from: p.backup)
        try NativePlan.clear(p)
        try removeIfPresent(p.journal)
        try removeIfPresent(p.scratch)
        throw Problem("上次导入被中断，已恢复原始数据并暂停")
    }
    func restoreOriginal() throws {
        guard !running() else { throw Problem("请先退出 Safari 再恢复") }
        try lockout(p)
        let a = try read(Archive.self, p.backup.appendingPathComponent("manifest.json"))
        try a.verify(p.backup)
        let before = p.app.appendingPathComponent("BeforeRestore-" + UUID().uuidString)
        _ = try Archive.make(p, into: before, db: DB(p.history), data: Data(contentsOf: p.bookmarks))
        try a.putBack(p, from: p.backup)
        try save(a.created, p.app.appendingPathComponent("restored.json"))
        try removeIfPresent(p.restore)
    }
}
