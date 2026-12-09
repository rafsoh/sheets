import Foundation

/// Excel-style autofill series generator matching rafaelsoh.com's single-cell fill rules:
/// - Dates (e.g. "Apr 3", "2026-04-03", "4/3/2026") increment by 1 day preserving format.
/// - Weekdays & months ("Mon", "Monday", "Jan", "January") cycle preserving capitalization.
/// - Quarters ("Q1"..."Q4") cycle mod 4 preserving prefix/case.
/// - Text with trailing numbers or ordinals ("Day 1", "Item 01", "1st", "§1") increment preserving padding/ordinals.
/// - Plain numbers and general text copy verbatim.
enum CellAutoFill {
    static func values(from source: String, count: Int, forward: Bool) -> [String] {
        guard count > 0 else { return [] }
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Array(repeating: "", count: count) }

        let dir = forward ? 1 : -1

        // 1. Cyclic lists (weekdays, months)
        if let listValues = fillCyclicList(trimmed, count: count, dir: dir) {
            return listValues
        }

        // 2. Quarters (Q1..Q4, Qtr 1..Qtr 4)
        if let quarterValues = fillQuarter(trimmed, count: count, dir: dir) {
            return quarterValues
        }

        // 3. Dates ("Apr 3", "April 3", "Apr 3, 2026", "2026-04-03", "4/3/2026", "4/3")
        if let dateValues = fillDate(trimmed, count: count, dir: dir) {
            return dateValues
        }

        // 4. Plain numbers copy verbatim (standard Excel single-cell drag)
        if isPlainNumber(trimmed) {
            return Array(repeating: source, count: count)
        }

        // 5. Text with trailing number or ordinal ("Day 1", "Item 01", "1st", "§1")
        if let textNumValues = fillTextNumber(trimmed, count: count, dir: dir) {
            return textNumValues
        }

        // 6. Default: copy verbatim
        return Array(repeating: source, count: count)
    }

    // MARK: - Cyclic Lists

    private static let cyclicLists: [[String]] = [
        ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"],
        ["mon", "tue", "wed", "thu", "fri", "sat", "sun"],
        ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"],
        ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"],
    ]

    private static func fillCyclicList(_ text: String, count: Int, dir: Int) -> [String]? {
        let lower = text.lowercased()
        for list in cyclicLists {
            if let index = list.firstIndex(of: lower) {
                let style = capitalizationStyle(of: text)
                let len = list.count
                return (1...count).map { step in
                    let next = ((index + dir * step) % len + len) % len
                    return applyCapitalization(list[next], style: style)
                }
            }
        }
        return nil
    }

    // MARK: - Quarters

    private static func fillQuarter(_ text: String, count: Int, dir: Int) -> [String]? {
        let pattern = #"^(Q|q|Qtr\.?\s*|Quarter\s*)([1-4])$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let preRange = Range(match.range(at: 1), in: text),
              let numRange = Range(match.range(at: 2), in: text),
              let q = Int(text[numRange]) else { return nil }
        let prefix = String(text[preRange])
        let base = q - 1
        return (1...count).map { step in
            let next = ((base + dir * step) % 4 + 4) % 4
            return "\(prefix)\(next + 1)"
        }
    }

    // MARK: - Dates

    private static let dateFormats: [String] = [
        "yyyy-MM-dd",
        "MMM d, yyyy",
        "MMMM d, yyyy",
        "MMM d",
        "MMMM d",
        "d MMM yyyy",
        "d MMM",
        "M/d/yyyy",
        "M/d/yy",
        "M/d",
    ]

    private static func fillDate(_ text: String, count: Int, dir: Int) -> [String]? {
        let calendar = Calendar(identifier: .gregorian)
        for format in dateFormats {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = calendar
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            formatter.isLenient = false
            // Default year so leap-day / month lengths behave sensibly for yearless dates like "Apr 3".
            formatter.defaultDate = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1))
            if let date = formatter.date(from: text) {
                // Verify round-trip loosely (case-insensitive) to avoid false positives on non-dates.
                let roundTrip = formatter.string(from: date)
                guard roundTrip.lowercased() == text.lowercased() else { continue }
                return (1...count).map { step in
                    guard let nextDate = calendar.date(byAdding: .day, value: dir * step, to: date) else { return text }
                    return formatter.string(from: nextDate)
                }
            }
        }
        return nil
    }

    // MARK: - Plain Numbers & Text+Number

    private static func isPlainNumber(_ text: String) -> Bool {
        let cleaned = text
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: "€", with: "")
            .replacingOccurrences(of: "£", with: "")
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "%", with: "")
            .trimmingCharacters(in: .whitespaces)
        return Double(cleaned) != nil
    }

    private static func fillTextNumber(_ text: String, count: Int, dir: Int) -> [String]? {
        // Matches optional prefix + digits + optional ordinal suffix (st/nd/rd/th) + optional trailing text
        // (e.g. "Day 1", "Item 01", "§1", "1st", "2nd place", "Week 3 (A)")
        let pattern = #"^(.*?)(\d+)(st|nd|rd|th)?(\D*)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let preRange = Range(match.range(at: 1), in: text),
              let numRange = Range(match.range(at: 2), in: text),
              let postRange = Range(match.range(at: 4), in: text),
              let number = Int(text[numRange]) else { return nil }

        let prefix = String(text[preRange])
        let numText = String(text[numRange])
        let post = String(text[postRange])
        let ordinalText = Range(match.range(at: 3), in: text).map { String(text[$0]) }

        // Require either a prefix, an ordinal, or a suffix so pure numbers aren't caught here.
        guard !prefix.isEmpty || ordinalText != nil || !post.isEmpty else { return nil }

        // If an ordinal was matched, make sure it matches the number (e.g. 1st, 2nd, 3rd, 4th) so "5th" matches but "10ms" doesn't.
        if let ord = ordinalText, ord.lowercased() != ordinalSuffix(for: number) {
            return nil
        }

        let zeroPadWidth = numText.hasPrefix("0") && numText.count > 1 ? numText.count : 0
        let ordStyle = ordinalText.map(capitalizationStyle(of:))

        return (1...count).map { step in
            let nextVal = max(0, number + dir * step)
            let formattedNum = zeroPadWidth > 0
                ? String(format: "%0\(zeroPadWidth)d", nextVal)
                : "\(nextVal)"
            let ord = ordStyle.map { applyCapitalization(ordinalSuffix(for: nextVal), style: $0) } ?? ""
            return "\(prefix)\(formattedNum)\(ord)\(post)"
        }
    }

    private static func ordinalSuffix(for n: Int) -> String {
        let mod100 = abs(n) % 100
        if (11...13).contains(mod100) { return "th" }
        switch abs(n) % 10 {
        case 1: return "st"
        case 2: return "nd"
        case 3: return "rd"
        default: return "th"
        }
    }

    private enum CapStyle { case lower, upper, title }

    private static func capitalizationStyle(of text: String) -> CapStyle {
        if text == text.uppercased(), text != text.lowercased() { return .upper }
        if text == text.lowercased() { return .lower }
        return .title
    }

    private static func applyCapitalization(_ word: String, style: CapStyle) -> String {
        switch style {
        case .lower: return word.lowercased()
        case .upper: return word.uppercased()
        case .title: return word.prefix(1).uppercased() + word.dropFirst().lowercased()
        }
    }
}
