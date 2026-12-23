import Foundation

/// Only an append in a single, existing folder can be represented as one native Paste.
/// Indices are tied to the exact pre-write snapshot. No names or URLs are logged.
struct BookmarkAppend {
    enum Root: String, Codable { case bar, other }
    let root: Root
    let folders: [String]
    let path: [Int]
    let offset: Int
    let additions: [Link]
    static func plan(from before: Tree, to after: Tree) -> Self? {
        guard before.mobile == after.mobile, (before.bar != after.bar) != (before.other != after.other) else {
            return nil
        }
        let root: Root = before.bar == after.bar ? .other : .bar
        var old = root == .bar ? before.bar : before.other
        var new = root == .bar ? after.bar : after.other
        var path = [Int]()
        var folders = [String]()
        while old.count == new.count {
            let diff = old.indices.filter { old[$0] != new[$0] }
            guard diff.count == 1, let i = diff.first, old[i].url == nil, new[i].url == nil,
                !old[i].title.isEmpty, old[i].title == new[i].title,
                old.filter({ $0.url == nil && $0.title == old[i].title }).count == 1
            else { return nil }
            folders.append(old[i].title)
            path.append(i)
            old = old[i].children
            new = new[i].children
        }
        guard new.count > old.count, new.count - old.count <= 32, new.starts(with: old) else { return nil }
        let additions = Array(new.dropFirst(old.count))
        guard
            additions.allSatisfy({ link in
                guard let str = link.url, !link.title.isEmpty, link.title.utf8.count <= 4096,
                    str.utf8.count <= 16384, link.children.isEmpty,
                    str.rangeOfCharacter(from: .controlCharacters) == nil,
                    link.title.rangeOfCharacter(from: .controlCharacters) == nil,
                    let u = URLComponents(string: str), ["http", "https"].contains(u.scheme?.lowercased()),
                    let host = u.host, !host.isEmpty, u.user == nil, u.password == nil
                else { return false }
                return true
            })
        else { return nil }
        return Self(root: root, folders: folders, path: path, offset: old.count, additions: additions)
    }
}

extension Paths {
    var automaticReceipt: URL { app.appendingPathComponent("automatic-bookmarks.json") }
    var manualOnly: URL { app.appendingPathComponent("manual-bookmarks") }
}

/// This is a dispatch receipt, not proof of upload. Confirm only new records with
/// matching server identity, version and a modification date in this batch.
struct BookmarkDispatch: Codable {
    let batch: String
    let target: String
    let root: BookmarkAppend.Root
    let path: [Int]
    let offset: Int
    let count: Int
    let started: Int

    func coverage(_ snap: Snapshot, previous: SafariDocument) throws -> Int? {
        guard snap.s == target, count > 0, count <= 32, offset >= 0 else { return nil }
        var level = root == .bar ? snap.safari.bar : snap.safari.other
        for i in path {
            guard level.indices.contains(i) else { return nil }
            level = try childrenOf(level[i])
        }
        guard level.count >= count, offset == level.count - count else { return nil }
        var seen = Set<String>()
        try ServerCoverage.walk(previous.bar + previous.other + previous.mobile) { item in
            if let id = ServerCoverage.serverID(item) { seen.insert(id) }
        }
        var confirmed = 0
        for item in level.suffix(count) {
            if item["URLString"] != nil, let (id, epoch) = RecordVerification.serverDate(item),
                epoch >= started, seen.insert(id).inserted
            {
                confirmed += 1
            }
        }
        return confirmed
    }
}

protocol BookmarkWriter {
    var allowed: Bool { get }
    func append(_ change: BookmarkAppend, beforePaste: () throws -> Void) throws
}

extension SyncEngine {
    func tryAutomatic(_ plan: NativePlan, _ snap: Snapshot, _ state: SyncState) throws -> String? {
        guard let writer = bookmarkWriter, plan.automatic == true, plan.reason == "chrome-change",
            state.mode.writesSafari,
            state.baseline == plan.original, snap.s == plan.original, snap.c == plan.target,
            !exists(p.manualOnly), !exists(p.paused), !exists(p.out), !exists(p.restore),
            let change = BookmarkAppend.plan(from: snap.tree, to: snap.chrome.tree)
        else { return nil }
        let receipt = exists(p.automaticReceipt) ? try read(BookmarkDispatch.self, p.automaticReceipt) : nil
        // After a crash or a lost UI response only inspect the result; never paste again.
        if let receipt, receipt.batch == plan.batch {
            if Date().timeIntervalSince1970 - Double(receipt.started) < 12 { return "正在核对 Safari 新增书签" }
            return "尚未确认写入，请先核对 Safari"
        }
        guard writer.allowed else { return nil }
        if let issue = automationIssue, issue.batch == plan.batch { return issue.message }
        do {
            try writer.append(change) {
                let current = try read(SyncState.self, self.p.state)
                let pending = try read(NativePlan.self, self.p.nativePlan)
                guard current.mode == state.mode, current.profile == state.profile,
                    current.baseline == plan.original,
                    !exists(self.p.paused), !exists(self.p.manualOnly), !exists(self.p.restore),
                    !exists(self.p.journal), !exists(self.p.out),
                    !exists(self.p.nativeCancel), !exists(self.p.nativeRefresh),
                    pending.batch == plan.batch, pending.automatic == true
                else { throw Problem("同步状态已改变，未执行粘贴") }
                let fresh = try Snapshot(self.p, current)
                guard fresh.s == plan.original, fresh.c == plan.target else { throw Problem("书签已改变，请重新核对") }
                try save(
                    BookmarkDispatch(
                        batch: plan.batch, target: plan.target, root: change.root, path: change.path,
                        offset: change.offset, count: change.additions.count,
                        started: Int(Date().timeIntervalSince1970)), self.p.automaticReceipt)
            }
            self.snap = nil
            return "正在核对 Safari 新增书签"
        } catch {
            let message = (error as? Problem)?.description ?? "未能自动添加，请检查 Safari"
            automationIssue = (plan.batch, message)
            return message
        }
    }

    func cloudStatus(_ snapshot: Snapshot, changed: Bool) throws {
        if !exists(p.automaticReceipt) {
            lastCloud = nil
            return
        }
        let d = try read(BookmarkDispatch.self, p.automaticReceipt)
        guard d.target == snapshot.s else {
            lastCloud = nil
            return
        }
        if changed || lastCloud?.batch != d.batch {
            let saved = p.saved.appendingPathComponent(d.batch).appendingPathComponent("NativePlan.json")
            guard d.batch.range(of: #"^[0-9]{13}-[A-F0-9-]{36}$"#, options: .regularExpression) != nil,
                exists(saved)
            else {
                lastCloud = nil
                return
            }
            let plan = try read(NativePlan.self, saved)
            guard plan.batch == d.batch, plan.target == d.target,
                let verified = try d.coverage(snapshot, previous: plan.before(p))
            else {
                lastCloud = nil
                return
            }
            if verified == d.count && (lastCloud?.batch != d.batch || lastCloud?.verified != verified) {
                try touch(p.verifyRequest)
            }
            lastCloud = (d.batch, d.count, verified, d.started)
        }
    }
}
