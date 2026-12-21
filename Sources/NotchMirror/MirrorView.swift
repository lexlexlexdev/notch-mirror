import AppKit
import AVFoundation
import SwiftUI

struct MirrorView: View {
    static let menuBarVisibilityKey = "showsMenuBarIcon"
    static let chromeColor = NSColor(srgbRed: 0.09, green: 0.10, blue: 0.12, alpha: 1)

    @ObservedObject var capture: CaptureModel
    @AppStorage(Self.menuBarVisibilityKey) private var showsMenuBarIcon = true
    let onMenuBarVisibilityChange: (Bool) -> Void
    let onFooterHeightChange: (CGFloat) -> Void
    let onAspectRatioChange: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if let layer = capture.previewLayer {
                    CameraPreview(previewLayer: layer)
                        .id(ObjectIdentifier(layer))
                        .opacity(capture.cameraState == .live ? 1 : 0)
                        .accessibilityHidden(true)
                }
                if capture.cameraState != .live {
                    cameraStatus
                        .environment(\.colorScheme, .dark)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            VStack(spacing: 0) {
                Rectangle()
                    .fill(.white.opacity(0.09))
                    .frame(height: 1)
                controls
            }
            .onGeometryChange(for: CGFloat.self) { geometry in
                geometry.size.height
            } action: { height in
                onFooterHeightChange(height)
            }
        }
        .onChange(of: showsMenuBarIcon) { _, visible in
            onMenuBarVisibilityChange(visible)
        }
        .onChange(of: capture.previewAspectRatio) { _, _ in
            onAspectRatioChange()
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            cameraPicker
                .frame(maxWidth: .infinity, alignment: .leading)
            Rectangle()
                .fill(.white.opacity(0.12))
                .frame(width: 1, height: 16)
            microphonePicker
                .frame(maxWidth: .infinity, alignment: .leading)
            microphoneStatus
                .frame(width: 44)
            settingsMenu
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 11)
        .frame(height: 46)
        .background(Color(nsColor: Self.chromeColor))
    }

    private var microphonePicker: some View {
        let defaultLabel = capture.systemMicrophone.map { "System Default (\($0.localizedName))" } ?? "System Default"
        let selectedName = capture.microphones.first { $0.uniqueID == capture.microphoneID }?.localizedName
        return Menu {
            Picker(selection: Binding(get: { capture.microphoneID }, set: capture.selectMicrophone)) {
                Text(defaultLabel).tag(nil as String?)
                Divider()
                ForEach(capture.microphones, id: \.uniqueID) { microphone in
                    Text(microphone.localizedName).tag(Optional(microphone.uniqueID))
                }
            } label: {
                Text("Microphone")
            }
            .pickerStyle(.inline)
            if capture.microphoneState == .denied {
                Divider()
                Button("Microphone Settings") { openPrivacySettings("Microphone") }
            } else if capture.microphoneState == .unavailable {
                Divider()
                Button("Retry Microphone", action: capture.startMicrophone)
            }
        } label: {
            deviceLabel(
                selectedName ?? capture.systemMicrophone?.localizedName ?? "Microphone",
                icon: capture.microphoneState == .denied ? "mic.slash" : "mic"
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help("Choose a microphone")
    }

    private var settingsMenu: some View {
        Menu {
            Toggle("Show in menu bar", isOn: $showsMenuBarIcon)
            Divider()
            Button("Quit Notch Mirror") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "gearshape")
                .frame(width: 22, height: 28)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Settings")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Settings")
    }

    private var cameraPicker: some View {
        Menu {
            ForEach(capture.cameras, id: \.uniqueID) { camera in
                Button {
                    capture.selectCamera(camera.uniqueID)
                } label: {
                    if camera.uniqueID == capture.cameraID {
                        Label(camera.localizedName, systemImage: "checkmark")
                    } else {
                        Text(camera.localizedName)
                    }
                }
            }
        } label: {
            deviceLabel(
                capture.cameras.first { $0.uniqueID == capture.cameraID }?.localizedName ?? "Camera",
                icon: "video"
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .disabled(capture.cameras.isEmpty)
        .help("Choose a camera")
    }

    private func deviceLabel(_ name: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
            Text(name)
                .lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 4)
        .frame(height: 28)
    }

    @ViewBuilder
    private var cameraStatus: some View {
        switch capture.cameraState {
        case .idle, .starting:
            ProgressView("Opening camera…")
                .controlSize(.small)
        case .denied, .unavailable:
            VStack(spacing: 10) {
                Image(systemName: "video.slash")
                    .font(.system(size: 24))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(capture.cameraState == .denied ? "Camera access is off" : "Camera unavailable")
                    .font(.headline)
                HStack {
                    if capture.cameraState == .denied {
                        Button("Camera Settings") { openPrivacySettings("Camera") }
                    }
                    Button("Retry", action: capture.startCamera)
                }
            }
        case .live:
            EmptyView()
        }
    }

    @ViewBuilder
    private var microphoneStatus: some View {
        switch capture.microphoneState {
        case .idle:
            LevelMeter(level: 0)
                .accessibilityHidden(true)
        case .starting:
            ProgressView()
                .controlSize(.mini)
                .accessibilityLabel("Opening microphone")
        case .live:
            LiveLevelMeter(meter: capture.microphoneMeter)
        case .denied:
            Image(systemName: "mic.slash")
                .foregroundStyle(.secondary)
                .help("Microphone access is off")
        case .unavailable:
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(.secondary)
                .help("Microphone unavailable")
        }
    }

    private func openPrivacySettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct LiveLevelMeter: View {
    @ObservedObject var meter: MicrophoneMeter

    var body: some View {
        LevelMeter(level: meter.level)
    }
}

private struct LevelMeter: View {
    let level: Double
    private let segmentCount = 8

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<segmentCount, id: \.self) { index in
                let lit = index < Int((level * Double(segmentCount)).rounded())
                RoundedRectangle(cornerRadius: 2)
                    .fill(lit ? (index == 7 ? Color.orange : Color.mint) : Color.white.opacity(0.14))
            }
        }
        .frame(height: 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Microphone input level")
        .accessibilityValue(level.formatted(.percent.precision(.fractionLength(0))))
    }
}

private struct CameraPreview: NSViewRepresentable {
    let previewLayer: AVCaptureVideoPreviewLayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer = previewLayer
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
