//
//  SoundMasterApp.swift
//  SoundMaster
//
//  Main SwiftUI App Entry Point
//

import SwiftUI

@main
struct SoundMasterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    
    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}
