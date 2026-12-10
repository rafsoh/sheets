import Foundation
import os
#if canImport(FoundationModels)
import FoundationModels
#endif

struct SheetDraft: Sendable {
    var title: String
    var headers: [String]
    var rows: [[String]]
    var columnFormats: [CellFormatKind?]

    var isEmpty: Bool {
        let hasHeader = headers.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let hasCell = rows.contains { row in
            row.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        return !hasHeader && !hasCell
    }
}

extension SheetDraft {
    /// Cleans a model's raw answer: trims values, drops blank rows, caps the size to fit a phone, and maps format names.
    init(title: String, headers: [String], formats: [String], rows: [[String]]) {
        let maxColumns = 5
        let maxRows = 12
        let cleanedHeaders = headers.prefix(maxColumns).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let cleanedRows = rows
            .map { $0.prefix(maxColumns).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }
            .filter { row in row.contains { !$0.isEmpty } }
            .prefix(maxRows)
        let parsedFormats: [CellFormatKind?] = formats.prefix(maxColumns).map { raw in
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "number": .number
            case "currency": .currency
            case "percent": .percent
            case "date": .date
            default: nil
            }
        }
        self.init(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            headers: Array(cleanedHeaders),
            rows: Array(cleanedRows),
            columnFormats: parsedFormats
        )
    }
}

enum SheetGenerator {
    private static let log = Logger(subsystem: "com.rafaelsoh.sheets", category: "ai")
    private static let minimumGlow: TimeInterval = 0.9

    /// Whether the prompt bar can be offered with the engine chosen in Settings.
    static var isAvailable: Bool {
        let engine = AIEngine.current
        return engine.isCloud ? APIKeyStore.hasKey(for: engine) : isOnDeviceAvailable
    }

    static var isOnDeviceAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return SystemLanguageModel.default.isAvailable
        }
        #endif
        return false
    }

    /// Returns nil when the prompt is too vague for a sheet or the on-device model fails quietly.
    /// Throws a `CloudAIError` the person should see when a cloud provider fails.
    static func generate(from rawPrompt: String) async throws -> SheetDraft? {
        let prompt = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return nil }

        let started = Date()
        var result: SheetDraft?
        var failure: Error?
        let engine = AIEngine.current

        if engine.isCloud {
            do {
                guard let apiKey = APIKeyStore.key(for: engine) else { throw CloudAIError.missingKey(engine) }
                result = try await CloudSheetGenerator.generate(
                    prompt: prompt,
                    instructions: Self.instructions,
                    engine: engine,
                    apiKey: apiKey
                )
            } catch is CancellationError {
                return nil
            } catch {
                log.info("Cloud sheet generation failed: \(error.localizedDescription, privacy: .public)")
                failure = error
            }
        } else {
            result = await generateOnDevice(prompt)
        }

        // Ensure the glowing border feels intentional rather than flickering on fast exits.
        let remaining = minimumGlow - Date().timeIntervalSince(started)
        if remaining > 0 {
            try? await Task.sleep(for: .seconds(remaining))
        }

        if let failure { throw failure }
        guard let draft = result, !draft.isEmpty else { return nil }
        return draft
    }

    private static func generateOnDevice(_ prompt: String) async -> SheetDraft? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), SystemLanguageModel.default.isAvailable {
            do {
                let session = LanguageModelSession(instructions: Self.instructions)
                let response = try await session.respond(
                    to: prompt,
                    generating: GeneratedSheet.self
                )
                return response.content.asDraft()
            } catch {
                log.info("Sheet generation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        #endif
        return nil
    }

    static let instructions = """
    You create compact, clean spreadsheets for a minimal mobile app called Sheets.
    Given the user's request, produce a short 2–4 word title, 2–5 concise column headers, \
    an optional format per column (text, number, currency, percent, or date), and 3–12 short, \
    realistic rows that fit cleanly on a phone screen.
    Keep every cell value brief (1–3 words or a compact number/date). For currency or percent \
    columns, output plain numbers (e.g. "45", "12.5") without extra symbols so the app formats them.
    If the user's prompt is gibberish, random letters, a greeting, too vague to know what table \
    to build, or not a request for a sheet/list/tracker, return an empty title, empty headers, \
    and empty rows. Do not guess or invent an unrelated table.
    """
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable(description: "A single row of brief spreadsheet cell values")
private struct GeneratedRow {
    @Guide(description: "Cell values matching the column headers in order; keep each value concise", .maximumCount(5))
    var cells: [String]
}

@available(iOS 26.0, *)
@Generable(description: "A compact starter spreadsheet generated from a user prompt, or empty if the prompt is too vague")
private struct GeneratedSheet {
    @Guide(description: "Short 2–4 word sheet title, or empty string if the prompt is too vague or gibberish")
    var title: String

    @Guide(description: "2 to 5 concise column headers, or empty array if the prompt is vague or not a table request", .maximumCount(5))
    var headers: [String]

    @Guide(description: "Format for each column in order: text, number, currency, percent, or date", .maximumCount(5))
    var formats: [String]

    @Guide(description: "3 to 12 concise data rows matching the headers, or empty array if the prompt is too vague", .maximumCount(12))
    var rows: [GeneratedRow]

    func asDraft() -> SheetDraft {
        SheetDraft(title: title, headers: headers, formats: formats, rows: rows.map(\.cells))
    }
}
#endif
