import Foundation

extension SyncEngine {
    /// Inspect both data stores without creating an import request or modifying a browser.
    func setupReport(profile selected: String? = nil) -> Report {
        var result = Report(message: "连接浏览器", phase: "setup")
        do {
            let names = try p.profiles()
            result.fields["profiles"] = names
            guard let profile = selected.flatMap({ names.contains($0) ? $0 : nil }) ?? names.first else {
                throw Problem("请先在 Chrome 中创建个人资料")
            }
            result.profile = profile
            let src = try ChromeSource(p, name: profile, allowEmpty: true)
            _ = try withChromeHistory(src.history, p) { try lastID($0, chrome: true) }
            result.counts["chromeBookmarks"] = src.tree.count
            if fresh(p.hello, 7), let hello = try? read(Hello.self, p.hello) {
                result.extensionConnected =
                    try hello.digest == digest(src.tree) && UUID(uuidString: hello.instance) != nil
            }
            try regular(p.bookmarks)
            let safari = try SafariDocument(Data(contentsOf: p.bookmarks)).tree
            try historySchema(DB(p.history))
            result.counts["safariBookmarks"] = safari.count
            result.counts["equal"] = src.tree == safari ? 1 : 0
            result.counts["ready"] = 1
        } catch {
            let issue = error as NSError
            if (issue.domain == NSCocoaErrorDomain
                && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(issue.code))
                || (issue.domain == NSPOSIXErrorDomain && issue.code == 2)
            {
                result.message = "请先打开两个浏览器，各访问一个网页"
            } else {
                result.message = safeMessage(error)
            }
        }
        return result
    }

    /// Only a fresh, explicit setup can establish cursors. Existing unequal bookmarks
    /// require a separate, snapshot-bound choice. No old visits are sent either way.
    func start(profile: String, direction: SyncDirection, replace: Bool = false) throws {
        try privateDir(p.channel)
        guard
            ![
                p.state, p.initialDone, p.backup, p.paused, p.restore, p.request, p.journal, p.nativePlan,
                p.out, p.nativeRequest, p.app.appendingPathComponent("restored.json"),
            ].contains(where: exists),
            try p.profiles().contains(profile)
        else { throw Problem("已有同步数据或个人资料已变更，请重新检查") }
        let src = try ChromeSource(p, name: profile, allowEmpty: !replace)
        guard src.tree.count > 0 || direction != .toSafari else { throw Problem("Chrome 暂无可导入的书签") }
        if replace {
            guard direction.writesSafari else { throw Problem("该方向不能替换 Safari 历史") }
            let selection = p.app.appendingPathComponent("selected-" + profile)
            try save(true, selection)
            defer { try? removeIfPresent(selection) }
            _ = try migration.run(
                FirstRequest(profile: profile, action: "replace-safari-from-chrome-once", direction: direction))
            return
        }
        try regular(p.bookmarks)
        let data = try Data(contentsOf: p.bookmarks)
        let tree = try SafariDocument(data).tree
        let db = try DB(p.history)
        try historySchema(db)
        try ensureSpace(p, source: src.history)
        try removeIfPresent(p.scratch)
        try privateDir(p.scratch)
        defer { try? removeIfPresent(p.scratch) }
        let dir = p.scratch.appendingPathComponent("Original")
        _ = try Archive.make(p, into: dir, db: db, data: data)
        try save(src.tree, dir.appendingPathComponent("Chrome.json"))
        let started = Date().timeIntervalSinceReferenceDate
        let chromeID = try withChromeHistory(src.history, p) { try lastID($0, chrome: true) }
        let safariID = try lastID(db, chrome: false)
        let state = SyncState(
            profile: profile, sourceFile: src.file.lastPathComponent, started: started,
            initial: InitialHistory(chromeID: chromeID, safariID: safariID),
            initialBookmarks: tree.count, baseline: try tree == src.tree ? digest(tree) : "review",
            bookmarkCount: tree.count, chromeID: chromeID, safariID: safariID,
            lastSync: 0, direction: direction, incrementalStart: true, chromeSince: started)
        let current = try Snapshot(p, state)
        guard current.bytes == data, current.chrome.tree == src.tree else {
            throw Problem("准备期间书签已变化，请重试")
        }
        try removeIfPresent(p.resolve)
        try save(CommitJournal(digest: sha(data), phase: "connect"), p.journal)
        try fm.moveItem(at: dir, to: p.backup)
        try save(state, p.state)
        try migration.finish(state)
    }

    /// Persist the new policy and the history cutover together. Never replay a
    /// disabled direction after a restart, a cursor reset or a delayed cloud visit.
    func setDirection(_ mode: SyncDirection, discardPending: Bool = false, cancelBatch: String? = nil) throws {
        guard exists(p.initialDone), !exists(p.restore), !exists(p.journal),
            !exists(p.app.appendingPathComponent("restored.json"))
        else { throw Problem("当前状态无法更改同步方向") }
        var state = try read(SyncState.self, p.state)
        guard state.version == 1 else { throw Problem("状态版本不匹配") }
        guard mode != state.mode else { return }
        guard !exists(p.out) else { throw Problem("正在等待 Chrome 确认，请稍后切换方向") }
        let current = try Snapshot(p, state)
        if !mode.writesChrome && !state.pending.isEmpty {
            guard discardPending else { throw Problem("切换前请确认跳过待发送的 Safari 访问") }
            state.pending.removeAll()
        }
        if !mode.writesSafari && exists(p.nativePlan) {
            let plan = try read(NativePlan.self, p.nativePlan)
            guard cancelBatch == plan.batch, current.s == plan.original,
                !exists(p.recoverBookmarks), !exists(p.nativeRefresh)
            else { throw Problem("请先完成当前 Safari 导入，核对后再切换") }
        }
        if mode.writesSafari != state.mode.writesSafari {
            state.chromeID = try withChromeHistory(current.chrome.history, p) { try lastID($0, chrome: true) }
            if mode.writesSafari { state.chromeSince = Date().timeIntervalSinceReferenceDate }
        }
        if mode.writesChrome != state.mode.writesChrome {
            state.safariID = try lastID(DB(p.history), chrome: false)
            if mode.writesChrome { state.safariSince = Date().timeIntervalSinceReferenceDate }
        }
        // The destination may have local edits made under the old direction.
        // A mode change is never consent to overwrite either set of bookmarks.
        if current.c != current.s { state.baseline = "review" }
        try removeIfPresent(p.resolve)
        if !mode.writesSafari { try NativePlan.clear(p) }
        state.direction = mode
        try save(state, p.state)
        historyStamp = []
        snap = nil
        nativeCheck = nil
    }
}
