import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

struct GridSnapshot {
    var cells: [CellKey: String] = [:]
    var styles: [CellKey: CellStyle] = [:]
    var columnWidths: [Int: CGFloat] = [:]
    var selection: CellKey?
    var editingText: String?
    var peers: [Presence] = []
    var bottomInset: CGFloat = 0
    var rows = 0
    var cols = 0
}

struct GridSurface: UIViewRepresentable {
    let sheet: Sheet
    let selection: CellKey?
    let editingText: String?
    let peers: [Presence]
    let bottomInset: CGFloat
    let onTap: (CellKey) -> Void
    let onResizeColumn: (Int, Double) -> Void
    let onFill: (CellKey, [CellKey], Bool) -> Void

    func makeCoordinator() -> GridController { GridController() }

    func makeUIView(context: Context) -> UICollectionView {
        context.coordinator.collectionView
    }

    func updateUIView(_ collectionView: UICollectionView, context: Context) {
        let controller = context.coordinator
        controller.onTap = onTap
        controller.onResizeColumn = onResizeColumn
        controller.onFill = onFill
        controller.apply(GridSnapshot(
            cells: sheet.cells,
            styles: sheet.styles,
            columnWidths: sheet.columnWidths.mapValues { CGFloat($0) },
            selection: selection,
            editingText: editingText,
            peers: peers,
            bottomInset: bottomInset,
            rows: max(60, sheet.maxRow + 30, (selection?.row ?? 0) + 30),
            cols: max(12, sheet.maxCol + 4, (selection?.col ?? 0) + 4)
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
    var onResizeColumn: (Int, Double) -> Void = { _, _ in }
    var onFill: (CellKey, [CellKey], Bool) -> Void = { _, _, _ in }

    private let layout = GridLayout()
    private var snapshot = GridSnapshot()
    private let selectionView = OutlineView()
    private let fillPreviewView = FillPreviewView()
    private let resizeOverlay = ColumnResizeOverlay()
    private var peerViews: [String: PeerMarkerView] = [:]

    private let resizeGesture = ColumnResizeGestureRecognizer()
    private let fillGesture = FillHandleGestureRecognizer()
    private lazy var pinchGesture = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
    private var activeResizeCol: Int?
    private var resizeStartBaseWidth: CGFloat = GridMetrics.baseColWidth
    private let resizeHaptic = UIImpactFeedbackGenerator(style: .light)
    private let fillStepHaptic = UISelectionFeedbackGenerator()
    private var fillSource: CellKey?
    private var fillTargets: [CellKey] = []
    private var fillForward: Bool = true

    private var pinchLastTouchCount = 0
    private var wasOverlayOverscrolling = false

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
            guard let self, !self.selectionView.isHidden else { return false }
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

        collectionView.onResize = { [weak self] in
            guard let self, let selection = self.snapshot.selection else { return }
            self.reveal(selection, animated: false)
        }
    }

    func apply(_ next: GridSnapshot) {
        let previous = snapshot
        snapshot = next

        let dimensionsChanged = next.rows != layout.rows || next.cols != layout.cols
        let widthsChanged = activeResizeCol == nil && next.columnWidths != layout.columnWidths

        if dimensionsChanged {
            layout.rows = next.rows
            layout.cols = next.cols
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

        if let selection = next.selection, selection != previous.selection || insetChanged {
            reveal(selection, animated: previous.selection != nil)
        }
    }

    // MARK: - Gestures

    @objc private func handleColumnResize(_ gesture: ColumnResizeGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard let col = gesture.resizingColumn else { return }
            activeResizeCol = col
            resizeStartBaseWidth = layout.baseColumnWidth(for: col)
            resizeHaptic.prepare()
            resizeHaptic.impactOccurred()
            positionResizeOverlay(for: col)
            resizeOverlay.setVisible(true)

        case .changed:
            guard let col = activeResizeCol else { return }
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
            resizeOverlay.setVisible(false)
            clampContentOffset()
            onResizeColumn(col, Double(finalWidth))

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
        switch gesture.state {
        case .began:
            guard let source = snapshot.selection else { return }
            fillSource = source
            fillTargets = []
            fillForward = true
            resizeHaptic.prepare()
            resizeHaptic.impactOccurred()
            fillStepHaptic.prepare()

        case .changed:
            guard let source = fillSource else { return }
            let point = gesture.currentContentPoint
            guard let hovered = layout.cellKey(atContentPoint: point) else { return }
            let sourceFrame = layout.cellFrame(source)

            let dxOut = max(0, max(sourceFrame.minX - point.x, point.x - sourceFrame.maxX))
            let dyOut = max(0, max(sourceFrame.minY - point.y, point.y - sourceFrame.maxY))

            var nextTargets: [CellKey] = []
            var nextForward = true

            if dxOut > 0 || dyOut > 0 {
                if dyOut >= dxOut {
                    if hovered.row > source.row {
                        nextForward = true
                        nextTargets = ((source.row + 1)...hovered.row).map { CellKey(row: $0, col: source.col) }
                    } else if hovered.row < source.row {
                        nextForward = false
                        nextTargets = (hovered.row..<source.row).reversed().map { CellKey(row: $0, col: source.col) }
                    }
                } else {
                    if hovered.col > source.col {
                        nextForward = true
                        nextTargets = ((source.col + 1)...hovered.col).map { CellKey(row: source.row, col: $0) }
                    } else if hovered.col < source.col {
                        nextForward = false
                        nextTargets = (hovered.col..<source.col).reversed().map { CellKey(row: source.row, col: $0) }
                    }
                }
            }

            if nextTargets != fillTargets {
                fillTargets = nextTargets
                fillForward = nextForward
                if !nextTargets.isEmpty {
                    fillStepHaptic.selectionChanged()
                }
                updateFillPreview(source: source, targets: nextTargets, forward: nextForward)
            }

        case .ended:
            if let source = fillSource, !fillTargets.isEmpty {
                let targets = fillTargets
                let forward = fillForward
                clearFillDrag()
                resizeHaptic.impactOccurred()
                onFill(source, targets, forward)
            } else {
                clearFillDrag()
            }

        case .cancelled, .failed:
            clearFillDrag()

        default:
            break
        }
    }

    private func updateFillPreview(source: CellKey, targets: [CellKey], forward: Bool) {
        guard let last = targets.last else {
            fillPreviewView.isHidden = true
            return
        }
        let sourceOutline = layout.outlineFrame(source)
        let lastOutline = layout.outlineFrame(last)
        let unionFrame = sourceOutline.union(lastOutline)
        let rawSource = snapshot.cells[source] ?? ""
        let previewRaw = CellAutoFill.values(from: rawSource, count: targets.count, forward: forward).last ?? ""
        let style = snapshot.styles[source] ?? CellStyle()
        let previewDisplay = CellFormatter.display(previewRaw, format: style.format)
        fillPreviewView.configure(frame: unionFrame, preview: previewDisplay)
        fillPreviewView.isHidden = false
    }

    private func clearFillDrag() {
        fillSource = nil
        fillTargets = []
        fillPreviewView.isHidden = true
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
        if key == snapshot.selection, let editing = snapshot.editingText {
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
        view.layer.zPosition = kind == GridLayout.cornerKind ? 21 : 20
        switch kind {
        case GridLayout.columnHeaderKind:
            view.configure(text: CellKey.columnName(indexPath.item), isSelected: snapshot.selection?.col == indexPath.item, zoomScale: zoom)
        case GridLayout.rowHeaderKind:
            view.configure(text: "\(indexPath.section + 1)", isSelected: snapshot.selection?.row == indexPath.section, zoomScale: zoom)
        default:
            view.configure(text: "", isSelected: false, zoomScale: zoom)
        }
    }

    private func refreshVisibleCells() {
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard let cell = collectionView.cellForItem(at: indexPath) as? GridCell else { continue }
            configure(cell, CellKey(row: indexPath.section, col: indexPath.item))
        }
    }

    private func refreshVisibleGutters() {
        for kind in [GridLayout.columnHeaderKind, GridLayout.rowHeaderKind] {
            for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: kind) {
                guard let view = collectionView.supplementaryView(forElementKind: kind, at: indexPath) as? GutterView else { continue }
                configure(view, kind: kind, indexPath: indexPath)
            }
        }
    }

    private func layoutOverlays() {
        if let selection = snapshot.selection {
            selectionView.isHidden = false
            selectionView.frame = layout.outlineFrame(selection)
        } else {
            selectionView.isHidden = true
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

    private func reveal(_ key: CellKey, animated: Bool) {
        let bounds = collectionView.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let frame = layout.baseCellFrame(key)
        let visible = CGRect(
            x: bounds.minX + layout.railWidth,
            y: bounds.minY + layout.headerHeight,
            width: bounds.width - layout.railWidth,
            height: bounds.height - layout.headerHeight - collectionView.contentInset.bottom
        )
        var offset = collectionView.contentOffset
        if frame.minX < visible.minX {
            offset.x -= visible.minX - frame.minX
        } else if frame.maxX > visible.maxX {
            offset.x += frame.maxX - visible.maxX
        }
        if frame.minY < visible.minY {
            offset.y -= visible.minY - frame.minY
        } else if frame.maxY > visible.maxY {
            offset.y += frame.maxY - visible.maxY
        }
        let content = layout.collectionViewContentSize
        offset.x = min(max(0, offset.x), max(0, content.width - bounds.width))
        offset.y = min(max(0, offset.y), max(0, content.height + collectionView.contentInset.bottom - bounds.height))
        guard offset != collectionView.contentOffset else { return }
        collectionView.setContentOffset(offset, animated: animated)
    }
}
