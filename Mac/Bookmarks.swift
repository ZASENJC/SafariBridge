// Swift port of the BAR / OTHER mapping in Safari Sync (Bryce Cole, MIT).
// Use structural equality, never URL normalization. Duplicate bookmarks are valid.
import Foundation

typealias Plist = [String: Any]

struct Link: Codable, Equatable {
    var title: String
    var url: String?
    var children = [Link]()
    var count: Int { url == nil ? children.reduce(0) { $0 + $1.count } : 1 }
    var entries: Int { children.reduce(1) { $0 + $1.entries } }
    static func chrome(_ item: Plist, depth: Int = 0) throws -> Link {
        guard depth < 100, let title = item["name"] as? String else { throw Problem("Chrome 书签名称或层级异常") }
        if item["type"] as? String == "folder", let items = item["children"] as? [Plist] {
            return Link(title: title, children: try items.map { try chrome($0, depth: depth + 1) })
        }
        guard item["type"] as? String == "url", let url = item["url"] as? String, !url.isEmpty else {
            throw Problem("Chrome 书签类型无法识别")
        }
        return Link(title: title, url: url)
    }
    static func safari(_ item: Plist, depth: Int = 0) throws -> Link {
        guard depth < 100 else { throw Problem("Safari 书签层级太深") }
        if item["WebBookmarkType"] as? String == "WebBookmarkTypeList", let title = item["Title"] as? String {
            return Link(title: title, children: try childrenOf(item).map { try safari($0, depth: depth + 1) })
        }
        guard item["WebBookmarkType"] as? String == "WebBookmarkTypeLeaf",
            let url = item["URLString"] as? String, !url.isEmpty
        else { throw Problem("Safari 包含无法识别的书签节点") }
        return Link(title: (item["URIDictionary"] as? Plist)?["title"] as? String ?? url, url: url)
    }
    func tokenSet(into set: inout Set<String>) {
        if let value = url { set.insert(sha(Data(value.utf8))) }
        for c in children { c.tokenSet(into: &set) }
    }
}
struct Tree: Codable, Equatable {
    var bar = [Link]()
    var other = [Link]()
    var mobile = [Link]()
    var all: [Link] { bar + other + mobile }
    var count: Int { all.reduce(0) { $0 + $1.count } }
    var entries: Int { all.reduce(0) { $0 + $1.entries } }
    var tokens: Set<String> {
        var result = Set<String>()
        for node in all { node.tokenSet(into: &result) }
        return result
    }
    static func chrome(_ data: Data) throws -> Tree {
        guard let doc = try JSONSerialization.jsonObject(with: data) as? Plist,
            let roots = doc["roots"] as? [String: Plist],
            roots["bookmark_bar"] != nil, roots["other"] != nil
        else { throw Problem("Chrome 书签根目录不完整") }
        func section(_ key: String) throws -> [Link] {
            guard let root = roots[key] else { return [] }
            guard root["type"] as? String == "folder" else { throw Problem("Chrome 根目录无效") }
            return try Link.chrome(root).children
        }
        for k in roots.keys where !["bookmark_bar", "other", "synced"].contains(k) {
            if try !section(k).isEmpty { throw Problem("检测到未知的 Chrome 书签根目录") }
        }
        return Tree(
            bar: try section("bookmark_bar"), other: try section("other"), mobile: try section("synced"))
    }
}
struct ChromeSource {
    let profile: URL
    let file: URL
    let tree: Tree
    var history: URL { profile.appendingPathComponent("History") }
    init(_ paths: Paths, name: String, allowEmpty: Bool = false) throws {
        profile = try paths.profile(name)
        var found = [(URL, Tree)]()
        var empty = [URL]()
        for fileName in ["Bookmarks", "AccountBookmarks"] {
            let f = profile.appendingPathComponent(fileName)
            if exists(f) {
                try regular(f)
                let tree = try Tree.chrome(Data(contentsOf: f))
                if tree.entries > 0 { found.append((f, tree)) } else { empty.append(f) }
            }
        }
        if found.isEmpty && allowEmpty {
            guard empty.count < 2 else { throw Problem("Chrome 有两个空书签库，请先在所需资料中添加一个书签") }
            file = empty.first ?? profile.appendingPathComponent("Bookmarks")
            tree = Tree()
            return
        }
        guard let src = found.first, src.1.count > 0 || allowEmpty else {
            throw Problem("Chrome 没有可导入的书签，已保护 Safari")
        }
        guard found.count == 1 else { throw Problem("Chrome 本地与账户均有独立书签，请先在 Chrome 中合并") }
        file = src.0
        tree = src.1
    }
}
func childrenOf(_ item: Plist) throws -> [Plist] {
    if item["Children"] == nil { return [] }
    guard let children = item["Children"] as? [Plist] else { throw Problem("Safari 书签子目录格式异常") }
    return children
}
struct SafariDocument {
    static let mobileTitle = "移动设备书签"
    static let mobileID = "58DEF582-E83F-48E7-B5CE-39F5BA35541D"
    static let system = ["BookmarksBar", "BookmarksMenu", "History", "com.apple.ReadingList", "Bonjour"]
    let root: Plist
    var bar = [Plist]()
    var other = [Plist]()
    var mobile = [Plist]()
    var special = [Plist]()
    var tree: Tree {
        get throws {
            func links(_ items: [Plist]) throws -> [Link] { try items.map { try Link.safari($0) } }
            return Tree(bar: try links(bar), other: try links(other), mobile: try links(mobile))
        }
    }
    init(_ data: Data) throws {
        guard let obj = try PropertyListSerialization.propertyList(from: data, format: nil) as? Plist,
            obj["Children"] != nil
        else { throw Problem("Safari 书签文件无效") }
        root = obj
        var hasBar = false
        var hasMobile = false
        for node in try childrenOf(obj) {
            let name = node["Title"] as? String ?? ""
            if node["WebBookmarkType"] as? String == "WebBookmarkTypeProxy" {
                special.append(node)
                continue
            }
            if node["WebBookmarkUUID"] as? String == Self.mobileID || name == Self.mobileTitle {
                guard !hasMobile, node["WebBookmarkType"] as? String == "WebBookmarkTypeList" else {
                    throw Problem("存在重复或无效的移动设备书签目录")
                }
                hasMobile = true
                mobile = try childrenOf(node)
            } else if name == "BookmarksBar" {
                guard !hasBar else { throw Problem("Safari 出现重复的个人收藏目录") }
                hasBar = true
                bar = try childrenOf(node)
                special.append(node)
            } else if name == "BookmarksMenu" {
                other += try childrenOf(node)
                special.append(node)
            } else if Self.system.contains(name) {
                special.append(node)
            } else {
                other.append(node)
            }
        }
        guard hasBar else { throw Problem("未找到 Safari 个人收藏目录") }
    }
}
