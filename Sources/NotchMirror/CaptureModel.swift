import AVFoundation
import Combine
import CoreAudio
import Foundation

enum CaptureState: Equatable {
    case idle
    case starting
    case live
    case denied
    case unavailable
}

@MainActor
final class MicrophoneMeter: ObservableObject {
    @Published var level: Double = 0
}

@MainActor
final class CaptureModel: NSObject, ObservableObject {
    @Published private(set) var cameras: [AVCaptureDevice] = []
    @Published private(set) var cameraID: String?
    @Published private(set) var cameraState: CaptureState = .idle
    @Published private(set) var previewAspectRatio: CGFloat?
    @Published private(set) var previewLayer: AVCaptureVideoPreviewLayer?
    @Published private(set) var microphoneState: CaptureState = .idle
    @Published private(set) var microphones: [AVCaptureDevice] = []
    @Published private(set) var microphoneID: String?
    @Published private(set) var systemMicrophone: AVCaptureDevice?
    let microphoneMeter = MicrophoneMeter()

    private var camera: CaptureStream?
    private var microphone: CaptureStream?
    private var discovery: AVCaptureDevice.DiscoverySession?
    private var microphoneDiscovery: AVCaptureDevice.DiscoverySession?
    private var defaultInputListener: AudioObjectPropertyListenerBlock?
    private static let audioSystem = AudioObjectID(kAudioObjectSystemObject)
    private static let defaultInputProperty = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    private var isOpen = false
    private var shouldStartInitialMicrophone = false
    private var cameraRequest = UUID()
    private var microphoneRequest = UUID()
    private var preferredCameraID = UserDefaults.standard.string(forKey: "cameraID")
    private var preferredMicrophoneID = UserDefaults.standard.string(forKey: "microphoneID")

    override init() {
        super.init()
        let notifications = NotificationCenter.default
        notifications.addObserver(self, selector: #selector(devicesChanged(_:)), name: AVCaptureDevice.wasConnectedNotification, object: nil)
        notifications.addObserver(self, selector: #selector(devicesChanged(_:)), name: AVCaptureDevice.wasDisconnectedNotification, object: nil)
        notifications.addObserver(self, selector: #selector(captureFailed(_:)), name: AVCaptureSession.runtimeErrorNotification, object: nil)
    }

    func open() {
        isOpen = true
        shouldStartInitialMicrophone = true
        discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        )
        microphoneDiscovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone], mediaType: .audio, position: .unspecified
        )
        refreshCameras()
        refreshMicrophones()
        observeDefaultInput()
        startCamera()
    }

    func close() {
        isOpen = false
        shouldStartInitialMicrophone = false
        cameraRequest = UUID()
        releaseCamera()
        discovery = nil
        microphoneDiscovery = nil
        if let defaultInputListener {
            var property = Self.defaultInputProperty
            AudioObjectRemovePropertyListenerBlock(Self.audioSystem, &property, .main, defaultInputListener)
            self.defaultInputListener = nil
        }
        cameras = []
        cameraID = nil
        cameraState = .idle
        stopMicrophone()
        microphones = []
        microphoneID = nil
        systemMicrophone = nil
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
        authorize(.video) { [weak self] granted in
            guard let self, self.cameraRequest == request else { return }
            guard granted else {
                self.releaseCamera()
                self.finishCameraStart(.denied)
                return
            }
            guard let device = self.cameras.first(where: { $0.uniqueID == self.cameraID }) else {
                self.releaseCamera()
                self.finishCameraStart(.unavailable)
                return
            }
            let camera = self.camera ?? CaptureStream(mediaType: .video)
            if self.previewLayer == nil {
                let layer = AVCaptureVideoPreviewLayer(session: camera.session)
                layer.videoGravity = .resizeAspect
                self.previewLayer = layer
            }
            self.camera = camera
            camera.start(device, previewLayer: self.previewLayer, onAspectRatio: { [weak self] ratio in
                guard let self, self.cameraRequest == request, self.previewAspectRatio != ratio else { return }
                self.previewAspectRatio = ratio
            }) { [weak self] running in
                guard let self, self.cameraRequest == request else { return }
                if !running { self.releaseCamera() }
                self.finishCameraStart(running ? .live : .unavailable)
            }
        }
    }

    private func finishCameraStart(_ state: CaptureState) {
        cameraState = state
        if shouldStartInitialMicrophone {
            shouldStartInitialMicrophone = false
            startMicrophone()
        }
    }

    private func releaseCamera() {
        camera?.stop()
        camera = nil
        previewLayer = nil
    }

    func selectMicrophone(_ id: String?) {
        guard preferredMicrophoneID != id else { return }
        let previous = resolvedMicrophone?.uniqueID
        preferredMicrophoneID = id
        UserDefaults.standard.set(id, forKey: "microphoneID")
        refreshMicrophones()
        restartMicCheckIfInputChanged(from: previous)
    }

    private var resolvedMicrophone: AVCaptureDevice? {
        microphones.first { $0.uniqueID == microphoneID } ?? systemMicrophone
    }

    func startMicrophone() {
        guard isOpen, !shouldStartInitialMicrophone else { return }
        stopMicrophone()
        let request = UUID()
        microphoneRequest = request
        microphoneState = .starting
        authorize(.audio) { [weak self] granted in
            guard let self, self.microphoneRequest == request else { return }
            guard granted else {
                self.microphoneState = .denied
                return
            }
            self.refreshMicrophones()
            guard let device = self.resolvedMicrophone else {
                self.microphoneState = .unavailable
                return
            }

            let microphone = CaptureStream(mediaType: .audio)
            self.microphone = microphone
            microphone.start(device, onLevel: { [weak self] level in
                guard let self, self.microphoneRequest == request, self.microphoneState == .live else { return }
                if self.microphoneMeter.level != level {
                    self.microphoneMeter.level = level
                }
            }) { [weak self] running in
                guard let self, self.microphoneRequest == request else { return }
                if !running { self.stopMicrophone() }
                self.microphoneState = running ? .live : .unavailable
            }
        }
    }

    private func stopMicrophone() {
        microphoneRequest = UUID()
        microphone?.stop()
        microphone = nil
        microphoneState = .idle
        microphoneMeter.level = 0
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
        cameras = discovery?.devices ?? []
        cameraID = cameras.first { $0.uniqueID == preferredCameraID }?.uniqueID
            ?? cameras.first { $0.deviceType == .builtInWideAngleCamera }?.uniqueID
            ?? cameras.first?.uniqueID
    }

    private func refreshMicrophones() {
        let devices = microphoneDiscovery?.devices ?? []
        if devices.map(\.uniqueID) != microphones.map(\.uniqueID) { microphones = devices }
        let selection = microphones.first { $0.uniqueID == preferredMicrophoneID }?.uniqueID
        if microphoneID != selection { microphoneID = selection }
        let currentDefault = AVCaptureDevice.default(for: .audio)
        if systemMicrophone?.uniqueID != currentDefault?.uniqueID { systemMicrophone = currentDefault }
    }

    private func restartMicCheckIfInputChanged(from previousID: String?) {
        if microphoneState != .idle,
           resolvedMicrophone?.uniqueID != previousID {
            startMicrophone()
        }
    }

    private func audioInputsChanged() {
        guard isOpen else { return }
        let previous = resolvedMicrophone?.uniqueID
        refreshMicrophones()
        restartMicCheckIfInputChanged(from: previous)
    }

    private func observeDefaultInput() {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.audioInputsChanged() }
        }
        var property = Self.defaultInputProperty
        if AudioObjectAddPropertyListenerBlock(Self.audioSystem, &property, .main, listener) == noErr {
            defaultInputListener = listener
        }
    }

    @objc private nonisolated func devicesChanged(_ notification: Notification) {
        guard let device = notification.object as? AVCaptureDevice else { return }
        let videoChanged = device.hasMediaType(.video) || device.hasMediaType(.muxed)
        let audioChanged = device.hasMediaType(.audio) || device.hasMediaType(.muxed)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isOpen else { return }
            if videoChanged {
                let previousCamera = self.cameraID
                self.refreshCameras()
                if self.cameraID != previousCamera { self.startCamera() }
            }
            if audioChanged { self.audioInputsChanged() }
        }
    }

    @objc private nonisolated func captureFailed(_ notification: Notification) {
        guard let session = notification.object as? AVCaptureSession else { return }
        let sessionID = ObjectIdentifier(session)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isOpen else { return }
            if let camera = self.camera, sessionID == ObjectIdentifier(camera.session), self.cameraState == .live {
                self.cameraState = .unavailable
                self.releaseCamera()
            }
            if let microphone = self.microphone, sessionID == ObjectIdentifier(microphone.session), self.microphoneState == .live {
                self.stopMicrophone()
                self.microphoneState = .unavailable
            }
        }
    }
}

private final class CaptureStream: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    // A new stream waits for the previous stream to finish releasing its device.
    private static let videoQueue = DispatchQueue(label: "dev.aveaxii.notch-mirror.capture.video")
    private static let audioQueue = DispatchQueue(label: "dev.aveaxii.notch-mirror.capture.audio")

    let session = AVCaptureSession()
    private let mediaType: AVMediaType
    private let queue: DispatchQueue
    private var onLevel: ((Double) -> Void)?
    private var nextMeterUpdate: TimeInterval = 0
    private var formatObserver: NSObjectProtocol?
    private var videoPort: AVCaptureInput.Port?

    init(mediaType: AVMediaType) {
        self.mediaType = mediaType
        queue = mediaType == .video ? Self.videoQueue : Self.audioQueue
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
        guard !session.inputs.isEmpty || !session.outputs.isEmpty else { return }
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
