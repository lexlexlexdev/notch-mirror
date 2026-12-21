import AVFoundation
import Combine
import Foundation

enum CaptureState: Equatable {
    case idle
    case starting
    case live
    case denied
    case unavailable
}

@MainActor
final class CaptureModel: NSObject, ObservableObject {
    @Published private(set) var cameras: [AVCaptureDevice] = []
    @Published private(set) var cameraID: String?
    @Published private(set) var cameraState: CaptureState = .idle
    @Published private(set) var previewAspectRatio: CGFloat?
    @Published private(set) var microphoneState: CaptureState = .idle
    @Published private(set) var microphoneName: String?
    @Published private(set) var microphoneLevel: Double = 0

    private let camera = CaptureStream(mediaType: .video)
    private let microphone = CaptureStream(mediaType: .audio)
    private let discovery = AVCaptureDevice.DiscoverySession(
        deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
        mediaType: .video,
        position: .unspecified
    )
    private var isOpen = false
    private var cameraRequest = UUID()
    private var microphoneRequest = UUID()
    private var preferredCameraID = UserDefaults.standard.string(forKey: "cameraID")

    lazy var previewLayer: AVCaptureVideoPreviewLayer = {
        let layer = AVCaptureVideoPreviewLayer(session: camera.session)
        layer.videoGravity = .resizeAspect
        return layer
    }()

    override init() {
        super.init()
        let notifications = NotificationCenter.default
        notifications.addObserver(self, selector: #selector(devicesChanged), name: AVCaptureDevice.wasConnectedNotification, object: nil)
        notifications.addObserver(self, selector: #selector(devicesChanged), name: AVCaptureDevice.wasDisconnectedNotification, object: nil)
        notifications.addObserver(self, selector: #selector(captureFailed(_:)), name: AVCaptureSession.runtimeErrorNotification, object: nil)
    }

    func open() {
        isOpen = true
        refreshCameras()
        startCamera()
    }

    func close() {
        isOpen = false
        cameraRequest = UUID()
        camera.stop()
        cameraState = .idle
        stopMicrophone()
    }

    func selectCamera(_ id: String) {
        guard cameraID != id else { return }
        preferredCameraID = id
        UserDefaults.standard.set(id, forKey: "cameraID")
        cameraID = id
        startCamera()
    }

    func startCamera() {
        guard isOpen else { return }
        let request = UUID()
        cameraRequest = request
        cameraState = .starting
        camera.stop()

        authorize(.video) { [weak self] granted in
            guard let self, self.cameraRequest == request else { return }
            guard granted else {
                self.cameraState = .denied
                return
            }
            guard let device = self.cameras.first(where: { $0.uniqueID == self.cameraID }) else {
                self.cameraState = .unavailable
                return
            }
            self.camera.start(device, previewLayer: self.previewLayer, onAspectRatio: { [weak self] ratio in
                guard let self, self.cameraRequest == request, self.previewAspectRatio != ratio else { return }
                self.previewAspectRatio = ratio
            }) { [weak self] running in
                guard let self, self.cameraRequest == request else { return }
                self.cameraState = running ? .live : .unavailable
            }
        }
    }

    func toggleMicrophone() {
        guard isOpen else { return }
        switch microphoneState {
        case .starting, .live:
            stopMicrophone()
        case .idle, .denied, .unavailable:
            startMicrophone()
        }
    }

    private func startMicrophone() {
        let request = UUID()
        microphoneRequest = request
        microphoneState = .starting
        authorize(.audio) { [weak self] granted in
            guard let self, self.microphoneRequest == request else { return }
            guard granted else {
                self.microphoneState = .denied
                return
            }
            guard let device = AVCaptureDevice.default(for: .audio) else {
                self.microphoneState = .unavailable
                return
            }

            self.microphoneName = device.localizedName
            self.microphone.start(device, onLevel: { [weak self] level in
                guard let self, self.microphoneRequest == request, self.microphoneState == .live else { return }
                self.microphoneLevel = level
            }) { [weak self] running in
                guard let self, self.microphoneRequest == request else { return }
                self.microphoneState = running ? .live : .unavailable
            }
        }
    }

    private func stopMicrophone() {
        microphoneRequest = UUID()
        microphone.stop()
        microphoneState = .idle
        microphoneLevel = 0
        microphoneName = nil
    }

    private func authorize(_ mediaType: AVMediaType, completion: @escaping @MainActor (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: mediaType) {
        case .authorized:
            completion(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: mediaType) { granted in
                DispatchQueue.main.async { completion(granted) }
            }
        case .denied, .restricted:
            completion(false)
        @unknown default:
            completion(false)
        }
    }

    private func refreshCameras() {
        cameras = discovery.devices
        cameraID = cameras.first { $0.uniqueID == preferredCameraID }?.uniqueID
            ?? cameras.first { $0.deviceType == .builtInWideAngleCamera }?.uniqueID
            ?? cameras.first?.uniqueID
    }

    @objc private nonisolated func devicesChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isOpen else { return }
            let previousCamera = self.cameraID
            self.refreshCameras()
            if self.cameraID != previousCamera {
                self.startCamera()
            }
        }
    }

    @objc private nonisolated func captureFailed(_ notification: Notification) {
        guard let session = notification.object as? AVCaptureSession else { return }
        let sessionID = ObjectIdentifier(session)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isOpen else { return }
            if sessionID == ObjectIdentifier(self.camera.session), self.cameraState == .live {
                self.cameraState = .unavailable
                self.camera.stop()
            }
            if sessionID == ObjectIdentifier(self.microphone.session), self.microphoneState == .live {
                self.stopMicrophone()
                self.microphoneState = .unavailable
            }
        }
    }
}

private final class CaptureStream: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    private let mediaType: AVMediaType
    private let queue: DispatchQueue
    private var onLevel: ((Double) -> Void)?
    private var nextMeterUpdate: TimeInterval = 0
    private var formatObserver: NSObjectProtocol?
    private var videoPort: AVCaptureInput.Port?

    init(mediaType: AVMediaType) {
        self.mediaType = mediaType
        queue = DispatchQueue(label: "dev.aveaxii.notch-mirror.capture.\(mediaType.rawValue)")
    }

    func start(
        _ device: AVCaptureDevice,
        previewLayer: AVCaptureVideoPreviewLayer? = nil,
        onAspectRatio: ((CGFloat) -> Void)? = nil,
        onLevel: ((Double) -> Void)? = nil,
        completion: @escaping (Bool) -> Void
    ) {
        queue.async {
            self.reset()
            let configured = self.configure(device)
            if configured {
                if let connection = previewLayer?.connection, connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = true
                }
                self.onLevel = onLevel
                self.nextMeterUpdate = 0
                self.session.startRunning()
            }
            let running = configured && self.session.isRunning
            if running, let onAspectRatio, let port = self.videoPort {
                self.observeVideoFormat(port, fallback: device.activeFormat.formatDescription, onChange: onAspectRatio)
            } else if !running {
                self.reset()
            }
            DispatchQueue.main.async { completion(running) }
        }
    }

    func stop() {
        queue.async { self.reset() }
    }

    private func configure(_ device: AVCaptureDevice) -> Bool {
        guard let input = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        guard session.canAddInput(input) else { return false }
        session.addInput(input)
        if mediaType == .video {
            videoPort = input.ports.first { $0.mediaType == .video }
            return true
        }

        let output = AVCaptureAudioDataOutput()
        guard session.canAddOutput(output) else { return false }
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: queue)
        return true
    }

    private func reset() {
        if let formatObserver {
            NotificationCenter.default.removeObserver(formatObserver)
            self.formatObserver = nil
        }
        videoPort = nil
        onLevel = nil
        if session.isRunning {
            session.stopRunning()
        }
        session.beginConfiguration()
        session.outputs.forEach { session.removeOutput($0) }
        session.inputs.forEach { session.removeInput($0) }
        session.commitConfiguration()
    }

    private func observeVideoFormat(
        _ port: AVCaptureInput.Port,
        fallback: CMFormatDescription,
        onChange: @escaping (CGFloat) -> Void
    ) {
        let reportFormat: (CMFormatDescription) -> Void = { format in
            let size = CMVideoFormatDescriptionGetPresentationDimensions(
                format, usePixelAspectRatio: true, useCleanAperture: true
            )
            guard size.width > 0, size.height > 0 else { return }
            let ratio = size.width / size.height
            DispatchQueue.main.async { onChange(ratio) }
        }
        formatObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureInput.Port.formatDescriptionDidChangeNotification,
            object: port,
            queue: nil
        ) { [weak self, weak port] _ in
            guard let self else { return }
            self.queue.async { [weak self, weak port] in
                guard let self, let port, self.videoPort === port, let format = port.formatDescription else { return }
                reportFormat(format)
            }
        }
        reportFormat(port.formatDescription ?? fallback)
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        guard let onLevel, now >= nextMeterUpdate else { return }
        nextMeterUpdate = now + 0.08
        let decibels = connection.audioChannels.map(\.averagePowerLevel).max() ?? -55
        let level = min(1, max(0, Double(decibels + 55) / 55))
        DispatchQueue.main.async { onLevel(level) }
    }
}
