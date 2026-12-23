import Foundation

extension Paths {
    var verifyRequest: URL { app.appendingPathComponent("verify-now") }
    var comparison: URL { app.appendingPathComponent("verification.json") }
}

// Keep exact visit equality separate from URL overlap. Matching an address
// twice does not establish a matching timestamp, or delivery by this app.
struct HistoryComparison: Codable {
    var chrome = 0
    var safari = 0
    var exact = 0
    var sameURL = 0
    var chromeDetails: [String: Int]?
    var safariDetails: [String: Int]?
    var chromeUnpaired: Int { chrome - exact - sameURL }
    var safariUnpaired: Int { safari - exact - sameURL }
}

// Intentionally omit URLs, titles and per-visit identifiers from the report.
struct Verification: Codable {
    var checkedAt = Int(Date().timeIntervalSince1970)
    var safariServerMetadata: ServerCoverage?
    var safariServerRecords: RecordVerification?
    var repeatedFavoriteGroups: [[Int]]?
    var nativeImportPending = false
    var nativeServerDataChanged: Bool?
    var nativeBatchFreshNodes: Int?
    var nativeSourceStillMatches: Bool?
    var chromeBookmarks = 0
    var safariBookmarks = 0
    var chromeFolders = 0
    var safariFolders = 0
    var bookmarkTreeEqual = false
    var bookmarkBarEqual = false
    var otherBookmarksEqual = false
    var mobileBookmarksEqual = false
    var extensionMatchesChrome: Bool?
    var extensionBoundToProfile: Bool?
    var storesMatch = false
    var discardedBookmarkURLsPresent = 0
    var originalBookmarkCount = 0
    var originalVisitCount: Int64 = 0
    var backupVerified = false
    var readingListPreserved = false
    var chromeTotalVisits = 0
    var chromeWebVisits = 0
    var chromeExcluded = 0
    var chromeExcludedByReason = [String: Int]()
    var chromeOrphanVisits = 0
    var safariTotalVisits = 0
    var safariOrphanVisits = 0
    var chromeUniqueURLs = 0
    var safariUniqueURLs = 0
    var missingInSafari = 0
    var onlyInSafari = 0
    var unmatchedSameURL: Int?
    var chromeInitialVisitsNoLongerPresent: Int?
    var missingInitialVisits = 0
    var unmatchedOriginalRange = 0
    var initialTitlesOrVisitsDiffer = 0
    var matchedVisits = 0
    var chromeNewerVisits = 0
    var safariNewerVisits = 0
    var chromeIntegrity = false
    var safariIntegrity = false
    var initialVisits = 0
    var incrementalStart: Bool?
    var direction: SyncDirection?
    var recent: HistoryComparison?
    var allVisits: HistoryComparison {
        HistoryComparison(
            chrome: chromeWebVisits, safari: safariTotalVisits, exact: matchedVisits,
            sameURL: unmatchedSameURL ?? 0)
    }
    var pendingSafari = 0
    var historyCountsIncorrect = 0
    var beforeAndAfterStable = false
    var excludedSummary: String {
        if chromeExcluded == 0 { return "所有 Chrome 访问均在本次核对范围内。" }
        let categories = chromeExcludedByReason.keys.sorted().map {
            "\($0) \(chromeExcludedByReason[$0] ?? 0) 条"
        }.joined(separator: "、")
        return "Chrome 另有 \(chromeExcluded) 条不在网页同步范围内（\(categories)）。"
    }
    var heading: String {
        if !beforeAndAfterStable { return "核对期间数据有变化，请重新核对" }
        if nativeImportPending { return "原生导入仍在进行，书签回写受保护" }
        if !bookmarkTreeEqual { return "两边书签有差异" }
        if !backupVerified || !readingListPreserved || discardedBookmarkURLsPresent != 0 {
            return "书签一致，请检查备份或保留项目"
        }
        if clean { return "两边的本机书签与网页访问一致" }
        return "两边书签一致，请查看历史记录差异"
    }
    var hasServerVersions: Bool {
        guard let records = safariServerRecords, beforeAndAfterStable, !nativeImportPending,
            bookmarkTreeEqual, safariBookmarks > 0
        else { return false }
        return records.bookmarks == safariBookmarks && records.folders == safariFolders
            && records.distinctRecords == safariBookmarks + safariFolders
    }
    var recordSummary: String {
        guard let records = safariServerRecords else { return "暂未核对服务器版本" }
        let date = Date(timeIntervalSince1970: TimeInterval(checkedAt))
        let stamp = date.formatted(date: .abbreviated, time: .shortened)
        return
            "上次核对 \(stamp)\n有服务器版本的书签 \(records.bookmarks)/\(safariBookmarks)，文件夹 \(records.folders)/\(safariFolders)"
    }
    var summary: String {
        let bookmarks = bookmarkTreeEqual ? "层级、顺序和内容一致" : "层级、顺序或内容有差异"
        return """
            书签 · Chrome \(chromeBookmarks) 个，Safari \(safariBookmarks) 个，\(bookmarks)
            CloudKit 服务器版本 · 书签 \(safariServerRecords?.bookmarks ?? 0) / \(safariBookmarks)，文件夹 \(safariServerRecords?.folders ?? 0) / \(safariFolders)
            根据 Safari 本机保存的服务器版本核对。其他设备是否收到需另行确认。
            网页访问 · Chrome \(chromeWebVisits) 条，Safari \(safariTotalVisits) 条
            同网址同时间 \(matchedVisits) 条，仅 Chrome \(missingInSafari) 条，仅 Safari \(onlyInSafari) 条
            其中 \(unmatchedSameURL ?? 0) 对网址相同、时间不同。Chrome 首次批次的网页访问比导入时少 \(chromeInitialVisitsNoLongerPresent ?? 0) 条。
            \(excludedSummary)
            后续单边清理历史、网页改名或浏览器记录时间不同均可造成差异。
            """
    }
    var clean: Bool {
        !nativeImportPending && bookmarkTreeEqual && backupVerified && readingListPreserved
            && discardedBookmarkURLsPresent == 0
            && chromeIntegrity && safariIntegrity && chromeOrphanVisits == 0 && safariOrphanVisits == 0
            && historyCountsIncorrect == 0 && missingInSafari == 0 && onlyInSafari == 0
            && unmatchedOriginalRange == 0 && missingInitialVisits == 0 && initialTitlesOrVisitsDiffer == 0
            && beforeAndAfterStable && pendingSafari == 0
    }
}

// Do not expose arbitrary protocol names, file paths or extension IDs in reports.
private func excludedReason(_ visit: Visit) -> String {
    guard visit.time.isFinite, visit.time > -978_307_200, visit.time < 1e11 else { return "时间无效" }
    switch visit.url.prefix(24).split(separator: ":", maxSplits: 1).first?.lowercased() {
    case "http", "https": return "网页地址无效"
    case "chrome", "chrome-untrusted", "about", "devtools": return "浏览器内部页面"
    case "chrome-extension": return "扩展程序页面"
    case "file": return "本地文件"
    case "data", "blob": return "内嵌或临时资源"
    case "ftp": return "FTP"
    case "view-source": return "查看源代码"
    default: return "其他非网页地址"
    }
}

private struct VisitIdentity: Hashable {
    let url: String
    let micros: Int64
    init(_ v: Visit) throws {
        let value = (v.time * 1_000_000).rounded()
        guard let safe = Int64(exactly: value) else { throw Problem("访问时间无效，无法核对") }
        url = v.url
        micros = safe
    }
}

// Pair successful visits first, then classify only the surplus. The private
// dictionary keys never escape into the report. Each reason is a fixed label.
private struct RecentVisits {
    var chrome = [VisitIdentity: [String]]()
    var safari = [VisitIdentity: [String]]()
    func result(chromeURLs: Set<String>, safariURLs: Set<String>) -> HistoryComparison {
        var r = HistoryComparison()
        var c = [String: [String]]()
        var s = [String: [String]]()
        for key in Set(chrome.keys).union(safari.keys) {
            let a = chrome[key] ?? []
            let b = safari[key] ?? []
            let n = min(a.count, b.count)
            r.chrome += a.count
            r.safari += b.count
            r.exact += n
            guard a.count != b.count else { continue }
            let remainder = (a.count > b.count ? a : b).sorted().dropFirst(n).map {
                $0.isEmpty && n > 0 ? "同网址同时间重复" : $0
            }
            if a.count > b.count {
                c[key.url, default: []].append(contentsOf: remainder)
            } else {
                s[key.url, default: []].append(contentsOf: remainder)
            }
        }
        var onlyChrome = [String: Int]()
        var onlySafari = [String: Int]()
        for url in Set(c.keys).union(s.keys) {
            let a = c[url] ?? []
            let b = s[url] ?? []
            let n = min(a.count, b.count)
            r.sameURL += n
            let seen = (a.count > b.count ? safariURLs : chromeURLs).contains(url)
            let fallback = seen ? "另一边有同网址" : "另一边没有此网址"
            for reason in (a.count > b.count ? a : b).sorted().dropFirst(n) {
                let label = reason.isEmpty ? fallback : reason
                if a.count > b.count {
                    onlyChrome[label, default: 0] += 1
                } else {
                    onlySafari[label, default: 0] += 1
                }
            }
        }
        r.chromeDetails = onlyChrome
        r.safariDetails = onlySafari
        return r
    }
}

private func compareVisits(_ p: Paths, _ db: DB, _ chromeURL: URL, _ state: SyncState, _ r: inout Verification)
    throws
{
    // Compare visit multisets, including repeated visits within the same second.
    // Check the original cutover separately so new browsing is never reported as old-data leakage.
    var visits = [VisitIdentity: Int]()
    var recent = RecentVisits()
    var unmatchedSafari = [String: Int]()
    var originals = [VisitIdentity: [String]]()
    var unique = Set<String>()
    try withChromeHistory(chromeURL, p) { chrome in
        r.chromeIntegrity = try chrome.strings("PRAGMA quick_check") == ["ok"]
        r.chromeTotalVisits = Int(try chrome.int("SELECT COUNT(*) FROM visits"))
        try chromeVisits(chrome, since: 0) { visit in
            if !visit.web {
                r.chromeExcluded += 1
                r.chromeExcludedByReason[excludedReason(visit), default: 0] += 1
                return
            }
            let id = try VisitIdentity(visit)
            r.chromeWebVisits += 1
            unique.insert(visit.url)
            visits[id, default: 0] += 1
            if state.incrementalStart != true && visit.id <= state.initial.chromeID {
                originals[id, default: []].append(visit.title)
            } else if visit.id > state.initial.chromeID {
                r.chromeNewerVisits += 1
                var reason = ""
                if let cutover = state.chromeSince, visit.time < cutover {
                    reason = "早于启用时间"
                } else if visit.id > state.chromeID && state.mode.writesSafari {
                    reason = "尚未处理"
                }
                recent.chrome[id, default: []].append(reason)
            }
        }
        r.chromeOrphanVisits = r.chromeTotalVisits - r.chromeWebVisits - r.chromeExcluded
    }
    r.chromeUniqueURLs = unique.count
    let chromeURLs = unique
    unique.removeAll()
    r.safariIntegrity =
        try db.strings("PRAGMA quick_check") == ["ok"] && db.strings("PRAGMA foreign_key_check").isEmpty
    r.safariTotalVisits = Int(try db.int("SELECT COUNT(*) FROM history_visits"))
    r.historyCountsIncorrect = Int(
        try db.int(
            """
            SELECT COUNT(*) FROM history_items AS h
            LEFT JOIN (SELECT history_item, COUNT(*) n FROM history_visits GROUP BY history_item) AS v
            ON v.history_item=h.id WHERE v.n IS NULL OR h.visit_count!=v.n
            """))
    let rows = try db.stmt(safariSQL)
    var joined = 0
    while try rows.next() {
        joined += 1
        let visit = safariVisit(rows)
        let id = try VisitIdentity(visit)
        unique.insert(visit.url)
        if let count = visits[id], count > 0 {
            r.matchedVisits += 1
            if count == 1 { visits.removeValue(forKey: id) } else { visits[id] = count - 1 }
        } else {
            r.onlyInSafari += 1
            unmatchedSafari[visit.url, default: 0] += 1
        }
        if state.incrementalStart != true && visit.id <= state.initial.safariID {
            if var titles = originals[id], !titles.isEmpty {
                if let i = titles.firstIndex(of: visit.title) {
                    titles.remove(at: i)
                } else {
                    titles.removeLast()
                    r.initialTitlesOrVisitsDiffer += 1
                }
                if titles.isEmpty { originals.removeValue(forKey: id) } else { originals[id] = titles }
            } else {
                r.unmatchedOriginalRange += 1
            }
        } else if visit.id > state.initial.safariID {
            r.safariNewerVisits += 1
            var reason = ""
            if rows.i(4) != 1 {
                reason = "页面未成功加载"
            } else if !visit.web {
                reason = "非网页访问"
            } else if visit.time < (state.safariSince ?? state.started) {
                reason = "早于启用时间"
            } else if visit.time > Date().timeIntervalSinceReferenceDate + 300 {
                reason = "访问时间异常"
            } else if visit.id > state.safariID && state.mode.writesChrome {
                reason = "尚未处理"
            }
            recent.safari[id, default: []].append(reason)
        }
    }
    r.safariUniqueURLs = unique.count
    r.safariOrphanVisits = r.safariTotalVisits - joined
    r.missingInSafari = visits.values.reduce(0, +)
    // Count URL-only overlap separately. It is never credited as a timestamp match.
    var sameURL = 0
    for (visit, count) in visits {
        let paired = min(count, unmatchedSafari[visit.url] ?? 0)
        if paired > 0 {
            sameURL += paired
            unmatchedSafari[visit.url, default: 0] -= paired
        }
    }
    r.unmatchedSameURL = sameURL
    r.recent = recent.result(chromeURLs: chromeURLs, safariURLs: unique)
    r.missingInitialVisits = originals.values.reduce(0) { $0 + $1.count }
    r.initialTitlesOrVisitsDiffer += r.unmatchedOriginalRange + r.missingInitialVisits
    let expected = state.initial.imported
    let available = r.chromeWebVisits - r.chromeNewerVisits
    r.chromeInitialVisitsNoLongerPresent = max(0, expected - available)
    if available < expected { r.missingInitialVisits += expected - available }
}

private struct NativeBatchRef: Decodable { let batch: String }

func compareStores(_ p: Paths) throws -> Verification {
    guard exists(p.initialDone), !exists(p.journal), !exists(p.restore) else { throw Problem("首次导入尚未完成") }
    let state = try read(SyncState.self, p.state)
    let source = try p.profile(state.profile).appendingPathComponent("History")
    let files = [
        source, URL(fileURLWithPath: source.path + "-wal"), p.history,
        URL(fileURLWithPath: p.history.path + "-wal"), p.bookmarks,
        try p.profile(state.profile).appendingPathComponent(state.sourceFile),
    ]
    let start = files.map(SeenFiles.init)
    let snapshot = try Snapshot(p, state)
    let archive = try read(Archive.self, p.backup.appendingPathComponent("manifest.json"))
    var r = Verification()
    r.direction = state.mode
    r.incrementalStart = state.incrementalStart
    r.originalBookmarkCount = archive.bookmarks
    r.originalVisitCount = archive.visits
    r.initialVisits = state.initial.imported
    r.pendingSafari = state.pending.count
    try archive.verify(p.backup)
    r.backupVerified = true
    let old = try SafariDocument(Data(contentsOf: p.backup.appendingPathComponent("Bookmarks.plist")))
    func reading(_ document: SafariDocument) -> NSArray {
        document.special.filter { ($0["Title"] as? String) == "com.apple.ReadingList" } as NSArray
    }
    r.readingListPreserved = reading(old).isEqual(reading(snapshot.safari))
    let c = snapshot.chrome.tree
    let s = snapshot.tree
    // Use only verified complete subtree matches. No addresses or names in the audit.
    var groups = [String: [Int]]()
    for (position, item) in s.bar.enumerated() {
        groups[try digest(item), default: []].append(position)
    }
    r.repeatedFavoriteGroups = groups.values.filter { indices in
        guard indices.count > 1, let first = indices.first else { return false }
        return indices.allSatisfy { s.bar[$0] == s.bar[first] }
    }.sorted { $0[0] < $1[0] }
    r.safariServerMetadata = try ServerCoverage(snapshot.safari)
    r.nativeImportPending = exists(p.nativePlan)
    var batchStarted: Int?
    // Resolve a finished batch only through its own validated snapshot directory.
    if let last = try? read(NativeBatchRef.self, p.nativeReport),
        last.batch.range(of: #"^[0-9]{13}-[A-F0-9-]{36}$"#, options: .regularExpression) != nil,
        let plan = try? read(
            NativePlan.self,
            p.saved.appendingPathComponent(last.batch).appendingPathComponent("NativePlan.json")),
        plan.batch == last.batch, let now = try? NativeReport(p, plan, snapshot)
    {
        if now.sourceStable { batchStarted = plan.created }
        r.nativeServerDataChanged = now.changedServerData
        r.nativeBatchFreshNodes = now.newNodes
        r.nativeSourceStillMatches = now.sourceStable
    }
    r.safariServerRecords = try RecordVerification(snapshot.safari, since: batchStarted)
    r.chromeBookmarks = c.count
    r.safariBookmarks = s.count
    r.chromeFolders = c.entries - c.count
    r.safariFolders = s.entries - s.count
    r.bookmarkBarEqual = c.bar == s.bar
    r.otherBookmarksEqual = c.other == s.other
    r.mobileBookmarksEqual = c.mobile == s.mobile
    r.bookmarkTreeEqual = c == s && snapshot.c == snapshot.s
    r.discardedBookmarkURLsPresent = archive.discarded.intersection(s.tokens).count
    if fresh(p.hello, 10), let h = try? read(Hello.self, p.hello) {
        // The first comparison can run before the first steady-state tick has bound
        // the instance. Report the browser's content and its binding separately.
        r.extensionMatchesChrome = h.digest == snapshot.c
        if let instance = state.instance {
            r.extensionBoundToProfile = h.instance == instance
        }
    }
    let db = try DB(p.history)
    try db.exec("BEGIN")
    try compareVisits(p, db, snapshot.chrome.history, state, &r)
    try db.exec("COMMIT")
    r.beforeAndAfterStable = start == files.map(SeenFiles.init)
    r.storesMatch = r.clean
    return r
}
