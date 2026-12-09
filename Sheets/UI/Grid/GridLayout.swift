import UIKit

enum GridMetrics {
    static let baseColWidth: CGFloat = 116
    static let minColWidth: CGFloat = 56
    static let maxColWidth: CGFloat = 360
    static let baseRowHeight: CGFloat = 44
    static let baseRail: CGFloat = 40
    static let baseHeader: CGFloat = 30
    static let tabHeight: CGFloat = 18
    static let minZoom: CGFloat = 0.55
    static let maxZoom: CGFloat = 2.0
}

/// Lays cells out as rows (sections) by columns (items), with the column letters, row numbers and corner pinned to the visible edges.
final class GridLayout: UICollectionViewLayout {
    static let columnHeaderKind = "column-header"
    static let rowHeaderKind = "row-header"
    static let cornerKind = "corner"

    var rows = 0
    var cols = 0 {
        didSet {
            if oldValue != cols { rebuildColumnOrigins() }
        }
    }
    var columnWidths: [Int: CGFloat] = [:] {
        didSet { rebuildColumnOrigins() }
    }
    var zoomScale: CGFloat = 1.0 {
        didSet { rebuildColumnOrigins() }
    }

    private var colOrigins: [CGFloat] = [GridMetrics.baseRail]
    private var wasOverscrolling = false

    var railWidth: CGFloat { GridMetrics.baseRail * zoomScale }
    var headerHeight: CGFloat { GridMetrics.baseHeader * zoomScale }
    var rowHeight: CGFloat { GridMetrics.baseRowHeight * zoomScale }

    private var overTop: CGFloat { max(0, -offset.y) }
    private var overLeft: CGFloat { max(0, -offset.x) }
    private var maxOffsetX: CGFloat {
        guard let cv = collectionView else { return 0 }
        return max(0, collectionViewContentSize.width - cv.bounds.width)
    }
    private var maxOffsetY: CGFloat {
        guard let cv = collectionView else { return 0 }
        return max(0, collectionViewContentSize.height + cv.contentInset.bottom - cv.bounds.height)
    }
    private var overRight: CGFloat { max(0, offset.x - maxOffsetX) }
    private var overBottom: CGFloat { max(0, offset.y - maxOffsetY) }

    func isOverscrolling(for bounds: CGRect) -> Bool {
        bounds.origin.x < 0 || bounds.origin.y < 0 || bounds.origin.x > maxOffsetX || bounds.origin.y > maxOffsetY
    }

    private func visualColSpan(_ col: Int) -> (minX: CGFloat, width: CGFloat) {
        var minX = columnMinX(col)
        var width = columnWidth(col)
        if col == 0, overLeft > 0 {
            minX -= overLeft
            width += overLeft
        }
        if col == cols - 1, overRight > 0 {
            width += overRight
        }
        return (minX, width)
    }

    private func visualRowSpan(_ row: Int) -> (minY: CGFloat, height: CGFloat) {
        var minY = headerHeight + CGFloat(row) * rowHeight
        var height = rowHeight
        if row == 0, overTop > 0 {
            minY -= overTop
            height += overTop
        }
        if row == rows - 1, overBottom > 0 {
            height += overBottom
        }
        return (minY, height)
    }

    func baseColumnWidth(for col: Int) -> CGFloat {
        columnWidths[col] ?? GridMetrics.baseColWidth
    }

    func columnMinX(_ col: Int) -> CGFloat {
        guard col >= 0, col < colOrigins.count else { return railWidth }
        return colOrigins[col]
    }

    func columnMaxX(_ col: Int) -> CGFloat {
        guard col >= 0, col + 1 < colOrigins.count else { return railWidth }
        return colOrigins[col + 1]
    }

    func columnWidth(_ col: Int) -> CGFloat {
        columnMaxX(col) - columnMinX(col)
    }

    /// Unstretched cell frame in content coordinates (used for programmatic scroll/reveal).
    func baseCellFrame(_ key: CellKey) -> CGRect {
        CGRect(
            x: columnMinX(key.col),
            y: headerHeight + CGFloat(key.row) * rowHeight,
            width: columnWidth(key.col),
            height: rowHeight
        )
    }

    /// Visual cell frame including elastic edge stretching during rubber-band overscroll.
    func cellFrame(_ key: CellKey) -> CGRect {
        let colSpan = visualColSpan(key.col)
        let rowSpan = visualRowSpan(key.row)
        return CGRect(x: colSpan.minX, y: rowSpan.minY, width: colSpan.width, height: rowSpan.height)
    }

    /// Maps a content-space point to the nearest cell key (clamped to valid grid bounds).
    func cellKey(atContentPoint point: CGPoint) -> CellKey? {
        guard rows > 0, cols > 0 else { return nil }
        let row = min(max(0, Int(floor((point.y - headerHeight) / rowHeight))), rows - 1)
        // Binary search colOrigins for largest col with colOrigins[col] <= point.x
        var lo = 0
        var hi = cols - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if colOrigins[mid] <= point.x {
                lo = mid
            } else {
                hi = mid - 1
            }
        }
        return CellKey(row: row, col: lo)
    }

    /// Covers the cell plus the divider above and to its left; on the first row or column that divider belongs to the axis, so the outline stops at the cell edge.
    func outlineFrame(_ key: CellKey) -> CGRect {
        let frame = cellFrame(key)
        let leading: CGFloat = key.col == 0 ? 0 : 1
        let top: CGFloat = key.row == 0 ? 0 : 1
        return CGRect(x: frame.minX - leading, y: frame.minY - top, width: frame.width + leading, height: frame.height + top)
    }

    /// The outline around a block of cells.
    func outlineFrame(rows: ClosedRange<Int>, cols: ClosedRange<Int>) -> CGRect {
        outlineFrame(CellKey(row: rows.lowerBound, col: cols.lowerBound))
            .union(outlineFrame(CellKey(row: rows.upperBound, col: cols.upperBound)))
    }

    /// The visual frame of a block of cells.
    func cellFrame(rows: ClosedRange<Int>, cols: ClosedRange<Int>) -> CGRect {
        cellFrame(CellKey(row: rows.lowerBound, col: cols.lowerBound))
            .union(cellFrame(CellKey(row: rows.upperBound, col: cols.upperBound)))
    }

    /// Returns the column whose trailing divider in the top axis is closest to `viewportPoint`, if within `tolerance`.
    func dividerHitColumn(atViewportPoint point: CGPoint, contentOffset: CGPoint, tolerance: CGFloat = 20) -> Int? {
        guard cols > 0, point.y >= 0, point.y <= headerHeight + 8, point.x >= railWidth - 4 else { return nil }
        let contentX = point.x + contentOffset.x
        var bestCol: Int?
        var bestDistance = tolerance
        let range = visibleColRange(minX: contentX - tolerance, maxX: contentX + tolerance)
        let start = max(0, range.lowerBound - 1)
        let end = min(cols, range.upperBound + 1)
        for col in start..<end {
            let dividerX = colOrigins[col + 1]
            let distance = abs(contentX - dividerX)
            if distance <= bestDistance, dividerX - contentOffset.x >= railWidth - 2 {
                bestDistance = distance
                bestCol = col
            }
        }
        return bestCol
    }

    private func rebuildColumnOrigins() {
        var origins: [CGFloat] = []
        origins.reserveCapacity(cols + 1)
        var x = railWidth
        origins.append(x)
        for col in 0..<cols {
            x += baseColumnWidth(for: col) * zoomScale
            origins.append(x)
        }
        colOrigins = origins
    }

    override var collectionViewContentSize: CGSize {
        CGSize(
            width: colOrigins.last ?? railWidth,
            height: headerHeight + CGFloat(rows) * rowHeight
        )
    }

    private func visibleColRange(minX: CGFloat, maxX: CGFloat) -> Range<Int> {
        guard cols > 0 else { return 0..<0 }
        // First column whose trailing edge > minX
        var lo = 0
        var hi = cols
        while lo < hi {
            let mid = (lo + hi) / 2
            if colOrigins[mid + 1] <= minX {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let firstCol = max(0, min(cols, lo))

        // First column whose leading edge >= maxX
        lo = firstCol
        hi = cols
        while lo < hi {
            let mid = (lo + hi) / 2
            if colOrigins[mid] < maxX {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let lastCol = max(firstCol, min(cols, lo))
        return firstCol..<lastCol
    }

    private func visibleRange(in rect: CGRect) -> (rows: Range<Int>, cols: Range<Int>) {
        let colRange = visibleColRange(minX: rect.minX, maxX: rect.maxX)
        let firstRow = max(0, Int(floor((rect.minY - headerHeight) / rowHeight)))
        let lastRow = min(rows, Int(ceil((rect.maxY - headerHeight) / rowHeight)))
        return (firstRow..<max(firstRow, lastRow), colRange)
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        let range = visibleRange(in: rect)
        var result: [UICollectionViewLayoutAttributes] = []
        result.reserveCapacity(range.rows.count * range.cols.count + range.rows.count + range.cols.count + 1)
        for row in range.rows {
            for col in range.cols {
                result.append(cellAttributes(IndexPath(item: col, section: row)))
            }
        }
        guard rows > 0, cols > 0 else { return result }
        for col in range.cols {
            result.append(columnHeaderAttributes(IndexPath(item: col, section: 0)))
        }
        for row in range.rows {
            result.append(rowHeaderAttributes(IndexPath(item: 0, section: row)))
        }
        result.append(cornerAttributes())
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        cellAttributes(indexPath)
    }

    override func layoutAttributesForSupplementaryView(ofKind elementKind: String, at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        switch elementKind {
        case Self.columnHeaderKind: columnHeaderAttributes(indexPath)
        case Self.rowHeaderKind: rowHeaderAttributes(indexPath)
        case Self.cornerKind: cornerAttributes()
        default: nil
        }
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { true }

    override func invalidationContext(forBoundsChange newBounds: CGRect) -> UICollectionViewLayoutInvalidationContext {
        let context = super.invalidationContext(forBoundsChange: newBounds)
        guard rows > 0, cols > 0 else { return context }
        let range = visibleRange(in: newBounds)
        context.invalidateSupplementaryElements(ofKind: Self.columnHeaderKind, at: range.cols.map { IndexPath(item: $0, section: 0) })
        context.invalidateSupplementaryElements(ofKind: Self.rowHeaderKind, at: range.rows.map { IndexPath(item: 0, section: $0) })
        context.invalidateSupplementaryElements(ofKind: Self.cornerKind, at: [IndexPath(item: 0, section: 0)])

        let overscrolling = isOverscrolling(for: newBounds)
        if overscrolling || wasOverscrolling {
            var edgeItems: [IndexPath] = []
            for row in range.rows {
                for col in range.cols where row == 0 || col == 0 || row == rows - 1 || col == cols - 1 {
                    edgeItems.append(IndexPath(item: col, section: row))
                }
            }
            if !edgeItems.isEmpty {
                context.invalidateItems(at: edgeItems)
            }
        }
        wasOverscrolling = overscrolling
        return context
    }

    private var offset: CGPoint { collectionView?.contentOffset ?? .zero }

    private func cellAttributes(_ indexPath: IndexPath) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: indexPath)
        attributes.frame = cellFrame(CellKey(row: indexPath.section, col: indexPath.item))
        return attributes
    }

    private func columnHeaderAttributes(_ indexPath: IndexPath) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(forSupplementaryViewOfKind: Self.columnHeaderKind, with: indexPath)
        let span = visualColSpan(indexPath.item)
        attributes.frame = CGRect(
            x: span.minX,
            y: offset.y,
            width: span.width,
            height: headerHeight
        )
        attributes.zIndex = 20
        return attributes
    }

    private func rowHeaderAttributes(_ indexPath: IndexPath) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(forSupplementaryViewOfKind: Self.rowHeaderKind, with: indexPath)
        let span = visualRowSpan(indexPath.section)
        attributes.frame = CGRect(
            x: offset.x,
            y: span.minY,
            width: railWidth,
            height: span.height
        )
        attributes.zIndex = 20
        return attributes
    }

    private func cornerAttributes() -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(forSupplementaryViewOfKind: Self.cornerKind, with: IndexPath(item: 0, section: 0))
        attributes.frame = CGRect(x: offset.x, y: offset.y, width: railWidth, height: headerHeight)
        attributes.zIndex = 21
        return attributes
    }
}
