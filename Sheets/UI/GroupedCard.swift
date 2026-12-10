import SwiftUI

/// Rounded card and row building blocks shared by the Share and Settings sheets.
struct GroupedCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0, content: content)
            .background(Color.card, in: .rect(cornerRadius: 22, style: .continuous))
    }
}

struct RowDivider: View {
    var body: some View {
        Color.hairline.frame(height: 1).padding(.leading, 60)
    }
}

struct RowIcon: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(Color.ink)
            .frame(width: 32, height: 32)
    }
}

struct RowLabel: View {
    let icon: String
    let title: String
    var isBusy = false
    /// Optional trailing symbol, such as `arrow.up.right` for a row that leaves the app.
    var accessory: String?

    var body: some View {
        HStack(spacing: 12) {
            RowIcon(name: icon)
            Text(title)
                .font(.allo(16, .semibold))
                .foregroundStyle(Color.ink)
            Spacer(minLength: 0)
            if isBusy {
                ProgressView()
            } else if let accessory {
                Image(systemName: accessory)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.ink3)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 56)
        .contentShape(.rect)
    }
}
