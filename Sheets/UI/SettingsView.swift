import StoreKit
import SwiftUI
import UIKit

enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let storageKey = "appearance"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    private var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }

    /// Overrides the style on every window, so sheets, covers and system share panels follow it too.
    func apply() {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = interfaceStyle
            }
        }
    }
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @AppStorage(Appearance.storageKey) private var appearance: Appearance = .system
    @State private var usesVerticalBar = VerticalBar.isActiveInKeyWindow

    private static let appStoreID = "6841656343"
    private static let reviewURL = URL(string: "https://apps.apple.com/app/id\(appStoreID)?action=write-review")!
    private static let sourceURL = URL(string: "https://github.com/rafsoh/sheets")!
    private static let issuesURL = URL(string: "https://github.com/rafsoh/sheets/issues")!

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if usesVerticalBar {
                    Text("Settings")
                        .font(.allo(17, .semibold))
                        .foregroundStyle(Color.ink)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 14)
                        .padding(.bottom, 6)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        appearanceCard
                        AISettingsCard()
                        TipJarCard()
                        aboutCard
                        version
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
            }
            .background(Color.canvas.ignoresSafeArea())
            .navigationTitle(usesVerticalBar ? "" : "Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackgroundVisibility(usesVerticalBar ? .hidden : .automatic, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
            .readsVerticalBar($usesVerticalBar)
        }
        .tint(Color.ink)
    }

    private var appearanceCard: some View {
        GroupedCard {
            HStack(spacing: 12) {
                RowIcon(name: "circle.lefthalf.filled")
                Text("Appearance")
                    .font(.allo(16, .semibold))
                    .foregroundStyle(Color.ink)
                Spacer(minLength: 8)
                Menu {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(appearance.title)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold))
                    }
                    .font(.allo(15, .medium))
                    .foregroundStyle(Color.ink2)
                }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 56)
        }
    }

    private var aboutCard: some View {
        GroupedCard {
            linkRow(icon: "star", title: "Rate Sheets", url: Self.reviewURL)
            RowDivider()
            linkRow(icon: "chevron.left.forwardslash.chevron.right", title: "Source code", url: Self.sourceURL)
            RowDivider()
            linkRow(icon: "exclamationmark.bubble", title: "Report a problem", url: Self.issuesURL)
        }
    }

    private func linkRow(icon: String, title: String, url: URL) -> some View {
        Button {
            openURL(url)
        } label: {
            RowLabel(icon: icon, title: title, accessory: "arrow.up.right")
        }
        .buttonStyle(.plain)
    }

    private var version: some View {
        let info = Bundle.main.infoDictionary
        let marketing = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String
        return Text(build.map { "Sheets \(marketing) (\($0))" } ?? "Sheets \(marketing)")
            .font(.allo(13.5))
            .foregroundStyle(Color.ink3)
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
    }
}

private struct TipJarCard: View {
    @Environment(\.purchase) private var purchase
    @State private var jar = TipJar.shared

    var body: some View {
        GroupedCard {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: jar.didTip ? "heart.fill" : "heart")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(jar.didTip ? Color.red : Color.ink)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: jar.didTip)
                    .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(jar.didTip ? "Thank you!" : "Tip jar")
                        .font(.allo(16, .semibold))
                        .foregroundStyle(Color.ink)
                    Text(jar.didTip
                         ? "Your tip helps keep Sheets free, open and ad-free."
                         : "Sheets is free and open source. If it’s useful to you, a tip helps keep it that way.")
                        .font(.allo(13.5))
                        .foregroundStyle(Color.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 5)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            tips
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 12)
        }
        .sensoryFeedback(.success, trigger: jar.didTip) { _, new in new }
        .task { await jar.load() }
        .alert("Couldn’t send tip", isPresented: Binding(get: { jar.errorMessage != nil }, set: { if !$0 { jar.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(jar.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var tips: some View {
        if !jar.products.isEmpty {
            HStack(spacing: 8) {
                ForEach(Array(jar.products.enumerated()), id: \.element.id) { index, product in
                    Button {
                        Task { await jar.tip(product, using: purchase) }
                    } label: {
                        TipTile(
                            symbol: Self.symbols[min(index, Self.symbols.count - 1)],
                            name: product.displayName,
                            price: product.displayPrice,
                            isBusy: jar.purchasingID == product.id
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(jar.purchasingID != nil)
                }
            }
        } else {
            Group {
                if jar.hasLoaded {
                    Text("Tips aren’t available right now.")
                        .font(.allo(14))
                        .foregroundStyle(Color.ink3)
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 84)
        }
    }

    private static let symbols = ["cup.and.saucer", "takeoutbag.and.cup.and.straw", "gift"]
}

private struct TipTile: View {
    let symbol: String
    let name: String
    let price: String
    let isBusy: Bool

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .medium))
                    .opacity(isBusy ? 0 : 1)
                if isBusy {
                    ProgressView()
                }
            }
            .frame(height: 24)
            .foregroundStyle(Color.ink)
            Text(name)
                .font(.allo(13.5, .medium))
                .foregroundStyle(Color.ink2)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(price)
                .font(.allo(15.5, .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color.chip, in: .rect(cornerRadius: 16, style: .continuous))
        .contentShape(.rect(cornerRadius: 16, style: .continuous))
    }
}
