import AppKit
import ApplicationServices

/// Only the signed desktop app creates this adapter. All AX operations address
/// Safari's own menu items and a fresh bookmarks window. No global keystrokes.
struct SafariWriter: BookmarkWriter {
    var allowed: Bool { AXIsProcessTrusted() }
    private typealias Element = AXUIElement
    private let failure = Problem("Safari 界面不可用，请重试或使用导入指引")

    private func get(_ element: Element, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
        return result
    }
    private func element(_ e: Element, _ key: String) -> Element? {
        guard let value = get(e, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! Element)
    }
    private func children(_ e: Element, _ key: String = "AXChildren") -> [Element] {
        get(e, key) as? [Element] ?? []
    }
    private func string(_ e: Element, _ key: String = "AXIdentifier") -> String { get(e, key) as? String ?? "" }
    private func number(_ e: Element, _ key: String) -> Int { (get(e, key) as? NSNumber)?.intValue ?? -1 }
    private func set(_ e: Element, _ key: String, _ value: CFTypeRef) throws {
        guard AXUIElementSetAttributeValue(e, key as CFString, value) == .success else { throw failure }
    }
    private func press(_ e: Element) throws {
        guard AXUIElementPerformAction(e, kAXPressAction as CFString) == .success else { throw failure }
    }
    private func wait<T>(_ duration: Double = 2, for body: () -> T?) throws -> T {
        let end = ProcessInfo.processInfo.systemUptime + duration
        repeat {
            if let value = body() { return value }
            Thread.sleep(forTimeInterval: 0.08)
        } while ProcessInfo.processInfo.systemUptime < end
        throw failure
    }
    private func menuItem(_ app: Element, _ id: String) throws -> (Element, Element, Element) {
        guard let bar = element(app, "AXMenuBar") else { throw failure }
        // Read only the expected File, Edit or Bookmarks menu. Always verify
        // the actual command identifier before invoking it.
        let buttons = children(bar)
        guard let index = ["NewWindow": 2, "Paste": 3, "Delete": 3, "EditBookmarks": 6][id],
            buttons.indices.contains(index), let menu = children(buttons[index]).first
        else { throw failure }
        for item in children(menu) {
            let identifier = string(item)
            if identifier == id || identifier.hasPrefix(id + "?") { return (buttons[index], menu, item) }
        }
        throw failure
    }
    private func outline(in e: Element, depth: Int = 0) -> Element? {
        if depth > 7 { return nil }
        let role = string(e, "AXRole")
        if role == "AXOutline" && string(e) == "Bookmarks" { return e }
        guard ["AXWindow", "AXSplitGroup", "AXTabGroup", "AXGroup", "AXScrollArea"].contains(role) else {
            return nil
        }
        for node in children(e) { if let found = outline(in: node, depth: depth + 1) { return found } }
        return nil
    }
    private func folderTitle(_ row: Element) -> String? {
        guard let cell = children(row).first else { return nil }
        let parts = children(cell)
        guard parts.contains(where: { string($0, "AXRole") == "AXDisclosureTriangle" }),
            let label = parts.first(where: { ["AXTextField", "AXStaticText"].contains(string($0, "AXRole")) })
        else { return nil }
        return string(label, "AXValue")
    }
    private func destination(_ root: BookmarkAppend.Root, _ folders: [String], in table: Element) throws
        -> Element?
    {
        var parent: Element?
        var level = 0
        var names = folders
        if root == .bar { names.insert("", at: 0) }
        for name in names {
            if let parent, number(parent, "AXDisclosing") != 1 {
                try set(parent, "AXDisclosing", kCFBooleanTrue)
                Thread.sleep(forTimeInterval: 0.15)
            }
            let rows = children(table, "AXRows")
            let start: Int
            if let parent {
                guard let index = rows.firstIndex(where: { CFEqual($0, parent) }) else { throw failure }
                start = index + 1
            } else {
                start = 0
            }
            var choices = [Element]()
            for row in rows.dropFirst(start) {
                let d = number(row, "AXDisclosureLevel")
                if d < level { break }
                if d == level, let title = folderTitle(row) {
                    if name.isEmpty
                        ? (["个人收藏", "個人收藏", "Favorites", "Favourites"].contains(title)
                            && number(row, "AXIndex") == 0) : title == name
                    {
                        choices.append(row)
                    }
                }
            }
            guard choices.count == 1 else { throw Problem("无法唯一定位书签文件夹，请使用原生导入") }
            parent = choices[0]
            level += 1
        }
        if let parent, number(parent, "AXDisclosing") != 1 {
            try set(parent, "AXDisclosing", kCFBooleanTrue)
            Thread.sleep(forTimeInterval: 0.12)
        }
        return parent
    }

    /// Safari exposes its favorites and tab-group folders ahead of ordinary
    /// top-level entries. Never infer a row from selection or title alone.
    private func locate(_ slot: BookmarkSlot, in table: Element) throws -> (Element, Element) {
        let parent = try destination(slot.root, slot.folders, in: table)
        let rows = children(table, "AXRows")
        let level = slot.folders.count + (slot.root == .bar ? 1 : 0)
        var start = 0
        if let parent {
            guard let index = rows.firstIndex(where: { CFEqual($0, parent) }) else { throw failure }
            start = index + 1
        }
        var direct = [Element]()
        for row in rows.dropFirst(start) {
            let depth = number(row, "AXDisclosureLevel")
            guard depth >= 0 else { throw failure }
            if depth < level { break }
            if depth == level { direct.append(row) }
        }
        if parent == nil {
            let extra = direct.count - slot.siblings
            guard (1...2).contains(extra),
                direct.prefix(extra).allSatisfy({ folderTitle($0) != nil })
            else { throw failure }
            direct.removeFirst(extra)
        }
        guard direct.count == slot.siblings, direct.indices.contains(slot.offset) else { throw failure }
        let row = direct[slot.offset]
        guard let label = matches(row, slot) else { throw Problem("Safari 书签位置或内容已变更") }
        return (row, label)
    }

    private func matches(_ row: Element, _ slot: BookmarkSlot) -> Element? {
        let cells = children(row)
        guard let cell = cells.first, folderTitle(row) == nil,
            let label = children(cell).first(where: { string($0, "AXRole") == "AXTextField" }),
            string(label, "AXValue") == slot.item.title,
            cells.dropFirst().flatMap({ children($0) }).map({ string($0, "AXValue") }).joined() == slot.item.url
        else { return nil }
        return label
    }

    private func selectionOK(_ table: Element, _ row: Element?) -> Bool {
        guard number(table, "AXFocused") == 1, let selected = get(table, "AXSelectedRows") as? [Element] else {
            return false
        }
        if let row { return selected.count == 1 && CFEqual(selected[0], row) && number(row, "AXSelected") == 1 }
        return selected.isEmpty
    }

    private func safari() throws -> NSRunningApplication {
        func current() -> NSRunningApplication? {
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").first
        }
        if let current = current() { return current }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") else {
            throw failure
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: config)
        return try wait(8) { current() }
    }

    func perform(_ step: BookmarkStep, beforeWrite: () throws -> Void) throws {
        guard !Thread.isMainThread, allowed else { throw failure }
        let previous = NSWorkspace.shared.frontmostApplication
        let browser = try safari()
        let app = AXUIElementCreateApplication(browser.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 1.5)
        _ = try wait(6) { element(app, "AXMenuBar") }
        guard children(app, "AXWindows").allSatisfy({ children($0, "AXSheets").isEmpty }) else { throw failure }
        defer {
            if browser.isActive, let previous, previous.processIdentifier != browser.processIdentifier {
                DispatchQueue.main.async { if browser.isActive { previous.activate(options: []) } }
            }
        }
        if !browser.isActive {
            DispatchQueue.main.sync { _ = browser.activate(options: []) }
            _ = try wait { browser.isActive ? true : nil }
        }
        let existing = children(app, "AXWindows")
        let create = try menuItem(app, "NewWindow").2
        guard number(create, "AXEnabled") == 1, browser.isActive else { throw failure }
        try press(create)
        let window: Element = try wait(4) {
            guard let candidate = element(app, "AXMainWindow"),
                string(candidate, "AXSubrole") == "AXStandardWindow",
                !existing.contains(where: { CFEqual($0, candidate) }),
                children(app, "AXWindows").count == existing.count + 1
            else { return nil }
            return candidate
        }
        func current() -> Bool {
            guard browser.isActive, let main = element(app, "AXMainWindow"), CFEqual(main, window),
                children(window, "AXSheets").isEmpty
            else { return false }
            return true
        }
        Thread.sleep(forTimeInterval: 0.22)
        let edit = try menuItem(app, "EditBookmarks").2
        guard current(), number(edit, "AXEnabled") == 1 else { throw failure }
        try press(edit)
        let table = try wait(4) { outline(in: window) }
        defer {
            if let visible = outline(in: window), CFEqual(visible, table), current(),
                children(app, "AXWindows").count == existing.count + 1,
                let close = element(window, "AXCloseButton")
            {
                try? press(close)
            }
        }
        guard current() else { throw failure }
        func select(_ row: Element?) throws {
            try set(table, "AXSelectedRows", (row.map { [$0] } ?? []) as CFArray)
            _ = try wait { selectionOK(table, row) ? true : nil }
        }
        func valid(_ row: Element, _ slot: BookmarkSlot) -> Bool {
            current() && selectionOK(table, row) && matches(row, slot) != nil
        }
        switch step {
        case .rename(let source, let name):
            let (row, label) = try locate(source, in: table)
            try select(row)
            guard valid(row, source) else { throw failure }
            try set(label, "AXFocused", kCFBooleanTrue)
            _ = try wait { number(label, "AXFocused") == 1 ? true : nil }
            func editing() -> Bool {
                current() && number(label, "AXFocused") == 1 && number(row, "AXSelected") == 1
                    && matches(row, source).map { CFEqual($0, label) } == true
            }
            guard editing() else { throw failure }
            try beforeWrite()
            guard editing() else { throw failure }
            try set(label, "AXValue", name as CFString)
            guard current(), number(label, "AXFocused") == 1, string(label, "AXValue") == name,
                AXUIElementPerformAction(label, kAXConfirmAction as CFString) == .success
            else { throw failure }
            Thread.sleep(forTimeInterval: 0.45)
            return
        case .delete(let source):
            let (row, _) = try locate(source, in: table)
            try select(row)
            let (button, menu, delete) = try menuItem(app, "Delete")
            guard valid(row, source) else { throw failure }
            defer { _ = AXUIElementPerformAction(menu, kAXCancelAction as CFString) }
            try press(button)
            Thread.sleep(forTimeInterval: 0.16)
            _ = try wait(1) { number(delete, "AXEnabled") == 1 ? true : nil }
            guard valid(row, source) else { throw failure }
            try beforeWrite()
            guard valid(row, source), number(delete, "AXEnabled") == 1 else { throw failure }
            try press(delete)
            Thread.sleep(forTimeInterval: 0.55)
            return
        case .paste(let change, let anchor):
            let row: Element?
            if let anchor {
                row = try locate(anchor, in: table).0
            } else {
                row = try destination(change.root, change.folders, in: table)
            }
            try select(row)
            func validPaste() -> Bool {
                guard current(), selectionOK(table, row) else { return false }
                if let anchor, let row { return matches(row, anchor) != nil }
                return true
            }
            let (button, menu, paste) = try menuItem(app, "Paste")
            guard current() else { throw failure }
            let lease = try DispatchQueue.main.sync { try PasteboardLease(change.additions) }
            defer { DispatchQueue.main.sync { lease.restore() } }
            defer { _ = AXUIElementPerformAction(menu, kAXCancelAction as CFString) }
            try press(button)
            Thread.sleep(forTimeInterval: 0.16)
            _ = try wait(1) { number(paste, "AXEnabled") == 1 ? true : nil }
            guard validPaste() else { throw failure }
            try beforeWrite()
            guard validPaste(), DispatchQueue.main.sync(execute: { lease.valid }) else {
                throw failure
            }
            try press(paste)
            Thread.sleep(forTimeInterval: 0.55)
        }
    }
}

// Safari's editor accepts the legacy URL/title pair list. Keep it local to this
// Mac and restore the original contents only while we still own the clipboard.
private final class PasteboardLease {
    private let pb = NSPasteboard.general
    private let type = NSPasteboard.PasteboardType("WebURLsWithTitlesPboardType")
    private let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private var original = [NSPasteboardItem]()
    private var change = 0
    var valid: Bool { pb.changeCount == change }
    init(_ links: [Link]) throws {
        let issue = Problem("剪贴板正忙，请重试或使用原生导入")
        let stamp = pb.changeCount
        var total = 0
        let items = pb.pasteboardItems ?? []
        guard items.count <= 32, !items.isEmpty || (pb.types ?? []).isEmpty else { throw issue }
        for item in items {
            let saved = NSPasteboardItem()
            for key in item.types {
                guard !key.rawValue.contains("ConcealedType"), !key.rawValue.contains("TransientType"),
                    let bytes = item.data(forType: key), bytes.count <= 16_777_216 - total,
                    saved.setData(bytes, forType: key)
                else { throw issue }
                total += bytes.count
            }
            original.append(saved)
        }
        let data = [links.compactMap(\.url), links.map(\.title)]
        guard stamp == pb.changeCount else { throw issue }
        pb.prepareForNewContents(with: .currentHostOnly)
        pb.addTypes([type, transient], owner: nil)
        let success = pb.setData(Data(), forType: transient) && pb.setPropertyList(data, forType: type)
        change = pb.changeCount
        guard success, pb.propertyList(forType: type) as? [[String]] == data else {
            restore()
            throw issue
        }
    }
    func restore() {
        guard valid else { return }
        pb.prepareForNewContents(with: .currentHostOnly)
        if !original.isEmpty { pb.writeObjects(original) }
    }
}
