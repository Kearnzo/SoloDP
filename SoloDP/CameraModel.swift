import AVFoundation
import Photos
import SwiftUI
import CoreMedia

/// Manages the capture session, exposure/focus control and live frame analysis.
///
/// The whole point of this class is to defeat the "metering fooled by dark
/// corners" problem: it meters on the centre of the frame, can protect
/// highlights automatically, and supports fully manual (locked) exposure and
/// focus for the dermatoscope's constant illumination and fixed working
/// distance.
final class CameraModel: NSObject, ObservableObject {

    enum ExposureMode: String, CaseIterable, Identifiable {
        case auto = "Auto"      // continuous AE metered on the centre, with optional highlight protection
        case manual = "Manual"  // locked ISO + shutter
        var id: String { rawValue }
    }

    enum SetupResult { case unconfigured, success, denied, failed }

    // MARK: Published UI state
    @Published var setupResult: SetupResult = .unconfigured
    @Published var isRunning = false
    @Published var stats = FrameStats()

    @Published var exposureMode: ExposureMode = .auto { didSet { applyExposureMode() } }
    @Published var protectHighlights = true          // auto-pull exposure down when the centre clips
    @Published var aeLocked = false

    @Published var iso: Float = 100 { didSet { if exposureMode == .manual { applyManualExposure() } } }
    /// Shutter speed expressed as the denominator of 1/x seconds.
    @Published var shutterDenominator: Float = 120 { didSet { if exposureMode == .manual { applyManualExposure() } } }
    @Published var bias: Float = 0 { didSet { applyBias() } }

    @Published var manualFocus = false { didSet { applyFocus() } }
    @Published var lensPosition: Float = 0.5 { didSet { if manualFocus { applyFocus() } } }

    @Published var lockWhiteBalance = true { didSet { applyWhiteBalance() } }
    @Published var torchOn = false { didSet { applyTorch() } }

    // MARK: Device capability ranges (filled in during setup)
    @Published var minISO: Float = 30
    @Published var maxISO: Float = 3000
    @Published var minShutterDenominator: Float = 4
    @Published var maxShutterDenominator: Float = 8000
    @Published var minBias: Float = -8
    @Published var maxBias: Float = 8

    @Published var lastCaptureThumbnail: UIImage?
    @Published var didSave = false

    // MARK: Internals
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "SoloDP.session")
    private let videoQueue = DispatchQueue(label: "SoloDP.video")
    private var device: AVCaptureDevice?
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()

    // Throttle for the auto highlight-protection loop.
    private var lastBiasAdjust = Date.distantPast

    // MARK: Lifecycle

    func requestAccessAndConfigure() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configure()
        case .notDetermined:
            sessionQueue.suspend()
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self else { return }
                if !granted { DispatchQueue.main.async { self.setupResult = .denied } }
                self.sessionQueue.resume()
                if granted { self.configure() }
            }
        default:
            setupResult = .denied
        }
    }

    func start() {
        sessionQueue.async {
            guard self.setupResult == .success, !self.session.isRunning else { return }
            self.session.startRunning()
            DispatchQueue.main.async { self.isRunning = self.session.isRunning }
        }
    }

    func stop() {
        sessionQueue.async {
            guard self.session.isRunning else { return }
            self.session.stopRunning()
            DispatchQueue.main.async { self.isRunning = false }
        }
    }

    // MARK: Configuration

    private func configure() {
        sessionQueue.async {
            self.session.beginConfiguration()
            self.session.sessionPreset = .photo

            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.setupResult = .failed }
                return
            }
            self.session.addInput(input)
            self.device = device

            if self.session.canAddOutput(self.photoOutput) {
                self.session.addOutput(self.photoOutput)
                self.photoOutput.maxPhotoQualityPrioritization = .quality
            }

            self.videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            ]
            self.videoOutput.alwaysDiscardsLateVideoFrames = true
            self.videoOutput.setSampleBufferDelegate(self, queue: self.videoQueue)
            if self.session.canAddOutput(self.videoOutput) {
                self.session.addOutput(self.videoOutput)
            }

            self.session.commitConfiguration()

            self.readDeviceLimits(device)
            self.applyInitialDeviceState(device)

            DispatchQueue.main.async {
                self.setupResult = .success
                self.start()
            }
        }
    }

    private func readDeviceLimits(_ device: AVCaptureDevice) {
        let fmt = device.activeFormat
        let minDur = fmt.minExposureDuration.seconds
        let maxDur = fmt.maxExposureDuration.seconds
        DispatchQueue.main.async {
            self.minISO = fmt.minISO
            self.maxISO = fmt.maxISO
            // Convert duration limits into 1/x denominators (longer duration = smaller denominator).
            self.minShutterDenominator = Float(1.0 / max(maxDur, 0.000001))
            self.maxShutterDenominator = Float(1.0 / max(minDur, 0.000001))
            self.minBias = device.minExposureTargetBias
            self.maxBias = device.maxExposureTargetBias
            self.iso = min(max(self.iso, fmt.minISO), fmt.maxISO)
        }
    }

    /// Sensible defaults for dermatoscopy: centre metering/focus, no torch.
    private func applyInitialDeviceState(_ device: AVCaptureDevice) {
        let center = CGPoint(x: 0.5, y: 0.5)
        withDevice { d in
            if d.isExposurePointOfInterestSupported {
                d.exposurePointOfInterest = center
            }
            if d.isExposureModeSupported(.continuousAutoExposure) {
                d.exposureMode = .continuousAutoExposure
            }
            if d.isFocusPointOfInterestSupported {
                d.focusPointOfInterest = center
            }
            if d.isFocusModeSupported(.continuousAutoFocus) {
                d.focusMode = .continuousAutoFocus
            }
            if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                d.whiteBalanceMode = .continuousAutoWhiteBalance
            }
            if d.hasTorch, d.isTorchModeSupported(.off) {
                d.torchMode = .off
            }
        }
    }

    // MARK: Exposure / focus controls

    /// Meter on a normalized point in the frame (0,0 top-left .. 1,1 bottom-right).
    func focusAndExpose(at point: CGPoint) {
        withDevice { d in
            if d.isExposurePointOfInterestSupported {
                d.exposurePointOfInterest = point
                if d.isExposureModeSupported(.continuousAutoExposure) {
                    d.exposureMode = .continuousAutoExposure
                }
            }
            if d.isFocusPointOfInterestSupported {
                d.focusPointOfInterest = point
                if d.isFocusModeSupported(.continuousAutoFocus) {
                    d.focusMode = .continuousAutoFocus
                }
            }
        }
        DispatchQueue.main.async {
            self.exposureMode = .auto
            self.manualFocus = false
            self.aeLocked = false
        }
    }

    private func applyExposureMode() {
        switch exposureMode {
        case .auto:
            withDevice { d in
                if d.isExposureModeSupported(.continuousAutoExposure) {
                    d.exposureMode = .continuousAutoExposure
                }
            }
            applyBias()
            DispatchQueue.main.async { self.aeLocked = false }
        case .manual:
            applyManualExposure()
        }
    }

    private func applyManualExposure() {
        let denom = max(min(shutterDenominator, maxShutterDenominator), minShutterDenominator)
        let isoValue = iso
        withDevice { d in
            guard d.isExposureModeSupported(.custom) else { return }
            let duration = CMTime(seconds: 1.0 / Double(denom), preferredTimescale: 1_000_000)
            let fmt = d.activeFormat
            let clampedDur = CMTimeMaximum(fmt.minExposureDuration,
                                           CMTimeMinimum(fmt.maxExposureDuration, duration))
            let clampedISO = min(max(isoValue, fmt.minISO), fmt.maxISO)
            d.setExposureModeCustom(duration: clampedDur, iso: clampedISO)
        }
    }

    private func applyBias() {
        guard exposureMode == .auto else { return }
        let value = max(min(bias, maxBias), minBias)
        withDevice { d in d.setExposureTargetBias(value) }
    }

    func toggleAELock() {
        let lock = !aeLocked
        withDevice { d in
            if lock {
                if d.isExposureModeSupported(.locked) { d.exposureMode = .locked }
            } else if d.isExposureModeSupported(.continuousAutoExposure) {
                d.exposureMode = .continuousAutoExposure
            }
        }
        DispatchQueue.main.async { self.aeLocked = lock }
    }

    private func applyFocus() {
        let pos = lensPosition
        let useManual = manualFocus
        withDevice { d in
            if useManual {
                if d.isFocusModeSupported(.locked) {
                    d.setFocusModeLocked(lensPosition: pos)
                }
            } else if d.isFocusModeSupported(.continuousAutoFocus) {
                d.focusMode = .continuousAutoFocus
            }
        }
    }

    private func applyWhiteBalance() {
        let lock = lockWhiteBalance
        withDevice { d in
            if lock {
                if d.isWhiteBalanceModeSupported(.locked) { d.whiteBalanceMode = .locked }
            } else if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                d.whiteBalanceMode = .continuousAutoWhiteBalance
            }
        }
    }

    private func applyTorch() {
        let on = torchOn
        withDevice { d in
            guard d.hasTorch else { return }
            if on, d.isTorchModeSupported(.on) {
                try? d.setTorchModeOn(level: 1.0)
            } else if d.isTorchModeSupported(.off) {
                d.torchMode = .off
            }
        }
    }

    /// Helper: lock the device for configuration and run a block on the session queue.
    private func withDevice(_ block: @escaping (AVCaptureDevice) -> Void) {
        sessionQueue.async {
            guard let d = self.device else { return }
            do {
                try d.lockForConfiguration()
                block(d)
                d.unlockForConfiguration()
            } catch {
                // Best-effort: ignore transient configuration failures.
            }
        }
    }

    // MARK: Capture

    func capture() {
        sessionQueue.async {
            guard self.session.isRunning else { return }
            let settings = AVCapturePhotoSettings()
            settings.flashMode = .off
            settings.photoQualityPrioritization = .quality
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }
}

// MARK: - Live frame analysis

extension CameraModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let result = ExposureAnalyzer.analyze(pixelBuffer)

        let device = self.device
        let iso = device?.iso ?? 0
        let durationSeconds = device?.exposureDuration.seconds ?? 0
        let shutterText = durationSeconds > 0 ? "1/\(Int((1.0 / durationSeconds).rounded()))" : "—"
        let currentBias = device?.exposureTargetBias ?? 0

        // Closed-loop highlight protection — the actual cure for
        // "metering fooled by dark corners". Nudge the bias down while the
        // centre is clipping, and back up if it gets too dark.
        maybeProtectHighlights(clipped: result.clipped, center: result.center)

        DispatchQueue.main.async {
            self.stats = FrameStats(
                centerLuma: result.center,
                cornerLuma: result.corner,
                clippedPercent: result.clipped,
                iso: iso,
                shutterText: shutterText,
                bias: currentBias
            )
        }
    }

    private func maybeProtectHighlights(clipped: Double, center: Int) {
        guard protectHighlights, exposureMode == .auto, !aeLocked else { return }
        let now = Date()
        guard now.timeIntervalSince(lastBiasAdjust) > 0.3 else { return }

        var target = bias
        if clipped > 2.0 || center > 235 {
            target -= 0.25                  // too hot → pull down
        } else if clipped < 0.2 && center < 170 {
            target += 0.25                  // too dark → ease up
        } else {
            return
        }
        target = max(min(target, maxBias), minBias)
        guard abs(target - bias) > 0.001 else { return }
        lastBiasAdjust = now
        DispatchQueue.main.async { self.bias = target }
    }
}

// MARK: - Photo saving

extension CameraModel: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation() else { return }

        if let image = UIImage(data: data) {
            DispatchQueue.main.async { self.lastCaptureThumbnail = image }
        }

        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
            } completionHandler: { success, _ in
                DispatchQueue.main.async {
                    self.didSave = success
                    if success {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                            self.didSave = false
                        }
                    }
                }
            }
        }
    }
}
