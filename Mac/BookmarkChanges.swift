import Foundation

enum BookmarkKind: String, Codable { case add, rename, move, delete }

/// Folder titles are used for AX traversal. Indices belong to one specific tree.
struct BookmarkSlot {
    let root: BookmarkAppend.Root
    let path: [Int]
    let folders: [String]
    let offset: Int
    let siblings: Int
    let item: Link
    let unambiguous: Bool

    static func leaves(in tree: Tree) -> [BookmarkSlot] {
        var result = [BookmarkSlot]()
        func visit(
            _ links: [Link], _ root: BookmarkAppend.Root, _ path: [Int], _ names: [String], _ valid: Bool
        ) {
            let groups = Dictionary(grouping: links.filter { $0.url == nil }, by: { $0.title })
            for (i, link) in links.enumerated() {
                if link.url != nil {
                    result.append(
                        Self(
                            root: root, path: path, folders: names, offset: i,
                            siblings: links.count, item: link, unambiguous: valid))
                } else {
                    visit(
                        link.children, root, path + [i], names + [link.title],
                        valid && !link.title.isEmpty && groups[link.title]?.count == 1)
                }
            }
        }
        visit(tree.bar, .bar, [], [], true)
        visit(tree.other, .other, [], [], true)
        return result
    }

    func sameFolder(_ other: Self) -> Bool { root == other.root && folders == other.folders }
    func record(_ doc: SafariDocument) throws -> Plist? {
        var level = root == .bar ? doc.bar : doc.other
        for i in path {
            guard level.indices.contains(i) else { return nil }
            level = try childrenOf(level[i])
        }
        guard level.indices.contains(offset), try Link.safari(level[offset]) == item else { return nil }
        return level[offset]
    }

    func replacing(in tree: Tree, by value: Link?) -> Tree? {
        var copy = tree
        func update(_ links: inout [Link], _ route: ArraySlice<Int>) -> Bool {
            if let i = route.first {
                guard links.indices.contains(i), links[i].url == nil else { return false }
                return update(&links[i].children, route.dropFirst())
            }
            guard links.indices.contains(offset), links[offset] == item else { return false }
            if let value { links[offset] = value } else { links.remove(at: offset) }
            return true
        }
        let ok = root == .bar ? update(&copy.bar, path[...]) : update(&copy.other, path[...])
        return ok ? copy : nil
    }
}

enum BookmarkStep {
    case paste(BookmarkAppend, after: BookmarkSlot?)
    case rename(BookmarkSlot, String)
    case delete(BookmarkSlot)
}

struct BookmarkChange {
    let kind: BookmarkKind
    let first: BookmarkStep
    let destination: BookmarkAppend
    var intermediate: Tree?
    var cleanup: BookmarkSlot?
    var source: BookmarkSlot?

    static func plan(from before: Tree, to after: Tree, allowEdits: Bool) -> Self? {
        if let insert = BookmarkAppend.plan(from: before, to: after) {
            return Self(kind: .add, first: .paste(insert, after: nil), destination: insert)
        }
        guard allowEdits, before != after, before.mobile == after.mobile, after.count > 0,
            before.count == after.count || before.count == after.count + 1
        else { return nil }
        let old = BookmarkSlot.leaves(in: before)
        let new = BookmarkSlot.leaves(in: after)
        let lhs = Dictionary(grouping: old, by: { $0.item.url })
        let rhs = Dictionary(grouping: new, by: { $0.item.url })
        func address(_ slot: BookmarkSlot) -> BookmarkAppend {
            BookmarkAppend(
                root: slot.root, folders: slot.folders, path: slot.path, offset: slot.offset,
                additions: [slot.item])
        }
        // A single move changes either the parent, or the first/last differing
        // sibling. Compare a bounded number of whole trees, even on a large reorder.
        var moved = [(BookmarkSlot, BookmarkSlot)]()
        var shifted = [(BookmarkSlot, BookmarkSlot)]()
        for from in old {
            let key = from.item.url
            guard from.unambiguous, lhs[key]?.count == 1, BookmarkAppend.ordinary(from.item) else { continue }
            guard let matches = rhs[key] else {
                guard from.replacing(in: before, by: nil) == after else { return nil }
                return Self(kind: .delete, first: .delete(from), destination: address(from), source: from)
            }
            guard matches.count == 1, let to = matches.first, to.unambiguous else { continue }
            if from.item.title != to.item.title {
                guard BookmarkAppend.ordinary(to.item), from.replacing(in: before, by: to.item) == after else {
                    return nil
                }
                return Self(
                    kind: .rename, first: .rename(from, to.item.title), destination: address(to), source: from)
            }
            if !from.sameFolder(to) {
                moved.append((from, to))
            } else if from.offset != to.offset {
                shifted.append((from, to))
            }
        }
        if moved.isEmpty, let first = shifted.first {
            moved.append(first)
            if shifted.count > 1, let last = shifted.last { moved.append(last) }
        }
        guard moved.count <= 2 else { return nil }
        var result: Self?
        for (from, to) in moved {
            guard let without = from.replacing(in: before, by: nil),
                without == to.replacing(in: after, by: nil)
            else { continue }
            // When pasting after a bookmark Safari inserts directly after it.
            // Without a selected child Safari appends to the folder.
            let index = to.offset + (from.sameFolder(to) && from.offset < to.offset ? 1 : 0)
            let anchor = old.first { $0.sameFolder(to) && $0.offset + 1 == index }
            guard to.offset == to.siblings - 1 || anchor != nil else { continue }
            var staged = before
            func insert(_ links: inout [Link], _ names: ArraySlice<String>) -> Bool {
                if let name = names.first {
                    guard let i = links.firstIndex(where: { $0.url == nil && $0.title == name }) else {
                        return false
                    }
                    return insert(&links[i].children, names.dropFirst())
                }
                guard index <= links.count else { return false }
                links.insert(from.item, at: index)
                return true
            }
            let ok =
                to.root == .bar ? insert(&staged.bar, to.folders[...]) : insert(&staged.other, to.folders[...])
            guard ok,
                let original = BookmarkSlot.leaves(in: staged).first(where: {
                    $0.item == from.item && $0.sameFolder(from) && !($0.sameFolder(to) && $0.offset == index)
                }), original.replacing(in: staged, by: nil) == after
            else { continue }
            // Two equally plausible sources (e.g. adjacent URLs) are ambiguous.
            if result != nil { return nil }
            let dest = address(to)
            result = Self(
                kind: .move, first: .paste(dest, after: to.offset == to.siblings - 1 ? nil : anchor),
                destination: dest, intermediate: staged, cleanup: original, source: from)
        }
        return result
    }
}
