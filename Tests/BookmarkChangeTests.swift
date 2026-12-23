import Foundation

private final class EditWriter: BookmarkWriter {
    var allowed = true
    var sent = [BookmarkStep]()
    var before: (() throws -> Void)?
    func perform(_ step: BookmarkStep, beforeWrite: () throws -> Void) throws {
        try before?()
        try beforeWrite()
        sent.append(step)
    }
}

func checkBookmarkChanges() throws {
    let a = Link(title: "A", url: "https://a.invalid/")
    let b = Link(title: "B", url: "https://b.invalid/")
    let c = Link(title: "C", url: "https://c.invalid/")
    let d = Link(title: "D", url: "https://d.invalid/")
    let f = Link(title: "Folder", children: [c, d])
    let old = Tree(bar: [a, b], other: [f])
    func change(_ from: Tree, _ to: Tree) -> BookmarkChange? {
        BookmarkChange.plan(from: from, to: to, allowEdits: true)
    }
    let entered = Tree(bar: [b], other: [Link(title: "Folder", children: [c, a, d])])
    let into = change(old, entered)
    try require(into?.kind == .move && into?.cleanup?.item == a, "cross-root move")
    if case .paste(_, let anchor) = into?.first {
        try require(anchor?.item == c && anchor?.path == [0], "insert after exact child")
    } else {
        throw Problem("missing anchor")
    }
    try require(change(entered, old) == nil, "cannot prepend to nonempty folder")
    let ordered = Tree(bar: [a, b, c, d])
    try require(change(ordered, Tree(bar: [a, c, d, b]))?.cleanup?.offset == 1, "same folder to end")
    try require(change(ordered, Tree(bar: [a, d, b, c]))?.cleanup?.offset == 4, "same folder before source")
    try require(
        change(Tree(bar: [a, f, b]), Tree(bar: [a, Link(title: "Folder", children: [c, d, b])]))?.kind == .move,
        "descend")
    try require(
        change(Tree(bar: [a, f, b]), Tree(bar: [a, Link(title: "Folder", children: [d]), b, c]))?.kind == .move,
        "ascend")
    try require(change(Tree(bar: [a, f, b]), Tree(bar: [a, b])) == nil, "folder deletion protected")
    try require(change(Tree(bar: [a, a, b]), Tree(bar: [a, b])) == nil, "duplicate protected")
    try require(change(Tree(bar: [a, b]), Tree(bar: [a, c])) == nil, "replacement protected")
    try require(change(Tree(bar: [a, b]), Tree(bar: [a, b], mobile: [c])) == nil, "mobile protected")
    try require(change(Tree(bar: [a]), Tree()) == nil, "empty protected")
    try require(
        change(old, Tree(bar: [a], other: [Link(title: "Folder", children: [c])])) == nil,
        "multiple edits protected")
    try require(BookmarkChange.plan(from: old, to: entered, allowEdits: false) == nil, "old batch protected")
    print("PASS move destinations, nested folders, ambiguity, URL changes and multi-edit guards")

    let item = link("A", "https://a.invalid/")
    let tail = [link("其他", "https://other.invalid/")]
    func start(_ p: Paths, _ w: EditWriter) throws -> SyncEngine {
        try setChrome(p, bar: sample + [item])
        let engine = SyncEngine(p, safariRunning: { false })
        engine.bookmarkWriter = w
        _ = try engine.tick()
        try simulateNativeImport(p)
        return engine
    }
    for task in [BookmarkKind.delete, .rename] {
        try fixture("native single \(task.rawValue) read-back, restart and cloud status") { p, _ in
            let w = EditWriter()
            let e = try start(p, w)
            try e.setDirection(.toSafari)
            try setChrome(p, bar: task == .delete ? sample : sample + [link("Renamed", "https://a.invalid/")])
            _ = try e.tick(force: true)
            let restarted = SyncEngine(p, safariRunning: { true })
            restarted.bookmarkWriter = w
            _ = try restarted.tick(force: true)
            try require(w.sent.count == 1, "only once")
            try require(try read(BookmarkDispatch.self, p.automaticReceipt).kind == task, "kind")
            try editSafari(p) { t in
                if task == .delete { t.bar.removeLast() } else { t.bar[t.bar.count - 1].title = "Renamed" }
            }
            let result = try restarted.tick(force: true)
            try require(
                result.phase == "imported" && result.counts["automaticVerified"] == 0,
                "no invented cloud status")
            try require(result.fields["automaticKind"] == [task.rawValue] && !exists(p.out), "read back")
        }
    }
    for scenario in ["normal", "changedChrome", "changedSafari", "newIdentity", "paused", "beforeDelete"] {
        try fixture("copy before removing original, restart during move: \(scenario)") { p, _ in
            let w = EditWriter()
            let e = try start(p, w)
            try setChrome(p, bar: sample, other: tail + [item])
            _ = try e.tick(force: true)
            guard case .paste = w.sent.first else { throw Problem("missing copy") }
            _ = try e.tick(force: true)
            try require(w.sent.count == 1, "no delete until saved")
            try editSafari(p) { $0.other.append(a) }
            let restarted = SyncEngine(p, safariRunning: { true })
            restarted.bookmarkWriter = w
            switch scenario {
            case "changedChrome":
                try setChrome(p, bar: sample + [link("B", "https://b.invalid/")], other: tail + [item])
            case "changedSafari": try editSafari(p) { $0.other.insert(b, at: 0) }
            case "newIdentity":
                let doc = try SafariDocument(Data(contentsOf: p.bookmarks))
                try writeData(doc.replacing(with: doc.tree, initial: true), to: p.bookmarks)
            case "paused": try touch(p.paused)
            case "beforeDelete": w.before = { try editSafari(p) { $0.other.insert(b, at: 0) } }
            default: break
            }
            _ = try restarted.tick(force: true)
            _ = try restarted.tick(force: true)
            try require(!exists(p.out) && exists(p.nativePlan), "no reverse during move")
            if scenario != "normal" {
                try require(w.sent.count == 1, "never remove uncertain source")
                return
            }
            guard w.sent.count == 2, case .delete(let slot) = w.sent[1], slot.item == a, slot.root == .bar
            else { throw Problem("wrong move cleanup") }
            try editSafari(p) { $0.bar.removeLast() }
            let result = try restarted.tick(force: true)
            try require(
                result.phase == "imported" && result.fields["automaticKind"] == ["move"], "move acknowledged")
            try require(try compareStores(p).bookmarkTreeEqual && !exists(p.out), "exact equality")
        }
    }
    try fixture("fast rename followed by deletion checkpoints the renamed tree first") { p, _ in
        let w = EditWriter()
        let e = try start(p, w)
        try setChrome(p, bar: sample + [link("Renamed", "https://a.invalid/")])
        _ = try e.tick(force: true)
        try setChrome(p, bar: sample)
        _ = try e.tick(force: true)
        try require(w.sent.count == 1, "no deletion while first rename is pending")
        try editSafari(p) { t in t.bar[t.bar.count - 1].title = "Renamed" }
        try require(try e.tick(force: true).phase == "pending", "intermediate acknowledged")
        _ = try e.tick(force: true)
        guard w.sent.count == 2, case .delete(let slot) = w.sent[1], slot.item.title == "Renamed" else {
            throw Problem("expected deletion of renamed item")
        }
        try editSafari(p) { $0.bar.removeLast() }
        try require(try e.tick(force: true).phase == "imported", "finished")
    }
    try fixture("reverse-only mode never deletes from Safari") { p, _ in
        let w = EditWriter()
        let e = try start(p, w)
        try e.setDirection(.toChrome)
        try setChrome(p, bar: sample)
        try require(
            try e.tick(force: true).phase == "conflict" && w.sent.isEmpty && !exists(p.nativePlan),
            "reverse-only mode")
    }
}
