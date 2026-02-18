//
//  Logger.swift
//  SoundMaster
//
//  Simple logging utility for debugging
//

import Foundation
import os.log

class Logger {
    
    static let shared = Logger()
    static let diagnosticsLogPath = "~/Library/Application Support/SoundMaster/diagnostics.log"
    
    private let subsystem = "com.soundmaster.app"
    private let log: OSLog
    private let fileQueue = DispatchQueue(label: "com.soundmaster.log-file")
    private let diagnosticsURL: URL?
    private static let timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    
    private init() {
        log = OSLog(subsystem: subsystem, category: "SoundMaster")
        diagnosticsURL = Self.prepareDiagnosticsURL()
    }
    
    func debug(_ message: String, function: String = #function, line: Int = #line) {
        #if DEBUG
        os_log("%{public}@:%d %{public}@", log: log, type: .debug, function, line, message)
        appendToDiagnostics(level: "DEBUG", message: message, function: function, line: line)
        #endif
    }
    
    func info(_ message: String, function: String = #function, line: Int = #line) {
        os_log("%{public}@:%d %{public}@", log: log, type: .info, function, line, message)
        appendToDiagnostics(level: "INFO", message: message, function: function, line: line)
    }
    
    func error(_ message: String, function: String = #function, line: Int = #line) {
        os_log("%{public}@:%d %{public}@", log: log, type: .error, function, line, message)
        appendToDiagnostics(level: "ERROR", message: message, function: function, line: line)
    }
    
    func fault(_ message: String, function: String = #function, line: Int = #line) {
        os_log("%{public}@:%d %{public}@", log: log, type: .fault, function, line, message)
        appendToDiagnostics(level: "FAULT", message: message, function: function, line: line)
    }
    
    private static func prepareDiagnosticsURL() -> URL? {
        let fileManager = FileManager.default
        guard let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        
        let directoryURL = appSupport.appendingPathComponent("SoundMaster", isDirectory: true)
        let fileURL = directoryURL.appendingPathComponent("diagnostics.log")
        
        do {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            if !fileManager.fileExists(atPath: fileURL.path) {
                fileManager.createFile(atPath: fileURL.path, contents: nil)
            }
            return fileURL
        } catch {
            os_log("Logger: Failed to prepare diagnostics log file: %{public}@", log: OSLog.default, type: .error, String(describing: error))
            return nil
        }
    }
    
    private func appendToDiagnostics(level: String, message: String, function: String, line: Int) {
        guard let diagnosticsURL else { return }
        
        let timestamp = Self.timestampFormatter.string(from: Date())
        let sanitizedMessage = message.replacingOccurrences(of: "\n", with: "\\n")
        let entry = "\(timestamp) [\(level)] \(function):\(line) \(sanitizedMessage)\n"
        
        fileQueue.async {
            guard let data = entry.data(using: .utf8) else { return }
            do {
                let handle = try FileHandle(forWritingTo: diagnosticsURL)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } catch {
                os_log("Logger: Failed to write diagnostics log: %{public}@", log: OSLog.default, type: .error, String(describing: error))
            }
        }
    }
}
