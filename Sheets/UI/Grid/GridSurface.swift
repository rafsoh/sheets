import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

struct GridSnapshot {
    var cells: [CellKey: String] = [:]
    var styles: [CellKey: CellStyle] = [:]
    var columnWidths: [Int: CGFloat] = [:]
    var selection: GridSelection?
    var editingText: String?
    var peers: [Presence] = []
    var bottomInset: CGFloat = 0
    var rows = 0
    var cols = 0
    var canEdit = true
}

struct GridSurface: UIViewRepresentable {
    let sheet: Sheet
    let selection: GridSelection?
    let editingText: String?
    let peers: [Presence]
    let bottomInset: CGFloat
    let onTap: (CellKey) -> Void
    let onSelect: (GridSelection) -> Void
    let onResizeColumn: (Int, Double) -> Void
    let onFill: (FillRequest) -> Void

    func makeCoordinator() -> GridController { GridController() }

    func makeUIView(context: Context) -> UICollectionView {
        context.coordinator.collectionView
    }

    func updateUIView(_ collectionView: UICollectionView, context: Context) {
        let controller = context.coordinator
        controller.onTap = onTap
        controller.onSelect = onSelect
        controller.onResizeColumn = onResizeColumn
        controller.onFill = onFill
        let lastRow = selection?.rows?.upperBound ?? selection?.active.row ?? 0
        let lastCol = selection?.cols?.upperBound ?? selection?.active.col ?? 0
        controller.apply(GridSnapshot(
            cells: sheet.cells,
            styles: sheet.styles,
            columnWidths: sheet.columnWidths.mapValues { CGFloat($0) },
            selection: selection,
            editingText: editingText,
            peers: peers,
            bottomInset: bottomInset,
            rows: max(60, sheet.maxRow + 30, lastRow + 30),
            cols: max(12, sheet.maxCol + 4, lastCol + 4),
            canEdit: sheet.canEdit
        ))
    }
}

private final class GridCollectionView: UICollectionView {
    var onResize: (() -> Void)?
    private var lastSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastSize else { return }
        lastSize = bounds.size
        onResize?()
    }
}

/// Immediately recognizes a touch-down on a column divider in the top axis, failing immediately anywhere else so normal scrolling has zero delay.
private final class ColumnResizeGestureRecognizer: UIGestureRecognizer {
    var hitTestColumn: ((CGPoint) -> Int?)?
    private(set) var resizingColumn: Int?
    private(set) var startViewportX: CGFloat = 0
    private(set) var currentViewportX: CGFloat = 0
    private weak var trackedTouch: UITouch?

    private func viewportPoint(for touch: UITouch) -> CGPoint {
        guard let scrollView = view as? UIScrollView else { return touch.location(in: view) }
        let contentPoint = touch.location(in: scrollView)
        return CGPoint(x: contentPoint.x - scrollView.contentOffset.x, y: contentPoint.y - scrollView.contentOffset.y)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard (event.allTouches?.count ?? 0) == 1, let touch = touches.first else {
            state = .failed
            return
        }
        let point = viewportPoint(for: touch)
        guard let col = hitTestColumn?(point) else {
            state = .failed
            return
        }
        trackedTouch = touch
        resizingColumn = col
        startViewportX = point.x
        currentViewportX = point.x
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        currentViewportX = viewportPoint(for: touch).x
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        currentViewportX = viewportPoint(for: touch).x
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        state = .cancelled
    }

    override func reset() {
        super.reset()
        trackedTouch = nil
        resizingColumn = nil
    }
}

/// Immediately recognizes a touch-down on the selected cell's bottom-trailing fill handle dot, failing immediately anywhere else.
private final class FillHandleGestureRecognizer: UIGestureRecognizer {
    var hitTestHandle: ((CGPoint) -> Bool)?
    private(set) var currentContentPoint: CGPoint = .zero
    private weak var trackedTouch: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard (event.allTouches?.count ?? 0) == 1, let touch = touches.first, let view else {
            state = .failed
            return
        }
        let point = touch.location(in: view)
        guard hitTestHandle?(point) == true else {
            state = .failed
            return
        }
        trackedTouch = touch
        currentContentPoint = point
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let touch = trackedTouch, touches.contains(touch), let view else { return }
        currentContentPoint = touch.location(in: view)
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        guard let touch = trackedTouch, touches.contains(touch), let view else { return }
        currentContentPoint = touch.location(in: view)
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        state = .cancelled
    }

    override func reset() {
        super.reset()
        trackedTouch = nil
    }
}

final class GridController: NSObject, UICollectionViewDataSource, UICollectionViewDelegate, UIGestureRecognizerDelegate {
    let collectionView: UICollectionView
    var onTap: (CellKey) -> Void = { _ in }
    var onSelect: (GridSelection) -> Void = { _ in }
    var onResizeColumn: (Int, Double) -> Void = { _, _ in }
    var onFill: (FillRequest) -> Void = { _ in }

    private let layout = GridLayout()
    private var snapshot = GridSnapshot()
    private let selectionView = OutlineView()
    private let rangeTintView = RangeTintView()
    private let fillPreviewView = FillPreviewView()
    private let resizeOverlay = ColumnResizeOverlay()
    private var peerViews: [String: PeerMarkerView] = [:]

    private let resizeGesture = ColumnResizeGestureRecognizer()
    private let fillGesture = FillHandleGestureRecognizer()
    private lazy var pinchGesture = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
    private lazy var axisTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleAxisTap(_:)))
    private lazy var rangeGesture = UILongPressGestureRecognizer(target: self, action: #selector(handleRangeDrag(_:)))
    private var activeResizeCol: Int?
    private var resizeStartBaseWidth: CGFloat = GridMetrics.baseColWidth
    private let resizeHaptic = UIImpactFeedbackGenerator(style: .light)
    private let stepHaptic = UISelectionFeedbackGenerator()

    /// The range being filled from while the fill handle is dragged.
    private var fillSource: (rows: ClosedRange<Int>, cols: ClosedRange<Int>, active: CellKey)?
    private var fillRequest: FillRequest?

    /// Where a long-press range drag started.
    private enum RangeAnchor {
        case cell(CellKey)
        case row(Int)
        case column(Int)
    }
    private var rangeAnchor: RangeAnchor?
    private var lastDragSelection: GridSelection?

    /// The finger's position in the visible grid during a drag, kept so autoscroll can re-hit-test as content moves under it.
    private var dragViewportPoint: CGPoint = .zero
    private var autoscrollLink: CADisplayLink?
    /// Rows and columns added while dragging past the end of the grid, kept until the drag ends.
    private var minimumRows = 0
    private var minimumCols = 0

    private var pinchLastTouchCount = 0
    private var wasOverlayOverscrolling = false

    private var isDragging: Bool { fillSource != nil || rangeAnchor != nil }

    override init() {
        let collectionView = GridCollectionView(frame: .zero, collectionViewLayout: layout)
        self.collectionView = collectionView
        super.init()
        collectionView.backgroundColor = .clear
        collectionView.bounces = true
        collectionView.alwaysBounceVertical = true
        collectionView.alwaysBounceHorizontal = true
        collectionView.showsVerticalScrollIndicator = false
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.keyboardDismissMode = .none
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(GridCell.self, forCellWithReuseIdentifier: GridCell.reuseID)
        for kind in [GridLayout.columnHeaderKind, GridLayout.rowHeaderKind, GridLayout.cornerKind] {
            collectionView.register(GutterView.self, forSupplementaryViewOfKind: kind, withReuseIdentifier: GutterView.reuseID)
        }

        rangeTintView.layer.zPosition = 4
        rangeTintView.isHidden = true
        collectionView.addSubview(rangeTintView)

        selectionView.color = .sheetsAccent
        selectionView.showsFillHandle = true
        selectionView.layer.zPosition = 6
        selectionView.isHidden = true
        collectionView.addSubview(selectionView)

        fillPreviewView.layer.zPosition = 7
        fillPreviewView.isHidden = true
        collectionView.addSubview(fillPreviewView)

        resizeOverlay.layer.zPosition = 40
        resizeOverlay.isHidden = true
        collectionView.addSubview(resizeOverlay)

        resizeGesture.hitTestColumn = { [weak self] viewportPoint in
            guard let self else { return nil }
            return self.layout.dividerHitColumn(atViewportPoint: viewportPoint, contentOffset: self.collectionView.contentOffset)
        }
        resizeGesture.addTarget(self, action: #selector(handleColumnResize(_:)))
        collectionView.addGestureRecognizer(resizeGesture)
        collectionView.panGestureRecognizer.require(toFail: resizeGesture)

        fillGesture.hitTestHandle = { [weak self] contentPoint in
            guard let self, !self.selectionView.isHidden, self.selectionView.showsFillHandle else { return false }
            let handleCenter = CGPoint(x: self.selectionView.frame.maxX - 1, y: self.selectionView.frame.maxY - 1)
            let viewportX = handleCenter.x - self.collectionView.contentOffset.x
            let viewportY = handleCenter.y - self.collectionView.contentOffset.y
            guard viewportX >= self.layout.railWidth - 4, viewportY >= self.layout.headerHeight - 4 else { return false }
            return hypot(contentPoint.x - handleCenter.x, contentPoint.y - handleCenter.y) <= 24
        }
        fillGesture.addTarget(self, action: #selector(handleFillDrag(_:)))
        collectionView.addGestureRecognizer(fillGesture)
        collectionView.panGestureRecognizer.require(toFail: fillGesture)

        pinchGesture.delegate = self
        collectionView.addGestureRecognizer(pinchGesture)

        axisTapGesture.delegate = self
        collectionView.addGestureRecognizer(axisTapGesture)

        rangeGesture.minimumPressDuration = 0.35
        rangeGesture.delegate = self
        rangeGesture.require(toFail: fillGesture)
        rangeGesture.require(toFail: resizeGesture)
        collectionView.addGestureRecognizer(rangeGesture)

        collectionView.onResize = { [weak self] in
            guard let self, let selection = self.snapshot.selection else { return }
            self.reveal(selection, animated: false)
        }
    }

    func apply(_ next: GridSnapshot) {
        let previous = snapshot
        snapshot = next
        let rows = max(next.rows, minimumRows)
        let cols = max(next.cols, minimumCols)

        let dimensionsChanged = rows != layout.rows || cols != layout.cols
        let widthsChanged = activeResizeCol == nil && next.columnWidths != layout.columnWidths

        if dimensionsChanged {
            layout.rows = rows
            layout.cols = cols
            if activeResizeCol == nil {
                layout.columnWidths = next.columnWidths
            }
            collectionView.reloadData()
        } else {
            if widthsChanged {
                layout.columnWidths = next.columnWidths
                layout.invalidateLayout()
            }
            refreshVisibleCells()
            if previous.selection != next.selection { refreshVisibleGutters() }
        }

        let insetChanged = collectionView.contentInset.bottom != next.bottomInset
        if insetChanged {
            collectionView.contentInset.bottom = next.bottomInset
        }

        layoutOverlays()

        if let selection = next.selection, !isDragging, selection.active != previous.selection?.active || insetChanged {
            reveal(selection, animated: previous.selection != nil)
        }
    }

    // MARK: - Geometry

    private func viewportPoint(forContentPoint point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - collectionView.contentOffset.x, y: point.y - collectionView.contentOffset.y)
    }

    private func contentPoint(forViewportPoint point: CGPoint) -> CGPoint {
        CGPoint(x: point.x + collectionView.contentOffset.x, y: point.y + collectionView.contentOffset.y)
    }

    /// Grows the grid while a drag nears its last row or column, so fills and selections can run past what's on screen.
    private func ensureCapacity(for key: CellKey) {
        var changed = false
        if key.row >= layout.rows - 3 {
            minimumRows = key.row + 30
            layout.rows = max(layout.rows, minimumRows)
            changed = true
        }
        if key.col >= layout.cols - 2 {
            minimumCols = key.col + 6
            layout.cols = max(layout.cols, minimumCols)
            changed = true
        }
        if changed {
            collectionView.reloadData()
            collectionView.layoutIfNeeded()
        }
    }

    // MARK: - Gestures

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === axisTapGesture else { return true }
        // Only header and row-number touches reach the axis tap, so taps on cells are never delayed.
        let point = viewportPoint(forContentPoint: touch.location(in: collectionView))
        return point.x < layout.railWidth || point.y < layout.headerHeight
    }

    @objc private func handleAxisTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        selectAxis(atViewportPoint: viewportPoint(forContentPoint: gesture.location(in: collectionView)))
    }

    /// Tapping a column letter selects the column, a row number the row, and the corner everything.
    private func selectAxis(atViewportPoint point: CGPoint) {
        let inHeader = point.y < layout.headerHeight
        let inRail = point.x < layout.railWidth
        guard inHeader || inRail else { return }
        let key = layout.cellKey(atContentPoint: contentPoint(forViewportPoint: point))
        let selection: GridSelection
        if inHeader, inRail {
            selection = .all
        } else if inHeader, let key {
            selection = .wholeColumns(key.col, key.col)
        } else if let key {
            selection = .wholeRows(key.row, key.row)
        } else {
            return
        }
        stepHaptic.selectionChanged()
        onSelect(selection)
    }

    @objc private func handleRangeDrag(_ gesture: UILongPressGestureRecognizer) {
        dragViewportPoint = viewportPoint(forContentPoint: gesture.location(in: collectionView))
        switch gesture.state {
        case .began:
            let point = dragViewportPoint
            guard let key = layout.cellKey(atContentPoint: contentPoint(forViewportPoint: point)) else { return }
            if point.y < layout.headerHeight {
                guard point.x >= layout.railWidth else { return }
                rangeAnchor = .column(key.col)
            } else if point.x < layout.railWidth {
                rangeAnchor = .row(key.row)
            } else {
                rangeAnchor = .cell(key)
            }
            // Stop the scroll view so the finger extends the selection instead of panning.
            collectionView.isScrollEnabled = false
            resizeHaptic.impactOccurred()
            lastDragSelection = nil
            updateRangeDrag()
            startAutoscroll()

        case .changed:
            updateRangeDrag()

        case .ended, .cancelled, .failed:
            endDrag()

        default:
            break
        }
    }

    private func updateRangeDrag() {
        guard let anchor = rangeAnchor,
              let hovered = layout.cellKey(atContentPoint: contentPoint(forViewportPoint: dragViewportPoint)) else { return }
        let next: GridSelection
        switch anchor {
        case .cell(let start): next = .range(start, hovered, active: start)
        case .row(let start): next = .wholeRows(start, hovered.row)
        case .column(let start): next = .wholeColumns(start, hovered.col)
        }
        ensureCapacity(for: hovered)
        guard next != lastDragSelection else { return }
        if lastDragSelection != nil { stepHaptic.selectionChanged() }
        lastDragSelection = next
        onSelect(next)
    }

    @objc private func handleColumnResize(_ gesture: ColumnResizeGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard let col = gesture.resizingColumn else { return }
            activeResizeCol = col
            resizeStartBaseWidth = layout.baseColumnWidth(for: col)
            resizeHaptic.prepare()
            positionResizeOverlay(for: col)

        case .changed:
            guard let col = activeResizeCol else { return }
            if resizeOverlay.isHidden {
                resizeHaptic.impactOccurred()
                resizeOverlay.setVisible(true)
            }
            let delta = (gesture.currentViewportX - gesture.startViewportX) / layout.zoomScale
            let nextWidth = min(max(resizeStartBaseWidth + delta, GridMetrics.minColWidth), GridMetrics.maxColWidth)
            layout.columnWidths[col] = nextWidth
            layout.invalidateLayout()
            collectionView.layoutIfNeeded()
            layoutOverlays()
            positionResizeOverlay(for: col)

        case .ended, .cancelled, .failed:
            guard let col = activeResizeCol else { return }
            let finalWidth = layout.baseColumnWidth(for: col)
            activeResizeCol = nil
            if !resizeOverlay.isHidden { resizeOverlay.setVisible(false) }
            clampContentOffset()
            if gesture.state == .ended, abs(gesture.currentViewportX - gesture.startViewportX) < 4 {
                // A tap near a divider is still a tap on the column letter.
                selectAxis(atViewportPoint: CGPoint(x: gesture.startViewportX, y: layout.headerHeight / 2))
            } else {
                onResizeColumn(col, Double(finalWidth))
            }

        default:
            break
        }
    }

    private func positionResizeOverlay(for col: Int) {
        resizeOverlay.position(
            dividerContentX: layout.columnMaxX(col),
            contentOffsetY: collectionView.contentOffset.y,
            visibleHeight: collectionView.bounds.height,
            headerHeight: layout.headerHeight
        )
    }

    @objc private func handleFillDrag(_ gesture: FillHandleGestureRecognizer) {
        dragViewportPoint = viewportPoint(forContentPoint: gesture.currentContentPoint)
        switch gesture.state {
        case .began:
            guard let selection = snapshot.selection, let rows = selection.rows, let cols = selection.cols else { return }
            fillSource = (rows, cols, selection.active)
            fillRequest = nil
            collectionView.isScrollEnabled = false
            resizeHaptic.prepare()
            resizeHaptic.impactOccurred()
            stepHaptic.prepare()
            startAutoscroll()

        case .changed:
            updateFillTargets()

        case .ended:
            if let request = fillRequest {
                endDrag()
                resizeHaptic.impactOccurred()
                onFill(request)
            } else {
                endDrag()
            }

        case .cancelled, .failed:
            endDrag()

        default:
            break
        }
    }

    /// Works out the fill from where the finger is: whichever side of the source it is furthest past wins, as in other spreadsheets.
    private func updateFillTargets() {
        guard let source = fillSource else { return }
        let point = contentPoint(forViewportPoint: dragViewportPoint)
        guard let hovered = layout.cellKey(atContentPoint: point) else { return }
        let sourceFrame = layout.cellFrame(rows: source.rows, cols: source.cols)

        let dxOut = max(0, max(sourceFrame.minX - point.x, point.x - sourceFrame.maxX))
        let dyOut = max(0, max(sourceFrame.minY - point.y, point.y - sourceFrame.maxY))

        var next: FillRequest?
        if dxOut > 0 || dyOut > 0 {
            if dyOut >= dxOut {
                if hovered.row > source.rows.upperBound {
                    next = FillRequest(rows: source.rows, cols: source.cols, direction: .down, count: hovered.row - source.rows.upperBound)
                } else if hovered.row < source.rows.lowerBound {
                    next = FillRequest(rows: source.rows, cols: source.cols, direction: .up, count: source.rows.lowerBound - hovered.row)
                }
            } else {
                if hovered.col > source.cols.upperBound {
                    next = FillRequest(rows: source.rows, cols: source.cols, direction: .right, count: hovered.col - source.cols.upperBound)
                } else if hovered.col < source.cols.lowerBound {
                    next = FillRequest(rows: source.rows, cols: source.cols, direction: .left, count: source.cols.lowerBound - hovered.col)
                }
            }
        }
        ensureCapacity(for: hovered)

        guard next != fillRequest else { return }
        fillRequest = next
        if next != nil { stepHaptic.selectionChanged() }
        updateFillPreview()
    }

    private func updateFillPreview() {
        guard let request = fillRequest, let source = fillSource else {
            fillPreviewView.isHidden = true
            return
        }
        let frame = layout.outlineFrame(rows: request.resultRows, cols: request.resultCols)
        // Preview the farthest value in the active cell's line.
        let line = request.direction.isVertical ? source.active.col : source.active.row
        let previewRaw = CellAutoFill.preview(request, line: line, cells: snapshot.cells)
        let styleKey = request.direction.isVertical
            ? CellKey(row: request.direction.isForward ? source.rows.upperBound : source.rows.lowerBound, col: line)
            : CellKey(row: line, col: request.direction.isForward ? source.cols.upperBound : source.cols.lowerBound)
        let style = snapshot.styles[styleKey] ?? CellStyle()
        fillPreviewView.configure(frame: frame, preview: CellFormatter.display(previewRaw, format: style.format))
        fillPreviewView.isHidden = false
    }

    private func endDrag() {
        stopAutoscroll()
        collectionView.isScrollEnabled = true
        fillSource = nil
        fillRequest = nil
        fillPreviewView.isHidden = true
        rangeAnchor = nil
        lastDragSelection = nil
        minimumRows = 0
        minimumCols = 0
        clampContentOffset()
    }

    // MARK: - Autoscroll

    private func startAutoscroll() {
        guard autoscrollLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(autoscrollTick(_:)))
        link.add(to: .main, forMode: .common)
        autoscrollLink = link
    }

    private func stopAutoscroll() {
        autoscrollLink?.invalidate()
        autoscrollLink = nil
    }

    /// Scrolls while the finger rests near an edge during a drag, faster the closer it gets, then re-hit-tests the drag.
    @objc private func autoscrollTick(_ link: CADisplayLink) {
        guard isDragging else {
            stopAutoscroll()
            return
        }
        let bounds = collectionView.bounds
        let point = dragViewportPoint
        let edge: CGFloat = 44
        let minX = layout.railWidth
        let minY = layout.headerHeight
        let maxX = bounds.width
        let maxY = bounds.height - collectionView.contentInset.bottom

        func speed(_ depth: CGFloat) -> CGFloat {
            let t = min(max(depth / edge, 0), 1.6)
            return t * t * 16
        }

        var dx: CGFloat = 0
        var dy: CGFloat = 0
        if point.x < minX + edge {
            dx = -speed(minX + edge - point.x)
        } else if point.x > maxX - edge {
            dx = speed(point.x - (maxX - edge))
        }
        if point.y < minY + edge {
            dy = -speed(minY + edge - point.y)
        } else if point.y > maxY - edge {
            dy = speed(point.y - (maxY - edge))
        }
        guard dx != 0 || dy != 0 else { return }

        let frames = CGFloat(max(0.5, (link.targetTimestamp - link.timestamp) * 60))
        let content = layout.collectionViewContentSize
        let maxOffsetX = max(0, content.width - bounds.width)
        let maxOffsetY = max(0, content.height + collectionView.contentInset.bottom - bounds.height)
        let current = collectionView.contentOffset
        let next = CGPoint(
            x: min(max(0, current.x + dx * frames), maxOffsetX),
            y: min(max(0, current.y + dy * frames), maxOffsetY)
        )
        guard next != current else { return }
        collectionView.contentOffset = next
        layoutOverlays()
        if fillSource != nil {
            updateFillTargets()
        } else {
            updateRangeDrag()
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // Let the pinch zoom and UIScrollView's native pan run together so lifting one finger
        // seamlessly continues 1-finger panning with full rubber-banding and momentum.
        (gestureRecognizer === pinchGesture && otherGestureRecognizer === collectionView.panGestureRecognizer)
            || (otherGestureRecognizer === pinchGesture && gestureRecognizer === collectionView.panGestureRecognizer)
    }

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        guard let hostView = collectionView.superview else { return }
        let superviewPoint = gesture.location(in: hostView)
        let viewportPoint = CGPoint(
            x: superviewPoint.x - collectionView.frame.minX,
            y: superviewPoint.y - collectionView.frame.minY
        )

        switch gesture.state {
        case .began:
            pinchLastTouchCount = gesture.numberOfTouches
            gesture.scale = 1.0

        case .changed:
            // Only scale when 2+ fingers are active; if one finger lifts, UIScrollView's
            // simultaneous pan recognizer keeps panning seamlessly with the remaining finger.
            guard gesture.numberOfTouches >= 2 else {
                gesture.scale = 1.0
                pinchLastTouchCount = gesture.numberOfTouches
                return
            }
            if gesture.numberOfTouches != pinchLastTouchCount {
                pinchLastTouchCount = gesture.numberOfTouches
                gesture.scale = 1.0
                return
            }

            let oldZoom = layout.zoomScale
            let nextZoom = min(max(oldZoom * gesture.scale, GridMetrics.minZoom), GridMetrics.maxZoom)
            gesture.scale = 1.0
            guard nextZoom != oldZoom else { return }

            // UIScrollView's simultaneous pan already applied finger translation to contentOffset;
            // we only apply the pure zoom offset delta around the current midpoint.
            let ratio = nextZoom / oldZoom
            let contentX = collectionView.contentOffset.x + viewportPoint.x
            let contentY = collectionView.contentOffset.y + viewportPoint.y

            layout.zoomScale = nextZoom
            layout.invalidateLayout()

            let content = layout.collectionViewContentSize
            let maxOffsetX = max(0, content.width - collectionView.bounds.width)
            let maxOffsetY = max(0, content.height + collectionView.contentInset.bottom - collectionView.bounds.height)
            let targetOffset = CGPoint(
                x: min(max(0, contentX * ratio - viewportPoint.x), maxOffsetX),
                y: min(max(0, contentY * ratio - viewportPoint.y), maxOffsetY)
            )
            collectionView.contentOffset = targetOffset
            collectionView.layoutIfNeeded()
            refreshVisibleCells()
            refreshVisibleGutters()
            layoutOverlays()

        case .ended, .cancelled, .failed:
            pinchLastTouchCount = 0
            clampContentOffset()

        default:
            break
        }
    }

    private func clampContentOffset() {
        let content = layout.collectionViewContentSize
        let maxOffsetX = max(0, content.width - collectionView.bounds.width)
        let maxOffsetY = max(0, content.height + collectionView.contentInset.bottom - collectionView.bounds.height)
        let clamped = CGPoint(
            x: min(max(0, collectionView.contentOffset.x), maxOffsetX),
            y: min(max(0, collectionView.contentOffset.y), maxOffsetY)
        )
        if clamped != collectionView.contentOffset {
            collectionView.setContentOffset(clamped, animated: false)
        }
    }

    // MARK: - Data source

    func numberOfSections(in collectionView: UICollectionView) -> Int { layout.rows }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { layout.cols }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: GridCell.reuseID, for: indexPath) as! GridCell
        configure(cell, CellKey(row: indexPath.section, col: indexPath.item))
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        let view = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: GutterView.reuseID, for: indexPath) as! GutterView
        configure(view, kind: kind, indexPath: indexPath)
        return view
    }

    // MARK: - Delegate

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if layout.isOverscrolling(for: scrollView.bounds) || wasOverlayOverscrolling {
            layoutOverlays()
            wasOverlayOverscrolling = layout.isOverscrolling(for: scrollView.bounds)
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        onTap(CellKey(row: indexPath.section, col: indexPath.item))
    }

    // MARK: - Rendering

    private func configure(_ cell: GridCell, _ key: CellKey) {
        let style = snapshot.styles[key] ?? CellStyle()
        let zoom = layout.zoomScale
        if key == snapshot.selection?.active, let editing = snapshot.editingText {
            cell.configure(key: key, text: editing, style: style, trailing: false, caretColor: .sheetsAccent, zoomScale: zoom)
        } else if let peer = snapshot.peers.first(where: { $0.cell == key && $0.typing != nil }), let typing = peer.typing {
            cell.configure(key: key, text: typing, style: style, trailing: false, caretColor: UIColor(PeoplePalette.color(for: peer.id)), zoomScale: zoom)
        } else {
            let raw = snapshot.cells[key] ?? ""
            cell.configure(
                key: key,
                text: CellFormatter.display(raw, format: style.format),
                style: style,
                trailing: CellFormatter.isTrailing(raw, format: style.format),
                caretColor: nil,
                zoomScale: zoom
            )
        }
    }

    private func configure(_ view: GutterView, kind: String, indexPath: IndexPath) {
        let zoom = layout.zoomScale
        let selection = snapshot.selection
        view.layer.zPosition = kind == GridLayout.cornerKind ? 21 : 20
        switch kind {
        case GridLayout.columnHeaderKind:
            let col = indexPath.item
            let state: GutterState
            if let selection, selection.rows == nil, selection.containsColumn(col) {
                state = .selected
            } else if let selection, selection.containsColumn(col) {
                state = .highlighted
            } else {
                state = .normal
            }
            view.configure(text: CellKey.columnName(col), state: state, zoomScale: zoom)
        case GridLayout.rowHeaderKind:
            let row = indexPath.section
            let state: GutterState
            if let selection, selection.cols == nil, selection.containsRow(row) {
                state = .selected
            } else if let selection, selection.containsRow(row) {
                state = .highlighted
            } else {
                state = .normal
            }
            view.configure(text: "\(row + 1)", state: state, zoomScale: zoom)
        default:
            view.configure(text: "", state: selection?.isAll == true ? .selected : .normal, zoomScale: zoom)
        }
    }

    private func refreshVisibleCells() {
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard let cell = collectionView.cellForItem(at: indexPath) as? GridCell else { continue }
            configure(cell, CellKey(row: indexPath.section, col: indexPath.item))
        }
    }

    private func refreshVisibleGutters() {
        for kind in [GridLayout.columnHeaderKind, GridLayout.rowHeaderKind, GridLayout.cornerKind] {
            for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: kind) {
                guard let view = collectionView.supplementaryView(forElementKind: kind, at: indexPath) as? GutterView else { continue }
                configure(view, kind: kind, indexPath: indexPath)
            }
        }
    }

    /// The selection's block in grid coordinates, with whole rows or columns running to the grid's edge.
    private func selectionBlock(_ selection: GridSelection) -> (rows: ClosedRange<Int>, cols: ClosedRange<Int>) {
        (
            selection.rows ?? 0...max(0, layout.rows - 1),
            selection.cols ?? 0...max(0, layout.cols - 1)
        )
    }

    private func layoutOverlays() {
        if let selection = snapshot.selection, layout.rows > 0, layout.cols > 0 {
            let block = selectionBlock(selection)
            selectionView.isHidden = false
            selectionView.showsFillHandle = snapshot.canEdit && selection.isRange
            selectionView.frame = layout.outlineFrame(rows: block.rows, cols: block.cols)
            if selection.isSingleCell {
                rangeTintView.isHidden = true
            } else {
                rangeTintView.isHidden = false
                rangeTintView.configure(
                    frame: layout.cellFrame(rows: block.rows, cols: block.cols),
                    hole: layout.cellFrame(selection.active)
                )
            }
        } else {
            selectionView.isHidden = true
            rangeTintView.isHidden = true
        }

        var seen = Set<String>()
        for peer in snapshot.peers {
            seen.insert(peer.id)
            let view = peerViews[peer.id] ?? {
                let view = PeerMarkerView()
                view.layer.zPosition = 5
                collectionView.addSubview(view)
                peerViews[peer.id] = view
                return view
            }()
            view.configure(name: peer.firstName, color: UIColor(PeoplePalette.color(for: peer.id)), tabBelow: peer.cell.row == 0)
            view.frame = layout.outlineFrame(peer.cell)
        }
        for (id, view) in peerViews where !seen.contains(id) {
            view.removeFromSuperview()
            peerViews[id] = nil
        }
    }

    /// Scrolls the active cell into view; whole rows only scroll vertically and whole columns only horizontally.
    private func reveal(_ selection: GridSelection, animated: Bool) {
        let bounds = collectionView.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let frame = layout.baseCellFrame(selection.active)
        let visible = CGRect(
            x: bounds.minX + layout.railWidth,
            y: bounds.minY + layout.headerHeight,
            width: bounds.width - layout.railWidth,
            height: bounds.height - layout.headerHeight - collectionView.contentInset.bottom
        )
        var offset = collectionView.contentOffset
        if selection.cols != nil {
            if frame.minX < visible.minX {
                offset.x -= visible.minX - frame.minX
            } else if frame.maxX > visible.maxX {
                offset.x += frame.maxX - visible.maxX
            }
        }
        if selection.rows != nil {
            if frame.minY < visible.minY {
                offset.y -= visible.minY - frame.minY
            } else if frame.maxY > visible.maxY {
                offset.y += frame.maxY - visible.maxY
            }
        }
        let content = layout.collectionViewContentSize
        offset.x = min(max(0, offset.x), max(0, content.width - bounds.width))
        offset.y = min(max(0, offset.y), max(0, content.height + collectionView.contentInset.bottom - bounds.height))
        guard offset != collectionView.contentOffset else { return }
        collectionView.setContentOffset(offset, animated: animated)
    }
}
