import AVFoundation

/// Gives the camera of this iPhone to a device in Light Touch's engine, for as long as an app there uses its own.
final class GuestCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let queue = DispatchQueue(label: "Guest camera", qos: .userInteractive)
    private let timer: DispatchSourceTimer
    // The rest is only for the queue.
    private var session: AVCaptureSession?
    /// The camera of the guest that the session is for: 0 is the back, 1 the front.
    private var camera: Int32 = 0
    private var isPaused = false

    override init() {
        timer = DispatchSource.makeTimerSource(queue: queue)
        super.init()
        timer.schedule(deadline: .now() + 1, repeating: .milliseconds(200), leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.look() }
        timer.resume()
    }

    deinit { timer.cancel() }

    func stop() {
        timer.cancel()
        queue.async { [self] in close() }
    }

    func setPaused(_ paused: Bool) {
        queue.async { [self] in
            isPaused = paused
            if paused { close() }
        }
    }

    private func look() {
        guard !isPaused else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized, .notDetermined: break
        // Without asking the engine, it shows its test picture.
        default: return
        }
        let wanted = lighttouch_camera_wanted() - 1
        guard wanted != (session == nil ? -1 : camera) else { return }
        close()
        guard wanted >= 0 else { return }
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            // The queue goes on when the user has answered.
            let answered = DispatchSemaphore(value: 0)
            AVCaptureDevice.requestAccess(for: .video) { _ in answered.signal() }
            answered.wait()
            return
        }
        open(wanted)
    }

    private func close() {
        session?.stopRunning()
        session = nil
    }

    private func open(_ camera: Int32) {
        let session = AVCaptureSession()
        self.session = session
        self.camera = camera
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: camera == 0 ? .back : .front),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return }
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        output.setSampleBufferDelegate(self, queue: queue)
        session.beginConfiguration()
        session.addInput(input)
        if session.canAddOutput(output) { session.addOutput(output) }
        // The guest turns both pictures by 90°, and shows the one of the front as it is. Upside down and mirrored, that
        // looks like a mirror, as it should.
        if camera == 1, let connection = output.connection(with: .video),
           connection.isVideoRotationAngleSupported(180), connection.isVideoMirroringSupported {
            connection.videoRotationAngle = 180
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        // The shape of the old sensors, and large enough for their photos without taking long
        if let format = device.formats.filter(Self.isSuitable).min(by: { Self.width(of: $0) < Self.width(of: $1) }),
           (try? device.lockForConfiguration()) != nil {
            session.sessionPreset = .inputPriority
            device.activeFormat = format
            let slowest = CMTime(value: 1, timescale: 30)
            if format.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }) {
                device.activeVideoMinFrameDuration = slowest
                device.activeVideoMaxFrameDuration = slowest
            }
            device.unlockForConfiguration()
        }
        session.commitConfiguration()
        session.startRunning()
    }

    private static func width(of format: AVCaptureDevice.Format) -> Int32 {
        CMVideoFormatDescriptionGetDimensions(format.formatDescription).width
    }

    private static func isSuitable(_ format: AVCaptureDevice.Format) -> Bool {
        let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        return size.width >= 1400 && size.width <= 2600 && size.width * 3 == size.height * 4
            && CMFormatDescriptionGetMediaSubType(format.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard session != nil, let picture = CMSampleBufferGetImageBuffer(buffer),
              CVPixelBufferLockBaseAddress(picture, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(picture, 0),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(picture, 1) else { return }
        lighttouch_send_camera_frame(camera, luma, CVPixelBufferGetBytesPerRowOfPlane(picture, 0),
                                     chroma, CVPixelBufferGetBytesPerRowOfPlane(picture, 1),
                                     Int32(CVPixelBufferGetWidth(picture)), Int32(CVPixelBufferGetHeight(picture)))
    }
}
