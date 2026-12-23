import AppKit
import SwiftUI

// Use the property wrapper so the standalone Command Line Tools need no Xcode macro plug-in.
private typealias ViewState<Value> = SwiftUI.State<Value>
enum DashboardAction {
    case permission, privacy, connect, retry, native, rebuild, backups, verify, pause
    case iCloud, google, guide, dismissGuide, reportFile, dismissAudit
    case profile(String)
    case direction(SyncDirection)
    case resolve(String)
    case start(String, SyncDirection, Bool)
}

final class DashboardModel: ObservableObject {
    @Published var status = Report(message: "正在连接…")
    @Published var imported = false
    @Published var accessibility = false
    @Published var working = false
    @Published var verification: Verification?
    @Published var guide = false
    @Published var reviewing = false
    @Published var actionError: String?
}

extension SyncDirection {
    fileprivate var arrow: String {
        switch self {
        case .both: return "arrow.left.arrow.right"
        case .toChrome: return "arrow.left"
        case .toSafari: return "arrow.right"
        }
    }
    fileprivate var segment: String {
        switch self {
        case .both: return "双向"
        case .toChrome: return "到 Chrome"
        case .toSafari: return "到 Safari"
        }
    }
}

private enum Ink {
    static let blue = Color(red: 0.105, green: 0.405, blue: 0.895)
    static let aqua = Color(red: 0.02, green: 0.70, blue: 0.77)
    static let green = Color(nsColor: .systemGreen)
    static let panel = Color(nsColor: .controlBackgroundColor)
    static let outline = Color.primary.opacity(0.085)
    static let field = Color.primary.opacity(0.048)
    static func text(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.45, green: 0.75, blue: 1) : blue
    }
}

extension View {
    fileprivate func panel(_ radius: CGFloat = 16) -> some View {
        background(Ink.panel, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Ink.outline, lineWidth: 0.75).allowsHitTesting(false))
    }
}

private struct HoverButton: ButtonStyle {
    let primary: Bool
    let circle: Bool
    @ViewState private var hovering = false
    init(primary: Bool = false, circle: Bool = false) {
        self.primary = primary
        self.circle = circle
    }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(primary ? Color.white : Color.primary)
            .background {
                RoundedRectangle(cornerRadius: circle ? 30 : 11, style: .continuous)
                    .fill(primary ? Ink.blue : Color.primary.opacity(hovering ? 0.095 : 0.055))
            }
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.72 : 1)
            .onHover { hovering = $0 }
    }
}

private struct BrowserMark: View {
    let chrome: Bool
    var size: CGFloat = 70
    private static func icon(_ id: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map {
            NSWorkspace.shared.icon(forFile: $0.path)
        }
    }
    static let chromeIcon = icon("com.google.Chrome")
    static let safariIcon = icon("com.apple.Safari")
    var body: some View {
        Group {
            if let icon = chrome ? Self.chromeIcon : Self.safariIcon {
                Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName: chrome ? "globe" : "safari.fill")
                    .resizable().scaledToFit().foregroundStyle(.blue).padding(size * 0.12)
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

private struct FlowCard: View {
    let mode: SyncDirection
    let paused: Bool
    let interactive: Bool
    let choose: (SyncDirection) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    private func browser(_ chrome: Bool) -> some View {
        VStack(spacing: 1) {
            BrowserMark(chrome: chrome, size: interactive ? 72 : 58)
                .shadow(color: Color.black.opacity(0.095), radius: 6, y: 4)
            Text(chrome ? "Chrome" : "Safari")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
        }.frame(width: 100)
    }
    private var connector: some View {
        ZStack {
            let color = paused ? Color.secondary : Ink.text(scheme)
            HStack(spacing: 0) {
                Circle().fill(color.opacity(0.55)).frame(width: 6, height: 6)
                Rectangle().fill(color.opacity(0.28)).frame(height: 1.5)
                Circle().fill(color.opacity(0.55)).frame(width: 6, height: 6)
            }
            Circle().fill(Ink.panel).frame(width: 46, height: 46)
                .shadow(color: Ink.blue.opacity(0.13), radius: 9, y: 3)
            Image(systemName: paused ? "pause.fill" : mode.arrow)
                .font(.system(size: 19, weight: .bold)).foregroundStyle(color)
                .contentTransition(.symbolEffect(.replace))
        }.padding(.bottom, 16)
    }
    private func segment(_ value: SyncDirection) -> some View {
        let selected = mode == value
        return Button {
            if !selected { choose(value) }
        } label: {
            HStack(spacing: 6) {
                if value != .toSafari { Image(systemName: value.arrow).fontWeight(.bold) }
                Text(value.segment)
                if value == .toSafari { Image(systemName: value.arrow).fontWeight(.bold) }
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.76))
            .frame(maxWidth: .infinity).frame(height: 33)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Ink.blue).shadow(color: Ink.blue.opacity(0.23), radius: 3, y: 2)
                }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(value.title).accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityIdentifier("mode." + value.rawValue)
            .help(value.title + (value.writesSafari ? " · 可自动同步网页书签的新增、改名、移动和删除" : " · 需要 Chrome 扩展"))
    }
    var body: some View {
        VStack(spacing: 17) {
            HStack(spacing: 0) {
                browser(true)
                connector
                browser(false)
            }.padding(.horizontal, 18)
                .accessibilityElement(children: .ignore).accessibilityLabel(paused ? "已暂停" : mode.title)
            if interactive {
                HStack(spacing: 3) {
                    segment(.toChrome)
                    segment(.both)
                    segment(.toSafari)
                }.padding(4)
                    .background(
                        Ink.panel.opacity(0.93), in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                    )
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Ink.outline))
            }
        }.padding(.horizontal, 16).padding(.top, interactive ? 16 : 12).padding(.bottom, 16)
            .background {
                ZStack {
                    LinearGradient(
                        colors: [Ink.blue.opacity(0.14), Ink.aqua.opacity(0.095)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                    RadialGradient(
                        colors: [Color.white.opacity(scheme == .dark ? 0.045 : 0.85), .clear],
                        center: UnitPoint(x: 0.55, y: 0.29), startRadius: 0, endRadius: 165)
                }.clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
            }
            .overlay(
                RoundedRectangle(cornerRadius: 21, style: .continuous).strokeBorder(Ink.blue.opacity(0.11))
            )
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: mode)
    }
}

private struct CloudLink: View {
    let apple: Bool
    let action: () -> Void
    @ViewState private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if apple {
                    Image(systemName: "icloud.fill").font(.system(size: 22, weight: .medium))
                        .foregroundStyle(
                            LinearGradient(colors: [.cyan, .blue], startPoint: .top, endPoint: .bottom)
                        )
                        .frame(width: 30)
                } else {
                    BrowserMark(chrome: true, size: 30)
                }
                Text(apple ? "iCloud" : "Google").font(.system(size: 14, weight: .semibold))
                Spacer()
                Image(systemName: "arrow.up.forward").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }.padding(.horizontal, 14).frame(height: 50)
                .background(Ink.blue.opacity(hover ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 14))
                .panel(14).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }
            .accessibilityLabel(apple ? "打开 iCloud 的 Safari 同步设置" : "打开 Google 账号的 Chrome 同步设置")
            .help(apple ? "系统设置 → iCloud → 查看全部 → Safari" : "Chrome → 管理您的同步数据")
    }
}

struct Dashboard: View {
    @ObservedObject var model: DashboardModel
    let action: (DashboardAction) -> Void
    @Environment(\.colorScheme) private var scheme
    @ViewState private var step = 0
    @ViewState private var draft: SyncDirection = .both
    @ViewState private var replace = false
    @ViewState private var profile = ""
    @ViewState private var showRecent = true
    @ViewState private var showUnpaired = false
    private var r: Report { model.status }
    private var paused: Bool { r.phase == "paused" }
    private var stopped: Bool { r.phase == "restored" }
    private var needsSetup: Bool { !model.imported && r.phase == "setup" }
    private var guiding: Bool { model.guide || needsSetup }
    private var accent: Color { Ink.text(scheme) }
    private var needsExtension: Bool { r.mode.writesChrome && !r.extensionConnected }
    private var stateLabel: String {
        switch r.phase {
        case "paused": return "已暂停"
        case "restored": return "已停用"
        case "active", "imported": return "运行中"
        case "conflict": return "待选择"
        case "error", "profiles": return "需处理"
        case "native": return "待导入"
        case "forward": return "部分连接"
        case "pending": return needsExtension ? "待连接" : "同步中"
        default: return "检查中"
        }
    }
    private var stateColor: Color {
        switch r.phase {
        case "active", "imported": return scheme == .dark ? .mint : Color(red: 0.0, green: 0.49, blue: 0.34)
        case "paused", "restored": return .secondary
        case "error": return .red
        case "pending" where !needsExtension: return accent
        default: return scheme == .dark ? .orange : Color(red: 0.72, green: 0.38, blue: 0)
        }
    }
    private func tool(_ icon: String, _ label: String, _ event: DashboardAction) -> some View {
        Button {
            action(event)
        } label: {
            Image(systemName: icon).font(.system(size: 14, weight: .medium))
                .frame(width: 31, height: 31).contentShape(Circle())
        }.buttonStyle(HoverButton(circle: true)).help(label).accessibilityLabel(label)
    }
    private var header: some View {
        HStack(spacing: 9) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 32, height: 32)
                .accessibilityHidden(true)
            Text("SafariBridge").font(.system(size: 20, weight: .bold, design: .rounded))
            Spacer()
            if model.reviewing {
                tool("xmark", "返回同步面板", .dismissAudit)
            } else if guiding {
                if model.imported { tool("xmark", "关闭引导", .dismissGuide) }
            } else {
                HStack(spacing: 6) {
                    Circle().fill(stateColor).frame(width: 7, height: 7)
                    Text(stateLabel).font(.system(size: 12, weight: .semibold)).foregroundStyle(stateColor)
                }.padding(.horizontal, 11).frame(height: 28)
                    .background(stateColor.opacity(0.105), in: Capsule()).help(r.message)
                if model.imported && !stopped {
                    tool(paused ? "play.fill" : "pause.fill", paused ? "恢复同步" : "暂停同步", .pause)
                        .disabled(model.working)
                }
            }
        }
    }

    private func metric(_ name: String, _ icon: String, _ count: Int?, hint: String) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 12, weight: .medium))
                Text(name).font(.system(size: 12, weight: .medium))
            }.foregroundStyle(.secondary)
            Text(count?.formatted() ?? "—").font(.system(size: 23, weight: .semibold, design: .rounded))
                .monospacedDigit().contentTransition(.numericText())
        }.frame(maxWidth: .infinity).help(hint).accessibilityElement(children: .combine)
    }
    private var metrics: some View {
        let a = r.counts["newChromeVisits"] ?? 0
        let b = r.counts["newSafariVisits"] ?? 0
        return HStack(spacing: 0) {
            if let chrome = r.counts["chromeBookmarks"], let safari = r.counts["safariBookmarks"],
                chrome != safari
            {
                VStack(spacing: 7) {
                    Text("两边书签").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        BrowserMark(chrome: true, size: 17)
                        Text(chrome.formatted())
                        BrowserMark(chrome: false, size: 17)
                        Text(safari.formatted())
                    }.font(.system(size: 14, weight: .semibold, design: .rounded)).lineLimit(1)
                        .minimumScaleFactor(0.75)
                }.frame(maxWidth: .infinity).accessibilityElement(children: .ignore)
                    .accessibilityLabel("Chrome \(chrome) 个书签，Safari \(safari) 个书签")
            } else {
                metric("书签", "bookmark", r.counts["chromeBookmarks"] ?? r.counts["bookmarks"], hint: "本机书签数")
            }
            Divider().frame(height: 34)
            metric(
                "新增访问", "clock", r.counts["newChromeVisits"] == nil ? nil : a + b,
                hint: "累计同步至 Safari \(a) 条，至 Chrome \(b) 条")
            Divider().frame(height: 34)
            metric("待发送", "tray", r.counts["queued"], hint: "等待发送至 Chrome 的访问记录")
        }.padding(.vertical, 15).panel()
    }

    private func taskButton(_ label: String, _ event: DashboardAction) -> some View {
        Button(label) { action(event) }.font(.system(size: 12, weight: .semibold))
            .controlSize(.regular).disabled(model.working)
    }
    private func notice<Buttons: View>(
        _ icon: String, _ text: String, _ color: Color = .orange,
        @ViewBuilder buttons: () -> Buttons
    ) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon).foregroundStyle(color).font(.system(size: 15, weight: .semibold))
            Text(text).font(.system(size: 12, weight: .medium)).lineLimit(3)
                .fixedSize(horizontal: false, vertical: true).help(text)
            Spacer(minLength: 0)
            buttons()
        }.padding(.horizontal, 12).frame(minHeight: 44)
            .padding(.vertical, 3).background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
    }
    @ViewBuilder private var attention: some View {
        if let issue = model.actionError {
            notice("exclamationmark.circle", issue, .red) { taskButton("重试", .retry) }
        } else if stopped {
            notice("pause.circle", r.message, .secondary) { taskButton("查看备份", .backups) }
        } else if paused {
            EmptyView()
        } else if r.phase == "native" {
            let stale = r.counts["nativeStale"] == 1
            let rename = (r.counts["nativeTitlesLeft"] ?? 0) > 0
            if r.counts["automaticInFlight"] == 1 {
                notice("arrow.triangle.2.circlepath", r.message, accent) { ProgressView().controlSize(.small) }
            } else {
                notice("square.and.arrow.down", r.message, accent) {
                    if !stale && !rename && r.counts["automaticRetry"] == 1 { taskButton("重试", .retry) }
                    taskButton(stale ? "重新准备" : (rename ? "核对标题" : "导入指引"), stale ? .rebuild : .native)
                }
            }
        } else if r.phase == "conflict" {
            notice("arrow.triangle.branch", r.message) {
                if r.mode.writesSafari && r.counts["chromeBookmarks"] != 0 {
                    taskButton("用 Chrome", .resolve("chrome"))
                }
                if r.mode.writesChrome && r.counts["safariBookmarks"] != 0 {
                    taskButton("用 Safari", .resolve("safari"))
                }
                if r.counts["chromeBookmarks"] == 0 && r.counts["safariBookmarks"] == 0 {
                    taskButton("检查", .retry)
                }
            }
        } else if r.phase == "error" || r.phase == "profiles" {
            notice("exclamationmark.triangle", r.message, .red) {
                if r.message.contains("磁盘") { taskButton("系统设置", .privacy) }
                taskButton("检查", .retry)
            }
        } else if needsExtension {
            notice("puzzlepiece.extension", r.message) { taskButton("连接 Chrome", .connect) }
        } else if r.phase == "pending" {
            notice("arrow.triangle.2.circlepath", r.message, accent) { ProgressView().controlSize(.small) }
        }
    }

    private var cloud: some View {
        VStack(spacing: 9) {
            HStack(spacing: 6) {
                Text("云同步设置").font(.system(size: 13, weight: .semibold))
                Spacer()
                if r.fields["automaticKind"]?.first == "delete" {
                    Label("删除 · 本机已核对", systemImage: "checkmark.circle")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        .help("已核对两边目录。删除后本机没有可供核实的服务器版本。")
                } else if let n = r.counts["automaticAdded"] ?? r.counts["automaticChanged"],
                    let verified = r.counts["automaticVerified"], n > 0
                {
                    let kind = r.fields["automaticKind"]?.first
                    let label = kind == "move" ? "移动目标" : (kind == "rename" ? "改名" : "新增书签")
                    Label(
                        label + (verified == n ? " · iCloud 已核实 \(verified)/\(n)" : " · 待核实 \(verified)/\(n)"),
                        systemImage: verified == n ? "checkmark.icloud" : "icloud"
                    )
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(
                        verified == n ? Color.green : Color.secondary
                    )
                    .help(kind == "move" ? "仅核实目标位置的服务器版本，不含原位置删除" : "按本次书签的服务器版本与修改时间核实，不代表其他设备已收到")
                } else if let audit = model.verification, let records = audit.safariServerRecords {
                    let date = Date(timeIntervalSince1970: Double(audit.checkedAt))
                    Text("上次核对  ·  iCloud \(records.bookmarks)/\(audit.safariBookmarks)")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        .help(audit.recordSummary + "\n" + date.formatted() + " · Safari 本机缓存")
                }
            }
            HStack(spacing: 10) {
                CloudLink(apple: true) { action(.iCloud) }
                CloudLink(apple: false) { action(.google) }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            tool("questionmark", "设置引导", .guide)
            tool("folder", "数据与备份", .backups)
            if r.mode.writesSafari { tool("accessibility", "辅助功能 · 自动同步书签", .permission) }
            Spacer(minLength: 0)
            if model.working {
                ProgressView().controlSize(.small)
            } else if let epoch = r.counts["lastSync"], epoch > 0 {
                let date = Date(timeIntervalSince1970: Double(epoch))
                Text(
                    "上次同步 "
                        + date.formatted(
                            date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated,
                            time: .shortened)
                ).font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).help(date.formatted())
            }
            Button {
                action(.verify)
            } label: {
                Label("核对数据", systemImage: "checkmark.circle").font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12).frame(height: 32)
            }.buttonStyle(HoverButton(primary: true, circle: true))
                .disabled(model.working || !model.imported || stopped)
                .opacity(model.working || !model.imported || stopped ? 0.5 : 1)
        }
    }

    private var overview: some View {
        VStack(spacing: 15) {
            FlowCard(mode: r.mode, paused: paused || stopped, interactive: model.imported && !stopped) {
                action(.direction($0))
            }.disabled(model.working || r.phase == "error")
            attention
            if !model.accessibility && r.mode.writesSafari && !paused && !stopped
                && ["active", "imported", "native"].contains(r.phase)
            {
                notice("accessibility", "自动同步 Safari 书签", accent) { taskButton("开启辅助功能", .permission) }
            }
            metrics
            cloud.padding(.top, 1)
            Divider()
            footer
        }
    }

    private func comparisonLine(_ title: String, _ a: Int, _ b: Int) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 13, weight: .medium))
            Spacer()
            Text(a.formatted()).frame(width: 90, alignment: .trailing)
            Text(b.formatted()).frame(width: 90, alignment: .trailing)
        }.font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
    }
    @ViewBuilder private func breakdown(_ name: String, _ values: [String: Int]?) -> some View {
        if let values, !values.isEmpty {
            Text(name).font(.system(size: 13, weight: .semibold))
            ForEach(values.keys.sorted(), id: \.self) { reason in
                HStack {
                    Text(reason).foregroundStyle(.secondary)
                    Spacer()
                    Text((values[reason] ?? 0).formatted()).monospacedDigit()
                }.font(.system(size: 12))
            }
        }
    }
    private func resultLine(
        _ title: String, _ detail: String, _ ok: Bool, icon: String = "exclamationmark.circle.fill"
    ) -> some View {
        HStack(spacing: 9) {
            Image(systemName: ok ? "checkmark.circle.fill" : icon)
                .foregroundStyle(ok ? Ink.green : .orange).font(.system(size: 16))
            Text(title).font(.system(size: 13, weight: .medium))
            Spacer(minLength: 5)
            Text(detail).font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
        }
    }
    private func audit(_ v: Verification) -> some View {
        let matched = v.beforeAndAfterStable && v.bookmarkTreeEqual && !v.nativeImportPending
        let healthy =
            v.backupVerified && v.chromeIntegrity && v.safariIntegrity && v.chromeOrphanVisits == 0
            && v.safariOrphanVisits == 0 && v.historyCountsIncorrect == 0
        let date = Date(timeIntervalSince1970: TimeInterval(v.checkedAt))
        let history = showRecent ? (v.recent ?? v.allVisits) : v.allVisits
        return VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 9) {
                Image(systemName: matched ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(matched ? Ink.green : .orange).font(.system(size: 23))
                Text(
                    !v.beforeAndAfterStable
                        ? "核对期间有变化"
                        : (v.nativeImportPending ? "待完成 Safari 导入" : (matched ? "两边书签一致" : "两边书签有差异"))
                ).font(.system(size: 18, weight: .bold))
                Spacer()
                Text(date.formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Text("本机数据").foregroundStyle(.secondary)
                    Spacer()
                    ForEach([true, false], id: \.self) { chrome in
                        HStack(spacing: 4) {
                            BrowserMark(chrome: chrome, size: 21)
                            Text(chrome ? "Chrome" : "Safari")
                        }.frame(width: 90, alignment: .trailing)
                    }
                }.font(.system(size: 12, weight: .semibold))
                Divider()
                comparisonLine("书签", v.chromeBookmarks, v.safariBookmarks)
                comparisonLine("文件夹", v.chromeFolders, v.safariFolders)
                Divider()
                if v.recent != nil {
                    HStack {
                        Text("访问记录").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                        Spacer()
                        Picker("访问记录范围", selection: $showRecent) {
                            Text("首次后新增").tag(true)
                            Text("全部历史").tag(false)
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 188)
                    }
                }
                comparisonLine("网页访问", history.chrome, history.safari)
                if showRecent
                    && (history.chromeDetails?.isEmpty == false || history.safariDetails?.isEmpty == false)
                {
                    Button {
                        showUnpaired = true
                    } label: {
                        HStack(spacing: 6) {
                            Text("未配对访问").font(.system(size: 13, weight: .medium))
                            Image(systemName: "info.circle").foregroundStyle(accent)
                            Spacer()
                            Text(history.chromeUnpaired.formatted()).frame(width: 90, alignment: .trailing)
                            Text(history.safariUnpaired.formatted()).frame(width: 90, alignment: .trailing)
                        }.font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).help("查看未配对访问分类")
                        .popover(isPresented: $showUnpaired) {
                            VStack(alignment: .leading, spacing: 10) {
                                breakdown("Chrome", history.chromeDetails)
                                breakdown("Safari", history.safariDetails)
                            }.padding(17).frame(width: 228)
                        }
                } else {
                    comparisonLine("未配对访问", history.chromeUnpaired, history.safariUnpaired)
                        .help("按网址和访问次数一一配对，时间不同的访问单独列出。")
                }
            }.padding(16).panel()
            VStack(spacing: 13) {
                resultLine(
                    "iCloud 服务器版本",
                    "\(v.safariServerRecords?.bookmarks ?? 0)/\(v.safariBookmarks) 书签 · \(v.safariServerRecords?.folders ?? 0)/\(v.safariFolders) 文件夹",
                    v.hasServerVersions, icon: "icloud")
                resultLine("数据库与备份", healthy ? "完整" : "需检查", healthy)
                resultLine(
                    "同网址访问", "\(history.exact.formatted()) 条时间相同 · \(history.sameURL.formatted()) 条时间不同",
                    history.chromeUnpaired == 0 && history.safariUnpaired == 0 && history.sameURL == 0,
                    icon: "clock")
            }.padding(16).panel()
            Text("iCloud 数据取自 Safari 本机缓存。Chrome 接收访问时会记录写入时间。")
                .foregroundStyle(.secondary).font(.system(size: 11)).fixedSize(
                    horizontal: false, vertical: true)
            if let issue = model.actionError {
                notice("exclamationmark.circle", issue, .red) { EmptyView() }
            }
            HStack {
                Button {
                    action(.reportFile)
                } label: {
                    Label("查看报告", systemImage: "doc.text").padding(.horizontal, 13).frame(height: 33)
                }.buttonStyle(HoverButton())
                Spacer()
                if model.working { ProgressView().controlSize(.small) }
                Button {
                    action(.verify)
                } label: {
                    Label("重新核对", systemImage: "arrow.clockwise").padding(.horizontal, 13).frame(height: 33)
                }.buttonStyle(HoverButton(primary: true)).disabled(model.working)
            }
        }
    }

    private func requirement(
        _ name: String, _ hint: String, _ icon: String, _ ok: Bool, _ button: String,
        _ event: DashboardAction
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: ok ? "checkmark.circle.fill" : icon)
                .foregroundStyle(ok ? Ink.green : accent).font(.system(size: 20)).frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.system(size: 14, weight: .semibold))
                Text(hint).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).lineLimit(3).help(hint)
            }
            Spacer(minLength: 0)
            if !ok { taskButton(button, event) }
        }.padding(14)
    }

    private var setupReady: Bool { model.imported ? r.phase != "error" : r.counts["ready"] == 1 }
    private var currentProfile: String { profile.isEmpty ? r.profile : profile }
    private var canProceed: Bool {
        if model.working { return false }
        if step == 1 && !model.imported {
            return setupReady && currentProfile == r.profile
                && (draft != .toSafari || r.counts["chromeBookmarks"] != 0)
                && (draft != .toChrome || r.extensionConnected)
        }
        if step == 2 && !model.imported {
            return setupReady && currentProfile == r.profile && (draft != .toChrome || r.extensionConnected)
                && (!replace || r.counts["chromeBookmarks"] != 0)
        }
        return true
    }
    private var guideHeader: some View {
        VStack(spacing: 13) {
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    Capsule().fill(i <= step ? accent : Ink.field).frame(width: i == step ? 36 : 16, height: 5)
                }
            }.accessibilityElement(children: .ignore).accessibilityLabel("第 \(step + 1) 步，共 3 步")
            Text(["选择同步方向", "连接浏览器", model.imported ? "检查设置" : "准备开始"][step])
                .font(.system(size: 23, weight: .bold, design: .rounded))
        }.padding(.top, 5)
    }
    @ViewBuilder private var guideContent: some View {
        if step == 0 {
            FlowCard(mode: draft, paused: false, interactive: true) { choice in
                draft = choice
                if !draft.writesSafari { replace = false }
            }
            HStack(spacing: 16) {
                Label("书签", systemImage: "bookmark.fill")
                Label("新增访问", systemImage: "clock.fill")
            }.font(.system(size: 13, weight: .semibold)).foregroundStyle(accent)
            Text(draft.writesSafari ? "开启辅助功能，自动同步新增、改名、移动和删除" : "Chrome 扩展会接收 Safari 的更改")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        } else if step == 1 {
            VStack(spacing: 0) {
                if let profiles = r.fields["profiles"], profiles.count > 1 && !model.imported {
                    Picker(
                        "Chrome 个人资料",
                        selection: Binding(
                            get: { currentProfile },
                            set: {
                                profile = $0
                                action(.profile($0))
                            })
                    ) {
                        ForEach(profiles, id: \.self) { Text($0).tag($0) }
                    }.padding(14)
                    Divider().padding(.horizontal, 14)
                }
                requirement(
                    "完全磁盘访问权限",
                    setupReady ? "可读取两边的书签和历史" : r.message,
                    "lock.shield", setupReady, "系统设置", .privacy)
                if draft.writesSafari {
                    Divider().padding(.horizontal, 14)
                    requirement(
                        PermissionKind.accessibility.title,
                        model.accessibility ? "可自动同步书签" : "自动同步书签 · 可稍后设置", "accessibility",
                        model.accessibility, "去开启", .permission)
                }
                if draft.writesChrome {
                    Divider().padding(.horizontal, 14)
                    requirement(
                        "Chrome 扩展",
                        r.extensionConnected
                            ? "已连接 · " + currentProfile : (draft == .both ? "可稍后连接，等待期间保留队列" : "在选定的个人资料中加载扩展"),
                        "puzzlepiece.extension", r.extensionConnected, "连接", .connect)
                }
            }.panel()
            if draft == .toSafari && r.counts["chromeBookmarks"] == 0 {
                Text("请先在 Chrome 添加书签").foregroundStyle(.orange)
            }
            Button {
                action(.retry)
            } label: {
                Label("重新检查", systemImage: "arrow.clockwise")
            }.buttonStyle(.link).disabled(model.working)
            cloud
        } else {
            FlowCard(mode: draft, paused: false, interactive: false) { _ in }
            VStack(spacing: 0) {
                requirement(
                    draft.title,
                    model.imported ? "保留已有进度" : (r.counts["equal"] == 1 ? "两边书签一致" : "先备份，书签不同时由你选择"),
                    "bookmark", true, "", .retry)
                Divider().padding(.horizontal, 14)
                if !model.imported && draft.writesSafari && (r.counts["chromeBookmarks"] ?? 0) > 0 {
                    Toggle(isOn: $replace) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("用 Chrome 替换 Safari 历史").font(.system(size: 13, weight: .medium))
                            Text(replace ? "将移除原有访问，需退出 Safari" : "默认只同步今后的访问")
                                .font(.system(size: 12)).foregroundStyle(replace ? Color.orange : .secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.toggleStyle(.switch).padding(14).accessibilityLabel("用 Chrome 历史替换 Safari 的全部历史")
                } else {
                    requirement("新增访问", "关闭窗口后，仍在菜单栏运行", "clock", true, "", .retry)
                }
            }.panel()
        }
    }
    private func advance() {
        if step < 2 {
            step += 1
        } else if model.imported {
            if draft == r.mode { action(.dismissGuide) } else { action(.direction(draft)) }
        } else {
            action(.start(currentProfile, draft, replace))
        }
    }
    private var onboarding: some View {
        VStack(spacing: 16) {
            guideHeader
            Spacer(minLength: 0)
            guideContent
            Spacer(minLength: 0)
            if let problem = model.actionError {
                notice("exclamationmark.circle", problem, .red) { taskButton("检查", .retry) }
            }
            HStack {
                if step > 0 {
                    Button {
                        step -= 1
                    } label: {
                        Label("上一步", systemImage: "chevron.left").padding(.horizontal, 13).frame(height: 35)
                    }.buttonStyle(HoverButton())
                }
                Spacer()
                if model.working { ProgressView().controlSize(.small) }
                Button(action: advance) {
                    HStack(spacing: 7) {
                        Text(step < 2 ? "继续" : (model.imported ? "完成" : "开始同步"))
                        Image(systemName: step < 2 ? "arrow.right" : "checkmark")
                    }.font(.system(size: 14, weight: .semibold)).padding(.horizontal, 20).frame(height: 36)
                }.buttonStyle(HoverButton(primary: true, circle: true))
                    .keyboardShortcut(.defaultAction).disabled(!canProceed).opacity(canProceed ? 1 : 0.5)
            }
        }.frame(minHeight: 427)
    }
    private func resetGuide() {
        draft = r.mode
        profile = r.profile
        step = 0
        replace = false
    }
    var body: some View {
        VStack(spacing: 16) {
            header
            if model.reviewing, let verification = model.verification {
                audit(verification)
            } else if guiding {
                onboarding
            } else {
                overview
            }
        }.padding(.horizontal, 23).padding(.top, 6).padding(.bottom, 21)
            .frame(width: 488).fixedSize(horizontal: false, vertical: true)
            .background(Color(nsColor: .windowBackgroundColor))
            .onAppear { resetGuide() }
            .onChange(of: guiding) { _, active in if active { resetGuide() } }
            .onChange(of: r.profile) { _, name in if !name.isEmpty { profile = name } }
    }
}
