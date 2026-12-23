import Foundation

extension Paths {
    var nativeRequest: URL { app.appendingPathComponent("native-prepare") }
    var nativeFolder: URL { app.appendingPathComponent("NativeImport") }
    var nativeHTML: URL { nativeFolder.appendingPathComponent("Bookmarks.html") }
    var nativeReport: URL { app.appendingPathComponent("native-report.json") }
    var nativeRefresh: URL { app.appendingPathComponent("native-refresh.json") }
    var nativeCancel: URL { app.appendingPathComponent("native-cancel") }
}

// Safari's File > Import Browsing Data accepts a Netscape bookmark file.
// Never open this as a web page, inject script, or include any other Chrome data.
enum SafariHTML {
    static func escape(_ source: String) -> String {
        source.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "\r", with: "&#13;")
            .replacingOccurrences(of: "\n", with: "&#10;")
    }
    static func export(_ tree: Tree) throws -> Data {
        try encode(NativeLayout(tree).content)
    }
    static func encode(_ tree: Tree) throws -> Data {
        guard tree.count > 0 else { throw Problem("没有可导入的 Chrome 书签") }
        guard
            !tree.other.contains(where: {
                $0.url == nil
                    && (SafariDocument.system.contains($0.title) || $0.title == SafariDocument.mobileTitle)
            })
        else { throw Problem("Chrome 顶层目录与 Safari 保留目录重名") }
        var rows = [
            "<!DOCTYPE NETSCAPE-Bookmark-file-1>",
            "<META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=UTF-8\">",
            "<TITLE>Bookmarks</TITLE>", "<H1>Bookmarks</H1>", "<DL><p>",
        ]
        func append(_ links: [Link], _ depth: Int) throws {
            let indent = String(repeating: "    ", count: depth)
            for link in links {
                guard !link.title.contains("\0") else { throw Problem("书签名称中有不支持的字符") }
                if let url = link.url {
                    guard !url.contains("\0") else { throw Problem("书签地址中有不支持的字符") }
                    rows.append("\(indent)<DT><A HREF=\"\(escape(url))\">\(escape(link.title))</A>")
                } else {
                    rows.append("\(indent)<DT><H3>\(escape(link.title))</H3>")
                    rows.append(indent + "<DL><p>")
                    try append(link.children, depth + 1)
                    rows.append(indent + "</DL><p>")
                }
            }
        }
        // Safari can place these at the root. Do not add another wrapper.
        if tree.other.isEmpty && tree.mobile.isEmpty {
            try append(tree.bar, 1)
        } else {
            if !tree.bar.isEmpty {
                rows.append("    <DT><H3 PERSONAL_TOOLBAR_FOLDER=\"true\">Chrome 书签栏</H3>")
                rows.append("    <DL><p>")
                try append(tree.bar, 2)
                rows.append("    </DL><p>")
            }
            try append(tree.other, 1)
            if !tree.mobile.isEmpty {
                try append([Link(title: SafariDocument.mobileTitle, children: tree.mobile)], 1)
            }
        }
        rows.append("</DL><p>\n")
        return Data(rows.joined(separator: "\n").utf8)
    }
}

struct NativePlan: Codable {
    let batch: String
    let target: String
    let original: String
    let beforeSHA: String
    let htmlSHA: String
    let created: Int
    let reason: String
    let layoutVersion: Int?
    // Older and explicitly requested imports stay manual across updates.
    var automatic: Bool? = nil
    var automaticEdits: Bool? = nil
    func layout(_ target: Tree, before: Tree) throws -> NativeLayout {
        guard layoutVersion == nil || layoutVersion == 2 else {
            throw Problem("此导入文件由较新的 SafariBridge 生成，请先更新应用")
        }
        return NativeLayout(
            target, previous: reason == "chrome-change" ? before : nil,
            legacy: layoutVersion == nil)
    }
    func backup(_ p: Paths) throws -> URL {
        guard batch.range(of: #"^[0-9]{13}-[A-F0-9-]{36}$"#, options: .regularExpression) != nil else {
            throw Problem("原生导入批次标识无效")
        }
        return p.saved.appendingPathComponent(batch)
    }
    func before(_ p: Paths) throws -> SafariDocument {
        let file = try backup(p).appendingPathComponent("Bookmarks.plist")
        try regular(file)
        let data = try Data(contentsOf: file)
        guard sha(data) == beforeSHA else { throw Problem("原生导入前的书签备份校验失败") }
        return try SafariDocument(data)
    }
}

// A server ID is observed metadata. Only the cloud service can acknowledge a write.
struct ServerCoverage: Codable, Equatable {
    var links = 0
    var folders = 0
    var linkedBookmarks = 0
    var linkedFolders = 0
    var distinctServerIDs = 0
    var bookmarksWithSyncData = 0
    var foldersWithSyncData = 0
    var firstBarItemHasSyncData = false
    var distinctSyncData = 0
    static func syncData(_ node: Plist) -> Data? {
        guard let bytes = (node["Sync"] as? Plist)?["Data"] as? Data, !bytes.isEmpty else { return nil }
        return bytes
    }
    var firstBarItemLinked = false
    var barItems = 0
    var otherItems = 0
    var mobileItems = 0
    var barLinks = 0
    var otherLinks = 0
    var mobileLinks = 0
    static func serverID(_ node: Plist) -> String? {
        guard let id = (node["Sync"] as? Plist)?["ServerID"] as? String, !id.isEmpty else { return nil }
        return id
    }
    static func walk(_ items: [Plist], _ visit: (Plist) -> Void) throws {
        for item in items {
            visit(item)
            try walk(childrenOf(item), visit)
        }
    }
    static func uuids(_ document: SafariDocument) throws -> Set<String> {
        var result = Set<String>()
        try walk(document.bar + document.other + document.mobile) {
            if let value = $0["WebBookmarkUUID"] as? String { result.insert(value) }
        }
        return result
    }
    init(_ document: SafariDocument) throws {
        var ids = Set<String>()
        var records = Set<Data>()
        firstBarItemHasSyncData = document.bar.first.flatMap(Self.syncData) != nil
        firstBarItemLinked = document.bar.first.flatMap(Self.serverID) != nil
        barItems = document.bar.count
        otherItems = document.other.count
        mobileItems = document.mobile.count
        func count(_ list: [Plist]) throws -> Int {
            let start = links
            try Self.walk(list) { item in
                let id = Self.serverID(item)
                let data = Self.syncData(item)
                if let data { records.insert(data) }
                if let id { ids.insert(id) }
                if item["WebBookmarkType"] as? String == "WebBookmarkTypeLeaf" {
                    links += 1
                    if id != nil { linkedBookmarks += 1 }
                    if data != nil { bookmarksWithSyncData += 1 }
                } else {
                    folders += 1
                    if id != nil { linkedFolders += 1 }
                    if data != nil { foldersWithSyncData += 1 }
                }
            }
            return links - start
        }
        barLinks = try count(document.bar)
        otherLinks = try count(document.other)
        mobileLinks = try count(document.mobile)
        distinctServerIDs = ids.count
        distinctSyncData = records.count
    }
}

struct NativeReport: Codable {
    let batch: String
    let started: Int
    let checkedAt: Int
    let reason: String
    let before: ServerCoverage
    let current: ServerCoverage
    let targetBookmarks: Int
    let targetFolders: Int
    let targetBarItems: Int
    let targetOtherItems: Int
    let targetMobileItems: Int
    let additionLocation: String?
    let markedTitles: Int?
    let remainingTitles: Int?
    let nextTitleLocation: String?
    let sourceStable: Bool
    let treeEqual: Bool
    let reusedUUIDs: Int
    let newNodes: Int
    let matchingLinks: Int
    let matchingURLs: Int
    let targetFirstPresent: Bool
    let targetFirstLinked: Bool
    let sameReadingList: Bool
    let accountMatchesOriginal: Bool?
    let changedServerData: Bool?
    let ready: Bool

    init(_ p: Paths, _ plan: NativePlan, _ snap: Snapshot) throws {
        batch = plan.batch
        started = plan.created
        reason = plan.reason
        checkedAt = Int(Date().timeIntervalSince1970)
        let saved = try plan.before(p)
        before = try ServerCoverage(saved)
        current = try ServerCoverage(snap.safari)
        let target = try read(Tree.self, plan.backup(p).appendingPathComponent("Chrome.json"))
        guard try digest(target) == plan.target else { throw Problem("导入来源副本校验失败") }
        let layout = try plan.layout(target, before: saved.tree)
        additionLocation = layout.addition?.location
        markedTitles = layout.marked
        let remaining = layout.remainingTitles(snap.tree, target: target)
        remainingTitles = remaining?.count
        nextTitleLocation = remaining?.first
        sourceStable = plan.target == snap.c && target == snap.chrome.tree
        treeEqual = plan.target == snap.s && target == snap.tree
        targetBookmarks = target.count
        targetFolders = target.entries - target.count
        targetBarItems = target.bar.count
        targetOtherItems = target.other.count
        targetMobileItems = target.mobile.count
        let old = try ServerCoverage.uuids(saved)
        let ids = try ServerCoverage.uuids(snap.safari)
        reusedUUIDs = old.intersection(ids).count
        newNodes = ids.subtracting(old).count
        var urls = [String: Int]()
        var pairs = [[String]: Int]()
        func add(_ links: [Link]) {
            for link in links {
                if let url = link.url {
                    urls[url, default: 0] += 1
                    pairs[[url, link.title], default: 0] += 1
                } else {
                    add(link.children)
                }
            }
        }
        add(target.all)
        let first = target.all.first
        var exact = 0
        var matched = 0
        var present = false
        var linked = false
        try ServerCoverage.walk(snap.safari.bar + snap.safari.other + snap.safari.mobile) { node in
            if let url = node["URLString"] as? String {
                let key = [url, (node["URIDictionary"] as? Plist)?["title"] as? String ?? url]
                if (urls[url] ?? 0) > 0 {
                    urls[url]! -= 1
                    matched += 1
                }
                if (pairs[key] ?? 0) > 0 {
                    pairs[key]! -= 1
                    exact += 1
                }
                if first?.url == url && key[1] == first?.title {
                    present = true
                    if ServerCoverage.serverID(node) != nil { linked = true }
                }
            } else if first?.url == nil && first?.title == node["Title"] as? String {
                present = true
                if ServerCoverage.serverID(node) != nil { linked = true }
            }
        }
        matchingLinks = exact
        matchingURLs = matched
        targetFirstPresent = present
        targetFirstLinked = linked
        func list(_ doc: SafariDocument) -> NSArray {
            doc.special.filter { ($0["Title"] as? String) == "com.apple.ReadingList" } as NSArray
        }
        sameReadingList = list(saved).isEqual(list(snap.safari))
        func accountHash(_ doc: SafariDocument) -> Data? {
            (doc.root["Sync"] as? Plist)?["CloudKitAccountHash"] as? Data
        }
        if let hash = accountHash(snap.safari),
            let orig = try? SafariDocument(
                Data(contentsOf: p.backup.appendingPathComponent("Bookmarks.plist"))),
            let oldHash = accountHash(orig)
        {
            accountMatchesOriginal = hash == oldHash
        } else {
            accountMatchesOriginal = nil
        }
        if let previous = (saved.root["Sync"] as? Plist)?["ServerData"] as? Data,
            let latest = (snap.safari.root["Sync"] as? Plist)?["ServerData"] as? Data
        {
            changedServerData = previous != latest
        } else {
            changedServerData = nil
        }
        // An existing local mirror must not be mistaken for a new Safari import.
        let renewed = plan.original != plan.target || (newNodes == target.entries && reusedUUIDs == 0)
        ready = sourceStable && treeEqual && renewed
    }
}

extension NativePlan {
    func validateHTML(_ p: Paths) throws {
        try regular(p.nativeHTML)
        guard sha(try Data(contentsOf: p.nativeHTML)) == htmlSHA else {
            throw Problem("HTML 文件已变更，禁止导入")
        }
    }

    static func prepare(
        _ p: Paths, _ snap: Snapshot, reason: String, updating previous: String? = nil, automatic: Bool = false
    ) throws {
        guard !exists(p.restore), !exists(p.out) else {
            throw Problem("导入或 Chrome 写入正在进行，请等待当前操作结束")
        }
        if let previous {
            guard try read(NativePlan.self, p.nativePlan).batch == previous else {
                throw Problem("批次已更新，未重新准备旧请求")
            }
        } else if exists(p.nativePlan) {
            throw Problem("已有待导入批次")
        }
        let layout = NativeLayout(snap.chrome.tree, previous: reason == "chrome-change" ? snap.tree : nil)
        let html = try SafariHTML.encode(layout.content)
        try privateDir(p.nativeFolder)
        try privateDir(p.saved)
        let id = String(Int(Date().timeIntervalSince1970 * 1000)) + "-" + UUID().uuidString
        let plan = NativePlan(
            batch: id, target: snap.c, original: snap.s, beforeSHA: sha(snap.bytes),
            htmlSHA: sha(html), created: Int(Date().timeIntervalSince1970), reason: reason,
            layoutVersion: 2, automatic: automatic, automaticEdits: automatic)
        let folder = try plan.backup(p)
        try privateDir(folder)
        try writeData(snap.bytes, to: folder.appendingPathComponent("Bookmarks.plist"))
        try save(snap.chrome.tree, folder.appendingPathComponent("Chrome.json"))
        try save(plan, folder.appendingPathComponent("NativePlan.json"))
        let report = try NativeReport(p, plan, snap)
        try writeData(html, to: p.nativeHTML)
        guard try sha(Data(contentsOf: p.nativeHTML)) == plan.htmlSHA,
            try Data(contentsOf: p.bookmarks) == snap.bytes,
            try ChromeSource(p, name: snap.chrome.profile.lastPathComponent).tree == snap.chrome.tree
        else {
            throw Problem("生成导入文件期间书签已变动，请重试")
        }
        try removeIfPresent(p.nativeCancel)
        try removeIfPresent(p.online)
        try save(plan, p.nativePlan)
        try removeIfPresent(p.nativeRequest)
        try save(report, p.nativeReport)
    }

    static func clear(_ p: Paths) throws {
        try removeIfPresent(p.nativeHTML)
        try removeIfPresent(p.nativeRefresh)
        try removeIfPresent(p.nativeRequest)
        try removeIfPresent(p.nativeCancel)
        try removeIfPresent(p.nativePlan)
    }
}

extension SyncEngine {
    func checkNative(_ snap: Snapshot, _ state: inout SyncState, changed: Bool) throws -> (String, String)? {
        if exists(p.nativeRequest) && !exists(p.nativePlan) {
            try NativePlan.prepare(p, snap, reason: "reimport")
        }
        guard exists(p.nativePlan) else { return nil }
        if exists(p.nativeRefresh) {
            let previous = try read(String.self, p.nativeRefresh)
            try removeIfPresent(p.nativeRefresh)
            try NativePlan.prepare(p, snap, reason: "refresh", updating: previous)
            nativeCheck = nil
        }
        let plan = try read(NativePlan.self, p.nativePlan)
        if !exists(p.nativeHTML) {
            // A crash during cleanup must not strand the user with a missing handoff.
            let tree = try read(Tree.self, plan.backup(p).appendingPathComponent("Chrome.json"))
            let layout = try plan.layout(tree, before: plan.before(p).tree)
            let bytes = try SafariHTML.encode(layout.content)
            guard try digest(tree) == plan.target, sha(bytes) == plan.htmlSHA else {
                throw Problem("无法校验原生导入文件，请按最新 Chrome 重新准备")
            }
            try privateDir(p.nativeFolder)
            try writeData(bytes, to: p.nativeHTML)
        }
        try plan.validateHTML(p)
        if exists(p.nativeCancel) {
            try removeIfPresent(p.nativeCancel)
            guard snap.s == plan.original, state.baseline == snap.s else {
                throw Problem("Safari 已有变更，已阻止取消并继续保护 Chrome")
            }
            try NativePlan.clear(p)
            return ("已取消原生导入", "pending")
        }
        let report: NativeReport
        if !changed, let cached = nativeCheck, cached.batch == plan.batch {
            report = cached
        } else {
            report = try NativeReport(p, plan, snap)
            // A native importer may create a wrapper, skip entries or consume its input.
            // Keep the first newly imported tree for repairs before reorganizing folders.
            if report.sourceStable && report.targetFirstPresent && report.newNodes > 0
                && report.matchingLinks > 0
            {
                let delivered = try plan.backup(p).appendingPathComponent("NativeResult.plist")
                if !exists(delivered) { try writeData(snap.bytes, to: delivered) }
            }
            try save(report, p.nativeReport)
            nativeCheck = report
        }
        // Chrome can flush the next change before Safari finishes saving the
        // previous edit. Checkpoint only the exact, already delivered tree.
        let nextChange =
            !report.sourceStable && report.treeEqual && plan.automatic == true
            && state.baseline == plan.original && plan.target != plan.original
            && (try? read(BookmarkDispatch.self, p.automaticReceipt))?.batch == plan.batch
            && BookmarkChange.plan(
                from: snap.tree, to: snap.chrome.tree, allowEdits: plan.automaticEdits == true) != nil
        if !report.sourceStable && !nextChange {
            return ("Chrome 已变更，请重新准备导入文件", "native")
        }
        if !report.ready && !nextChange {
            if let message = try tryAutomatic(plan, snap, state) { return (message, "native") }
            if let remaining = report.remainingTitles, remaining > 0 {
                return ("还有 \(remaining) 个同名项目需恢复标题 · 已保护 Chrome", "native")
            }
            if report.additionLocation != nil {
                if snap.s == plan.original {
                    return ("Chrome 新增 1 个书签 · 等待 Safari 原生导入", "native")
                }
                return ("请核对新增书签的位置 · 已保护 Chrome", "native")
            }
            if report.sourceStable && report.targetFirstPresent && report.newNodes > 0
                && report.matchingURLs == report.current.links && report.current.links < report.targetBookmarks
            {
                return ("Safari 缺少 \(report.targetBookmarks - report.current.links) 个书签 · 暂停书签回写", "native")
            }
            if report.current.links > report.targetBookmarks {
                return ("Safari 有额外书签，请整理导入目录 · Chrome 受保护", "native")
            }
            if report.current.links == report.targetBookmarks && !report.treeEqual
                && report.matchingURLs == report.targetBookmarks
            {
                if (report.markedTitles ?? 0) > 0 && report.matchingLinks < report.targetBookmarks {
                    return ("请核对目录顺序并还原同名书签标题", "native")
                }
                return ("已识别导入书签，请核对个人收藏和目录顺序", "native")
            }
            return ("等待 Safari 原生导入 · Chrome 书签受保护", "native")
        }
        guard try Data(contentsOf: p.bookmarks) == snap.bytes,
            try ChromeSource(p, name: state.profile).tree == snap.chrome.tree
        else {
            throw Problem("导入结果有并发变更，等待下次核对")
        }
        state.baseline = snap.s
        state.bookmarkCount = snap.tree.count
        state.lastSync = Date().timeIntervalSince1970
        try save(state, p.state)
        try removeIfPresent(p.resolve)
        try NativePlan.clear(p)
        nativeCheck = nil
        if nextChange { return ("已核对上次更改，等待下一批书签", "pending") }
        try touch(p.verifyRequest)
        return ("Safari 原生书签已通过本机核对", "imported")
    }
}

// Recovery for v1.0 only. Safari assigned local IDs to externally replaced
// items even though there was no corresponding CloudKit change. Restore the
// exact archived *Safari* bookmark file first, so that the deletions issued
// in Safari refer to the original records. Never synthesize cloud metadata,
// restore history here, or copy any Chrome items into the live plist.
extension Paths {
    var recoverBookmarks: URL { app.appendingPathComponent("recover-legacy-bookmarks.json") }
}
extension NativePlan {
    func recoverLegacyBookmarks(_ p: Paths, _ state: SyncState, running: () -> Bool) throws {
        guard !running() else { throw Problem("请先退出 Safari 再恢复旧版书签基线") }
        let folder = try backup(p)
        let marker = folder.appendingPathComponent("BeforeLegacyRecovery.plist")
        guard reason == "reimport", original == target, state.baseline == target, !exists(marker),
            !exists(p.journal), !exists(p.restore), !exists(p.out), exists(p.initialDone)
        else {
            throw Problem("当前批次不适合旧版书签恢复")
        }
        let archive = try read(Archive.self, p.backup.appendingPathComponent("manifest.json"))
        try archive.verify(p.backup)
        let bytes = try Data(contentsOf: p.backup.appendingPathComponent("Bookmarks.plist"))
        let old = try SafariDocument(bytes)
        let prior = try before(p)
        let snap = try Snapshot(p, state)
        let check = try NativeReport(p, self, snap)
        guard check.sourceStable, check.treeEqual, check.sameReadingList,
            check.accountMatchesOriginal == true, check.newNodes == 0,
            try ServerCoverage.uuids(prior) == ServerCoverage.uuids(snap.safari),
            try digest(old.tree) == archive.oldDigest, archive.bookmarks > 0,
            try ServerCoverage(old).linkedBookmarks == archive.bookmarks,
            let metadata = old.root["Sync"] as? NSDictionary, metadata["ServerData"] is Data,
            let current = snap.safari.root["Sync"] as? NSDictionary, current.isEqual(metadata),
            let earlier = prior.root["Sync"] as? NSDictionary, earlier.isEqual(metadata),
            let reading = old.special.first(where: { $0["Title"] as? String == "com.apple.ReadingList" })
                as? NSDictionary,
            let liveReading = snap.safari.special.first(where: {
                $0["Title"] as? String == "com.apple.ReadingList"
            }) as? NSDictionary,
            reading.isEqual(liveReading)
        else { throw Problem("账户、书签、阅读列表或 iCloud 进度已变化，未恢复旧版基线") }
        var former = Set<String>()
        try ServerCoverage.walk(old.bar + old.other + old.mobile) { node in
            if let id = ServerCoverage.serverID(node) { former.insert(id) }
        }
        var legacy = true
        try ServerCoverage.walk(snap.safari.bar + snap.safari.other + snap.safari.mobile) { node in
            if let id = ServerCoverage.serverID(node), former.contains(id) { legacy = false }
            if let date = node["dateAdded"] as? Date, abs(date.timeIntervalSince1970 - archive.created) < 300 {
                return
            }
            legacy = false
        }
        guard legacy, snap.tree.count == state.initialBookmarks else {
            throw Problem("书签并非旧版首次写入的原批次，已保护现有数据")
        }
        try writeData(snap.bytes, to: marker)
        guard try Data(contentsOf: marker) == snap.bytes, try Data(contentsOf: p.bookmarks) == snap.bytes,
            try ChromeSource(p, name: state.profile).tree == snap.chrome.tree,
            sha(bytes) == archive.bookmarkSHA, !running()
        else { throw Problem("恢复前书签有并发变更，操作已中止") }
        try writeData(bytes, to: p.bookmarks)
        guard try Data(contentsOf: p.bookmarks) == bytes else { throw Problem("恢复后数据有变化，请检查 Safari") }
    }
}
