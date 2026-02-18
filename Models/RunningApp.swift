//
//  RunningApp.swift
//  SoundMaster
//
//  Represents a running application for UI display
//

import Cocoa

struct RunningApp: Identifiable, Hashable {
    
    // MARK: - Properties
    
    let id: String              // Bundle identifier
    let name: String
    let icon: NSImage
    let pid: Int32
    var mode: VolumeMode
    var displayedLevel: Float   // Slider/UI level currently shown (0.0 to 1.0)
    var customLevel: Float?     // Custom value when mode == .custom
    var isMuted: Bool
    var supportsCustomControl: Bool
    
    // MARK: - Initialization
    
    init(
        id: String,
        name: String,
        icon: NSImage,
        pid: Int32,
        mode: VolumeMode = .followMaster,
        displayedLevel: Float = 1.0,
        customLevel: Float? = nil,
        isMuted: Bool = false,
        supportsCustomControl: Bool = true
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.pid = pid
        self.mode = mode
        self.displayedLevel = displayedLevel
        self.customLevel = customLevel
        self.isMuted = isMuted
        self.supportsCustomControl = supportsCustomControl
    }
    
    // MARK: - Hashable
    
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
    
    static func == (lhs: RunningApp, rhs: RunningApp) -> Bool {
        lhs.id == rhs.id
    }
}
