import SwiftUI
import AppKit

/// Non-activating floating capsule that briefly labels the workspace you switched to.
/// Appears centered on the main screen for 900ms, then fades out over 200ms.
@MainActor
final class WorkspaceSwitcherHUD {
    static let shared = WorkspaceSwitcherHUD()

    private var panel: NSPanel?
    private var hostingView: NSHostingView<HUDView>?
    private var dismissTask: Task<Void, Never>?

    func show(workspace: Vault) {
        dismissTask?.cancel()

        let name = workspace.displayName
        let count = workspace.stickies.count

        if panel == nil { buildPanel() }

        hostingView?.rootView = HUDView(name: name, noteCount: count)
        panel?.alphaValue = 1
        panel?.orderFront(nil)

        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                self?.panel?.animator().alphaValue = 0
            } completionHandler: {
                Task { @MainActor in self?.panel?.orderOut(nil) }
            }
        }
    }

    private func buildPanel() {
        let view = HUDView(name: "", noteCount: 0)
        let hv = NSHostingView(rootView: view)
        hv.frame = NSRect(x: 0, y: 0, width: 260, height: 48)
        hostingView = hv

        let p = NSPanel(
            contentRect: hv.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = true
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.contentView = hv

        // Position: centered, ~65% up the main screen
        if let screen = NSScreen.main {
            let x = screen.frame.midX - hv.frame.width / 2
            let y = screen.frame.minY + screen.frame.height * 0.65
            p.setFrameOrigin(NSPoint(x: x, y: y))
        }

        panel = p
    }
}

struct HUDView: View {
    let name: String
    let noteCount: Int

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: 13))
                .foregroundStyle(.primary)
            Text(name)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(verbatim: "\(noteCount)")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .glassEffect(.regular, in: .capsule)
    }
}
