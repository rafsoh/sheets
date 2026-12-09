import CloudKit
import LinkPresentation
import SwiftUI
import UIKit

enum LinkAccess: String, CaseIterable, Identifiable {
    case off
    case view
    case edit

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .view: "Can view"
        case .edit: "Can edit"
        }
    }
}

struct CSVExport {
    let filename: String
    let csv: String

    init(sheet: Sheet) {
        let cleaned = sheet.displayTitle
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        filename = cleaned.isEmpty ? "Untitled" : cleaned
        let rows = sheet.maxRow
        let cols = sheet.maxCol
        csv = rows < 0 ? "" : (0...rows).map { row in
            (0...max(cols, 0)).map { col in
                Self.escape(sheet.cells[CellKey(row: row, col: col)] ?? "")
            }.joined(separator: ",")
        }.joined(separator: "\n")
    }

    private static func escape(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) else { return value }
        return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    func writeTemporaryFile() throws -> URL {
        let url = URL.temporaryDirectory.appending(path: "\(filename).csv")
        try csv.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

@MainActor
enum ActivityPresenter {
    static func shareSheet(_ sheet: Sheet, store: SheetStore, onComplete: @escaping () -> Void = {}) {
        let provider = NSItemProvider()
        provider.suggestedName = sheet.displayTitle
        if let existing = store.existingShare(for: sheet.id) {
            provider.registerCKShare(existing, container: SheetStore.container)
        } else {
            let sheetID = sheet.id
            provider.registerCKShare(container: SheetStore.container) {
                try await store.share(forSheetID: sheetID)
            }
        }
        let configuration = UIActivityItemsConfiguration(itemProviders: [provider])
        let title = sheet.displayTitle
        configuration.metadataProvider = { key in
            guard key == .linkPresentationMetadata else { return nil }
            let metadata = LPLinkMetadata()
            metadata.title = title
            return metadata
        }
        let controller = UIActivityViewController(activityItemsConfiguration: configuration)
        controller.completionWithItemsHandler = { _, _, _, _ in
            onComplete()
        }
        present(controller)
    }

    static func exportCSV(_ sheet: Sheet) throws {
        let url = try CSVExport(sheet: sheet).writeTemporaryFile()
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        present(controller)
    }

    private static func present(_ controller: UIActivityViewController) {
        guard let presenter = topViewController() else { return }
        if UIDevice.current.userInterfaceIdiom == .pad, let popover = controller.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.maxY - 1, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        presenter.present(controller, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.flatMap(\.windows).first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}
