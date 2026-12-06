# StickiesPro — Workspace Management Design & Implementation Spec

**Status:** Decision-Locked (Ready for Engineering Sizing & Implementation)  
**Target Platform:** macOS 26+ (SwiftUI, AppKit `NSPanel`, Liquid Glass, SwiftData, FoundationModels, GRDB)  
**Primary Codebase Touchpoints:** `StickyModels.swift`, `StickySchema.swift`, `StickyWindowManager.swift`, `StickiesProApp.swift`, `StickyNoteView.swift`, `StickiesSettingsView.swift`, `AnalyticsStore.swift`

---

## Executive Summary

StickiesPro is a windowless, floating-panel macOS utility built around borderless Liquid Glass notes (`StickyPanel`). This specification resolves all 10 open design questions for **Workspace Management**, locks the data model and UX contracts, and breaks delivery into three sized implementation phases so coding agents can estimate and execute without ambiguity.

### Core Decisions at a Glance

| # | Question | Locked Decision |
|---|----------|----------------|
| 1 | Semantic model | **Project / Context Desk** (UI term: **Workspace**; persistence entity: `Vault` with `type == "notespace"`). Optimized for 1–12 active workspaces. |
| 2 | Switcher surface | **Menu Bar Extra popover** (primary chrome) + **keyboard shortcuts & transient Liquid Glass HUD** (fast path) + **note context menu** (note-level actions). No permanently floating pill. |
| 3 | Cross-workspace visibility | **Single-vault ownership + `Sticky.isPinned: Bool`**. Pinned notes stay on screen uninterrupted across workspace switches; no separate system vault. |
| 4 | Switch transition | **Overlapped opacity cross-fade** (`150ms` out / `180ms` in via `NSAnimationContext` on `panel.alphaValue`), instant fallback when Reduce Motion is enabled. |
| 5 | Create / Rename / Delete | Inline create & double-click rename in Menu Bar popover; non-deletable last workspace; 3-option delete alert when non-empty (**Move to Fallback & Delete** default, **Delete All**, **Cancel**). |
| 6 | Scoped state | **Per-note:** position, **size (`width`/`height`)**, **`isShaded`**, **`zIndex`**, color, `isPinned`. **Per-workspace:** `sortOrder`, `lastFocusedNoteID`, `accentColorHex`, `systemPrompt`, `contextSummary`. **Global:** typography (`fontSize`, `fontDesign`). |
| 7 | macOS Spaces | **Intentionally orthogonal** in v1 (keep `.canJoinAllSpaces` + `.fullScreenAuxiliary`). No private SkyLight Space-ID APIs. Optional per-Space toggle deferred to Phase 2. |
| 8 | LLM context management | **Workspace = Context Bundle; Note = Context Block.** Add `systemPrompt` & `contextSummary` to `Vault`; 1-click XML-delimited Markdown copy/export with token estimate. |
| 9 | Move / Copy note UX | **Right-click context menu** (`Move to Workspace ▸`, `Duplicate to Workspace ▸`, `Pin Across All Workspaces`) in v1; drag-to-popover deferred to Phase 2. |
| 10 | `ExternalNote` & File Vaults | **Linked read-only reference folders** (Phase 3). Indexed into `AnalyticsStore`, summoned on-demand from a Reference Drawer as neutral-glass read-only panels—never auto-spawning a folder full of windows. |

---

## Detailed Design Decisions

### 1. Semantic Model: What Is a Workspace?

**Decision:** A workspace is a **project or context desk**—a persistent spatial layout of notes belonging to a coherent body of work (e.g., `"Default"`, `"Client A"`, `"Q3 Architecture"`, `"Prompt Lab"`). It is **not** a time-based session or a rigid GTD mode.

- **Terminology:** Standardize all user-facing strings on **Workspace** (replacing `"Notespace"` in `StickiesCommands` and `StickiesSettingsView`). Keep the underlying SwiftData model named `Vault` and `VaultType.notespace = "notespace"` to avoid unnecessary churn across `AnalyticsStore`.
- **Cardinality:** Optimize UX for **2–9 active workspaces** (direct keyboard jump slots `1`–`9`), while supporting scrollable lists for 10+.
- **Default & Empty Workspace Behavior:**
  - Every install retains at least one workspace (existing `"Default"` is preserved on upgrade; fresh installs create `"Default"`).
  - **Fix existing quirk in `StickyWindowManager.loadPersistedStickies()`:** Currently, switching to any workspace with 0 notes calls `createWelcomeSticky()`. Change this so:
    - The welcome note is created **only** on first-ever launch when total `Sticky` count across *all* vaults is `0`.
    - Creating a new workspace via UI automatically spawns **one blank, focused sticky** in that workspace so the user never switches to an invisible app with zero windows.
    - Switching to an existing workspace that was emptied by the user leaves it clean (or shows only pinned notes) without re-injecting the welcome note.

---

### 2. Workspace Switcher Surface

**Decision:** Three coordinated surfaces, zero permanently floating chrome:

1. **Menu Bar Extra (Primary Persistent Surface):**
   - Implement via SwiftUI `MenuBarExtra` (`.menuBarExtraStyle(.window)`) in `StickiesProApp`.
   - Menu bar label: compact SF Symbol (`square.stack.3d.up.fill` or `note.text`) + optional active workspace name (truncated to ~16 chars; toggleable in Settings, default **icon + name** so current context is always glanceable).
   - Popover (~280pt wide, native Liquid Glass material) contains:
     - **Workspace list** (ordered by `sortOrder`): color dot, workspace name (double-click to rename), note count badge (`N` notes), active checkmark, hover `⋯` menu (Rename, Edit Context, Export LLM Context, Delete).
     - **Inline `+ New Workspace` row** at bottom of list.
     - **Quick actions footer:** `New Sticky (⌘N)`, `Copy Workspace Context (⇧⌘C)`, `Settings (⌘,)`.
2. **Keyboard Shortcuts + Transient Switcher HUD (Fast Path):**
   - When StickiesPro is active:
     - `⌘1`–`⌘9`: Jump directly to workspace at index `0`–`8`.
     - `⇧⌘[` / `⇧⌘]`: Previous / Next workspace (wraps around).
     - `⇧⌘N`: Open Menu Bar popover focused on new-workspace input.
   - **Transient HUD (`WorkspaceSwitcherHUD`):** A non-activating, click-through `NSPanel` (`level = .floating`, `ignoresMouseEvents = true`, `.canJoinAllSpaces`, `.fullScreenAuxiliary`) centered near the top third of `NSScreen.main`. Displays a Liquid Glass capsule with workspace color dot, name, and note count for `900ms`, then fades out over `200ms`. Fires on every workspace switch (especially valuable when switching via keyboard or when pinned notes dominate the screen).
3. **Note Right-Click Context Menu & Main Menu Bar (`StickiesCommands`):**
   - Keep `View → Workspace` in `StickiesCommands` populated with the same workspace list and shortcuts for discoverability and macOS Help menu search.
   - Note-level workspace actions live in the right-click menu on every sticky (see Decision #9).

---

### 3. Cross-Workspace Visibility & Pinning

**Decision:** Every `Sticky` belongs to **exactly one home `Vault`**, plus a boolean **`isPinned: Bool`** (default `false`). Do **not** introduce a separate system vault for pinned notes.

- **Rationale:** Preserving home-vault ownership ensures that:
  1. Unpinning a note cleanly keeps it in its home workspace.
  2. `AnalyticsStore` (`concordance_entry.vault_id`) and LLM context attribution remain accurate.
  3. No synthetic hidden vault leaks into SwiftData queries or deletion edge cases.
- **Visibility Query:** Active desk shows all stickies where:
  ```swift
  sticky.vault?.id == activeNotespaceID || sticky.isPinned
  ```
- **Switch Continuity:** During `switchNotespace(to:)`:
  - Existing `StickyWindow` instances where `sticky.model.isPinned == true` are **kept open and untouched** (not closed, not faded, no audio interruption, no cursor loss).
  - Only non-pinned windows are closed and replaced by non-pinned notes from the destination workspace.
- **Visual Affordance:**
  - Pinned notes display a subtle `pin.fill` indicator in `expandedToolbar` (between Zoom and `+`) and in `collapsedPill` (next to the title). Clicking the pin icon toggles `isPinned` directly.
  - When a pinned note is currently viewed outside its home workspace, hovering the pin icon shows a tooltip: `"Pinned (from <Home Workspace>)"`.

---

### 4. Visual Transition During Workspace Switch

**Decision:** **Fast, overlapped opacity cross-fade** (`150ms` fade-out, `180ms` fade-in, `60ms` overlap) driven by `NSAnimationContext` on `NSPanel.alphaValue`. Speed and responsiveness take precedence over theatrical motion.

- **Sequence (`switchNotespace(to: target)`):**
  1. Increment `switchGeneration += 1` (cancels any in-flight switch animation).
  2. `flushPendingSave()` and record `activeNotespace?.lastFocusedNoteID = keySticky?.id`.
  3. Partition current `stickies` into `pinnedWindows` (keep) and `outgoingWindows` (close).
  4. Fetch incoming `Sticky` models where `vault?.id == target.id && !isPinned`.
  5. Update `activeNotespaceID = target.id` and `UserDefaults`.
  6. Show `WorkspaceSwitcherHUD` for `target`.
  7. **If `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion` is `true`:**
     - Close `outgoingWindows` immediately, open incoming windows at `alphaValue = 1.0`, focus `lastFocusedNoteID` (or highest `zIndex`).
  8. **Otherwise (standard animation):**
     - Animate `outgoingWindows` `panel.animator().alphaValue = 0` over `0.15s` (`easeOut`), closing and releasing them on completion (only if not already released).
     - After `0.06s`, instantiate incoming `StickyWindow` panels with initial `alphaValue = 0`, call `orderFront(nil)` in ascending `zIndex` order (preserving exact stacking without stealing key status per window), then animate `panel.animator().alphaValue = 1` over `0.18s` (`easeInOut`).
     - On completion (if `generation == switchGeneration`), call `makeKeyAndOrderFront(nil)` on the target workspace's `lastFocusedNoteID` (or frontmost incoming note).

---

### 5. Workspace Lifecycle: Create, Rename, Delete

- **Create:**
  - Entry points: Menu Bar popover inline field, `⇧⌘N`, `StickiesSettingsView`, and Note Context Menu → `Move to New Workspace…`.
  - Validation: Trim whitespace; reject empty names; if a case-insensitive duplicate exists, either focus/switch to existing (on plain create) or show inline validation error `"A workspace with this name already exists"`.
  - Assign `sortOrder = (notespaces.map(\.sortOrder).max() ?? -1) + 1`.
  - Switch immediately to the new workspace and create one blank sticky (unless created via `Move to New Workspace…`, in which case move that note into it).
- **Rename:**
  - Double-click the workspace label in the Menu Bar popover, or choose `⋯ → Rename`.
  - Inline `TextField` with Return to commit, Escape to cancel. Same non-empty + case-insensitive uniqueness validation.
- **Delete:**
  - **Guardrail:** Disabled when `notespaces.count <= 1`.
  - **Empty workspace (`stickies.isEmpty`):** Delete immediately without modal friction.
  - **Non-empty workspace (`!stickies.isEmpty`):** Present confirmation dialog:
    - Title: `"Delete “\(workspace.displayName)”?"`
    - Message: `"This workspace contains \(count) \(count == 1 ? "sticky" : "stickies")\(pinnedCount > 0 ? " (including \(pinnedCount) pinned)" : "")."`
    - Buttons:
      1. **`Move Notes to \(fallback.displayName) & Delete`** *(default action)*
      2. **`Delete Workspace & All Notes`** *(destructive role)*
      3. **`Cancel`** *(cancel role)*
  - **Critical Persistence Order (Cascade Safety):**
    - `Vault.stickies` uses `@Relationship(deleteRule: .cascade)`.
    - For **Move & Delete**: reassign every `sticky.vault = fallbackVault`, call `try modelContext.save()`, update `AnalyticsStore` `vault_id` rows, **then** call `modelContext.delete(workspace)` and `saveImmediately()`.
    - For **Delete All**: close any open windows (including pinned windows owned by that vault!), delete `AnalyticsStore` rows for those `note_id`s, then delete `workspace` (cascade deletes stickies).
    - If the deleted workspace was active, switch to `fallback` (first remaining workspace by `sortOrder`).

---

### 6. Workspace-Scoped State (Persistence & Restoration)

Every visual property that defines "how the desk looked when I left" is persisted cleanly in SwiftData:

| Scope | Property | Current State in Codebase | Target State |
|-------|----------|---------------------------|--------------|
| `Sticky` | `positionX`, `positionY` | Persisted | Keep (clamped via `StickyScreenFit` on restore) |
| `Sticky` | `width`, `height` | **Missing** (hardcoded `280 × 320` in `StickyWindow.show()`) | **Add** (`Double`, default `280` / `320`); persist on `windowDidResize` and custom resize grip drag end |
| `Sticky` | `isShaded` | **In model, unwired** | **Wire** to `WindowShadeController` on init & `onShadeStateChanged` (restore directly as collapsed pill if `true`) |
| `Sticky` | `zIndex` | **Missing** | **Add** (`Int`, default `0`); bump to `max + 1` on `windowDidBecomeMain`; open windows in ascending `zIndex` order |
| `Sticky` | `isPinned` | **Missing** | **Add** (`Bool`, default `false`) |
| `Sticky` | `color` | Persisted | Keep |
| `Vault` | `sortOrder` | **Missing** (sorted alphabetically by `displayName`) | **Add** (`Int`, default `0`); support drag-reorder in popover |
| `Vault` | `lastFocusedNoteID` | **Missing** | **Add** (`UUID?`); restore key window on switch |
| `Vault` | `accentColorHex` | **Missing** | **Add** (`String?`); subtle dot in switcher & HUD (does **not** override per-note colors) |
| `Vault` | `systemPrompt` | **Missing** | **Add** (`String?`); workspace LLM instructions |
| `Vault` | `contextSummary` | **Missing** | **Add** (`String?`); optional generated/edited summary |
| `Vault` | `contextSummaryUpdatedAt` | **Missing** | **Add** (`Date?`) |
| App Global | `noteFontSize`, `noteFontDesign` | `@AppStorage` | **Keep global** (avoids jarring font jumps across desks) |

---

### 7. Relationship Between macOS Spaces and StickiesPro Workspaces

**Decision:** **Intentionally orthogonal in v1.**

- Keep `panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]` on `StickyPanel`.
- **Why not bind workspaces to macOS Spaces automatically?**
  - macOS provides **no public API** to query or identify individual Mission Control Space IDs (`CGSGetActiveSpace` is private SkyLight SPI and breaks sandboxing/notarization). `NSWorkspace.activeSpaceDidChangeNotification` only signals a transition without a stable Space identifier.
  - StickiesPro's primary workflow is keeping a project's notes floating over whichever full-screen IDE, browser, or terminal Space the user moves to.
- **Phase 2 Optional Setting (Safe Public API Only):**
  - Add a simple boolean setting in `StickiesSettingsView`: **"Show notes on all macOS Spaces"** (default `true`).
  - When `false`, omit `.canJoinAllSpaces` from `collectionBehavior` so macOS natively pins opened panels to the current Space. No Space-ID coupling.

---

### 8. LLM Context Management Perspective

**Decision:** **A Workspace is the Context Bundle; each Note is an atomic Context Block.**

- **Workspace-Level Metadata (`Vault`):**
  - `systemPrompt: String?` — user-authored instructions, persona, or constraints for the workspace. Edited in a lightweight `"Workspace Context"` sheet/popover opened from the Menu Bar switcher (`⋯ → Context & Prompt`).
  - `contextSummary: String?` — optional concise summary of the workspace. Includes a `"Generate Summary"` button backed by `FoundationModels` (`LanguageModelSession`, reusing the timeout/error-handling pattern in `AnalyticsStore`), editable by the user.
- **1-Click Copy / Export Format (`WorkspaceContextExporter`):**
  - Triggered via Menu Bar popover (`Copy Context` / `Export Markdown…`) or `⇧⌘C` when active.
  - Produces structured XML-delimited Markdown optimized for pasting directly into Claude, Gemini, or ChatGPT:
    ```markdown
    <workspace name="Client A">
    <system_prompt>
    You are helping draft the Q3 integration spec for Client A. Keep answers concise.
    </system_prompt>
    <summary>
    Optional workspace summary if present.
    </summary>
    <notes>
    <note title="API Rate Limits" pinned="false" updated="2026-12-05T18:10:00Z">
    # API Rate Limits
    - Burst: 100 req/s
    - Sustained: 1,000 req/min
    </note>
    <note title="Voice Memo — Kickoff" pinned="true" updated="2026-12-05T17:40:00Z">
    Notes from kickoff call.
    <audio_transcript>
    Agreed to ship v1 webhook retry logic before Friday...
    </audio_transcript>
    </note>
    </notes>
    </workspace>
    ```
  - **Rules:**
    - Omit `<system_prompt>` and `<summary>` tags entirely when nil/empty.
    - Include `<audio_transcript>` block whenever `sticky.audioTranscription` is non-empty.
    - **Note ordering:** Spatial reading order (top-to-bottom by descending `positionY` in AppKit coords, tie-break left-to-right by ascending `positionX`), since users arrange notes intentionally on screen.
    - **Pinned notes:** Included by default (`includePinned: Bool = true` toggle in popover footer).
    - **Token estimate:** Display `~\(max(1, utf8CharCount / 4)) tokens` next to the Copy button.
- **Note-Level Export:** Right-click on a single note → `Copy as Context Block` copies just that single `<note>...</note>` block.

---

### 9. "Move Note to Workspace" & Copy UX

**Decision:** **Right-click Context Menu on every note (v1)** + **Drag-to-Menu-Bar-Popover (Phase 2)**.

- **v1 Context Menu (attached to `StickyNoteView` chrome and collapsed pill):**
  - `Pin Across All Workspaces` (toggle, checkmark when `isPinned`)
  - Divider
  - `Move to Workspace ▸`
    - Lists all other workspaces (with color dot).
    - Divider
    - `New Workspace with This Note…` (prompts for name, creates workspace, moves note, optionally switches).
  - `Duplicate to Workspace ▸`
    - Lists all other workspaces (creates a new `Sticky` with new `UUID`, copying `content`, `color`, `width`, `height`, `positionX + 24`, `positionY - 24`, `audio*` fields; leaves original untouched).
  - Divider
  - `Copy as Context Block`
  - `Color ▸` (convenient parity with top menu bar)
  - `Delete Sticky`
- **Visual Behavior on Move:**
  - If `!sticky.isPinned`: animate `panel.alphaValue` to `0` (`150ms`), close window (without deleting model!), set `model.vault = targetVault`, `saveImmediately()`, update `AnalyticsStore` `vault_id`, and show brief HUD `"Moved to \(target.displayName)"`.
  - If `sticky.isPinned`: keep window on screen, update `model.vault = targetVault`, `saveImmediately()`, update `AnalyticsStore`, and show brief HUD `"Home workspace set to \(target.displayName)"`.
- **Why Drag-to-Switcher Is Deferred to Phase 2:**
  - Borderless `NSPanel` dragging uses `window.performDrag(with:)` in `WindowDragRegion`, which runs an AppKit modal window-move loop outside `NSDraggingSession` / SwiftUI `.onDrop`. Supporting drag-to-workspace cleanly requires tracking panel drop coordinates against an open popover/hot-zone or adding a dedicated drag-chip handle—better scoped as a focused Phase 2 polish task.

---

### 10. Eventual Role of `ExternalNote` & File Vaults

**Decision:** **External folders attach as read-only reference libraries linked to a Workspace (Phase 3)**—never auto-spawning a folder's entire contents as floating windows.

- **Data Model Strategy (schema-ready now, UI in Phase 3):**
  - Keep `VaultType.notespace = "notespace"` and define `VaultType.fileFolder = "file_folder"`.
  - Add `bookmarkData: Data?` to `Vault` (security-scoped bookmark for macOS file access across relaunches) and `linkedFileVaultID: UUID?` on a notespace `Vault` (linking 0..1 folder vault to a workspace).
  - Add `isOpenOnDesk: Bool = false`, `positionX`, `positionY`, `width`, `height` to `ExternalNote` when Phase 3 begins so summoned reference panels remember their placement.
- **Indexing & Sync:**
  - Watch the linked folder via `FSEvents` / `DispatchSource`, indexing `.md` / `.txt` files into `ExternalNote` records (`sourceId = relativePath`) and feeding them into `AnalyticsStore` (concordance, Dewey catalog, embeddings).
- **UX — Summonable Reference Panels:**
  - When a workspace has a linked folder, the Menu Bar popover gains a collapsible **"Files"** section (searchable list of `ExternalNote`s).
  - Clicking an `ExternalNote` opens it as a **Reference Panel** on the desk.
- **Visual Distinction: Read-Only `ExternalNote` vs. Editable `Sticky`:**

| Attribute | Editable `Sticky` | Read-Only `ExternalNote` |
|-----------|-------------------|--------------------------|
| Glass material | `.glassEffect(.regular.tint(color.opacity(0.25)))` | Neutral frosted glass (no color tint) + subtle hairline inner stroke |
| Content view | Editable `TextEditor` | Rendered read-only Markdown (`AttributedString` / Markdown view) |
| Header chrome | Collapse, Zoom, Pin, `+`, `×` (Delete) | `doc.text` icon + relative path, `Open in Editor`, `Detach as Sticky`, `×` (Dismiss) |
| Closing (`×`) | Prompts to **permanently delete** note | **Dismisses** panel from desk immediately; file on disk is untouched |
| Editing escape hatch | Direct typing | `Open in Editor` (`NSWorkspace.shared.open`) or `Detach as Sticky` (clones into an editable `Sticky` in the current workspace) |
| LLM Export | `<note title="...">` | `<reference_note path="...">` (when open on desk or selected) |

---

## Data Model & SwiftData Migration Spec (`StickiesSchemaV2`)

Create `StickiesSchemaV2` (`Schema.Version(2, 0, 0)`) in `StickySchema.swift` with a **lightweight migration stage** (`MigrationStage.lightweight(fromVersion: StickiesSchemaV1.self, toVersion: StickiesSchemaV2.self)`). Every new property **must** have a default value or be optional so lightweight migration succeeds with zero data loss.

### Model Additions

```swift
// Sticky (additions in V2)
var width: Double = 280
var height: Double = 320
var isPinned: Bool = false
var zIndex: Int = 0
// Existing: var isShaded: Bool = false (already in V1 — wire to WindowShadeController)

// Vault (additions in V2)
var sortOrder: Int = 0
var lastFocusedNoteID: UUID? = nil
var accentColorHex: String? = nil
var systemPrompt: String? = nil
var contextSummary: String? = nil
var contextSummaryUpdatedAt: Date? = nil
var bookmarkData: Data? = nil
var linkedFileVaultID: UUID? = nil
```

### `AnalyticsStore` Synchronization
Add two helper methods to `AnalyticsStore`:
1. `updateVaultID(for noteIDs: [UUID], to newVaultID: UUID)` — updates `concordance_entry.vault_id` when notes are moved between workspaces or rescued during workspace deletion.
2. `deleteAnalytics(for noteIDs: [UUID])` — removes `concordance_entry`, `note_embedding`, and `catalog_index` rows when a workspace and its notes are permanently deleted.

---

## Phased Implementation Plan (Agent Sizing Breakdown)

### Phase 1 — Core Workspace Management & State Fidelity (MVP)
*Goal: Complete, fast, reliable workspace switching, lifecycle, pinning, state restoration, and LLM context export.*

1. **PR 1.1 — Schema V2 & State Persistence (`S`)**
   - Files: `StickyModels.swift`, `StickySchema.swift`, `StickyWindowManager.swift`, `StickyNoteView.swift`
   - Add `StickiesSchemaV2` lightweight migration with all V2 properties above.
   - Persist and restore `width`, `height` (hook `windowDidResize` + `WindowResizeGrip` / `WindowEdgeResizeHandle`), `isShaded` (wire `WindowShadeController.onShadeStateChanged` and initial shaded state in `StickyWindow.show()`), and `zIndex` (update on `windowDidBecomeMain`, open in ascending `zIndex` order).
   - Fix `loadPersistedStickies()` welcome-note quirk so welcome note only spawns on true first-run (0 total notes across all vaults).
   - **Tests:** Unit tests for V1→V2 migration, geometry + shade persistence, and z-order restoration.

2. **PR 1.2 — Pinning, Move/Duplicate, Delete & Analytics Sync (`M`)**
   - Files: `StickyWindowManager.swift`, `StickyNoteView.swift`, `AnalyticsStore.swift`
   - Implement `togglePin(_:)`, `moveSticky(_:to:)`, `duplicateSticky(_:to:)`, `renameNotespace(_:to:)`, `deleteNotespace(_:moveNotesTo:)`, and `reorderNotespaces(_:)`.
   - Enforce cascade-safe Move-before-Delete ordering and add `AnalyticsStore.updateVaultID` / `deleteAnalytics`.
   - Keep pinned windows open across `switchNotespace(to:)`.
   - Add pin badge + right-click context menu on `StickyNoteView` (expanded and collapsed states).
   - **Tests:** Unit tests for pinned continuity on switch, move vs. duplicate, cascade-safe delete with reassignment, and last-workspace guard.

3. **PR 1.3 — Menu Bar Popover, Shortcuts, Cross-Fade & Switcher HUD (`M`)**
   - Files: `StickiesProApp.swift`, `StickyWindowManager.swift`, new `WorkspacePopoverView.swift`, new `WorkspaceSwitcherHUD.swift`, `StickiesSettingsView.swift`
   - Add `MenuBarExtra` (`.window` style) with workspace list, inline create, double-click rename, delete confirmation alert, and Settings toggle for showing workspace name in menu bar.
   - Add `WorkspaceSwitcherHUD` non-activating Liquid Glass capsule + `150ms`/`180ms` overlapped `alphaValue` cross-fade with `switchGeneration` cancellation and Reduce Motion fallback.
   - Wire `⌘1`–`⌘9`, `⇧⌘[`, `⇧⌘]`, `⇧⌘N` in `StickiesCommands` and standardize copy on "Workspace".

4. **PR 1.4 — LLM Context Management & Export (`S`)**
   - Files: new `WorkspaceContextExporter.swift`, new `WorkspaceContextSheet.swift`, `WorkspacePopoverView.swift`, `StickiesCommands`
   - Build `WorkspaceContextExporter` (XML-delimited Markdown, spatial reading order, audio transcript inclusion, pinned toggle, `~N tokens` estimator).
   - Add `WorkspaceContextSheet` for editing `systemPrompt` and editing/generating `contextSummary` via `FoundationModels`.
   - Wire `Copy Workspace Context (⇧⌘C)`, `Export Workspace…`, and note-level `Copy as Context Block`.
   - **Tests:** Snapshot/unit tests for XML-Markdown formatting, empty-field omission, spatial sort order, and audio transcript rendering.

### Phase 2 — Polish & Power-User Workflows
*Goal: Tactile enhancements once Phase 1 is in daily use.*
- **PR 2.1 — Drag-to-Workspace Transfer (`M`):** Add a drag handle or hover-open Menu Bar drop zone so dragging a note transfers it into a target workspace.
- **PR 2.2 — Optional macOS Space Pinning Toggle (`S`):** Add `"Show notes on all macOS Spaces"` toggle in Settings (omits `.canJoinAllSpaces` when disabled).

### Phase 3 — External File Vaults & Reference Panels
*Goal: Bridge local Markdown folders into Workspaces without cluttering the desk.*
- **PR 3.1 — File Vault Indexer (`M`):** Security-scoped folder bookmarking, `FSEvents`/`DispatchSource` watcher, `ExternalNote` upsert/prune, and `AnalyticsStore` indexing.
- **PR 3.2 — Reference Drawer & Read-Only `ExternalNote` Panels (`L`):** Collapsible Files drawer in Menu Bar popover, neutral-glass read-only Markdown `ReferencePanel`, `Open in Editor`, `Detach as Sticky`, and `<reference_note>` inclusion in `WorkspaceContextExporter`.
