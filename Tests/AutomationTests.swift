import Foundation

private final class TestWriter: BookmarkWriter {
    var allowed = true
    var attempted = 0
    var pasted = 0
    var before: (() throws -> Void)?
    func append(_ change: BookmarkAppend, beforePaste: () throws -> Void) throws {
        attempted += 1
        try before?()
        try beforePaste()
        pasted += 1
    }
}
func checkAutomation() throws {
    let a = Link(title: "A", url: "https://a.invalid/")
    let b = Link(title: "B", url: "https://b.invalid/")
    let folder = Link(title: "folder", children: [a])
    let nested = Link(title: "folder", children: [a, b])
    try require(
        BookmarkAppend.plan(from: Tree(bar: [folder]), to: Tree(bar: [nested]))?.folders == ["folder"],
        "nested append")
    try require(
        BookmarkAppend.plan(from: Tree(), to: Tree(other: [a, b]))?.additions == [a, b], "root batch append")
    for (left, right) in [
        (Tree(bar: [a]), Tree(bar: [b, a])), (Tree(bar: [a]), Tree(bar: [b])), (Tree(bar: [a]), Tree()),
        (Tree(), Tree(mobile: [a])), (Tree(), Tree(bar: [a], other: [b])), (Tree(), Tree(bar: [folder])),
        (Tree(bar: [folder, folder]), Tree(bar: [folder, nested])),
        (Tree(), Tree(bar: Array(repeating: a, count: 33))),
    ] {
        try require(BookmarkAppend.plan(from: left, to: right) == nil, "unsafe structural change")
    }
    for u in [
        "file:///tmp/a", "javascript:alert(0)", "https://user@a.invalid", "http:///x", "chrome://settings",
    ] {
        try require(
            BookmarkAppend.plan(from: Tree(), to: Tree(bar: [Link(title: "X", url: u)])) == nil, "URL filter")
    }
    print("PASS automatic append planning, ordinary URLs, protected edits and duplicate folder names")
    let updated = sample + [link("A", "https://a.invalid/")]
    for mode in [SyncDirection.both, .toSafari, .toChrome] {
        try fixture("automatic native append obeys \(mode.rawValue) and survives restart") { p, _ in
            let w = TestWriter()
            let e = SyncEngine(p, safariRunning: { false })
            e.bookmarkWriter = w
            _ = try e.tick()
            try require(w.attempted == 0, "no unattended initial import")
            try simulateNativeImport(p)
            try e.setDirection(mode)
            try setChrome(p, bar: updated)
            _ = try e.tick(force: true)
            guard mode.writesSafari else {
                try require(w.attempted == 0 && !exists(p.automaticReceipt), "reverse mode cannot issue paste")
                return
            }
            try require(
                w.pasted == 1 && exists(p.nativePlan) && exists(p.automaticReceipt), "receipt is durable")
            let next = SyncEngine(p, safariRunning: { true })
            next.bookmarkWriter = w
            _ = try next.tick(force: true)
            try require(w.attempted == 1 && !exists(p.out), "uncertain paste must not be replayed or echoed")
            try editSafari(p) { $0.bar.append(a) }
            let result = try next.tick(force: true)
            try require(result.phase == "imported" && !exists(p.nativePlan), "entire tree matched")
            try require(
                result.counts["automaticVerified"] == 0 && result.counts["automaticAdded"] == 1,
                "no fake upload")
            try require(try compareStores(p).bookmarkTreeEqual, "read-back")
        }
    }
    try fixture("missing permission, opt-out and changed target fail closed before paste") { p, _ in
        let w = TestWriter()
        w.allowed = false
        let e = SyncEngine(p, safariRunning: { false })
        e.bookmarkWriter = w
        _ = try e.tick()
        try simulateNativeImport(p)
        try setChrome(p, bar: updated)
        _ = try e.tick(force: true)
        try require(w.attempted == 0 && exists(p.nativePlan), "manual fallback")
        w.allowed = true
        try touch(p.manualOnly)
        _ = try e.tick(force: true)
        try require(w.attempted == 0, "opt out")
        try removeIfPresent(p.manualOnly)
        w.before = { try editSafari(p) { $0.bar.append(b) } }
        _ = try e.tick(force: true)
        try require(w.attempted == 1 && w.pasted == 0 && !exists(p.automaticReceipt), "race guard")
        try require(exists(p.nativePlan) && !exists(p.out), "recovery guard")
    }
    try fixture("successive Chrome changes wait for exact Safari read-back") { p, _ in
        let w = TestWriter()
        let e = SyncEngine(p, safariRunning: { false })
        e.bookmarkWriter = w
        _ = try e.tick()
        try simulateNativeImport(p)
        try setChrome(p, bar: updated)
        _ = try e.tick(force: true)
        try setChrome(p, bar: updated + [link("B", "https://b.invalid/")])
        let waiting = try e.tick(force: true)
        try require(waiting.phase == "native" && w.pasted == 1 && !exists(p.out), "unverified first batch")
        try editSafari(p) { $0.bar.append(a) }
        let progress = try e.tick(force: true)
        try require(progress.phase == "pending" && !exists(p.nativePlan), "checkpoint actual result")
        _ = try e.tick(force: true)
        try require(w.pasted == 2 && !exists(p.out), "second paste only after first matched")
        try editSafari(p) { $0.bar.append(b) }
        let complete = try e.tick(force: true)
        try require(complete.phase == "imported" && !exists(p.nativePlan), "second batch verified")
    }
    try fixture("an older or manually requested batch cannot become an unattended paste") { p, _ in
        let w = TestWriter()
        let e = SyncEngine(p, safariRunning: { false })
        e.bookmarkWriter = w
        _ = try e.tick()
        try simulateNativeImport(p)
        try touch(p.manualOnly)
        try setChrome(p, bar: updated)
        _ = try e.tick(force: true)
        try removeIfPresent(p.manualOnly)
        _ = try e.tick(force: true)
        try require(w.attempted == 0, "manual batch")
        var plan = try read(NativePlan.self, p.nativePlan)
        plan.automatic = nil
        try save(plan, p.nativePlan)
        _ = try e.tick(force: true)
        try require(w.attempted == 0 && !exists(p.automaticReceipt), "legacy batch")
    }
}
