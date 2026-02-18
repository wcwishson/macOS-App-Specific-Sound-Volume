//
//  ContentViewModel.swift
//  SoundMaster
//
//  View model for the main content view
//

import SwiftUI
import Combine
import ServiceManagement

class ContentViewModel: ObservableObject {
    private static let muteThreshold: Float = 0.0001
    private static let defaultUnmuteVolume: Float = 0.5
    
    // MARK: - Published Properties
    
    @Published var runningApps: [RunningApp] = []
    @Published var masterVolume: Float = 1.0
    @Published var launchAtLogin: Bool = false
    @Published var outputDevices: [OutputAudioDevice] = []
    @Published var selectedOutputDeviceUID: String = ""
    
    // MARK: - Private Properties
    
    private var cancellables = Set<AnyCancellable>()
    private let appsMonitor = RunningAppsMonitor.shared
    private let audioManager = AudioManager.shared
    private var lastNonZeroMasterVolume: Float = defaultUnmuteVolume
    
    // MARK: - Initialization
    
    init() {
        setupBindings()
        loadInitialState()
    }
    
    // MARK: - Setup
    
    private func setupBindings() {
        // Bind to running apps monitor
        appsMonitor.$runningApps
            .receive(on: DispatchQueue.main)
            .assign(to: &$runningApps)
        
        // Bind to audio manager master volume and keep follow-mode rows in sync.
        audioManager.$masterVolume
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newVolume in
                guard let self else { return }
                self.masterVolume = newVolume
                if newVolume > Self.muteThreshold {
                    self.lastNonZeroMasterVolume = max(0.0, min(1.0, newVolume))
                }
                self.syncFollowModeDisplayedLevels(to: newVolume)
            }
            .store(in: &cancellables)
        
        audioManager.$outputDevices
            .receive(on: DispatchQueue.main)
            .assign(to: &$outputDevices)
        
        audioManager.$currentOutputDeviceUID
            .receive(on: DispatchQueue.main)
            .assign(to: &$selectedOutputDeviceUID)
    }
    
    private func loadInitialState() {
        masterVolume = audioManager.masterVolume
        if masterVolume > Self.muteThreshold {
            lastNonZeroMasterVolume = max(0.0, min(1.0, masterVolume))
        }
        launchAtLogin = audioManager.launchAtLoginEnabled()
        outputDevices = audioManager.outputDevices
        selectedOutputDeviceUID = audioManager.currentOutputDeviceUID
    }
    
    // MARK: - Public Methods
    
    func startMonitoring() {
        appsMonitor.refreshRunningApps()
    }
    
    // MARK: - Volume Control
    
    func setCustomVolume(_ volume: Float, for bundleId: String, appName: String) {
        let clamped = max(0.0, min(1.0, volume))
        mutateRunningApp(bundleId: bundleId) { app in
            app.mode = .custom
            app.customLevel = clamped
            app.displayedLevel = clamped
        }
        audioManager.setCustomVolume(clamped, for: bundleId, appName: appName)
    }
    
    func setFollowMaster(_ followMaster: Bool, for bundleId: String, appName: String) {
        mutateRunningApp(bundleId: bundleId) { app in
            if followMaster {
                app.mode = .followMaster
                app.customLevel = nil
                app.displayedLevel = masterVolume
            } else {
                let seedLevel = app.mode == .custom ? (app.customLevel ?? masterVolume) : masterVolume
                let clamped = max(0.0, min(1.0, seedLevel))
                app.mode = .custom
                app.customLevel = clamped
                app.displayedLevel = clamped
            }
        }
        audioManager.setFollowMaster(followMaster, for: bundleId, appName: appName)
    }
    
    func setMuted(_ muted: Bool, for bundleId: String, appName: String) {
        mutateRunningApp(bundleId: bundleId) { runningApp in
            runningApp.isMuted = muted
        }
        audioManager.setMuted(muted, for: bundleId, appName: appName)
    }
    
    func onMasterVolumeChanged() {
        let clamped = max(0.0, min(1.0, masterVolume))
        if masterVolume != clamped {
            masterVolume = clamped
        }
        if clamped > Self.muteThreshold {
            lastNonZeroMasterVolume = clamped
        }
        
        for index in runningApps.indices where runningApps[index].mode == .followMaster {
            runningApps[index].displayedLevel = clamped
        }
        
        audioManager.setMasterVolume(clamped)
    }
    
    var isMasterMuted: Bool {
        masterVolume <= Self.muteThreshold
    }
    
    func toggleMasterMute() {
        if isMasterMuted {
            let restoreLevel = max(0.01, min(1.0, lastNonZeroMasterVolume))
            masterVolume = restoreLevel
        } else {
            if masterVolume > Self.muteThreshold {
                lastNonZeroMasterVolume = max(0.0, min(1.0, masterVolume))
            }
            masterVolume = 0.0
        }
        onMasterVolumeChanged()
    }
    
    func selectOutputDevice(_ uid: String) {
        guard !uid.isEmpty else { return }
        selectedOutputDeviceUID = uid
        audioManager.selectOutputDevice(uid: uid)
    }
    
    // MARK: - Settings
    
    func onLaunchAtLoginChanged() {
        audioManager.setLaunchAtLoginEnabled(launchAtLogin)
        
        // Update the actual launch at login setting
        setLaunchAtLogin(launchAtLogin)
    }
    
    private func setLaunchAtLogin(_ enabled: Bool) {
        // Use SMAppService API for macOS 13+
        let service = SMAppService.mainApp
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            print("ContentViewModel: Error setting launch at login: \(error)")
        }
    }
    
    private func mutateRunningApp(bundleId: String, mutate: (inout RunningApp) -> Void) {
        guard let index = runningApps.firstIndex(where: { $0.id == bundleId }) else { return }
        var app = runningApps[index]
        mutate(&app)
        runningApps[index] = app
    }
    
    private func syncFollowModeDisplayedLevels(to masterLevel: Float) {
        let clamped = max(0.0, min(1.0, masterLevel))
        for index in runningApps.indices where runningApps[index].mode == .followMaster {
            runningApps[index].displayedLevel = clamped
        }
    }
}
