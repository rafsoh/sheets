import CloudKit
import Foundation

struct CellKey: Hashable, Codable {
    var row: Int
    var col: Int

    var recordName: String { "r\(row)c\(col)" }

    var label: String { "\(CellKey.columnName(col))\(row + 1)" }

    init(row: Int, col: Int) {
        self.row = row
        self.col = col
    }

    init?(recordName: String) {
        guard recordName.hasPrefix("r"), let split = recordName.firstIndex(of: "c") else { return nil }
        guard let row = Int(recordName[recordName.index(after: recordName.startIndex)..<split]),
              let col = Int(recordName[recordName.index(after: split)...]) else { return nil }
        self.init(row: row, col: col)
    }

    static func columnName(_ index: Int) -> String {
        var n = index
        var name = ""
        repeat {
            name = String(UnicodeScalar(UInt8(65 + n % 26))) + name
            n = n / 26 - 1
        } while n >= 0
        return name
    }
}

enum Scope: String, Codable {
    case `private`
    case shared
}

struct Participant: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var isOwner: Bool
    var isCurrentUser: Bool
    var hasAccepted: Bool
    var canEdit: Bool?

    static func matching(_ participant: CKShare.Participant, id: String) -> Bool {
        let identity = participant.userIdentity
        return identity.userRecordID?.recordName == id || identity.lookupInfo?.emailAddress == id
    }

    /// `currentUserRecordName` replaces the placeholder name the owner's own device sees for itself, so ids (and colors) agree across devices.
    static func list(from share: CKShare, currentUserRecordName: String? = nil) -> [Participant] {
        share.participants
            .filter { $0.acceptanceStatus != .removed }
            .map { participant in
                let identity = participant.userIdentity
                let name = identity.nameComponents
                    .map { PersonNameComponentsFormatter.localizedString(from: $0, style: .default) }
                    .flatMap { $0.isEmpty ? nil : $0 }
                    ?? identity.lookupInfo?.emailAddress
                    ?? identity.lookupInfo?.phoneNumber
                    ?? "Someone"
                var id = identity.userRecordID?.recordName ?? identity.lookupInfo?.emailAddress ?? name
                if id == CKCurrentUserDefaultName, let currentUserRecordName {
                    id = currentUserRecordName
                }
                return Participant(
                    id: id,
                    name: name,
                    isOwner: participant.role == .owner,
                    isCurrentUser: participant == share.currentUserParticipant,
                    hasAccepted: participant.acceptanceStatus == .accepted,
                    canEdit: participant.permission == .readWrite
                )
            }
    }
}

struct Presence: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var cell: CellKey
    var typing: String?
    var updatedAt: Date

    var firstName: String { name.split(separator: " ").first.map(String.init) ?? name }
}

struct Sheet: Codable, Hashable, Identifiable {
    var zoneName: String
    var ownerName: String
    var scope: Scope
    var title: String
    var cells: [CellKey: String]
    var styles: [CellKey: CellStyle]
    var columnWidths: [Int: Double]
    var modifiedAt: Date
    var participants: [Participant]
    var presences: [String: Presence]

    var id: String { Sheet.id(for: zoneID) }
    var zoneID: CKRecordZone.ID { CKRecordZone.ID(zoneName: zoneName, ownerName: ownerName) }
    var displayTitle: String { title.isEmpty ? "Untitled" : title }
    var isShared: Bool { participants.count > 1 }
    var canEdit: Bool { scope == .private || (participants.first(where: \.isCurrentUser)?.canEdit ?? true) }
    var others: [Participant] { participants.filter { !$0.isCurrentUser && $0.hasAccepted } }
    var maxRow: Int { max(cells.keys.map(\.row).max() ?? -1, styles.keys.map(\.row).max() ?? -1) }
    var maxCol: Int { max(cells.keys.map(\.col).max() ?? -1, styles.keys.map(\.col).max() ?? -1) }

    func style(at key: CellKey) -> CellStyle { styles[key] ?? CellStyle() }

    func content(at key: CellKey) -> CellContent { CellContent(value: cells[key], style: styles[key]) }

    func displayText(at key: CellKey) -> String {
        CellFormatter.display(cells[key] ?? "", format: styles[key]?.format)
    }

    static func id(for zoneID: CKRecordZone.ID) -> String { "\(zoneID.ownerName)|\(zoneID.zoneName)" }

    static func empty(zoneID: CKRecordZone.ID, scope: Scope) -> Sheet {
        Sheet(
            zoneName: zoneID.zoneName,
            ownerName: zoneID.ownerName,
            scope: scope,
            title: "",
            cells: [:],
            styles: [:],
            columnWidths: [:],
            modifiedAt: .distantPast,
            participants: [],
            presences: [:]
        )
    }
}

extension Sheet {
    private enum CodingKeys: String, CodingKey {
        case zoneName, ownerName, scope, title, cells, styles, columnWidths, modifiedAt, participants, presences
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            zoneName: try container.decode(String.self, forKey: .zoneName),
            ownerName: try container.decode(String.self, forKey: .ownerName),
            scope: try container.decode(Scope.self, forKey: .scope),
            title: try container.decode(String.self, forKey: .title),
            cells: try container.decode([CellKey: String].self, forKey: .cells),
            styles: try container.decodeIfPresent([CellKey: CellStyle].self, forKey: .styles) ?? [:],
            columnWidths: try container.decodeIfPresent([Int: Double].self, forKey: .columnWidths) ?? [:],
            modifiedAt: try container.decode(Date.self, forKey: .modifiedAt),
            participants: try container.decode([Participant].self, forKey: .participants),
            presences: try container.decodeIfPresent([String: Presence].self, forKey: .presences) ?? [:]
        )
    }
}

/// What one cell holds. Nil fields mean empty text and the default style, which is how cells are stored.
struct CellContent: Hashable {
    var value: String?
    var style: CellStyle?

    static let empty = CellContent()

    var normalized: CellContent {
        CellContent(
            value: (value?.isEmpty ?? true) ? nil : value,
            style: (style?.isDefault ?? true) ? nil : style
        )
    }

    var isEmpty: Bool { normalized == .empty }
}

/// A set of changes to one sheet, which is also what undo and redo replay.
struct SheetEdit: Equatable {
    var cells: [CellKey: CellContent] = [:]
    /// Replaces every custom column width when set.
    var columnWidths: [Int: Double]?

    var isEmpty: Bool { cells.isEmpty && columnWidths == nil }
}

/// The selected cells: a range, whole rows, whole columns or everything, plus the active cell that the editor bar edits.
struct GridSelection: Hashable {
    var active: CellKey
    /// Nil selects every row, which is how whole columns are selected.
    var rows: ClosedRange<Int>?
    /// Nil selects every column, which is how whole rows are selected.
    var cols: ClosedRange<Int>?

    static func cell(_ key: CellKey) -> GridSelection {
        GridSelection(active: key, rows: key.row...key.row, cols: key.col...key.col)
    }

    static func range(_ a: CellKey, _ b: CellKey, active: CellKey? = nil) -> GridSelection {
        GridSelection(
            active: active ?? a,
            rows: min(a.row, b.row)...max(a.row, b.row),
            cols: min(a.col, b.col)...max(a.col, b.col)
        )
    }

    static func range(rows: ClosedRange<Int>, cols: ClosedRange<Int>, active: CellKey) -> GridSelection {
        GridSelection(active: active, rows: rows, cols: cols)
    }

    static func wholeColumns(_ a: Int, _ b: Int) -> GridSelection {
        GridSelection(active: CellKey(row: 0, col: min(a, b)), rows: nil, cols: min(a, b)...max(a, b))
    }

    static func wholeRows(_ a: Int, _ b: Int) -> GridSelection {
        GridSelection(active: CellKey(row: min(a, b), col: 0), rows: min(a, b)...max(a, b), cols: nil)
    }

    static let all = GridSelection(active: CellKey(row: 0, col: 0), rows: nil, cols: nil)

    var isSingleCell: Bool { rows?.count == 1 && cols?.count == 1 }
    var isWholeColumns: Bool { rows == nil && cols != nil }
    var isWholeRows: Bool { cols == nil && rows != nil }
    var isAll: Bool { rows == nil && cols == nil }
    /// A bounded block of cells rather than whole rows or columns.
    var isRange: Bool { rows != nil && cols != nil }
    var topLeft: CellKey { CellKey(row: rows?.lowerBound ?? 0, col: cols?.lowerBound ?? 0) }

    func contains(_ key: CellKey) -> Bool {
        containsRow(key.row) && containsColumn(key.col)
    }

    func containsRow(_ row: Int) -> Bool { rows?.contains(row) ?? true }
    func containsColumn(_ col: Int) -> Bool { cols?.contains(col) ?? true }

    var label: String {
        switch (rows, cols) {
        case let (rows?, cols?):
            if rows.count == 1, cols.count == 1 { return active.label }
            return "\(CellKey(row: rows.lowerBound, col: cols.lowerBound).label):\(CellKey(row: rows.upperBound, col: cols.upperBound).label)"
        case (nil, let cols?):
            return "\(CellKey.columnName(cols.lowerBound)):\(CellKey.columnName(cols.upperBound))"
        case (let rows?, nil):
            return "\(rows.lowerBound + 1):\(rows.upperBound + 1)"
        case (nil, nil):
            return "All"
        }
    }
}

extension Sheet {
    /// Cells inside the selection that hold a value or a style.
    func occupiedKeys(in selection: GridSelection) -> [CellKey] {
        Set(cells.keys).union(styles.keys).filter(selection.contains).sorted { ($0.row, $0.col) < ($1.row, $1.col) }
    }

    /// The block a selection covers, with whole rows or columns cut down to the part in use.
    func bounds(of selection: GridSelection) -> (rows: ClosedRange<Int>, cols: ClosedRange<Int>) {
        let occupied = selection.isRange ? [] : occupiedKeys(in: selection)
        let rows = selection.rows ?? 0...max(0, occupied.map(\.row).max() ?? 0)
        let cols = selection.cols ?? 0...max(0, occupied.map(\.col).max() ?? 0)
        return (rows, cols)
    }

    /// The cells a style change applies to: every cell of a block, or the occupied cells of whole rows and columns.
    func styleTargets(in selection: GridSelection) -> [CellKey] {
        guard let rows = selection.rows, let cols = selection.cols else { return occupiedKeys(in: selection) }
        return rows.flatMap { row in cols.map { CellKey(row: row, col: $0) } }
    }

    /// The selection's contents as a grid, for copying.
    func grid(of selection: GridSelection) -> [[CellContent]] {
        let area = bounds(of: selection)
        return area.rows.map { row in
            area.cols.map { content(at: CellKey(row: row, col: $0)) }
        }
    }

    // MARK: Rows and columns

    func insertingRows(at index: Int, count: Int) -> SheetEdit {
        SheetEdit(cells: remapped { key in key.row >= index ? CellKey(row: key.row + count, col: key.col) : key })
    }

    func deletingRows(_ range: ClosedRange<Int>) -> SheetEdit {
        SheetEdit(cells: remapped { key in
            if range.contains(key.row) { return nil }
            return key.row > range.upperBound ? CellKey(row: key.row - range.count, col: key.col) : key
        })
    }

    func insertingColumns(at index: Int, count: Int) -> SheetEdit {
        var widths: [Int: Double] = [:]
        for (col, width) in columnWidths { widths[col >= index ? col + count : col] = width }
        return SheetEdit(
            cells: remapped { key in key.col >= index ? CellKey(row: key.row, col: key.col + count) : key },
            columnWidths: widths == columnWidths ? nil : widths
        )
    }

    func deletingColumns(_ range: ClosedRange<Int>) -> SheetEdit {
        var widths: [Int: Double] = [:]
        for (col, width) in columnWidths where !range.contains(col) {
            widths[col > range.upperBound ? col - range.count : col] = width
        }
        return SheetEdit(
            cells: remapped { key in
                if range.contains(key.col) { return nil }
                return key.col > range.upperBound ? CellKey(row: key.row, col: key.col - range.count) : key
            },
            columnWidths: widths == columnWidths ? nil : widths
        )
    }

    /// Moves every occupied cell to the key `transform` gives it, or clears it when that is nil.
    private func remapped(_ transform: (CellKey) -> CellKey?) -> [CellKey: CellContent] {
        var vacated: [CellKey: CellContent] = [:]
        var moved: [CellKey: CellContent] = [:]
        for key in Set(cells.keys).union(styles.keys) {
            let target = transform(key)
            guard target != key else { continue }
            vacated[key] = .empty
            if let target { moved[target] = content(at: key) }
        }
        return vacated.merging(moved) { _, new in new }
    }
}
