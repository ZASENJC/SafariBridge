import Foundation

func checkVerification() throws {
    try fixture("unpaired visits distinguish duplicates and failed loads from new addresses") { p, _ in
        let engine = SyncEngine(p, safariRunning: { false })
        _ = try engine.tick()
        try simulateNativeImport(p)
        let url = "https://example.invalid/new"
        let micros = Int64(Date().timeIntervalSinceReferenceDate * 1_000_000) + chromeEpoch
        try addChrome(p, url, micros)
        try addChrome(p, url, micros)
        _ = try engine.tick(force: true)
        try addSafari(p, "https://example.invalid/failed")
        try DB(p.history, write: true).exec(
            "UPDATE history_visits SET load_successful=0 WHERE id=(SELECT MAX(id) FROM history_visits)")
        try addSafari(p, "https://example.invalid/older", at: 100.0)
        _ = try engine.tick(force: true)
        let audit = try compareStores(p)
        try require(audit.recent?.chromeDetails == ["同网址同时间重复": 1], "one duplicate")
        try require(audit.recent?.safariDetails == ["早于启用时间": 1, "页面未成功加载": 1], "two filtered visits")
        try require(
            try !String(decoding: JSONEncoder().encode(audit), as: UTF8.self).contains(".invalid"),
            "private details")
    }
    try fixture("separate new visits from older history and pair duplicate URLs one-to-one") { p, _ in
        try removeIfPresent(p.request)
        let e = SyncEngine(p, safariRunning: { true })
        try e.start(profile: "Default", direction: .both)
        let url = "https://twice.invalid/"
        try addSafari(p, url, at: 124.0)
        try addSafari(p, url, at: 125.0)
        try addChrome(p, url, chromeEpoch + 124_000_000)
        try addChrome(p, url, chromeEpoch + 126_000_000)
        try addChrome(p, url, chromeEpoch + 127_000_000)
        let report = try compareStores(p)
        guard let recent = report.recent else { throw Problem("missing recent comparison") }
        try require(
            recent.chrome == 3 && recent.safari == 2 && recent.exact == 1 && recent.sameURL == 1,
            "one exact visit, one time difference")
        try require(recent.chromeUnpaired == 1 && recent.safariUnpaired == 0, "no double credit")
        try require(
            report.allVisits.chromeUnpaired == 3 && report.allVisits.safariUnpaired == 1, "full comparison")
        try require(
            try !String(decoding: JSONEncoder().encode(report), as: UTF8.self).contains("twice"), "private")
    }
    try fixture("excluded visit reasons are accurate, exhaustive and contain no raw data") { p, m in
        try addChrome(p, "file:///tmp/private_file", visitTime)
        try addChrome(p, "chrome-extension://private_extension/page", visitTime)
        try addChrome(p, "custom-private-scheme:private_detail", visitTime)
        try addChrome(p, "http://", visitTime)
        try addChrome(p, "https://invalidtime.invalid/", 0)
        _ = try m.run(req)
        try simulateNativeImport(p)
        let report = try compareStores(p)
        try require(report.chromeExcluded == 6 && report.chromeExcludedByReason.count == 6, "exhaustive labels")
        try require(report.chromeExcludedByReason.values.reduce(0, +) == report.chromeExcluded, "total")
        try require(
            report.chromeExcludedByReason["浏览器内部页面"] == 1 && report.chromeExcludedByReason["本地文件"] == 1,
            "reason categories")
        try require(
            report.clean && report.chromeWebVisits == 2 && report.safariTotalVisits == 2,
            "no change to import rules")
        let encoded = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
        try require(
            !encoded.contains("private") && !report.summary.contains("private"), "no private data in report")
    }
    try fixture("verify live Chrome digest before binding and distinguish wrong profile") { p, _ in
        let id = UUID().uuidString
        let engine = SyncEngine(p, safariRunning: { false })
        _ = try engine.tick()
        try simulateNativeImport(p)
        _ = try handshake(p, id)
        let first = try compareStores(p)
        try require(
            first.storesMatch && first.extensionMatchesChrome == true && first.extensionBoundToProfile == nil,
            "pending binding")
        try require(!exists(p.out), "no write before binding")
        _ = try engine.tick()
        let bound = try compareStores(p)
        try require(
            bound.extensionMatchesChrome == true && bound.extensionBoundToProfile == true, "confirmed binding")
        let h = try read(Hello.self, p.hello)
        try save(Hello(instance: UUID().uuidString, digest: h.digest), p.hello)
        let wrong = try compareStores(p)
        try require(
            wrong.extensionMatchesChrome == true && wrong.extensionBoundToProfile == false,
            "same tree, distinct profile")
        try save(Hello(instance: id, digest: String(repeating: "0", count: 64)), p.hello)
        let changed = try compareStores(p)
        try require(
            changed.extensionMatchesChrome == false && changed.extensionBoundToProfile == true,
            "pending Chrome change")
    }
    try fixture("post-import audit detects per-visit, title and folder drift without disclosing URLs") { p, m in
        try fails("refuse audit before import") { _ = try compareStores(p) }
        _ = try m.run(req)
        try simulateNativeImport(p)
        let before = try chromeHashes(p)
        let good = try compareStores(p)
        try require(good.clean && good.matchedVisits == 2 && good.chromeExcluded == 1, "positive audit")
        try require(good.chromeUniqueURLs == 1 && good.safariUniqueURLs == 1, "unique URLs")
        try require(good.chromeBookmarks == 5 && good.chromeFolders == 2, "tree counts")
        try require(try chromeHashes(p) == before, "read-only")
        let json = try JSONEncoder().encode(good)
        try require(
            !String(decoding: json, as: UTF8.self).contains("https://"), "no URLs in verification output")
        let db = try DB(p.history, write: true)
        try db.exec("UPDATE history_visits SET title='altered' WHERE id=(SELECT MIN(id) FROM history_visits)")
        let diff = try compareStores(p)
        try require(
            !diff.clean && diff.initialTitlesOrVisitsDiffer == 1 && diff.matchedVisits == 2, "changed titles")
        try db.exec(
            "UPDATE history_visits SET visit_time=visit_time+0.001 WHERE id=(SELECT MAX(id) FROM history_visits)"
        )
        let shifted = try compareStores(p)
        try require(
            shifted.unmatchedSameURL == 1 && shifted.matchedVisits == 1, "timestamp mismatch stays visible")
        try require(shifted.heading.contains("书签一致") && !shifted.clean, "independent bookmark result")
        try editSafari(p) { $0.bar.reverse() }
        let drift = try compareStores(p)
        try require(
            drift.onlyInSafari == 1 && drift.missingInSafari == 1 && !drift.bookmarkTreeEqual,
            "equal counts, different content")
    }
}
