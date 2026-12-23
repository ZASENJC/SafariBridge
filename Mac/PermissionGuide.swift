import AppKit
import SwiftUI

private typealias PermissionState<T> = SwiftUI.State<T>

enum PermissionKind {
    case accessibility, disk
    var title: String {
        if self == .disk { return "完全磁盘访问权限" }
        if #available(macOS 27.0, *) { return "设备控制和数据访问" }
        return "辅助功能"
    }
    var purpose: String { self == .accessibility ? "在 Safari 自动同步书签改动" : "读取浏览器的书签与历史" }
    var anchor: String { self == .accessibility ? "Privacy_Accessibility" : "Privacy_AllFiles" }
    var granted: Bool {
        if self == .accessibility { return AXIsProcessTrusted() }
        return FileManager.default.isReadableFile(atPath: Paths().bookmarks.path)
    }
    func open() {
        let url = "x-apple.systempreferences:com.apple.preference.security?" + anchor
        NSWorkspace.shared.open(URL(string: url)!)
    }
}

// Use the bundle's real file URL so System Settings receives an application, even
// if the drag starts while Settings is in front. Never offer a move operation.
final class AppDragSource: NSImageView, NSDraggingSource {
    override var intrinsicContentSize: NSSize { NSSize(width: 68, height: 68) }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {
        guard let image else { return }
        let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
        -> NSDragOperation
    { .copy }
}

private struct DragSource: NSViewRepresentable {
    func makeNSView(context: Context) -> AppDragSource {
        let v = AppDragSource()
        v.image = NSApp.applicationIconImage
        v.imageScaling = .scaleProportionallyUpOrDown
        v.setAccessibilityLabel("将 SafariBridge 拖入系统设置的应用列表")
        return v
    }
    func updateNSView(_ nsView: AppDragSource, context: Context) {}
}

struct PermissionCard: View {
    let kind: PermissionKind
    let done: Bool
    let dismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @PermissionState private var start = Date()
    @PermissionState private var hovering = false
    private var blue: Color { Color(nsColor: .systemBlue) }
    private func demo(_ phase: Double) -> some View {
        let progress = min(1, max(0, (phase - 0.12) / 0.40))
        let offset = progress * progress * (3 - 2 * progress)
        let on = phase > 0.61 && phase < 0.95
        return ZStack {
            RoundedRectangle(cornerRadius: 19).fill(
                LinearGradient(
                    colors: [blue.opacity(0.12), Color.teal.opacity(0.09)], startPoint: .topLeading,
                    endPoint: .bottomTrailing))
            HStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 19)
                    .stroke(
                        blue.opacity(hovering ? 0.95 : 0.4), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])
                    )
                    .frame(width: 76, height: 76)
                    .overlay(
                        DragSource().frame(width: 68, height: 68).scaleEffect(hovering ? 1.06 : 1).onHover {
                            hovering = $0
                        }
                    )
                    .help("拖动这个应用图标")
                Spacer()
                Image(systemName: "arrow.right").font(.title3.weight(.semibold)).foregroundStyle(blue)
                Spacer()
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 4) {
                        ForEach(0..<3, id: \.self) { _ in
                            Circle().fill(.secondary.opacity(0.33)).frame(width: 5, height: 5)
                        }
                    }
                    HStack(spacing: 5) {
                        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 22, height: 22)
                        RoundedRectangle(cornerRadius: 2).fill(.secondary.opacity(0.3)).frame(
                            width: 34, height: 5)
                        Capsule().fill(on ? blue : Color.secondary.opacity(0.28))
                            .frame(width: 26, height: 16).overlay(alignment: on ? .trailing : .leading) {
                                Circle().fill(.white).frame(width: 12, height: 12).padding(2)
                            }
                    }.opacity(phase < 0.49 ? 0.22 : 1)
                }.padding(10).frame(width: 120, height: 76).background(
                    .background, in: RoundedRectangle(cornerRadius: 13)
                )
                .shadow(color: .black.opacity(0.08), radius: 5, y: 3).accessibilityHidden(true)
            }.padding(.horizontal, 19)
            if !reduce && !hovering {
                ZStack {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34)
                        .opacity(phase > 0.12 && phase < 0.53 ? 0.92 : 0)
                    Image(systemName: "cursorarrow").foregroundStyle(.primary).font(
                        .system(size: 18, weight: .bold)
                    ).shadow(color: .white.opacity(0.8), radius: 1).offset(x: 12, y: 13)
                }.offset(
                    x: -91 + offset * 123 + min(1, max(0, (phase - 0.52) / 0.1)) * 58,
                    y: 8 - 25 * sin(offset * Double.pi)
                ).opacity(phase > 0.88 ? 0 : 1)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }.frame(width: 296, height: 114)
    }
    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Label(kind.title, systemImage: kind == .accessibility ? "accessibility" : "internaldrive").font(
                    .headline)
                Spacer()
                Button(action: dismiss) {
                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).accessibilityLabel("关闭提示")
            }
            if done {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 46)).foregroundStyle(.green)
                    .frame(height: 114)
                Text("已开启").font(.headline)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduce || hovering)) { time in
                    demo(
                        reduce
                            ? 0.72
                            : max(0, time.date.timeIntervalSince(start)).truncatingRemainder(dividingBy: 3.6)
                                / 3.6)
                }
                Text("打开 SafariBridge 右侧的开关").font(.system(size: 14, weight: .semibold))
            }
            Text(done ? kind.purpose : "列表中没有？将左侧图标拖入系统列表").font(.system(size: 12)).foregroundStyle(.secondary)
            HStack {
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                    .buttonStyle(.link)
                Spacer()
                Button(done ? "完成" : "打开系统设置") { if done { dismiss() } else { kind.open() } }.buttonStyle(
                    .borderedProminent)
            }
        }.padding(19).frame(width: 334).background(Color(nsColor: .windowBackgroundColor))
    }
}

final class PermissionGuide: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var timer: Timer?
    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        panel = nil
    }
    func show(_ kind: PermissionKind) {
        panel?.close()
        let p = NSPanel(
            contentRect: .zero, styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered, defer: false)
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.title = "SafariBridge · " + kind.title
        p.isMovableByWindowBackground = true
        p.isReleasedWhenClosed = false
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.level = .floating
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        p.delegate = self
        func render(_ done: Bool) {
            let view = NSHostingView(
                rootView: PermissionCard(kind: kind, done: done) { [weak p] in p?.close() })
            p.contentView = view
            p.setContentSize(view.fittingSize)
        }
        render(false)
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: frame.minX + 18, y: frame.midY - p.frame.height / 2))
        }
        panel = p
        kind.open()
        p.orderFrontRegardless()
        timer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak p] timer in
            guard let p, p.isVisible else {
                timer.invalidate()
                return
            }
            if kind.granted {
                timer.invalidate()
                render(true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak p] in p?.close() }
            }
        }
    }
}
