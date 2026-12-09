import Foundation
import UIKit

enum CellFormatKind: String, Codable, CaseIterable, Identifiable {
    case text
    case number
    case currency
    case percent
    case date

    var id: String { rawValue }

    var title: String {
        switch self {
        case .text: "Text"
        case .number: "Number"
        case .currency: "Currency"
        case .percent: "Percent"
        case .date: "Date"
        }
    }

    var keyboardType: UIKeyboardType {
        switch self {
        case .text: .default
        case .number, .currency, .percent, .date: .numbersAndPunctuation
        }
    }
}

struct CellStyle: Codable, Hashable {
    var bold = false
    var italic = false
    var strikethrough = false
    var format: CellFormatKind?

    var isDefault: Bool { self == CellStyle() }
}

enum CellFormatter {
    private static let decimal: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 6
        return formatter
    }()

    private static let currency: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        return formatter
    }()

    private static let dateParsers: [DateFormatter] = ["yyyy-MM-dd", "M/d/yyyy", "M/d/yy", "MMM d, yyyy", "MMM d yyyy", "d MMM yyyy", "MMM d", "M/d"].map {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = $0
        return formatter
    }

    private static let dateDisplay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    static func number(from raw: String) -> Double? {
        let cleaned = raw.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "$€£¥%+ "))
        return cleaned.isEmpty ? nil : Double(cleaned)
    }

    static func date(from raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        for parser in dateParsers {
            guard var date = parser.date(from: trimmed) else { continue }
            if !parser.dateFormat.contains("y") {
                let calendar = Calendar.current
                var parts = calendar.dateComponents([.month, .day], from: date)
                parts.year = calendar.component(.year, from: .now)
                date = calendar.date(from: parts) ?? date
            }
            return date
        }
        return nil
    }

    static func display(_ raw: String, format: CellFormatKind?) -> String {
        guard !raw.isEmpty, let format else { return raw }
        switch format {
        case .text:
            return raw
        case .number:
            return number(from: raw).flatMap { decimal.string(from: NSNumber(value: $0)) } ?? raw
        case .currency:
            return number(from: raw).flatMap { currency.string(from: NSNumber(value: $0)) } ?? raw
        case .percent:
            return number(from: raw).flatMap { decimal.string(from: NSNumber(value: $0)) }.map { "\($0)%" } ?? raw
        case .date:
            return date(from: raw).map { dateDisplay.string(from: $0) } ?? raw
        }
    }

    static func isTrailing(_ raw: String, format: CellFormatKind?) -> Bool {
        switch format {
        case .text, .date: false
        case .number, .currency, .percent: true
        case nil: number(from: raw) != nil
        }
    }
}
