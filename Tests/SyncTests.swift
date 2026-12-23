import Foundation

func editSafari(_ p: Paths, _ work: (inout Tree) -> Void) throws {
    let doc = try SafariDocument(Data(contentsOf: p.bookmarks))
    var tree = try doc.tree
    work(&tree)
    try writeData(doc.replacing(with: tree, initial: false), to: p.bookmarks)
}
func addSafari(_ p: Paths, _ url: String, at: Double = Date().timeIntervalSinceReferenceDate) throws {
    let db = try DB(p.history, write: true)
    let writer = try HistoryWriter(db)
    try writer.insert(Visit(id: 0, url: url, title: "新网页", time: at), dedupe: false)
    try writer.finish()
}
func handshake(_ p: Paths, _ instance: String, _ receipt: Receipt? = nil) throws -> Response {
    let hello = try Hello(instance: instance, digest: digest(ChromeSource(p, name: "Default").tree))
    return try hostResponse(p, Packet(hello: hello, receipt: receipt))
}
func checkSync() throws {
    try fixture("cold start blocks outbound, restart keeps baseline, forward updates and protective conflict") {
        p, _ in
        let engine = SyncEngine(p, safariRunning: { false })
        let uuid = UUID().uuidString
        try require(try !handshake(p, uuid).active, "nothing before first import")
        let imported = try engine.tick()
        try require(imported.phase == "native" && !exists(p.out), "no reverse on import")
        try simulateNativeImport(p)
        let hashes = try chromeHashes(p)
        let again = SyncEngine(p, safariRunning: { false })
        try require(try again.tick().phase == "active", "link after restart")
        try require(try chromeHashes(p) == hashes, "Chrome immutable")
        try addChrome(p, "https://new.invalid/", visitTime + 500)
        try setChrome(p, bar: sample + [link("加一", "https://new.invalid/")])
        let report = try again.tick(force: true)
        try require(report.counts["newChromeVisits"] == 1 && report.phase == "native", "forward staged")
        try simulateNativeImport(p)
        try require(try again.tick(force: true).counts["bookmarks"] == 6, "forward counts")
        _ = try again.tick(force: true)
        try require(!exists(p.out), "no echo")
        try editSafari(p) { $0.other.append(Link(title: "旧数据", url: oldURL)) }
        try require(try again.tick(force: true).phase == "conflict", "old Safari blocked")
        try require(!exists(p.out), "old Safari never sent")
        try again.choose("chrome")
        _ = try again.tick(force: true)
        try simulateNativeImport(p)
        try editSafari(p) { $0.other.append(Link(title: "新", url: "https://different.invalid/")) }
        try setChrome(p)
        try require(try again.tick(force: true).phase == "conflict", "both changed")
        try require(!exists(p.out), "no blind overwrite")
    }
    try fixture("offline queue, pre-cutover filter, reconnect, history echo suppression and pause") { p, _ in
        let engine = SyncEngine(p, safariRunning: { false })
        _ = try engine.tick()
        try simulateNativeImport(p)
        let url = "https://safari.invalid/a"
        try addSafari(p, oldURL, at: 100.0)
        try addSafari(p, url)
        try require(try engine.tick(force: true).counts["queued"] == 1, "only new visits")
        let id = UUID().uuidString
        _ = try handshake(p, id)
        _ = try engine.tick()
        guard let cmd = try handshake(p, id).command else { throw Problem("no history command") }
        try require(cmd.items.count == 1 && cmd.items.first?.url == url, "only new URL returned")
        try fails("wrong instance") { _ = try handshake(p, UUID().uuidString) }
        let ms = Date().timeIntervalSince1970 * 1000
        let ack = Receipt(id: cmd.id, instance: id, digest: "", sent: [Sent(key: cmd.items[0].key, time: ms)])
        try addChrome(p, url, Int64(ms * 1000) + 11_644_473_600_000_000)
        _ = try handshake(p, id, ack)
        try require(try handshake(p, id, ack).command == nil, "no repeat command")
        let report = try engine.tick(force: true)
        try require(
            report.counts["newChromeVisits"] == 0 && report.counts["newSafariVisits"] == 1
                && report.counts["queued"] == 0, "echo handled")
        try require(try DB(p.history).int("SELECT count(*) FROM history_visits") == 4, "no bounce")
        try lockout(p)
        try require(try engine.tick().phase == "paused", "paused")
        try require(try !handshake(p, id).active, "paused host")
    }
    try fixture("reverse bookmarks wait for Chrome flush, verify receipt, deletion and reorder") { p, _ in
        let engine = SyncEngine(p, safariRunning: { false })
        _ = try engine.tick()
        try simulateNativeImport(p)
        let id = UUID().uuidString
        _ = try handshake(p, id)
        _ = try engine.tick()
        try editSafari(p) { tree in
            tree.bar.reverse()
            tree.other.removeAll()
        }
        _ = try engine.tick(force: true)
        guard let cmd = try handshake(p, id).command, let target = cmd.target else {
            throw Problem("no bookmark command")
        }
        let ack = Receipt(id: cmd.id, instance: id, digest: target, sent: [])
        _ = try handshake(p, id, ack)
        try require(try engine.tick().phase == "pending", "Chrome has not flushed")
        try setChrome(p, bar: sample.reversed(), other: [])
        try require(try engine.tick(force: true).phase == "active", "confirmed")
        try require(!exists(p.out) && !exists(p.receipt), "clean receipt")
    }
    try fixture("restart between history commit and cursor save") { p, _ in
        let e = SyncEngine(p, safariRunning: { false })
        _ = try e.tick()
        try simulateNativeImport(p)
        let before = try Data(contentsOf: p.state)
        let micros = Int64(Date().timeIntervalSinceReferenceDate * 1_000_000) + chromeEpoch
        try addChrome(p, "https://crash.invalid/", micros)
        _ = try e.tick(force: true)
        try writeData(before, to: p.state)
        let restarted = SyncEngine(p, safariRunning: { false })
        let result = try restarted.tick()
        try require(result.counts["queued"] == 0, "no crash echo")
        try require(try DB(p.history).int("SELECT count(*) FROM history_visits") == 3, "no crash duplicates")
    }
    try fixture("state loss cannot retrigger destructive import") { p, _ in
        let e = SyncEngine(p, safariRunning: { false })
        _ = try e.tick()
        try removeIfPresent(p.state)
        try save(req, p.request)
        try fails("missing state") { _ = try e.tick() }
    }
    try fixture("deleted pending visits are not replayed") { p, _ in
        let e = SyncEngine(p, safariRunning: { false })
        _ = try e.tick()
        try simulateNativeImport(p)
        try addSafari(p, "https://erase.invalid/")
        _ = try e.tick()
        try DB(p.history, write: true).exec(
            "DELETE FROM history_visits WHERE id=(SELECT max(id) FROM history_visits)")
        _ = try handshake(p, UUID().uuidString)
        let r = try e.tick(force: true)
        try require(r.counts["queued"] == 0 && !exists(p.out), "skip cleared visits")
    }
}
