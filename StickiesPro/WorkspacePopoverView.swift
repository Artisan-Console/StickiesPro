import SwiftUI

struct WorkspacePopoverView: View {
    @ObservedObject private var windowManager = StickyWindowManager.shared
    @State private var newWorkspaceName = ""
    @State private var editingID: UUID? = nil
    @State private var editName = ""
    @State private var pendingDelete: Vault? = nil
    @State private var contextSheetVault: Vault? = nil
    @State private var includePinned = true

    var body: some View {
        VStack(spacing: 0) {
            // Workspace list
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(windowManager.notespaces) { ws in
                        WorkspaceRowView(
                            workspace: ws,
                            isActive: ws.id == windowManager.activeNotespaceID,
                            noteCount: ws.stickies.count,
                            isEditing: editingID == ws.id,
                            editName: $editName,
                            onSelect: {
                                guard ws.id != windowManager.activeNotespaceID else { return }
                                windowManager.switchNotespace(to: ws)
                            },
                            onBeginEdit: {
                                editName = ws.displayName
                                editingID = ws.id
                            },
                            onCommitEdit: {
                                windowManager.renameNotespace(ws, to: editName)
                                editingID = nil
                            },
                            onCancelEdit: { editingID = nil },
                            onContextSheet: { contextSheetVault = ws },
                            onDelete: { pendingDelete = ws }
                        )
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 8)
                .padding(.bottom, 4)
            }

            Divider()

            // New workspace field
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                TextField("New Workspace", text: $newWorkspaceName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .onSubmit { createWorkspace() }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Divider()

            // Footer
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Button("New Sticky") { windowManager.createSticky() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .keyboardShortcut("n", modifiers: .command)
                    Spacer()
                    SettingsLink {
                        Image(systemName: "gear")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)

                Divider()

                HStack(spacing: 6) {
                    Toggle("Pinned", isOn: $includePinned)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let vault = windowManager.activeNotespace {
                        Text("~\(WorkspaceContextExporter.estimatedTokens(vault: vault, stickies: windowManager.stickies, options: .init(includePinned: includePinned))) tokens")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    Button("Copy Context") {
                        windowManager.copyWorkspaceContext(includePinned: includePinned)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .keyboardShortcut("c", modifiers: [.shift, .command])
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
            }
        }
        .frame(width: 280)
        .sheet(item: $contextSheetVault) { vault in
            WorkspaceContextSheet(vault: vault)
        }
        .alert(deleteAlertTitle, isPresented: .init(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )) {
            if let ws = pendingDelete {
                if let fallback = fallbackVault(for: ws) {
                    Button("Move to '\(fallback.displayName)' & Delete") {
                        windowManager.deleteNotespace(ws, moveNotesTo: fallback)
                        pendingDelete = nil
                    }
                }
                Button("Delete All Notes", role: .destructive) {
                    windowManager.deleteNotespace(ws)
                    pendingDelete = nil
                }
                Button("Cancel", role: .cancel) { pendingDelete = nil }
            }
        } message: {
            if let ws = pendingDelete {
                let n = ws.stickies.count
                Text("'\(ws.displayName)' contains \(n) \(n == 1 ? "sticky" : "stickies").")
            }
        }
    }

    private var deleteAlertTitle: String {
        pendingDelete.map { "Delete '\($0.displayName)'?" } ?? ""
    }

    private func fallbackVault(for vault: Vault) -> Vault? {
        windowManager.notespaces.first { $0.id != vault.id }
    }

    private func createWorkspace() {
        let name = newWorkspaceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        windowManager.createNotespace(named: name)
        newWorkspaceName = ""
    }
}

private struct WorkspaceRowView: View {
    let workspace: Vault
    let isActive: Bool
    let noteCount: Int
    let isEditing: Bool
    @Binding var editName: String
    let onSelect: () -> Void
    let onBeginEdit: () -> Void
    let onCommitEdit: () -> Void
    let onCancelEdit: () -> Void
    let onContextSheet: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(accentColor)
                .frame(width: 8, height: 8)

            if isEditing {
                TextField("", text: $editName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .onSubmit(onCommitEdit)
                    .onExitCommand(perform: onCancelEdit)
            } else {
                Text(workspace.displayName)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }

            Spacer()

            Text("\(noteCount)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.tertiary)

            if isActive {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.primary)
            } else {
                // Reserve same width so layout doesn't jump
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .semibold))
                    .hidden()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isActive
                    ? Color.primary.opacity(0.10)
                    : (isHovered ? Color.primary.opacity(0.05) : Color.clear))
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2) { onBeginEdit() }
        .onTapGesture(count: 1) { onSelect() }
        .contextMenu {
            Button("Rename") { onBeginEdit() }
            Button("Context & Prompt…") { onContextSheet() }
            Divider()
            Button("Delete Workspace", role: .destructive) { onDelete() }
        }
    }

    private var accentColor: Color {
        if let hex = workspace.accentColorHex {
            return StickyColorCodec.color(from: hex)
        }
        return .secondary.opacity(0.5)
    }
}
