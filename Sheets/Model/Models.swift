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

    static func list(from share: CKShare) -> [Participant] {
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
                return Participant(
                    id: identity.userRecordID?.recordName ?? identity.lookupInfo?.emailAddress ?? name,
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
