#if ISOLATED_UI
    import AppKit
    import SwiftUI

    // Compiled only into an isolated test bundle. Never register a native host or use a real profile.
    func makeUITestPaths() throws -> Paths {
        let p = Paths(fm.temporaryDirectory.appendingPathComponent("SafariBridge-UI-" + UUID().uuidString))
        try seed(p)
        return p
    }

    func renderScreens() throws {
        let dir = URL(fileURLWithPath: ".build/screens")
        try privateDir(dir)
        for (phase, mode, text) in [
            ("active", SyncDirection.both, "双向同步"), ("paused", .toChrome, "同步已暂停"),
            ("setup", .both, "连接浏览器"), ("audit", .both, "核对数据"), ("conflict", .both, "书签有冲突或大量删除，等待选择"),
            ("native", .toSafari, "Chrome 新增 1 个书签 · 等待 Safari 原生导入"),
            ("forward", .both, "等待 Chrome 扩展"), ("error", .toChrome, "请允许 SafariBridge 完全访问磁盘，然后重新打开应用"),
        ] {
            for dark in [false, true] {
                let model = DashboardModel()
                model.imported = phase != "setup"
                var status = Report(message: text, phase: phase)
                status.direction = mode
                status.extensionConnected = phase != "forward"
                status.profile = "Default"
                status.counts = [
                    "bookmarks": 320, "newChromeVisits": 48, "newSafariVisits": 8,
                    "queued": 0, "lastSync": Int(Date().timeIntervalSince1970),
                ]
                model.status = status
                var verification = Verification()
                verification.safariBookmarks = 320
                verification.chromeBookmarks = 320
                verification.safariFolders = 12
                verification.chromeFolders = 12
                verification.chromeWebVisits = 1210
                verification.safariTotalVisits = 1224
                verification.matchedVisits = 1202
                verification.onlyInSafari = 22
                verification.missingInSafari = 8
                verification.recent = HistoryComparison(chrome: 35, safari: 34, exact: 33, sameURL: 1)
                verification.beforeAndAfterStable = true
                verification.bookmarkTreeEqual = true
                verification.backupVerified = true
                verification.chromeIntegrity = true
                verification.safariIntegrity = true
                var records = try RecordVerification(
                    SafariDocument(Data(contentsOf: paths.bookmarks)), since: nil)
                records.bookmarks = 320
                records.folders = 12
                records.distinctRecords = 332
                verification.safariServerRecords = records
                model.verification = verification
                model.reviewing = phase == "audit"
                let view = NSHostingView(rootView: Dashboard(model: model) { _ in })
                let window = NSWindow(
                    contentRect: NSRect(origin: .zero, size: view.fittingSize), styleMask: [.borderless],
                    backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.contentView = view
                view.layoutSubtreeIfNeeded()
                let size = view.fittingSize
                guard size.width <= 500, size.height < 670 else {
                    throw Problem("unexpected window size \(size)")
                }
                window.setContentSize(size)
                window.displayIfNeeded()
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    throw Problem("bitmap")
                }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let name = phase + (dark ? "-dark" : "-light") + ".png"
                try bitmap.representation(using: .png, properties: [:])?.write(
                    to: dir.appendingPathComponent(name))
                print("PASS", name, size)
                window.close()
            }
        }
    }
#endif
