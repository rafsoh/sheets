import SwiftUI

struct ActionBar: View {
    let style: CellStyle
    @Binding var showsFormats: Bool
    let onMove: (Int) -> Void
    let onStyle: (WritableKeyPath<CellStyle, Bool>) -> Void
    let onFormat: (CellFormatKind?) -> Void

    var body: some View {
        Group {
            if showsFormats {
                formats
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                actions
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .glassEffect(.regular, in: .capsule)
        .animation(.snappy(duration: 0.28), value: showsFormats)
    }

    private var actions: some View {
        HStack(spacing: 3) {
            ActionButton { onMove(-1) } label: { Image(systemName: "arrow.left") }
            ActionButton { onMove(1) } label: { Image(systemName: "arrow.right") }
            Spacer(minLength: 0)
            ActionSeparator()
            Spacer(minLength: 0)
            ActionButton(isActive: style.bold) { onStyle(\.bold) } label: { Image(systemName: "bold") }
            ActionButton(isActive: style.italic) { onStyle(\.italic) } label: { Image(systemName: "italic") }
            ActionButton(isActive: style.strikethrough) { onStyle(\.strikethrough) } label: { Image(systemName: "strikethrough") }
            Spacer(minLength: 0)
            ActionSeparator()
            Spacer(minLength: 0)
            ActionButton(width: nil, isActive: style.format != nil) { showsFormats = true } label: {
                HStack(spacing: 4) {
                    if let format = style.format {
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
        }
    }

    private var formats: some View {
        HStack(spacing: 4) {
            HStack(spacing: 0) {
                ForEach(CellFormatKind.allCases) { format in
                    let isActive = style.format == format
                    Button {
                        onFormat(isActive ? nil : format)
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
                }
            }
            ActionButton(width: 36) { showsFormats = false } label: { Image(systemName: "xmark") }
        }
    }
}

private struct ActionButton<Label: View>: View {
    var width: CGFloat? = 36
    var isActive = false
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isActive ? Color.accentBlue : Color.ink)
                .frame(width: width, height: 36)
                .background(isActive ? Color.accentSoft : .clear, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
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
