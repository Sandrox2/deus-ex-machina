import AVFoundation
import SwiftUI

// The camera, for the code on the Mac's screen.
struct Scanner: UIViewRepresentable {
    let found: (String) -> Void, refused: () -> Void
    func makeCoordinator() -> Eye { Eye(found, refused) }
    func makeUIView(context: Context) -> Window {
        let view = Window()
        view.picture.videoGravity = .resizeAspectFill
        view.picture.session = context.coordinator.session
        context.coordinator.start()
        return view
    }
    func updateUIView(_ view: Window, context: Context) {}
    static func dismantleUIView(_ view: Window, coordinator: Eye) { coordinator.stop() }

    final class Window: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var picture: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
    final class Eye: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
        let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "voce.camera"), found: (String) -> Void, refused: () -> Void
        private var last = ""
        init(_ found: @escaping (String) -> Void, _ refused: @escaping () -> Void) {
            (self.found, self.refused) = (found, refused)
            super.init()
            NotificationCenter.default.addObserver(self, selector: #selector(again), name: UIApplication.didBecomeActiveNotification, object: nil)
        }
        // Back from turning Tailscale on, the same code is worth another try.
        @objc private func again() { last = "" }

        func start() {
            AVCaptureDevice.requestAccess(for: .video) { [weak self] yes in
                if yes { self?.queue.async { self?.open() } } else { DispatchQueue.main.async { self?.refused() } }
            }
        }
        private func open() {
            let output = AVCaptureMetadataOutput()
            guard session.inputs.isEmpty, let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera),
                  session.canAddInput(input), session.canAddOutput(output) else { return }
            session.addInput(input)
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
            session.startRunning()
        }
        func stop() { queue.async { [session] in session.stopRunning() } }
        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue, text != last else { return }
            last = text                          // the same code is seen thirty times a second
            found(text)
        }
    }
}
