import Darwin
import Foundation

umask(0o077)
let tmp = URL(fileURLWithPath: CommandLine.arguments[1])
guard tmp.lastPathComponent.hasPrefix("SafariBridge-E2E-"),
    tmp.deletingLastPathComponent().resolvingSymlinksInPath().path
        == fm.temporaryDirectory.resolvingSymlinksInPath().path
else { exit(64) }
let p = Paths(tmp.appendingPathComponent("Library"))
let engine = SyncEngine(p, safariRunning: { false })
do {
    switch CommandLine.arguments[2] {
    case "seed":
        let fixture = Paths(tmp.appendingPathComponent("source-fixture"))
        try seed(fixture)
        try privateDir(p.app)
        try fm.copyItem(at: fixture.safari, to: p.safari)
        try save(FirstRequest(profile: "Default", action: "replace-safari-from-chrome-once"), p.request)
        let r = try engine.tick()
        guard r.counts["initialBookmarks"] == 2, r.counts["initialVisits"] == 1 else {
            throw Problem("unexpected fixture counts")
        }
        try simulateNativeImport(p)
        print(r.phase)
    case "safari":
        try editSafari(p) {
            $0.bar.append(Link(title: "from safari", url: "https://example.invalid/from-safari"))
        }
        try addSafari(p, "https://example.invalid/safari")
    case "both", "toChrome", "toSafari":
        let direction = SyncDirection(rawValue: CommandLine.arguments[2])!
        try engine.setDirection(direction)
        let status = try engine.tick(force: true)
        try require(status.mode == direction, "effective direction")
        try save(status, p.status)
        print(status.mode.rawValue)
    case "send", "deny":
        let url = "https://example.invalid/" + CommandLine.arguments[2]
        try editSafari(p) { $0.bar.append(Link(title: "from test", url: url)) }
        try addSafari(p, url)
    case "pause": try lockout(p)
    case "resume": try removeIfPresent(p.paused)
    case "revert-safari":
        try editSafari(p) { $0.bar.removeAll { $0.url == "https://example.invalid/deny" } }
    case "verify-toChrome":
        let db = try DB(p.history)
        let current = try read(SyncState.self, p.state)
        let snap = try Snapshot(p, current)
        try require(
            current.mode == .toChrome && current.forwarded == 1 && current.returned == 2,
            "only reverse history")
        try require(try db.int("SELECT COUNT(*) FROM history_visits") == 4, "no Chrome visit replay")
        try require(
            snap.tree.bar.last?.url == "https://example.invalid/send" && !exists(p.nativePlan),
            "no forward bookmark changes")
        print("ok")
    case "verify-toSafari":
        let doc = try SafariDocument(Data(contentsOf: p.bookmarks))
        let count = try DB(p.history).int("SELECT COUNT(*) FROM history_visits")
        let current = try read(SyncState.self, p.state)
        if try doc.tree.bar.last?.url == "https://example.invalid/from-only-chrome" && count == 5
            && current.mode == .toSafari && current.returned == 2 && current.forwarded == 2
        {
            print("ok")
        } else {
            print("pending")
        }
    case "check-final":
        let current = try read(SyncState.self, p.state)
        let snap = try Snapshot(p, current)
        try require(
            current.mode == .both && current.pending.isEmpty && current.returned == 2 && current.forwarded == 2,
            "no pending, no replay")
        try require(snap.c == snap.s && !exists(p.out) && !exists(p.nativePlan), "aligned, no side effects")
        print("ok")
    case "settings":
        let hello = try read(Hello.self, p.hello)
        let request = SettingsRequest(instance: hello.instance, id: UUID().uuidString)
        try require(hello.uiVersion == 1, "popup capability")
        try save(request, p.openSettings)
        print(request.id)
    case "tick":
        let status = try engine.tick(force: true)
        try save(status, p.status)
        if status.phase == "native" {
            try require(status.mode.writesSafari, "unexpected forward write")
            try simulateNativeImport(p)
        }
        print(status.phase)
    case "verify":
        let doc = try SafariDocument(Data(contentsOf: p.bookmarks))
        let count = try DB(p.history).int("SELECT COUNT(*) FROM history_visits")
        let current = try read(SyncState.self, p.state)
        if try doc.tree.bar.last?.url == "https://example.invalid/added" && count == 3 && current.returned == 1
            && current.forwarded == 1
        {
            print("ok")
        } else {
            print("pending")
        }
    default: exit(64)
    }
} catch {
    print(safeMessage(error))
    exit(1)
}
