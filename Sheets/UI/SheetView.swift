import Combine
import SwiftUI
import UIKit

struct SheetView: View {
    let sheetID: String

    @Environment(SheetStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var selection: GridSelection?
    @State private var history = EditHistory()
    /// The last fill while it is still selected, so the toolbar can switch it between a series and copies.
    @State private var lastFill: (request: FillRequest, result: GridSelection, entryID: UUID)?
    @State private var draft = ""
    @State private var isFocused = false
    @State private var isEditingTitle = false
    @State private var promptText = ScreenshotMode.promptText
    @State private var isPromptFocused = false
    @State private var isGenerating = false
    @State private var isAIAvailable = SheetGenerator.isAvailable
    @State private var generateTask: Task<Void, Never>?
    @State private var generationError: String?
    @State private var isDismissing = false
    @State private var cardFrame: CGRect = .zero
    @State private var fullHeight: CGFloat = 0
    @State private var keyboardHeight: CGFloat = 0
    @State private var topInset: CGFloat = 0
    @State private var windowTopInset: CGFloat = DisplayCorners.safeAreaTop
    @State private var barFrame: CGRect = .zero
    @State private var showsFormats = false
    @State private var showsShare = false
    @State private var usesVerticalBar = VerticalBar.isActiveInKeyWindow

    private static let cardTopRadius: CGFloat = 32
    private static var lastKeyboardHeight: CGFloat = 336
    private static let barHeight: CGFloat = 56

    /// Hides the header title/row while editing a cell or typing a prompt so the grid maximizes vertical space.
    private var hidesHeader: Bool { isFocused || isPromptFocused }

    private var desiredTop: CGFloat {
        if usesVerticalBar {
            return max(windowTopInset, 8)
        }
        if hidesHeader {
            return windowTopInset + 4
        }
        return max(topInset, windowTopInset) + 4
    }

    private func showsPromptBar(_ sheet: Sheet) -> Bool {
        let available = isAIAvailable || ScreenshotMode.screen == .prompt
        return available && sheet.canEdit && sheet.cells.isEmpty && selection == nil && !isGenerating && !isEditingTitle
    }

    var body: some View {
        if let sheet = store.sheets[sheetID] {
            content(sheet)
        } else {
            Color.canvas.ignoresSafeArea().onAppear { dismiss() }
        }
    }

    private func content(_ sheet: Sheet) -> some View {
        let shape = cardShape
        let gridHeight = max(fullHeight, cardFrame.height)
        let promptVisible = showsPromptBar(sheet)
        let hasBottomBar = selection != nil || promptVisible
        return GeometryReader { proxy in
            let globalFrame = proxy.frame(in: .global)
            let screenMaxY = DisplayCorners.bounds.maxY > 0 ? DisplayCorners.bounds.maxY : globalFrame.maxY
            let topPad = max(0, desiredTop - globalFrame.minY)
            let bottomPad = max(8, 8 + keyboardHeight - max(0, screenMaxY - globalFrame.maxY))

            VStack(spacing: 8) {
                if usesVerticalBar && !hidesHeader {
                    TitleField(
                        title: sheet.title,
                        isEditing: $isEditingTitle,
                        onBeginEditing: beginTitleEditing,
                        onCommit: { store.rename(sheetID, to: $0) }
                    )
                    .frame(maxWidth: .infinity)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                Color.clear
                    .overlay(alignment: .top) {
                        GridSurface(
                            sheet: sheet,
                            selection: selection,
                            editingText: isFocused ? draft : nil,
                            peers: store.peers(in: sheetID),
                            bottomInset: (hasBottomBar ? 12 : 44) + gridHeight - cardFrame.height,
                            onTap: tap,
                            onSelect: selectFromGrid,
                            onResizeColumn: { col, width in
                                store.setColumnWidth(sheetID, col: col, width: width)
                            },
                            onFill: fill
                        )
                        .frame(height: gridHeight)
                    }
                .background(Color.card)
                .clipShape(shape)
                .overlay {
                    if isGenerating {
                        IntelligenceBorder(shape: shape)
                            .transition(.opacity)
                    } else {
                        shape.stroke(Color.hairline, lineWidth: 1)
                    }
                }
                .shadow(color: .black.opacity(0.05), radius: 16, y: 6)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { cardFrame = $0 }

                if let selection {
                    GlassEffectContainer(spacing: 8) {
                        VStack(spacing: 8) {
                            ActionBar(
                                state: actionState(sheet, selection),
                                showsFormats: $showsFormats,
                                onAction: perform
                            )
                            EditorBar(
                                cellName: selection.label,
                                text: $draft,
                                isFocused: $isFocused,
                                keyboardType: sheet.style(at: selection.active).format?.keyboardType ?? .default,
                                isEnabled: sheet.canEdit,
                                onReturn: { move(rowBy: 1, colBy: 0) }
                            )
                        }
                    }
                    .padding(.horizontal, barSideInset - 8)
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { barFrame = $0 }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if promptVisible {
                    PromptBar(
                        text: $promptText,
                        isFocused: $isPromptFocused,
                        onSubmit: submitPrompt
                    )
                    .padding(.horizontal, barSideInset - 8)
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { barFrame = $0 }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, topPad)
            .padding(.bottom, bottomPad)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea([.container, .keyboard], edges: [.top, .bottom])
        .background {
            GeometryReader { safeProxy in
                Color.clear
                    .onAppear { measure(safeProxy) }
                    .onChange(of: safeProxy.size) { measure(safeProxy) }
                    .onChange(of: safeProxy.safeAreaInsets) { measure(safeProxy) }
            }
        }
        .readsVerticalBar($usesVerticalBar)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard !isDismissing, let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.35
            let height = max(0, DisplayCorners.bounds.maxY - end.minY)
            if height > 0 { Self.lastKeyboardHeight = height }
            setKeyboardHeight(height, duration: duration)
        }
        .background(Color.canvas.ignoresSafeArea())
        .animation(.snappy(duration: 0.3), value: selection == nil)
        .animation(.snappy(duration: 0.3), value: promptVisible)
        .animation(.easeInOut(duration: 0.35), value: isGenerating)
        .animation(.spring(duration: 0.35, bounce: 0), value: hidesHeader)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        .toolbarVisibility(!usesVerticalBar && hidesHeader ? .hidden : .visible, for: .navigationBar)
        .toolbar {
            if !usesVerticalBar {
                ToolbarItem(placement: .principal) {
                    TitleField(
                        title: sheet.title,
                        isEditing: $isEditingTitle,
                        onBeginEditing: beginTitleEditing,
                        onCommit: { store.rename(sheetID, to: $0) }
                    )
                }
                .sharedBackgroundVisibility(.hidden)
            }
            ToolbarItem(placement: .topBarLeading) {
                Button(role: .close) {
                    closeSheet()
                }
                .tint(Color.ink)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    endEditing()
                    isPromptFocused = false
                    isEditingTitle = false
                    showsShare = true
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .tint(Color.ink)
            }
        }
        .sheet(isPresented: $showsShare) {
            ShareSheetView(sheetID: sheetID)
                .presentationDetents(ScreenshotMode.showsShare ? [.large] : [.medium, .large])
                .presentationDragIndicator(.hidden)
        }
        .alert(
            "Couldn’t make the sheet",
            isPresented: Binding(get: { generationError != nil }, set: { if !$0 { generationError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(generationError ?? "")
        }
        .onAppear {
            isAIAvailable = SheetGenerator.isAvailable
            store.open(sheetID)
            if let selection = ScreenshotMode.initialSelection {
                select(selection)
            }
            if ScreenshotMode.showsShare {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(500))
                    showsShare = true
                }
            }
        }
        .onDisappear {
            generateTask?.cancel()
            if isFocused { commit() }
            store.close(sheetID)
        }
        .onChange(of: selection) { _, next in
            showsFormats = false
            if let fill = lastFill, next != fill.result { lastFill = nil }
            syncPresence()
        }
        .onChange(of: selection.map { sheet.cells[$0.active] ?? "" }) { _, stored in
            if !isFocused, let stored {
                draft = stored
            }
        }
        .onChange(of: draft) { if isFocused { syncPresence() } }
        .onChange(of: isFocused) { wasFocused, focused in
            if wasFocused, !focused {
                commit()
            }
            if !isDismissing {
                setKeyboardHeight((focused || isPromptFocused) ? Self.lastKeyboardHeight : 0, duration: 0.38)
            }
            syncPresence()
        }
        .onChange(of: isPromptFocused) { _, focused in
            if !isDismissing {
                setKeyboardHeight((focused || isFocused) ? Self.lastKeyboardHeight : 0, duration: 0.38)
            }
        }
    }

    private var cardShape: UnevenRoundedRectangle {
        let screen = DisplayCorners.bounds
        let bottomGap = screen.maxY - cardFrame.maxY
        let gap = usesVerticalBar ? max(8, bottomGap) : max(cardFrame.minX, bottomGap)
        let bottom = cardFrame == .zero || screen == .zero
            ? Self.cardTopRadius
            : DisplayCorners.concentricRadius(gap: gap, minimum: Self.cardTopRadius)
        return UnevenRoundedRectangle(
            topLeadingRadius: Self.cardTopRadius,
            bottomLeadingRadius: bottom,
            bottomTrailingRadius: bottom,
            topTrailingRadius: Self.cardTopRadius,
            style: .continuous
        )
    }

    private var barSideInset: CGFloat {
        let screen = DisplayCorners.bounds
        guard !usesVerticalBar, barFrame != .zero, screen != .zero else { return 8 }
        return DisplayCorners.capsuleSideInset(
            bottomGap: screen.maxY - barFrame.maxY,
            capsuleRadius: Self.barHeight / 2,
            gap: 8
        )
    }

    /// The navigation bar reports a shorter safe area while the keyboard is up or hidden, so the nav top inset is only taken while visible and unfocused.
    private func measure(_ proxy: GeometryProxy) {
        let windowTop = DisplayCorners.safeAreaTop
        if windowTop > 0 || usesVerticalBar {
            windowTopInset = windowTop
        }
        if keyboardHeight == 0, !hidesHeader, proxy.safeAreaInsets.top > 0 {
            topInset = proxy.safeAreaInsets.top
        }
        let screenHeight = DisplayCorners.bounds.height > 0 ? DisplayCorners.bounds.height : proxy.size.height
        fullHeight = max(0, screenHeight - windowTopInset - 12)
    }

    /// Follows the keyboard with a critically damped spring over its own duration, so the card, bars and grid move with it as one.
    /// Focus changes call this before the keyboard notification arrives, using the last known height, so the layout leaves with the keyboard rather than after it.
    private func setKeyboardHeight(_ height: CGFloat, duration: Double) {
        guard height != keyboardHeight else { return }
        withAnimation(.spring(duration: max(duration, 0.25), bounce: 0)) {
            keyboardHeight = height
        }
    }

    private func beginTitleEditing() {
        endEditing()
        isPromptFocused = false
        showsFormats = false
        selection = nil
    }

    private func submitPrompt() {
        let submitted = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !submitted.isEmpty, !isGenerating else { return }
        isPromptFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        isGenerating = true
        generateTask?.cancel()
        generateTask = Task {
            let generated: SheetDraft?
            do {
                generated = try await SheetGenerator.generate(from: submitted)
            } catch {
                guard !Task.isCancelled else { return }
                isGenerating = false
                generateTask = nil
                generationError = error.localizedDescription
                return
            }
            guard !Task.isCancelled else { return }
            if let generated, store.sheets[sheetID]?.cells.isEmpty == true {
                store.populateGeneratedSheet(sheetID, draft: generated)
                promptText = ""
                UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            }
            isGenerating = false
            generateTask = nil
        }
    }

    private func closeSheet() {
        isDismissing = true
        generateTask?.cancel()
        endEditing()
        isPromptFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        dismiss()
    }

    // MARK: - Selection

    private func tap(_ key: CellKey) {
        isPromptFocused = false
        isEditingTitle = false
        if isFocused {
            // Keep the keyboard up and carry on typing in the tapped cell.
            commit()
            select(.cell(key))
        } else if selection?.active == key {
            select(.cell(key))
            if store.sheets[sheetID]?.canEdit == true {
                isFocused = true
            }
        } else {
            select(.cell(key))
        }
    }

    /// Header taps, long-press range drags and fills choose ranges, which end any typing.
    private func selectFromGrid(_ next: GridSelection) {
        isPromptFocused = false
        isEditingTitle = false
        endEditing()
        select(next)
    }

    private func select(_ next: GridSelection) {
        selection = next
        draft = value(at: next.active)
    }

    private func move(rowBy rows: Int, colBy cols: Int) {
        guard let current = selection?.active else { return }
        if isFocused { commit() }
        select(.cell(CellKey(row: max(0, current.row + rows), col: max(0, current.col + cols))))
    }

    // MARK: - Editing

    private func endEditing() {
        guard isFocused else { return }
        commit()
        isFocused = false
    }

    private func commit() {
        guard let key = selection?.active, let sheet = store.sheets[sheetID] else { return }
        var content = sheet.content(at: key)
        content.value = draft
        record(SheetEdit(cells: [key: content]))
    }

    /// Applies an edit and records it for undo. Returns whether anything changed.
    @discardableResult
    private func record(_ edit: SheetEdit, selectionAfter: GridSelection? = nil, selectionBefore: GridSelection?? = nil) -> UUID? {
        let before = selectionBefore ?? selection
        guard let inverse = store.apply(edit, to: sheetID) else { return nil }
        // Redo replays only what actually changed, so it never overwrites a collaborator's untouched cells.
        var redo = SheetEdit()
        for key in inverse.cells.keys { redo.cells[key] = edit.cells[key] ?? .empty }
        if inverse.columnWidths != nil { redo.columnWidths = edit.columnWidths }
        let entry = EditHistory.Entry(undo: inverse, redo: redo, selectionBefore: before, selectionAfter: selectionAfter ?? selection)
        history.record(entry)
        lastFill = nil
        if let selectionAfter { selection = selectionAfter }
        refreshDraft()
        return entry.id
    }

    /// Keeps the editor bar in step with the active cell after an edit, unless the person is typing in it.
    private func refreshDraft() {
        guard !isFocused, let key = selection?.active else { return }
        draft = value(at: key)
    }

    private func undo() {
        endEditing()
        guard let entry = history.popUndo() else { return }
        store.apply(entry.undo, to: sheetID)
        lastFill = nil
        if let restored = entry.selectionBefore { selection = restored }
        refreshDraft()
    }

    private func redo() {
        endEditing()
        guard let entry = history.popRedo() else { return }
        store.apply(entry.redo, to: sheetID)
        lastFill = nil
        if let restored = entry.selectionAfter { selection = restored }
        refreshDraft()
    }

    // MARK: - Toolbar

    private func actionState(_ sheet: Sheet, _ selection: GridSelection) -> ActionBarState {
        var lines: LineSelection?
        if selection.isWholeRows, let rows = selection.rows {
            lines = .rows(rows.count)
        } else if selection.isWholeColumns, let cols = selection.cols {
            lines = .columns(cols.count)
        }
        return ActionBarState(
            style: combinedStyle(sheet, selection),
            canEdit: sheet.canEdit,
            canUndo: history.canUndo && sheet.canEdit,
            canRedo: history.canRedo && sheet.canEdit,
            lines: lines,
            fillMode: lastFill.map { $0.request.mode }
        )
    }

    /// A style shows as on only when every filled cell in the selection has it.
    private func combinedStyle(_ sheet: Sheet, _ selection: GridSelection) -> CellStyle {
        guard !selection.isSingleCell else { return sheet.style(at: selection.active) }
        let keys = sheet.occupiedKeys(in: selection)
        guard !keys.isEmpty else { return sheet.style(at: selection.active) }
        let styles = keys.map { sheet.style(at: $0) }
        let formats = Set(styles.map(\.format))
        return CellStyle(
            bold: styles.allSatisfy(\.bold),
            italic: styles.allSatisfy(\.italic),
            strikethrough: styles.allSatisfy(\.strikethrough),
            format: formats.count == 1 ? (formats.first ?? nil) : nil
        )
    }

    private func perform(_ action: SheetAction) {
        guard let sheet = store.sheets[sheetID], let current = selection else { return }
        switch action {
        case .undo:
            undo()
        case .redo:
            redo()
        case .copy:
            if isFocused { commit() }
            copy(current)
        case .cut:
            endEditing()
            copy(current)
            clear(.all)
        case .paste:
            endEditing()
            paste()
        case .clear(let kind):
            endEditing()
            clear(kind)
        case .toggle(let path):
            let isOn = combinedStyle(sheet, current)[keyPath: path]
            restyle { $0[keyPath: path] = !isOn }
        case .format(let format):
            restyle { $0.format = format }
        case .move(let rows, let cols):
            move(rowBy: rows, colBy: cols)
        case .insert(let after):
            endEditing()
            insertLines(after: after)
        case .deleteLines:
            endEditing()
            deleteLines()
        case .fillMode(let mode):
            changeFillMode(to: mode)
        }
    }

    private func restyle(_ change: (inout CellStyle) -> Void) {
        guard let sheet = store.sheets[sheetID], let current = selection else { return }
        var edit = SheetEdit()
        for key in sheet.styleTargets(in: current) {
            var content = sheet.content(at: key)
            var style = content.style ?? CellStyle()
            change(&style)
            content.style = style
            edit.cells[key] = content
        }
        // Typing continues in the active cell, so only the style is committed here.
        record(edit)
    }

    private func clear(_ kind: ClearKind) {
        guard let sheet = store.sheets[sheetID], let current = selection else { return }
        var edit = SheetEdit()
        for key in sheet.occupiedKeys(in: current) {
            var content = sheet.content(at: key)
            switch kind {
            case .contents: content.value = nil
            case .formatting: content.style = nil
            case .all: content = .empty
            }
            edit.cells[key] = content
        }
        record(edit)
    }

    private func copy(_ current: GridSelection) {
        guard let sheet = store.sheets[sheetID] else { return }
        SheetClipboard.copy(sheet.grid(of: current))
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }

    /// Pastes at the selection's top-left. A single copied cell fills a whole selected block, as in other spreadsheets.
    private func paste() {
        guard let sheet = store.sheets[sheetID], let current = selection, let clip = SheetClipboard.read(),
              let firstRow = clip.grid.first, !firstRow.isEmpty else { return }
        let origin = current.topLeft
        var edit = SheetEdit()
        func content(_ copied: CellContent, at key: CellKey) -> CellContent {
            // Text from other apps takes on the target cell's formatting.
            clip.includesStyles ? copied : CellContent(value: copied.value, style: sheet.styles[key])
        }
        let after: GridSelection
        if clip.grid.count == 1, firstRow.count == 1, current.isRange, !current.isSingleCell {
            for key in sheet.styleTargets(in: current) {
                edit.cells[key] = content(firstRow[0], at: key)
            }
            after = current
        } else {
            let width = clip.grid.map(\.count).max() ?? 1
            for (r, row) in clip.grid.enumerated() {
                for c in 0..<width {
                    let key = CellKey(row: origin.row + r, col: origin.col + c)
                    edit.cells[key] = content(c < row.count ? row[c] : .empty, at: key)
                }
            }
            let end = CellKey(row: origin.row + clip.grid.count - 1, col: origin.col + width - 1)
            after = .range(origin, end, active: origin)
        }
        record(edit, selectionAfter: after)
    }

    private func insertLines(after: Bool) {
        guard let sheet = store.sheets[sheetID], let current = selection else { return }
        if let rows = current.rows, current.cols == nil {
            let index = after ? rows.upperBound + 1 : rows.lowerBound
            record(sheet.insertingRows(at: index, count: rows.count), selectionAfter: .wholeRows(index, index + rows.count - 1))
        } else if let cols = current.cols, current.rows == nil {
            let index = after ? cols.upperBound + 1 : cols.lowerBound
            record(sheet.insertingColumns(at: index, count: cols.count), selectionAfter: .wholeColumns(index, index + cols.count - 1))
        }
    }

    private func deleteLines() {
        guard let sheet = store.sheets[sheetID], let current = selection else { return }
        if let rows = current.rows, current.cols == nil {
            record(sheet.deletingRows(rows))
        } else if let cols = current.cols, current.rows == nil {
            record(sheet.deletingColumns(cols))
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    // MARK: - Fill

    private func fill(_ request: FillRequest) {
        isPromptFocused = false
        isEditingTitle = false
        endEditing()
        guard let sheet = store.sheets[sheetID] else { return }
        let active = selection?.active ?? CellKey(row: request.rows.lowerBound, col: request.cols.lowerBound)
        let result = GridSelection.range(rows: request.resultRows, cols: request.resultCols, active: active)
        let plan = CellAutoFill.plan(request, cells: sheet.cells, styles: sheet.styles)
        let entryID = record(SheetEdit(cells: plan), selectionAfter: result)
        // The filled block stays selected, so the toolbar acts on all of it.
        select(result)
        if let entryID {
            lastFill = (request, result, entryID)
        }
    }

    /// Swaps the last fill between a series and plain copies, as one undo step.
    private func changeFillMode(to mode: FillMode) {
        guard var fill = lastFill, fill.request.mode != mode,
              history.lastUndoID == fill.entryID,
              let entry = history.discardLastUndo() else { return }
        store.apply(entry.undo, to: sheetID)
        guard let sheet = store.sheets[sheetID] else { return }
        fill.request.mode = mode
        let plan = CellAutoFill.plan(fill.request, cells: sheet.cells, styles: sheet.styles)
        if let entryID = record(SheetEdit(cells: plan), selectionAfter: fill.result, selectionBefore: .some(entry.selectionBefore)) {
            lastFill = (fill.request, fill.result, entryID)
        }
    }

    private func value(at key: CellKey) -> String {
        store.sheets[sheetID]?.cells[key] ?? ""
    }

    private func syncPresence() {
        store.updatePresence(sheetID, cell: selection?.active, typing: isFocused ? draft : nil)
    }
}

/// Undo and redo for one open sheet. Each entry remembers the selection on either side so undo puts the cursor back too.
struct EditHistory {
    struct Entry: Identifiable {
        let id = UUID()
        var undo: SheetEdit
        var redo: SheetEdit
        var selectionBefore: GridSelection?
        var selectionAfter: GridSelection?
    }

    private static let limit = 200

    private(set) var undoStack: [Entry] = []
    private(set) var redoStack: [Entry] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var lastUndoID: UUID? { undoStack.last?.id }

    mutating func record(_ entry: Entry) {
        undoStack.append(entry)
        if undoStack.count > Self.limit { undoStack.removeFirst(undoStack.count - Self.limit) }
        redoStack.removeAll()
    }

    mutating func popUndo() -> Entry? {
        guard let entry = undoStack.popLast() else { return nil }
        redoStack.append(entry)
        return entry
    }

    mutating func popRedo() -> Entry? {
        guard let entry = redoStack.popLast() else { return nil }
        undoStack.append(entry)
        return entry
    }

    /// Removes the last entry without making it redoable, for replacing it.
    mutating func discardLastUndo() -> Entry? {
        undoStack.popLast()
    }
}

/// Copies ranges as tab-separated text that other spreadsheet apps paste, and keeps styles for pastes within Sheets.
@MainActor
enum SheetClipboard {
    private static var stored: (changeCount: Int, grid: [[CellContent]])?

    static func copy(_ grid: [[CellContent]]) {
        let pasteboard = UIPasteboard.general
        pasteboard.string = TSV.encode(grid.map { row in row.map { $0.value ?? "" } })
        stored = (pasteboard.changeCount, grid)
    }

    /// Reads the clipboard. Content copied in Sheets is recognized without reading the pasteboard, so it pastes without a prompt.
    static func read() -> (grid: [[CellContent]], includesStyles: Bool)? {
        let pasteboard = UIPasteboard.general
        if let stored, stored.changeCount == pasteboard.changeCount {
            return (stored.grid, true)
        }
        guard pasteboard.hasStrings, let text = pasteboard.string else { return nil }
        return (TSV.decode(text).map { row in row.map { CellContent(value: $0) } }, false)
    }
}

private struct TitleField: View {
    let title: String
    @Binding var isEditing: Bool
    let onBeginEditing: () -> Void
    let onCommit: (String) -> Void

    @State private var draft = ""

    var body: some View {
        ZStack {
            Capsule()
                .fill(.clear)
                .glassEffect(.regular, in: .capsule)
                .opacity(isEditing ? 1 : 0)
                .scaleEffect(isEditing ? 1 : 0.94)

            if isEditing {
                FocusableTextField(
                    text: $draft,
                    isFocused: $isEditing,
                    font: .allo(17, .semibold),
                    alignment: .center,
                    placeholder: "Untitled",
                    returnKey: .done,
                    onReturn: { isEditing = false }
                )
                .padding(.horizontal, 18)
                .transition(.identity)
            } else {
                Button {
                    onBeginEditing()
                    draft = title
                    isEditing = true
                } label: {
                    Text(title.isEmpty ? "Untitled" : title)
                        .font(.allo(17, .semibold))
                        .foregroundStyle(title.isEmpty ? Color.ink2 : Color.ink)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .transition(.identity)
            }
        }
        .frame(width: 220, height: 40)
        .animation(.snappy(duration: 0.22), value: isEditing)
        .onChange(of: isEditing) { wasEditing, editing in
            if wasEditing, !editing {
                onCommit(draft.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }
}
