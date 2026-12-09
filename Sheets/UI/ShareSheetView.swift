import SwiftUI
import UIKit

struct ShareSheetView: View {
    let sheetID: String

    @Environment(SheetStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var errorMessage: String?
    @State private var copied = false
    @State private var isPreparingInvite = false
    @State private var usesVerticalBar = VerticalBar.isActiveInKeyWindow

    var body: some View {
        NavigationStack {
            if let sheet = store.sheets[sheetID] {
                VStack(spacing: 0) {
                    if usesVerticalBar {
                        Text(sheet.displayTitle)
                            .font(.allo(17, .semibold))
                            .foregroundStyle(Color.ink)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 14)
                            .padding(.bottom, 6)
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            people(sheet)
                            if sheet.scope == .private { link(sheet) }
                            export(sheet)
                            footer(sheet)
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 8)
                        .padding(.bottom, 24)
                    }
                    .scrollEdgeEffectStyle(.soft, for: .top)
                }
                .background(Color.canvas.ignoresSafeArea())
                .navigationTitle(usesVerticalBar ? "" : sheet.displayTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackgroundVisibility(usesVerticalBar ? .hidden : .automatic, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close) { dismiss() }
                    }
                }
                .readsVerticalBar($usesVerticalBar)
                .task {
                    await store.refreshShare(for: sheetID)
                }
                .alert("Couldn’t update sharing", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(errorMessage ?? "")
                }
            }
        }
        .tint(Color.ink)
    }

    private func people(_ sheet: Sheet) -> some View {
        let isOwner = sheet.scope == .private
        let people = sheet.participants.isEmpty
            ? [Participant(id: "me", name: "You", isOwner: true, isCurrentUser: true, hasAccepted: true, canEdit: true)]
            : sheet.participants.sorted { ($0.isOwner ? 0 : 1, $0.name) < ($1.isOwner ? 0 : 1, $1.name) }
        return GroupedCard {
            ForEach(Array(people.enumerated()), id: \.element.id) { index, person in
                if index > 0 { RowDivider() }
                personRow(person, canManage: isOwner && !person.isOwner)
            }
            if isOwner {
                RowDivider()
                Button {
                    invite()
                } label: {
                    RowLabel(icon: "plus", title: "Invite people", isBusy: isPreparingInvite)
                }
                .buttonStyle(.plain)
                .disabled(isPreparingInvite)
            }
        }
    }

    private func personRow(_ person: Participant, canManage: Bool) -> some View {
        HStack(spacing: 12) {
            AvatarView(id: person.id, name: person.name, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(person.isCurrentUser && person.name != "You" ? "\(person.name) (you)" : person.name)
                    .font(.allo(16, .semibold))
                    .foregroundStyle(Color.ink)
                    .lineLimit(1)
                Text(role(person))
                    .font(.allo(13.5))
                    .foregroundStyle(Color.ink2)
            }
            Spacer(minLength: 8)
            if canManage {
                Menu {
                    Picker("Permission", selection: Binding(
                        get: { person.canEdit ?? true },
                        set: { canEdit in run { try await store.setPermission(sheetID, participantID: person.id, canEdit: canEdit) } }
                    )) {
                        Text("Can edit").tag(true)
                        Text("Can view").tag(false)
                    }
                    Button("Remove", systemImage: "person.badge.minus", role: .destructive) {
                        run { try await store.removeParticipant(sheetID, participantID: person.id) }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.ink2)
                        .frame(width: 36, height: 36)
                        .contentShape(.circle)
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 60)
    }

    private func role(_ person: Participant) -> String {
        if person.isOwner { return "Owner" }
        if !person.hasAccepted { return "Invited" }
        return person.canEdit == false ? "Can view" : "Can edit"
    }

    private func link(_ sheet: Sheet) -> some View {
        let access = store.linkAccess(for: sheetID)
        let url = store.shareURL(for: sheetID)
        return GroupedCard {
            HStack(spacing: 12) {
                RowIcon(name: "link")
                Text("Anyone with the link")
                    .font(.allo(16, .semibold))
                    .foregroundStyle(Color.ink)
                Spacer(minLength: 8)
                Menu {
                    Picker("Link access", selection: Binding(
                        get: { access },
                        set: { next in run { try await store.setLinkAccess(sheetID, to: next) } }
                    )) {
                        ForEach(LinkAccess.allCases) { Text($0.title).tag($0) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(access.title)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold))
                    }
                    .font(.allo(15, .medium))
                    .foregroundStyle(Color.ink2)
                }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 56)
            if let url {
                RowDivider()
                Button {
                    UIPasteboard.general.url = url
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    RowLabel(icon: copied ? "checkmark" : "doc.on.doc", title: copied ? "Copied" : "Copy link")
                }
                .buttonStyle(.plain)
                .sensoryFeedback(.success, trigger: copied) { _, new in new }
            }
        }
    }

    private func export(_ sheet: Sheet) -> some View {
        GroupedCard {
            Button {
                do {
                    try ActivityPresenter.exportCSV(sheet)
                } catch {
                    errorMessage = error.localizedDescription
                }
            } label: {
                RowLabel(icon: "tablecells", title: "Export as CSV")
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func footer(_ sheet: Sheet) -> some View {
        if sheet.scope == .shared {
            footerButton("Leave sheet") {
                store.deleteSheet(sheetID)
                dismiss()
            }
        } else if sheet.isShared || store.hasShare(for: sheetID) {
            footerButton("Stop sharing") {
                run { try await store.stopSharing(sheetID) }
            }
        }
    }

    private func footerButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(role: .destructive, action: action) {
            Text(title)
                .font(.allo(16, .semibold))
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    /// Fetches the server's copy of the share first, so the system invite sheet never works from a stale change tag.
    private func invite() {
        isPreparingInvite = true
        Task {
            await store.refreshShare(for: sheetID)
            isPreparingInvite = false
            guard let sheet = store.sheets[sheetID] else { return }
            ActivityPresenter.shareSheet(sheet, store: store) {
                Task { await store.refreshShare(for: sheetID) }
            }
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        Task {
            do {
                try await work()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct GroupedCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0, content: content)
            .background(Color.card, in: .rect(cornerRadius: 22, style: .continuous))
    }
}

private struct RowDivider: View {
    var body: some View {
        Color.hairline.frame(height: 1).padding(.leading, 60)
    }
}

private struct RowIcon: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(Color.ink)
            .frame(width: 32, height: 32)
    }
}

private struct RowLabel: View {
    let icon: String
    let title: String
    var isBusy = false

    var body: some View {
        HStack(spacing: 12) {
            RowIcon(name: icon)
            Text(title)
                .font(.allo(16, .semibold))
                .foregroundStyle(Color.ink)
            Spacer(minLength: 0)
            if isBusy {
                ProgressView()
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 56)
        .contentShape(.rect)
    }
}
