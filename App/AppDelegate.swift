//
//  AppDelegate.swift
//  SoundMaster
//
//  AppKit lifecycle integration and single-owner window coordinator
//

import Cocoa
import SwiftUI

enum AppPresentationState {
    case foreground
    case background
    case terminating
}

final class AppLifecycleCoordinator: NSObject, NSWindowDelegate {
    static let shared = AppLifecycleCoordinator()
    
    private var windowController: NSWindowController?
    private(set) var state: AppPresentationState = .foreground
    
    private override init() {
        super.init()
    }
    
    func start() {
        ensureMainWindow()
        showForeground()
    }
    
    func showForeground() {
        state = .foreground
        NSApp.setActivationPolicy(.regular)
        ensureMainWindow()
        windowController?.showWindow(nil)
        windowController?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    
    func enterBackground() {
        state = .background
        windowController?.window?.orderOut(nil)
        NSApp.setActivationPolicy(.accessory)
    }
    
    func terminateApp() {
        state = .terminating
        AudioManager.shared.restoreAllVolumes()
        PersistenceManager.shared.saveSettings()
        NSApp.terminate(nil)
    }
    
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        enterBackground()
        return false
    }
    
    private func ensureMainWindow() {
        if let window = windowController?.window {
            window.delegate = self
            return
        }
        
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.center()
        window.title = "Sound Master"
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 350, height: 400)
        window.delegate = self
        window.contentView = NSHostingView(rootView: ContentView())
        
        let controller = NSWindowController(window: window)
        self.windowController = controller
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItemController: StatusItemController?
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let appIcon = NSImage(named: "AppIcon") {
            NSApplication.shared.applicationIconImage = appIcon
        }
        statusItemController = StatusItemController.shared
        AppLifecycleCoordinator.shared.start()
    }
    
    func applicationWillTerminate(_ notification: Notification) {
        AudioManager.shared.restoreAllVolumes()
        PersistenceManager.shared.saveSettings()
    }
    
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AudioManager.shared.restoreAllVolumes()
        PersistenceManager.shared.saveSettings()
        return .terminateNow
    }
    
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        AppLifecycleCoordinator.shared.showForeground()
        return true
    }
}
