import Foundation

public enum Key: Equatable, Sendable {
    case up, down, left, right, pageUp, pageDown, space, toggleAll, toggleSafe, enter, quit, other
}

public enum SelectionOutcome: Equatable, Sendable {
    case keepGoing
    case confirmed(Set<Int>)
    case cancelled
}

/// A visible line of the picker: a group header or one item (index into the item list).
public enum Row: Equatable, Sendable {
    case group(ItemGroup)
    case item(Int)
}

/// Pure picker logic: grouped rows, collapsing, cursor, ticks, and which keys end the selection.
public struct SelectionState: Sendable {
    public let itemGroups: [ItemGroup]
    public let order: [ItemGroup]
    public let disabled: Set<Int>
    public let safe: Set<Int>
    public private(set) var collapsed: Set<ItemGroup>
    public private(set) var rows: [Row] = []
    public private(set) var cursor = 0
    public private(set) var selected: Set<Int> = []

    /// `itemGroups[i]` is the group of item `i`; items of a group keep their relative order.
    public init(itemGroups: [ItemGroup], disabled: Set<Int> = [], safe: Set<Int> = [],
                collapsed: Set<ItemGroup> = []) {
        self.itemGroups = itemGroups
        self.order = ItemGroup.allCases.filter { itemGroups.contains($0) }
        self.disabled = disabled
        self.safe = safe
        self.collapsed = collapsed
        rebuildRows()
        // Start on the first selectable item, else the first row.
        cursor = rows.firstIndex { row in
            if case .item(let index) = row { return !disabled.contains(index) }
            return false
        } ?? 0
    }

    public func members(of group: ItemGroup) -> [Int] {
        itemGroups.indices.filter { itemGroups[$0] == group }
    }

    public var currentRow: Row? { rows.indices.contains(cursor) ? rows[cursor] : nil }

    public mutating func handle(_ key: Key) -> SelectionOutcome {
        guard !rows.isEmpty else { return key == .quit ? .cancelled : .keepGoing }
        switch key {
        case .up: cursor = (cursor - 1 + rows.count) % rows.count
        case .down: cursor = (cursor + 1) % rows.count
        case .pageUp: cursor = max(0, cursor - 10)
        case .pageDown: cursor = min(rows.count - 1, cursor + 10)
        case .left:
            let group = groupOf(rows[cursor])
            collapsed.insert(group)
            rebuildRows()
            cursor = rows.firstIndex(of: .group(group)) ?? 0
        case .right:
            if case .group(let group) = rows[cursor] {
                collapsed.remove(group)
                rebuildRows()
            }
        case .space:
            switch rows[cursor] {
            case .item(let index):
                guard !disabled.contains(index) else { break }
                if selected.contains(index) { selected.remove(index) } else { selected.insert(index) }
            case .group(let group):
                toggle(Set(members(of: group)).subtracting(disabled))
            }
        case .toggleAll:
            let enabled = Set(itemGroups.indices).subtracting(disabled)
            selected = selected.isSuperset(of: enabled) ? [] : enabled
        case .toggleSafe:
            toggle(safe.subtracting(disabled))
        case .enter:
            return selected.isEmpty ? .keepGoing : .confirmed(selected)
        case .quit:
            return .cancelled
        case .other:
            break
        }
        return .keepGoing
    }

    /// Select all of `set`, or clear it if it is already fully selected.
    private mutating func toggle(_ set: Set<Int>) {
        if !set.isEmpty && selected.isSuperset(of: set) {
            selected.subtract(set)
        } else {
            selected.formUnion(set)
        }
    }

    private func groupOf(_ row: Row) -> ItemGroup {
        switch row {
        case .group(let group): return group
        case .item(let index): return itemGroups[index]
        }
    }

    private mutating func rebuildRows() {
        rows = order.flatMap { group -> [Row] in
            [.group(group)] + (collapsed.contains(group) ? [] : members(of: group).map(Row.item))
        }
    }
}
