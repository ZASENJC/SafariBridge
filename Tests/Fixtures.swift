import Darwin
import Foundation

func require(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
    if try !condition() { throw Problem("FAIL: " + label) }
}
func fails(_ label: String, _ block: () throws -> Void) throws {
    do { try block() } catch { return }
    throw Problem("FAIL: unexpectedly succeeded: " + label)
}
let oldURL = "https://old.invalid/"
let readingURL = "https://reading.invalid/"
let site = "https://example.org/?q=alpha#one"
let visitTime: Int64 = 13_402_345_678_912_345
func link(_ name: String, _ url: String) -> Plist { ["type": "url", "name": name, "url": url] }
func folder(_ name: String, _ children: [Plist]) -> Plist {
    ["type": "folder", "name": name, "children": children]
}
let sample = [folder("资料", [link("中文 🧭", site), link("重复", site), folder("空", [])]), link("完整片段", site + "2")]
func setChrome(
    _ p: Paths, bar: [Plist] = sample, other: [Plist] = [link("其他", "https://other.invalid/")],
    mobile: [Plist] = [link("手机", "https://mobile.invalid/")]
) throws {
    let roots = [
        "bookmark_bar": folder("bar", bar), "other": folder("other", other), "synced": folder("mobile", mobile),
    ]
    try writeData(
        JSONSerialization.data(withJSONObject: ["roots": roots]),
        to: p.profile("Default").appendingPathComponent("Bookmarks"))
}
func addChrome(_ p: Paths, _ url: String, _ time: Int64) throws {
    let c = try DB(p.profile("Default").appendingPathComponent("History"), write: true)
    try c.stmt("INSERT INTO urls (url,title) VALUES (?,?)").run([.s(url), .s("标题")])
    try c.stmt("INSERT INTO visits(url,visit_time) VALUES (last_insert_rowid(),?)").run([.i(time)])
}
func seed(_ p: Paths) throws {
    try privateDir(p.app)
    try privateDir(p.safari)
    let dir = try p.profile("Default")
    try privateDir(dir)
    try writeData(
        Data(#"{"profile":{"info_cache":{"Default":{}}}}"#.utf8),
        to: p.chrome.appendingPathComponent("Local State"))
    try setChrome(p)
    let chrome = try DB(dir.appendingPathComponent("History"), write: true, create: true)
    try chrome.exec(
        """
        CREATE TABLE visits(id INTEGER PRIMARY KEY,url INTEGER,visit_time INTEGER);
        CREATE TABLE urls(id INTEGER PRIMARY KEY,url TEXT,title TEXT);
        """)
    try addChrome(p, site, visitTime)
    try addChrome(p, site, visitTime + 37)
    try addChrome(p, "chrome://extensions/", visitTime + 91)
    let nodes: [Plist] = [
        ["WebBookmarkType": "WebBookmarkTypeProxy", "Title": "History", "WebBookmarkIdentifier": "History"],
        [
            "WebBookmarkType": "WebBookmarkTypeList", "WebBookmarkUUID": "bar-uid", "Title": "BookmarksBar",
            "Children": try SafariDocument.render([Link(title: "old", url: oldURL)], []),
        ],
        [
            "WebBookmarkType": "WebBookmarkTypeList", "Title": "BookmarksMenu",
            "Children": try SafariDocument.render([Link(title: "old2", url: oldURL + "2")], []),
        ],
        [
            "WebBookmarkType": "WebBookmarkTypeList", "Title": "com.apple.ReadingList",
            "Children": try SafariDocument.render([Link(title: "保留", url: readingURL)], []),
        ],
        [
            "WebBookmarkType": "WebBookmarkTypeList", "Title": "过期",
            "Children": try SafariDocument.render([Link(title: "old3", url: oldURL + "3")], []),
        ],
    ]
    try writeData(
        PropertyListSerialization.data(
            fromPropertyList: [
                "Children": nodes, "WebBookmarkFileVersion": 1, "WebBookmarkType": "WebBookmarkTypeList",
            ], format: .binary, options: 0), to: p.bookmarks)
    let db = try DB(p.history, write: true, create: true)
    try db.exec(
        """
        PRAGMA journal_mode=WAL;
        CREATE TABLE history_items (
          id INTEGER PRIMARY KEY AUTOINCREMENT,url TEXT UNIQUE NOT NULL,domain_expansion TEXT,
          visit_count INTEGER NOT NULL,daily_visit_counts BLOB NOT NULL,weekly_visit_counts BLOB,
          autocomplete_triggers BLOB,should_recompute_derived_visit_counts INTEGER NOT NULL,
          visit_count_score INTEGER NOT NULL,status_code INTEGER NOT NULL);
        CREATE TABLE history_visits(
          id INTEGER PRIMARY KEY AUTOINCREMENT,history_item INTEGER NOT NULL REFERENCES history_items(id),
          visit_time REAL NOT NULL,title TEXT,load_successful INTEGER NOT NULL,http_non_get INTEGER NOT NULL,
          synthesized INTEGER NOT NULL,origin INTEGER NOT NULL,generation INTEGER NOT NULL,attributes INTEGER NOT NULL,score INTEGER NOT NULL);
        CREATE INDEX history_time ON history_visits(history_item,visit_time);
        CREATE TABLE metadata(key TEXT PRIMARY KEY,value INTEGER);
        INSERT INTO metadata VALUES ('current_generation',100),('untouched',42);
        """)
    let writer = try HistoryWriter(db)
    try writer.insert(Visit(id: 1, url: oldURL, title: "old", time: 100.12), dedupe: false)
    try writer.finish()
}
let req = FirstRequest(profile: "Default", action: "replace-safari-from-chrome-once")
func chromeHashes(_ p: Paths) throws -> [String] {
    try ["Local State", "Default/Bookmarks", "Default/History"].map {
        sha(try Data(contentsOf: p.chrome.appendingPathComponent($0)))
    }
}
func original(_ p: Paths, _ data: Data) throws {
    try require(try Data(contentsOf: p.bookmarks) == data, "original plist bytes")
    let db = try DB(p.history)
    try db.check()
    try require(try db.strings("SELECT url FROM history_items") == [oldURL], "original history")
    try require(
        try db.int("SELECT value FROM metadata WHERE key='current_generation'") == 101, "original generation")
}
func fixture(_ name: String, _ work: (Paths, Migration) throws -> Void) throws {
    let top = fm.temporaryDirectory.appendingPathComponent("SafariBridge-test-" + UUID().uuidString)
    defer { try? removeIfPresent(top) }
    let p = Paths(top)
    try seed(p)
    try save(req, p.request)
    try work(p, Migration(p, safariRunning: { false }))
    print("PASS", name)
}

// Only test fixtures emulate the data written by Safari's native importer.
extension SafariDocument {
    static func render(_ links: [Link], _ old: [Plist]) throws -> [Plist] {
        var pool = [String: [Plist]]()
        for item in old.reversed() {
            let k = try Link.safari(item)
            pool[k.url.map { "u" + $0 } ?? "d" + k.title, default: []].append(item)
        }
        return try links.map { link in
            let key = link.url.map { "u" + $0 } ?? "d" + link.title
            var item: Plist =
                pool[key]?.popLast() ?? ["WebBookmarkUUID": UUID().uuidString, "dateAdded": Date()]
            if let url = link.url {
                item["WebBookmarkType"] = "WebBookmarkTypeLeaf"
                item["URLString"] = url
                var uri = item["URIDictionary"] as? Plist ?? [:]
                uri["title"] = link.title
                item["URIDictionary"] = uri
            } else {
                item["WebBookmarkType"] = "WebBookmarkTypeList"
                item["Title"] = link.title
                item["Children"] = try render(link.children, childrenOf(item))
            }
            return item
        }
    }
    func replacing(with tree: Tree, initial: Bool) throws -> Data {
        guard !tree.other.contains(where: { $0.url == nil && Self.system.contains($0.title) }) else {
            throw Problem("Chrome 文件夹名称与 Safari 系统目录冲突")
        }
        var result = root
        var nodes = special
        for i in nodes.indices {
            switch nodes[i]["Title"] as? String {
            case "BookmarksBar": nodes[i]["Children"] = try Self.render(tree.bar, initial ? [] : bar)
            case "BookmarksMenu": nodes[i]["Children"] = [Plist]()
            default: break
            }
        }
        nodes += try Self.render(tree.other, initial ? [] : other)
        if !tree.mobile.isEmpty {
            nodes.append([
                "Title": "移动设备书签", "WebBookmarkUUID": Self.mobileID,
                "WebBookmarkType": "WebBookmarkTypeList",
                "Children": try Self.render(tree.mobile, initial ? [] : mobile),
            ])
        }
        result["Children"] = nodes
        let data = try PropertyListSerialization.data(fromPropertyList: result, format: .binary, options: 0)
        guard try SafariDocument(data).tree == tree else { throw Problem("Safari 书签回读不一致") }
        return data
    }
}

func simulateNativeImport(_ p: Paths) throws {
    guard
        p.library.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(
            fm.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath().path + "/"),
        exists(p.nativePlan)
    else { throw Problem("test expected an isolated, staged import") }
    let plan = try read(NativePlan.self, p.nativePlan)
    let target = try read(Tree.self, plan.backup(p).appendingPathComponent("Chrome.json"))
    let layout = try plan.layout(target, before: plan.before(p).tree)
    try require(
        try Data(contentsOf: p.nativeHTML) == SafariHTML.encode(layout.content),
        "actual native HTML matches fixture")
    let doc = try SafariDocument(Data(contentsOf: p.bookmarks))
    try writeData(doc.replacing(with: target, initial: true), to: p.bookmarks)
    let result = try SyncEngine(p, safariRunning: { true }).tick(force: true)
    try require(result.phase == "imported" && !exists(p.nativePlan), "native import recognized")
}
