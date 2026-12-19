/// One difference between two versions of a day.
public struct BlockChange: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case added, removed, moved, resized, movedAndResized, statusChanged
    }

    public var id: String
    public var kind: Kind
    public var before: Block?
    public var after: Block?

    public var title: String { after?.title ?? before?.title ?? id }

    public static func diff(from before: Day, to after: Day) -> [BlockChange] {
        var changes: [BlockChange] = []
        for old in before.blocks {
            guard let new = after.block(id: old.id) else {
                changes.append(BlockChange(id: old.id, kind: .removed, before: old, after: nil))
                continue
            }
            let moved = old.start != new.start
            let resized = old.duration != new.duration
            let kind: Kind?
            switch (moved, resized) {
            case (true, true): kind = .movedAndResized
            case (true, false): kind = .moved
            case (false, true): kind = .resized
            case (false, false): kind = old.status != new.status ? .statusChanged : nil
            }
            if let kind { changes.append(BlockChange(id: old.id, kind: kind, before: old, after: new)) }
        }
        for new in after.blocks where before.block(id: new.id) == nil {
            changes.append(BlockChange(id: new.id, kind: .added, before: nil, after: new))
        }
        return changes.sorted { a, b in
            let sa = a.after?.start ?? a.before?.start ?? 0
            let sb = b.after?.start ?? b.before?.start ?? 0
            return (sa, a.id) < (sb, b.id)
        }
    }
}
