//
//  AudioManager.swift
//  SoundMaster
//
//  Volume policy orchestration + process tap runtime
//

import Cocoa
import CoreAudio
import AudioToolbox
import Combine

// MARK: - Service Interfaces

struct OutputAudioDevice: Identifiable, Hashable {
    let id: String            // Same as uid
    let uid: String
    let name: String
    let deviceID: AudioDeviceID
    let isCurrentDefault: Bool
}

protocol SystemVolumeController: AnyObject {
    var onVolumeChanged: ((Float) -> Void)? { get set }
    var onDefaultOutputDeviceChanged: ((AudioDeviceID) -> Void)? { get set }
    
    func currentOutputDeviceID() -> AudioDeviceID?
    func currentOutputDeviceUID() -> String?
    func listOutputDevices() -> [OutputAudioDevice]
    func setCurrentOutputDevice(uid: String) -> Bool
    func currentMasterVolume() -> Float
    func setMasterVolume(_ value: Float)
}

struct AudioProcessDescriptor: Hashable {
    let pid: pid_t
    let bundleID: String
    let objectID: AudioObjectID
    let isRunningOutput: Bool
}

protocol ProcessCatalog: AnyObject {
    func processesByBundleID() -> [String: [AudioProcessDescriptor]]
    func supportsCustomControl(bundleID: String, pid: pid_t) -> Bool
}

protocol ProcessTapEngine: AnyObject {
    func applyCustomControl(
        bundleID: String,
        appName: String,
        processes: [AudioProcessDescriptor],
        targetGain: Float,
        muted: Bool,
        outputDeviceUID: String
    )
    
    func removeCustomControl(bundleID: String)
    func removeOrphanedControls(excluding requiredBundleIDs: Set<String>)
    func teardown()
    func isBundleControlAvailable(_ bundleID: String) -> Bool
}

protocol VolumePolicyStore: AnyObject {
    func completeMigrationIfNeeded(deviceUID: String)
    func rules(for deviceUID: String) -> [String: AppVolumeRule]
    func save(rule: AppVolumeRule, on deviceUID: String)
    func masterVolume(for deviceUID: String) -> Float?
    func setMasterVolume(_ value: Float, for deviceUID: String)
    func launchAtLoginEnabled() -> Bool
    func setLaunchAtLogin(_ enabled: Bool)
}

// MARK: - Store

final class PersistentVolumePolicyStore: VolumePolicyStore {
    private let persistenceManager = PersistenceManager.shared
    
    func completeMigrationIfNeeded(deviceUID: String) {
        persistenceManager.completeLegacyMigrationIfNeeded(currentDeviceUID: deviceUID)
    }
    
    func rules(for deviceUID: String) -> [String: AppVolumeRule] {
        persistenceManager.getRules(on: deviceUID)
    }
    
    func save(rule: AppVolumeRule, on deviceUID: String) {
        persistenceManager.setRule(rule, on: deviceUID)
    }
    
    func masterVolume(for deviceUID: String) -> Float? {
        persistenceManager.getMasterVolume(on: deviceUID)
    }
    
    func setMasterVolume(_ value: Float, for deviceUID: String) {
        persistenceManager.setMasterVolume(value, on: deviceUID)
    }
    
    func launchAtLoginEnabled() -> Bool {
        persistenceManager.settings.launchAtLogin
    }
    
    func setLaunchAtLogin(_ enabled: Bool) {
        persistenceManager.setLaunchAtLogin(enabled)
    }
}

// MARK: - HAL System Volume Controller

final class HALSystemVolumeController: SystemVolumeController {
    var onVolumeChanged: ((Float) -> Void)?
    var onDefaultOutputDeviceChanged: ((AudioDeviceID) -> Void)?
    
    private let callbackQueue = DispatchQueue(label: "com.soundmaster.system-volume-callback")
    
    private var defaultDeviceID: AudioDeviceID?
    private var systemObjectListener: AudioObjectPropertyListenerBlock?
    private var deviceVolumeListener: AudioObjectPropertyListenerBlock?
    
    init() {
        refreshDefaultOutputDevice(notify: false)
        installDefaultOutputDeviceListener()
        if let deviceID = defaultDeviceID {
            installMasterVolumeListener(for: deviceID)
        }
    }
    
    deinit {
        removeDefaultOutputDeviceListener()
        removeMasterVolumeListener()
    }
    
    func currentOutputDeviceID() -> AudioDeviceID? {
        defaultDeviceID
    }
    
    func currentOutputDeviceUID() -> String? {
        guard let deviceID = defaultDeviceID else { return nil }
        return readStringProperty(
            objectID: deviceID,
            selector: kAudioDevicePropertyDeviceUID,
            scope: kAudioObjectPropertyScopeGlobal
        )
    }
    
    func listOutputDevices() -> [OutputAudioDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        
        var size: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size
        )
        
        guard sizeStatus == noErr, size > 0 else { return [] }
        
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: AudioDeviceID(kAudioObjectUnknown), count: count)
        
        let dataStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceIDs
        )
        
        guard dataStatus == noErr else { return [] }
        
        var devices: [OutputAudioDevice] = []
        
        for deviceID in deviceIDs where isOutputCapableDevice(deviceID) {
            guard let uid = readStringProperty(
                objectID: deviceID,
                selector: kAudioDevicePropertyDeviceUID,
                scope: kAudioObjectPropertyScopeGlobal
            ) else { continue }
            
            let displayName =
                readStringProperty(
                    objectID: deviceID,
                    selector: kAudioObjectPropertyName,
                    scope: kAudioObjectPropertyScopeGlobal
                )
                ?? readStringProperty(
                    objectID: deviceID,
                    selector: kAudioDevicePropertyDeviceName,
                    scope: kAudioObjectPropertyScopeGlobal
                )
                ?? uid
            
            let isCurrentDefault = deviceID == defaultDeviceID
            devices.append(
                OutputAudioDevice(
                    id: uid,
                    uid: uid,
                    name: displayName,
                    deviceID: deviceID,
                    isCurrentDefault: isCurrentDefault
                )
            )
        }
        
        devices.sort {
            if $0.isCurrentDefault != $1.isCurrentDefault {
                return $0.isCurrentDefault && !$1.isCurrentDefault
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        
        return devices
    }
    
    func setCurrentOutputDevice(uid: String) -> Bool {
        guard let deviceID = translateDeviceUIDToDeviceID(uid) else { return false }
        
        var mutableDeviceID = deviceID
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        
        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &mutableDeviceID
        )
        
        if status != noErr {
            Logger.shared.error("HALSystemVolumeController: Failed to set default output device (\(status))")
            return false
        }
        
        return true
    }
    
    func currentMasterVolume() -> Float {
        guard let deviceID = defaultDeviceID else { return 1.0 }
        return readDeviceMasterVolume(deviceID) ?? 1.0
    }
    
    func setMasterVolume(_ value: Float) {
        guard let deviceID = defaultDeviceID else { return }
        var clamped = max(0.0, min(1.0, value))
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        
        let status = AudioObjectSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<Float32>.size),
            &clamped
        )
        
        if status != noErr {
            Logger.shared.error("HALSystemVolumeController: Failed to set system volume (\(status))")
        }
    }
    
    private func refreshDefaultOutputDevice(notify: Bool) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var value = AudioDeviceID(kAudioObjectUnknown)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &value
        )
        
        guard status == noErr, value != kAudioObjectUnknown else {
            Logger.shared.error("HALSystemVolumeController: Failed to read default output device (\(status))")
            return
        }
        
        if defaultDeviceID != value {
            removeMasterVolumeListener()
            defaultDeviceID = value
            installMasterVolumeListener(for: value)
            
            if notify {
                onDefaultOutputDeviceChanged?(value)
            }
        }
    }
    
    private func installDefaultOutputDeviceListener() {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.refreshDefaultOutputDevice(notify: true)
            self.onVolumeChanged?(self.currentMasterVolume())
        }
        
        systemObjectListener = block
        
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            callbackQueue,
            block
        )
        
        if status != noErr {
            Logger.shared.error("HALSystemVolumeController: Failed to add default device listener (\(status))")
        }
    }
    
    private func removeDefaultOutputDeviceListener() {
        guard let block = systemObjectListener else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            callbackQueue,
            block
        )
        systemObjectListener = nil
    }
    
    private func installMasterVolumeListener(for deviceID: AudioDeviceID) {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.onVolumeChanged?(self.currentMasterVolume())
        }
        
        deviceVolumeListener = block
        
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        
        let status = AudioObjectAddPropertyListenerBlock(
            deviceID,
            &address,
            callbackQueue,
            block
        )
        
        if status != noErr {
            Logger.shared.error("HALSystemVolumeController: Failed to add master volume listener (\(status))")
        }
    }
    
    private func removeMasterVolumeListener() {
        guard let block = deviceVolumeListener,
              let deviceID = defaultDeviceID else { return }
        
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        
        _ = AudioObjectRemovePropertyListenerBlock(deviceID, &address, callbackQueue, block)
        deviceVolumeListener = nil
    }
    
    private func readDeviceMasterVolume(_ deviceID: AudioDeviceID) -> Float? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<Float32>.size)
        var value: Float32 = 1.0
        
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        guard status == noErr else { return nil }
        return max(0.0, min(1.0, value))
    }
    
    private func translateDeviceUIDToDeviceID(_ uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        
        let cfUID = uid as CFString
        var qualifier = cfUID
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        
        let status = withUnsafePointer(to: &qualifier) { qualifierPointer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                UInt32(MemoryLayout<CFString>.size),
                qualifierPointer,
                &size,
                &deviceID
            )
        }
        
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }
    
    private func isOutputCapableDevice(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        
        var size: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size)
        guard status == noErr else { return false }
        return size >= UInt32(MemoryLayout<AudioStreamID>.size)
    }
}

// MARK: - HAL Process Catalog

final class HALProcessCatalog: ProcessCatalog {
    func processesByBundleID() -> [String: [AudioProcessDescriptor]] {
        var result: [String: [AudioProcessDescriptor]] = [:]
        let mainBundleIDs = Set(
            NSWorkspace.shared.runningApplications.compactMap { app -> String? in
                guard app.activationPolicy == .regular else { return nil }
                return app.bundleIdentifier
            }
        )
        
        for processObjectID in processObjectList() {
            guard let pid = readProcessPID(objectID: processObjectID) else { continue }
            guard let bundleID = canonicalBundleID(
                rawBundleID: readProcessBundleID(objectID: processObjectID),
                pid: pid,
                mainBundleIDs: mainBundleIDs
            ) else { continue }
            guard bundleID != Bundle.main.bundleIdentifier else { continue }
            
            let descriptor = AudioProcessDescriptor(
                pid: pid,
                bundleID: bundleID,
                objectID: processObjectID,
                isRunningOutput: readProcessIsRunningOutput(objectID: processObjectID)
            )
            result[bundleID, default: []].append(descriptor)
        }
        
        return result
    }
    
    func supportsCustomControl(bundleID: String, pid: pid_t) -> Bool {
        guard bundleID != Bundle.main.bundleIdentifier else { return false }
        return translatePIDToProcessObject(pid) != nil || (topLevelBundleID(for: pid) != nil)
    }
    
    private func processObjectList() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        
        var size: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size
        )
        guard sizeStatus == noErr, size > 0 else { return [] }
        
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var objectIDs = [AudioObjectID](repeating: AudioObjectID(kAudioObjectUnknown), count: count)
        let dataStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &objectIDs
        )
        guard dataStatus == noErr else { return [] }
        return objectIDs.filter { $0 != kAudioObjectUnknown }
    }
    
    private func canonicalBundleID(
        rawBundleID: String?,
        pid: pid_t,
        mainBundleIDs: Set<String>
    ) -> String? {
        if let rawBundleID, !rawBundleID.isEmpty {
            if mainBundleIDs.contains(rawBundleID) {
                return rawBundleID
            }
            
            if let helperRoot = helperRootBundleID(rawBundleID), mainBundleIDs.contains(helperRoot) {
                return helperRoot
            }
        }
        
        if let topLevelBundleID = topLevelBundleID(for: pid), mainBundleIDs.contains(topLevelBundleID) {
            return topLevelBundleID
        }
        
        if let rawBundleID, !rawBundleID.isEmpty {
            return rawBundleID
        }
        
        return nil
    }
    
    private func helperRootBundleID(_ bundleID: String) -> String? {
        let lower = bundleID.lowercased()
        guard let helperRange = lower.range(of: ".helper") else { return nil }
        return String(bundleID[..<helperRange.lowerBound])
    }
    
    private func topLevelBundleID(for pid: pid_t) -> String? {
        let pidPathBufferSize = 4096
        var pathBuffer = [CChar](repeating: 0, count: pidPathBufferSize)
        let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        guard pathLength > 0 else { return nil }
        
        let executablePath = String(cString: pathBuffer)
        let components = URL(fileURLWithPath: executablePath).pathComponents
        guard let topAppIndex = components.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        
        let topAppPath = NSString.path(withComponents: Array(components.prefix(topAppIndex + 1)))
        guard let bundle = Bundle(url: URL(fileURLWithPath: topAppPath)) else { return nil }
        return bundle.bundleIdentifier
    }
    
    private func readProcessPID(objectID: AudioObjectID) -> pid_t? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &pid)
        guard status == noErr else { return nil }
        return pid
    }
    
    private func readProcessBundleID(objectID: AudioObjectID) -> String? {
        readStringProperty(
            objectID: objectID,
            selector: kAudioProcessPropertyBundleID,
            scope: kAudioObjectPropertyScopeGlobal
        )
    }
    
    private func translatePIDToProcessObject(_ pid: pid_t) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        
        var mutablePID = pid
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var objectID = AudioObjectID(kAudioObjectUnknown)
        
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &mutablePID,
            &size,
            &objectID
        )
        
        guard status == noErr, objectID != kAudioObjectUnknown else { return nil }
        return objectID
    }
    
    private func readProcessIsRunningOutput(objectID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        
        var size = UInt32(MemoryLayout<UInt32>.size)
        var value: UInt32 = 0
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value)
        guard status == noErr else { return false }
        return value != 0
    }
}

// MARK: - CoreAudio Process Tap Engine

final class CoreAudioProcessTapEngine: ProcessTapEngine {
    private var sessions: [String: ProcessTapSession] = [:] // bundleID -> session
    private var unsupportedBundles = Set<String>()
    
    func applyCustomControl(
        bundleID: String,
        appName: String,
        processes: [AudioProcessDescriptor],
        targetGain: Float,
        muted: Bool,
        outputDeviceUID: String
    ) {
        unsupportedBundles.remove(bundleID)
        
        let processObjectIDs = Array(Set(processes.map(\.objectID))).sorted()
        guard !processObjectIDs.isEmpty else {
            removeCustomControl(bundleID: bundleID)
            return
        }
        
        let existingSession = sessions[bundleID]
        if let existing = existingSession,
           existing.matches(processObjectIDs: processObjectIDs, outputDeviceUID: outputDeviceUID) {
            existing.updateGain(gain: targetGain, muted: muted)
            unsupportedBundles.remove(bundleID)
            return
        }

        // Gapless replacement: build the new tap session first. This avoids
        // transient native-volume bursts when process objects churn briefly
        // (for example, timeline seeks in browsers/media apps).
        do {
            let newSession = try ProcessTapSession(
                bundleID: bundleID,
                appName: appName,
                processObjectIDs: processObjectIDs,
                outputDeviceUID: outputDeviceUID,
                initialGain: targetGain,
                muted: muted
            )
            sessions[bundleID] = newSession
            existingSession?.stop()
            unsupportedBundles.remove(bundleID)
        } catch {
            if existingSession != nil {
                Logger.shared.error("CoreAudioProcessTapEngine: Failed to replace process tap for \(bundleID); keeping existing session: \(error)")
            } else {
                unsupportedBundles.insert(bundleID)
                Logger.shared.error("CoreAudioProcessTapEngine: Failed to create process tap for \(bundleID): \(error)")
            }
        }
    }
    
    func removeCustomControl(bundleID: String) {
        sessions.removeValue(forKey: bundleID)?.stop()
    }
    
    func removeOrphanedControls(excluding requiredBundleIDs: Set<String>) {
        for bundleID in sessions.keys where !requiredBundleIDs.contains(bundleID) {
            removeCustomControl(bundleID: bundleID)
        }
    }
    
    func teardown() {
        for (_, session) in sessions {
            session.stop()
        }
        sessions.removeAll()
        unsupportedBundles.removeAll()
    }
    
    func isBundleControlAvailable(_ bundleID: String) -> Bool {
        !unsupportedBundles.contains(bundleID)
    }
}

private final class ProcessTapSession {
    private let bundleID: String
    private let appName: String
    private let processObjectIDs: [AudioObjectID]
    private let outputDeviceUID: String
    private static let maxSupportedGain: Float = 16.0
    private static let limiterCeiling: Float = 0.999
    private static let limiterRelease: Float = 0.25
    private static let limiterEpsilon: Float = 0.000001
    
    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var deviceProcID: AudioDeviceIOProcID?
    private var streamFormat: AudioStreamBasicDescription = AudioStreamBasicDescription()
    
    private let ioQueue: DispatchQueue
    private let gainLock = NSLock()
    private var gain: Float
    private var muted: Bool
    private var hasLoggedRenderSignature = false
    private var renderSampleCounter: Int = 0
    private var nonZeroInputObservations: Int = 0
    private var nonZeroOutputObservations: Int = 0
    private var nonZeroPostProcessOutputObservations: Int = 0
    private var limiterGain: Float = 1.0
    private var limiterLogCount: Int = 0
    
    init(
        bundleID: String,
        appName: String,
        processObjectIDs: [AudioObjectID],
        outputDeviceUID: String,
        initialGain: Float,
        muted: Bool
    ) throws {
        self.bundleID = bundleID
        self.appName = appName
        self.processObjectIDs = processObjectIDs.sorted()
        self.outputDeviceUID = outputDeviceUID
        self.gain = Self.sanitizeGain(initialGain)
        self.muted = muted
        self.ioQueue = DispatchQueue(label: "com.soundmaster.tap.\(bundleID)")
        
        try start()
    }
    
    deinit {
        stop()
    }
    
    func matches(processObjectIDs: [AudioObjectID], outputDeviceUID: String) -> Bool {
        self.outputDeviceUID == outputDeviceUID && self.processObjectIDs == processObjectIDs.sorted()
    }
    
    func updateGain(gain: Float, muted: Bool) {
        gainLock.lock()
        self.gain = Self.sanitizeGain(gain)
        self.muted = muted
        gainLock.unlock()
    }
    
    func stop() {
        if aggregateDeviceID != kAudioObjectUnknown {
            _ = AudioDeviceStop(aggregateDeviceID, deviceProcID)
            
            if let deviceProcID {
                _ = AudioDeviceDestroyIOProcID(aggregateDeviceID, deviceProcID)
                self.deviceProcID = nil
            }
            
            _ = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        }
        
        if tapID != kAudioObjectUnknown {
            _ = AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }
    
    private func start() throws {
        let tapDescription = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        tapDescription.uuid = UUID()
        tapDescription.name = "SoundMaster Tap - \(appName)"
        tapDescription.isPrivate = true
        tapDescription.muteBehavior = .mutedWhenTapped
        Logger.shared.info(
            "ProcessTapSession: Creating tap for \(bundleID) on device \(outputDeviceUID) with \(processObjectIDs.count) process objects"
        )
        
        var localTapID = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(tapDescription, &localTapID)
        guard status == noErr else {
            throw ProcessTapError.createTapFailed(status: status)
        }
        tapID = localTapID
        let tapUID = tapDescription.uuid.uuidString
        
        streamFormat = try readTapFormat(tapID: tapID)
        
        let isFloat = streamFormat.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let bitsPerChannel = Int(streamFormat.mBitsPerChannel)
        let isSupportedFormat = (isFloat && bitsPerChannel == 32) || (!isFloat && bitsPerChannel == 16)
        guard isSupportedFormat else {
            stop()
            throw ProcessTapError.unsupportedFormat(format: streamFormat)
        }
        
        let aggregateUID = UUID().uuidString
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "SoundMaster-\(bundleID)",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputDeviceUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapUID
                ]
            ]
        ]
        
        var localAggregateID = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &localAggregateID)
        guard status == noErr else {
            _ = AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
            throw ProcessTapError.createAggregateFailed(status: status)
        }
        aggregateDeviceID = localAggregateID
        
        let ioBlock: AudioDeviceIOBlock = { [weak self] _, inInputData, _, outOutputData, _ in
            guard let self else { return }
            self.render(inInputData: inInputData, outOutputData: outOutputData)
        }
        
        status = AudioDeviceCreateIOProcIDWithBlock(&deviceProcID, aggregateDeviceID, ioQueue, ioBlock)
        guard status == noErr else {
            stop()
            throw ProcessTapError.createIOProcFailed(status: status)
        }
        
        status = AudioDeviceStart(aggregateDeviceID, deviceProcID)
        guard status == noErr else {
            stop()
            throw ProcessTapError.startDeviceFailed(status: status)
        }
    }
    
    private func render(inInputData: UnsafePointer<AudioBufferList>, outOutputData: UnsafeMutablePointer<AudioBufferList>) {
        gainLock.lock()
        let currentGain = gain
        let currentMuted = muted
        gainLock.unlock()
        
        let activeGain: Float = currentMuted ? 0.0 : Self.sanitizeGain(currentGain)
        
        let inputList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
        let outputList = UnsafeMutableAudioBufferListPointer(outOutputData)
        
        if !hasLoggedRenderSignature {
            let firstInputBytes = inputList.first.map { Int($0.mDataByteSize) } ?? 0
            let firstOutputBytes = outputList.first.map { Int($0.mDataByteSize) } ?? 0
            let firstInputRMS = estimateRMS(for: inputList.first)
            let firstOutputRMS = estimateRMS(for: outputList.first)
            let formattedRMS = String(format: "%.6f", firstInputRMS)
            let formattedOutputRMS = String(format: "%.6f", firstOutputRMS)
            Logger.shared.info(
                "ProcessTapSession: Render signature for \(bundleID) inputBuffers=\(inputList.count) outputBuffers=\(outputList.count) firstInBytes=\(firstInputBytes) firstOutBytes=\(firstOutputBytes) formatID=\(streamFormat.mFormatID) bits=\(streamFormat.mBitsPerChannel) inputRMS=\(formattedRMS) outputRMS=\(formattedOutputRMS)"
            )
            hasLoggedRenderSignature = true
        }
        
        renderSampleCounter += 1
        let currentInputRMS = estimateRMS(for: inputList.first)
        let currentOutputRMS = estimateRMS(for: outputList.first)
        if currentInputRMS > 0.000001 {
            nonZeroInputObservations += 1
        }
        if currentOutputRMS > 0.000001 {
            nonZeroOutputObservations += 1
        }
        let isFloat = streamFormat.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let bitsPerChannel = Int(streamFormat.mBitsPerChannel)
        
        let bufferCount = outputList.count
        for index in 0..<bufferCount {
            let outputBuffer = outputList[index]
            let outputByteCount = Int(outputBuffer.mDataByteSize)
            guard outputByteCount > 0,
                  let outputData = outputBuffer.mData else {
                continue
            }
            
            let hasInputBuffer = index < inputList.count
            let inputBuffer = hasInputBuffer ? inputList[index] : nil
            let inputData = inputBuffer?.mData
            let inputByteCount = Int(inputBuffer?.mDataByteSize ?? 0)
            let hasReadableInput = inputData != nil && inputByteCount > 0
            let inputByteCountClamped = hasReadableInput ? min(inputByteCount, outputByteCount) : 0
            let inputAppearsSilent = hasReadableInput
                ? isBufferEffectivelySilent(
                    inputData,
                    byteCount: inputByteCountClamped,
                    isFloat: isFloat,
                    bitsPerChannel: bitsPerChannel
                )
                : true
            let useInputAsSource = hasReadableInput && !inputAppearsSilent && inputData != outputData
            let byteCount = useInputAsSource ? inputByteCountClamped : outputByteCount
            
            outputList[index].mDataByteSize = UInt32(outputByteCount)
            
            var effectiveGainForBuffer = activeGain
            if effectiveGainForBuffer > 1.0 {
                let sourceData = useInputAsSource ? inputData : outputData
                let sourcePeak = peakAmplitude(
                    for: sourceData,
                    byteCount: byteCount,
                    isFloat: isFloat,
                    bitsPerChannel: bitsPerChannel
                )
                
                let predictedPeak = sourcePeak * effectiveGainForBuffer
                let desiredLimiterGain: Float
                if predictedPeak > Self.limiterCeiling + Self.limiterEpsilon {
                    desiredLimiterGain = Self.limiterCeiling / predictedPeak
                } else {
                    desiredLimiterGain = 1.0
                }
                
                if desiredLimiterGain < limiterGain {
                    // Brickwall behavior: clamp down immediately on overs.
                    limiterGain = desiredLimiterGain
                } else {
                    // Recover quickly so boost remains audible without sustained dullness.
                    limiterGain += (desiredLimiterGain - limiterGain) * Self.limiterRelease
                }
                limiterGain = max(0.05, min(1.0, limiterGain))
                effectiveGainForBuffer *= limiterGain
                
                if limiterLogCount < 20, limiterGain < 0.999 {
                    Logger.shared.info(
                        "ProcessTapSession: Limiting gain for \(bundleID) requested=\(String(format: "%.4f", activeGain)) effective=\(String(format: "%.4f", effectiveGainForBuffer)) limiter=\(String(format: "%.4f", limiterGain)) sourcePeak=\(String(format: "%.4f", sourcePeak))"
                    )
                    limiterLogCount += 1
                }
            } else {
                limiterGain += (1.0 - limiterGain) * Self.limiterRelease
                limiterGain = min(1.0, max(0.05, limiterGain))
            }
            
            if effectiveGainForBuffer == 0 {
                memset(outputData, 0, outputByteCount)
                continue
            }
            
            if effectiveGainForBuffer == 1 {
                if let inputData, useInputAsSource, byteCount > 0 {
                    memcpy(outputData, inputData, byteCount)
                    if outputByteCount > byteCount {
                        memset(outputData.advanced(by: byteCount), 0, outputByteCount - byteCount)
                    }
                }
                continue
            }
            
            if isFloat, bitsPerChannel == 32 {
                let sampleCount = byteCount / MemoryLayout<Float>.size
                guard sampleCount > 0 else { continue }
                
                if let inputData, useInputAsSource {
                    let inSamples = inputData.bindMemory(to: Float.self, capacity: sampleCount)
                    let outSamples = outputData.bindMemory(to: Float.self, capacity: sampleCount)
                    for sampleIndex in 0..<sampleCount {
                        outSamples[sampleIndex] = inSamples[sampleIndex] * effectiveGainForBuffer
                    }
                    if outputByteCount > byteCount {
                        memset(outputData.advanced(by: byteCount), 0, outputByteCount - byteCount)
                    }
                } else {
                    let samples = outputData.bindMemory(to: Float.self, capacity: sampleCount)
                    for sampleIndex in 0..<sampleCount {
                        samples[sampleIndex] *= effectiveGainForBuffer
                    }
                }
            } else if !isFloat, bitsPerChannel == 16 {
                let sampleCount = byteCount / MemoryLayout<Int16>.size
                guard sampleCount > 0 else { continue }
                
                if let inputData, useInputAsSource {
                    let inSamples = inputData.bindMemory(to: Int16.self, capacity: sampleCount)
                    let outSamples = outputData.bindMemory(to: Int16.self, capacity: sampleCount)
                    for sampleIndex in 0..<sampleCount {
                        let normalized = Float(inSamples[sampleIndex]) / Float(Int16.max)
                        let scaled = normalized * effectiveGainForBuffer
                        let clamped = max(-1.0, min(1.0, scaled))
                        let intValue = clamped * Float(Int16.max)
                        outSamples[sampleIndex] = Int16(max(Float(Int16.min), min(Float(Int16.max), intValue)))
                    }
                    if outputByteCount > byteCount {
                        memset(outputData.advanced(by: byteCount), 0, outputByteCount - byteCount)
                    }
                } else {
                    let samples = outputData.bindMemory(to: Int16.self, capacity: sampleCount)
                    for sampleIndex in 0..<sampleCount {
                        let normalized = Float(samples[sampleIndex]) / Float(Int16.max)
                        let scaled = normalized * effectiveGainForBuffer
                        let clamped = max(-1.0, min(1.0, scaled))
                        let intValue = clamped * Float(Int16.max)
                        samples[sampleIndex] = Int16(max(Float(Int16.min), min(Float(Int16.max), intValue)))
                    }
                }
            } else {
                // Unsupported sample format for gain scaling: passthrough is safer than dropping audio.
                if let inputData, useInputAsSource, byteCount > 0 {
                    memcpy(outputData, inputData, byteCount)
                    if outputByteCount > byteCount {
                        memset(outputData.advanced(by: byteCount), 0, outputByteCount - byteCount)
                    }
                }
            }
        }
        
        let postProcessOutputRMS = estimateRMS(for: outputList.first)
        if postProcessOutputRMS > 0.000001 {
            nonZeroPostProcessOutputObservations += 1
        }
        
        if renderSampleCounter <= 200, renderSampleCounter % 25 == 0 {
            let formattedInput = String(format: "%.6f", currentInputRMS)
            let formattedOutput = String(format: "%.6f", currentOutputRMS)
            let formattedPostOutput = String(format: "%.6f", postProcessOutputRMS)
            Logger.shared.info(
                "ProcessTapSession: RMS monitor for \(bundleID) callbacks=\(renderSampleCounter) nonZeroInput=\(nonZeroInputObservations) nonZeroOutputPre=\(nonZeroOutputObservations) nonZeroOutputPost=\(nonZeroPostProcessOutputObservations) latestInputRMS=\(formattedInput) latestOutputPreRMS=\(formattedOutput) latestOutputPostRMS=\(formattedPostOutput)"
            )
        }
    }
    
    private static func sanitizeGain(_ value: Float) -> Float {
        max(0.0, min(maxSupportedGain, value))
    }
    
    private func peakAmplitude(
        for data: UnsafeMutableRawPointer?,
        byteCount: Int,
        isFloat: Bool,
        bitsPerChannel: Int
    ) -> Float {
        guard let data, byteCount > 0 else { return 0.0 }
        
        if isFloat, bitsPerChannel == 32 {
            let sampleCount = byteCount / MemoryLayout<Float>.size
            guard sampleCount > 0 else { return 0.0 }
            let samples = data.bindMemory(to: Float.self, capacity: sampleCount)
            var maxPeak: Float = 0.0
            for index in 0..<sampleCount {
                maxPeak = max(maxPeak, abs(samples[index]))
            }
            return maxPeak
        }
        
        if !isFloat, bitsPerChannel == 16 {
            let sampleCount = byteCount / MemoryLayout<Int16>.size
            guard sampleCount > 0 else { return 0.0 }
            let samples = data.bindMemory(to: Int16.self, capacity: sampleCount)
            var maxPeak: Float = 0.0
            for index in 0..<sampleCount {
                let normalized = abs(Float(samples[index]) / Float(Int16.max))
                maxPeak = max(maxPeak, normalized)
            }
            return maxPeak
        }
        
        return 0.0
    }
    
    private func readTapFormat(tapID: AudioObjectID) throws -> AudioStreamBasicDescription {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var format = AudioStreamBasicDescription()
        
        let status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format)
        guard status == noErr else {
            throw ProcessTapError.readTapFormatFailed(status: status)
        }
        return format
    }
    
    private func estimateRMS(for buffer: AudioBuffer?) -> Float {
        guard let buffer, let data = buffer.mData else { return 0.0 }
        let isFloat = streamFormat.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let bitsPerChannel = Int(streamFormat.mBitsPerChannel)
        
        if isFloat, bitsPerChannel == 32 {
            let sampleCount = min(Int(buffer.mDataByteSize) / MemoryLayout<Float>.size, 512)
            guard sampleCount > 0 else { return 0.0 }
            let samples = data.bindMemory(to: Float.self, capacity: sampleCount)
            var squareSum: Float = 0.0
            for index in 0..<sampleCount {
                let value = samples[index]
                squareSum += value * value
            }
            return sqrt(squareSum / Float(sampleCount))
        }
        
        if !isFloat, bitsPerChannel == 16 {
            let sampleCount = min(Int(buffer.mDataByteSize) / MemoryLayout<Int16>.size, 512)
            guard sampleCount > 0 else { return 0.0 }
            let samples = data.bindMemory(to: Int16.self, capacity: sampleCount)
            var squareSum: Float = 0.0
            for index in 0..<sampleCount {
                let value = Float(samples[index]) / Float(Int16.max)
                squareSum += value * value
            }
            return sqrt(squareSum / Float(sampleCount))
        }
        
        return 0.0
    }
    
    private func isBufferEffectivelySilent(
        _ data: UnsafeMutableRawPointer?,
        byteCount: Int,
        isFloat: Bool,
        bitsPerChannel: Int
    ) -> Bool {
        guard let data, byteCount > 0 else { return true }
        
        if isFloat, bitsPerChannel == 32 {
            let sampleCount = min(byteCount / MemoryLayout<Float>.size, 256)
            guard sampleCount > 0 else { return true }
            let samples = data.bindMemory(to: Float.self, capacity: sampleCount)
            let threshold: Float = 1e-7
            for index in 0..<sampleCount where abs(samples[index]) > threshold {
                return false
            }
            return true
        }
        
        if !isFloat, bitsPerChannel == 16 {
            let sampleCount = min(byteCount / MemoryLayout<Int16>.size, 256)
            guard sampleCount > 0 else { return true }
            let samples = data.bindMemory(to: Int16.self, capacity: sampleCount)
            for index in 0..<sampleCount where samples[index] != 0 {
                return false
            }
            return true
        }
        
        return false
    }
}

private enum ProcessTapError: LocalizedError {
    case createTapFailed(status: OSStatus)
    case readTapFormatFailed(status: OSStatus)
    case createAggregateFailed(status: OSStatus)
    case createIOProcFailed(status: OSStatus)
    case startDeviceFailed(status: OSStatus)
    case unsupportedFormat(format: AudioStreamBasicDescription)
    
    var errorDescription: String? {
        switch self {
        case .createTapFailed(let status):
            return "Failed to create process tap (\(status))"
        case .readTapFormatFailed(let status):
            return "Failed to read process tap format (\(status))"
        case .createAggregateFailed(let status):
            return "Failed to create aggregate device (\(status))"
        case .createIOProcFailed(let status):
            return "Failed to create IOProc (\(status))"
        case .startDeviceFailed(let status):
            return "Failed to start aggregate device (\(status))"
        case .unsupportedFormat(let format):
            return "Unsupported tap format (id=\(format.mFormatID), bits=\(format.mBitsPerChannel), flags=\(format.mFormatFlags))"
        }
    }
}

// MARK: - Audio Manager

final class AudioManager: ObservableObject {
    static let shared = AudioManager()
    private static let customTapActivationEpsilon: Float = 0.002
    
    @Published private(set) var masterVolume: Float = 1.0
    @Published private(set) var currentOutputDeviceUID: String = "unknown-device"
    @Published private(set) var outputDevices: [OutputAudioDevice] = []
    @Published private(set) var stateVersion: Int = 0
    
    private let systemVolumeController: SystemVolumeController
    private let processCatalog: ProcessCatalog
    private let processTapEngine: ProcessTapEngine
    private let policyStore: VolumePolicyStore
    
    private var currentRules: [String: AppVolumeRule] = [:]
    
    private init(
        systemVolumeController: SystemVolumeController = HALSystemVolumeController(),
        processCatalog: ProcessCatalog = HALProcessCatalog(),
        processTapEngine: ProcessTapEngine = CoreAudioProcessTapEngine(),
        policyStore: VolumePolicyStore = PersistentVolumePolicyStore()
    ) {
        self.systemVolumeController = systemVolumeController
        self.processCatalog = processCatalog
        self.processTapEngine = processTapEngine
        self.policyStore = policyStore
        
        bootstrap()
    }
    
    deinit {
        processTapEngine.teardown()
    }
    
    // MARK: - Bootstrap
    
    private func bootstrap() {
        if let outputUID = systemVolumeController.currentOutputDeviceUID() {
            currentOutputDeviceUID = outputUID
        } else {
            currentOutputDeviceUID = "unknown-device"
        }
        refreshOutputDeviceList()
        
        policyStore.completeMigrationIfNeeded(deviceUID: currentOutputDeviceUID)
        currentRules = policyStore.rules(for: currentOutputDeviceUID)
        
        if let savedMaster = policyStore.masterVolume(for: currentOutputDeviceUID) {
            systemVolumeController.setMasterVolume(savedMaster)
            masterVolume = savedMaster
        } else {
            masterVolume = systemVolumeController.currentMasterVolume()
            policyStore.setMasterVolume(masterVolume, for: currentOutputDeviceUID)
        }
        
        StatusItemController.shared.updateIcon(volume: masterVolume)
        rebuildTapSessions()
        
        systemVolumeController.onVolumeChanged = { [weak self] newVolume in
            DispatchQueue.main.async {
                guard let self else { return }
                self.masterVolume = max(0.0, min(1.0, newVolume))
                self.policyStore.setMasterVolume(self.masterVolume, for: self.currentOutputDeviceUID)
                StatusItemController.shared.updateIcon(volume: self.masterVolume)
                self.rebuildTapSessions()
                self.bumpStateVersion()
            }
        }
        
        systemVolumeController.onDefaultOutputDeviceChanged = { [weak self] _ in
            DispatchQueue.main.async {
                self?.handleDefaultOutputDeviceChanged()
            }
        }
    }
    
    private func handleDefaultOutputDeviceChanged() {
        let previousUID = currentOutputDeviceUID
        currentOutputDeviceUID = systemVolumeController.currentOutputDeviceUID() ?? "unknown-device"
        refreshOutputDeviceList()
        
        if previousUID != currentOutputDeviceUID {
            policyStore.completeMigrationIfNeeded(deviceUID: currentOutputDeviceUID)
            currentRules = policyStore.rules(for: currentOutputDeviceUID)
        }
        
        if let savedMaster = policyStore.masterVolume(for: currentOutputDeviceUID) {
            systemVolumeController.setMasterVolume(savedMaster)
            masterVolume = savedMaster
        } else {
            masterVolume = systemVolumeController.currentMasterVolume()
            policyStore.setMasterVolume(masterVolume, for: currentOutputDeviceUID)
        }
        
        StatusItemController.shared.updateIcon(volume: masterVolume)
        rebuildTapSessions()
        bumpStateVersion()
    }
    
    private func bumpStateVersion() {
        stateVersion += 1
    }
    
    private func refreshOutputDeviceList() {
        outputDevices = systemVolumeController.listOutputDevices()
    }
    
    // MARK: - Public State Access
    
    func launchAtLoginEnabled() -> Bool {
        policyStore.launchAtLoginEnabled()
    }
    
    func setLaunchAtLoginEnabled(_ enabled: Bool) {
        policyStore.setLaunchAtLogin(enabled)
    }
    
    func setMasterVolume(_ volume: Float) {
        let normalized = max(0.0, min(1.0, volume))
        systemVolumeController.setMasterVolume(normalized)
        masterVolume = normalized
        policyStore.setMasterVolume(normalized, for: currentOutputDeviceUID)
        StatusItemController.shared.updateIcon(volume: masterVolume)
        rebuildTapSessions()
        bumpStateVersion()
    }
    
    func selectOutputDevice(uid: String) {
        guard !uid.isEmpty, uid != currentOutputDeviceUID else { return }
        guard systemVolumeController.setCurrentOutputDevice(uid: uid) else { return }
        
        // The HAL listener should fire shortly, but this makes UI feedback immediate.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.handleDefaultOutputDeviceChanged()
        }
    }
    
    func setFollowMaster(_ followMaster: Bool, for bundleID: String, appName: String) {
        if followMaster {
            var rule = resolveRule(bundleID: bundleID, appName: appName)
            rule.setFollowMaster()
            persist(rule: rule)
            applyTapIfNeeded(for: rule)
        } else {
            var rule = resolveRule(bundleID: bundleID, appName: appName)
            let seedLevel = rule.mode == .custom ? (rule.customLevel ?? masterVolume) : masterVolume
            rule.setCustomLevel(seedLevel)
            persist(rule: rule)
            applyTapIfNeeded(for: rule)
        }
        
        bumpStateVersion()
    }
    
    func setCustomVolume(_ volume: Float, for bundleID: String, appName: String) {
        var rule = resolveRule(bundleID: bundleID, appName: appName)
        rule.setCustomLevel(volume)
        persist(rule: rule)
        applyTapIfNeeded(for: rule)
        bumpStateVersion()
    }
    
    func setMuted(_ muted: Bool, for bundleID: String, appName: String) {
        var rule = resolveRule(bundleID: bundleID, appName: appName)
        rule.setMuted(muted)
        persist(rule: rule)
        applyTapIfNeeded(for: rule)
        
        bumpStateVersion()
    }
    
    func resolveRunningApps(from runningApplications: [NSRunningApplication]) -> [RunningApp] {
        let processSnapshot = processCatalog.processesByBundleID()
        var apps: [RunningApp] = []
        
        for app in runningApplications {
            guard app.activationPolicy == .regular else { continue }
            guard app.bundleIdentifier != Bundle.main.bundleIdentifier else { continue }
            guard let bundleID = app.bundleIdentifier,
                  let appName = app.localizedName else { continue }
            
            let icon = app.icon
                ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)
                ?? NSImage()
            
            let rule = resolveRule(bundleID: bundleID, appName: appName)
            let displayLevel = rule.resolvedLevel(masterLevel: masterVolume)
            let catalogSupportsControl =
                processCatalog.supportsCustomControl(bundleID: bundleID, pid: app.processIdentifier)
                || !(processSnapshot[bundleID] ?? []).isEmpty
            let supportsControl = catalogSupportsControl && processTapEngine.isBundleControlAvailable(bundleID)
            
            let model = RunningApp(
                id: bundleID,
                name: appName,
                icon: icon,
                pid: app.processIdentifier,
                mode: rule.mode,
                displayedLevel: displayLevel,
                customLevel: rule.customLevel,
                isMuted: rule.isMuted,
                supportsCustomControl: supportsControl
            )
            apps.append(model)
        }
        
        apps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        rebuildTapSessions(using: processSnapshot)
        return apps
    }
    
    func handleAppLaunched(bundleID: String) {
        if currentRules[bundleID] != nil {
            rebuildTapSessions()
        }
        bumpStateVersion()
    }
    
    func handleAppQuit(bundleID: String) {
        // Keep persisted policy. Runtime taps are rebuilt against active processes.
        rebuildTapSessions()
        bumpStateVersion()
    }
    
    func restoreAllVolumes() {
        // Runtime only: keep persisted policies for next launch.
        processTapEngine.teardown()
        bumpStateVersion()
    }
    
    // MARK: - Internal Rule Handling
    
    private func resolveRule(bundleID: String, appName: String) -> AppVolumeRule {
        if var existing = currentRules[bundleID] {
            if existing.appName != appName {
                existing.appName = appName
                persist(rule: existing)
            }
            return existing
        }
        
        let newRule = AppVolumeRule(bundleId: bundleID, appName: appName, mode: .followMaster)
        persist(rule: newRule)
        return newRule
    }
    
    private func persist(rule: AppVolumeRule) {
        currentRules[rule.id] = rule
        policyStore.save(rule: rule, on: currentOutputDeviceUID)
    }
    
    private func effectiveTapGain(for rule: AppVolumeRule) -> Float {
        let targetAbsoluteLevel = rule.mode == .custom
            ? AppVolumeRule.clampLevel(rule.customLevel ?? masterVolume)
            : AppVolumeRule.clampLevel(masterVolume)
        
        // Custom sliders represent absolute output level (0...1 of device max).
        // Taps receive signal on the same path as current system master, so we
        // scale by target/master to keep custom level stable when master changes.
        let safeMaster = max(0.0001, AppVolumeRule.clampLevel(masterVolume))
        return max(0.0, targetAbsoluteLevel / safeMaster)
    }
    
    private func requiresTap(for rule: AppVolumeRule) -> Bool {
        if rule.isMuted {
            return true
        }
        
        guard rule.mode == .custom else {
            return false
        }
        
        let customLevel = AppVolumeRule.clampLevel(rule.customLevel ?? masterVolume)
        let currentMaster = AppVolumeRule.clampLevel(masterVolume)
        return abs(customLevel - currentMaster) > Self.customTapActivationEpsilon
    }
    
    private func applyTapIfNeeded(for rule: AppVolumeRule) {
        let needsTap = requiresTap(for: rule)
        guard needsTap else {
            processTapEngine.removeCustomControl(bundleID: rule.id)
            return
        }
        
        let snapshot = processCatalog.processesByBundleID()
        guard let processes = snapshot[rule.id], !processes.isEmpty else {
            processTapEngine.removeCustomControl(bundleID: rule.id)
            return
        }
        // Use output processes when available, but keep the session alive
        // during short "not-running-output" transitions to avoid loud bursts.
        let outputProcesses = processes.filter(\.isRunningOutput)
        let targetProcesses = outputProcesses.isEmpty ? processes : outputProcesses
        
        let targetGain = effectiveTapGain(for: rule)
        
        processTapEngine.applyCustomControl(
            bundleID: rule.id,
            appName: rule.appName,
            processes: targetProcesses,
            targetGain: targetGain,
            muted: rule.isMuted,
            outputDeviceUID: currentOutputDeviceUID
        )
    }
    
    private func rebuildTapSessions() {
        rebuildTapSessions(using: processCatalog.processesByBundleID())
    }
    
    private func rebuildTapSessions(using snapshot: [String: [AudioProcessDescriptor]]) {
        var requiredBundleIDs = Set<String>()
        
        for (_, rule) in currentRules {
            let needsTap = requiresTap(for: rule)
            guard needsTap else { continue }
            
            guard let processes = snapshot[rule.id], !processes.isEmpty else { continue }
            let outputProcesses = processes.filter(\.isRunningOutput)
            let targetProcesses = outputProcesses.isEmpty ? processes : outputProcesses
            
            requiredBundleIDs.insert(rule.id)
            
            let targetGain = effectiveTapGain(for: rule)
            
            processTapEngine.applyCustomControl(
                bundleID: rule.id,
                appName: rule.appName,
                processes: targetProcesses,
                targetGain: targetGain,
                muted: rule.isMuted,
                outputDeviceUID: currentOutputDeviceUID
            )
        }
        
        processTapEngine.removeOrphanedControls(excluding: requiredBundleIDs)
    }
}

// MARK: - Utilities

private func readStringProperty(
    objectID: AudioObjectID,
    selector: AudioObjectPropertySelector,
    scope: AudioObjectPropertyScope
) -> String? {
    var address = AudioObjectPropertyAddress(
        mSelector: selector,
        mScope: scope,
        mElement: kAudioObjectPropertyElementMain
    )
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value)
    guard status == noErr, let value else { return nil }
    let swiftValue = value.takeRetainedValue() as String
    return swiftValue.isEmpty ? nil : swiftValue
}
