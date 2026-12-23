import Foundation

private func chromeNow() -> Int64 {
    Int64(Date().timeIntervalSinceReferenceDate * 1_000_000) + chromeEpoch
}

func checkDirections() throws {
    try fixture("registration retains Chrome manifest format and refuses another extension") { p, _ in
        let binary = URL(fileURLWithPath: CommandLine.arguments[0])
        try registerHost(p, executable: binary)
        let manifest = p.chrome.appendingPathComponent("NativeMessagingHosts/" + hostName + ".json")
        var parsed = try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any]
        try require(
            parsed?["allowed_origins"] as? [String] == ["chrome-extension://" + extensionID + "/"],
            "only the designated extension")
        try registerHost(p, executable: binary)
        parsed?["allowed_origins"] = ["chrome-extension://unrelated/"]
        let bytes = try JSONSerialization.data(withJSONObject: parsed ?? [:])
        try writeData(bytes, to: manifest)
        try fails("don't overwrite another extension") { try registerHost(p, executable: binary) }
        try require(try Data(contentsOf: manifest) == bytes, "existing host preserved")
    }
    for mode in SyncDirection.allCases {
        try fixture("setup \(mode.rawValue) is read-only until consent, first alignment and restart") { p, _ in
            try removeIfPresent(p.request)
            let bytes = try Data(contentsOf: p.bookmarks)
            let hashes = try chromeHashes(p)
            let e = SyncEngine(p, safariRunning: { true })
            let intro = try e.tick()
            try require(intro.phase == "setup" && intro.counts["ready"] == 1, "preflight")
            try require(!exists(p.state) && !exists(p.backup) && !exists(p.out), "no implicit setup")
            try fails("unsafe profile") { try e.start(profile: "../", direction: mode) }
            try e.start(profile: "Default", direction: mode)
            try fails("no duplicate setup") { try e.start(profile: "Default", direction: mode) }
            let id = UUID().uuidString
            _ = try handshake(p, id)
            let first = try e.tick()
            try require(first.mode == mode && first.phase == "conflict", "first choice required")
            try require(!exists(p.out) && !exists(p.nativePlan), "conflict prevents writes")
            try original(p, bytes)
            try require(try chromeHashes(p) == hashes, "Chrome immutable at setup")
            let audit = try compareStores(p)
            try require(
                audit.backupVerified && audit.initialTitlesOrVisitsDiffer == 0
                    && audit.missingInitialVisits == 0, "no phantom migration")
            let next = SyncEngine(p, safariRunning: { true })
            try require(try next.tick().mode == mode, "mode persists")
            if mode.writesSafari {
                if mode == .toSafari { try fails("reject reverse") { try next.choose("safari") } }
                try next.choose("chrome")
                try require(try next.tick().phase == "native", "explicit staged comparison")
                try simulateNativeImport(p)
                try require(try compareStores(p).bookmarkTreeEqual, "native equal")
            } else {
                try fails("reject forward") { try next.choose("chrome") }
                try next.choose("safari")
                _ = try next.tick()
                try require(
                    try handshake(p, id).command?.tree == SafariDocument(bytes).tree, "extension target")
                try require(!exists(p.nativePlan), "source immutable")
                try original(p, bytes)
            }
        }
    }
    try fixture("Chrome only to Safari, disabled reverse protected at engine and host") { p, _ in
        let e = SyncEngine(p, safariRunning: { false })
        _ = try e.tick()
        try simulateNativeImport(p)
        try require(try read(SyncState.self, p.state).direction == nil, "legacy state")
        try e.setDirection(.toSafari)
        try require(try e.tick().phase == "active", "no extension required")
        let id = UUID().uuidString
        _ = try handshake(p, id)
        try addSafari(p, "https://should-not-return.invalid/")
        try addChrome(p, "https://from-chrome.invalid/", chromeNow())
        try setChrome(p, bar: sample + [link("New", "https://new.invalid/")])
        let report = try e.tick(force: true)
        try require(report.phase == "native" && report.counts["newChromeVisits"] == 1, "forward only")
        try require(report.counts["queued"] == 0 && !exists(p.out), "no reverse history")
        try simulateNativeImport(p)
        try editSafari(p) { $0.bar.reverse() }
        try require(
            try e.tick(force: true).phase == "conflict" && !exists(p.out), "destination edits protected")
        try fails("can't use destination") { try e.choose("safari") }
        try e.queue(Command(id: "stale", instance: id, expected: "", target: nil, tree: nil, items: []))
        try require(try handshake(p, id).command == nil, "host blocks forged direction")
        try fails("unsafe command on disk") { _ = try e.tick() }
    }
    try fixture("Safari only to Chrome, history read only and destination edits protected") { p, _ in
        let e = SyncEngine(p, safariRunning: { false })
        _ = try e.tick()
        try simulateNativeImport(p)
        try e.setDirection(.toChrome)
        try addChrome(p, "https://ignored.invalid/", chromeNow())
        try addSafari(p, "https://send.invalid/")
        let before = try Data(contentsOf: p.bookmarks)
        let snapshot = try DB(p.history)
        let version = try snapshot.int("PRAGMA data_version")
        let waiting = try e.tick(force: true)
        try require(waiting.phase == "pending" && waiting.counts["queued"] == 1, "offline reverse")
        try touch(p.nativeRequest)
        let id = UUID().uuidString
        _ = try handshake(p, id)
        _ = try e.tick(force: true)
        guard let send = try handshake(p, id).command else { throw Problem("no allowed visit") }
        try require(send.items.map(\.url) == ["https://send.invalid/"], "reverse only")
        try fails("inflight command fenced") { try e.setDirection(.toSafari, discardPending: true) }
        let ack = Receipt(
            id: send.id, instance: id, digest: "",
            sent: [Sent(key: send.items[0].key, time: Date().timeIntervalSince1970 * 1000)])
        _ = try handshake(p, id, ack)
        _ = try e.tick()
        try setChrome(p, bar: sample.reversed())
        try require(try e.tick(force: true).phase == "conflict", "no native when destination changed")
        try require(!exists(p.nativePlan) && !exists(p.nativeRequest), "native request ignored")
        try require(
            try Data(contentsOf: p.bookmarks) == before && snapshot.int("PRAGMA data_version") == version,
            "Safari untouched")
        try e.choose("safari")
        _ = try e.tick()
        // Stale Chrome digest blocks the command until the matching content is observed.
        _ = try handshake(p, id)
        _ = try e.tick()
        try require(try handshake(p, id).command?.tree == SafariDocument(before).tree, "confirmed repair")
    }
    try fixture("cutover skips disabled visits, delayed replays and unreleased queue") { p, _ in
        let e = SyncEngine(p, safariRunning: { false })
        _ = try e.tick()
        try simulateNativeImport(p)
        try addSafari(p, "https://queued.invalid/")
        _ = try e.tick(force: true)
        try fails("queue consent") { try e.setDirection(.toSafari) }
        try e.setDirection(.toSafari, discardPending: true)
        try addSafari(p, "https://disabled.invalid/")
        try e.setDirection(.toChrome)
        try addChrome(p, "https://disabled-too.invalid/", chromeNow())
        try e.setDirection(.both)
        try addSafari(p, "https://replayed.invalid/", at: Date().timeIntervalSinceReferenceDate - 60)
        try addChrome(p, "https://old.invalid/", visitTime)
        try addSafari(p, "https://newer.invalid/")
        try addChrome(p, "https://latest.invalid/", chromeNow())
        let r = try SyncEngine(p, safariRunning: { true }).tick(force: true)
        try require(r.counts["newChromeVisits"] == 1 && r.counts["queued"] == 1, "no delayed backfill")
    }
    try fixture("incomplete imports block unsafe direction changes, untouched batch can be abandoned") { p, _ in
        let e = SyncEngine(p, safariRunning: { false })
        _ = try e.tick()
        let plan = try read(NativePlan.self, p.nativePlan)
        try fails("no consent") { try e.setDirection(.toChrome) }
        let old = try Data(contentsOf: p.bookmarks)
        try editSafari(p) { $0.bar.removeAll() }
        try fails("started") { try e.setDirection(.toChrome, cancelBatch: plan.batch) }
        try writeData(old, to: p.bookmarks)
        try e.setDirection(.toChrome, cancelBatch: plan.batch)
        try require(try !exists(p.nativePlan) && e.tick().phase == "conflict", "no implicit overwrite")
    }
    try fixture("new history setup interruption never rewrites live Safari") { p, m in
        try removeIfPresent(p.request)
        try save(CommitJournal(digest: "", phase: "connect"), p.journal)
        let bytes = try Data(contentsOf: p.bookmarks)
        _ = try Archive.make(p, into: p.backup, db: DB(p.history), data: bytes)
        try addSafari(p, "https://after-setup.invalid/")
        try m.recover()
        try require(
            try DB(p.history).int("SELECT COUNT(*) FROM history_visits") == 2 && !exists(p.journal),
            "no restore")
    }
    try fixture("empty Chrome destination allowed, legacy replacement still protected") { p, _ in
        try removeIfPresent(p.request)
        try setChrome(p, bar: [], other: [], mobile: [])
        let e = SyncEngine(p, safariRunning: { false })
        try fails("no migration in reverse") {
            try e.start(profile: "Default", direction: .toChrome, replace: true)
        }
        try fails("empty source") { try e.start(profile: "Default", direction: .toSafari) }
        try e.start(profile: "Default", direction: .toChrome)
        try require(try e.tick().phase == "conflict", "empty destination allowed with consent")
        try e.choose("safari")
        let hello = Hello(instance: UUID().uuidString, digest: try digest(Tree()))
        _ = try hostResponse(p, Packet(hello: hello, receipt: nil))
        _ = try e.tick()
        try require(try read(Command.self, p.out).tree?.count == 3, "ready for first Chrome write")
    }
    try fixture("popup uses only aggregate status, fixed shortcuts and the matched extension") { p, _ in
        let e = SyncEngine(p, safariRunning: { false })
        _ = try e.tick()
        try simulateNativeImport(p)
        let id = UUID().uuidString
        let old = try handshake(p, id)
        try require(old.status == nil, "old extension compatible")
        try e.setDirection(.toSafari)
        var r = try e.tick(force: true)
        r.message = "private"
        r.fields["notShared"] = ["private"]
        try save(r, p.status)
        let request = SettingsRequest(instance: id, id: UUID().uuidString)
        try save(request, p.openSettings)
        let hello = try Hello(instance: id, digest: digest(ChromeSource(p, name: "Default").tree), uiVersion: 1)
        let packet = Packet(hello: hello, receipt: nil, showDashboard: true)
        let response = try hostResponse(p, packet)
        let data = String(decoding: try JSONEncoder().encode(response), as: UTF8.self)
        try require(
            response.status?.direction == .toSafari && response.status?.bookmarks == 5
                && !data.contains("Default") && !data.contains("private") && !data.contains("http"),
            "aggregate only")
        try require(
            response.settingsID == request.id && exists(p.showDashboard) && !exists(p.openSettings),
            "single delivery")
        let ack = try hostResponse(p, Packet(hello: hello, receipt: nil, settingsOpened: request.id))
        try require(
            try ack.settingsID == nil && read(SettingsRequest.self, p.openedSettings).id == request.id,
            "UI acknowledgement")
        try save(request, p.openSettings)
        try fm.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: p.openSettings.path)
        try require(try hostResponse(p, packet).settingsID == nil, "expired click ignored")
        try removeIfPresent(p.hello)
        try removeIfPresent(p.showDashboard)
        let wrong = Hello(instance: UUID().uuidString, digest: hello.digest, uiVersion: 1)
        let other = try hostResponse(p, Packet(hello: wrong, receipt: nil, showDashboard: true))
        try require(other.status == nil && !exists(p.showDashboard), "wrong profile cannot read popup status")
    }
    try fixture("destructive setup requires compatible direction and preserves selected policy") { p, _ in
        try removeIfPresent(p.request)
        let e = SyncEngine(p, safariRunning: { false })
        try fails("reject reverse replacement") {
            try e.start(profile: "Default", direction: .toChrome, replace: true)
        }
        try e.start(profile: "Default", direction: .toSafari, replace: true)
        let r = try e.tick()
        try require(
            r.mode == .toSafari && r.phase == "native" && r.counts["initialVisits"] == 2,
            "explicit legacy import")
        try simulateNativeImport(p)
        try require(try e.tick().phase == "active" && !exists(p.out), "one-way after import")
    }
    try fixture("a confirmed bookmark choice expires on concurrent edits") { p, _ in
        try removeIfPresent(p.request)
        let e = SyncEngine(p, safariRunning: { false })
        try e.start(profile: "Default", direction: .both)
        let shown = try Snapshot(p, read(SyncState.self, p.state))
        try setChrome(p, bar: sample.reversed())
        try fails("changed after confirmation") { try e.choose("safari", expected: shown) }
        try require(try !exists(p.resolve) && e.tick().phase == "conflict", "no stale repair")
    }
}
