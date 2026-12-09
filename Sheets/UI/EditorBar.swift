import SwiftUI

struct EditorBar: View {
    let cellName: String
    @Binding var text: String
    @Binding var isFocused: Bool
    let keyboardType: UIKeyboardType
    var isEnabled = true
    let onReturn: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(cellName)
                .font(.allo(14, .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.accentBlue)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 8)
                .frame(minWidth: 52, maxWidth: 120, minHeight: 40, maxHeight: 40)
                .fixedSize(horizontal: true, vertical: false)
                .background(Color.accentSoft, in: .capsule)

            FocusableTextField(
                text: $text,
                isFocused: $isFocused,
                font: .allo(17),
                placeholder: isEnabled ? "Type a value" : "View only",
                keyboardType: keyboardType,
                returnKey: .next,
                isEnabled: isEnabled,
                onReturn: onReturn
            )
            .frame(height: 40)

            if isFocused {
                Button {
                    isFocused = false
                } label: {
                    Image(systemName: "checkmark")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(Color.accentBlue, in: .circle)
                }
                .buttonStyle(.plain)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 7)
        .frame(height: 56)
        .glassEffect(.regular, in: .capsule)
        .animation(.snappy(duration: 0.25), value: isFocused)
    }
}
