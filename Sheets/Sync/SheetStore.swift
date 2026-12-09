import CloudKit
import Observation
import os
import SwiftUI
import UIKit

@MainActor
@Observable
final class SheetStore {
    static let shared = SheetStore()

    private(set) var sheets: [String: Sheet] = [:]
    private var shareVersion = 0

    var sortedSheets: [Sheet] {
        sheets.values.sorted { $0.modifiedAt > $1.modifiedAt }
    }

    nonisolated static let container = CKContainer(identifier: "iCloud.com.rafaelsoh.sheets")
    private var container: CKContainer { Self.container }
    @ObservationIgnored private var privateEngine: CKSyncEngine?
    @ObservationIgnored private var sharedEngine: CKSyncEngine?
    @ObservationIgnored private var privateState: CKSyncEngine.State.Serialization?
    @ObservationIgnored private var sharedState: CKSyncEngine.State.Serialization?
    @ObservationIgnored private var systemFields: [String: Data] = [:]
    @ObservationIgnored private var shareData: [String: Data] = [:]
    @ObservationIgnored private var myUserRecordName: String?
    @ObservationIgnored private var localPresence: (sheetID: String, cell: CellKey, typing: String?)?
    @ObservationIgnored private var lastPresenceSend = Date.distantPast
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var sendTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(subsystem: "com.rafaelsoh.sheets", category: "sync")

    private static let sheetRecordName = "sheet"
    private static let presenceTTL: TimeInterval = 45

    private init() {
        load()
        startEngines()
        Task { await loadCurrentUser() }
    }

    // MARK: - Reading

    func peers(in sheetID: String) -> [Presence] {
        guard let sheet = sheets[sheetID] else { return [] }
        let cutoff = Date.now.addingTimeInterval(-Self.presenceTTL)
        return sheet.presences.values
            .filter { $0.id != myUserRecordName && $0.updatedAt > cutoff }
            .sorted { $0.name < $1.name }
    }

    // MARK: - Local edits

    @discardableResult
    func createSheet() -> Sheet {
        let zoneID = CKRecordZone.ID(zoneName: "sheet-\(UUID().uuidString)", ownerName: CKCurrentUserDefaultName)
        var sheet = Sheet.empty(zoneID: zoneID, scope: .private)
        sheet.modifiedAt = .now
        sheets[sheet.id] = sheet
        privateEngine?.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
        enqueueSave(CKRecord.ID(recordName: Self.sheetRecordName, zoneID: zoneID), scope: .private)
        didChangeLocally()
        return sheet
    }

    func rename(_ sheetID: String, to title: String) {
        guard var sheet = sheets[sheetID], sheet.canEdit, sheet.title != title else { return }
        sheet.title = title
        sheet.modifiedAt = .now
        sheets[sheetID] = sheet
        enqueueSave(CKRecord.ID(recordName: Self.sheetRecordName, zoneID: sheet.zoneID), scope: sheet.scope)
        didChangeLocally()
        if sheet.scope == .private, shareData[sheetID] != nil {
            let newTitle = sheet.displayTitle
            Task { [weak self] in
                guard let self, let share = try? await self.fetchServerShare(for: sheetID) else { return }
                share[CKShare.SystemFieldKey.title] = newTitle
                try? await self.save(share, for: sheetID)
            }
        }
    }

    func setColumnWidth(_ sheetID: String, col: Int, width: Double) {
        guard var sheet = sheets[sheetID], sheet.canEdit else { return }
        let clamped = min(max(width.rounded(), 56), 360)
        let stored: Double? = abs(clamped - 116) < 0.5 ? nil : clamped
        guard sheet.columnWidths[col] != stored else { return }
        sheet.columnWidths[col] = stored
        sheet.modifiedAt = .now
        sheets[sheetID] = sheet
        enqueueSave(CKRecord.ID(recordName: Self.sheetRecordName, zoneID: sheet.zoneID), scope: sheet.scope)
        didChangeLocally()
    }

    func setCell(_ sheetID: String, _ key: CellKey, to value: String) {
        guard var sheet = sheets[sheetID], sheet.canEdit, (sheet.cells[key] ?? "") != value else { return }
        sheet.cells[key] = value.isEmpty ? nil : value
        commitCell(&sheet, key)
    }

    func updateStyle(_ sheetID: String, _ key: CellKey, _ change: (inout CellStyle) -> Void) {
        guard var sheet = sheets[sheetID], sheet.canEdit else { return }
        var style = sheet.style(at: key)
        change(&style)
        guard style != sheet.style(at: key) else { return }
        sheet.styles[key] = style.isDefault ? nil : style
        commitCell(&sheet, key)
    }

    func fillCells(_ sheetID: String, from source: CellKey, targets: [CellKey], forward: Bool) {
        guard var sheet = sheets[sheetID], sheet.canEdit, !targets.isEmpty else { return }
        let sourceValue = sheet.cells[source] ?? ""
        let sourceStyle = sheet.styles[source]
        let generated = CellAutoFill.values(from: sourceValue, count: targets.count, forward: forward)
        var changed = false
        for (target, value) in zip(targets, generated) {
            let storedValue: String? = value.isEmpty ? nil : value
            let storedStyle: CellStyle? = (sourceStyle?.isDefault == false) ? sourceStyle : nil
            if sheet.cells[target] != storedValue || sheet.styles[target] != storedStyle {
                sheet.cells[target] = storedValue
                sheet.styles[target] = storedStyle
                let recordID = CKRecord.ID(recordName: target.recordName, zoneID: sheet.zoneID)
                if storedValue == nil, storedStyle == nil {
                    enqueueDelete(recordID, scope: sheet.scope)
                } else {
                    enqueueSave(recordID, scope: sheet.scope)
                }
                changed = true
            }
        }
        guard changed else { return }
        sheet.modifiedAt = .now
        sheets[sheetID] = sheet
        didChangeLocally()
    }

    func populateGeneratedSheet(_ sheetID: String, draft: SheetDraft) {
        guard var sheet = sheets[sheetID], sheet.canEdit, !draft.isEmpty else { return }

        if sheet.title.isEmpty, !draft.title.isEmpty {
            sheet.title = draft.title
            enqueueSave(CKRecord.ID(recordName: Self.sheetRecordName, zoneID: sheet.zoneID), scope: sheet.scope)
        }

        let hasHeaders = draft.headers.contains { !$0.isEmpty }
        var rowOffset = 0

        if hasHeaders {
            for (col, header) in draft.headers.enumerated() where !header.isEmpty {
                let key = CellKey(row: 0, col: col)
                sheet.cells[key] = header
                sheet.styles[key] = CellStyle(bold: true)
                enqueueSave(CKRecord.ID(recordName: key.recordName, zoneID: sheet.zoneID), scope: sheet.scope)
            }
            rowOffset = 1
        }

        for (rIndex, rowValues) in draft.rows.enumerated() {
            let row = rIndex + rowOffset
            for (col, value) in rowValues.enumerated() where !value.isEmpty {
                let key = CellKey(row: row, col: col)
                sheet.cells[key] = value
                let format = col < draft.columnFormats.count ? draft.columnFormats[col] : nil
                let style = CellStyle(format: format)
                sheet.styles[key] = style.isDefault ? nil : style
                enqueueSave(CKRecord.ID(recordName: key.recordName, zoneID: sheet.zoneID), scope: sheet.scope)
            }
        }

        sheet.modifiedAt = .now
        sheets[sheetID] = sheet
        didChangeLocally()
    }

    private func commitCell(_ sheet: inout Sheet, _ key: CellKey) {
        sheet.modifiedAt = .now
        sheets[sheet.id] = sheet
        let recordID = CKRecord.ID(recordName: key.recordName, zoneID: sheet.zoneID)
        if sheet.cells[key] == nil, sheet.styles[key] == nil {
            enqueueDelete(recordID, scope: sheet.scope)
        } else {
            enqueueSave(recordID, scope: sheet.scope)
        }
        didChangeLocally()
    }

    func deleteSheet(_ sheetID: String) {
        guard let sheet = sheets.removeValue(forKey: sheetID) else { return }
        forgetLocalState(for: sheet.zoneID)
        if sheet.scope == .private {
            privateEngine?.state.add(pendingDatabaseChanges: [.deleteZone(sheet.zoneID)])
            didChangeLocally()
        } else {
            // In the shared database, a participant leaves by deleting the zone-wide CKShare record rather than the owner's zone.
            let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: sheet.zoneID)
            scheduleSave()
            Task { [weak self] in
                guard let self else { return }
                do {
                    _ = try await self.container.sharedCloudDatabase.modifyRecords(saving: [], deleting: [shareID])
                } catch {
                    self.log.error("Couldn't leave shared sheet: \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Live session

    func open(_ sheetID: String) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let sheet = self.sheets[sheetID] else { return }
                try? await self.engine(for: sheet.scope)?.fetchChanges(.init(scope: .zoneIDs([sheet.zoneID])))
                self.prunePresences(in: sheetID)
                self.refreshPresenceIfIdle()
                try? await Task.sleep(for: .seconds(2.5))
            }
        }
    }

    func close(_ sheetID: String) {
        pollTask?.cancel()
        pollTask = nil
        updatePresence(sheetID, cell: nil, typing: nil)
    }

    func updatePresence(_ sheetID: String, cell: CellKey?, typing: String?) {
        guard let sheet = sheets[sheetID],
              sheet.canEdit,
              sheet.isShared || shareData[sheetID] != nil,
              let me = myUserRecordName else { return }
        let recordID = CKRecord.ID(recordName: "p-\(me)", zoneID: sheet.zoneID)
        if let cell {
            localPresence = (sheetID, cell, typing)
            enqueueSave(recordID, scope: sheet.scope)
        } else {
            localPresence = nil
            enqueueDelete(recordID, scope: sheet.scope)
        }
        lastPresenceSend = .now
        scheduleSend(after: .milliseconds(300))
    }

    private func refreshPresenceIfIdle() {
        guard let presence = localPresence, Date.now.timeIntervalSince(lastPresenceSend) > 20 else { return }
        updatePresence(presence.sheetID, cell: presence.cell, typing: presence.typing)
    }

    private func prunePresences(in sheetID: String) {
        guard var sheet = sheets[sheetID] else { return }
        let cutoff = Date.now.addingTimeInterval(-Self.presenceTTL)
        let fresh = sheet.presences.filter { $0.value.updatedAt > cutoff }
        guard fresh.count != sheet.presences.count else { return }
        sheet.presences = fresh
        sheets[sheetID] = sheet
    }

    // MARK: - Sharing

    func existingShare(for sheetID: String) -> CKShare? {
        _ = shareVersion
        return shareData[sheetID].flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKShare.self, from: $0) }
    }

    func hasShare(for sheetID: String) -> Bool {
        _ = shareVersion
        return shareData[sheetID] != nil
    }

    func share(forSheetID sheetID: String) async throws -> CKShare {
        guard let sheet = sheets[sheetID] else { throw CKError(.unknownItem) }
        return try await share(for: sheet)
    }

    func refreshShare(for sheetID: String) async {
        guard let sheet = sheets[sheetID] else { return }
        do {
            let share = try await fetchServerShare(for: sheetID)
            shareDidChange(sheetID, share: share)
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            if shareData[sheetID] != nil || !sheet.participants.isEmpty {
                shareDidChange(sheetID, share: nil)
            }
        } catch {
            log.debug("Couldn't refresh share: \(error.localizedDescription)")
        }
    }

    func accept(_ metadata: CKShare.Metadata) async {
        do {
            _ = try await container.accept(metadata)
            try await sharedEngine?.fetchChanges()
        } catch {
            log.error("Couldn't accept share: \(error.localizedDescription)")
        }
    }

    func linkAccess(for sheetID: String) -> LinkAccess {
        _ = shareVersion
        switch existingShare(for: sheetID)?.publicPermission {
        case .readWrite: return .edit
        case .readOnly: return .view
        default: return .off
        }
    }

    func shareURL(for sheetID: String) -> URL? {
        _ = shareVersion
        return existingShare(for: sheetID)?.url
    }

    func setLinkAccess(_ sheetID: String, to access: LinkAccess) async throws {
        let share: CKShare
        if let existing = try await fetchServerShare(for: sheetID) {
            share = existing
        } else {
            share = try await self.share(forSheetID: sheetID)
        }
        share.publicPermission = switch access {
        case .off: .none
        case .view: .readOnly
        case .edit: .readWrite
        }
        try await save(share, for: sheetID)
    }

    func setPermission(_ sheetID: String, participantID: String, canEdit: Bool) async throws {
        guard let share = try await fetchServerShare(for: sheetID),
              let participant = share.participants.first(where: { Participant.matching($0, id: participantID) }) else { return }
        participant.permission = canEdit ? .readWrite : .readOnly
        try await save(share, for: sheetID)
    }

    func removeParticipant(_ sheetID: String, participantID: String) async throws {
        guard let share = try await fetchServerShare(for: sheetID),
              let participant = share.participants.first(where: { Participant.matching($0, id: participantID) }) else { return }
        share.removeParticipant(participant)
        try await save(share, for: sheetID)
    }

    func stopSharing(_ sheetID: String) async throws {
        guard let sheet = sheets[sheetID] else { return }
        let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: sheet.zoneID)
        do {
            _ = try await database(for: sheet.scope).modifyRecords(saving: [], deleting: [shareID])
        } catch let error as CKError where error.code == .unknownItem {
        }
        shareDidChange(sheetID, share: nil)
    }

    private func fetchServerShare(for sheetID: String) async throws -> CKShare? {
        guard let sheet = sheets[sheetID] else { return nil }
        let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: sheet.zoneID)
        do {
            return try await database(for: sheet.scope).record(for: shareID) as? CKShare
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            return nil
        }
    }

    private func save(_ share: CKShare, for sheetID: String) async throws {
        guard let sheet = sheets[sheetID] else { return }
        let (results, _) = try await database(for: sheet.scope).modifyRecords(saving: [share], deleting: [], savePolicy: .changedKeys)
        if let saved = try results[share.recordID]?.get() as? CKShare {
            shareDidChange(sheetID, share: saved)
        }
    }

    private func database(for scope: Scope) -> CKDatabase {
        scope == .private ? container.privateCloudDatabase : container.sharedCloudDatabase
    }

    private func shareDidChange(_ sheetID: String, share: CKShare?) {
        shareVersion += 1
        guard var sheet = sheets[sheetID] else { return }
        if let share {
            shareData[sheetID] = try? NSKeyedArchiver.archivedData(withRootObject: share, requiringSecureCoding: true)
            sheet.participants = Participant.list(from: share)
        } else {
            shareData[sheetID] = nil
            sheet.participants = []
        }
        sheets[sheetID] = sheet
        scheduleSave()
    }

    private func share(for sheet: Sheet) async throws -> CKShare {
        let database = database(for: sheet.scope)
        if sheet.scope == .private {
            _ = try await database.save(CKRecordZone(zoneID: sheet.zoneID))
        }
        try await engine(for: sheet.scope)?.sendChanges()
        if let existing = try await fetchServerShare(for: sheet.id) {
            shareDidChange(sheet.id, share: existing)
            return existing
        }
        let share = CKShare(recordZoneID: sheet.zoneID)
        share[CKShare.SystemFieldKey.title] = sheet.displayTitle
        share.publicPermission = .none
        let (results, _) = try await database.modifyRecords(saving: [share], deleting: [])
        let saved = (try results[share.recordID]?.get() as? CKShare) ?? share
        shareDidChange(sheet.id, share: saved)
        return saved
    }

    // MARK: - Engine plumbing

    private func startEngines() {
        privateEngine = CKSyncEngine(.init(database: container.privateCloudDatabase, stateSerialization: privateState, delegate: self))
        sharedEngine = CKSyncEngine(.init(database: container.sharedCloudDatabase, stateSerialization: sharedState, delegate: self))
    }

    private func engine(for scope: Scope) -> CKSyncEngine? {
        scope == .private ? privateEngine : sharedEngine
    }

    private func loadCurrentUser() async {
        myUserRecordName = try? await container.userRecordID().recordName
    }

    private func enqueueSave(_ recordID: CKRecord.ID, scope: Scope) {
        guard let state = engine(for: scope)?.state else { return }
        state.remove(pendingRecordZoneChanges: [.deleteRecord(recordID)])
        state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
    }

    private func enqueueDelete(_ recordID: CKRecord.ID, scope: Scope) {
        guard let state = engine(for: scope)?.state else { return }
        state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
        state.add(pendingRecordZoneChanges: [.deleteRecord(recordID)])
    }

    private func didChangeLocally() {
        scheduleSave()
        scheduleSend(after: .milliseconds(250))
    }

    private func scheduleSend(after delay: Duration) {
        guard sendTask == nil else { return }
        sendTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self else { return }
            self.sendTask = nil
            try? await self.privateEngine?.sendChanges()
            try? await self.sharedEngine?.sendChanges()
        }
    }

    private func recordKey(_ id: CKRecord.ID) -> String {
        "\(id.zoneID.ownerName)|\(id.zoneID.zoneName)|\(id.recordName)"
    }

    private func baseRecord(type: CKRecord.RecordType, id: CKRecord.ID) -> CKRecord {
        if let data = systemFields[recordKey(id)],
           let coder = try? NSKeyedUnarchiver(forReadingFrom: data) {
            coder.requiresSecureCoding = true
            defer { coder.finishDecoding() }
            if let record = CKRecord(coder: coder) { return record }
        }
        return CKRecord(recordType: type, recordID: id)
    }

    fileprivate func buildRecord(_ id: CKRecord.ID) -> CKRecord? {
        let sheetID = Sheet.id(for: id.zoneID)
        guard let sheet = sheets[sheetID] else { return nil }

        if id.recordName == Self.sheetRecordName {
            let record = baseRecord(type: "Sheet", id: id)
            record["title"] = sheet.title
            if sheet.columnWidths.isEmpty {
                record["columnWidths"] = nil
            } else if let data = try? JSONEncoder().encode(sheet.columnWidths),
                      let encoded = String(data: data, encoding: .utf8) {
                record["columnWidths"] = encoded
            }
            return record
        }
        if let key = CellKey(recordName: id.recordName) {
            guard sheet.cells[key] != nil || sheet.styles[key] != nil else { return nil }
            let style = sheet.style(at: key)
            let record = baseRecord(type: "Cell", id: id)
            record["row"] = key.row
            record["col"] = key.col
            record["value"] = sheet.cells[key] ?? ""
            record["bold"] = style.bold
            record["italic"] = style.italic
            record["strikethrough"] = style.strikethrough
            record["format"] = style.format?.rawValue
            return record
        }
        if id.recordName.hasPrefix("p-") {
            guard let presence = localPresence, presence.sheetID == sheetID,
                  let me = myUserRecordName, id.recordName == "p-\(me)" else { return nil }
            let record = baseRecord(type: "Presence", id: id)
            record["name"] = myName(in: sheetID)
            record["row"] = presence.cell.row
            record["col"] = presence.cell.col
            record["typing"] = presence.typing
            record["updatedAt"] = Date.now
            return record
        }
        return nil
    }

    private func myName(in sheetID: String) -> String {
        sheets[sheetID]?.participants.first(where: \.isCurrentUser)?.name ?? "Someone"
    }

    // MARK: - Applying server changes

    private func apply(_ record: CKRecord, scope: Scope) {
        let zoneID = record.recordID.zoneID
        let sheetID = Sheet.id(for: zoneID)
        var sheet = sheets[sheetID] ?? Sheet.empty(zoneID: zoneID, scope: scope)
        systemFields[recordKey(record.recordID)] = record.encodedSystemFields

        switch record.recordType {
        case "Sheet":
            if !hasPendingSave(record.recordID, scope: scope) {
                sheet.title = record["title"] as? String ?? ""
                if let encoded = record["columnWidths"] as? String,
                   let data = encoded.data(using: .utf8),
                   let widths = try? JSONDecoder().decode([Int: Double].self, from: data) {
                    sheet.columnWidths = widths
                } else {
                    sheet.columnWidths = [:]
                }
            }
        case "Cell":
            guard let key = CellKey(recordName: record.recordID.recordName) else { break }
            if !hasPendingSave(record.recordID, scope: scope) {
                let value = record["value"] as? String ?? ""
                sheet.cells[key] = value.isEmpty ? nil : value
                let style = CellStyle(
                    bold: (record["bold"] as? Bool) ?? false,
                    italic: (record["italic"] as? Bool) ?? false,
                    strikethrough: (record["strikethrough"] as? Bool) ?? false,
                    format: (record["format"] as? String).flatMap(CellFormatKind.init(rawValue:))
                )
                sheet.styles[key] = style.isDefault ? nil : style
            }
        case "Presence":
            let userID = String(record.recordID.recordName.dropFirst(2))
            guard userID != myUserRecordName,
                  let row = record["row"] as? Int,
                  let col = record["col"] as? Int else { break }
            sheet.presences[userID] = Presence(
                id: userID,
                name: record["name"] as? String ?? "Someone",
                cell: CellKey(row: row, col: col),
                typing: record["typing"] as? String,
                updatedAt: record.modificationDate ?? .now
            )
        case CKRecord.SystemType.share:
            if let share = record as? CKShare {
                shareData[sheetID] = try? NSKeyedArchiver.archivedData(withRootObject: share, requiringSecureCoding: true)
                sheet.participants = Participant.list(from: share)
                shareVersion += 1
            }
        default:
            break
        }

        if record.recordType != "Presence", let modified = record.modificationDate, modified > sheet.modifiedAt {
            sheet.modifiedAt = modified
        }
        sheets[sheetID] = sheet
    }

    private func applyDeletion(_ recordID: CKRecord.ID, type: CKRecord.RecordType) {
        let sheetID = Sheet.id(for: recordID.zoneID)
        systemFields[recordKey(recordID)] = nil
        guard var sheet = sheets[sheetID] else { return }
        switch type {
        case "Sheet":
            sheets[sheetID] = nil
            return
        case "Cell":
            if let key = CellKey(recordName: recordID.recordName) {
                sheet.cells[key] = nil
                sheet.styles[key] = nil
            }
        case "Presence":
            sheet.presences[String(recordID.recordName.dropFirst(2))] = nil
        case CKRecord.SystemType.share:
            shareData[sheetID] = nil
            sheet.participants = []
            shareVersion += 1
        default:
            break
        }
        sheets[sheetID] = sheet
    }

    private func hasPendingSave(_ recordID: CKRecord.ID, scope: Scope) -> Bool {
        engine(for: scope)?.state.pendingRecordZoneChanges.contains(.saveRecord(recordID)) ?? false
    }

    private func removeSheet(zoneID: CKRecordZone.ID) {
        sheets[Sheet.id(for: zoneID)] = nil
        forgetLocalState(for: zoneID)
    }

    private func forgetLocalState(for zoneID: CKRecordZone.ID) {
        let prefix = "\(zoneID.ownerName)|\(zoneID.zoneName)|"
        systemFields = systemFields.filter { !$0.key.hasPrefix(prefix) }
        shareData[Sheet.id(for: zoneID)] = nil
    }

    private func handleFailedSaves(_ failures: [CKSyncEngine.Event.SentRecordZoneChanges.FailedRecordSave], engine: CKSyncEngine, scope: Scope) {
        var retries: [CKSyncEngine.PendingRecordZoneChange] = []
        var zones: [CKRecordZone] = []
        for failure in failures {
            let recordID = failure.record.recordID
            switch failure.error.code {
            case .serverRecordChanged:
                if let server = failure.error.serverRecord {
                    systemFields[recordKey(recordID)] = server.encodedSystemFields
                }
                retries.append(.saveRecord(recordID))
            case .zoneNotFound:
                if scope == .private {
                    zones.append(CKRecordZone(zoneID: recordID.zoneID))
                    systemFields[recordKey(recordID)] = nil
                    retries.append(.saveRecord(recordID))
                } else {
                    removeSheet(zoneID: recordID.zoneID)
                }
            case .unknownItem:
                systemFields[recordKey(recordID)] = nil
                retries.append(.saveRecord(recordID))
            case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable,
                 .notAuthenticated, .operationCancelled, .requestRateLimited:
                break
            default:
                log.error("Save failed for \(recordID.recordName): \(failure.error.localizedDescription)")
            }
        }
        if !zones.isEmpty { engine.state.add(pendingDatabaseChanges: zones.map { .saveZone($0) }) }
        if !retries.isEmpty { engine.state.add(pendingRecordZoneChanges: retries) }
    }

    private func handleAccountChange(_ change: CKSyncEngine.Event.AccountChange) {
        switch change.changeType {
        case .signIn:
            Task { await loadCurrentUser() }
            reuploadPrivateSheets()
        case .signOut, .switchAccounts:
            sheets = [:]
            systemFields = [:]
            shareData = [:]
            privateState = nil
            sharedState = nil
            myUserRecordName = nil
            startEngines()
            scheduleSave()
            Task { await loadCurrentUser() }
        @unknown default:
            break
        }
    }

    private func reuploadPrivateSheets() {
        guard let state = privateEngine?.state else { return }
        for sheet in sheets.values where sheet.scope == .private {
            state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: sheet.zoneID))])
            var changes: [CKSyncEngine.PendingRecordZoneChange] = [
                .saveRecord(CKRecord.ID(recordName: Self.sheetRecordName, zoneID: sheet.zoneID)),
            ]
            let keys = Set(sheet.cells.keys).union(sheet.styles.keys)
            changes += keys.map { .saveRecord(CKRecord.ID(recordName: $0.recordName, zoneID: sheet.zoneID)) }
            state.add(pendingRecordZoneChanges: changes)
        }
    }

    // MARK: - Persistence

    private struct Snapshot: Codable {
        var sheets: [Sheet]
        var systemFields: [String: Data]
        var shareData: [String: Data]
        var privateState: CKSyncEngine.State.Serialization?
        var sharedState: CKSyncEngine.State.Serialization?
    }

    private var snapshotURL: URL {
        URL.applicationSupportDirectory.appending(path: "sheets.json")
    }

    private func load() {
        guard let data = try? Data(contentsOf: snapshotURL),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        sheets = Dictionary(uniqueKeysWithValues: snapshot.sheets.map { ($0.id, $0) })
        systemFields = snapshot.systemFields
        shareData = snapshot.shareData
        privateState = snapshot.privateState
        sharedState = snapshot.sharedState
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            self.writeSnapshot()
        }
    }

    private func writeSnapshot() {
        let snapshot = Snapshot(
            sheets: sheets.values.map { sheet in
                var copy = sheet
                copy.presences = [:]
                return copy
            },
            systemFields: systemFields,
            shareData: shareData,
            privateState: privateState,
            sharedState: sharedState
        )
        do {
            try FileManager.default.createDirectory(at: snapshotURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(snapshot).write(to: snapshotURL, options: .atomic)
        } catch {
            log.error("Couldn't save snapshot: \(error.localizedDescription)")
        }
    }
}

extension SheetStore: CKSyncEngineDelegate {
    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        let scope: Scope = syncEngine === privateEngine ? .private : .shared
        switch event {
        case .stateUpdate(let update):
            if scope == .private { privateState = update.stateSerialization } else { sharedState = update.stateSerialization }
            scheduleSave()
        case .accountChange(let change):
            handleAccountChange(change)
        case .fetchedDatabaseChanges(let changes):
            for deletion in changes.deletions { removeSheet(zoneID: deletion.zoneID) }
            scheduleSave()
        case .fetchedRecordZoneChanges(let changes):
            for modification in changes.modifications { apply(modification.record, scope: scope) }
            for deletion in changes.deletions { applyDeletion(deletion.recordID, type: deletion.recordType) }
            scheduleSave()
        case .sentRecordZoneChanges(let sent):
            for record in sent.savedRecords {
                systemFields[recordKey(record.recordID)] = record.encodedSystemFields
            }
            for recordID in sent.deletedRecordIDs { systemFields[recordKey(recordID)] = nil }
            handleFailedSaves(sent.failedRecordSaves, engine: syncEngine, scope: scope)
            scheduleSave()
        case .sentDatabaseChanges(let sent):
            for failure in sent.failedZoneSaves {
                log.error("Zone save failed: \(failure.error.localizedDescription)")
            }
        default:
            break
        }
    }

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { recordID in
            await self.buildRecord(recordID)
        }
    }
}

extension CKRecord {
    var encodedSystemFields: Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }
}
