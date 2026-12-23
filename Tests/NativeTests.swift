import Foundation

func checkNativeImport() throws {
    try fixture("sibling names stay unique, suffixes are reversible and never sent to Chrome") { p, m in
        let a = link("页面", "https://first.invalid/")
        let b = link("页面", "https://second.invalid/")
        let c = link("页面 〔同名 2〕", "https://literal.invalid/")
        try setChrome(p, bar: [folder("资料", [a, b, c, a]), folder("资料", [a])], other: [], mobile: [])
        _ = try m.run(req)
        let src = try ChromeSource(p, name: "Default").tree
        let layout = NativeLayout(src)
        let marked = layout.content
        try require(layout.marked == 3 && marked.count == src.count, "all links retained")
        try require(marked.bar[1].title == "资料 〔同名 2〕", "duplicate folders")
        try require(marked.bar[1].children[0].title == "页面", "per-folder namespace")
        try require(
            marked.bar[0].children.map(\.title) == ["页面", "页面 〔同名 3〕", "页面 〔同名 2〕", "页面 〔同名 4〕"],
            "skip literal suffix collisions")
        let html = try String(contentsOf: p.nativeHTML, encoding: .utf8)
        try require(
            html.contains("页面 〔同名 4〕") && html.contains("https://second.invalid/"), "unique HTML titles")
        try require(try SafariHTML.export(src) == Data(html.utf8), "exporter and staged layout agree")
        let e = SyncEngine(p, safariRunning: { true })
        let id = UUID().uuidString
        _ = try handshake(p, id)
        try editSafari(p) { $0 = marked }
        let result = try e.tick(force: true)
        try require(
            result.phase == "native" && result.counts["nativeTitlesLeft"] == 3
                && result.fields["nativeTitleLocation"] == ["个人收藏 › 第 1 项 › 第 2 项"],
            "guide first restoration")
        let plan = try read(NativePlan.self, p.nativePlan)
        let delivered = try plan.backup(p).appendingPathComponent("NativeResult.plist")
        let saved = try Data(contentsOf: delivered)
        try require(try SafariDocument(saved).tree == marked, "first native result saved")
        try editSafari(p) { $0.bar[0].children[1].title = "页面" }
        try require(try e.tick(force: true).counts["nativeTitlesLeft"] == 2, "partial progress")
        try require(try Data(contentsOf: delivered) == saved && !exists(p.out), "no overwrite or echo")
        try editSafari(p) { $0.bar[0].children[2].title = "页面" }
        try require(try e.tick(force: true).counts["nativeTitlesLeft"] == 0, "literal title is not stripped")
        try require(exists(p.nativePlan) && !exists(p.out), "unexpected title stays protected")
        try editSafari(p) { $0 = src }
        try require(
            try e.tick(force: true).phase == "imported" && !exists(p.nativeHTML), "exact originals only")
    }
    try fixture("single insertion exports one link, with verified target and crash recovery") { p, m in
        _ = try m.run(req)
        try simulateNativeImport(p)
        let e = SyncEngine(p, safariRunning: { true })
        let old = try ChromeSource(p, name: "Default").tree
        let item = link("重复", "https://one-new.invalid/")
        let changed = folder("资料", [link("中文 🧭", site), item, link("重复", site), folder("空", [])])
        try setChrome(p, bar: [changed, sample[1]])
        let target = try ChromeSource(p, name: "Default").tree
        let r = try e.tick(force: true)
        try require(r.fields["nativeAdditionLocation"] == ["个人收藏 › 第 1 项 › 第 2 项"], "nested position")
        let html = try String(contentsOf: p.nativeHTML, encoding: .utf8)
        try require(
            html.components(separatedBy: "<DT><A ").count == 2 && html.contains("one-new.invalid")
                && !html.contains("example.org") && !html.contains("同名"), "no full duplicate import")
        try removeIfPresent(p.nativeHTML)
        let restored = SyncEngine(p, safariRunning: { true })
        _ = try restored.tick()
        try require(try String(contentsOf: p.nativeHTML, encoding: .utf8) == html, "recovered same delta")
        var drift = target
        drift.bar[1].title = "renamed"
        try require(NativeLayout(drift, previous: old).addition == nil, "sibling changed")
        drift = target
        drift.other.reverse()
        drift.other[0].title = "changed"
        try require(NativeLayout(drift, previous: old).addition == nil, "another section changed")
        try require(NativeLayout(old, previous: target).addition == nil, "deletion is not an addition")
        try editSafari(p) { $0.other.append(target.bar[0].children[1]) }
        try require(try restored.tick(force: true).phase == "native" && !exists(p.out), "wrong parent")
        try simulateNativeImport(p)
        try require(try compareStores(p).bookmarkTreeEqual, "entire source verified")
    }
    try fixture("older plans recover the original HTML after an upgrade") { p, m in
        try setChrome(p, bar: [link("same", site), link("same", site + "2")], other: [], mobile: [])
        _ = try m.run(req)
        let tree = try ChromeSource(p, name: "Default").tree
        let original = try SafariHTML.encode(tree)
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: p.nativePlan)) as! Plist
        json.removeValue(forKey: "layoutVersion")
        json["htmlSHA"] = sha(original)
        try writeData(JSONSerialization.data(withJSONObject: json), to: p.nativePlan)
        try removeIfPresent(p.nativeHTML)
        let e = SyncEngine(p, safariRunning: { true })
        try require(try e.tick().phase == "native", "old plan still active")
        try require(try Data(contentsOf: p.nativeHTML) == original, "legacy digest preserved")
    }
    try fixture("Safari HTML, escaping, repeated URLs, hierarchy and restricted file permissions") { p, m in
        let title = #"<script>"危险" & 🧭</script>"#
        let linkURL = "https://x.invalid/?p=1&b=2#anchor"
        try setChrome(p, bar: [folder("中文 & 资料", [link(title, linkURL), link(title, linkURL)])])
        let before = try Data(contentsOf: p.bookmarks)
        _ = try m.run(req)
        let html = try String(contentsOf: p.nativeHTML, encoding: .utf8)
        try require(html.contains("NETSCAPE-Bookmark-file-1") && html.contains("charset=UTF-8"), "format")
        try require(html.contains("&lt;script&gt;&quot;危险&quot; &amp; 🧭"), "title escaping")
        try require(html.components(separatedBy: "p=1&amp;b=2#anchor").count == 3, "identical URL retained")
        try require(!html.contains("<script>") && !html.contains("old.invalid"), "no injected HTML or old data")
        try require(html.contains("中文 &amp; 资料") && html.contains(SafariDocument.mobileTitle), "hierarchy")
        let attributes = try fm.attributesOfItem(atPath: p.nativeHTML.path)
        try require((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600, "restricted HTML")
        try require(try Data(contentsOf: p.bookmarks) == before, "no direct bookmark writes")
        try simulateNativeImport(p)
        try require(!exists(p.nativeHTML) && !exists(p.nativePlan), "clean handoff")
    }
    try fixture("reimport gate, no false success, no duplicate or intermediate tree backflow") { p, m in
        _ = try m.run(req)
        try simulateNativeImport(p)
        let before = try chromeHashes(p)
        let id = UUID().uuidString
        _ = try handshake(p, id)
        let e = SyncEngine(p, safariRunning: { true })
        try touch(p.nativeRequest)
        try require(try e.tick().phase == "native", "same tree is not an import")
        let r = try read(NativeReport.self, p.nativeReport)
        try require(r.treeEqual && !r.ready && r.newNodes == 0, "must see fresh Safari nodes")
        try require(
            try !String(decoding: Data(contentsOf: p.nativeReport), as: UTF8.self).contains("https:"),
            "aggregate only")
        try editSafari(p) { $0.other.append(Link(title: "imported", children: $0.bar)) }
        let restarted = SyncEngine(p, safariRunning: { true })
        try require(try restarted.tick().phase == "native", "survive restart")
        try require(try handshake(p, id).command == nil && !exists(p.out), "no echo")
        try touch(p.nativeCancel)
        try fails("block cancelling changed Safari") { _ = try restarted.tick() }
        try require(exists(p.nativePlan), "lock retained")
        try editSafari(p) { $0 = Tree() }
        try require(try restarted.tick().phase == "native", "intermediate empty store")
        try require(!exists(p.out), "no reverse deletion")
        try simulateNativeImport(p)
        try require(try chromeHashes(p) == before, "Chrome unchanged")
        let complete = try read(NativeReport.self, p.nativeReport)
        try require(
            complete.ready && complete.reusedUUIDs == 0 && complete.current.linkedBookmarks == 0,
            "local replacement can be distinct from iCloud metadata")
    }
    try fixture("concurrent source change and damaged HTML fail closed") { p, m in
        _ = try m.run(req)
        let engine = SyncEngine(p, safariRunning: { false })
        try setChrome(p, other: [])
        try require(try engine.tick().phase == "native", "source change quarantined")
        try require(try !read(NativeReport.self, p.nativeReport).sourceStable, "drift visible")
        try writeData(Data("tamper".utf8), to: p.nativeHTML)
        try fails("tampered HTML") { _ = try engine.tick() }
        try require(exists(p.nativePlan) && !exists(p.out), "no writes on failure")
    }
    try fixture("fresh batch after Chrome changes, recovery of lost HTML, and cancellation guard") { p, m in
        _ = try m.run(req)
        let e = SyncEngine(p, safariRunning: { true })
        let old = try read(NativePlan.self, p.nativePlan)
        try removeIfPresent(p.nativeHTML)
        _ = try e.tick(force: true)
        try old.validateHTML(p)
        try setChrome(p, bar: sample + [link("after", "https://later.invalid/")])
        try save("stale", p.nativeRefresh)
        try fails("cannot refresh a different batch") { _ = try e.tick(force: true) }
        try save(old.batch, p.nativeRefresh)
        let latest = try e.tick(force: true)
        try require(latest.phase == "native" && latest.counts["stagedBookmarks"] == 6, "new target recorded")
        try require(try read(NativePlan.self, p.nativePlan).batch != old.batch, "distinct batch")
        try require(
            try exists(old.backup(p).appendingPathComponent("Bookmarks.plist")), "previous backup retained")
        try simulateNativeImport(p)
        try touch(p.nativeRequest)
        _ = try e.tick(force: true)
        try touch(p.nativeCancel)
        _ = try e.tick(force: true)
        try require(!exists(p.nativePlan) && !exists(p.nativeHTML) && !exists(p.out), "safe cancel")
    }
    try fixture("server IDs alone do not count as CloudKit metadata") { p, m in
        _ = try m.run(req)
        try simulateNativeImport(p)
        let doc = try SafariDocument(Data(contentsOf: p.bookmarks))
        var root = doc.root
        func mark(_ node: Plist) -> Plist {
            var copy = node
            var sync: Plist = ["ServerID": UUID().uuidString]
            if copy["URLString"] != nil { sync["Data"] = Data([3, 7]) }
            copy["Sync"] = sync
            if let nested = copy["Children"] as? [Plist] { copy["Children"] = nested.map(mark) }
            return copy
        }
        root = mark(root)
        try writeData(
            PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0), to: p.bookmarks
        )
        let report = try compareStores(p)
        let counts = report.safariServerMetadata
        try require(counts?.linkedBookmarks == 5 && counts?.linkedFolders == 2, "all local IDs")
        try require(counts?.bookmarksWithSyncData == 5 && counts?.foldersWithSyncData == 0, "metadata separate")
        try require(
            counts?.distinctSyncData == 1 && counts?.firstBarItemHasSyncData == false, "do not overcount")
        try require(report.nativeSourceStillMatches == true && report.nativeBatchFreshNodes == 7, "fresh audit")
        try require(report.safariServerRecords?.distinctRecords == 0, "invalid data is not a server receipt")
        try require(report.safariServerRecords?.firstFavorite == false, "no false first record")
        try require(
            report.safariServerRecords?.missingByTopLevelFolder.values.reduce(0, +) == 7, "missing coverage")
    }
    try fixture("v1 bookmark-only recovery checks cloud cursor, running app and archive, leaves history intact")
    { p, m in
        func annotated(_ node: Plist) -> Plist {
            var copy = node
            copy["Sync"] = ["ServerID": UUID().uuidString]
            if let children = node["Children"] as? [Plist] { copy["Children"] = children.map(annotated) }
            return copy
        }
        var original = try annotated(SafariDocument(Data(contentsOf: p.bookmarks)).root)
        original["Sync"] = ["CloudKitAccountHash": Data([3]), "ServerData": Data([1, 2])]
        let bytes = try PropertyListSerialization.data(fromPropertyList: original, format: .binary, options: 0)
        try writeData(bytes, to: p.bookmarks)
        _ = try m.run(req)
        try simulateNativeImport(p)
        let e = SyncEngine(p, safariRunning: { false })
        try touch(p.nativeRequest)
        _ = try e.tick()
        let plan = try read(NativePlan.self, p.nativePlan)
        let state = try read(SyncState.self, p.state)
        let before = try Data(contentsOf: p.bookmarks)
        try fails("Safari in use") { try plan.recoverLegacyBookmarks(p, state, running: { true }) }
        var drifted = try SafariDocument(before).root
        drifted["Sync"] = ["CloudKitAccountHash": Data([3]), "ServerData": Data([9])]
        try writeData(
            PropertyListSerialization.data(fromPropertyList: drifted, format: .binary, options: 0),
            to: p.bookmarks)
        try fails("cloud advanced") { try plan.recoverLegacyBookmarks(p, state, running: { false }) }
        try writeData(before, to: p.bookmarks)
        try save(plan.batch, p.recoverBookmarks)
        try require(try e.tick(force: true).phase == "native", "recovery remains protected")
        try require(
            try Data(contentsOf: p.bookmarks) == bytes, "only the verified Safari original was restored")
        try require(try DB(p.history).int("SELECT COUNT(*) FROM history_visits") == 2, "history unaffected")
        try require(
            try Data(contentsOf: plan.backup(p).appendingPathComponent("BeforeLegacyRecovery.plist")) == before,
            "reversible")
        try fails("cannot repeat recovery") { try plan.recoverLegacyBookmarks(p, state, running: { false }) }
        try simulateNativeImport(p)
    }
}
