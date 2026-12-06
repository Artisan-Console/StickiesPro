//
//  StickiesProApp.swift
//  StickiesPro
//
//  Created by Michael Perez on 1/5/26.
//

import SwiftUI
import AppKit
import SwiftData

@main
struct StickiesProApp: App {
    static let sharedModelContainer: ModelContainer = {
        do {
            return try StickiesModelContainer.make()
        } catch {
            fatalError("Failed to create SwiftData model container: \(error)")
        }
    }()

    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @ObservedObject private var windowManager = StickyWindowManager.shared

    var body: some Scene {
        // No main window — just like Stickies.app!
        Settings {
            StickiesSettingsView()
        }
        .modelContainer(Self.sharedModelContainer)
        .commands {
            StickiesCommands()
        }

        MenuBarExtra {
            WorkspacePopoverView()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "note.text")
                Text((windowManager.activeNotespace?.displayName ?? "StickiesPro").prefix(16))
                    .font(.system(size: 12, weight: .medium))
            }
        }
        .menuBarExtraStyle(.window)
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    var windowManager = StickyWindowManager.shared
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        // Register this delegate as the provider for macOS Services (right-click → Services).
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        windowManager.configure(modelContext: StickiesProApp.sharedModelContainer.mainContext)
        Task {
            await AnalyticsStore.shared.prepare()
        }
    }

    // Receives selected text from macOS Services / Share menu.
    // The NSMessage key in Info.plist maps to this method name.
    @objc func newStickyFromService(_ pboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        guard let text = pboard.string(forType: .string), !text.isEmpty else { return }
        DispatchQueue.main.async {
            NSApp.activate()
            StickyWindowManager.shared.createSticky(content: text)
        }
    }
    
    func applicationWillTerminate(_ notification: Notification) {
        windowManager.flushPendingSave()
    }
    
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false // Keep running even with no windows
    }
}

struct StickiesCommands: Commands {
    @ObservedObject private var windowManager = StickyWindowManager.shared
    
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Sticky") {
                windowManager.createSticky()
            }
            .keyboardShortcut("n", modifiers: .command)
            Button("Copy Workspace Context") {
                windowManager.copyWorkspaceContext()
            }
            .keyboardShortcut("c", modifiers: [.shift, .command])
            .disabled(windowManager.activeNotespace == nil)
        }
        
        CommandMenu("Color") {
            ForEach(StickyPalette.colors) { item in
                Button(item.name) {
                    windowManager.setColor(item.color)
                }
                .disabled(windowManager.keySticky == nil)
            }
        }
        
        CommandGroup(after: .sidebar) {
            Menu("Workspace") {
                ForEach(Array(windowManager.notespaces.prefix(9).enumerated()), id: \.element.id) { idx, ws in
                    Button(ws.displayName) {
                        windowManager.switchNotespace(to: ws)
                    }
                    .keyboardShortcut(KeyEquivalent(Character(String(idx + 1))), modifiers: .command)
                    .disabled(windowManager.activeNotespaceID == ws.id)
                }
                if windowManager.notespaces.count > 1 {
                    Divider()
                    Button("Previous Workspace") { windowManager.switchToPreviousNotespace() }
                        .keyboardShortcut("[", modifiers: [.shift, .command])
                    Button("Next Workspace") { windowManager.switchToNextNotespace() }
                        .keyboardShortcut("]", modifiers: [.shift, .command])
                }
            }
        }
        
        CommandGroup(replacing: .windowList) {
            if windowManager.stickies.isEmpty {
                Text("No Stickies")
            } else {
                ForEach(windowManager.stickies) { sticky in
                    Button(sticky.displayTitle) {
                        sticky.focus()
                    }
                }
            }
        }
    }
}

struct StickyPaletteItem: Identifiable {
    let id: String
    let name: String
    let color: Color
}

enum StickyPalette {
    static let colors: [StickyPaletteItem] = [
        StickyPaletteItem(id: "yellow", name: "Yellow", color: .yellow),
        StickyPaletteItem(id: "blue", name: "Blue", color: .blue),
        StickyPaletteItem(id: "green", name: "Green", color: .green),
        StickyPaletteItem(id: "pink", name: "Pink", color: .pink),
        StickyPaletteItem(id: "purple", name: "Purple", color: .purple),
        StickyPaletteItem(id: "orange", name: "Orange", color: .orange),
        StickyPaletteItem(id: "gray", name: "Gray", color: .gray)
    ]
    
    static func creationColor(at index: Int) -> Color {
        colors[index % colors.count].color
    }
}
