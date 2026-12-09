import UIKit

/// A view that draws its trailing and bottom hairlines, the grid's only dividers.
class HairlineView: UIView {
    private let trailingLine = UIView()
    private let bottomLine = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        for line in [trailingLine, bottomLine] {
            line.backgroundColor = .sheetsHairline
            addSubview(line)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        bringSubviewToFront(trailingLine)
        bringSubviewToFront(bottomLine)
        trailingLine.frame = CGRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height)
        bottomLine.frame = CGRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1)
    }
}

final class GridCell: UICollectionViewCell {
    static let reuseID = "cell"

    private let lines = HairlineView()
    private let label = UILabel()
    private let caret = UIView()
    private var showsCaret = false
    private var zoomScale: CGFloat = 1.0

    private struct FontKey: Hashable {
        let bold: Bool
        let italic: Bool
        let halfPoints: Int
    }

    private static var fonts: [FontKey: UIFont] = [:]

    private static func font(bold: Bool, italic: Bool, zoomScale: CGFloat) -> UIFont {
        let halfPoints = max(14, Int((15.5 * zoomScale * 2).rounded()))
        let key = FontKey(bold: bold, italic: italic, halfPoints: halfPoints)
        if let font = fonts[key] { return font }
        let weight: Allo = switch (bold, italic) {
        case (true, true): .boldOblique
        case (true, false): .bold
        case (false, true): .oblique
        case (false, false): .regular
        }
        let font = UIFont.alloTabular(CGFloat(halfPoints) / 2, weight)
        fonts[key] = font
        return font
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        lines.frame = contentView.bounds
        lines.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(lines)
        label.textColor = .sheetsInk
        contentView.addSubview(label)
        caret.isHidden = true
        caret.layer.cornerRadius = 1
        contentView.addSubview(caret)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(key: CellKey, text: String, style: CellStyle, trailing: Bool, caretColor: UIColor?, zoomScale: CGFloat) {
        self.zoomScale = zoomScale
        var attributes: [NSAttributedString.Key: Any] = [
            .font: Self.font(bold: style.bold, italic: style.italic, zoomScale: zoomScale),
            .foregroundColor: UIColor.sheetsInk,
        ]
        if style.strikethrough {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        label.attributedText = NSAttributedString(string: text, attributes: attributes)
        label.textAlignment = trailing ? .right : .left
        label.lineBreakMode = caretColor == nil ? .byTruncatingTail : .byTruncatingHead
        accessibilityLabel = text.isEmpty ? key.label : "\(key.label), \(text)"

        showsCaret = caretColor != nil
        caret.isHidden = !showsCaret
        if let caretColor {
            caret.backgroundColor = caretColor
            if caret.layer.animation(forKey: "blink") == nil {
                let blink = CAKeyframeAnimation(keyPath: "opacity")
                blink.values = [1, 1, 0, 0]
                blink.keyTimes = [0, 0.5, 0.5, 1]
                blink.duration = 1
                blink.repeatCount = .infinity
                caret.layer.add(blink, forKey: "blink")
            }
        } else {
            caret.layer.removeAnimation(forKey: "blink")
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let pad = max(6, 11 * zoomScale)
        let content = contentView.bounds.insetBy(dx: pad, dy: 0)
        guard showsCaret else {
            label.frame = content
            return
        }
        let available = max(0, content.width - 3)
        let textWidth = min(available, ceil(label.sizeThatFits(CGSize(width: .greatestFiniteMagnitude, height: content.height)).width))
        label.frame = CGRect(x: content.minX, y: content.minY, width: textWidth, height: content.height)
        let caretHeight = max(11, 19 * zoomScale)
        caret.frame = CGRect(x: content.minX + textWidth + 1, y: content.midY - caretHeight / 2, width: 2, height: caretHeight)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        caret.layer.removeAnimation(forKey: "blink")
    }
}

enum GutterState {
    case normal
    /// The row or column holds part of the selection.
    case highlighted
    /// The whole row or column is selected.
    case selected
}

final class GutterView: UICollectionReusableView {
    static let reuseID = "gutter"

    private let lines = HairlineView()
    private let pill = UIView()
    private let label = UILabel()
    private var zoomScale: CGFloat = 1.0
    private var state: GutterState = .normal

    private struct FontKey: Hashable {
        let isSelected: Bool
        let halfPoints: Int
    }

    private static var fonts: [FontKey: UIFont] = [:]

    private static func font(isSelected: Bool, zoomScale: CGFloat) -> UIFont {
        let halfPoints = max(12, Int((11.5 * zoomScale * 2).rounded()))
        let key = FontKey(isSelected: isSelected, halfPoints: halfPoints)
        if let font = fonts[key] { return font }
        let font = UIFont.alloTabular(CGFloat(halfPoints) / 2, isSelected ? .semibold : .medium)
        fonts[key] = font
        return font
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .sheetsGutter
        lines.frame = bounds
        lines.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(lines)
        pill.layer.cornerRadius = 6
        pill.layer.cornerCurve = .continuous
        addSubview(pill)
        label.textAlignment = .center
        pill.addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(text: String, state: GutterState, zoomScale: CGFloat) {
        self.zoomScale = zoomScale
        self.state = state
        label.text = text
        label.font = Self.font(isSelected: state != .normal, zoomScale: zoomScale)
        let color: UIColor = switch state {
        case .normal: .sheetsInk3
        case .highlighted: .sheetsAccent
        case .selected: .white
        }
        label.textColor = color
        pill.backgroundColor = state == .selected ? .sheetsAccent : .clear
        accessibilityLabel = text.isEmpty ? "Select all" : text
        accessibilityTraits = state == .selected ? [.button, .selected] : .button
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !label.text.isNilOrEmpty else {
            // The corner shows a small filled square while everything is selected.
            let side = max(8, 10 * zoomScale)
            pill.frame = state == .selected
                ? CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
                : .zero
            pill.layer.cornerRadius = 3
            return
        }
        pill.layer.cornerRadius = 6
        let size = label.sizeThatFits(CGSize(width: bounds.width, height: bounds.height))
        let padX = max(6, 14 * zoomScale)
        let padY = max(2, 4 * zoomScale)
        let pillSize = CGSize(
            width: min(bounds.width - 4, ceil(size.width) + padX),
            height: min(bounds.height - 4, ceil(size.height) + padY)
        )
        pill.frame = CGRect(
            x: (bounds.width - pillSize.width) / 2,
            y: (bounds.height - pillSize.height) / 2,
            width: pillSize.width,
            height: pillSize.height
        )
        label.frame = pill.bounds
    }
}

/// A light accent wash over a selected range, leaving the active cell clear as other spreadsheets do.
final class RangeTintView: UIView {
    private let maskLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .sheetsAccentSoft
        maskLayer.fillRule = .evenOdd
        maskLayer.fillColor = UIColor.black.cgColor
        layer.mask = maskLayer
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(frame: CGRect, hole: CGRect) {
        self.frame = frame
        let path = UIBezierPath(rect: CGRect(origin: .zero, size: frame.size))
        path.append(UIBezierPath(rect: hole.offsetBy(dx: -frame.minX, dy: -frame.minY)))
        maskLayer.frame = CGRect(origin: .zero, size: frame.size)
        maskLayer.path = path.cgPath
    }
}

/// Vertical accent guide and top-axis grabber pill displayed while resizing a column.
final class ColumnResizeOverlay: UIView {
    private let guideLine = UIView()
    private let halo = UIView()
    private let grabber = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = false
        alpha = 0

        guideLine.backgroundColor = UIColor.sheetsAccent.withAlphaComponent(0.45)
        addSubview(guideLine)

        halo.backgroundColor = .sheetsGutter
        halo.layer.cornerCurve = .continuous
        addSubview(halo)

        grabber.backgroundColor = .sheetsAccent
        grabber.layer.cornerCurve = .continuous
        addSubview(grabber)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func position(dividerContentX: CGFloat, contentOffsetY: CGFloat, visibleHeight: CGFloat, headerHeight: CGFloat) {
        let overlayWidth: CGFloat = 14
        frame = CGRect(x: dividerContentX - overlayWidth / 2 - 0.5, y: contentOffsetY, width: overlayWidth, height: visibleHeight)

        let lineWidth: CGFloat = 1.5
        guideLine.frame = CGRect(x: (overlayWidth - lineWidth) / 2, y: headerHeight, width: lineWidth, height: max(0, visibleHeight - headerHeight))

        let grabberWidth: CGFloat = 5
        let grabberHeight = max(14, min(22, headerHeight - 8))
        let haloWidth = grabberWidth + 4
        let haloHeight = grabberHeight + 4
        halo.frame = CGRect(x: (overlayWidth - haloWidth) / 2, y: (headerHeight - haloHeight) / 2, width: haloWidth, height: haloHeight)
        halo.layer.cornerRadius = haloWidth / 2

        grabber.frame = CGRect(x: (overlayWidth - grabberWidth) / 2, y: (headerHeight - grabberHeight) / 2, width: grabberWidth, height: grabberHeight)
        grabber.layer.cornerRadius = grabberWidth / 2
    }

    func setVisible(_ visible: Bool) {
        if visible {
            isHidden = false
            grabber.transform = CGAffineTransform(scaleX: 0.65, y: 0.65)
            UIView.animate(withDuration: 0.18, delay: 0, usingSpringWithDamping: 0.72, initialSpringVelocity: 0.4) {
                self.alpha = 1
                self.grabber.transform = .identity
            }
        } else {
            UIView.animate(withDuration: 0.16, animations: {
                self.alpha = 0
                self.grabber.transform = CGAffineTransform(scaleX: 0.7, y: 0.7)
            }) { finished in
                if finished, self.alpha == 0 {
                    self.isHidden = true
                    self.grabber.transform = .identity
                }
            }
        }
    }
}

/// A sharp outline built from four edge views, so dynamic colors follow light and dark mode.
class OutlineView: UIView {
    private let edges = (0..<4).map { _ in UIView() }
    private let fillHandle = UIView()
    private let thickness: CGFloat = 2

    var color: UIColor = .sheetsAccent {
        didSet {
            edges.forEach { $0.backgroundColor = color }
            fillHandle.backgroundColor = color
        }
    }

    var showsFillHandle: Bool = false {
        didSet { fillHandle.isHidden = !showsFillHandle }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = false
        edges.forEach {
            $0.backgroundColor = color
            addSubview($0)
        }
        fillHandle.backgroundColor = color
        fillHandle.layer.cornerRadius = 3
        fillHandle.layer.cornerCurve = .continuous
        fillHandle.layer.borderWidth = 1.5
        fillHandle.isHidden = true
        addSubview(fillHandle)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        edges[0].frame = CGRect(x: 0, y: 0, width: b.width, height: thickness)
        edges[1].frame = CGRect(x: 0, y: b.height - thickness, width: b.width, height: thickness)
        edges[2].frame = CGRect(x: 0, y: 0, width: thickness, height: b.height)
        edges[3].frame = CGRect(x: b.width - thickness, y: 0, width: thickness, height: b.height)

        let dot: CGFloat = 10
        fillHandle.frame = CGRect(
            x: b.maxX - dot / 2 - 1,
            y: b.maxY - dot / 2 - 1,
            width: dot,
            height: dot
        )
        fillHandle.layer.borderColor = UIColor.sheetsCard.resolvedColor(with: traitCollection).cgColor
    }
}

/// Dashed fill range outline + floating preview pill displayed while dragging the fill handle.
final class FillPreviewView: UIView {
    private let tintView = UIView()
    private let dashLayer = CAShapeLayer()
    private let pill = UIView()
    private let pillLabel = UILabel()
    private var previewText: String = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = false

        tintView.backgroundColor = UIColor.sheetsAccent.withAlphaComponent(0.06)
        addSubview(tintView)

        dashLayer.fillColor = UIColor.clear.cgColor
        dashLayer.lineWidth = 2
        dashLayer.lineDashPattern = [5, 3]
        layer.addSublayer(dashLayer)

        pill.backgroundColor = .sheetsAccent
        pill.layer.cornerRadius = 9
        pill.layer.cornerCurve = .continuous
        pill.layer.shadowColor = UIColor.black.cgColor
        pill.layer.shadowOpacity = 0.14
        pill.layer.shadowRadius = 6
        pill.layer.shadowOffset = CGSize(width: 0, height: 2)
        pill.isHidden = true
        addSubview(pill)

        pillLabel.font = .alloTabular(12, .semibold)
        pillLabel.textColor = .white
        pillLabel.textAlignment = .center
        pill.addSubview(pillLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(frame: CGRect, preview: String) {
        self.frame = frame
        self.previewText = preview
        pillLabel.text = preview
        pill.isHidden = preview.isEmpty
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        tintView.frame = bounds
        dashLayer.frame = bounds
        dashLayer.strokeColor = UIColor.sheetsAccent.resolvedColor(with: traitCollection).cgColor
        dashLayer.path = UIBezierPath(rect: bounds.insetBy(dx: 1, dy: 1)).cgPath

        guard !previewText.isEmpty else { return }
        let textSize = pillLabel.sizeThatFits(CGSize(width: 180, height: 22))
        let pillW = min(180, ceil(textSize.width) + 14)
        let pillH: CGFloat = 22
        pill.frame = CGRect(
            x: max(0, bounds.maxX - pillW),
            y: bounds.maxY + 6,
            width: pillW,
            height: pillH
        )
        pillLabel.frame = pill.bounds.insetBy(dx: 7, dy: 0)
    }
}

final class PeerMarkerView: OutlineView {
    private let tab = UIView()
    private let nameLabel = UILabel()
    var tabBelow = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        tab.layer.cornerRadius = 5
        tab.layer.cornerCurve = .continuous
        addSubview(tab)
        nameLabel.font = .allo(11.5, .semibold)
        nameLabel.textColor = .white
        tab.addSubview(nameLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(name: String, color: UIColor, tabBelow: Bool) {
        self.color = color
        self.tabBelow = tabBelow
        tab.backgroundColor = color
        nameLabel.text = name
        tab.layer.maskedCorners = tabBelow
            ? [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            : [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = ceil(nameLabel.sizeThatFits(CGSize(width: 200, height: GridMetrics.tabHeight)).width) + 14
        tab.frame = CGRect(
            x: 0,
            y: tabBelow ? bounds.height : -GridMetrics.tabHeight,
            width: width,
            height: GridMetrics.tabHeight
        )
        nameLabel.frame = tab.bounds.insetBy(dx: 7, dy: 0)
    }
}

private extension Optional where Wrapped == String {
    var isNilOrEmpty: Bool { self?.isEmpty ?? true }
}
