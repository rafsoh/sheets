import Combine
import SwiftUI
import UIKit

struct SheetView: View {
    let sheetID: String

    @Environment(SheetStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var selection: CellKey?
    @State private var draft = ""
    @State private var isFocused = false
    @State private var isEditingTitle = false
    @State private var promptText = ""
    @State private var isPromptFocused = false
    @State private var isGenerating = false
    @State private var isAIAvailable = SheetGenerator.isAvailable
    @State private var generateTask: Task<Void, Never>?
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
        isAIAvailable && sheet.canEdit && sheet.cells.isEmpty && selection == nil && !isGenerating && !isEditingTitle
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
                            onResizeColumn: { col, width in
                                store.setColumnWidth(sheetID, col: col, width: width)
                            },
                            onFill: { source, targets, forward in
                                if isFocused {
                                    commit(source)
                                    isFocused = false
                                }
                                store.fillCells(sheetID, from: source, targets: targets, forward: forward)
                            }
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
                                style: sheet.style(at: selection),
                                showsFormats: $showsFormats,
                                onMove: { move(rowBy: 0, colBy: $0) },
                                onStyle: { path in store.updateStyle(sheetID, selection) { $0[keyPath: path].toggle() } },
                                onFormat: { format in store.updateStyle(sheetID, selection) { $0.format = format } }
                            )
                            EditorBar(
                                cellName: selection.label,
                                text: $draft,
                                isFocused: $isFocused,
                                keyboardType: sheet.style(at: selection).format?.keyboardType ?? .default,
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
                    if isFocused {
                        commit(selection)
                        isFocused = false
                    }
                    isPromptFocused = false
                    showsShare = true
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .tint(Color.ink)
            }
        }
        .sheet(isPresented: $showsShare) {
            ShareSheetView(sheetID: sheetID)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.hidden)
        }
        .onAppear {
            isAIAvailable = SheetGenerator.isAvailable
            store.open(sheetID)
        }
        .onDisappear {
            generateTask?.cancel()
            if isFocused { commit(selection) }
            store.close(sheetID)
        }
        .onChange(of: selection) {
            showsFormats = false
            syncPresence()
        }
        .onChange(of: selection.map { sheet.cells[$0] ?? "" }) { _, stored in
            if !isFocused, let stored {
                draft = stored
            }
        }
        .onChange(of: draft) { if isFocused { syncPresence() } }
        .onChange(of: isFocused) { wasFocused, focused in
            if wasFocused, !focused {
                commit(selection)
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
        if isFocused {
            commit(selection)
            isFocused = false
        }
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
            let generated = await SheetGenerator.generate(from: submitted)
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
        if isFocused {
            commit(selection)
            isFocused = false
        }
        isPromptFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        dismiss()
    }

    private func tap(_ key: CellKey) {
        isPromptFocused = false
        if isFocused {
            commit(selection)
            selection = key
            draft = value(at: key)
        } else if selection == key {
            draft = value(at: key)
            isFocused = true
        } else {
            selection = key
            draft = value(at: key)
        }
    }

    private func move(rowBy rows: Int, colBy cols: Int) {
        guard let current = selection else { return }
        if isFocused { commit(current) }
        let next = CellKey(row: max(0, current.row + rows), col: max(0, current.col + cols))
        selection = next
        draft = value(at: next)
    }

    private func commit(_ key: CellKey?) {
        guard let key else { return }
        store.setCell(sheetID, key, to: draft)
    }

    private func value(at key: CellKey) -> String {
        store.sheets[sheetID]?.cells[key] ?? ""
    }

    private func syncPresence() {
        store.updatePresence(sheetID, cell: selection, typing: isFocused ? draft : nil)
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
