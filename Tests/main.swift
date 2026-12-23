import Darwin
import Foundation

umask(0o077)
func checkMigration() throws {
    try fixture(
        "first import, exact visits, mobile, duplicates, fragments, reading list, source immutability, restore"
    ) { p, m in
        let hashes = try chromeHashes(p)
        let old = try Data(contentsOf: p.bookmarks)
        let state = try m.run(req)
        try require(try Data(contentsOf: p.bookmarks) == old, "migration leaves bookmark store to Safari")
        try simulateNativeImport(p)
        try require(state.initial.imported == 2 && state.initial.skipped == 1, "counts")
        try require(state.initialBookmarks == 5, "bookmarks")
        let doc = try SafariDocument(Data(contentsOf: p.bookmarks))
        try require(try doc.tree == ChromeSource(p, name: "Default").tree, "structure")
        try require(
            doc.special.contains(where: {
                $0["Title"] as? String == "com.apple.ReadingList"
                    && ((try? Link.safari($0).children.first?.url) == readingURL)
            }), "reading list")
        try require(!exists(p.request) && !exists(p.journal) && !exists(p.scratch), "successful commit")
        let db = try DB(p.history)
        try require(try db.strings("SELECT url FROM history_items") == [site], "no old URLs")
        try require(try db.int("SELECT value FROM metadata WHERE key='untouched'") == 42, "untouched")
        try require(
            try db.int("SELECT value FROM metadata WHERE key='current_generation'") == 103, "generation")
        try require(
            try db.int("SELECT count(DISTINCT visit_time) FROM history_visits") == 2, "submillisecond precision"
        )
        try require(try chromeHashes(p) == hashes, "no Chrome writes")
        try fails("repeat import") { _ = try m.run(req) }
        try m.restoreOriginal()
        try original(p, old)
        try require(exists(p.paused), "restore pause")
    }
    for step in ["prepared", "history", "bookmarks", "verified"] {
        try fixture("rollback at " + step) { p, m in
            let old = try Data(contentsOf: p.bookmarks)
            var reached = false
            m.checkpoint = {
                if $0 == step {
                    reached = true
                    throw Problem("injected")
                }
            }
            try fails("injection") { _ = try m.run(req) }
            try require(reached, "reached " + step)
            try original(p, old)
            try require(!exists(p.state), "no activation")
        }
    }
    try fixture("refuse empty bookmarks, empty history, multiple profiles and Safari in use") { p, m in
        let old = try Data(contentsOf: p.bookmarks)
        try fails("Safari open") { _ = try Migration(p, safariRunning: { true }).run(req) }
        try setChrome(p, bar: [], other: [], mobile: [])
        try fails("empty bookmarks") { _ = try m.run(req) }
        try setChrome(p)
        try DB(p.profile("Default").appendingPathComponent("History"), write: true).exec("DELETE FROM visits")
        try fails("empty history") { _ = try m.run(req) }
        try addChrome(p, site, visitTime)
        try writeData(
            Data(#"{"profile":{"info_cache":{"Default":{},"Profile 1":{}}}}"#.utf8),
            to: p.chrome.appendingPathComponent("Local State"))
        try fails("ambiguous") { _ = try m.run(req) }
        try original(p, old)
    }
    try fixture("Chrome exclusive lock uses stable private snapshot") { p, m in
        let db = try DB(p.profile("Default").appendingPathComponent("History"), write: true)
        try db.exec("PRAGMA locking_mode=EXCLUSIVE; BEGIN EXCLUSIVE; DELETE FROM visits")
        let state = try m.run(req)
        try require(state.initial.imported == 2, "exclude uncommitted writes")
        try db.exec("ROLLBACK")
        try require(try db.int("SELECT count(*) FROM visits") == 3, "Chrome intact")
        try require(!exists(p.app.appendingPathComponent("ChromeSnapshot")), "private snapshot cleanup")
    }
    try fixture("reject damaged backup before restore") { p, m in
        _ = try m.run(req)
        let before = try Data(contentsOf: p.bookmarks)
        try writeData(Data("corrupt".utf8), to: p.backup.appendingPathComponent("Bookmarks.plist"))
        try fails("bad hash") { try m.restoreOriginal() }
        try require(try Data(contentsOf: p.bookmarks) == before, "no partial restore")
    }
    try fixture("concurrent edit abort") { p, m in
        m.checkpoint = { if $0 == "prepared" { try setChrome(p, bar: []) } }
        try fails("concurrent edits") { _ = try m.run(req) }
        try require(!exists(p.backup) && !exists(p.state), "no commit")
    }
    try fixture("crash journal recovery") { p, m in
        let old = try Data(contentsOf: p.bookmarks)
        _ = try m.run(req)
        try removeIfPresent(p.state)
        try save(CommitJournal(digest: sha(try Data(contentsOf: p.bookmarks)), phase: "history"), p.journal)
        try fails("recover") { try m.recover() }
        try original(p, old)
        try require(exists(p.paused) && !exists(p.journal), "recovery paused")
    }
}
do {
    try checkNativeImport()
    try checkMigration()
    try checkVerification()
    try checkSync()
    try checkDirections()
    try checkDiskImageInstall()
    try checkAutomation()
    try checkBookmarkChanges()
    if CommandLine.arguments.contains("--large") { try checkScale() }
    let ref = Tree(
        bar: [
            Link(title: "中文 🧭", url: site), Link(title: "另一个", url: site),
            Link(title: "文件夹", children: [Link(title: "x", url: "https://a.invalid/")]),
        ], other: [Link(title: "保留", url: "https://other.invalid/")])
    try digest(ref).write(toFile: ".build/test.hash", atomically: true, encoding: .utf8)
} catch {
    print("FAILED", error)
    exit(1)
}
