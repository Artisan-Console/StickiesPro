import SwiftUI
import FoundationModels

/// Sheet for editing workspace-level systemPrompt and contextSummary.
/// Opened from the workspace row ⋯ menu → "Context & Prompt".
struct WorkspaceContextSheet: View {
    let vault: Vault
    @Environment(\.dismiss) private var dismiss

    @State private var systemPrompt: String
    @State private var contextSummary: String
    @State private var isGenerating = false
    @State private var generationError: String? = nil

    init(vault: Vault) {
        self.vault = vault
        _systemPrompt  = State(initialValue: vault.systemPrompt ?? "")
        _contextSummary = State(initialValue: vault.contextSummary ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack {
                Text("Context for '\(vault.displayName)'")
                    .font(.title3).bold()
                Spacer()
                Button("Done") { save(); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // System prompt
                    VStack(alignment: .leading, spacing: 6) {
                        Label("System Prompt", systemImage: "person.crop.circle")
                            .font(.headline)
                        Text("Instructions, persona, or constraints included at the top of every export from this workspace.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $systemPrompt)
                            .font(.system(size: 13))
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 72, maxHeight: 120)
                            .padding(8)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    }

                    // Context summary
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label("Context Summary", systemImage: "text.alignleft")
                                .font(.headline)
                            Spacer()
                            Button {
                                generateSummary()
                            } label: {
                                HStack(spacing: 5) {
                                    if isGenerating {
                                        ProgressView().scaleEffect(0.65).frame(width: 14, height: 14)
                                    } else {
                                        Image(systemName: "sparkles")
                                            .font(.system(size: 11))
                                    }
                                    Text("Generate")
                                        .font(.system(size: 12))
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isGenerating || vault.stickies.isEmpty)
                        }
                        Text("Optional overview included below the system prompt. Generated from your notes or written by hand.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $contextSummary)
                            .font(.system(size: 13))
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 72, maxHeight: 120)
                            .padding(8)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                        if let err = generationError {
                            Label(err, systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 460)
    }

    private func save() {
        let prompt  = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = contextSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        vault.systemPrompt             = prompt.isEmpty  ? nil : prompt
        vault.contextSummary           = summary.isEmpty ? nil : summary
        vault.contextSummaryUpdatedAt  = Date()
        StickyWindowManager.shared.saveImmediately()
    }

    private func generateSummary() {
        isGenerating = true
        generationError = nil
        Task {
            let noteTexts = vault.stickies
                .sorted { $0.modifiedAt > $1.modifiedAt }
                .prefix(12)
                .map { $0.content }
                .joined(separator: "\n\n---\n\n")
            let prompt = """
            Summarize these notes from the '\(vault.displayName)' workspace in 2-3 concise sentences. \
            Focus on topics, goals, and context that would help an AI understand the work:

            \(noteTexts)
            """
            do {
                let result = try await withThrowingTaskGroup(of: GeneratedSummary.self) { group in
                    group.addTask {
                        let session = LanguageModelSession()
                        return try await session.respond(to: prompt, generating: GeneratedSummary.self).content
                    }
                    group.addTask {
                        try await Task.sleep(for: .seconds(15))
                        throw CancellationError()
                    }
                    guard let first = try await group.next() else { throw CancellationError() }
                    group.cancelAll()
                    return first
                }
                await MainActor.run {
                    contextSummary = result.text
                    isGenerating = false
                }
            } catch {
                await MainActor.run {
                    generationError = "Could not generate summary. Try again or write one by hand."
                    isGenerating = false
                }
            }
        }
    }
}
