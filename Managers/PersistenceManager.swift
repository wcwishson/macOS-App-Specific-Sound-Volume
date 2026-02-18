//
//  PersistenceManager.swift
//  SoundMaster
//
//  Handles saving and loading of app settings
//

import Foundation

class PersistenceManager {
    
    // MARK: - Singleton
    
    static let shared = PersistenceManager()
    
    // MARK: - Properties
    
    private let fileManager = FileManager.default
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    
    private var appSupportURL: URL? {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("SoundMaster", isDirectory: true)
    }
    
    private var settingsURL: URL? {
        appSupportURL?.appendingPathComponent("settings.json")
    }
    
    private(set) var settings: AppSettings
    private var pendingLegacyMigration: LegacyAppSettings?
    
    // MARK: - Initialization
    
    private init() {
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        settings = AppSettings()
        loadSettings()
    }
    
    // MARK: - Public Methods
    
    func loadSettings() {
        guard let url = settingsURL else {
            print("PersistenceManager: Could not get settings URL")
            return
        }
        
        guard fileManager.fileExists(atPath: url.path) else {
            print("PersistenceManager: No settings file found, using defaults")
            return
        }
        
        do {
            let data = try Data(contentsOf: url)
            if let v2Settings = try? decoder.decode(AppSettings.self, from: data),
               v2Settings.schemaVersion == AppSettings.currentSchemaVersion {
                settings = v2Settings
                pendingLegacyMigration = nil
                print("PersistenceManager: Loaded V2 settings with \(settings.deviceProfiles.count) device profiles")
                return
            }
            
            // Fallback to legacy decode. Migration is completed once the active output device UID is known.
            let legacy = try decoder.decode(LegacyAppSettings.self, from: data)
            pendingLegacyMigration = legacy
            settings = AppSettings(launchAtLogin: legacy.launchAtLogin, lastUpdated: legacy.lastUpdated)
            print("PersistenceManager: Loaded legacy settings awaiting migration for \(legacy.appVolumes.count) apps")
        } catch {
            print("PersistenceManager: Error loading settings: \(error)")
            settings = AppSettings()
        }
    }
    
    func saveSettings() {
        guard let url = settingsURL else {
            print("PersistenceManager: Could not get settings URL")
            return
        }
        
        // Create directory if needed
        if let directoryURL = appSupportURL {
            do {
                try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            } catch {
                print("PersistenceManager: Error creating directory: \(error)")
                return
            }
        }
        
        do {
            let data = try encoder.encode(settings)
            try data.write(to: url, options: .atomic)
            let ruleCount = settings.deviceProfiles.values.reduce(0) { $0 + $1.rules.count }
            print("PersistenceManager: Saved settings for \(ruleCount) app rules")
        } catch {
            print("PersistenceManager: Error saving settings: \(error)")
        }
    }
    
    func completeLegacyMigrationIfNeeded(currentDeviceUID: String) {
        guard let legacy = pendingLegacyMigration else { return }
        
        var migratedSettings = AppSettings(
            launchAtLogin: legacy.launchAtLogin,
            lastUpdated: legacy.lastUpdated
        )
        var profile = DeviceProfile(
            deviceUID: currentDeviceUID,
            masterVolume: AppVolumeRule.clampLevel(legacy.masterVolume)
        )
        
        for (bundleId, legacyVolume) in legacy.appVolumes {
            let rule = AppVolumeRule(
                bundleId: bundleId,
                appName: legacyVolume.appName,
                mode: .custom,
                customLevel: AppVolumeRule.clampLevel(legacyVolume.volume),
                isMuted: legacyVolume.isMuted,
                updatedAt: legacyVolume.lastModified
            )
            profile.rules[bundleId] = rule
        }
        
        migratedSettings.deviceProfiles[currentDeviceUID] = profile
        migratedSettings.lastUpdated = Date()
        
        settings = migratedSettings
        pendingLegacyMigration = nil
        saveSettings()
        
        print("PersistenceManager: Migrated legacy settings into V2 schema for device \(currentDeviceUID)")
    }
    
    // MARK: - Convenience Methods
    
    func setRule(_ rule: AppVolumeRule, on deviceUID: String) {
        settings.setRule(rule, on: deviceUID)
        saveSettings()
    }
    
    func setLaunchAtLogin(_ enabled: Bool) {
        settings.setLaunchAtLogin(enabled)
        saveSettings()
    }
    
    func getRules(on deviceUID: String) -> [String: AppVolumeRule] {
        settings.deviceProfiles[deviceUID]?.rules ?? [:]
    }
    
    func getMasterVolume(on deviceUID: String) -> Float? {
        settings.masterVolume(on: deviceUID)
    }
    
    func setMasterVolume(_ masterVolume: Float, on deviceUID: String) {
        settings.setMasterVolume(masterVolume, on: deviceUID)
        saveSettings()
    }
}

// MARK: - Legacy Schema

private struct LegacyAppVolume: Codable {
    let id: String
    let appName: String
    let volume: Float
    let isMuted: Bool
    let lastModified: Date
}

private struct LegacyAppSettings: Codable {
    var appVolumes: [String: LegacyAppVolume]
    var masterVolume: Float
    var lastUpdated: Date
    var launchAtLogin: Bool
    var version: String
}
