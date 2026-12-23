import Foundation

struct Decision: Codable {
    let chrome: String
    let safari: String
    let keep: String
}
struct SeenFiles: Equatable {
    let date: Date?
    let size: Int64
    let inode: UInt64
    init(_ url: URL) {
        let attrs = try? fm.attributesOfItem(atPath: url.path)
        date = attrs?[.modificationDate] as? Date
        size = (attrs?[.size] as? NSNumber)?.int64Value ?? -1
        inode = (attrs?[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
    }
}
struct Snapshot {
    let chrome: ChromeSource
    let safari: SafariDocument
    let tree: Tree
    let bytes: Data
    let c: String
    let s: String
    init(_ p: Paths, _ state: SyncState) throws {
        chrome = try ChromeSource(
            p, name: state.profile, allowEmpty: state.incrementalStart == true || state.mode == .toChrome)
        guard chrome.file.lastPathComponent == state.sourceFile else { throw Problem("Chrome 书签存储已切换，暂停同步") }
        try regular(p.bookmarks)
        bytes = try Data(contentsOf: p.bookmarks)
        safari = try SafariDocument(bytes)
        tree = try safari.tree
        c = try digest(chrome.tree)
        s = try digest(tree)
    }
}

final class SyncEngine {
    let p: Paths
    let migration: Migration
    var nativeCheck: NativeReport?
    var bookmarkWriter: BookmarkWriter?
    var automationIssue: (batch: String, message: String)?
    var lastCloud: (batch: String, count: Int, verified: Int, started: Int, kind: BookmarkKind)?
    var snap: Snapshot?
    private var archive: Archive?
    private var stamp = [SeenFiles]()
    var historyStamp = [SeenFiles]()
    private var fullyChecked = Date.distantPast
    init(_ paths: Paths, safariRunning: @escaping () -> Bool) {
        p = paths
        migration = Migration(paths, safariRunning: safariRunning)
    }
    func report(_ state: SyncState, _ text: String, _ phase: String, _ connected: Bool) -> Report {
        var r = Report(message: text, phase: phase)
        r.direction = state.mode
        r.incrementalStart = state.incrementalStart
        r.profile = state.profile
        r.extensionConnected = connected
        r.counts = [
            "bookmarks": state.bookmarkCount, "initialBookmarks": state.initialBookmarks,
            "initialVisits": state.initial.imported, "skipped": state.initial.skipped,
            "newChromeVisits": state.forwarded, "newSafariVisits": state.returned,
            "queued": state.pending.count, "lastSync": Int(state.lastSync),
        ]
        if let snap {
            r.counts["chromeBookmarks"] = snap.chrome.tree.count
            r.counts["safariBookmarks"] = snap.tree.count
        }
        if phase == "native", let n = nativeCheck ?? (try? read(NativeReport.self, p.nativeReport)) {
            let receipt = try? read(BookmarkDispatch.self, p.automaticReceipt)
            let dispatched = receipt?.batch == n.batch
            if automationIssue?.batch == n.batch && (!dispatched || receipt?.copyOnly == true) {
                r.counts["automaticRetry"] = 1
            } else if dispatched && n.sourceStable && automationIssue?.batch != n.batch,
                let receipt, Date().timeIntervalSince1970 - Double(receipt.started) < 12
            {
                r.counts["automaticInFlight"] = 1
            }
            r.counts["nativeStale"] = n.sourceStable ? 0 : 1
            r.counts["stagedBookmarks"] = n.targetBookmarks
            r.counts["nativeLocal"] = n.current.links
            r.counts["nativeMatched"] = n.matchingLinks
            r.counts["nativeFreshNodes"] = n.newNodes
            r.counts["nativeMarked"] = n.markedTitles ?? 0
            r.counts["nativeTitlesLeft"] = n.remainingTitles ?? 0
            if let place = n.nextTitleLocation { r.fields["nativeTitleLocation"] = [place] }
            if let place = n.additionLocation { r.fields["nativeAdditionLocation"] = [place] }
        }
        if let c = lastCloud {
            r.fields["automaticKind"] = [c.kind.rawValue]
            r.counts[c.kind == .add ? "automaticAdded" : "automaticChanged"] = c.count
            r.counts["automaticVerified"] = c.verified
            r.counts["automaticStarted"] = c.started
        }
        if let a = archive {
            r.counts["replacedBookmarks"] = a.bookmarks
            r.counts["replacedVisits"] = Int(a.visits)
        }
        return r
    }
    func tick(force: Bool = false, profile setupProfile: String? = nil) throws -> Report {
        try privateDir(p.channel)
        if exists(p.journal) { try migration.recover() }
        if exists(p.restore) {
            guard !exists(p.nativePlan) else { throw Problem("原生导入期间不允许覆盖恢复") }
            try migration.restoreOriginal()
            snap = nil
        }
        if exists(p.app.appendingPathComponent("restored.json")) {
            return Report(message: "原 Safari 已恢复 · 已停用同步", phase: "restored")
        }
        if exists(p.paused) {
            try removeIfPresent(p.online)
            if let state = try? read(SyncState.self, p.state) {
                let hello = fresh(p.hello, 7) ? try? read(Hello.self, p.hello) : nil
                return report(state, "同步已暂停", "paused", hello != nil && state.instance == hello?.instance)
            }
            return Report(message: "同步已暂停", phase: "paused")
        }
        if !exists(p.state) {
            if !exists(p.request) && !exists(p.initialDone) && !exists(p.backup) && !exists(p.nativePlan) {
                return setupReport(profile: setupProfile)
            }
            guard exists(p.request), !exists(p.initialDone), !exists(p.backup) else {
                throw Problem("未发现有效的首次导入请求，禁止覆盖")
            }
            let request = try read(FirstRequest.self, p.request)
            let profiles = try p.profiles()
            guard !profiles.isEmpty else { throw Problem("未找到可用的 Chrome 个人资料") }
            _ = try p.profile(request.profile)
            if profiles != [request.profile]
                && !(profiles.contains(request.profile)
                    && exists(p.app.appendingPathComponent("selected-" + request.profile)))
            {
                var r = Report(message: "请选择一个 Chrome 个人资料", phase: "profiles")
                r.fields["profiles"] = profiles
                return r
            }
            let state = try migration.run(request)
            archive = try read(Archive.self, p.backup.appendingPathComponent("manifest.json"))
            return report(state, "历史已导入 · 书签等待 Safari 原生导入", "native", false)
        }
        guard exists(p.initialDone) else { throw Problem("缺少首次提交标记，已保护浏览器") }
        var state = try read(SyncState.self, p.state)
        guard state.version == 1 else { throw Problem("状态版本不匹配") }
        guard state.mode.writesChrome || (state.pending.isEmpty && !exists(p.out)),
            state.mode.writesSafari || (!exists(p.nativePlan) && !exists(p.recoverBookmarks))
        else { throw Problem("有与当前方向不符的操作，已暂停写入") }
        if !state.mode.writesSafari { try removeIfPresent(p.nativeRequest) }
        if archive == nil { archive = try read(Archive.self, p.backup.appendingPathComponent("manifest.json")) }
        if exists(p.recoverBookmarks) {
            let token = try read(String.self, p.recoverBookmarks)
            try removeIfPresent(p.recoverBookmarks)
            let plan = try read(NativePlan.self, p.nativePlan)
            guard token == plan.batch else { throw Problem("恢复请求与当前批次不符") }
            try plan.recoverLegacyBookmarks(p, state, running: migration.running)
            snap = nil
        }
        let initial = state
        if let cmd = try readOutgoing(), exists(p.receipt) {
            let receipt = try read(Receipt.self, p.receipt)
            if receipt.id == cmd.id, receipt.instance == cmd.instance, state.lastCommand != cmd.id {
                if receipt.failure == nil, let desired = cmd.tree, receipt.digest == cmd.target {
                    let current = try ChromeSource(p, name: state.profile)
                    if current.tree != desired && fresh(p.receipt, 30) {
                        return report(state, "等待 Chrome 将书签保存到磁盘", "pending", fresh(p.hello, 7))
                    }
                    if current.tree != desired {
                        try removeIfPresent(p.out)
                        try removeIfPresent(p.receipt)
                        throw Problem("Chrome 落盘结果有变化，请检查两边书签")
                    }
                }
                try accept(receipt, cmd, &state)
                state.lastCommand = cmd.id
                state.lastSync = Date().timeIntervalSince1970
                try save(state, p.state)
            }
            try removeIfPresent(p.out)
            try removeIfPresent(p.receipt)
            if receipt.failure != nil { throw Problem("Chrome 写入未完成，已保留原数据和队列") }
        }
        let profile = try p.profile(state.profile)
        let files = [
            p.bookmarks, profile.appendingPathComponent("Bookmarks"),
            profile.appendingPathComponent("AccountBookmarks"),
        ].map(SeenFiles.init)
        let full = force || Date().timeIntervalSince(fullyChecked) > 60
        let changed = files != stamp || full || snap == nil
        if changed {
            snap = try Snapshot(p, state)
            stamp = files
        }
        guard let snap else { throw Problem("书签读取失败") }
        let hello = fresh(p.hello, 7) ? try? read(Hello.self, p.hello) : nil
        if let h = hello, state.instance == nil, h.digest == snap.c, UUID(uuidString: h.instance) != nil {
            state.instance = h.instance
            try save(state, p.state)
        }
        let connected = hello != nil && state.instance == hello?.instance
        if connected { try touch(p.online) } else { try removeIfPresent(p.online) }
        if let inflight = try readOutgoing() {
            if connected && state.instance == inflight.instance
                && (inflight.tree == nil || inflight.target == snap.s)
            {
                try touch(p.out)
                return report(state, "等待 Chrome 确认写入", "pending", connected)
            }
            if fresh(p.out, 12) { return report(state, "正在等待扩展重连", "pending", connected) }
            try removeIfPresent(p.out)
        }
        let hist = [
            snap.chrome.history, p.history, URL(fileURLWithPath: snap.chrome.history.path + "-wal"),
            URL(fileURLWithPath: p.history.path + "-wal"),
        ].map(SeenFiles.init)
        if full || hist != historyStamp || historyStamp.isEmpty {
            let more = try updateHistory(&state, snap.chrome.history)
            if state.chromeID != initial.chromeID || state.safariID != initial.safariID
                || state.pending.count != initial.pending.count
            {
                if state.forwarded != initial.forwarded { state.lastSync = Date().timeIntervalSince1970 }
                try save(state, p.state)
            }
            historyStamp = more ? [] : hist
            if full { fullyChecked = Date() }
        }
        do { try cloudStatus(snap, changed: changed) } catch { lastCloud = nil }
        let needsChrome = state.mode.writesChrome && !connected
        var message = needsChrome ? (hello == nil ? "等待 Chrome 扩展" : "Chrome 扩展与资料不匹配") : state.mode.title
        var phase = needsChrome ? (state.mode == .both ? "forward" : "pending") : "active"
        if let result = try checkNative(snap, &state, changed: changed) {
            phase = result.1
            message = result.0
        } else if snap.c == snap.s {
            if state.baseline != snap.c {
                state.baseline = snap.c
                state.bookmarkCount = snap.tree.count
                state.lastSync = Date().timeIntervalSince1970
                try save(state, p.state)
            }
            try removeIfPresent(p.resolve)
        } else {
            let result = try reconcile(snap, &state, connected ? hello : nil)
            message = result.0
            phase = result.1
        }
        if state.mode.writesChrome && connected && !exists(p.out) && !state.pending.isEmpty {
            try enqueueHistory(&state, snap.c)
        }
        return report(state, message, phase, connected)
    }
    func readOutgoing() throws -> Command? {
        if !exists(p.out) { return nil }
        return try read(Command.self, p.out)
    }
    func queue(_ command: Command) throws {
        let data = try JSONEncoder().encode(command)
        guard data.count < 1_030_000 else { throw Problem("反向同步内容超出本机通信单次限制") }
        try removeIfPresent(p.receipt)
        try writeData(data, to: p.out)
    }
    func accept(_ ack: Receipt, _ cmd: Command, _ state: inout SyncState) throws {
        guard state.instance == cmd.instance else { throw Problem("扩展身份不符") }
        if let desired = cmd.target, let tree = cmd.tree, ack.failure == nil {
            guard ack.digest == desired else { throw Problem("Chrome 书签回读校验失败") }
            state.baseline = desired
            state.bookmarkCount = tree.count
            try removeIfPresent(p.resolve)
        }
        for sent in ack.sent {
            guard let v = cmd.items.first(where: { $0.key == sent.key }), sent.time.isFinite else {
                throw Problem("扩展回执无效")
            }
            state.pending.removeAll { $0.key == sent.key }
            state.echoes.append(Echo(hash: sha(Data(v.url.utf8)), time: sent.time / 1000 - 978_307_200))
            state.returned += 1
        }
        historyStamp = []
    }
    func reconcile(_ snap: Snapshot, _ state: inout SyncState, _ hello: Hello?) throws -> (String, String) {
        let c = snap.c
        let s = snap.s
        let cChanged = state.baseline != c
        let sChanged = state.baseline != s
        let decision = try? read(Decision.self, p.resolve)
        let override = decision.flatMap {
            $0.chrome == c && $0.safari == s && state.mode.permits(source: $0.keep) ? $0.keep : nil
        }
        let useChrome =
            override.map { $0 == "chrome" } ?? (state.mode == .toSafari || (state.mode == .both && cChanged))
        if override == nil && ((state.mode == .toSafari && sChanged) || (state.mode == .toChrome && cChanged)) {
            return (state.baseline == "review" ? "两边的书签不同" : "目标浏览器的书签有更改", "conflict")
        }
        let target = useChrome ? snap.chrome.tree : snap.tree
        let previous = useChrome ? snap.tree : snap.chrome.tree
        let lost = previous.tokens.subtracting(target.tokens).count
        let large = target.count == 0 || lost > max(8, previous.count / 4)
        let stale =
            !useChrome && state.incrementalStart != true
            && (archive?.oldDigest == s
                || !(archive?.discarded.isDisjoint(with: target.tokens.subtracting(previous.tokens)) ?? true))
        if target.count == 0 { return ("来源没有书签，已保护另一边", "conflict") }
        if override == nil && state.baseline == "review" { return ("两边的书签不同", "conflict") }
        if override == nil && (large || stale || (sChanged && cChanged)) {
            return (stale ? "检测到旧 Safari 书签回流，已拦截" : "书签有冲突或大量删除，等待选择", "conflict")
        }
        if useChrome {
            try NativePlan.prepare(
                p, snap, reason: "chrome-change", automatic: override == nil && !exists(p.manualOnly))
            nativeCheck = nil
            try removeIfPresent(p.resolve)
            if override == nil, let message = try tryAutomatic(read(NativePlan.self, p.nativePlan), snap, state)
            {
                return (message, "native")
            }
            if try read(NativeReport.self, p.nativeReport).additionLocation != nil {
                return ("Chrome 新增 1 个书签 · 等待 Safari 原生导入", "native")
            }
            return ("Chrome 书签有更新 · 等待 Safari 原生导入", "native")
        }
        guard let h = hello, h.digest == c else { return ("Safari 书签有更新 · 等待 Chrome 扩展", "pending") }
        try backupBookmarks(snap)
        try queue(
            Command(
                id: UUID().uuidString, instance: h.instance, expected: c, target: s, tree: snap.tree, items: [])
        )
        return ("正在更新 Chrome 书签", "pending")
    }
    func backupBookmarks(_ snap: Snapshot) throws {
        try privateDir(p.saved)
        let folder = p.saved.appendingPathComponent(
            String(Int(Date().timeIntervalSince1970 * 1000)) + "-" + UUID().uuidString)
        try privateDir(folder)
        try writeData(snap.bytes, to: folder.appendingPathComponent("Bookmarks.plist"))
        try save(snap.chrome.tree, folder.appendingPathComponent("Chrome.json"))
        let dirs = try fm.contentsOfDirectory(at: p.saved, includingPropertiesForKeys: nil).filter {
            $0.lastPathComponent.range(of: #"^[0-9]{13}-[A-F0-9-]{36}$"#, options: .regularExpression) != nil
        }.sorted { $0.path > $1.path }
        for old in dirs.dropFirst(12) { try removeIfPresent(old) }
    }
    func choose(_ keep: String, expected: Snapshot? = nil) throws {
        let state = try read(SyncState.self, p.state)
        guard state.mode.permits(source: keep), !exists(p.nativePlan), !exists(p.out), !exists(p.paused)
        else { throw Problem("当前同步方向或任务不允许此操作") }
        let v = try Snapshot(p, state)
        if let expected, expected.c != v.c || expected.s != v.s { throw Problem("书签已变化，请重新确认") }
        guard (keep == "chrome" ? v.chrome.tree : v.tree).count > 0 else { throw Problem("不能用空书签覆盖另一边") }
        try save(Decision(chrome: v.c, safari: v.s, keep: keep), p.resolve)
    }
    func updateHistory(_ state: inout SyncState, _ history: URL) throws -> Bool {
        var next = [Visit]()
        if state.mode.writesSafari {
            try withChromeHistory(history, p) { chrome in
                let high = try lastID(chrome, chrome: true)
                if high < state.chromeID { state.chromeID = 0 }
                try chromeVisits(chrome, since: state.chromeID, limit: 2000) { next.append($0) }
            }
        }
        if !state.mode.writesChrome && next.isEmpty { return false }
        let db = try DB(p.history, write: state.mode.writesSafari)
        try historySchema(db)
        let now = Date().timeIntervalSinceReferenceDate
        state.echoes.removeAll { $0.time < now - 86400 }
        if next.isEmpty && (try? lastID(db, chrome: false)) == state.safariID { return false }
        // If the process stopped after COMMIT but before saving the cursor, do not send
        // the same visits straight back to Chrome on the next tick.
        let replay = Set(next.filter(\.web).map { "\($0.time.bitPattern)|\($0.url)" })
        try db.transaction(immediate: state.mode.writesSafari) {
            let safariHigh = try lastID(db, chrome: false)
            if safariHigh < state.safariID { state.safariID = 0 }
            if state.mode.writesChrome {
                let s = try db.stmt(safariSQL + " WHERE v.id > ? AND v.load_successful=1 ORDER BY v.id")
                try s.bind([.i(state.safariID)])
                while try s.next() {
                    let v = safariVisit(s)
                    if v.web && v.time >= (state.safariSince ?? state.started) && v.time <= now + 300
                        && !replay.contains("\(v.time.bitPattern)|\(v.url)")
                    {
                        state.pending.append(PendingVisit(id: v.id, key: v.key))
                    }
                }
            }
            guard state.mode.writesSafari else {
                state.safariID = safariHigh
                return
            }
            let writer = try HistoryWriter(db)
            var inserted = false
            for v in next {
                state.chromeID = v.id
                guard v.web, v.time >= (state.chromeSince ?? -.infinity) else { continue }
                if !state.echoes.isEmpty {
                    let hashed = sha(Data(v.url.utf8))
                    if let i = state.echoes.firstIndex(where: { $0.hash == hashed && abs($0.time - v.time) < 3 }
                    ) {
                        state.echoes.remove(at: i)
                        continue
                    }
                }
                if try writer.insert(v, dedupe: true) {
                    state.forwarded += 1
                    inserted = true
                }
            }
            if inserted { try writer.finish() }
            state.safariID = try lastID(db, chrome: false)
        }
        return next.count == 2000
    }
    func enqueueHistory(_ state: inout SyncState, _ expected: String) throws {
        guard state.mode.writesChrome, let instance = state.instance else { return }
        let db = try DB(p.history)
        let s = try db.stmt(safariSQL + " WHERE v.id=? AND v.load_successful=1")
        var items = [OutVisit]()
        var skip = Set<String>()
        var bytes = 0
        for v in state.pending.prefix(60) {
            try s.bind([.i(v.id)])
            if try s.next() {
                let visit = safariVisit(s)
                if visit.key == v.key && visit.web && visit.time >= (state.safariSince ?? state.started) {
                    bytes += visit.url.utf8.count
                    if bytes > 350_000 && !items.isEmpty { break }
                    items.append(OutVisit(key: v.key, url: visit.url))
                    continue
                }
            }
            skip.insert(v.key)
        }
        if !skip.isEmpty {
            state.pending.removeAll { skip.contains($0.key) }
            try save(state, p.state)
        }
        guard !items.isEmpty else { return }
        try queue(
            Command(
                id: UUID().uuidString, instance: instance, expected: expected, target: nil, tree: nil,
                items: items))
    }
}
