import Foundation

/// Builds the XML-delimited Markdown context bundle for LLM consumption.
/// Format per workspace-management-design.md §8.
enum WorkspaceContextExporter {

    struct Options {
        var includePinned: Bool = true
    }

    // MARK: - Workspace export

    static func export(
        vault: Vault,
        stickies: [StickyWindow],
        options: Options = Options()
    ) -> String {
        let notes = spatiallyOrdered(stickies: stickies, vault: vault, options: options)
        var out = "<workspace name=\"\(escaped(vault.displayName))\">\n"

        if let prompt = vault.systemPrompt?.trimmed, !prompt.isEmpty {
            out += "<system_prompt>\n\(prompt)\n</system_prompt>\n"
        }
        if let summary = vault.contextSummary?.trimmed, !summary.isEmpty {
            out += "<summary>\n\(summary)\n</summary>\n"
        }

        out += "<notes>\n"
        notes.forEach { out += exportNote($0) }
        out += "</notes>\n"
        out += "</workspace>"
        return out
    }

    // MARK: - Single-note export

    static func exportNote(_ sticky: Sticky) -> String {
        let title = escaped(StickyNoteTitle.make(from: sticky.content))
        let pinned = sticky.isPinned == true ? "true" : "false"
        let updated = ISO8601DateFormatter().string(from: sticky.modifiedAt)

        var block = "<note title=\"\(title)\" pinned=\"\(pinned)\" updated=\"\(updated)\">\n"
        block += sticky.content
        if let transcript = sticky.audioTranscription?.trimmed, !transcript.isEmpty {
            block += "\n<audio_transcript>\n\(transcript)\n</audio_transcript>"
        }
        block += "\n</note>\n"
        return block
    }

    // MARK: - Token estimate

    /// Rough 1-token-per-4-bytes approximation.
    static func estimatedTokens(for text: String) -> Int {
        max(1, text.utf8.count / 4)
    }

    static func estimatedTokens(vault: Vault, stickies: [StickyWindow], options: Options = Options()) -> Int {
        estimatedTokens(for: export(vault: vault, stickies: stickies, options: options))
    }

    // MARK: - Private helpers

    private static func spatiallyOrdered(stickies: [StickyWindow], vault: Vault, options: Options) -> [Sticky] {
        stickies
            .filter { $0.model.vault?.id == vault.id || (options.includePinned && $0.model.isPinned == true) }
            .map { $0.model }
            // Spatial reading order: top→bottom (descending positionY in AppKit), then left→right.
            .sorted {
                if $0.positionY != $1.positionY { return $0.positionY > $1.positionY }
                return $0.positionX < $1.positionX
            }
    }

    private static func escaped(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
