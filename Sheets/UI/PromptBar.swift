import SwiftUI
import UIKit

/// Apple Intelligence palette matching Dime's glimmer.
enum IntelligenceStyle {
    static let colors: [Color] = [
        Color(uiColor: UIColor(hex: 0xFFB36B)),
        Color(uiColor: UIColor(hex: 0xFF6B8A)),
        Color(uiColor: UIColor(hex: 0xD17CFF)),
        Color(uiColor: UIColor(hex: 0x8C8CFF)),
        Color(uiColor: UIColor(hex: 0x5FC9FF)),
    ]

    static var ring: Gradient {
        Gradient(colors: colors + [colors[0]])
    }
}

/// Rotating Apple Intelligence gradient border around the sheet card while generating.
struct IntelligenceBorder<S: InsettableShape>: View {
    let shape: S

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let degrees = (timeline.date.timeIntervalSinceReferenceDate * 140).truncatingRemainder(dividingBy: 360)
            let gradient = AngularGradient(gradient: IntelligenceStyle.ring, center: .center, angle: .degrees(degrees))

            shape
                .strokeBorder(gradient, lineWidth: 2.5)
                .background {
                    shape
                        .strokeBorder(gradient, lineWidth: 5)
                        .blur(radius: 6)
                        .opacity(0.7)
                }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Blank-sheet Apple Intelligence prompt capsule shown only on empty sheets when no cell is selected.
struct PromptBar: View {
    @Binding var text: String
    @Binding var isFocused: Bool
    let onSubmit: () -> Void

    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(
                    isFocused || canSend
                        ? AnyShapeStyle(LinearGradient(colors: IntelligenceStyle.colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                        : AnyShapeStyle(Color.ink2)
                )
                .frame(width: 32, height: 40)
                .padding(.leading, 4)

            FocusableTextField(
                text: $text,
                isFocused: $isFocused,
                font: .allo(17),
                placeholder: "Describe a sheet",
                keyboardType: .default,
                returnKey: .send,
                onReturn: {
                    guard canSend else { return }
                    onSubmit()
                }
            )
            .frame(height: 40)

            if canSend {
                Button(action: onSubmit) {
                    Image(systemName: "arrow.up")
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
        .animation(.snappy(duration: 0.25), value: canSend)
    }
}
