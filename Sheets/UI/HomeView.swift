import SwiftUI

struct HomeView: View {
    @Environment(SheetStore.self) private var store
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var openSheetID: String?
    @State private var sharingSheetID: String?
    @State private var showsSettings = ScreenshotMode.showsSettings
    @State private var usesVerticalBar = VerticalBar.isActiveInKeyWindow

    private var columns: [GridItem] {
        let count = horizontalSizeClass == .regular ? 3 : 2
        return Array(repeating: GridItem(.flexible(), spacing: 14), count: count)
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.sortedSheets.isEmpty {
                    VStack(spacing: 5) {
                        Text("No sheets yet")
                            .font(.allo(17, .semibold))
                            .foregroundStyle(Color.ink2)
                        Text("Tap + to start a new one")
                            .font(.allo(14.5))
                            .foregroundStyle(Color.ink3)
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 22) {
                            ForEach(store.sortedSheets) { sheet in
                                Button {
                                    openSheetID = sheet.id
                                } label: {
                                    SheetTile(sheet: sheet)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("Share", systemImage: "square.and.arrow.up") {
                                        sharingSheetID = sheet.id
                                    }
                                    Button(role: .destructive) {
                                        store.deleteSheet(sheet.id)
                                    } label: {
                                        Label {
                                            Text(sheet.scope == .private ? "Delete" : "Leave")
                                        } icon: {
                                            Image(systemName: "trash")
                                                .foregroundStyle(.red)
                                        }
                                    }
                                    .tint(.red)
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                        .padding(.bottom, 24)
                    }
                }
            }
            .background(Color.canvas.ignoresSafeArea())
            .toolbarVisibility(usesVerticalBar ? .visible : .hidden, for: .navigationBar)
            .toolbar {
                if usesVerticalBar {
                    ToolbarItem(placement: .topBarLeading) {
                        settingsButton
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("New sheet", systemImage: "plus") {
                            openSheetID = store.createSheet().id
                        }
                    }
                } else {
                    ToolbarItem(placement: .bottomBar) {
                        settingsButton
                    }
                    ToolbarSpacer(.flexible, placement: .bottomBar)
                    ToolbarItem(placement: .bottomBar) {
                        Button("New sheet", systemImage: "plus") {
                            openSheetID = store.createSheet().id
                        }
                    }
                }
            }
            .tint(Color.ink)
        }
        .readsVerticalBar($usesVerticalBar)
        .environment(\.usesVerticalBar, usesVerticalBar)
        .onChange(of: store.requestedSheetID, initial: true) { _, requested in
            // A share link was accepted: open that sheet.
            guard let requested else { return }
            store.requestedSheetID = nil
            sharingSheetID = nil
            openSheetID = requested
        }
        .fullScreenCover(isPresented: Binding(get: { openSheetID != nil }, set: { if !$0 { openSheetID = nil } })) {
            if let openSheetID {
                NavigationStack {
                    SheetView(sheetID: openSheetID)
                }
                .id(openSheetID)
                .ignoresSafeArea(.keyboard)
            }
        }
        .sheet(isPresented: Binding(get: { sharingSheetID != nil }, set: { if !$0 { sharingSheetID = nil } })) {
            if let sharingSheetID {
                ShareSheetView(sheetID: sharingSheetID)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.hidden)
            }
        }
        .sheet(isPresented: $showsSettings) {
            SettingsView()
                .presentationDetents([.large])
                .presentationDragIndicator(.hidden)
        }
    }

    private var settingsButton: some View {
        Button("Settings", systemImage: "gearshape") {
            showsSettings = true
        }
    }
}

struct SheetTile: View {
    let sheet: Sheet

    private let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)

    var body: some View {
        MiniGrid(sheet: sheet)
            .frame(maxWidth: .infinity)
            .frame(height: 176, alignment: .top)
            .overlay(alignment: .bottom) {
                HStack(spacing: 8) {
                    Text(sheet.displayTitle)
                        .font(.allo(15.5, .semibold))
                        .foregroundStyle(Color.ink)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    AvatarStack(people: sheet.others, size: 22, ring: .card)
                }
                .padding(.horizontal, 14)
                .padding(.top, 74)
                .padding(.bottom, 13)
                .background { TileFade() }
            }
            .background(Color.card)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.hairline) }
            .shadow(color: .black.opacity(0.06), radius: 14, y: 6)
            .contentShape(shape)
    }
}

/// Smooth card-colored gradient fade behind the title so preview rows dissolve cleanly with no blur.
private struct TileFade: View {
    var body: some View {
        LinearGradient(
            stops: [
                .init(color: Color.card.opacity(0), location: 0),
                .init(color: Color.card.opacity(0.35), location: 0.35),
                .init(color: Color.card.opacity(0.85), location: 0.65),
                .init(color: Color.card, location: 0.85),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

private struct MiniGrid: View {
    let sheet: Sheet

    private let columnShares: [CGFloat] = [0.56, 0.44]

    private var hasPreviewText: Bool {
        sheet.cells.contains { key, value in
            key.row < 5 && key.col < 2 && !value.isEmpty
        }
    }

    var body: some View {
        if !hasPreviewText {
            EmptyMiniGrid()
        } else {
            GeometryReader { geometry in
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(0..<5, id: \.self) { row in
                        HStack(spacing: 0) {
                            ForEach(0..<2, id: \.self) { col in
                                let key = CellKey(row: row, col: col)
                                let raw = sheet.cells[key] ?? ""
                                let style = sheet.style(at: key)
                                Text(CellFormatter.display(raw, format: style.format))
                                    .font(.allo(13.5, style.bold ? (style.italic ? .boldOblique : .bold) : (style.italic ? .oblique : .regular)))
                                    .strikethrough(style.strikethrough)
                                    .monospacedDigit()
                                    .foregroundStyle(Color.ink)
                                    .lineLimit(1)
                                    .padding(.trailing, col == 0 ? 10 : 0)
                                    .frame(
                                        width: geometry.size.width * columnShares[col],
                                        alignment: CellFormatter.isTrailing(raw, format: style.format) ? .trailing : .leading
                                    )
                            }
                        }
                        .frame(height: 24)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 15)
        }
    }
}

/// Delicate blank-grid preview for a newly created sheet with no cells yet.
private struct EmptyMiniGrid: View {
    var body: some View {
        GeometryReader { geometry in
            let colSplit = geometry.size.width * 0.56
            let rowStep: CGFloat = 28
            ZStack(alignment: .topLeading) {
                Path { path in
                    for row in 1...4 {
                        let y = CGFloat(row) * rowStep
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: geometry.size.width, y: y))
                    }
                    path.move(to: CGPoint(x: colSplit, y: 0))
                    path.addLine(to: CGPoint(x: colSplit, y: geometry.size.height))
                }
                .stroke(Color.hairline.opacity(0.85), lineWidth: 1)
            }
        }
    }
}
