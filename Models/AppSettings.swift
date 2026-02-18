//
//  AppSettings.swift
//  SoundMaster
//
//  Persistent settings storage model (V2)
//

import Foundation

struct AppSettings: Codable {
    static let currentSchemaVersion = 2
    
    var schemaVersion: Int
    var deviceProfiles: [String: DeviceProfile] // keyed by output device UID
    var launchAtLogin: Bool
    var lastUpdated: Date
    
    init(
        schemaVersion: Int = AppSettings.currentSchemaVersion,
        deviceProfiles: [String: DeviceProfile] = [:],
        launchAtLogin: Bool = false,
        lastUpdated: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.deviceProfiles = deviceProfiles
        self.launchAtLogin = launchAtLogin
        self.lastUpdated = lastUpdated
    }
    
    mutating func profile(for deviceUID: String) -> DeviceProfile {
        if let existing = deviceProfiles[deviceUID] {
            return existing
        }
        let profile = DeviceProfile(deviceUID: deviceUID)
        deviceProfiles[deviceUID] = profile
        return profile
    }
    
    mutating func setRule(_ rule: AppVolumeRule, on deviceUID: String) {
        var profile = profile(for: deviceUID)
        profile.rules[rule.id] = rule
        profile.updatedAt = Date()
        deviceProfiles[deviceUID] = profile
        lastUpdated = Date()
    }
    
    mutating func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLogin = enabled
        lastUpdated = Date()
    }
    
    func masterVolume(on deviceUID: String) -> Float? {
        deviceProfiles[deviceUID]?.masterVolume
    }
    
    mutating func setMasterVolume(_ masterVolume: Float, on deviceUID: String) {
        var profile = profile(for: deviceUID)
        profile.masterVolume = AppVolumeRule.clampLevel(masterVolume)
        profile.updatedAt = Date()
        deviceProfiles[deviceUID] = profile
        lastUpdated = Date()
    }
}
