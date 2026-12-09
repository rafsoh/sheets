import Foundation

enum FillMode: String, Hashable {
    /// Extends the pattern the source cells form (1, 2 → 3, 4; Mon → Tue; Q4 2026 → Q1 2027).
    case series
    /// Repeats the source cells as they are.
    case copy
}

enum FillDirection: Hashable {
    case down, up, right, left

    var isVertical: Bool { self == .down || self == .up }
    var isForward: Bool { self == .down || self == .right }
}

/// A drag of the fill handle: the source range, the direction it was dragged, and how many rows or columns it covers.
struct FillRequest: Hashable {
    var rows: ClosedRange<Int>
    var cols: ClosedRange<Int>
    var direction: FillDirection
    var count: Int
    var mode: FillMode = .series

    var targetRows: ClosedRange<Int> {
        switch direction {
        case .down: (rows.upperBound + 1)...(rows.upperBound + count)
        case .up: (rows.lowerBound - count)...(rows.lowerBound - 1)
        case .left, .right: rows
        }
    }

    var targetCols: ClosedRange<Int> {
        switch direction {
        case .right: (cols.upperBound + 1)...(cols.upperBound + count)
        case .left: (cols.lowerBound - count)...(cols.lowerBound - 1)
        case .down, .up: cols
        }
    }

    /// The source and the filled cells together, which become the selection once the fill lands.
    var resultRows: ClosedRange<Int> { min(rows.lowerBound, targetRows.lowerBound)...max(rows.upperBound, targetRows.upperBound) }
    var resultCols: ClosedRange<Int> { min(cols.lowerBound, targetCols.lowerBound)...max(cols.upperBound, targetCols.upperBound) }

    /// Columns when filling vertically, rows when filling horizontally: each line extends independently.
    var lines: ClosedRange<Int> { direction.isVertical ? cols : rows }

    /// The source cells of one line in grid order (top to bottom, or leading to trailing).
    func sourceKeys(line: Int) -> [CellKey] {
        direction.isVertical
            ? rows.map { CellKey(row: $0, col: line) }
            : cols.map { CellKey(row: line, col: $0) }
    }

    /// The target cells of one line, nearest to the source first.
    func targetKeys(line: Int) -> [CellKey] {
        (1...count).map { step in
            switch direction {
            case .down: CellKey(row: rows.upperBound + step, col: line)
            case .up: CellKey(row: rows.lowerBound - step, col: line)
            case .right: CellKey(row: line, col: cols.upperBound + step)
            case .left: CellKey(row: line, col: cols.lowerBound - step)
            }
        }
    }
}

/// Spreadsheet-style autofill, matching what Numbers, Excel and Google Sheets do when the fill handle is dragged:
/// - Numbers: a single number counts up by 1 ("7" → 8, 9; "$1,000" → $1,001; "1.5" → 2.5; "007" → 008).
///   Two or more continue their step (2, 4 → 6, 8), or their linear trend when the steps are uneven.
/// - Dates, months and times step by a day, a month or an hour, or by the step the sources show, keeping their format.
/// - Weekdays and months ("Mon", "March") cycle, keeping their capitalization.
/// - Quarters ("Q1", "Qtr 3", "Q4 2026" → "Q1 2027") cycle, rolling the year.
/// - Text with a number ("Item 1", "Week 01", "1st", "Room 4B") counts up, keeping padding and ordinals.
/// - Anything else, and any mix the rules above don't cover, repeats the source cells in order.
/// Filling up or to the left runs every series backwards.
enum CellAutoFill {
    /// Values for `count` cells beyond `sources` (given in grid order). Forward means down or to the right.
    /// Backward results are ordered nearest to the sources first.
    static func values(from sources: [String], count: Int, forward: Bool, mode: FillMode = .series) -> [String] {
        guard count > 0 else { return [] }
        guard !sources.isEmpty else { return Array(repeating: "", count: count) }
        let positions = (0..<count).map { forward ? sources.count + $0 : -1 - $0 }
        if mode == .series, let series = series(for: sources) {
            return positions.map(series)
        }
        return positions.map { sources[wrap($0, sources.count)] }
    }

    /// The contents a fill writes, keyed by target cell. Styles repeat from the source cells in order.
    static func plan(_ request: FillRequest, cells: [CellKey: String], styles: [CellKey: CellStyle]) -> [CellKey: CellContent] {
        var result: [CellKey: CellContent] = [:]
        let forward = request.direction.isForward
        for line in request.lines {
            let sources = request.sourceKeys(line: line)
            let targets = request.targetKeys(line: line)
            let generated = values(from: sources.map { cells[$0] ?? "" }, count: targets.count, forward: forward, mode: request.mode)
            for (index, (target, value)) in zip(targets, generated).enumerated() {
                let position = forward ? sources.count + index : -1 - index
                let styleSource = sources[wrap(position, sources.count)]
                result[target] = CellContent(value: value, style: styles[styleSource]).normalized
            }
        }
        return result
    }

    /// The value the fill would write into the farthest target of one line, for the live preview.
    static func preview(_ request: FillRequest, line: Int, cells: [CellKey: String]) -> String {
        let sources = request.sourceKeys(line: line).map { cells[$0] ?? "" }
        return values(from: sources, count: request.count, forward: request.direction.isForward, mode: request.mode).last ?? ""
    }

    private static func wrap(_ position: Int, _ count: Int) -> Int {
        ((position % count) + count) % count
    }

    // MARK: - Series detection

    /// A function from position (0 is the first source) to the value at that position, or nil when the sources form no series.
    private static func series(for raw: [String]) -> ((Int) -> String)? {
        let sources = raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard sources.allSatisfy({ !$0.isEmpty }) else { return nil }
        return cyclicSeries(sources)
            ?? quarterSeries(sources)
            ?? dateSeries(sources)
            ?? numberSeries(sources)
    }

    // MARK: Weekdays and months

    private static let cyclicLists: [[String]] = [
        ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"],
        ["mon", "tue", "wed", "thu", "fri", "sat", "sun"],
        ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"],
        ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"],
    ]

    private static func cyclicSeries(_ sources: [String]) -> ((Int) -> String)? {
        let lowered = sources.map { $0.lowercased() }
        for list in cyclicLists {
            let indices = lowered.compactMap { list.firstIndex(of: $0) }
            guard indices.count == sources.count, let step = constantStep(indices, modulo: list.count) else { continue }
            let style = capitalizationStyle(of: sources[0])
            let first = indices[0]
            return { position in
                applyCapitalization(list[wrap(first + step * position, list.count)], style: style)
            }
        }
        return nil
    }

    // MARK: Quarters

    private struct Quarter {
        var prefix: String
        var quarter: Int
        var separator: String
        var year: Int?

        /// Quarters counted from year zero, so steps roll the year over.
        var ordinal: Int { (year ?? 0) * 4 + quarter - 1 }
    }

    private static let quarterPattern = try? NSRegularExpression(
        pattern: #"^(Q|Qtr\.?\s*|Quarter\s*)([1-4])(?:(\s+|\s*[-/]\s*|')(\d{2}|\d{4}))?$"#,
        options: [.caseInsensitive]
    )

    private static func parseQuarter(_ text: String) -> Quarter? {
        guard let regex = quarterPattern,
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let prefix = substring(text, match.range(at: 1)),
              let quarter = substring(text, match.range(at: 2)).flatMap({ Int($0) }) else { return nil }
        let year = substring(text, match.range(at: 4)).flatMap { Int($0) }
        return Quarter(prefix: prefix, quarter: quarter, separator: substring(text, match.range(at: 3)) ?? "", year: year)
    }

    private static func quarterSeries(_ sources: [String]) -> ((Int) -> String)? {
        let quarters = sources.compactMap(parseQuarter)
        guard quarters.count == sources.count, let first = quarters.first else { return nil }
        let hasYear = first.year != nil
        guard quarters.allSatisfy({ ($0.year != nil) == hasYear && $0.prefix.lowercased() == first.prefix.lowercased() }) else { return nil }
        let ordinals = quarters.map(\.ordinal)
        guard let step = hasYear ? constantStep(ordinals) : constantStep(ordinals, modulo: 4) else { return nil }
        let twoDigitYear = hasYear && sources[0].reversed().prefix(while: { $0.isNumber }).count == 2
        return { position in
            let ordinal = first.ordinal + step * position
            let quarter = wrap(ordinal, 4) + 1
            guard hasYear else { return "\(first.prefix)\(quarter)" }
            let year = Int((Double(ordinal) / 4).rounded(.down))
            let yearText = twoDigitYear ? String(format: "%02d", wrap(year, 100)) : "\(year)"
            return "\(first.prefix)\(quarter)\(first.separator)\(yearText)"
        }
    }

    // MARK: Dates, months and times

    private enum DateUnit {
        case day, month, minute

        var component: Calendar.Component {
            switch self {
            case .day: .day
            case .month: .month
            case .minute: .minute
            }
        }

        /// The step a single source takes: a day, a month, or an hour.
        var defaultStep: Int { self == .minute ? 60 : 1 }
    }

    private static let dateFormats: [(format: String, unit: DateUnit)] = [
        ("yyyy-MM-dd", .day),
        ("MMM d, yyyy", .day),
        ("MMMM d, yyyy", .day),
        ("MMM d", .day),
        ("MMMM d", .day),
        ("d MMM yyyy", .day),
        ("d MMMM yyyy", .day),
        ("d MMM", .day),
        ("M/d/yyyy", .day),
        ("MM/dd/yyyy", .day),
        ("M/d/yy", .day),
        ("M/d", .day),
        ("yyyy-MM", .month),
        ("MMM yyyy", .month),
        ("MMMM yyyy", .month),
        ("MMM-yy", .month),
        ("h:mm a", .minute),
        ("h:mma", .minute),
        ("h a", .minute),
        ("ha", .minute),
        ("H:mm", .minute),
        ("HH:mm", .minute),
    ]

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }()

    private static let dateFormatters: [(formatter: DateFormatter, unit: DateUnit)] = dateFormats.map { entry in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = entry.format
        formatter.isLenient = false
        // A leap year default keeps "Feb 29" valid for yearless dates.
        formatter.defaultDate = calendar.date(from: DateComponents(year: 2028, month: 1, day: 1))
        return (formatter, entry.unit)
    }

    private static func dateSeries(_ sources: [String]) -> ((Int) -> String)? {
        for (formatter, unit) in dateFormatters {
            var dates: [Date] = []
            for source in sources {
                // Round-trip so that numbers and stray text never read as dates.
                guard let date = formatter.date(from: source),
                      formatter.string(from: date).lowercased() == source.lowercased() else { break }
                dates.append(date)
            }
            guard dates.count == sources.count, let first = dates.first else { continue }

            let component: Calendar.Component
            let step: Int
            if dates.count == 1 {
                component = unit.component
                step = unit.defaultStep
            } else if unit == .day, let months = monthStep(dates) {
                // 1/15, 2/15 or 1/31, 2/29, 3/31 step by month, not by a number of days.
                component = .month
                step = months
            } else if let value = constantDateStep(dates, unit.component) {
                component = unit.component
                step = value
            } else {
                return nil
            }
            return { position in
                let date = calendar.date(byAdding: component, value: step * position, to: first) ?? first
                return formatter.string(from: date)
            }
        }
        return nil
    }

    private static func constantDateStep(_ dates: [Date], _ component: Calendar.Component) -> Int? {
        let offsets = dates.map { calendar.dateComponents([component], from: dates[0], to: $0).value(for: component) ?? 0 }
        guard let step = constantStep(offsets) else { return nil }
        // Make sure the whole step is exact, not a truncated part of a larger unit.
        for (index, date) in dates.enumerated() {
            guard calendar.date(byAdding: component, value: step * index, to: dates[0]) == date else { return nil }
        }
        return step
    }

    /// The month step when every date falls on the same day of the month, or every one on the last day of its month, and the months step evenly.
    private static func monthStep(_ dates: [Date]) -> Int? {
        guard dates.count > 1 else { return nil }
        let days = Set(dates.map { calendar.component(.day, from: $0) })
        let monthEnds = dates.allSatisfy { date in
            calendar.date(byAdding: .day, value: 1, to: date).map { calendar.component(.day, from: $0) == 1 } ?? false
        }
        guard days.count == 1 || monthEnds else { return nil }
        let months = dates.map { calendar.component(.year, from: $0) * 12 + calendar.component(.month, from: $0) }
        guard let step = constantStep(months), step != 0 else { return nil }
        return step
    }

    // MARK: Numbers, and text around a number

    private struct NumberToken {
        /// Text before the number, without the minus sign when the number is plain.
        var prefix: String
        var suffix: String
        var value: Double
        var decimals: Int
        var grouped: Bool
        var padWidth: Int
        var ordinal: String?
        /// Text mode: a label such as "Item 3" or "Room 4B", where only the integer counts and never goes below zero.
        var isLabel: Bool

        var template: String { "\(prefix.lowercased())|\(suffix.lowercased())|\(ordinal != nil)|\(isLabel)" }
    }

    private static let numberPattern = try? NSRegularExpression(
        pattern: #"^(.*?)(\d{1,3}(?:,\d{3})+|\d+)(\.\d+)?(st|nd|rd|th)?(\D*)$"#,
        options: [.caseInsensitive]
    )

    private static let labelPattern = try? NSRegularExpression(
        pattern: #"^(.*?)(\d+)(st|nd|rd|th)?(\D*)$"#,
        options: [.caseInsensitive]
    )

    private static func parseNumber(_ text: String) -> NumberToken? {
        guard let regex = numberPattern,
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              var prefix = substring(text, match.range(at: 1)),
              let integerText = substring(text, match.range(at: 2)) else { return nil }
        // A prefix holding letters or digits ("Item ", "v1.") makes this a label, where only the trailing integer counts.
        if prefix.contains(where: { $0.isLetter || $0.isNumber }) {
            return parseLabel(text)
        }
        let fraction = substring(text, match.range(at: 3)) ?? ""
        var suffix = substring(text, match.range(at: 5)) ?? ""
        var ordinal = substring(text, match.range(at: 4))
        guard var value = Double((integerText + fraction).replacingOccurrences(of: ",", with: "")) else { return nil }
        if let suffixOrdinal = ordinal {
            if fraction.isEmpty, suffixOrdinal.lowercased() == ordinalSuffix(for: value) {
                ordinal = suffixOrdinal
            } else {
                suffix = suffixOrdinal + suffix
                ordinal = nil
            }
        }
        if let minus = prefix.lastIndex(of: "-") ?? prefix.lastIndex(of: "−") {
            prefix.remove(at: minus)
            value = -value
        }
        let digits = integerText.replacingOccurrences(of: ",", with: "")
        return NumberToken(
            prefix: prefix,
            suffix: suffix,
            value: value,
            decimals: max(0, fraction.count - 1),
            grouped: integerText.contains(","),
            padWidth: digits.count > 1 && digits.hasPrefix("0") ? digits.count : 0,
            ordinal: ordinal,
            isLabel: ordinal != nil || (fraction.isEmpty && suffix.contains(where: \.isLetter))
        )
    }

    private static func parseLabel(_ text: String) -> NumberToken? {
        guard let regex = labelPattern,
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let prefix = substring(text, match.range(at: 1)),
              let digits = substring(text, match.range(at: 2)),
              let value = Int(digits) else { return nil }
        // "1.5 kg" style decimals with a label prefix ("v1.2") are versions, not counts: leave those alone.
        if prefix.last == "." || prefix.last == ",", prefix.dropLast().last?.isNumber == true { return nil }
        var suffix = substring(text, match.range(at: 4)) ?? ""
        var ordinal = substring(text, match.range(at: 3))
        if let found = ordinal, found.lowercased() != ordinalSuffix(for: Double(value)) {
            suffix = found + suffix
            ordinal = nil
        }
        return NumberToken(
            prefix: prefix,
            suffix: suffix,
            value: Double(value),
            decimals: 0,
            grouped: false,
            padWidth: digits.count > 1 && digits.hasPrefix("0") ? digits.count : 0,
            ordinal: ordinal,
            isLabel: true
        )
    }

    private static func numberSeries(_ sources: [String]) -> ((Int) -> String)? {
        let tokens = sources.compactMap(parseNumber)
        guard tokens.count == sources.count, let first = tokens.first else { return nil }
        guard tokens.allSatisfy({ $0.template == first.template }) else { return nil }
        let values = tokens.map(\.value)
        let decimals = tokens.map(\.decimals).max() ?? 0
        let grouped = tokens.contains(where: \.grouped)
        let padWidth = tokens.map(\.padWidth).max() ?? 0
        let ordinalStyle = first.ordinal.map(capitalizationStyle(of:))

        let valueAt: (Int) -> Double
        var outputDecimals = decimals
        if values.count == 1 {
            valueAt = { first.value + Double($0) }
        } else if let step = constantStep(values) {
            valueAt = { first.value + step * Double($0) }
        } else if first.isLabel {
            return nil
        } else {
            // Uneven steps follow the least-squares trend line, as Excel and Google Sheets do.
            let n = Double(values.count)
            let meanX = (n - 1) / 2
            let meanY = values.reduce(0, +) / n
            var numerator = 0.0
            var denominator = 0.0
            for (index, value) in values.enumerated() {
                numerator += (Double(index) - meanX) * (value - meanY)
                denominator += (Double(index) - meanX) * (Double(index) - meanX)
            }
            let slope = denominator == 0 ? 0 : numerator / denominator
            let intercept = meanY - slope * meanX
            valueAt = { intercept + slope * Double($0) }
            outputDecimals = max(decimals, 6)
        }

        return { position in
            var value = valueAt(position)
            if first.isLabel { value = max(0, value) }
            return format(value, like: first, decimals: outputDecimals, trimsTrailingZeros: outputDecimals > decimals, grouped: grouped, padWidth: padWidth, ordinalStyle: ordinalStyle)
        }
    }

    private static func format(_ value: Double, like token: NumberToken, decimals: Int, trimsTrailingZeros: Bool, grouped: Bool, padWidth: Int, ordinalStyle: CapStyle?) -> String {
        let scale = pow(10, Double(decimals))
        var rounded = (value * scale).rounded() / scale
        if rounded == 0 { rounded = 0 }
        let negative = rounded < 0
        var body = String(format: "%.\(decimals)f", abs(rounded))
        if trimsTrailingZeros, body.contains(".") {
            while body.hasSuffix("0") { body.removeLast() }
            if body.hasSuffix(".") { body.removeLast() }
        }
        var parts = body.split(separator: ".", maxSplits: 1).map(String.init)
        if padWidth > 0, parts[0].count < padWidth {
            parts[0] = String(repeating: "0", count: padWidth - parts[0].count) + parts[0]
        }
        if grouped {
            parts[0] = groupThousands(parts[0])
        }
        body = parts.joined(separator: ".")
        let ordinal = ordinalStyle.map { applyCapitalization(ordinalSuffix(for: rounded), style: $0) } ?? ""
        return "\(negative ? "-" : "")\(token.prefix)\(body)\(ordinal)\(token.suffix)"
    }

    private static func groupThousands(_ digits: String) -> String {
        var result = ""
        for (index, character) in digits.enumerated() {
            if index > 0, (digits.count - index) % 3 == 0 { result.append(",") }
            result.append(character)
        }
        return result
    }

    // MARK: - Helpers

    private static func constantStep(_ values: [Int]) -> Int? {
        guard values.count > 1 else { return 1 }
        let step = values[1] - values[0]
        for index in 1..<values.count where values[index] - values[index - 1] != step {
            return nil
        }
        return step
    }

    /// The step between indices in a cyclic list, accepting wrap-arounds such as Sat, Sun, Mon.
    private static func constantStep(_ values: [Int], modulo: Int) -> Int? {
        guard values.count > 1 else { return 1 }
        let step = wrap(values[1] - values[0], modulo)
        for index in 1..<values.count where wrap(values[index] - values[index - 1], modulo) != step {
            return nil
        }
        return step
    }

    private static func constantStep(_ values: [Double]) -> Double? {
        guard values.count > 1 else { return 1 }
        let step = values[1] - values[0]
        let tolerance = 1e-9 * max(1, values.map(abs).max() ?? 1)
        for index in 1..<values.count where abs((values[index] - values[index - 1]) - step) > tolerance {
            return nil
        }
        return step
    }

    private static func substring(_ text: String, _ range: NSRange) -> String? {
        guard range.location != NSNotFound, let swiftRange = Range(range, in: text) else { return nil }
        return String(text[swiftRange])
    }

    private static func ordinalSuffix(for value: Double) -> String {
        // Work from the last two digits so huge values can't overflow an Int.
        let mod100 = Int(abs(value).rounded(.down).truncatingRemainder(dividingBy: 100))
        if (11...13).contains(mod100) { return "th" }
        switch mod100 % 10 {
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

/// Tab-separated text, the format Numbers, Excel and Google Sheets put on the pasteboard for a range of cells.
enum TSV {
    static func encode(_ rows: [[String]]) -> String {
        rows.map { row in
            row.map { field in
                guard field.contains(where: { $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\"" }) else { return field }
                return "\"\(field.replacingOccurrences(of: "\"", with: "\"\""))\""
            }.joined(separator: "\t")
        }.joined(separator: "\n")
    }

    static func decode(_ text: String) -> [[String]] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var rows: [[String]] = [[]]
        var field = ""
        var inQuotes = false
        var atFieldStart = true
        let characters = Array(normalized)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if inQuotes {
                if character == "\"" {
                    if index + 1 < characters.count, characters[index + 1] == "\"" {
                        field.append("\"")
                        index += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(character)
                }
            } else if character == "\"", atFieldStart {
                inQuotes = true
                atFieldStart = false
            } else if character == "\t" {
                rows[rows.count - 1].append(field)
                field = ""
                atFieldStart = true
            } else if character == "\n" {
                rows[rows.count - 1].append(field)
                rows.append([])
                field = ""
                atFieldStart = true
            } else {
                field.append(character)
                atFieldStart = false
            }
            index += 1
        }
        rows[rows.count - 1].append(field)
        if rows.count > 1, rows[rows.count - 1] == [""] {
            rows.removeLast()
        }
        return rows
    }
}
