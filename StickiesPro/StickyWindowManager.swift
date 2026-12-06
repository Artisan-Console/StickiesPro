//
//  StickyWindowManager.swift
//  StickiesPro
//
//  Created by Michael Perez on 1/5/26.
//

import SwiftUI
import AppKit
import Combine
import SwiftData

/// Manages all the floating sticky note windows
@MainActor
class StickyWindowManager: ObservableObject {
    static let shared = StickyWindowManager()
    
    @Published var stickies: [StickyWindow] = []
    @Published private(set) var notespaces: [Vault] = []
    @Published private(set) var activeNotespaceID: UUID?
    
    private(set) var modelContext: ModelContext?
    private var saveTask: Task<Void, Never>?
    private var screenChangeTask: Task<Void, Never>?
    private var pendingAnalyticsNoteIDs = Set<UUID>()
    private let activeNotespaceDefaultsKey = "activeNotespaceID"
    private var switchGeneration = 0
    weak var lastActivatedSticky: StickyWindow?
    private init() {}
    
    var activeNotespace: Vault? {
        guard let activeNotespaceID else { return notespaces.first }
        return notespaces.first { $0.id == activeNotespaceID } ?? notespaces.first
    }
    
    func configure(modelContext: ModelContext) {
        self.modelContext = modelContext
        prepareNotespaces()
        loadPersistedStickies()
        observeScreenChanges()
    }

    /// Re-fit every note whenever displays are added, removed, or change resolution.
    private func observeScreenChanges() {
        guard screenChangeTask == nil else { return }
        screenChangeTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didChangeScreenParametersNotification) {
                self?.stickies.forEach { $0.reclampToScreens() }
            }
        }
    }
    
    /// Create a new sticky note window
    func createSticky(
        content: String = "",
        color: Color? = nil,
        position: CGPoint? = nil
    ) {
        let resolvedColor = color ?? StickyPalette.creationColor(at: stickies.count)
        let resolvedPosition = position ?? nextStickyPosition()
        let stickyModel = Sticky(
            content: content,
            color: StickyColorCodec.hex(from: resolvedColor),
            positionX: resolvedPosition.x,
            positionY: resolvedPosition.y,
            vault: activeNotespace
        )
        
        modelContext?.insert(stickyModel)
        saveImmediately()
        openWindow(for: stickyModel)
    }
    
    /// Remove a sticky window and its persisted note.
    func removeSticky(_ sticky: StickyWindow) {
        sticky.close()
        stickies.removeAll { $0.id == sticky.id }
        modelContext?.delete(sticky.model)
        saveImmediately()
    }
    
    var keySticky: StickyWindow? {
        // Prefer the last sticky the user interacted with.
        // Falls back to the frontmost panel by orderedIndex.
        return lastActivatedSticky ?? stickies.max(by: { $0.panel?.orderedIndex ?? 0 < $1.panel?.orderedIndex ?? 0 })
    }
    
    func setColor(_ color: Color) {
        keySticky?.setColor(color)
    }

    func copyWorkspaceContext(includePinned: Bool = true) {
        guard let vault = activeNotespace else { return }
        let options = WorkspaceContextExporter.Options(includePinned: includePinned)
        let text = WorkspaceContextExporter.export(vault: vault, stickies: stickies, options: options)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Move a sticky to a different notespace.
    /// Pinned notes stay on screen; their home vault just changes.
    func moveSticky(_ sticky: StickyWindow, to vault: Vault) {
        sticky.model.vault = vault
        sticky.model.modifiedAt = Date()
        if sticky.model.isPinned != true {
            sticky.close()
            stickies.removeAll { $0.id == sticky.id }
        }
        saveImmediately()
    }

    func togglePin(_ sticky: StickyWindow) {
        sticky.model.isPinned = !(sticky.model.isPinned ?? false)
        sticky.model.modifiedAt = Date()
        saveImmediately()
    }

    func duplicateSticky(_ sticky: StickyWindow, to vault: Vault) {
        guard let modelContext else { return }
        let dupe = Sticky(
            content: sticky.model.content,
            color: sticky.model.color,
            positionX: sticky.model.positionX + 24,
            positionY: sticky.model.positionY - 24,
            width: sticky.model.width,
            height: sticky.model.height,
            vault: vault
        )
        modelContext.insert(dupe)
        if vault.id == activeNotespaceID {
            openWindow(for: dupe)
        }
        saveImmediately()
    }

    func renameNotespace(_ notespace: Vault, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !notespaces.contains(where: {
            $0.id != notespace.id &&
            $0.displayName.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }) else { return }
        notespace.displayName = trimmed
        saveImmediately()
        reloadNotespaces()
    }

    func reorderNotespaces(_ ordered: [Vault]) {
        for (index, vault) in ordered.enumerated() {
            vault.sortOrder = index
        }
        saveImmediately()
        reloadNotespaces()
    }

    /// Delete a notespace. Pass a target vault to move its notes there first;
    /// pass nil to permanently delete all notes (cascade).
    func deleteNotespace(_ notespace: Vault, moveNotesTo target: Vault? = nil) {
        guard notespaces.count > 1, let modelContext else { return }

        // Close and remove any windows owned by this vault (including pinned ones).
        for sticky in stickies where sticky.model.vault?.id == notespace.id {
            sticky.close()
        }
        stickies.removeAll { $0.model.vault?.id == notespace.id }

        if let target {
            // Cascade-safe: reassign all notes before deleting the vault.
            let noteIDs = notespace.stickies.map { $0.id }
            for note in Array(notespace.stickies) { note.vault = target }
            try? modelContext.save()
            Task { await AnalyticsStore.shared.updateVaultID(for: noteIDs, to: target.id) }
            modelContext.delete(notespace)
        } else {
            let noteIDs = notespace.stickies.map { $0.id }
            Task { await AnalyticsStore.shared.deleteAnalytics(for: noteIDs) }
            modelContext.delete(notespace) // cascade deletes all stickies
        }

        saveImmediately()

        // If we deleted the active workspace, switch to the first remaining one.
        if activeNotespaceID == notespace.id,
           let fallback = notespaces.first(where: { $0.id != notespace.id }) {
            switchNotespace(to: fallback)
        }

        reloadNotespaces()
    }
    
    func createNotespace(named name: String) {
        guard let modelContext else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        
        if let existingNotespace = notespaces.first(where: { $0.displayName.localizedCaseInsensitiveCompare(trimmedName) == .orderedSame }) {
            switchNotespace(to: existingNotespace)
            return
        }
        
        let notespace = Vault(displayName: trimmedName, type: VaultType.notespace)
        modelContext.insert(notespace)
        saveImmediately()
        reloadNotespaces()
        switchNotespace(to: notespace)
    }
    
    func switchToPreviousNotespace() {
        guard notespaces.count > 1,
              let idx = notespaces.firstIndex(where: { $0.id == activeNotespaceID }) else { return }
        switchNotespace(to: notespaces[(idx - 1 + notespaces.count) % notespaces.count])
    }

    func switchToNextNotespace() {
        guard notespaces.count > 1,
              let idx = notespaces.firstIndex(where: { $0.id == activeNotespaceID }) else { return }
        switchNotespace(to: notespaces[(idx + 1) % notespaces.count])
    }

    func switchNotespace(to notespace: Vault) {
        guard activeNotespaceID != notespace.id else { return }

        switchGeneration += 1
        let generation = switchGeneration

        activeNotespace?.lastFocusedNoteID = keySticky?.id
        flushPendingSave()

        activeNotespaceID = notespace.id
        UserDefaults.standard.set(notespace.id.uuidString, forKey: activeNotespaceDefaultsKey)
        WorkspaceSwitcherHUD.shared.show(workspace: notespace)

        // Instant switch when user has Reduce Motion enabled.
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            closeVisibleStickies()
            loadPersistedStickies()
            return
        }

        let outgoing = stickies.filter { $0.model.isPinned != true }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            outgoing.forEach { $0.panel?.animator().alphaValue = 0 }
        }, completionHandler: { [weak self] in
            guard let self, self.switchGeneration == generation else { return }
            outgoing.forEach { $0.close() }
            self.stickies.removeAll { $0.model.isPinned != true }

            // Open incoming windows invisibly, then fade them in.
            guard let ctx = self.modelContext else { return }
            let all = (try? ctx.fetch(FetchDescriptor<Sticky>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
            let alreadyOpen = Set(self.stickies.map { $0.id })
            let incoming: [StickyWindow] = all
                .filter { $0.vault?.id == self.activeNotespaceID || $0.isPinned == true }
                .filter { !alreadyOpen.contains($0.id) }
                .sorted { ($0.zIndex ?? 0) < ($1.zIndex ?? 0) }
                .compactMap { model in
                    guard !self.stickies.contains(where: { $0.id == model.id }) else { return nil }
                    let w = StickyWindow(model: model)
                    self.stickies.append(w)
                    w.show(initialAlpha: 0)
                    return w
                }

            // 60ms overlap before fade-in begins.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                guard let self, self.switchGeneration == generation else { return }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.18
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    incoming.forEach { $0.panel?.animator().alphaValue = 1.0 }
                }, completionHandler: { [weak self] in
                    guard let self, self.switchGeneration == generation else { return }
                    if let focusID = self.activeNotespace?.lastFocusedNoteID,
                       let target = self.stickies.first(where: { $0.id == focusID }) {
                        target.focus()
                    }
                })
            }
        })
    }
    
    func scheduleSave(contentChangedNoteID: UUID? = nil) {
        if let contentChangedNoteID {
            pendingAnalyticsNoteIDs.insert(contentChangedNoteID)
        }
        
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.saveImmediately()
            }
        }
    }
    
    func saveImmediately() {
        do {
            try modelContext?.save()
            enqueuePendingAnalyticsNotes()
        } catch {
            assertionFailure("Failed to save stickies: \(error)")
        }
    }
    
    func flushPendingSave() {
        saveTask?.cancel()
        saveTask = nil
        saveImmediately()
    }
    
    private func enqueuePendingAnalyticsNotes() {
        let noteIDs = pendingAnalyticsNoteIDs
        pendingAnalyticsNoteIDs.removeAll()
        
        for noteID in noteIDs {
            Task {
                await AnalyticsStore.shared.enqueueNoteForProcessing(noteID)
            }
        }
    }
    
    private func prepareNotespaces() {
        guard let modelContext else { return }
        reloadNotespaces()
        
        let defaultNotespace: Vault
        if let existingDefault = notespaces.first {
            defaultNotespace = existingDefault
        } else {
            defaultNotespace = Vault(displayName: "Default", type: VaultType.notespace)
            modelContext.insert(defaultNotespace)
            saveImmediately()
            reloadNotespaces()
        }
        
        moveUnassignedStickies(to: defaultNotespace)
        restoreActiveNotespace(defaultNotespace: defaultNotespace)
    }
    
    private func reloadNotespaces() {
        guard let modelContext else { return }
        do {
            notespaces = try modelContext.fetch(FetchDescriptor<Vault>())
                .filter { $0.type == VaultType.notespace }
                .sorted {
                    let a = $0.sortOrder ?? Int.max
                    let b = $1.sortOrder ?? Int.max
                    return a != b ? a < b : $0.displayName < $1.displayName
                }
        } catch {
            assertionFailure("Failed to load notespaces: \(error)")
        }
    }
    
    private func restoreActiveNotespace(defaultNotespace: Vault) {
        let persistedID = UserDefaults.standard.string(forKey: activeNotespaceDefaultsKey).flatMap(UUID.init(uuidString:))
        let restoredNotespace = persistedID.flatMap { id in
            notespaces.first { $0.id == id }
        }
        let activeNotespace = restoredNotespace ?? defaultNotespace
        
        activeNotespaceID = activeNotespace.id
        UserDefaults.standard.set(activeNotespace.id.uuidString, forKey: activeNotespaceDefaultsKey)
    }
    
    private func moveUnassignedStickies(to notespace: Vault) {
        guard let modelContext else { return }
        
        do {
            let descriptor = FetchDescriptor<Sticky>()
            let unassignedStickies = try modelContext.fetch(descriptor).filter { $0.vault == nil }
            guard !unassignedStickies.isEmpty else { return }
            
            for sticky in unassignedStickies {
                sticky.vault = notespace
            }
            saveImmediately()
        } catch {
            assertionFailure("Failed to migrate unassigned stickies: \(error)")
        }
    }
    
    private func loadPersistedStickies() {
        guard let modelContext else { return }

        do {
            let all = try modelContext.fetch(FetchDescriptor<Sticky>(sortBy: [SortDescriptor(\.createdAt)]))
            let inActiveVault = all.filter { $0.vault?.id == activeNotespaceID }

            if all.isEmpty {
                createWelcomeSticky()
            } else {
                // Show notes in the active vault plus pinned notes from any vault.
                // Skip notes already open (pinned notes kept from the previous workspace).
                let alreadyOpen = Set(stickies.map { $0.id })
                let toShow = all.filter {
                    $0.vault?.id == activeNotespaceID || $0.isPinned == true
                }
                toShow
                    .filter { !alreadyOpen.contains($0.id) }
                    .sorted { ($0.zIndex ?? 0) < ($1.zIndex ?? 0) }
                    .forEach(openWindow(for:))

                // Restore the note that was focused when we last left this workspace.
                if let focusID = activeNotespace?.lastFocusedNoteID,
                   let target = stickies.first(where: { $0.id == focusID }) {
                    target.focus()
                }
            }
        } catch {
            assertionFailure("Failed to load persisted stickies: \(error)")
        }
    }
    
    private func closeVisibleStickies() {
        // Pinned notes stay on screen across workspace switches.
        for sticky in stickies where sticky.model.isPinned != true {
            sticky.close()
        }
        stickies.removeAll { $0.model.isPinned != true }
    }
    
    private func openWindow(for stickyModel: Sticky) {
        guard !stickies.contains(where: { $0.id == stickyModel.id }) else { return }
        
        let sticky = StickyWindow(model: stickyModel)
        stickies.append(sticky)
        sticky.show()
    }
    
    private func createWelcomeSticky() {
        createSticky(
            content: "# Welcome to StickiesPro\n\nUse Command-N to create a new sticky whenever you need one.",
            color: StickyPalette.creationColor(at: 0)
        )
    }
    
    private func nextStickyPosition() -> CGPoint {
        let screenFrame = NSScreen.main?.visibleFrame ?? .zero
        let basePosition: CGPoint
        
        if let lastSticky = stickies.last {
            basePosition = CGPoint(x: lastSticky.position.x + 32, y: lastSticky.position.y - 32)
        } else {
            basePosition = CGPoint(
                x: screenFrame.minX + 100,
                y: screenFrame.maxY - 100
            )
        }
        
        return CGPoint(
            x: min(max(basePosition.x, screenFrame.minX + 20), screenFrame.maxX - 300),
            y: min(max(basePosition.y, screenFrame.minY + 60), screenFrame.maxY - 60)
        )
    }
}

/// Represents a single floating sticky note window
@MainActor
class StickyWindow: NSObject, ObservableObject, Identifiable, NSWindowDelegate {
    let model: Sticky
    
    var id: UUID {
        model.id
    }
    
    @Published var content: String {
        didSet {
            guard content != oldValue else { return }
            model.content = content
            model.modifiedAt = Date()
            StickyWindowManager.shared.objectWillChange.send()
            StickyWindowManager.shared.scheduleSave(contentChangedNoteID: id)
        }
    }
    
    @Published var color: Color {
        didSet {
            model.color = StickyColorCodec.hex(from: color)
            model.modifiedAt = Date()
            StickyWindowManager.shared.objectWillChange.send()
            StickyWindowManager.shared.scheduleSave()
        }
    }
    
    @Published var position: CGPoint {
        didSet {
            guard position != oldValue else { return }
            model.positionX = position.x
            model.positionY = position.y
            model.modifiedAt = Date()
            StickyWindowManager.shared.scheduleSave()
        }
    }
    
    @Published var audioAttachment: StickyAudioAttachment? {
        didSet {
            guard audioAttachment != oldValue else { return }
            audioPlayer.load(audioAttachment)
            model.audioFilename = audioAttachment?.filename
            model.audioBookmarkData = audioAttachment?.bookmarkData
            model.audioDuration = audioAttachment?.duration
            model.audioTranscription = audioAttachment?.transcription
            model.modifiedAt = Date()
            StickyWindowManager.shared.objectWillChange.send()
            StickyWindowManager.shared.scheduleSave()
        }
    }
    
    private(set) var panel: NSPanel?
    private(set) var shadeController: WindowShadeController?
    private let audioPlayer = AudioAttachmentPlayer()
    private var hostingView: NSHostingView<AnyView>?
    private var isClosing = false

    private var expandedWidth: CGFloat  { CGFloat(model.width  ?? 280) }
    private var expandedHeight: CGFloat { CGFloat(model.height ?? 320) }
    
    init(model: Sticky) {
        self.model = model
        self.content = model.content
        self.color = StickyColorCodec.color(from: model.color)
        self.position = CGPoint(x: model.positionX, y: model.positionY)
        if let audioFilename = model.audioFilename, let audioBookmarkData = model.audioBookmarkData {
            self.audioAttachment = StickyAudioAttachment(
                filename: audioFilename,
                bookmarkData: audioBookmarkData,
                duration: model.audioDuration,
                transcription: model.audioTranscription
            )
        } else {
            self.audioAttachment = nil
        }
        super.init()
        audioPlayer.load(audioAttachment)
    }
    
    var displayTitle: String {
        StickyNoteTitle.make(from: content)
    }
    
    func show(initialAlpha: CGFloat = 1.0) {
        let shadeController = WindowShadeController()
        let stickyView = StickyNoteView(
            content: Binding(
                get: { [weak self] in self?.content ?? "" },
                set: { [weak self] newValue in self?.content = newValue }
            ),
            color: Binding(
                get: { [weak self] in self?.color ?? .yellow },
                set: { [weak self] newValue in self?.setColor(newValue) }
            ),
            audioAttachment: Binding(
                get: { [weak self] in self?.audioAttachment },
                set: { [weak self] newValue in self?.audioAttachment = newValue }
            ),
            audioPlayer: audioPlayer,
            currentVaultID: model.vault?.id,
            isPinned: Binding(
                get: { [weak self] in self?.model.isPinned == true },
                set: { [weak self] newValue in
                    self?.model.isPinned = newValue
                    self?.model.modifiedAt = Date()
                    StickyWindowManager.shared.saveImmediately()
                }
            ),
            onClose: { [weak self] in
                guard let self = self else { return }
                StickyWindowManager.shared.removeSticky(self)
            },
            onNewSticky: {
                StickyWindowManager.shared.createSticky()
            },
            onMoveToNotespace: { [weak self] vault in
                guard let self else { return }
                StickyWindowManager.shared.moveSticky(self, to: vault)
            },
            onDuplicateToNotespace: { [weak self] vault in
                guard let self else { return }
                StickyWindowManager.shared.duplicateSticky(self, to: vault)
            },
            onCopyContextBlock: { [weak self] in
                guard let self else { return }
                let text = WorkspaceContextExporter.exportNote(self.model)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            },
            windowShadeController: shadeController
        )
        let rootView: AnyView
        if let modelContext = StickyWindowManager.shared.modelContext {
            rootView = AnyView(stickyView.modelContext(modelContext))
        } else {
            rootView = AnyView(stickyView)
        }
        
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.sizingOptions = []
        hostingView.translatesAutoresizingMaskIntoConstraints = true
        hostingView.autoresizingMask = [.width, .height]
        self.hostingView = hostingView
        
        let panel = StickyPanel(
            contentRect: StickyScreenFit.clamped(NSRect(
                origin: position,
                size: CGSize(width: expandedWidth, height: expandedHeight)
            )),
            styleMask: [
                .borderless,
                .resizable,
                .miniaturizable
            ],
            backing: .buffered,
            defer: false
        )
        panel.level = .normal
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        // Dragging comes from the title strip (WindowDragRegion), so text selection isn't hijacked.
        panel.isMovableByWindowBackground = false
        panel.delegate = self
        panel.minSize = NSSize(width: 220, height: 180)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        let contentView = NSView(frame: NSRect(origin: .zero, size: CGSize(width: expandedWidth, height: expandedHeight)))
        contentView.autoresizesSubviews = true
        hostingView.frame = contentView.bounds
        contentView.addSubview(hostingView)
        panel.contentView = contentView
        panel.alphaValue = initialAlpha
        panel.makeKeyAndOrderFront(nil)
        shadeController.window = panel
        shadeController.onShadeStateChanged = { [weak self] isShaded in
            guard let self else { return }
            self.model.isShaded = isShaded
            StickyWindowManager.shared.scheduleSave()
        }
        self.shadeController = shadeController
        self.panel = panel
        StickyWindowManager.shared.lastActivatedSticky = self
        // Restore shade state persisted from last session.
        if model.isShaded == true {
            shadeController.collapse()
        }
    }
    
    // MARK: - NSWindowDelegate
    
    nonisolated func windowShouldClose(_ sender: NSWindow) -> Bool {
        return true
    }
    
    nonisolated func windowWillClose(_ notification: Notification) {
        Task { @MainActor in
            guard !self.isClosing else { return }
            StickyWindowManager.shared.removeSticky(self)
        }
    }
    
    nonisolated func windowDidMove(_ notification: Notification) {
        Task { @MainActor in
            guard let panel = self.panel else { return }
            self.position = panel.frame.origin
        }
    }
    nonisolated func windowDidResize(_ notification: Notification) {
        Task { @MainActor in
            // Don't persist the shaded pill height as the note's expanded height.
            guard let panel = self.panel, self.shadeController?.isShaded != true else { return }
            self.model.width  = Double(panel.frame.width)
            self.model.height = Double(panel.frame.height)
            StickyWindowManager.shared.scheduleSave()
        }
    }
    nonisolated func windowDidBecomeMain(_ notification: Notification) {
        Task { @MainActor in
            StickyWindowManager.shared.lastActivatedSticky = self
            // Bump zIndex so this note opens on top next session.
            let maxZ = StickyWindowManager.shared.stickies.compactMap { $0.model.zIndex }.max() ?? 0
            self.model.zIndex = maxZ + 1
            StickyWindowManager.shared.scheduleSave()
        }
    }
    nonisolated func windowDidMiniaturize(_ notification: Notification) {
        // Window was miniaturized (minimized to Dock)
    }
    nonisolated func windowDidDeminiaturize(_ notification: Notification) {
        // Window was deminiaturized (restored from Dock)
    }
    func close() {
        guard !isClosing else { return }
        isClosing = true
        audioPlayer.stop()
        // Programmatic closes (hiding on notespace switch, or after removeSticky)
        // must not re-enter windowWillClose -> removeSticky, which would delete the note.
        panel?.delegate = nil
        panel?.close()
        panel = nil
        hostingView = nil
        isClosing = false
    }
    /// Pulls the panel back on screen, e.g. after a display is unplugged or the resolution changes.
    func reclampToScreens() {
        guard let panel else { return }
        let clamped = StickyScreenFit.clamped(panel.frame)
        guard clamped != panel.frame else { return }
        panel.setFrame(clamped, display: true)
    }
    func focus() {
        panel?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    func setColor(_ color: Color) {
        self.color = color
    }
}
/// NSPanel subclass that becomes key on mouse down so TextEditor works
final class StickyPanel: NSPanel {
    // Borderless panels refuse key/main status by default, which breaks
    // text editing and triggers "makeKeyWindow ... canBecomeKeyWindow" warnings.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func mouseDown(with event: NSEvent) {
        makeKeyAndOrderFront(nil)
        super.mouseDown(with: event)
    }
}

/// Keeps window frames inside the visible area of a connected screen.
enum StickyScreenFit {
    /// Returns `frame` shrunk and shifted to fit the visible frame (excluding menu bar and Dock)
    /// of the screen it overlaps most. A frame on a disconnected display overlaps no screen,
    /// so it falls back to the main screen.
    static func clamped(_ frame: NSRect) -> NSRect {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return frame }

        let best = screens.max { overlapArea($0.visibleFrame, frame) < overlapArea($1.visibleFrame, frame) }
        let screen = (best.map { overlapArea($0.visibleFrame, frame) > 0 } ?? false)
            ? best
            : (NSScreen.main ?? screens.first)
        guard let visible = screen?.visibleFrame else { return frame }

        var result = frame
        result.size.width = min(result.width, visible.width)
        result.size.height = min(result.height, visible.height)
        result.origin.x = min(max(result.minX, visible.minX), visible.maxX - result.width)
        result.origin.y = min(max(result.minY, visible.minY), visible.maxY - result.height)
        return result
    }

    private static func overlapArea(_ a: NSRect, _ b: NSRect) -> CGFloat {
        let intersection = a.intersection(b)
        return intersection.isNull ? 0 : intersection.width * intersection.height
    }
}

enum VaultType {
    static let notespace = "notespace"
}
