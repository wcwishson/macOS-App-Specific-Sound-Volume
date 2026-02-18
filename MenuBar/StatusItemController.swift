//
//  StatusItemController.swift
//  SoundMaster
//
//  Manages the menu bar status item with left/right click handlers
//

import Cocoa

class StatusItemController: NSObject {
    
    // MARK: - Singleton
    
    static let shared = StatusItemController()
    
    // MARK: - Properties
    
    private var statusItem: NSStatusItem?
    
    // MARK: - Initialization
    
    private override init() {
        super.init()
        setupStatusItem()
    }
    
    // MARK: - Setup
    
    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        
        if let button = statusItem?.button {
            button.image = loadMenuBarImage(named: "MenuBarIconMedium")
            
            // Set up mouse event handlers
            button.action = #selector(statusItemClicked(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }
    
    // MARK: - Click Handlers
    
    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick =
            event?.type == .rightMouseUp
            || event?.type == .rightMouseDown
            || event?.modifierFlags.contains(.control) == true
        
        if isRightClick {
            showRightClickMenu(from: sender)
            return
        }
        
        showMainWindow()
    }
    
    // MARK: - Actions
    
    private func showMainWindow() {
        AppLifecycleCoordinator.shared.showForeground()
    }
    
    private func showRightClickMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        let quitItem = NSMenuItem(title: "Quit Sound Master", action: #selector(StatusItemController.quitAppAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        
        let popupOrigin = NSPoint(x: 0, y: button.bounds.height + 4)
        menu.popUp(positioning: nil, at: popupOrigin, in: button)
    }
    
    @objc func quitAppAction() {
        AudioManager.shared.restoreAllVolumes()
        PersistenceManager.shared.saveSettings()
        AppLifecycleCoordinator.shared.terminateApp()
    }
    
    // MARK: - Public Methods
    
    func updateIcon(volume: Float) {
        let assetName: String
        let fallbackSymbolName: String
        if volume <= 0 {
            assetName = "MenuBarIconMute"
            fallbackSymbolName = "speaker.slash"
        } else if volume < 0.33 {
            assetName = "MenuBarIconLow"
            fallbackSymbolName = "speaker.wave.1"
        } else if volume < 0.66 {
            assetName = "MenuBarIconMedium"
            fallbackSymbolName = "speaker.wave.2"
        } else {
            assetName = "MenuBarIconHigh"
            fallbackSymbolName = "speaker.wave.3"
        }
        
        guard let button = statusItem?.button else { return }
        
        if let customImage = loadMenuBarImage(named: assetName) {
            button.image = customImage
        } else if let fallbackImage = NSImage(systemSymbolName: fallbackSymbolName, accessibilityDescription: "Sound Master") {
            fallbackImage.isTemplate = true
            button.image = fallbackImage
        }
    }
    
    private func loadMenuBarImage(named name: String) -> NSImage? {
        if let image = NSImage(named: name) {
            image.isTemplate = true
            image.size = NSSize(width: 18, height: 18)
            return image
        }
        return nil
    }
}
