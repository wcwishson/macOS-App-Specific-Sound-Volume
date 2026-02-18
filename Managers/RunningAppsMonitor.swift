//
//  RunningAppsMonitor.swift
//  SoundMaster
//
//  Monitors running applications using NSWorkspace
//

import Cocoa
import Combine

class RunningAppsMonitor: ObservableObject {
    
    // MARK: - Singleton
    
    static let shared = RunningAppsMonitor()
    
    // MARK: - Published Properties
    
    @Published private(set) var runningApps: [RunningApp] = []
    
    // MARK: - Properties
    
    private var workspaceObservers: [NSObjectProtocol] = []
    private var cancellables = Set<AnyCancellable>()
    private var periodicRefreshTimer: Timer?
    
    // MARK: - Initialization
    
    private init() {
        setupObservers()
        setupBindings()
        setupPeriodicRefresh()
        refreshRunningApps()
    }
    
    deinit {
        periodicRefreshTimer?.invalidate()
        removeObservers()
    }
    
    // MARK: - Setup
    
    private func setupObservers() {
        // Observe app launch
        let launchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               let bundleId = app.bundleIdentifier {
                // Notify AudioManager about the launched app
                AudioManager.shared.handleAppLaunched(bundleID: bundleId)
            }
            self?.refreshRunningApps()
        }
        workspaceObservers.append(launchObserver)
        
        // Observe app termination
        let terminateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               let bundleId = app.bundleIdentifier {
                // Notify AudioManager about the quit app
                AudioManager.shared.handleAppQuit(bundleID: bundleId)
            }
            self?.refreshRunningApps()
        }
        workspaceObservers.append(terminateObserver)
        
        // Observe app activation
        let activateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshRunningApps()
        }
        workspaceObservers.append(activateObserver)
    }
    
    private func removeObservers() {
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }
    
    private func setupBindings() {
        AudioManager.shared.$stateVersion
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshRunningApps()
            }
            .store(in: &cancellables)
    }
    
    private func setupPeriodicRefresh() {
        periodicRefreshTimer?.invalidate()
        periodicRefreshTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshRunningApps()
        }
        periodicRefreshTimer?.tolerance = 0.25
    }
    
    // MARK: - Public Methods
    
    func refreshRunningApps() {
        let workspace = NSWorkspace.shared
        let apps = AudioManager.shared.resolveRunningApps(from: workspace.runningApplications)
        
        DispatchQueue.main.async {
            self.runningApps = apps
        }
    }
}
