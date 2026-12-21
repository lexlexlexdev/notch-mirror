import AppKit
import AVFoundation
import SwiftUI

struct MirrorView: View {
    static let menuBarVisibilityKey = "showsMenuBarIcon"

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
                Divider()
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
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                cameraPicker
                Spacer(minLength: 0)
                Button(action: capture.toggleMicrophone) {
                    Label(micIsOn ? "Stop mic check" : "Check mic", systemImage: micIsOn ? "mic.fill" : "mic")
                }
                .help("Test microphone input")
                settingsMenu
            }
            microphoneStatus
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var settingsMenu: some View {
        Menu {
            Toggle("Show in menu bar", isOn: $showsMenuBarIcon)
            Divider()
            Button("Quit Notch Mirror") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "gearshape")
                .accessibilityLabel("Settings")
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Settings")
    }

    private var micIsOn: Bool {
        capture.microphoneState == .starting || capture.microphoneState == .live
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
            Label(
                capture.cameras.first { $0.uniqueID == capture.cameraID }?.localizedName ?? "Camera",
                systemImage: "video"
            )
            .lineLimit(1)
        }
        .fixedSize(horizontal: false, vertical: true)
        .disabled(capture.cameras.isEmpty)
        .help("Choose a camera")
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
            EmptyView()
        case .starting:
            ProgressView("Opening microphone…")
                .controlSize(.small)
        case .live:
            HStack(spacing: 12) {
                Text(capture.microphoneName ?? "Microphone")
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                LevelMeter(level: capture.microphoneLevel)
                    .frame(minWidth: 90, idealWidth: 155, maxWidth: 220)
            }
            .font(.caption)
        case .denied:
            HStack {
                Text("Microphone access is off")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Microphone Settings") { openPrivacySettings("Microphone") }
            }
            .font(.caption)
        case .unavailable:
            Text("Microphone unavailable")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func openPrivacySettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct LevelMeter: View {
    let level: Double
    private let segmentCount = 16

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<segmentCount, id: \.self) { index in
                let lit = index < Int((level * Double(segmentCount)).rounded())
                RoundedRectangle(cornerRadius: 2)
                    .fill(lit ? (index >= 13 ? Color.orange : Color.green) : Color.secondary.opacity(0.22))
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
