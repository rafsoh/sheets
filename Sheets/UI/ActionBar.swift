import SwiftUI
import UIKit

enum ClearKind {
    case contents, formatting, all
}

/// Whole rows or columns are selected, so they can be inserted around or deleted.
enum LineSelection: Equatable {
    case rows(Int)
    case columns(Int)
}

enum SheetAction {
    case undo, redo
    case cut, copy, paste
    case clear(ClearKind)
    case toggle(WritableKeyPath<CellStyle, Bool>)
    case format(CellFormatKind?)
    case move(rows: Int, cols: Int)
    case insert(after: Bool)
    case deleteLines
    case fillMode(FillMode)
}

struct ActionBarState {
    var style: CellStyle
    var canEdit: Bool
    var canUndo: Bool
    var canRedo: Bool
    var lines: LineSelection?
    /// Set right after a fill, to switch it between a series and copies.
    var fillMode: FillMode?
}

struct ActionBar: View {
    let state: ActionBarState
    @Binding var showsFormats: Bool
    let onAction: (SheetAction) -> Void

    @State private var width: CGFloat = 0

    var body: some View {
        Group {
            if showsFormats {
                formats
                    .padding(.horizontal, 6)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                actions
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .glassEffect(.regular, in: .capsule)
        .animation(.snappy(duration: 0.28), value: showsFormats)
        .animation(.snappy(duration: 0.28), value: state.fillMode)
        .animation(.snappy(duration: 0.28), value: state.lines)
    }

    /// Scrolls sideways when the buttons don't fit, and centers them when they do.
    private var actions: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 3) {
                if let mode = state.fillMode, state.canEdit {
                    fillModeMenu(mode)
                    ActionSeparator()
                }
                if let lines = state.lines, state.canEdit {
                    linesMenu(lines)
                    ActionSeparator()
                }

                ActionButton(label: "Undo", isEnabled: state.canUndo) { onAction(.undo) } content: {
                    Image(systemName: "arrow.uturn.backward")
                }
                ActionButton(label: "Redo", isEnabled: state.canRedo) { onAction(.redo) } content: {
                    Image(systemName: "arrow.uturn.forward")
                }

                ActionSeparator()

                ActionButton(label: "Bold", isEnabled: state.canEdit, isActive: state.style.bold) { onAction(.toggle(\.bold)) } content: {
                    Image(systemName: "bold")
                }
                ActionButton(label: "Italic", isEnabled: state.canEdit, isActive: state.style.italic) { onAction(.toggle(\.italic)) } content: {
                    Image(systemName: "italic")
                }
                ActionButton(label: "Strikethrough", isEnabled: state.canEdit, isActive: state.style.strikethrough) { onAction(.toggle(\.strikethrough)) } content: {
                    Image(systemName: "strikethrough")
                }

                ActionSeparator()

                ActionButton(label: "Format", width: nil, isEnabled: state.canEdit, isActive: state.style.format != nil) { showsFormats = true } content: {
                    HStack(spacing: 4) {
                        if let format = state.style.format {
                            FormatGlyph(format: format)
                        } else {
                            Text("Format").font(.allo(15, .semibold))
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .opacity(0.6)
                    }
                    .fixedSize()
                    .padding(.horizontal, 10)
                }

                ActionSeparator()

                ActionButton(label: "Copy") { onAction(.copy) } content: {
                    Image(systemName: "doc.on.doc")
                }
                ActionButton(label: "Paste", isEnabled: state.canEdit) { onAction(.paste) } content: {
                    Image(systemName: "doc.on.clipboard")
                }
                ActionButton(label: "Cut", isEnabled: state.canEdit) { onAction(.cut) } content: {
                    Image(systemName: "scissors")
                }
                clearMenu

                ActionSeparator()

                ActionButton(label: "Move left") { onAction(.move(rows: 0, cols: -1)) } content: {
                    Image(systemName: "arrow.left")
                }
                ActionButton(label: "Move up") { onAction(.move(rows: -1, cols: 0)) } content: {
                    Image(systemName: "arrow.up")
                }
                ActionButton(label: "Move down") { onAction(.move(rows: 1, cols: 0)) } content: {
                    Image(systemName: "arrow.down")
                }
                ActionButton(label: "Move right") { onAction(.move(rows: 0, cols: 1)) } content: {
                    Image(systemName: "arrow.right")
                }
            }
            .padding(.horizontal, 6)
            .frame(minWidth: width, minHeight: 48, maxHeight: 48)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .clipShape(.capsule)
        .mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0), .black], startPoint: .leading, endPoint: .trailing).frame(width: 14)
                Color.black
                LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .leading, endPoint: .trailing).frame(width: 14)
            }
        }
    }

    private var clearMenu: some View {
        Menu {
            Button("Clear contents", systemImage: "eraser") { onAction(.clear(.contents)) }
            Button("Clear formatting", systemImage: "textformat") { onAction(.clear(.formatting)) }
            Button("Clear all", systemImage: "trash", role: .destructive) { onAction(.clear(.all)) }
        } label: {
            ActionChrome(width: 36, isEnabled: state.canEdit, isActive: false) {
                Image(systemName: "eraser")
            }
        } primaryAction: {
            onAction(.clear(.contents))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(!state.canEdit)
        .accessibilityLabel("Clear")
        .accessibilityHint("Clears the selected cells. Touch and hold for more options.")
    }

    private func linesMenu(_ lines: LineSelection) -> some View {
        Menu {
            switch lines {
            case .rows(let count):
                Button(count == 1 ? "Insert row above" : "Insert \(count) rows above", systemImage: "arrow.up") { onAction(.insert(after: false)) }
                Button(count == 1 ? "Insert row below" : "Insert \(count) rows below", systemImage: "arrow.down") { onAction(.insert(after: true)) }
                Button(count == 1 ? "Delete row" : "Delete \(count) rows", systemImage: "trash", role: .destructive) { onAction(.deleteLines) }
            case .columns(let count):
                Button(count == 1 ? "Insert column left" : "Insert \(count) columns left", systemImage: "arrow.left") { onAction(.insert(after: false)) }
                Button(count == 1 ? "Insert column right" : "Insert \(count) columns right", systemImage: "arrow.right") { onAction(.insert(after: true)) }
                Button(count == 1 ? "Delete column" : "Delete \(count) columns", systemImage: "trash", role: .destructive) { onAction(.deleteLines) }
            }
        } label: {
            ActionChrome(width: nil, isEnabled: true, isActive: true) {
                MenuChipLabel(title: lines.title)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }

    private func fillModeMenu(_ mode: FillMode) -> some View {
        Menu {
            Picker("Fill", selection: Binding(get: { mode }, set: { onAction(.fillMode($0)) })) {
                Label("Fill series", systemImage: "list.number").tag(FillMode.series)
                Label("Copy cells", systemImage: "square.on.square").tag(FillMode.copy)
            }
        } label: {
            ActionChrome(width: nil, isEnabled: true, isActive: true) {
                MenuChipLabel(title: mode == .series ? "Series" : "Copies")
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Fill options")
    }

    private var formats: some View {
        HStack(spacing: 4) {
            HStack(spacing: 0) {
                ForEach(CellFormatKind.allCases) { format in
                    let isActive = state.style.format == format
                    Button {
                        onAction(.format(isActive ? nil : format))
                        showsFormats = false
                    } label: {
                        FormatGlyph(format: format)
                            .foregroundStyle(isActive ? Color.accentBlue : Color.ink)
                            .frame(width: 48, height: 36)
                            .background(isActive ? Color.accentSoft : .clear, in: .capsule)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(format.title)
                }
            }
            ActionButton(label: "Close formats", width: 36) { showsFormats = false } content: {
                Image(systemName: "xmark")
            }
        }
    }
}

private extension LineSelection {
    var title: String {
        switch self {
        case .rows(let count): count == 1 ? "Row" : "\(count) rows"
        case .columns(let count): count == 1 ? "Column" : "\(count) columns"
        }
    }
}

private struct MenuChipLabel: View {
    let title: String

    var body: some View {
        HStack(spacing: 4) {
            Text(title).font(.allo(15, .semibold))
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 10, weight: .bold))
                .opacity(0.7)
        }
        .fixedSize()
        .padding(.horizontal, 12)
    }
}

private struct ActionChrome<Content: View>: View {
    var width: CGFloat?
    var isEnabled: Bool
    var isActive: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(isActive ? Color.accentBlue : Color.ink)
            .frame(width: width, height: 36)
            .background(isActive ? Color.accentSoft : .clear, in: .capsule)
            .contentShape(.capsule)
            .opacity(isEnabled ? 1 : 0.3)
    }
}

private struct ActionButton<Content: View>: View {
    let label: String
    var width: CGFloat? = 36
    var isEnabled = true
    var isActive = false
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        Button(action: action) {
            ActionChrome(width: width, isEnabled: isEnabled, isActive: isActive, content: content)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(label)
        .sensoryFeedback(.selection, trigger: isActive)
    }
}

private struct ActionSeparator: View {
    var body: some View {
        Color.ink.opacity(0.1)
            .frame(width: 1, height: 20)
            .padding(.horizontal, 3)
    }
}

private struct FormatGlyph: View {
    let format: CellFormatKind?

    var body: some View {
        switch format {
        case .date:
            Image(systemName: "calendar").font(.system(size: 16, weight: .semibold))
        case .text, nil:
            Text("Aa").font(.allo(16, .semibold))
        case .number:
            Text("12").font(.allo(16, .semibold)).monospacedDigit()
        case .currency:
            Text("$").font(.allo(16, .semibold))
        case .percent:
            Text("%").font(.allo(16, .semibold))
        }
    }
}
