import SwiftUI

struct CanvasDiff: Equatable, Sendable {
    enum Kind: Equatable { case unchanged, added, removed, folded }
    struct Row: Equatable {
        let kind: Kind
        let text: String
    }
    let rows: [Row]

    init(from old: String, to new: String) {
        let before = old.isEmpty ? [] : old.components(separatedBy: "\n")
        let after = new.isEmpty ? [] : new.components(separatedBy: "\n")
        var i = 0, j = 0, same = 0
        while i < before.count, i < after.count, before[i] == after[i] { i += 1 }
        j = i
        while i + same < before.count, j + same < after.count,
              before[before.count - 1 - same] == after[after.count - 1 - same] { same += 1 }
        let a = before.count - same, b = after.count - same
        var output = [Row]()
        func unchanged(_ range: Range<Int>) {
            if range.count <= 5 {
                output += before[range].map { Row(kind: .unchanged, text: $0) }
            } else {
                output += before[range.prefix(2)].map { Row(kind: .unchanged, text: $0) }
                output.append(Row(kind: .folded, text: "\(range.count - 4) unchanged lines"))
                output += before[range.suffix(2)].map { Row(kind: .unchanged, text: $0) }
            }
        }
        unchanged(0..<i)
        // Bound the worst case of CollectionDifference for large rewrites.
        if (a - i) + (b - j) <= 700 {
            let start = i
            let delta = after[j..<b].difference(from: before[i..<a])
            let removed = Set(delta.removals.map { change in
                if case .remove(let offset, _, _) = change { return start + offset }
                return -1
            })
            let inserted = Set(delta.insertions.map { change in
                if case .insert(let offset, _, _) = change { return start + offset }
                return -1
            })
            while i < a || j < b {
                if i < a, removed.contains(i) {
                    output.append(Row(kind: .removed, text: before[i]))
                    i += 1
                } else if j < b, inserted.contains(j) {
                    output.append(Row(kind: .added, text: after[j]))
                    j += 1
                } else if i < a, j < b {
                    let first = i
                    repeat { i += 1; j += 1 } while i < a && j < b && !removed.contains(i) && !inserted.contains(j)
                    unchanged(first..<i)
                } else { break }
            }
        } else {
            output += before[i..<a].map { Row(kind: .removed, text: $0) }
            output += after[j..<b].map { Row(kind: .added, text: $0) }
        }
        unchanged(a..<before.count)
        self.rows = output
    }
}

struct CanvasChanges: View {
    let old: String
    let new: String
    let code: Bool
    @State private var diff: CanvasDiff?

    var body: some View {
        ScrollView {
            if let diff {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(diff.rows.indices, id: \.self) { index in
                        let row = diff.rows[index]
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(row.kind == .removed ? "−" : row.kind == .added ? "+" : " ")
                                .frame(width: 16).foregroundStyle(row.kind == .removed ? Color.red : Color.green)
                            Text(verbatim: row.text.isEmpty ? " " : row.text)
                                .font(.system(size: code ? 12 : 14, design: code ? .monospaced : .default))
                                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                                .foregroundStyle(row.kind == .folded ? Color.secondary : Color.primary)
                                .textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4).padding(.trailing, 8)
                        .background(row.kind == .removed ? Color.red.opacity(0.10) :
                                    row.kind == .added ? Color.green.opacity(0.12) : Color.clear)
                    }
                }
            } else { ProgressView().controlSize(.small) }
        }
        .task(id: [old, new]) {
            let result = await Self.compute(old, new)
            if !Task.isCancelled { diff = result }
        }
    }

    private nonisolated static func compute(_ old: String, _ new: String) async -> CanvasDiff {
        CanvasDiff(from: old, to: new)
    }
}
