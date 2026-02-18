//
//  AppVolumeRow.swift
//  SoundMaster
//
//  Individual app volume control row
//

import SwiftUI

struct AppVolumeRow: View {
    
    // MARK: - Properties
    
    @Binding var app: RunningApp
    @ObservedObject var viewModel: ContentViewModel
    
    // MARK: - State
    
    @State private var isHovering = false
    @State private var isHoveringMuteButton = false
    
    private var effectiveDisplayedLevel: Float {
        if app.isMuted {
            return 0.0
        }
        return app.mode == .followMaster ? viewModel.masterVolume : app.displayedLevel
    }
    
    // MARK: - Body
    
    var body: some View {
        HStack(spacing: 12) {
            // App Icon
            Image(nsImage: app.icon)
                .resizable()
                .frame(width: 32, height: 32)
            
            // App Name and Volume Control
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(app.name)
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    
                    if app.mode == .custom {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 6))
                            .foregroundColor(.accentColor)
                            .help("Custom level active")
                    }
                    
                    if !app.supportsCustomControl {
                        Text("Unsupported")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.12))
                            .clipShape(Capsule())
                            .help("Per-app control is unavailable for this process right now.")
                    }
                    
                    Spacer()
                }
                
                Toggle(
                    "Follow Master",
                    isOn: Binding(
                        get: { !app.isMuted && app.mode == .followMaster },
                        set: { newValue in
                            if newValue {
                                app.mode = .followMaster
                                app.customLevel = nil
                                app.displayedLevel = viewModel.masterVolume
                            } else {
                                let seedLevel = app.mode == .custom
                                    ? (app.customLevel ?? app.displayedLevel)
                                    : viewModel.masterVolume
                                let clamped = max(0.0, min(1.0, seedLevel))
                                app.mode = .custom
                                app.customLevel = clamped
                                app.displayedLevel = clamped
                            }
                            viewModel.setFollowMaster(newValue, for: app.id, appName: app.name)
                        }
                    )
                )
                .toggleStyle(.checkbox)
                .font(.caption)
                .disabled(app.isMuted)
                
                // Volume Slider
                HStack(spacing: 8) {
                    Slider(
                        value: Binding(
                            get: { effectiveDisplayedLevel },
                            set: { newValue in
                                let clamped = max(0.0, min(1.0, newValue))
                                app.mode = .custom
                                app.customLevel = clamped
                                app.displayedLevel = clamped
                                viewModel.setCustomVolume(clamped, for: app.id, appName: app.name)
                            }
                        ),
                        in: 0...1
                    )
                    .disabled(app.isMuted || app.mode == .followMaster)
                    
                    // Volume Percentage
                    Text("\(Int(effectiveDisplayedLevel * 100))%")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .frame(width: 35, alignment: .trailing)
                    
                    // Mute Button
                    Button(action: {
                        let newMuted = !app.isMuted
                        app.isMuted = newMuted
                        viewModel.setMuted(newMuted, for: app.id, appName: app.name)
                    }) {
                        Image(systemName: app.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(app.isMuted ? .white : .accentColor)
                            .frame(width: 28, height: 28)
                            .background(
                                Circle()
                                    .fill(app.isMuted ? Color.red : Color.accentColor.opacity(isHoveringMuteButton ? 0.24 : 0.14))
                            )
                            .overlay(
                                Circle()
                                    .stroke(app.isMuted ? Color.red.opacity(0.9) : Color.accentColor.opacity(0.5), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        isHoveringMuteButton = hovering
                    }
                    .help(app.isMuted ? "Unmute app" : "Mute app")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isHovering ? Color.gray.opacity(0.1) : Color.clear)
        )
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

// MARK: - Preview

#Preview {
    @Previewable @State var safari = RunningApp(
        id: "com.apple.Safari",
        name: "Safari",
        icon: NSImage(systemSymbolName: "safari", accessibilityDescription: nil)!,
        pid: 1234,
        mode: .custom,
        displayedLevel: 0.8,
        customLevel: 0.8,
        isMuted: false,
        supportsCustomControl: true
    )
    
    @Previewable @State var spotify = RunningApp(
        id: "com.spotify.client",
        name: "Spotify",
        icon: NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)!,
        pid: 5678,
        mode: .followMaster,
        displayedLevel: 0.5,
        customLevel: nil,
        isMuted: true,
        supportsCustomControl: true
    )
    
    VStack {
        AppVolumeRow(
            app: $safari,
            viewModel: ContentViewModel()
        )
        
        AppVolumeRow(
            app: $spotify,
            viewModel: ContentViewModel()
        )
    }
    .padding()
    .frame(width: 400)
}
