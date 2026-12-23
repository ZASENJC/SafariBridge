import AppKit
import Darwin
import SwiftUI

umask(0o077)
#if ISOLATED_UI
    let paths = try makeUITestPaths()
#else
    let paths = Paths()
#endif
try privateDir(paths.app)
let lockFD = open(paths.app.appendingPathComponent("session.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
guard lockFD >= 0, flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { exit(0) }
let engine = SyncEngine(
    paths,
    safariRunning: {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").isEmpty
    })
let worker = DispatchQueue(label: "local.stu.SafariBridge.sync", qos: .utility)

final class Bridge: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private let model = DashboardModel()
    private var window: NSWindow?
    private let permissions = PermissionGuide()
    private var firstReport = true
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        dashboard()
        return true
    }
    @objc func dashboard() {
        if window == nil {
            let view = Dashboard(model: model) { [weak self] in self?.perform($0) }
            let content = NSHostingView(rootView: view)
            let w = NSWindow(
                contentRect: NSRect(origin: .zero, size: content.fittingSize),
                styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "SafariBridge"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.contentView = content
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    let menu = NSMenu()
    private var busy = false
    private var quitAfterTick = false
    private var registered = false
    private var setupProfile: String?
    private var afterTick: (() -> Void)?
    private var next = Date.distantPast
    private var last = Report(message: "正在检查同步条件…")
    private var written: Report?
    private var timer: Timer?
    func add(_ title: String, _ action: Selector? = nil, value: String? = nil, icon: String? = nil) {
        let row = NSMenuItem(title: title, action: action, keyEquivalent: "")
        row.target = self
        row.representedObject = value
        if let icon { row.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
        menu.addItem(row)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if ISOLATED_UI
            registered = true
            if CommandLine.arguments.contains("--render") {
                do { try renderScreens() } catch {
                    print(error)
                    exit(1)
                }
                NSApp.terminate(nil)
                return
            }
        #endif
        #if !ISOLATED_UI
            engine.bookmarkWriter = SafariWriter()
        #endif
        model.verification = try? read(Verification.self, paths.comparison)
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        item.menu = menu
        updateIcon()
        run()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.run() }
        timer.tolerance = 0.35
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if busy {
            quitAfterTick = true
            return .terminateLater
        }
        return .terminateNow
    }
    func applicationWillTerminate(_ notification: Notification) {
        try? removeIfPresent(paths.online)
        #if ISOLATED_UI
            try? removeIfPresent(paths.library)
        #endif
    }
    func updateIcon() {
        let symbol: String
        switch last.phase {
        case "setup": symbol = "link.circle"
        case "paused", "restored": symbol = "pause.circle"
        case "error", "conflict", "profiles": symbol = "exclamationmark.arrow.triangle.2.circlepath"
        case "native": symbol = "square.and.arrow.down.on.square"
        case "forward", "pending": symbol = "arrow.right.circle"
        default:
            switch last.mode {
            case .both: symbol = "arrow.triangle.2.circlepath"
            case .toChrome: symbol = "arrow.left.circle"
            case .toSafari: symbol = "arrow.right.circle"
            }
        }
        item.button?.image =
            NSImage(systemSymbolName: symbol, accessibilityDescription: "SafariBridge")
            ?? NSImage(
                systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "SafariBridge")
        item.button?.toolTip = "SafariBridge · " + last.message
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        add("SafariBridge", #selector(dashboard), icon: "rectangle.on.rectangle")
        add(last.message)
        if model.imported && last.phase != "restored" {
            let list = NSMenu()
            for direction in [SyncDirection.toSafari, .both, .toChrome] {
                let entry = NSMenuItem(
                    title: direction.title, action: #selector(selectDirection(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = direction.rawValue
                entry.state = direction == last.mode ? .on : .off
                list.addItem(entry)
            }
            add("同步方向", icon: "arrow.left.arrow.right")
            menu.items.last?.submenu = list
        } else if !model.imported {
            add("设置引导…", #selector(dashboard), icon: "sparkles")
        }
        if last.phase == "profiles", let profiles = last.fields["profiles"] {
            menu.addItem(.separator())
            for name in profiles {
                add("使用 " + name, #selector(selectProfile(_:)), value: name, icon: "person.crop.circle")
            }
        }
        if model.imported && last.mode.writesSafari && !busy && !exists(paths.paused)
            && last.phase != "restored"
        {
            if last.counts["automaticInFlight"] == 1 {
                add("正在核对 Safari 书签…")
            } else if exists(paths.nativePlan) {
                if let a = last.counts["nativeLocal"], let b = last.counts["stagedBookmarks"] {
                    add("本机 Safari \(a) 个 · 待核对 Chrome \(b) 个")
                }
                if (last.counts["nativeTitlesLeft"] ?? 0) > 0 {
                    add("核对同名书签标题…", #selector(showNative), icon: "pencil")
                } else {
                    add("显示 Safari 原生导入文件…", #selector(showNative), icon: "doc")
                }
                add("按最新 Chrome 重新准备文件…", #selector(rebuildNative), icon: "arrow.clockwise")
                if let plan = try? read(NativePlan.self, paths.nativePlan), plan.reason == "reimport" {
                    if let folder = try? plan.backup(paths),
                        !exists(folder.appendingPathComponent("BeforeLegacyRecovery.plist"))
                    {
                        add("修复 1.0 旧版书签基线…", #selector(legacyRecovery), icon: "arrow.uturn.backward")
                    }
                    add("取消未开始的重新导入", #selector(cancelNative), icon: "xmark.circle")
                }
            } else {
                add("用 Safari 原生重新导入书签…", #selector(prepareNative), icon: "square.and.arrow.down")
            }
        }
        if last.phase == "conflict" {
            menu.addItem(.separator())
            if last.mode.writesSafari { add("保留 Chrome 书签…", #selector(resolve(_:)), value: "chrome") }
            if last.mode.writesChrome { add("保留 Safari 书签…", #selector(resolve(_:)), value: "safari") }
        }
        menu.addItem(.separator())
        if !busy && last.phase != "restored" {
            add("立即检查", #selector(refresh), icon: "arrow.clockwise")
            if exists(paths.initialDone) {
                add("核对两边数据…", #selector(checkData), icon: "checkmark.rectangle.stack")
            }
            if model.imported || exists(paths.paused) {
                let paused = exists(paths.paused)
                add(paused ? "恢复同步" : "暂停同步", #selector(toggle), icon: paused ? "play" : "pause")
            }
        } else if busy {
            add("正在处理…")
        }
        if !last.extensionConnected && last.mode.writesChrome {
            add("连接 Chrome 扩展…", #selector(showExtension), icon: "puzzlepiece.extension")
        }
        let advanced = NSMenu()
        func option(_ title: String, _ selector: Selector) {
            let row = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            row.target = self
            advanced.addItem(row)
        }
        option("iCloud 同步设置…", #selector(openICloud))
        option("Google 同步设置…", #selector(openGoogle))
        option("管理 Chrome 扩展…", #selector(manageExtension))
        advanced.addItem(.separator())
        if model.imported && last.mode.writesSafari {
            option("自动同步 Safari 书签", #selector(toggleAutomatic))
            advanced.items.last?.state = !exists(paths.manualOnly) && model.accessibility ? .on : .off
        }
        option("辅助功能 · 自动同步书签…", #selector(accessibilitySettings))
        option("完全磁盘访问权限…", #selector(privacy))
        option("查看本地数据与备份", #selector(folder))
        if exists(paths.backup) && !exists(paths.nativePlan) && !busy && last.phase != "restored" {
            option("恢复首次同步前的 Safari…", #selector(restore))
        }
        add("设置与备份", icon: "gearshape")
        menu.items.last?.submenu = advanced
        menu.addItem(.separator())
        add("退出 SafariBridge", #selector(quit))
    }
    func alert(_ title: String, _ detail: String, _ action: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = detail
        a.addButton(withTitle: action)
        a.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal() == .alertFirstButtonReturn
    }
    func perform(_ event: DashboardAction) {
        model.actionError = nil
        switch event {
        case .permission: accessibilitySettings()
        case .privacy: privacy()
        case .connect: showExtension()
        case .retry: refresh()
        case .native: showNative()
        case .rebuild: rebuildNative()
        case .backups: folder()
        case .verify: checkData()
        case .pause: toggle()
        case .iCloud: openICloud()
        case .google: openGoogle()
        case .guide: model.guide = true
        case .dismissGuide: model.guide = false
        case .dismissAudit: model.reviewing = false
        case .reportFile: NSWorkspace.shared.activateFileViewerSelecting([paths.comparison])
        case .profile(let name):
            setupProfile = name
            refresh()
        case .direction(let mode): changeDirection(mode)
        case .resolve(let source): choose(source)
        case .start(let profile, let mode, let replace):
            if replace
                && !alert(
                    "替换 Safari 的全部历史记录？",
                    "将备份后移除原有访问，用 \(profile) 的 Chrome 历史替换。书签另由 Safari 导入。请先退出 Safari。",
                    "备份并替换")
            {
                return
            }
            run(force: true) { try engine.start(profile: profile, direction: mode, replace: replace) }
        }
    }
    @objc func selectDirection(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = SyncDirection(rawValue: raw) else {
            return
        }
        changeDirection(mode)
    }
    func changeDirection(_ mode: SyncDirection) {
        guard mode != last.mode else {
            model.guide = false
            return
        }
        let pending = !mode.writesChrome ? (last.counts["queued"] ?? 0) : 0
        let batch = !mode.writesSafari ? (try? read(NativePlan.self, paths.nativePlan))?.batch : nil
        var warning = [String]()
        if pending > 0 { warning.append("将跳过 \(pending) 条待发送的访问，Safari 原记录保留。") }
        if batch != nil { warning.append("将撤下尚未使用的导入文件。请先关闭 Safari 导入窗口。") }
        if !warning.isEmpty && !alert("切换到" + mode.title + "？", warning.joined(separator: "\n"), "切换") {
            return
        }
        run(force: true) {
            try engine.setDirection(mode, discardPending: pending > 0, cancelBatch: batch)
        }
    }
    @objc func openICloud() {
        let link = URL(
            string:
                "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings?email/prefs/storage?root=APPLE_ACCOUNT&path=ICLOUD_SERVICE/SHOW_ALL_APPS"
        )!
        if !NSWorkspace.shared.open(link) {
            fail(Problem("请打开系统设置 → Apple 账户 → iCloud → 查看全部 → Safari"))
        }
    }
    @objc func openGoogle() {
        do {
            let h = try? read(Hello.self, paths.hello)
            let state = try? read(SyncState.self, paths.state)
            let matched = state == nil ? last.extensionConnected : state?.instance == h?.instance
            guard let h, h.uiVersion == 1, fresh(paths.hello, 7), matched else {
                openChrome(.account)
                return
            }
            if fresh(paths.openSettings, 6) { return }
            let request = SettingsRequest(instance: h.instance, id: UUID().uuidString)
            try save(request, paths.openSettings)
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self] in
                let ack = try? read(SettingsRequest.self, paths.openedSettings)
                if ack?.id != request.id || ack?.instance != request.instance {
                    self?.offerChromeLink(.account)
                }
            }
        } catch { fail(error) }
    }
    enum ChromePage: String {
        case account = "chrome://settings/syncSetup/advanced"
        case extensions = "chrome://extensions/"
    }
    @objc func manageExtension() { openChrome(.extensions) }
    func openChrome(_ page: ChromePage) {
        // Only allow these fixed internal pages in the selected Chrome profile.
        // Passing a chrome: URL to the default browser can send it to Safari.
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome"),
            let binary = Bundle(url: url)?.executableURL
        else {
            fail(Problem("未找到 Google Chrome"))
            return
        }
        guard fm.isExecutableFile(atPath: binary.path) else {
            fail(Problem("无法打开 Chrome"))
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([URL(string: page.rawValue)!], withApplicationAt: url, configuration: config) {
            _, error in
            if error != nil { DispatchQueue.main.async { self.offerChromeLink(page) } }
        }
    }
    func offerChromeLink(_ page: ChromePage) {
        guard alert("在 Chrome 中继续", "将地址粘贴到 Chrome 地址栏并回车。\n\n" + page.rawValue, "复制并打开 Chrome") else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(page.rawValue, forType: .string)
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }
    @objc func prepareNative() {
        guard !busy, last.mode.writesSafari, !exists(paths.nativePlan),
            alert(
                "准备 Safari 原生导入？", "将备份本机书签并生成仅含 Chrome 书签的 HTML。核对完成前不会把 Safari 书签回写 Chrome。历史记录和密码不重复导入。",
                "准备文件")
        else { return }
        do {
            try touch(paths.nativeRequest)
            run(force: true)
        } catch { fail(error) }
    }
    @objc func legacyRecovery() {
        guard !busy, exists(paths.nativePlan),
            alert(
                "仅恢复旧版导入前的 Safari 书签？",
                "仅用于 1.0 版直接替换后 iCloud 未收到书签的情况。请先退出 Safari。保留历史记录和 Chrome，恢复原有书签身份后，由 Safari 原生导入和移除旧书签。",
                "恢复书签基线")
        else { return }
        do {
            let plan = try read(NativePlan.self, paths.nativePlan)
            try save(plan.batch, paths.recoverBookmarks)
            run(force: true)
        } catch { fail(error) }
    }
    @objc func rebuildNative() {
        guard !busy, exists(paths.nativePlan),
            alert(
                "重新准备导入文件？",
                "请先关闭之前的 Safari 导入对话框。保留当前批次的本机备份，使用最新 Chrome 书签生成新文件。不会移除浏览器中的任何项目。", "重新准备")
        else { return }
        do {
            let plan = try read(NativePlan.self, paths.nativePlan)
            try save(plan.batch, paths.nativeRefresh)
            run(force: true)
        } catch { fail(error) }
    }
    @objc func cancelNative() {
        guard !busy, exists(paths.nativePlan) else { return }
        do {
            try touch(paths.nativeCancel)
            run(force: true)
        } catch { fail(error) }
    }
    @objc func showNative() {
        guard !busy, exists(paths.nativePlan) else { return }
        let report: NativeReport
        do {
            let plan = try read(NativePlan.self, paths.nativePlan)
            try plan.validateHTML(paths)
            let state = try read(SyncState.self, paths.state)
            let snapshot = try Snapshot(paths, state)
            report = try NativeReport(paths, plan, snapshot)
            guard report.sourceStable else {
                throw Problem("Chrome 已变化，请按最新书签重新准备文件")
            }
        } catch {
            fail(error)
            return
        }
        if report.ready {
            run(force: true)
            return
        }
        if let count = report.remainingTitles, count > 0, let place = report.nextTitleLocation {
            let a = NSAlert()
            a.messageText = "还有 \(count) 个临时标题"
            a.informativeText =
                "在 Safari「书签 → 编辑书签」中定位「\(place)」，只删除标题末尾临时添加的「 〔同名 数字〕」。保留原来的标题和网址。保存后将自动核对下一项。无需重复导入。"
            a.addButton(withTitle: "好")
            NSApp.activate(ignoringOtherApps: true)
            a.runModal()
            return
        }
        var guide = "①  Safari → 文件 → 从文件或文件夹导入浏览数据\n②  只选 Bookmarks.html，完成系统验证\n"
        if let place = report.additionLocation {
            guide += "③  在「编辑书签」中将新增项放到「\(place)」"
        } else {
            guide += "③  将书签栏拷贝到个人收藏，核对链接和目录后再移除旧副本"
            if let count = report.markedTitles, count > 0 {
                guide += "\n\n有 \(count) 个同名项目，整理目录后按提示移除临时后缀。"
            }
        }
        if alert("用 Safari 导入一次", guide, "在访达中显示") {
            do {
                var plan = try read(NativePlan.self, paths.nativePlan)
                guard plan.batch == report.batch else { throw Problem("批次已更改，请重新核对") }
                if plan.automatic == true {
                    plan.automatic = false
                    try save(plan, paths.nativePlan)
                }
                NSWorkspace.shared.activateFileViewerSelecting([paths.nativeHTML])
            } catch { fail(error) }
        }
    }
    @objc func toggleAutomatic() {
        guard model.accessibility else {
            accessibilitySettings()
            return
        }
        run(force: true) {
            if exists(paths.manualOnly) {
                try removeIfPresent(paths.manualOnly)
            } else {
                try touch(paths.manualOnly)
            }
            engine.automationIssue = nil
        }
    }
    @objc func privacy() { permissions.show(.disk) }
    @objc func accessibilitySettings() { permissions.show(.accessibility) }
    @objc func showExtension() {
        let guide = NSAlert()
        guide.messageText = "在 Chrome 中加载 SafariBridge"
        guide.informativeText = "①  开启开发者模式\n②  选择「加载未打包的扩展程序」\n③  按 ⇧⌘G，选择下面的文件夹\n\n" + paths.ext.path
        guide.addButton(withTitle: "打开扩展页")
        guide.addButton(withTitle: "显示文件夹")
        guide.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        switch guide.runModal() {
        case .alertFirstButtonReturn: openChrome(.extensions)
        case .alertSecondButtonReturn: NSWorkspace.shared.activateFileViewerSelecting([paths.ext])
        default: break
        }
    }
    @objc func folder() { NSWorkspace.shared.open(paths.app) }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func toggle() {
        run(force: true) {
            if exists(paths.paused) { try removeIfPresent(paths.paused) } else { try lockout(paths) }
        }
    }
    @objc func restore() {
        guard !busy, alert("恢复 Safari 书签和历史？", "请先退出 Safari。将额外备份当前状态，恢复导入前的本机副本并停止同步。Chrome 保持不变。", "恢复并停用")
        else { return }
        do {
            guard !engine.migration.running() else { throw Problem("请先用 ⌘Q 退出 Safari") }
            try lockout(paths)
            try save(true, paths.restore)
            refresh()
        } catch { fail(error) }
    }
    @objc func selectProfile(_ sender: NSMenuItem) {
        guard !busy, let name = sender.representedObject as? String,
            alert("以 " + name + " 为准？", "将备份本机 Safari，替换历史并准备书签原生导入，保留阅读列表。", "开始首次同步")
        else { return }
        do {
            _ = try paths.profile(name)
            try save(FirstRequest(profile: name, action: "replace-safari-from-chrome-once"), paths.request)
            try save(true, paths.app.appendingPathComponent("selected-" + name))
            refresh()
        } catch { fail(error) }
    }
    @objc func resolve(_ sender: NSMenuItem) {
        if let keep = sender.representedObject as? String { choose(keep) }
    }
    func choose(_ keep: String) {
        guard last.phase == "conflict", last.mode.permits(source: keep) else { return }
        let source = keep == "chrome" ? "Chrome" : "Safari"
        let detail =
            keep == "chrome"
            ? "将备份两边的书签，并准备 Safari 原生导入文件。"
            : "将备份两边的书签，用 Safari 替换 Chrome 书签。仅在 Chrome 中的项目会从 Chrome 移除。"
        do {
            let v = try Snapshot(paths, read(SyncState.self, paths.state))
            let counts = "Chrome \(v.chrome.tree.count) 个  ·  Safari \(v.tree.count) 个\n"
            guard alert("以 \(source) 书签为准？", counts + detail, "使用 " + source) else { return }
            run(force: true) { try engine.choose(keep, expected: v) }
        } catch { fail(error) }
    }
    func fail(_ error: Error) {
        model.actionError = safeMessage(error)
        dashboard()
    }
    @objc func checkData() {
        guard model.imported else { return }
        run(force: true, revealReport: true)
    }
    @objc func refresh() {
        if last.counts["automaticRetry"] == 1 {
            run(force: true) { engine.automationIssue = nil }
        } else {
            run(force: true)
        }
    }
    func run(force: Bool = false, revealReport: Bool = false, change: (() throws -> Void)? = nil) {
        #if !ISOLATED_UI
            let trusted = AXIsProcessTrusted()
            if model.accessibility != trusted { model.accessibility = trusted }
        #endif
        if exists(paths.showDashboard) {
            let requested = fresh(paths.showDashboard, 8)
            try? removeIfPresent(paths.showDashboard)
            if requested { dashboard() }
        }
        if !force && (next > Date() || NSApp.modalWindow != nil) { return }
        if busy {
            if force && afterTick == nil {
                afterTick = { [weak self] in self?.run(force: force, revealReport: revealReport, change: change)
                }
            }
            return
        }
        busy = true
        if force {
            model.working = true
            model.actionError = nil
        }
        let profile = setupProfile
        let previous = last
        worker.async {
            var result: Report
            var changeError: String?
            do {
                if !self.registered {
                    let contents = Bundle.main.bundleURL.appendingPathComponent("Contents")
                    try prepareExtension(paths, from: contents.appendingPathComponent("Resources/Extension"))
                    let host = contents.appendingPathComponent("MacOS/SafariBridgeHost")
                    try registerHost(paths, executable: host)
                    self.registered = true
                }
                if let change {
                    do { try change() } catch { changeError = safeMessage(error) }
                }
                // A manual comparison opens fresh read-only connections. Do not run a sync
                // first, since that would conceal a pre-existing difference.
                if changeError != nil {
                    result = previous
                } else if change == nil && (revealReport || exists(paths.verifyRequest))
                    && exists(paths.initialDone) && !exists(paths.journal)
                {
                    let comparison = try compareStores(paths)
                    try save(comparison, paths.comparison)
                    try removeIfPresent(paths.verifyRequest)
                    DispatchQueue.main.async {
                        self.model.verification = comparison
                        if revealReport {
                            self.model.reviewing = true
                            self.dashboard()
                        }
                    }
                    result = (try? read(Report.self, paths.status)) ?? Report(message: "核对完成")
                    result.updated = Int(Date().timeIntervalSince1970)
                } else {
                    result = try engine.tick(force: force, profile: profile)
                    if result.phase == "imported" {
                        try touch(paths.verifyRequest)
                    }
                }
            } catch {
                try? removeIfPresent(paths.online)
                if revealReport { changeError = safeMessage(error) }
                if exists(paths.initialDone) && exists(paths.verifyRequest) {
                    try? removeIfPresent(paths.verifyRequest)
                }
                if let state = try? read(SyncState.self, paths.state) {
                    result = engine.report(state, safeMessage(error), "error", false)
                } else if !self.registered && !exists(paths.state) && !exists(paths.initialDone)
                    && !exists(paths.backup)
                {
                    result = Report(message: safeMessage(error), phase: "setup")
                } else {
                    result = Report(message: safeMessage(error), phase: "error")
                }
            }
            do {
                if self.written?.message != result.message || self.written?.counts != result.counts
                    || self.written?.direction != result.direction || self.written?.profile != result.profile
                    || self.written?.extensionConnected != result.extensionConnected
                    || self.written?.fields != result.fields
                    || self.written?.phase != result.phase || !fresh(paths.status, 60)
                {
                    try save(result, paths.status)
                    self.written = result
                }
            } catch { result = Report(message: safeMessage(error), phase: "error") }
            let r = result
            let issue = changeError
            DispatchQueue.main.async {
                self.last = r
                self.updateIcon()
                self.model.status = r
                self.model.working = false
                self.model.imported = exists(paths.initialDone)
                if let issue {
                    self.model.actionError = issue
                    self.dashboard()
                } else if change != nil {
                    self.model.guide = false
                }
                if self.firstReport {
                    self.firstReport = false
                    if !self.model.imported { self.dashboard() }
                }
                if ["error", "profiles", "restored", "paused"].contains(r.phase) {
                    self.next = Date().addingTimeInterval(10)
                } else {
                    self.next = .distantPast
                }
                self.busy = false
                if self.quitAfterTick {
                    NSApp.reply(toApplicationShouldTerminate: true)
                } else if let pending = self.afterTick {
                    self.afterTick = nil
                    pending()
                }
            }
        }
    }
}
let delegate = Bridge()
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
