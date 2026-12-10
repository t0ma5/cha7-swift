// A row of things that wraps into more rows when they do not fit.
//
// The web's welcome screen puts its three chips in a list that wraps (the
// `flex-wrap` of `.chips`), and each chip keeps its words on one line: it
// is the LIST that wraps, never the words of a chip. A plain `HStack`
// squeezes the last one instead, and a chip that says "End-to-end" on one
// line and "encrypted" on the next is not what the web draws.
//
// This is that list: the children are laid out in rows, and a child that
// does not fit in the row that is being filled goes to the next one.

import SwiftUI

/// The rows of the children, the web's `flex-wrap`.
struct FlowLayout: Layout {
    /// The gap between the children of the same row.
    var spacing: CGFloat = 8
    /// The gap between the rows.
    var lineSpacing: CGFloat = 8
    /// How the rows are aligned inside the space given to the layout.
    var alignment: HorizontalAlignment = .center

    /// One row: its children, how wide it is and how tall it is.
    struct Row {
        var children: [LayoutSubview] = []
        var sizes: [CGSize] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    /// The rows, computed once and kept for the drawing.
    struct Cache {
        var rows: [Row] = []
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? .infinity
        cache.rows = rows(for: subviews, width: width)
        let height = cache.rows.reduce(CGFloat(0)) { $0 + $1.height }
            + lineSpacing * CGFloat(max(0, cache.rows.count - 1))
        let widest = cache.rows.reduce(CGFloat(0)) { max($0, $1.width) }
        return CGSize(width: min(widest, width == .infinity ? widest : width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        if cache.rows.isEmpty { cache.rows = rows(for: subviews, width: bounds.width) }
        var y = bounds.minY
        for row in cache.rows {
            var x: CGFloat
            switch alignment {
            case .leading: x = bounds.minX
            case .trailing: x = bounds.maxX - row.width
            default: x = bounds.minX + (bounds.width - row.width) / 2
            }
            for (child, size) in zip(row.children, row.sizes) {
                child.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    /// The children, in the rows they fall in.
    func rows(for subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for child in subviews {
            let size = child.sizeThatFits(.unspecified)
            let needed = current.children.isEmpty ? size.width : current.width + spacing + size.width
            if !current.children.isEmpty, needed > width {
                rows.append(current)
                current = Row()
            }
            current.width = current.children.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.children.append(child)
            current.sizes.append(size)
        }
        if !current.children.isEmpty { rows.append(current) }
        return rows
    }
}
