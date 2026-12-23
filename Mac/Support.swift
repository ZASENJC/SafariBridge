import CryptoKit
import Darwin
import Foundation
import SQLite3

struct Problem: Error, CustomStringConvertible {
    let description: String
    let busy: Bool
    init(_ message: String, busy: Bool = false) {
        description = message
        self.busy = busy
    }
}
let fm = FileManager.default
func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
func digest<T: Encodable>(_ item: T) throws -> String {
    let e = JSONEncoder()
    e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return sha(try e.encode(item))
}
func privateDir(_ url: URL) throws {
    try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let a = try fm.attributesOfItem(atPath: url.path)
    guard a[.type] as? FileAttributeType == .typeDirectory,
        (a[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
    else { throw Problem("数据目录不安全") }
    if (a[.posixPermissions] as? NSNumber)?.intValue != 0o700 {
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
}
func writeData(_ data: Data, to path: URL) throws {
    try data.write(to: path, options: .atomic)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    let handle = try FileHandle(forWritingTo: path)
    try handle.synchronize()
    try handle.close()
}
func save<T: Encodable>(_ value: T, _ file: URL) throws {
    try writeData(JSONEncoder().encode(value), to: file)
}
func read<T: Decodable>(_ type: T.Type, _ file: URL) throws -> T {
    try JSONDecoder().decode(type, from: Data(contentsOf: file))
}
func exists(_ file: URL) -> Bool { fm.fileExists(atPath: file.path) }
func regular(_ file: URL) throws {
    let info = try fm.attributesOfItem(atPath: file.path)
    guard info[.type] as? FileAttributeType == .typeRegular,
        (info[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
    else { throw Problem("文件类型或所有者异常，已停止") }
}
func safeMessage(_ error: Error) -> String {
    if let p = error as? Problem { return p.description }
    let e = error as NSError
    if e.code == NSFileReadNoPermissionError || e.code == NSFileWriteNoPermissionError
        || (e.domain == NSPOSIXErrorDomain && [1, 13].contains(e.code))
    {
        return "请允许 SafariBridge 完全访问磁盘，然后重新打开应用"
    }
    return "文件操作未完成（\(e.domain) \(e.code)）"
}
struct Paths {
    let library: URL
    init(_ library: URL = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library")) {
        self.library = library
    }
    var app: URL { library.appendingPathComponent("Application Support/SafariBridge") }
    var chrome: URL { library.appendingPathComponent("Application Support/Google/Chrome") }
    var safari: URL { library.appendingPathComponent("Safari") }
    var bookmarks: URL { safari.appendingPathComponent("Bookmarks.plist") }
    var history: URL { safari.appendingPathComponent("History.db") }
    var state: URL { app.appendingPathComponent("state.json") }
    var backup: URL { app.appendingPathComponent("Original") }
    var status: URL { app.appendingPathComponent("status.json") }
    var request: URL { app.appendingPathComponent("initial-import.json") }
    var paused: URL { app.appendingPathComponent("paused") }
    var ext: URL { app.appendingPathComponent("Extension") }
    func profile(_ name: String) throws -> URL {
        guard name == "Default" || name.range(of: #"^Profile [0-9]+$"#, options: .regularExpression) != nil
        else { throw Problem("Chrome 个人资料名称不受支持") }
        return chrome.appendingPathComponent(name)
    }
    func profiles() throws -> [String] {
        let obj =
            try JSONSerialization.jsonObject(
                with: Data(contentsOf: chrome.appendingPathComponent("Local State"))) as? [String: Any]
        guard let profile = obj?["profile"] as? [String: Any],
            let info = profile["info_cache"] as? [String: Any]
        else { throw Problem("Chrome 个人资料读取失败") }
        return info.keys.filter { (try? self.profile($0)) != nil }.sorted()
    }
}
enum Arg {
    case i(Int64)
    case d(Double)
    case s(String)
    case null
}
final class DB {
    private(set) var ptr: OpaquePointer!
    let url: URL
    init(_ url: URL, write: Bool = false, create: Bool = false) throws {
        self.url = url
        if !create { try regular(url) }
        let flags =
            (write ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY) | (create ? SQLITE_OPEN_CREATE : 0)
            | SQLITE_OPEN_NOFOLLOW
        guard let parent = realpath(url.deletingLastPathComponent().path, nil) else {
            throw Problem("无法访问数据库目录")
        }
        defer { free(parent) }
        let rc = sqlite3_open_v2(String(cString: parent) + "/" + url.lastPathComponent, &ptr, flags, nil)
        if rc != SQLITE_OK {
            #if TESTING
                print(
                    "sqlite open failed", url.path, flags, sqlite3_extended_errcode(ptr),
                    sqlite3_system_errno(ptr), String(cString: sqlite3_errmsg(ptr)))
            #endif
            sqlite3_close(ptr)
            ptr = nil
            throw Problem(rc == SQLITE_CANTOPEN ? "无法打开数据库，请检查完全磁盘访问权限" : "无法打开数据库（\(rc)）")
        }
        sqlite3_busy_timeout(ptr, url.lastPathComponent == "History" ? 180 : 3000)
        try exec("PRAGMA trusted_schema=OFF")
        if write { try exec("PRAGMA foreign_keys=ON") }
    }
    deinit { if let p = ptr { sqlite3_close_v2(p) } }
    func failure(_ rc: Int32) -> Problem {
        let name = url.lastPathComponent == "History" ? "Chrome" : "Safari"
        if rc == SQLITE_BUSY || rc == SQLITE_LOCKED { return Problem("\(name) 数据库忙，稍后重试", busy: true) }
        return Problem("\(name) 数据库操作失败（SQLite \(rc)）")
    }
    func exec(_ sql: String) throws {
        let rc = sqlite3_exec(ptr, sql, nil, nil, nil)
        if rc != SQLITE_OK { throw failure(rc) }
    }
    func stmt(_ sql: String) throws -> Statement { try Statement(self, sql) }
    func int(_ sql: String, _ args: [Arg] = []) throws -> Int64 {
        let s = try stmt(sql)
        try s.bind(args)
        guard try s.next() else { throw Problem("数据库缺少预期的记录") }
        return s.i(0)
    }
    func strings(_ sql: String) throws -> [String] {
        let s = try stmt(sql)
        var out = [String]()
        while try s.next() { out.append(s.s(0)) }
        return out
    }
    func check() throws {
        guard try strings("PRAGMA quick_check") == ["ok"], try strings("PRAGMA foreign_key_check").isEmpty
        else { throw Problem("Safari 历史库完整性检查未通过") }
    }
    func copy(to dst: DB) throws {
        guard let job = sqlite3_backup_init(dst.ptr, "main", ptr, "main") else {
            throw dst.failure(sqlite3_errcode(dst.ptr))
        }
        let rc = sqlite3_backup_step(job, -1)
        let end = sqlite3_backup_finish(job)
        guard rc == SQLITE_DONE, end == SQLITE_OK else { throw dst.failure(rc == SQLITE_DONE ? end : rc) }
    }
    func transaction<T>(immediate: Bool = true, _ work: () throws -> T) throws -> T {
        try exec(immediate ? "BEGIN IMMEDIATE" : "BEGIN")
        do {
            let value = try work()
            try exec("COMMIT")
            return value
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }
}
final class Statement {
    let db: DB
    private var p: OpaquePointer!
    init(_ db: DB, _ sql: String) throws {
        self.db = db
        let rc = sqlite3_prepare_v2(db.ptr, sql, -1, &p, nil)
        guard rc == SQLITE_OK else { throw db.failure(rc) }
    }
    deinit { sqlite3_finalize(p) }
    func bind(_ args: [Arg]) throws {
        sqlite3_reset(p)
        sqlite3_clear_bindings(p)
        guard sqlite3_bind_parameter_count(p) == args.count else { throw Problem("数据库参数错误") }
        for (n, a) in args.enumerated() {
            let k = Int32(n + 1)
            let rc: Int32
            switch a {
            case .i(let v): rc = sqlite3_bind_int64(p, k, v)
            case .d(let v): rc = sqlite3_bind_double(p, k, v)
            case .s(let v):
                rc = sqlite3_bind_text(p, k, v, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            case .null: rc = sqlite3_bind_null(p, k)
            }
            if rc != SQLITE_OK { throw db.failure(rc) }
        }
    }
    func next() throws -> Bool {
        let rc = sqlite3_step(p)
        if rc == SQLITE_ROW { return true }
        if rc != SQLITE_DONE { throw db.failure(rc) }
        return false
    }
    func run(_ args: [Arg]) throws {
        try bind(args)
        while try next() {}
        sqlite3_reset(p)
    }
    func i(_ n: Int32) -> Int64 { sqlite3_column_int64(p, n) }
    func d(_ n: Int32) -> Double { sqlite3_column_double(p, n) }
    func s(_ n: Int32) -> String { sqlite3_column_text(p, n).map { String(cString: $0) } ?? "" }
}

extension Paths {
    var nativePlan: URL { app.appendingPathComponent("native-import.json") }
    var journal: URL { app.appendingPathComponent("migration.json") }
    var scratch: URL { app.appendingPathComponent("Staging") }
    var saved: URL { app.appendingPathComponent("Snapshots") }
    var restore: URL { app.appendingPathComponent("restore.json") }
    var initialDone: URL { app.appendingPathComponent("installed.json") }
    var channel: URL { app.appendingPathComponent("Channel") }
    var resolve: URL { app.appendingPathComponent("resolution.json") }
}
