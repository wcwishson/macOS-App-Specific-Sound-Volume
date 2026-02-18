//
//  ContentView.swift
//  SoundMaster
//
//  Main UI view for the application
//

import SwiftUI

struct ContentView: View {
    
    // MARK: - State Objects
    
    @StateObject private var viewModel = ContentViewModel()
    @State private var isHoveringMasterMuteButton = false
    
    // MARK: - Body
    
    var body: some View {
        VStack(spacing: 0) {
            // Header
            headerView
            
            Divider()
            
            // Master Volume Section
            masterVolumeSection
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            
            Divider()
            
            // Running Apps List
            if viewModel.runningApps.isEmpty {
                emptyStateView
            } else {
                appsListView
            }
            
            Divider()
            
            // Footer
            footerView
        }
        .frame(minWidth: 350, minHeight: 400)
        .onAppear {
            viewModel.startMonitoring()
        }
    }
    
    // MARK: - Header
    
    private var headerView: some View {
        HStack {
            Image(systemName: "speaker.wave.2.fill")
                .font(.title2)
                .foregroundColor(.accentColor)
            
            Text("Sound Master")
                .font(.title2)
                .fontWeight(.semibold)
            
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
    
    // MARK: - Master Volume Section
    
    private var masterVolumeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Output")
                    .font(.headline)
                
                Picker(
                    "Output Device",
                    selection: Binding(
                        get: { viewModel.selectedOutputDeviceUID },
                        set: { newUID in
                            viewModel.selectOutputDevice(newUID)
                        }
                    )
                ) {
                    if viewModel.outputDevices.isEmpty {
                        Text("No Output Device").tag("")
                    } else {
                        ForEach(viewModel.outputDevices) { device in
                            Text(device.name).tag(device.uid)
                        }
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(viewModel.outputDevices.isEmpty)
            }
            
            HStack {
                Text("Master Volume")
                    .font(.headline)
                
                Spacer()
                
                Text("\(Int(viewModel.masterVolume * 100))%")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .frame(width: 40, alignment: .trailing)
                
                Button(action: {
                    viewModel.toggleMasterMute()
                }) {
                    Image(systemName: viewModel.isMasterMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(viewModel.isMasterMuted ? .white : .accentColor)
                        .frame(width: 28, height: 28)
                        .background(
                            Circle()
                                .fill(
                                    viewModel.isMasterMuted
                                        ? Color.red
                                        : Color.accentColor.opacity(isHoveringMasterMuteButton ? 0.24 : 0.14)
                                )
                        )
                        .overlay(
                            Circle()
                                .stroke(
                                    viewModel.isMasterMuted
                                        ? Color.red.opacity(0.9)
                                        : Color.accentColor.opacity(0.5),
                                    lineWidth: 1
                                )
                        )
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    isHoveringMasterMuteButton = hovering
                }
                .help(viewModel.isMasterMuted ? "Unmute system output" : "Mute system output")
            }
            
            Slider(
                value: Binding(
                    get: { viewModel.masterVolume },
                    set: { newValue in
                        viewModel.masterVolume = newValue
                        viewModel.onMasterVolumeChanged()
                    }
                ),
                in: 0...1
            )
        }
    }
    
    // MARK: - Apps List
    
    private var appsListView: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(viewModel.runningApps.enumerated()), id: \.element.id) { index, app in
                    AppVolumeRow(app: $viewModel.runningApps[index], viewModel: viewModel)
                    
                    if index < viewModel.runningApps.count - 1 {
                        Divider()
                            .padding(.leading, 60)
                    }
                }
            }
        }
    }
    
    // MARK: - Empty State
    
    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Image(systemName: "app.dashed")
                .font(.system(size: 48))
                .foregroundColor(.secondary)
            
            Text("No Running Applications")
                .font(.headline)
                .foregroundColor(.secondary)
            
            Text("Applications will appear here when they're running")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
    
    // MARK: - Footer
    
    private var footerView: some View {
        HStack {
            Toggle("Launch at Login", isOn: $viewModel.launchAtLogin)
                .toggleStyle(.checkbox)
                .font(.subheadline)
                .onChange(of: viewModel.launchAtLogin) { _, _ in
                    viewModel.onLaunchAtLoginChanged()
                }
            
            Spacer()
            
            Text("\(viewModel.runningApps.count) apps")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
    
}

// MARK: - Preview

#Preview {
    ContentView()
}
