import AppKit
import SwiftUI

@main
enum NotchMirrorApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private lazy var capture = CaptureModel()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var notchTriggers: [NSPanel] = []
    private var footerHeight: CGFloat = 0

    private lazy var mirror: MirrorPanel = {
        let panel = MirrorPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 365),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Notch Mirror"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = MirrorView.chromeColor
        panel.contentMinSize = NSSize(width: 340, height: 150)
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        return panel
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "camera.aperture", accessibilityDescription: "Notch Mirror")
            button.image?.isTemplate = true
            button.toolTip = "Notch Mirror"
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem.isVisible = UserDefaults.standard.object(forKey: MirrorView.menuBarVisibilityKey) as? Bool ?? true
        refreshNotchTriggers()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        refreshNotchTriggers()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !mirror.isVisible {
            toggleMirror(at: statusItem.isVisible ? nil : NSScreen.screens.first { $0.cameraHousingFrame != nil })
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        capture.close()
        mirror.contentView = nil
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            let menu = NSMenu()
            let mirrorItem = menu.addItem(
                withTitle: mirror.isVisible ? "Close Mirror" : "Open Mirror",
                action: #selector(toggleFromMenu),
                keyEquivalent: ""
            )
            mirrorItem.target = self
            menu.addItem(.separator())
            let quit = menu.addItem(
                withTitle: "Quit Notch Mirror",
                action: #selector(NSApplication.terminate(_:)),
                keyEquivalent: "q"
            )
            quit.target = NSApp
            if let event {
                NSMenu.popUpContextMenu(menu, with: event, for: sender)
            }
        } else {
            toggleMirror()
        }
    }

    @objc private func toggleFromMenu() {
        toggleMirror()
    }

    private func toggleMirror(at notchScreen: NSScreen? = nil) {
        if mirror.isVisible {
            mirror.close()
            return
        }

        mirror.contentView = NSHostingView(rootView: MirrorView(
            capture: capture,
            onMenuBarVisibilityChange: { [weak self] visible in self?.statusItem.isVisible = visible },
            onFooterHeightChange: { [weak self] height in
                self?.footerHeight = height
                self?.fitMirrorToPreview()
            },
            onAspectRatioChange: { [weak self] in self?.fitMirrorToPreview() }
        ))
        let statusWindow = statusItem.isVisible ? statusItem.button?.window : nil
        if let screen = notchScreen ?? statusWindow?.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            let fitted = fittedFrameSize(width: mirror.frame.width, on: screen) ?? mirror.frame.size
            let width = min(fitted.width, visible.width)
            let height = min(fitted.height, visible.height)
            let centerX = notchScreen?.frame.midX ?? statusWindow?.frame.midX ?? visible.midX
            let x = min(max(centerX - width / 2, visible.minX), visible.maxX - width)
            let y = max(visible.minY, visible.maxY - height - 4)
            mirror.setFrame(NSRect(x: x, y: y, width: width, height: height), display: false)
        }
        mirror.makeKeyAndOrderFront(nil)
        capture.open()
    }

    func windowWillResize(_ sender: NSWindow, to proposedSize: NSSize) -> NSSize {
        guard sender.inLiveResize, let ratio = capture.previewAspectRatio else { return proposedSize }
        let width = abs(proposedSize.width - sender.frame.width) >= 1
            ? proposedSize.width
            : (proposedSize.height - heightOutsidePreview) * ratio
        return fittedFrameSize(width: width, on: sender.screen) ?? proposedSize
    }

    private var heightOutsidePreview: CGFloat {
        footerHeight + mirror.frameRect(forContentRect: .zero).height
    }

    private func fittedFrameSize(width: CGFloat, on screen: NSScreen?) -> NSSize? {
        guard let ratio = capture.previewAspectRatio, footerHeight > 0 else { return nil }
        let extraHeight = heightOutsidePreview
        let minimumWidth = max(mirror.contentMinSize.width, (mirror.contentMinSize.height - footerHeight) * ratio)
        let visible = screen?.visibleFrame.size
        let maximumWidth = visible.map { min($0.width, ($0.height - extraHeight) * ratio) } ?? .greatestFiniteMagnitude
        let fittedWidth = max(minimumWidth, min(width, maximumWidth))
        return NSSize(width: fittedWidth, height: fittedWidth / ratio + extraHeight)
    }

    private func fitMirrorToPreview() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.mirror.isVisible, !self.mirror.styleMask.contains(.fullScreen),
                  let screen = self.mirror.screen,
                  let size = self.fittedFrameSize(width: self.mirror.frame.width, on: screen) else { return }
            let frame = self.mirror.frame
            guard abs(size.width - frame.width) >= 0.5 || abs(size.height - frame.height) >= 0.5 else { return }
            let visible = screen.visibleFrame
            let x = max(visible.minX, min(frame.midX - size.width / 2, visible.maxX - size.width))
            let y = max(visible.minY, min(frame.maxY, visible.maxY) - size.height)
            self.mirror.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
        }
    }

    private func refreshNotchTriggers() {
        notchTriggers.forEach { $0.orderOut(nil) }
        notchTriggers = NSScreen.screens.compactMap { screen in
            guard let frame = screen.cameraHousingFrame else { return nil }
            let panel = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.backgroundColor = .black
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.isExcludedFromWindowsMenu = true
            panel.contentView = NotchHitView(frame: NSRect(origin: .zero, size: frame.size)) { [weak self] in
                self?.toggleMirror(at: screen)
            }
            panel.setFrame(frame, display: false)
            panel.orderFrontRegardless()
            return panel
        }
    }
}

private final class MirrorPanel: NSPanel {
    override func cancelOperation(_ sender: Any?) {
        close()
    }
}

private final class NotchHitView: NSView {
    private let onClick: () -> Void

    init(frame: NSRect, onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick()
        }
    }
}

private extension NSScreen {
    var cameraHousingFrame: NSRect? {
        guard safeAreaInsets.top > 0,
              let left = auxiliaryTopLeftArea,
              let right = auxiliaryTopRightArea,
              right.minX > left.maxX else { return nil }

        return NSRect(
            x: left.maxX,
            y: frame.maxY - safeAreaInsets.top,
            width: right.minX - left.maxX,
            height: safeAreaInsets.top
        )
    }
}
