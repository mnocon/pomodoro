import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import Foundation

enum DeskPosition: String, Codable, CaseIterable {
    case sitting
    case standing

    var label: String {
        switch self {
        case .sitting: return "🪑 Sitting"
        case .standing: return "🧍 Standing"
        }
    }

    var shortTitle: String {
        switch self {
        case .sitting: return "Sitting"
        case .standing: return "Standing"
        }
    }

    var opposite: DeskPosition {
        switch self {
        case .sitting: return .standing
        case .standing: return .sitting
        }
    }
}

struct DeskDetectionResult {
    /// Detected desk position, or `nil` if uncalibrated, uncertain, or camera failed.
    let position: DeskPosition?
    let sittingDistance: Float?
    let standingDistance: Float?
    /// Raw JPEG data of the captured frame so the user can save it as a labeled reference sample.
    let jpegData: Data?
    let isCalibrated: Bool
    let errorMessage: String?
}

/// Deterministic camera-based desk position detector.
///
/// Captures a single frame from the physical webcam (after a brief warmup for
/// auto-exposure), extracts a normalized background-border feature descriptor
/// from the outer edges of the frame (top 22%, left 22%, right 22% — ignoring
/// the center where the user sits or stands), and compares it via Euclidean
/// distance against labeled reference photos in:
/// `~/Library/Application Support/PomodoroBar/desk-samples/{sitting,standing}/`
final class DeskPositionDetector {
    private struct Sample {
        let url: URL
        let descriptor: [Float]
    }

    private let baseDirectory: URL
    private var sittingSamples: [Sample] = []
    private var standingSamples: [Sample] = []
    private(set) var lastDetectedPosition: DeskPosition?
    private var activeGrabber: CameraFrameGrabber?

    /// Maximum distance on unit L2-normalized descriptors to accept a match.
    private static let maxMatchDistance: Float = 0.85
    /// Minimum margin between the closest sitting and standing sample distances
    /// when both classes are calibrated.
    private static let minClassMargin: Float = 0.04
    /// Stricter distance threshold when only one position has reference samples so far.
    private static let singleClassMaxDistance: Float = 0.45

    init(baseDirectory: URL = SessionStore.supportDirectory().appendingPathComponent("desk-samples", isDirectory: true)) {
        self.baseDirectory = baseDirectory
        ensureDirectories()
        reloadSamples()
    }

    var samplesDirectoryURL: URL { baseDirectory }

    var isCalibrated: Bool {
        !sittingSamples.isEmpty || !standingSamples.isEmpty
    }

    var sampleCounts: (sitting: Int, standing: Int) {
        (sittingSamples.count, standingSamples.count)
    }

    func reloadSamples() {
        ensureDirectories()
        sittingSamples = loadSamples(for: .sitting)
        standingSamples = loadSamples(for: .standing)
    }

    /// Save already-captured JPEG data as a new reference photo for `position`.
    @discardableResult
    func saveSample(jpegData: Data, as position: DeskPosition) -> URL? {
        ensureDirectories()
        let dir = directory(for: position)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let filename = "\(position.rawValue)-\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(4)).jpg"
        let url = dir.appendingPathComponent(filename)
        do {
            try jpegData.write(to: url, options: .atomic)
            if let cgImage = Self.cgImage(from: jpegData) {
                let descriptor = Self.extractBackgroundDescriptor(cgImage)
                let sample = Sample(url: url, descriptor: descriptor)
                switch position {
                case .sitting: sittingSamples.append(sample)
                case .standing: standingSamples.append(sample)
                }
            }
            lastDetectedPosition = position
            return url
        } catch {
            return nil
        }
    }

    /// Capture a single frame from the camera and save it directly as a reference sample.
    func captureAndSaveSample(as position: DeskPosition, completion: @escaping (Result<URL, Error>) -> Void) {
        captureFrame { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let (cgImage, jpegData)):
                if let url = self.saveSample(jpegData: jpegData, as: position) {
                    _ = cgImage
                    completion(.success(url))
                } else {
                    completion(.failure(NSError(domain: "DeskPositionDetector", code: 2,
                                                userInfo: [NSLocalizedDescriptionKey: "Could not write sample image to disk."])))
                }
            }
        }
    }

    /// Capture a single frame from the camera and classify the desk position.
    func detect(completion: @escaping (DeskDetectionResult) -> Void) {
        reloadSamples()
        let calibrated = isCalibrated
        captureFrame { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(DeskDetectionResult(
                    position: nil,
                    sittingDistance: nil,
                    standingDistance: nil,
                    jpegData: nil,
                    isCalibrated: calibrated,
                    errorMessage: error.localizedDescription
                ))
            case .success(let (cgImage, jpegData)):
                let classification = self.classify(cgImage: cgImage, jpegData: jpegData)
                if let pos = classification.position {
                    self.lastDetectedPosition = pos
                }
                completion(classification)
            }
        }
    }

    /// Pure deterministic classification of a `CGImage` against loaded samples.
    func classify(cgImage: CGImage, jpegData: Data? = nil) -> DeskDetectionResult {
        let calibrated = isCalibrated
        guard calibrated else {
            return DeskDetectionResult(
                position: nil,
                sittingDistance: nil,
                standingDistance: nil,
                jpegData: jpegData,
                isCalibrated: false,
                errorMessage: nil
            )
        }

        let descriptor = Self.extractBackgroundDescriptor(cgImage)
        let sitDist = sittingSamples.map { Self.distance(descriptor, $0.descriptor) }.min()
        let standDist = standingSamples.map { Self.distance(descriptor, $0.descriptor) }.min()

        let detected: DeskPosition?
        switch (sitDist, standDist) {
        case (.some(let dSit), .some(let dStand)):
            let best = min(dSit, dStand)
            let margin = abs(dSit - dStand)
            if best <= Self.maxMatchDistance && margin >= Self.minClassMargin {
                detected = (dSit < dStand) ? .sitting : .standing
            } else {
                detected = nil
            }
        case (.some(let dSit), .none):
            detected = (dSit <= Self.singleClassMaxDistance) ? .sitting : nil
        case (.none, .some(let dStand)):
            detected = (dStand <= Self.singleClassMaxDistance) ? .standing : nil
        case (.none, .none):
            detected = nil
        }

        return DeskDetectionResult(
            position: detected,
            sittingDistance: sitDist,
            standingDistance: standDist,
            jpegData: jpegData,
            isCalibrated: true,
            errorMessage: nil
        )
    }

    // MARK: - Deterministic Feature Extraction

    /// Extracts a 972-element L2-normalized feature vector from the outer border
    /// of the frame (top 22%, left 22%, right 22%), ignoring the central region
    /// where the user sits or stands.
    static func extractBackgroundDescriptor(_ cgImage: CGImage) -> [Float] {
        let gridW = 32
        let gridH = 18
        var pixels = [UInt8](repeating: 0, count: gridW * gridH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: gridW,
            height: gridH,
            bitsPerComponent: 8,
            bytesPerRow: gridW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return []
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: gridW, height: gridH))

        func isBorder(x: Int, y: Int) -> Bool {
            return y < 4 || x < 7 || x >= (gridW - 7)
        }

        var rawLuma: [Float] = []
        var rawRG: [Float] = []
        var rawBY: [Float] = []
        rawLuma.reserveCapacity(324)
        rawRG.reserveCapacity(324)
        rawBY.reserveCapacity(324)

        for y in 0..<gridH {
            for x in 0..<gridW where isBorder(x: x, y: y) {
                let idx = (y * gridW + x) * 4
                let r = Float(pixels[idx]) / 255.0
                let g = Float(pixels[idx + 1]) / 255.0
                let b = Float(pixels[idx + 2]) / 255.0
                let luma = 0.299 * r + 0.587 * g + 0.114 * b
                rawLuma.append(luma)
                rawRG.append(r - g)
                rawBY.append(0.5 * (r + g) - b)
            }
        }

        let count = Float(max(1, rawLuma.count))
        let meanL = rawLuma.reduce(0, +) / count
        let varL = rawLuma.map { ($0 - meanL) * ($0 - meanL) }.reduce(0, +) / count
        let stdL = max(sqrt(varL), 0.02)
        let normLuma = rawLuma.map { ($0 - meanL) / stdL }

        var features: [Float] = []
        features.reserveCapacity(normLuma.count * 3)
        for i in 0..<normLuma.count {
            features.append(normLuma[i] * 0.6)
            features.append(rawRG[i] * 2.0)
            features.append(rawBY[i] * 2.0)
        }

        let norm = sqrt(features.map { $0 * $0 }.reduce(0, +))
        if norm > 0 {
            features = features.map { $0 / norm }
        }
        return features
    }

    static func distance(_ a: [Float], _ b: [Float]) -> Float {
        guard !a.isEmpty, a.count == b.count else { return .infinity }
        var sum: Float = 0
        for i in 0..<a.count {
            let d = a[i] - b[i]
            sum += d * d
        }
        return sqrt(sum)
    }

    // MARK: - Sample Storage

    private func directory(for position: DeskPosition) -> URL {
        baseDirectory.appendingPathComponent(position.rawValue, isDirectory: true)
    }

    private func ensureDirectories() {
        let fm = FileManager.default
        for pos in DeskPosition.allCases {
            let destDir = directory(for: pos)
            try? fm.createDirectory(at: destDir, withIntermediateDirectories: true)

            let existing = (try? fm.contentsOfDirectory(at: destDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            if existing.isEmpty {
                seedInitialSamplesIfAvailable(for: pos, into: destDir)
            }
        }
    }

    private func seedInitialSamplesIfAvailable(for position: DeskPosition, into destDir: URL) {
        let fm = FileManager.default
        var candidateRoots: [URL] = []
        if let resURL = Bundle.main.resourceURL {
            candidateRoots.append(resURL.appendingPathComponent("desk-samples", isDirectory: true))
        }
        candidateRoots.append(URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("desk-samples", isDirectory: true))

        for root in candidateRoots {
            let srcDir = root.appendingPathComponent(position.rawValue, isDirectory: true)
            guard let files = try? fm.contentsOfDirectory(at: srcDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]),
                  !files.isEmpty else { continue }
            for file in files {
                let target = destDir.appendingPathComponent(file.lastPathComponent)
                try? fm.copyItem(at: file, to: target)
            }
            break
        }
    }

    private func loadSamples(for position: DeskPosition) -> [Sample] {
        let dir = directory(for: position)
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let validExts: Set<String> = ["jpg", "jpeg", "png"]
        return urls
            .filter { validExts.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { url -> Sample? in
                guard let data = try? Data(contentsOf: url),
                      let cgImage = Self.cgImage(from: data) else { return nil }
                let desc = Self.extractBackgroundDescriptor(cgImage)
                guard !desc.isEmpty else { return nil }
                return Sample(url: url, descriptor: desc)
            }
    }

    private static func cgImage(from data: Data) -> CGImage? {
        guard let rep = NSBitmapImageRep(data: data) else { return nil }
        return rep.cgImage
    }

    // MARK: - Camera Capture

    private func captureFrame(completion: @escaping (Result<(CGImage, Data), Error>) -> Void) {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            startGrabber(completion: completion)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if granted {
                        self.startGrabber(completion: completion)
                    } else {
                        completion(.failure(NSError(
                            domain: "DeskPositionDetector",
                            code: 1,
                            userInfo: [NSLocalizedDescriptionKey: "Camera permission was denied."]
                        )))
                    }
                }
            }
        default:
            completion(.failure(NSError(
                domain: "DeskPositionDetector",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Camera access is not authorized in System Settings > Privacy & Security > Camera."]
            )))
        }
    }

    private func startGrabber(completion: @escaping (Result<(CGImage, Data), Error>) -> Void) {
        let grabber = CameraFrameGrabber { [weak self] result in
            DispatchQueue.main.async {
                self?.activeGrabber = nil
                completion(result)
            }
        }
        activeGrabber = grabber
        grabber.start()
    }
}

/// Captures a single video frame after ~0.6s warmup so auto-exposure settles,
/// then immediately stops the camera session so the indicator LED turns off.
private final class CameraFrameGrabber: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "dev.marek.pomodorobar.camera")
    private let startTime = Date()
    private var finished = false
    private var timeoutWorkItem: DispatchWorkItem?
    private let completion: (Result<(CGImage, Data), Error>) -> Void

    init(completion: @escaping (Result<(CGImage, Data), Error>) -> Void) {
        self.completion = completion
        super.init()
    }

    func start() {
        guard let device = Self.selectPhysicalCamera() else {
            finish(.failure(NSError(
                domain: "DeskPositionDetector",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "No physical camera found."]
            )))
            return
        }

        queue.async { [weak self] in
            guard let self else { return }
            do {
                let input = try AVCaptureDeviceInput(device: device)
                self.session.beginConfiguration()
                if self.session.canSetSessionPreset(.photo) {
                    self.session.sessionPreset = .photo
                }
                if self.session.canAddInput(input) {
                    self.session.addInput(input)
                }
                self.output.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                ]
                self.output.alwaysDiscardsLateVideoFrames = true
                self.output.setSampleBufferDelegate(self, queue: self.queue)
                if self.session.canAddOutput(self.output) {
                    self.session.addOutput(self.output)
                }
                self.session.commitConfiguration()
                self.session.startRunning()

                let timeout = DispatchWorkItem { [weak self] in
                    self?.finish(.failure(NSError(
                        domain: "DeskPositionDetector",
                        code: 4,
                        userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for a frame from \(device.localizedName)."]
                    )))
                }
                self.timeoutWorkItem = timeout
                self.queue.asyncAfter(deadline: .now() + 4.0, execute: timeout)
            } catch {
                self.finish(.failure(error))
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard !finished, Date().timeIntervalSince(startTime) >= 0.6 else { return }
        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let ciImage = CIImage(cvPixelBuffer: imageBuffer)
        let context = CIContext()
        guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent) else { return }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { return }

        finish(.success((cgImage, jpeg)))
    }

    private func finish(_ result: Result<(CGImage, Data), Error>) {
        guard !finished else { return }
        finished = true
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        if session.isRunning {
            session.stopRunning()
        }
        completion(result)
    }

    /// Selects a physical camera, filtering out virtual cameras (OBS, Elgato Virtual, etc.)
    /// and preferring an external USB webcam (like Elgato Facecam) over the built-in camera.
    private static func selectPhysicalCamera() -> AVCaptureDevice? {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external, .builtInWideAngleCamera],
            mediaType: .video,
            position: .unspecified
        )
        let physical = discovery.devices.filter { device in
            !device.localizedName.localizedCaseInsensitiveContains("virtual")
        }
        if let external = physical.first(where: { $0.deviceType == .external }) {
            return external
        }
        if let firstPhysical = physical.first {
            return firstPhysical
        }
        return AVCaptureDevice.default(for: .video)
    }
}
