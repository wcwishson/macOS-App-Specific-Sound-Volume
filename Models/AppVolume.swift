//
//  AppVolume.swift
//  SoundMaster
//
//  Per-app volume policy model (V2 schema)
//

import Foundation

enum VolumeMode: String, Codable, Hashable {
    case followMaster
    case custom
}

struct AppVolumeRule: Codable, Identifiable, Hashable {
    let id: String              // Bundle identifier
    var appName: String
    var mode: VolumeMode
    var customLevel: Float?     // Valid only when mode == .custom
    var isMuted: Bool
    var updatedAt: Date
    
    init(
        bundleId: String,
        appName: String,
        mode: VolumeMode = .followMaster,
        customLevel: Float? = nil,
        isMuted: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.id = bundleId
        self.appName = appName
        self.mode = mode
        self.customLevel = customLevel.map(Self.clampLevel)
        self.isMuted = isMuted
        self.updatedAt = updatedAt
    }
    
    static func clampLevel(_ value: Float) -> Float {
        max(0.0, min(1.0, value))
    }
    
    mutating func setCustomLevel(_ level: Float) {
        mode = .custom
        customLevel = Self.clampLevel(level)
        updatedAt = Date()
    }
    
    mutating func setFollowMaster() {
        mode = .followMaster
        customLevel = nil
        updatedAt = Date()
    }
    
    mutating func setMuted(_ muted: Bool) {
        isMuted = muted
        updatedAt = Date()
    }
    
    func resolvedLevel(masterLevel: Float) -> Float {
        switch mode {
        case .followMaster:
            return Self.clampLevel(masterLevel)
        case .custom:
            return Self.clampLevel(customLevel ?? masterLevel)
        }
    }
}

struct DeviceProfile: Codable, Hashable {
    let deviceUID: String
    var masterVolume: Float?
    var rules: [String: AppVolumeRule] // bundleID -> rule
    var updatedAt: Date
    
    init(
        deviceUID: String,
        masterVolume: Float? = nil,
        rules: [String: AppVolumeRule] = [:],
        updatedAt: Date = Date()
    ) {
        self.deviceUID = deviceUID
        self.masterVolume = masterVolume.map(AppVolumeRule.clampLevel)
        self.rules = rules
        self.updatedAt = updatedAt
    }
}
