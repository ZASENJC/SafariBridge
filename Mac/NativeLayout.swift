import Foundation

// Keep the saved Chrome tree canonical. Only the import file gets temporary
// names when Safari would collapse siblings with the same name.
struct NativeLayout {
    struct Addition {
        let item: Link
        let location: String
    }
    let addition: Addition?
    let content: Tree
    let marked: Int

    private static let sections = ["个人收藏", "书签顶层", SafariDocument.mobileTitle]
    private static func lists(_ tree: Tree) -> [[Link]] { [tree.bar, tree.other, tree.mobile] }
    private static func position(_ parent: String, _ i: Int) -> String { "\(parent) › 第 \(i + 1) 项" }

    // A normal single insertion needs one link, not another copy of every
    // folder. Refuse the shortcut if any pre-existing entry differs.
    private static func insertion(_ before: Tree, _ after: Tree) -> Addition? {
        guard after.entries == before.entries + 1 else { return nil }
        func find(_ old: [Link], _ next: [Link], _ path: String) -> Addition? {
            var i = 0
            while i < min(old.count, next.count), old[i] == next[i] { i += 1 }
            guard i < next.count else { return nil }
            let location = position(path, i)
            if next.count == old.count + 1, next[i].url != nil,
                old.dropFirst(i).elementsEqual(next.dropFirst(i + 1))
            {
                return Addition(item: next[i], location: location)
            }
            guard next.count == old.count, old[i].url == nil, next[i].url == nil,
                old[i].title == next[i].title,
                old.dropFirst(i + 1).elementsEqual(next.dropFirst(i + 1))
            else { return nil }
            return find(old[i].children, next[i].children, location)
        }
        let a = lists(before)
        let b = lists(after)
        let changes = a.indices.filter { a[$0] != b[$0] }
        guard changes.count == 1, let i = changes.first else { return nil }
        return find(a[i], b[i], sections[i])
    }

    init(_ target: Tree, previous: Tree? = nil, legacy: Bool = false) {
        if legacy {
            addition = nil
            content = target
            marked = 0
            return
        }
        if let previous, let added = Self.insertion(previous, target) {
            addition = added
            content = Tree(bar: [added.item])
            marked = 0
            return
        }
        var count = 0
        func label(_ list: [Link]) -> [Link] {
            var reserved = Set(list.map(\.title))
            var numbers = [String: Int]()
            return list.map { original in
                var item = original
                if var n = numbers[original.title] {
                    repeat {
                        n += 1
                        item.title = "\(original.title) 〔同名 \(n)〕"
                    } while !reserved.insert(item.title).inserted
                    numbers[original.title] = n
                    count += 1
                } else {
                    numbers[original.title] = 1
                }
                if item.url == nil { item.children = label(item.children) }
                return item
            }
        }
        addition = nil
        content = Tree(bar: label(target.bar), other: label(target.other), mobile: label(target.mobile))
        marked = count
    }

    // Only suggest removing suffixes if they explain *all* differences. The
    // original title may itself contain a similar suffix. Never strip by regex.
    func remainingTitles(_ current: Tree, target: Tree) -> [String]? {
        guard marked > 0 else { return nil }
        var locations = [String]()
        func check(_ live: [Link], _ wanted: [Link], _ tagged: [Link], _ path: String) -> Bool {
            guard live.count == wanted.count, live.count == tagged.count else { return false }
            for i in wanted.indices {
                guard live[i].url == wanted[i].url else { return false }
                let here = Self.position(path, i)
                if live[i].title != wanted[i].title {
                    guard live[i].title == tagged[i].title else { return false }
                    locations.append(here)
                }
                if live[i].url == nil,
                    !check(live[i].children, wanted[i].children, tagged[i].children, here)
                {
                    return false
                }
            }
            return true
        }
        let live = Self.lists(current)
        let wanted = Self.lists(target)
        let tagged = Self.lists(content)
        for i in live.indices {
            guard check(live[i], wanted[i], tagged[i], Self.sections[i]) else { return nil }
        }
        return locations
    }
}
