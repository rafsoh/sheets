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
    /// A sheet to open, set after accepting a share link. The home screen opens it and clears this.
    var requestedSheetID: String?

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
    /// Fields edited here and not yet confirmed by the server, keyed by record. Merging keeps these and takes the rest from the server,
    /// so two people editing different parts of the same cell (or the title and a column width) both keep their change.
    @ObservationIgnored private var dirtyFields: [String: Set<String>] = [:]
    /// Sheets deleted or left here whose zone deletion hasn't been confirmed, so late fetches don't bring them back.
    @ObservationIgnored private var deletedSheetIDs: Set<String> = []
    @ObservationIgnored private var myUserRecordName: String?
    @ObservationIgnored private var localPresence: (sheetID: String, cell: CellKey, typing: String?)?
    @ObservationIgnored private var lastPresenceSend = Date.distantPast
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var sendTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(subsystem: "com.rafaelsoh.sheets", category: "sync")

    private static let sheetRecordName = "sheet"
    private static let presenceTTL: TimeInterval = 45
    private static let presenceCleanupAge: TimeInterval = 60 * 60

    private init() {
        if let screen = ScreenshotMode.screen {
            sheets = ScreenshotLibrary.sheets(for: screen)
            requestedSheetID = ScreenshotMode.sheetToOpen
            return
        }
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
        let recordID = CKRecord.ID(recordName: Self.sheetRecordName, zoneID: sheet.zoneID)
        markDirty(recordID, ["title"])
        enqueueSave(recordID, scope: sheet.scope)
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
        let recordID = CKRecord.ID(recordName: Self.sheetRecordName, zoneID: sheet.zoneID)
        markDirty(recordID, ["w\(col)"])
        enqueueSave(recordID, scope: sheet.scope)
        didChangeLocally()
    }

    /// Applies an edit and returns the edit that undoes it, or nil when nothing changed.
    @discardableResult
    func apply(_ edit: SheetEdit, to sheetID: String) -> SheetEdit? {
        guard var sheet = sheets[sheetID], sheet.canEdit else { return nil }
        var inverse = SheetEdit()
        for (key, content) in edit.cells {
            let old = sheet.content(at: key)
            let new = content.normalized
            guard old != new else { continue }
            inverse.cells[key] = old
            sheet.cells[key] = new.value
            sheet.styles[key] = new.style
            let recordID = CKRecord.ID(recordName: key.recordName, zoneID: sheet.zoneID)
            markDirty(recordID, Self.changedFields(from: old, to: new))
            if new.isEmpty {
                enqueueDelete(recordID, scope: sheet.scope)
            } else {
                enqueueSave(recordID, scope: sheet.scope)
            }
        }
        if let widths = edit.columnWidths, widths != sheet.columnWidths {
            inverse.columnWidths = sheet.columnWidths
            let changed = Set(widths.keys).union(sheet.columnWidths.keys).filter { widths[$0] != sheet.columnWidths[$0] }
            sheet.columnWidths = widths
            let recordID = CKRecord.ID(recordName: Self.sheetRecordName, zoneID: sheet.zoneID)
            markDirty(recordID, Set(changed.map { "w\($0)" }))
            enqueueSave(recordID, scope: sheet.scope)
        }
        guard !inverse.isEmpty else { return nil }
        sheet.modifiedAt = .now
        sheets[sheetID] = sheet
        didChangeLocally()
        return inverse
    }

    func populateGeneratedSheet(_ sheetID: String, draft: SheetDraft) {
        guard let sheet = sheets[sheetID], sheet.canEdit, !draft.isEmpty else { return }

        if sheet.title.isEmpty, !draft.title.isEmpty {
            rename(sheetID, to: draft.title)
        }

        var edit = SheetEdit()
        let hasHeaders = draft.headers.contains { !$0.isEmpty }
        var rowOffset = 0

        if hasHeaders {
            for (col, header) in draft.headers.enumerated() where !header.isEmpty {
                edit.cells[CellKey(row: 0, col: col)] = CellContent(value: header, style: CellStyle(bold: true))
            }
            rowOffset = 1
        }

        for (rIndex, rowValues) in draft.rows.enumerated() {
            for (col, value) in rowValues.enumerated() where !value.isEmpty {
                let format = col < draft.columnFormats.count ? draft.columnFormats[col] : nil
                edit.cells[CellKey(row: rIndex + rowOffset, col: col)] = CellContent(value: value, style: CellStyle(format: format))
            }
        }

        apply(edit, to: sheetID)
    }

    private static func changedFields(from old: CellContent, to new: CellContent) -> Set<String> {
        let a = old.style ?? CellStyle()
        let b = new.style ?? CellStyle()
        var fields = Set<String>()
        if (old.value ?? "") != (new.value ?? "") { fields.insert("value") }
        if a.bold != b.bold { fields.insert("bold") }
        if a.italic != b.italic { fields.insert("italic") }
        if a.strikethrough != b.strikethrough { fields.insert("strikethrough") }
        if a.format != b.format { fields.insert("format") }
        return fields
    }

    func deleteSheet(_ sheetID: String) {
        guard let sheet = sheets.removeValue(forKey: sheetID) else { return }
        forgetLocalState(for: sheet.zoneID)
        dropPendingChanges(in: sheet.zoneID, scope: sheet.scope)
        deletedSheetIDs.insert(sheetID)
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

    /// While a sheet is open, shared sheets are fetched every few seconds on top of push notifications, so collaborators' edits and
    /// cursors show up within seconds. Unshared sheets rely on pushes and only check in occasionally. Rate limits are honored.
    func open(_ sheetID: String) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let sheet = self.sheets[sheetID] else { return }
                var delay: Double = 15
                if self.isCollaborative(sheet) {
                    delay = 2.5
                    do {
                        try await self.engine(for: sheet.scope)?.fetchChanges(.init(scope: .zoneIDs([sheet.zoneID])))
                    } catch let error as CKError {
                        delay = max(delay, error.retryAfterSeconds ?? 10)
                        self.log.debug("Live fetch failed: \(error.localizedDescription)")
                    } catch {
                        delay = 10
                    }
                    self.prunePresences(in: sheetID)
                    self.refreshPresenceIfIdle()
                }
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    private func isCollaborative(_ sheet: Sheet) -> Bool {
        sheet.scope == .shared || sheet.isShared || shareData[sheet.id] != nil
    }

    func close(_ sheetID: String) {
        pollTask?.cancel()
        pollTask = nil
        updatePresence(sheetID, cell: nil, typing: nil)
    }

    func updatePresence(_ sheetID: String, cell: CellKey?, typing: String?) {
        guard let sheet = sheets[sheetID],
              sheet.canEdit,
              isCollaborative(sheet),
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
        if ScreenshotMode.isActive { return }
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
        let zoneID = metadata.share.recordID.zoneID
        if metadata.participantRole == .owner {
            // The owner opened their own link: open the sheet rather than joining it.
            let ownID = Sheet.id(for: CKRecordZone.ID(zoneName: zoneID.zoneName, ownerName: CKCurrentUserDefaultName))
            if sheets[ownID] != nil { requestedSheetID = ownID }
            return
        }
        let sheetID = Sheet.id(for: zoneID)
        deletedSheetIDs.remove(sheetID)
        do {
            if metadata.participantStatus != .accepted {
                _ = try await container.accept(metadata)
            }
            try await sharedEngine?.fetchChanges()
            if sheets[sheetID] != nil { requestedSheetID = sheetID }
        } catch {
            log.error("Couldn't accept share: \(error.localizedDescription)")
        }
    }

    func linkAccess(for sheetID: String) -> LinkAccess {
        _ = shareVersion
        if ScreenshotMode.isActive, sheetID == ScreenshotLibrary.lisbonID { return .view }
        switch existingShare(for: sheetID)?.publicPermission {
        case .readWrite: return .edit
        case .readOnly: return .view
        default: return .off
        }
    }

    func shareURL(for sheetID: String) -> URL? {
        _ = shareVersion
        if ScreenshotMode.isActive, sheetID == ScreenshotLibrary.lisbonID {
            return URL(string: "https://www.icloud.com/share/0sheets-lisbon")
        }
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
            sheet.participants = Participant.list(from: share, currentUserRecordName: myUserRecordName)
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

    /// Engines replaced after an account change can still deliver events; those must not touch the new account's data.
    private func engineScope(of syncEngine: CKSyncEngine) -> Scope? {
        if syncEngine === privateEngine { return .private }
        if syncEngine === sharedEngine { return .shared }
        return nil
    }

    private func loadCurrentUser() async {
        guard let name = try? await container.userRecordID().recordName else { return }
        myUserRecordName = name
        // Presences and participants may have been read before we knew who we are: drop our own cursor and fix the owner's id.
        for (id, sheet) in sheets {
            var copy = sheet
            copy.presences[name] = nil
            if let data = shareData[id], let share = try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKShare.self, from: data) {
                copy.participants = Participant.list(from: share, currentUserRecordName: name)
            }
            if copy != sheet { sheets[id] = copy }
        }
    }

    private func markDirty(_ recordID: CKRecord.ID, _ fields: Set<String>) {
        guard !fields.isEmpty else { return }
        dirtyFields[recordKey(recordID), default: []].formUnion(fields)
    }

    private func dropPendingChanges(in zoneID: CKRecordZone.ID, scope: Scope) {
        guard let state = engine(for: scope)?.state else { return }
        let stale = state.pendingRecordZoneChanges.filter { change in
            switch change {
            case .saveRecord(let id), .deleteRecord(let id):
                return id.zoneID == zoneID
            @unknown default:
                return false
            }
        }
        if !stale.isEmpty { state.remove(pendingRecordZoneChanges: stale) }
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

    /// Applies a record from the server. While a local change to it is still unsent, fields edited here are kept and the rest
    /// are taken from the server, and the merged result is queued to send. `force` treats the record as having a local change,
    /// for conflicts reported when a save fails.
    private func apply(_ record: CKRecord, scope: Scope, force: Bool = false) {
        let zoneID = record.recordID.zoneID
        let sheetID = Sheet.id(for: zoneID)
        guard !deletedSheetIDs.contains(sheetID) else { return }
        var sheet = sheets[sheetID] ?? Sheet.empty(zoneID: zoneID, scope: scope)
        let key = recordKey(record.recordID)
        systemFields[key] = record.encodedSystemFields
        let pending = force || hasPendingChange(record.recordID, scope: scope)
        if !pending { dirtyFields[key] = nil }
        // A pending change without field tracking (from an older version) keeps everything local.
        let dirty: Set<String>? = pending ? dirtyFields[key] : []

        switch record.recordType {
        case "Sheet":
            guard let dirty else { break }
            if !dirty.contains("title") {
                sheet.title = record["title"] as? String ?? ""
            }
            var widths = Self.columnWidths(from: record)
            for field in dirty where field.hasPrefix("w") {
                if let col = Int(field.dropFirst()) { widths[col] = sheet.columnWidths[col] }
            }
            sheet.columnWidths = widths
            if pending { enqueueSave(record.recordID, scope: scope) }
        case "Cell":
            guard let cell = CellKey(recordName: record.recordID.recordName) else { break }
            let server = Self.content(from: record)
            let merged = dirty.map { Self.merge(local: sheet.content(at: cell), server: server, dirty: $0) } ?? sheet.content(at: cell)
            sheet.cells[cell] = merged.value
            sheet.styles[cell] = merged.style
            if pending {
                if merged.isEmpty {
                    enqueueDelete(record.recordID, scope: scope)
                } else {
                    enqueueSave(record.recordID, scope: scope)
                }
            }
        case "Presence":
            let userID = String(record.recordID.recordName.dropFirst(2))
            guard userID != myUserRecordName,
                  let row = record["row"] as? Int,
                  let col = record["col"] as? Int else { break }
            let updatedAt = record.modificationDate ?? .now
            if updatedAt < Date.now.addingTimeInterval(-Self.presenceCleanupAge) {
                // Someone left without clearing their cursor (the app was killed or they lost access). The owner tidies it up.
                sheet.presences[userID] = nil
                if scope == .private { enqueueDelete(record.recordID, scope: scope) }
                break
            }
            sheet.presences[userID] = Presence(
                id: userID,
                name: record["name"] as? String ?? "Someone",
                cell: CellKey(row: row, col: col),
                typing: record["typing"] as? String,
                updatedAt: updatedAt
            )
        case CKRecord.SystemType.share:
            if let share = record as? CKShare {
                shareData[sheetID] = try? NSKeyedArchiver.archivedData(withRootObject: share, requiringSecureCoding: true)
                sheet.participants = Participant.list(from: share, currentUserRecordName: myUserRecordName)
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

    private func applyDeletion(_ recordID: CKRecord.ID, type: CKRecord.RecordType, scope: Scope) {
        let sheetID = Sheet.id(for: recordID.zoneID)
        let key = recordKey(recordID)
        systemFields[key] = nil
        guard var sheet = sheets[sheetID] else { return }
        switch type {
        case "Sheet":
            removeSheet(zoneID: recordID.zoneID, scope: scope)
            return
        case "Cell":
            guard let cell = CellKey(recordName: recordID.recordName) else { break }
            if hasPendingChange(recordID, scope: scope) {
                // Someone cleared a cell this device has unsent edits to: keep the edited fields, and save them as a new record.
                let merged = dirtyFields[key].map { Self.merge(local: sheet.content(at: cell), server: .empty, dirty: $0) } ?? sheet.content(at: cell)
                sheet.cells[cell] = merged.value
                sheet.styles[cell] = merged.style
                if merged.isEmpty {
                    engine(for: scope)?.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID), .deleteRecord(recordID)])
                    dirtyFields[key] = nil
                } else {
                    enqueueSave(recordID, scope: scope)
                }
            } else {
                dirtyFields[key] = nil
                sheet.cells[cell] = nil
                sheet.styles[cell] = nil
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

    /// Once a save lands, the fields it carried are no longer local-only. Fields edited again while it was in flight stay dirty
    /// and are sent again, since the engine clears the pending change when the earlier save succeeds.
    private func settleDirtyFields(_ record: CKRecord, scope: Scope) {
        let key = recordKey(record.recordID)
        guard var dirty = dirtyFields[key], let sheet = sheets[Sheet.id(for: record.recordID.zoneID)] else { return }
        switch record.recordType {
        case "Sheet":
            let widths = Self.columnWidths(from: record)
            dirty = dirty.filter { field in
                if field == "title" { return (record["title"] as? String ?? "") != sheet.title }
                if field.hasPrefix("w"), let col = Int(field.dropFirst()) { return widths[col] != sheet.columnWidths[col] }
                return false
            }
        case "Cell":
            guard let cell = CellKey(recordName: record.recordID.recordName) else { return }
            dirty = dirty.intersection(Self.changedFields(from: Self.content(from: record), to: sheet.content(at: cell)))
        default:
            dirty = []
        }
        dirtyFields[key] = dirty.isEmpty ? nil : dirty
        guard !dirty.isEmpty else { return }
        if let cell = CellKey(recordName: record.recordID.recordName), sheet.content(at: cell).isEmpty {
            enqueueDelete(record.recordID, scope: scope)
        } else {
            enqueueSave(record.recordID, scope: scope)
        }
    }

    private static func content(from record: CKRecord) -> CellContent {
        CellContent(
            value: record["value"] as? String,
            style: CellStyle(
                bold: (record["bold"] as? Bool) ?? false,
                italic: (record["italic"] as? Bool) ?? false,
                strikethrough: (record["strikethrough"] as? Bool) ?? false,
                format: (record["format"] as? String).flatMap(CellFormatKind.init(rawValue:))
            )
        ).normalized
    }

    private static func columnWidths(from record: CKRecord) -> [Int: Double] {
        guard let encoded = record["columnWidths"] as? String,
              let data = encoded.data(using: .utf8),
              let widths = try? JSONDecoder().decode([Int: Double].self, from: data) else { return [:] }
        return widths
    }

    private static func merge(local: CellContent, server: CellContent, dirty: Set<String>) -> CellContent {
        let mine = local.style ?? CellStyle()
        let theirs = server.style ?? CellStyle()
        return CellContent(
            value: dirty.contains("value") ? local.value : server.value,
            style: CellStyle(
                bold: dirty.contains("bold") ? mine.bold : theirs.bold,
                italic: dirty.contains("italic") ? mine.italic : theirs.italic,
                strikethrough: dirty.contains("strikethrough") ? mine.strikethrough : theirs.strikethrough,
                format: dirty.contains("format") ? mine.format : theirs.format
            )
        ).normalized
    }

    private func hasPendingChange(_ recordID: CKRecord.ID, scope: Scope) -> Bool {
        guard let changes = engine(for: scope)?.state.pendingRecordZoneChanges else { return false }
        return changes.contains(.saveRecord(recordID)) || changes.contains(.deleteRecord(recordID))
    }

    private func removeSheet(zoneID: CKRecordZone.ID, scope: Scope) {
        let sheetID = Sheet.id(for: zoneID)
        sheets[sheetID] = nil
        deletedSheetIDs.remove(sheetID)
        forgetLocalState(for: zoneID)
        dropPendingChanges(in: zoneID, scope: scope)
        if requestedSheetID == sheetID { requestedSheetID = nil }
    }

    private func forgetLocalState(for zoneID: CKRecordZone.ID) {
        let prefix = "\(zoneID.ownerName)|\(zoneID.zoneName)|"
        systemFields = systemFields.filter { !$0.key.hasPrefix(prefix) }
        dirtyFields = dirtyFields.filter { !$0.key.hasPrefix(prefix) }
        shareData[Sheet.id(for: zoneID)] = nil
    }

    private func handleFailedSaves(_ failures: [CKSyncEngine.Event.SentRecordZoneChanges.FailedRecordSave], engine: CKSyncEngine, scope: Scope) {
        var retries: [CKSyncEngine.PendingRecordZoneChange] = []
        var zones: [CKRecordZone] = []
        var reverts: [CKRecord.ID] = []
        for failure in failures {
            let recordID = failure.record.recordID
            switch failure.error.code {
            case .serverRecordChanged:
                // Someone else saved this record first: merge their fields with ours and send again.
                if let server = failure.error.serverRecord {
                    apply(server, scope: scope, force: true)
                }
                retries.append(.saveRecord(recordID))
            case .zoneNotFound:
                if scope == .private, sheets[Sheet.id(for: recordID.zoneID)] != nil {
                    zones.append(CKRecordZone(zoneID: recordID.zoneID))
                    systemFields[recordKey(recordID)] = nil
                    retries.append(.saveRecord(recordID))
                } else {
                    removeSheet(zoneID: recordID.zoneID, scope: scope)
                }
            case .userDeletedZone:
                // The user deleted this app's data from iCloud settings: don't bring it back.
                removeSheet(zoneID: recordID.zoneID, scope: scope)
            case .unknownItem:
                systemFields[recordKey(recordID)] = nil
                retries.append(.saveRecord(recordID))
            case .batchRequestFailed, .limitExceeded:
                // Another record in the same atomic batch failed, or the batch was too large: resend.
                retries.append(.saveRecord(recordID))
            case .permissionFailure:
                // Access was changed to view only: undo the local edit by taking the server's copy.
                reverts.append(recordID)
            case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable,
                 .notAuthenticated, .operationCancelled, .requestRateLimited:
                break
            default:
                log.error("Save failed for \(recordID.recordName): \(failure.error.localizedDescription)")
            }
        }
        if !zones.isEmpty { engine.state.add(pendingDatabaseChanges: zones.map { .saveZone($0) }) }
        if !retries.isEmpty { engine.state.add(pendingRecordZoneChanges: retries) }
        if !reverts.isEmpty { revertToServer(reverts, scope: scope) }
    }

    private func revertToServer(_ recordIDs: [CKRecord.ID], scope: Scope) {
        let cellIDs = recordIDs.filter { CellKey(recordName: $0.recordName) != nil }
        for id in recordIDs {
            dirtyFields[recordKey(id)] = nil
            engine(for: scope)?.state.remove(pendingRecordZoneChanges: [.saveRecord(id), .deleteRecord(id)])
        }
        guard !cellIDs.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let results = try await self.database(for: scope).records(for: cellIDs)
                for (id, result) in results {
                    switch result {
                    case .success(let record):
                        self.apply(record, scope: scope)
                    case .failure(let error as CKError) where error.code == .unknownItem:
                        self.applyDeletion(id, type: "Cell", scope: scope)
                    case .failure:
                        break
                    }
                }
                self.scheduleSave()
            } catch {
                self.log.error("Couldn't restore cells after a permission change: \(error.localizedDescription)")
            }
        }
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
            dirtyFields = [:]
            deletedSheetIDs = []
            requestedSheetID = nil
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
        var dirtyFields: [String: Set<String>]?
        var deletedSheetIDs: Set<String>?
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
        dirtyFields = snapshot.dirtyFields ?? [:]
        deletedSheetIDs = snapshot.deletedSheetIDs ?? []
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
        if ScreenshotMode.isActive { return }
        let snapshot = Snapshot(
            sheets: sheets.values.map { sheet in
                var copy = sheet
                copy.presences = [:]
                return copy
            },
            systemFields: systemFields,
            shareData: shareData,
            privateState: privateState,
            sharedState: sharedState,
            dirtyFields: dirtyFields,
            deletedSheetIDs: deletedSheetIDs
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
        guard let scope = engineScope(of: syncEngine) else { return }
        switch event {
        case .stateUpdate(let update):
            if scope == .private { privateState = update.stateSerialization } else { sharedState = update.stateSerialization }
            scheduleSave()
        case .accountChange(let change):
            handleAccountChange(change)
        case .fetchedDatabaseChanges(let changes):
            for deletion in changes.deletions { removeSheet(zoneID: deletion.zoneID, scope: scope) }
            scheduleSave()
        case .fetchedRecordZoneChanges(let changes):
            for modification in changes.modifications { apply(modification.record, scope: scope) }
            for deletion in changes.deletions { applyDeletion(deletion.recordID, type: deletion.recordType, scope: scope) }
            scheduleSave()
        case .sentRecordZoneChanges(let sent):
            for record in sent.savedRecords {
                systemFields[recordKey(record.recordID)] = record.encodedSystemFields
                settleDirtyFields(record, scope: scope)
            }
            for recordID in sent.deletedRecordIDs {
                let key = recordKey(recordID)
                systemFields[key] = nil
                guard let cell = CellKey(recordName: recordID.recordName) else { continue }
                if sheets[Sheet.id(for: recordID.zoneID)]?.content(at: cell).isEmpty ?? true {
                    dirtyFields[key] = nil
                } else {
                    // Typed into again while the delete was in flight.
                    enqueueSave(recordID, scope: scope)
                }
            }
            handleFailedSaves(sent.failedRecordSaves, engine: syncEngine, scope: scope)
            let deniedDeletes = sent.failedRecordDeletes.filter { $0.value.code == .permissionFailure }.map(\.key)
            if !deniedDeletes.isEmpty { revertToServer(deniedDeletes, scope: scope) }
            scheduleSave()
        case .sentDatabaseChanges(let sent):
            for zoneID in sent.deletedZoneIDs { deletedSheetIDs.remove(Sheet.id(for: zoneID)) }
            for failure in sent.failedZoneSaves {
                log.error("Zone save failed: \(failure.error.localizedDescription)")
            }
            scheduleSave()
        default:
            break
        }
    }

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard engineScope(of: syncEngine) != nil else { return nil }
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
