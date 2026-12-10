import CloudKit
import Foundation

/// Launch with `-screenshot home|grid|together|prompt|share|dark|settings|settings-thanks` to show sample data
/// instead of CloudKit. `scripts/appstore-screenshots/capture.sh` uses these screens.
enum ScreenshotScreen: String {
    case home, grid, together, prompt, share, dark, settings
    case settingsThanks = "settings-thanks"
}

enum ScreenshotMode {
    static let screen: ScreenshotScreen? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-screenshot"), index + 1 < arguments.count else { return nil }
        return ScreenshotScreen(rawValue: arguments[index + 1])
    }()

    static var isActive: Bool { screen != nil }

    /// Prefilled on the empty sheet so the prompt capsule shows its send button, without the keyboard.
    static var promptText: String {
        screen == .prompt ? "A weekend trip budget" : ""
    }

    static var showsShare: Bool { screen == .share }

    /// Opens Settings over the home screen. The tip jar shows sample prices, because StoreKit has no products here.
    static var showsSettings: Bool { screen == .settings || screen == .settingsThanks }

    static var showsTipThanks: Bool { screen == .settingsThanks }

    /// One selected cell, so the editor bar and format control are on screen.
    static var initialSelection: GridSelection? {
        guard screen == .grid else { return nil }
        return .cell(CellKey(row: 2, col: 0))
    }

    static var sheetToOpen: String? {
        switch screen {
        case .grid, .share, .dark:
            return ScreenshotLibrary.lisbonID
        case .together:
            return ScreenshotLibrary.sprintID
        case .prompt:
            return ScreenshotLibrary.promptID
        case .home, .settings, .settingsThanks, nil:
            return nil
        }
    }
}

enum ScreenshotLibrary {
    static let lisbonID = id("screenshot-lisbon")
    static let sprintID = id("screenshot-sprint")
    static let promptID = id("screenshot-prompt")

    static func sheets(for screen: ScreenshotScreen) -> [String: Sheet] {
        var library = [lisbon(), march(), sprint(), reading(), packing(), workouts()]
        if screen == .prompt {
            library.append(blank())
        }
        return Dictionary(uniqueKeysWithValues: library.map { ($0.id, $0) })
    }

    private static func id(_ zone: String) -> String {
        Sheet.id(for: CKRecordZone.ID(zoneName: zone, ownerName: CKCurrentUserDefaultName))
    }

    private static func ago(_ hours: Double) -> Date {
        Date(timeIntervalSinceNow: -hours * 3600)
    }

    private static func person(_ identifier: String, _ name: String, owner: Bool = false, you: Bool = false, accepted: Bool = true, edit: Bool = true) -> Participant {
        Participant(id: identifier, name: name, isOwner: owner, isCurrentUser: you, hasAccepted: accepted, canEdit: edit)
    }

    private static let rafael = person("rafael", "Rafael", owner: true, you: true)
    private static let maya = person("maya-chen", "Maya Chen")
    private static let jon = person("jon-park", "Jon Park", edit: false)
    private static let priya = person("priya-shah", "Priya Shah")

    private static func lisbon() -> Sheet {
        var sheet = Sheet.empty(zoneID: zone("screenshot-lisbon"), scope: .private)
        sheet.title = "Weekend in Lisbon"
        sheet.modifiedAt = ago(1)
        sheet.participants = [rafael, maya, jon, person("priya-shah", "Priya Shah", accepted: false)]
        sheet.columnWidths = [0: 148, 1: 108, 2: 120]
        fill(&sheet, [
            line(0, "Place", "Cost", "Category", bold: true),
            line(1, "Flight", "640", "Travel", format: .currency),
            line(2, "Alfama inn", "420", "Stay", format: .currency),
            line(3, "Market hall", "86", "Food", format: .currency),
            line(4, "Tram 28", "12", "Transit", format: .currency),
            line(5, "Tile museum", "15", "Tickets", strike: true, format: .currency),
            line(6, "Pasteis", "9", "Treat", italic: true, format: .currency),
            line(7, "River cruise", "35", "Tickets", format: .currency),
            line(8, "Total", "1202", bold: true, format: .currency),
        ])
        return sheet
    }

    private static func march() -> Sheet {
        var sheet = Sheet.empty(zoneID: zone("screenshot-march"), scope: .private)
        sheet.title = "March budget"
        sheet.modifiedAt = ago(5)
        sheet.participants = [rafael]
        fill(&sheet, [
            line(0, "Item", "Amount", bold: true),
            line(1, "Rent", "2200", format: .currency),
            line(2, "Groceries", "480", format: .currency),
            line(3, "Utilities", "140", format: .currency),
            line(4, "Transit", "90", format: .currency),
            line(5, "Dining", "220", format: .currency),
        ])
        return sheet
    }

    private static func sprint() -> Sheet {
        var sheet = Sheet.empty(zoneID: zone("screenshot-sprint"), scope: .private)
        sheet.title = "Sprint"
        sheet.modifiedAt = ago(8)
        sheet.participants = [rafael, maya, jon, priya]
        sheet.columnWidths = [0: 148, 1: 108, 2: 120]
        fill(&sheet, [
            line(0, "Task", "Owner", "Status", bold: true),
            line(1, "Sharing", "Maya", "Review"),
            line(2, "Dark mode", "Jon", "Done"),
            line(3, "CSV export", "Priya", "Next"),
            line(4, "Fill down", "Maya", "Done"),
            line(5, "New sheet", "Rafael", "Done"),
        ])
        let fresh = Date(timeIntervalSinceNow: 60 * 30)
        sheet.presences = [
            "maya-chen": Presence(id: "maya-chen", name: "Maya Chen", cell: CellKey(row: 1, col: 2), typing: "Reviewing", updatedAt: fresh),
            "jon-park": Presence(id: "jon-park", name: "Jon Park", cell: CellKey(row: 2, col: 1), typing: nil, updatedAt: fresh),
        ]
        return sheet
    }

    private static func reading() -> Sheet {
        var sheet = Sheet.empty(zoneID: zone("screenshot-reading"), scope: .private)
        sheet.title = "Reading list"
        sheet.modifiedAt = ago(20)
        sheet.participants = [rafael]
        fill(&sheet, [
            line(0, "Book", "Author", bold: true),
            line(1, "Piranesi", "Clarke"),
            line(2, "Circe", "Miller"),
            line(3, "Exhalation", "Chiang"),
            line(4, "The Left Hand", "Le Guin"),
            line(5, "Kindred", "Butler"),
        ])
        return sheet
    }

    private static func packing() -> Sheet {
        var sheet = Sheet.empty(zoneID: zone("screenshot-packing"), scope: .private)
        sheet.title = "Packing"
        sheet.modifiedAt = ago(30)
        sheet.participants = [rafael]
        fill(&sheet, [
            line(0, "Item", "Bag", bold: true),
            line(1, "Passport", "Carry-on"),
            line(2, "Charger", "Tech"),
            line(3, "Sweater", "Checked"),
            line(4, "Notebook", "Carry-on"),
            line(5, "Toiletries", "Checked"),
        ])
        return sheet
    }

    private static func workouts() -> Sheet {
        var sheet = Sheet.empty(zoneID: zone("screenshot-workouts"), scope: .private)
        sheet.title = "Workouts"
        sheet.modifiedAt = ago(48)
        sheet.participants = [rafael]
        fill(&sheet, [
            line(0, "Day", "Distance", bold: true),
            line(1, "Monday", "5.2"),
            line(2, "Wednesday", "8.0"),
            line(3, "Friday", "3.4"),
            line(4, "Sunday", "12.0"),
        ])
        return sheet
    }

    private static func blank() -> Sheet {
        var sheet = Sheet.empty(zoneID: zone("screenshot-prompt"), scope: .private)
        sheet.modifiedAt = ago(0.1)
        sheet.participants = [rafael]
        return sheet
    }

    private static func zone(_ name: String) -> CKRecordZone.ID {
        CKRecordZone.ID(zoneName: name, ownerName: CKCurrentUserDefaultName)
    }

    private struct Row {
        var values: [String]
        var bold = false
        var italic = false
        var strike = false
        var currencyColumn: Int?
    }

    private static func line(_ row: Int, _ values: String..., bold: Bool = false, italic: Bool = false, strike: Bool = false, format: CellFormatKind? = nil) -> (Int, Row) {
        (row, Row(values: values, bold: bold, italic: italic, strike: strike, currencyColumn: format == .currency ? 1 : nil))
    }

    private static func fill(_ sheet: inout Sheet, _ rows: [(Int, Row)]) {
        for (row, line) in rows {
            for (col, value) in line.values.enumerated() where !value.isEmpty || line.bold {
                let key = CellKey(row: row, col: col)
                if !value.isEmpty { sheet.cells[key] = value }
                let currency = line.currencyColumn == col
                let style = CellStyle(
                    bold: line.bold,
                    italic: line.italic && col == 0,
                    strikethrough: line.strike,
                    format: currency ? .currency : nil
                )
                if !style.isDefault { sheet.styles[key] = style }
            }
        }
    }
}
