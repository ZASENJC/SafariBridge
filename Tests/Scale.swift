import Foundation

func checkScale() throws {
    try fixture("120,000 visits and 2,500 bookmarks, verify, restart, idle and incremental catch-up") { p, _ in
        let chrome = try DB(p.profile("Default").appendingPathComponent("History"), write: true)
        try chrome.exec(
            """
            DELETE FROM visits;
            DELETE FROM urls;
            WITH RECURSIVE seq(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM seq WHERE i<40000)
            INSERT INTO urls(id,url,title) SELECT i,'https://example.invalid/page/'||i||'?q=trial#section','测试页面 '||i FROM seq;
            WITH RECURSIVE seq(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM seq WHERE i<120000)
            INSERT INTO visits(id,url,visit_time) SELECT i,1+((i-1)%40000),13402345678912345+i*27270 FROM seq;
            """)
        let bar = (0..<100).map { i in
            folder("文件夹 \(i)", (0..<25).map { j in link("书签 \(j)", "https://example.invalid/\(i)/\(j)") })
        }
        try setChrome(p, bar: bar, other: [], mobile: [])
        let e = SyncEngine(p, safariRunning: { false })
        let begin = Date()
        let r = try e.tick()
        try simulateNativeImport(p)
        let duration = Date().timeIntervalSince(begin)
        try require(
            r.counts["initialBookmarks"] == 2500 && r.counts["initialVisits"] == 120000, "large migration")
        let report = try compareStores(p)
        try require(
            report.clean && report.matchedVisits == 120000 && report.chromeUniqueURLs == 40000,
            "large comparison")
        let again = SyncEngine(p, safariRunning: { false })
        _ = try again.tick()
        let start = Date()
        for _ in 0..<30 { _ = try again.tick() }
        let ms = Date().timeIntervalSince(start) * 1000 / 30
        print(String(format: "Large fixture %.2f s, idle %.2f ms/tick", duration, ms))
        try chrome.exec(
            """
            WITH RECURSIVE seq(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM seq WHERE i<4500)
            INSERT INTO visits(id,url,visit_time) SELECT i+120000,i,13402345678912345+(i+120000)*27270 FROM seq;
            """)
        for _ in 0..<4 { _ = try again.tick() }
        try require(try DB(p.history).int("SELECT COUNT(*) FROM history_visits") == 124500, "multi-batch")
        try require(!exists(p.out), "no outbound backfill")
    }
}
