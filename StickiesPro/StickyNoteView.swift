//
//  StickyNoteView.swift
//  StickiesPro
//
//  Created by Michael Perez on 1/5/26.
//

import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

/// The individual sticky note view - this goes in each floating window
struct StickyNoteView: View {
    @Binding var content: String
    @Binding var color: Color
    @Binding var audioAttachment: StickyAudioAttachment?
    @ObservedObject var audioPlayer: AudioAttachmentPlayer
    let currentVaultID: UUID?
    @Binding var isPinned: Bool
    let onClose: () -> Void
    let onNewSticky: () -> Void
    let onMoveToNotespace: (Vault) -> Void
    let onDuplicateToNotespace: (Vault) -> Void
    let onCopyContextBlock: () -> Void
    @ObservedObject var windowShadeController: WindowShadeController
    @ObservedObject private var windowManager = StickyWindowManager.shared
    @State private var isHovered = false
    @State private var isAudioDropTarget = false
    @State private var showsDeleteConfirmation = false
    @Namespace private var morphNamespace
    @AppStorage(StickyTextStyle.fontSizeKey) private var noteFontSize = StickyTextStyle.defaultFontSize
    @AppStorage(StickyTextStyle.designKey) private var noteFontDesign = StickyTextStyle.defaultDesign
    
    private var title: String {
        StickyNoteTitle.make(from: content)
    }
    
    private var isExpanded: Bool {
        !windowShadeController.isShaded
    }
    
    private var surfaceCornerRadius: CGFloat {
        isExpanded ? 16 : 30
    }
    
    private var noteFont: Font {
        .system(size: noteFontSize, design: StickyTextStyle.fontDesign(for: noteFontDesign))
    }

    private var nsNoteFont: NSFont {
        switch noteFontDesign {
        case "monospaced":
            return NSFont.monospacedSystemFont(ofSize: noteFontSize, weight: .regular)
        case "serif":
            let base = NSFont.systemFont(ofSize: noteFontSize)
            return NSFont(descriptor: base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor, size: noteFontSize) ?? base
        case "rounded":
            let base = NSFont.systemFont(ofSize: noteFontSize)
            return NSFont(descriptor: base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor, size: noteFontSize) ?? base
        default:
            return NSFont.systemFont(ofSize: noteFontSize)
        }
    }
    
    var body: some View {
        Group {
            if isExpanded {
                VStack(alignment: .leading, spacing: 0) {
                    expandedToolbar
                    Divider()
                        .opacity(0.3)
                    noteBody
                    statusBar
                }
                .overlay(alignment: .bottomLeading) {
                    WindowResizeGrip()
                        .frame(width: 22, height: 22)
                }
            } else {
                collapsedPill
            }
        }
        .matchedGeometryEffect(id: "stickySurface", in: morphNamespace)
        // One glass surface per note. No clipShape or stroke on top: clipping cuts off the
        // glass edge and the system already draws its own rim highlight.
        .glassEffect(.regular.tint(color.opacity(0.25)), in: .rect(cornerRadius: surfaceCornerRadius))
        .animation(.spring(response: 0.38, dampingFraction: 0.72), value: isExpanded)
        .onHover { hovering in
            isHovered = hovering
        }
        .onExitCommand {
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        .overlay {
            if isAudioDropTarget {
                RoundedRectangle(cornerRadius: surfaceCornerRadius, style: .continuous)
                    .strokeBorder(.primary.opacity(0.22), lineWidth: 1)
                    .padding(3)
            }
        }
        .onDrop(
            of: StickyAudioAttachment.droppedContentTypes,
            isTargeted: $isAudioDropTarget,
            perform: handleAudioDrop
        )
        .contextMenu {
            Button {
                isPinned.toggle()
            } label: {
                Label(
                    isPinned ? "Unpin Note" : "Pin Across All Workspaces",
                    systemImage: isPinned ? "pin.slash" : "pin"
                )
            }
            Divider()
            Menu("Color") {
                ForEach(StickyPalette.colors) { item in
                    Button(item.name) { color = item.color }
                }
            }
            let otherSpaces = windowManager.notespaces.filter { $0.id != currentVaultID }
            if !otherSpaces.isEmpty {
                Menu("Move to Notespace") {
                    ForEach(otherSpaces) { notespace in
                        Button(notespace.displayName) { onMoveToNotespace(notespace) }
                    }
                }
                Menu("Duplicate to Notespace") {
                    ForEach(otherSpaces) { notespace in
                        Button(notespace.displayName) { onDuplicateToNotespace(notespace) }
                    }
                }
            }
            Divider()
            Button("Copy as Context Block", action: onCopyContextBlock)
            Button("New Sticky", action: onNewSticky)
            Divider()
            Button("Delete Note", role: .destructive) { showsDeleteConfirmation = true }
        }
        .alert("Delete this sticky?", isPresented: $showsDeleteConfirmation) {
            Button("Delete", role: .destructive, action: onClose)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This note will be permanently removed.")
        }
    }
    
    private var expandedToolbar: some View {
        GlassEffectContainer {
            HStack(spacing: 8) {
                Button {
                    collapse()
                } label: {
                    toolbarIcon("chevron.up", size: 8)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("m", modifiers: .command)
                .help("Collapse")
                Button {
                    windowShadeController.zoom()
                } label: {
                    toolbarIcon("arrow.up.left.and.arrow.down.right", size: 8)
                }
                .buttonStyle(.plain)
                .help("Zoom")
                Button { isPinned.toggle() } label: {
                    toolbarIcon(isPinned ? "pin.fill" : "pin", size: 9)
                }
                .buttonStyle(.plain)
                .help(isPinned ? "Unpin" : "Pin Across All Workspaces")
                Spacer()
                Button(action: onNewSticky) {
                    toolbarIcon("plus", size: 9)
                }
                .buttonStyle(.plain)
                .help("New Sticky")
                Button {
                    showsDeleteConfirmation = true
                } label: {
                    toolbarIcon("xmark", size: 9)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("w", modifiers: .command)
                .help("Delete")
            }
            .padding(.horizontal, 12)
        }
        .frame(height: windowShadeController.titleBarHeight)
        .background(WindowDragRegion(onDoubleClick: collapse))
    }
    private var collapsedPill: some View {
        GlassEffectContainer {
            HStack(spacing: 8) {
                Button {
                    expand()
                } label: {
                    toolbarIcon("chevron.down", size: 8)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .help("Expand")
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: audioAttachment == nil ? .infinity : 72, alignment: .leading)
                if isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 8, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.55))
                }
                AudioAttachmentView(
                    attachment: $audioAttachment,
                    player: audioPlayer,
                    mode: .compact
                )
                Spacer()
                Button(action: onNewSticky) {
                    toolbarIcon("plus", size: 9)
                }
                .buttonStyle(.plain)
                .help("New Sticky")
                Button {
                    showsDeleteConfirmation = true
                } label: {
                    toolbarIcon("xmark", size: 9)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("w", modifiers: .command)
                .help("Delete")
            }
            .padding(.horizontal, 12)
        }
        .frame(height: windowShadeController.titleBarHeight)
        .background(WindowDragRegion(onDoubleClick: expand))
        // The clean padding at each end of the pill is the width-resize grab zone.
        .overlay(alignment: .leading) {
            WindowEdgeResizeHandle(edge: .leading).frame(width: 12)
        }
        .overlay(alignment: .trailing) {
            WindowEdgeResizeHandle(edge: .trailing).frame(width: 12)
        }
    }

    private var noteBody: some View {
        // Always editable, like Stickies.app: click and type. TextEditor scrolls itself.
        VStack(alignment: .leading, spacing: 10) {
            LinkAwareTextEditor(text: $content, font: nsNoteFont)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            AudioAttachmentView(
                attachment: $audioAttachment,
                player: audioPlayer,
                mode: .expanded
            )
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }
    
    private var statusBar: some View {
        HStack {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            
            Spacer()
            
            Text("\(content.split(separator: " ").count) words")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .opacity(isHovered ? 1 : 0)
        }
        .padding(.leading, 28) // leaves room for the resize grip in the bottom-left corner
        .padding(.trailing, 16)
        .padding(.bottom, 12)
    }
    
    private func toolbarIcon(_ systemName: String, size: CGFloat) -> some View {
        Image(systemName: systemName)
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(.primary.opacity(0.75))
            .frame(width: 20, height: 20)
            .glassEffect(.regular.interactive(), in: .circle)
    }
    
    private func collapse() {
        windowShadeController.collapse()
    }
    
    private func expand() {
        windowShadeController.expand()
    }
    
    private func handleAudioDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { provider in
            provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }) else {
            return false
        }
        
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            guard let url = droppedFileURL(from: item), StickyAudioAttachment.isSupportedAudioURL(url) else {
                return
            }
            
            Task {
                guard let attachment = try? await StickyAudioAttachment.make(from: url) else { return }
                await MainActor.run {
                    audioAttachment = attachment
                }
            }
        }
        
        return true
    }
    
    private func droppedFileURL(from item: NSSecureCoding?) -> URL? {
        if let url = item as? URL {
            return url
        }
        
        if let data = item as? Data {
            return URL(dataRepresentation: data, relativeTo: nil)
        }
        
        if let string = item as? String {
            return URL(string: string)
        }
        
        return nil
    }
}

/// NSTextView-backed editor with automatic URL detection.
/// NSTextView exposes isAutomaticLinkDetectionEnabled, which SwiftUI's TextEditor doesn't.
/// URLs are rendered as blue links; Cmd+Click opens them in the browser (standard macOS behaviour).
struct LinkAwareTextEditor: NSViewRepresentable {
    @Binding var text: String
    var font: NSFont

    func makeNSView(context: Context) -> NSScrollView {
        let tv = NSTextView()
        tv.isEditable = true
        tv.isSelectable = true
        tv.isRichText = false
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 0, height: 4)
        tv.textContainer?.lineFragmentPadding = 0
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        tv.isAutomaticLinkDetectionEnabled = true
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.font = font
        tv.textColor = .labelColor
        tv.string = text
        tv.delegate = context.coordinator
        context.coordinator.textView = tv

        let sv = NSScrollView()
        sv.documentView = tv
        sv.drawsBackground = false
        sv.hasVerticalScroller = true
        sv.autohidesScrollers = true
        sv.scrollerStyle = .overlay
        return sv
    }

    func updateNSView(_ sv: NSScrollView, context: Context) {
        guard let tv = context.coordinator.textView else { return }
        if tv.string != text {
            let sel = tv.selectedRanges
            tv.string = text
            let len = (text as NSString).length
            tv.selectedRanges = sel.map {
                let r = $0.rangeValue
                return NSValue(range: NSRange(location: min(r.location, len), length: 0))
            }
        }
        if tv.font != font { tv.font = font }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: LinkAwareTextEditor
        weak var textView: NSTextView?
        init(_ parent: LinkAwareTextEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
        }
    }
}

/// Invisible title-strip region that drags the window and reports double-clicks.
/// Replaces isMovableByWindowBackground so text selection in the editor isn't hijacked.
struct WindowDragRegion: NSViewRepresentable {
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> DragView {
        let view = DragView()
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: DragView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
    }

    final class DragView: NSView {
        var onDoubleClick: (() -> Void)?

        private var hasStartedDrag = false

        override var mouseDownCanMoveWindow: Bool { false }

        // Without this, the first click on an inactive note only activates it,
        // so a quick double-click arrives as a single click.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            hasStartedDrag = false
            if event.clickCount == 2 {
                onDoubleClick?()
            }
        }

        // Begin the window drag only once the mouse actually moves, so a plain
        // click or double-click is never swallowed by performDrag's tracking loop.
        override func mouseDragged(with event: NSEvent) {
            guard !hasStartedDrag else { return }
            hasStartedDrag = true
            window?.performDrag(with: event)
        }
    }
}

/// Bottom-left resize grip with a generous hit target. The system's own edge hit zone on a
/// borderless window is only a few points, so this resizes manually, keeping the top-right fixed.
struct WindowResizeGrip: NSViewRepresentable {
    func makeNSView(context: Context) -> GripView { GripView() }
    func updateNSView(_ nsView: GripView, context: Context) {}

    final class GripView: NSView {
        private var startMouse = NSPoint.zero
        private var startFrame = NSRect.zero

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .frameResize(position: .bottomLeft, directions: .all))
        }

        override func draw(_ dirtyRect: NSRect) {
            // Diagonal lines hugging the bottom-left corner (AppKit origin is bottom-left).
            let path = NSBezierPath()
            for offset in stride(from: CGFloat(6), through: 14, by: 4) {
                path.move(to: NSPoint(x: 4, y: 4 + offset))
                path.line(to: NSPoint(x: 4 + offset, y: 4))
            }
            path.lineWidth = 1.25
            path.lineCapStyle = .round
            NSColor.labelColor.withAlphaComponent(0.4).setStroke()
            path.stroke()
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            startMouse = NSEvent.mouseLocation
            startFrame = window.frame
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window else { return }
            let mouse = NSEvent.mouseLocation
            let dx = mouse.x - startMouse.x
            let dy = mouse.y - startMouse.y

            // Left and bottom edges follow the mouse; the top and right edges stay put.
            var frame = startFrame
            frame.size.width = max(window.minSize.width, startFrame.width - dx)
            frame.size.height = max(window.minSize.height, startFrame.height - dy)
            frame.origin.x = startFrame.maxX - frame.width
            frame.origin.y = startFrame.maxY - frame.height
            window.setFrame(frame, display: true)
        }
    }
}

/// Invisible full-height handle at one end of the shaded pill that resizes the window's width.
/// The opposite edge stays fixed.
struct WindowEdgeResizeHandle: NSViewRepresentable {
    enum Edge { case leading, trailing }
    let edge: Edge

    func makeNSView(context: Context) -> HandleView {
        let view = HandleView()
        view.edge = edge
        return view
    }

    func updateNSView(_ nsView: HandleView, context: Context) {
        nsView.edge = edge
    }

    final class HandleView: NSView {
        var edge: Edge = .trailing
        private var startMouseX: CGFloat = 0
        private var startFrame = NSRect.zero

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            startMouseX = NSEvent.mouseLocation.x
            startFrame = window.frame
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window else { return }
            let dx = NSEvent.mouseLocation.x - startMouseX
            var frame = startFrame
            switch edge {
            case .trailing:
                frame.size.width = max(window.minSize.width, startFrame.width + dx)
            case .leading:
                frame.size.width = max(window.minSize.width, startFrame.width - dx)
                frame.origin.x = startFrame.maxX - frame.width
            }
            window.setFrame(frame, display: true)
        }
    }
}

@MainActor
final class WindowShadeController: ObservableObject {
    @Published private(set) var isShaded = false
    let titleBarHeight: CGFloat = 34
    var onShadeStateChanged: ((Bool) -> Void)?
    private let minimumExpandedHeight: CGFloat = 280
    weak var window: NSWindow? {
        didSet {
            guard let window, !isShaded else { return }
            recordExpandedGeometry(from: window)
        }
    }
    private var expandedFrame: NSRect?
    private var expandedMinSize: NSSize?
    private var expandedMaxSize: NSSize?
    private let shadeAnimation = Animation.spring(response: 0.38, dampingFraction: 0.72)
    private var windowMutationGeneration = 0
    func toggleShade() {
        if isShaded {
            expand()
        } else {
            collapse()
        }
    }
    func collapse() {
        guard let window, !isShaded else { return }
        shade(window: window)
    }
    func expand() {
        guard let window, isShaded else { return }
        restore(window: window)
    }
    func zoom() {
        guard let window, !isShaded else { return }
        scheduleWindowMutation { [weak window] in
            window?.performZoom(nil)
        }
    }
    private func shade(window: NSWindow) {
        let currentFrame = window.frame
        recordExpandedGeometry(from: window)
        let targetHeight = titleBarHeight
        let deltaHeight = currentFrame.height - targetHeight
        guard deltaHeight > 0 else { return }
        var shadedFrame = currentFrame
        // Shrink from the bottom: keep the top edge fixed. AppKit's origin is bottom-left,
        // so the origin must move up by the height we remove.
        shadedFrame.size.height = targetHeight
        shadedFrame.origin.y = currentFrame.maxY - targetHeight
        withAnimation(shadeAnimation) {
            isShaded = true
        }
        onShadeStateChanged?(true)
        scheduleWindowMutation { [weak window] in
            guard let window else { return }
            window.minSize = NSSize(width: 180, height: targetHeight)
            window.maxSize = NSSize(width: .greatestFiniteMagnitude, height: targetHeight)
            // Lock to borderless (no resizable) while shaded
            window.styleMask = .borderless
            window.setFrame(shadedFrame, display: true)
        }
    }
    private func restore(window: NSWindow) {
        // Expand downward from the pill's current position.
        // The top-left origin stays fixed; only the height grows.
        let savedSize = expandedFrame?.size ?? NSSize(width: 280, height: minimumExpandedHeight)
        let currentFrame = window.frame
        var targetFrame = NSRect(
            origin: currentFrame.origin,
            size: NSSize(
                width: max(savedSize.width, currentFrame.width),
                height: max(savedSize.height, minimumExpandedHeight)
            )
        )
        // If the saved frame was recorded, prefer its dimensions
        if let expandedFrame {
            targetFrame.size.width = max(expandedFrame.width, currentFrame.width)
            targetFrame.size.height = max(expandedFrame.height, minimumExpandedHeight)
        }
        // Keep the top edge where the pill is; the bottom-left origin drops by the added height.
        targetFrame.origin.y = currentFrame.maxY - targetFrame.height
        // Don't let the grown note run off the bottom (or any edge) of the screen.
        targetFrame = StickyScreenFit.clamped(targetFrame)
        let expandedMinSize = expandedMinSize
        let expandedMaxSize = expandedMaxSize
        scheduleWindowMutation { [weak self, weak window] in
            guard let self, let window else { return }
            // Restore resizable borderless style
            window.styleMask = [.borderless, .resizable]
            window.maxSize = NSSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
            if let expandedMinSize {
                window.minSize = NSSize(
                    width: expandedMinSize.width,
                    height: max(expandedMinSize.height, self.minimumExpandedHeight)
                )
            }
            if let expandedMaxSize {
                if expandedMaxSize.height >= self.minimumExpandedHeight {
                    window.maxSize = expandedMaxSize
                } else {
                    window.maxSize = NSSize(width: expandedMaxSize.width, height: .greatestFiniteMagnitude)
                }
            }
            window.setFrame(targetFrame, display: true)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                withAnimation(shadeAnimation) {
                    self.isShaded = false
                }
                self.onShadeStateChanged?(false)
            }
        }
    }
    private func recordExpandedGeometry(from window: NSWindow) {
        let currentFrame = window.frame
        guard currentFrame.height >= minimumExpandedHeight else { return }
        expandedFrame = currentFrame
        expandedMinSize = window.minSize
        expandedMaxSize = window.maxSize
    }
    private func normalizedExpandedFrame(_ frame: NSRect) -> NSRect {
        guard frame.height < minimumExpandedHeight else { return frame }
        var normalizedFrame = frame
        let heightDelta = minimumExpandedHeight - frame.height
        normalizedFrame.origin.y -= heightDelta
        normalizedFrame.size.height = minimumExpandedHeight
        return normalizedFrame
    }
    private func scheduleWindowMutation(_ mutation: @escaping @MainActor () -> Void) {
        windowMutationGeneration += 1
        let generation = windowMutationGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.windowMutationGeneration == generation else { return }
            mutation()
        }
    }
}
enum StickyNoteTitle {
    static func make(from content: String) -> String {
        let title = content
            .split(whereSeparator: \.isNewline)
            .map { cleanup(String($0)) }
            .first { !$0.isEmpty }
        return title ?? "New Sticky"
    }
    private static func cleanup(_ line: String) -> String {
        var cleaned = line.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.first == "#" || cleaned.first == "-" || cleaned.first == "*" || cleaned.first == ">" {
            cleaned.removeFirst()
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}


#Preview {
    StickyNoteView(
        content: .constant("# Preview Note\n\nThis is a **preview** of the sticky note.\n\n- Item 1\n- Item 2\n\n*More pro than ever!*"),
        color: .constant(.yellow),
        audioAttachment: .constant(nil),
        audioPlayer: AudioAttachmentPlayer(),
        currentVaultID: nil,
        isPinned: .constant(false),
        onClose: {},
        onNewSticky: {},
        onMoveToNotespace: { _ in },
        onDuplicateToNotespace: { _ in },
        onCopyContextBlock: {},
        windowShadeController: WindowShadeController()
    )
    .frame(width: 280, height: 320)
}
