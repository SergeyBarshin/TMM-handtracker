//
//  ViewController.swift
//  HandTracker
//
//  Created by Sergey on 11.05.2026.
//

import UIKit
import AVFoundation
import Vision

class ViewController: UIViewController {

    // MARK: - Properties
    private var captureSession: AVCaptureSession!
    private var previewLayer: AVCaptureVideoPreviewLayer!
    private var overlayLayer: CALayer!

    private let handPoseRequest: VNDetectHumanHandPoseRequest = {
        let r = VNDetectHumanHandPoseRequest()
        r.maximumHandCount = 2
        return r
    }()

    // MARK: - Lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        setupCamera()
        setupOverlay()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer.frame = view.bounds
        overlayLayer.frame = view.bounds
    }

    // MARK: - Setup

    private func setupCamera() {
        captureSession = AVCaptureSession()
        captureSession.sessionPreset = .hd1280x720

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera,
                                                    for: .video,
                                                    position: .front),
              let input = try? AVCaptureDeviceInput(device: device) else {
            print("Камера недоступна")
            return
        }

        captureSession.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String:
                                    kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: DispatchQueue(label: "cameraQueue"))
        captureSession.addOutput(output)

        if let connection = output.connection(with: .video) {
            connection.videoOrientation = .portrait
            connection.isVideoMirrored = true
        }

        previewLayer = AVCaptureVideoPreviewLayer(session: captureSession)
        previewLayer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(previewLayer)

        DispatchQueue.global(qos: .userInitiated).async {
            self.captureSession.startRunning()
        }
    }

    private func setupOverlay() {
        overlayLayer = CALayer()
        overlayLayer.frame = view.bounds
        view.layer.addSublayer(overlayLayer)
    }

    // MARK: - Drawing

    /// Vision даёт координаты в системе CoreImage (origin снизу-слева, Y вверх)
    /// Конвертируем в UIKit (origin сверху-слева, Y вниз)
    private func convert(_ point: CGPoint, to size: CGSize) -> CGPoint {
        return CGPoint(x: point.x * size.width,
                       y: (1 - point.y) * size.height)
    }

    private func drawHands(_ observations: [VNHumanHandPoseObservation]) {
        overlayLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        let size = overlayLayer.bounds.size

        // Группы пальцев: (jointNames, цвет)
        let fingers: [([VNHumanHandPoseObservation.JointName], UIColor)] = [
            ([.thumbCMC, .thumbMP, .thumbIP, .thumbTip], .systemRed),
            ([.indexMCP, .indexPIP, .indexDIP, .indexTip], .systemOrange),
            ([.middleMCP, .middlePIP, .middleDIP, .middleTip], .systemYellow),
            ([.ringMCP,  .ringPIP,  .ringDIP,  .ringTip],  .systemGreen),
            ([.littleMCP,.littlePIP,.littleDIP,.littleTip], .systemCyan)
        ]

        // Запястье → основания пальцев
        let palmJoints: [VNHumanHandPoseObservation.JointName] = [
            .wrist, .thumbCMC, .indexMCP, .middleMCP, .ringMCP, .littleMCP
        ]

        for obs in observations {
            guard let recognizedPoints = try? obs.recognizedPoints(.all) else { continue }

            // Фильтруем только точки с достаточной уверенностью
            let pts = recognizedPoints.filter { $0.value.confidence > 0.3 }

            // --- Рисуем ладонь ---
            let palmPath = UIBezierPath()
            var palmPts = palmJoints.compactMap { pts[$0].map { convert($0.location, to: size) } }

            if !palmPts.isEmpty {
                palmPath.move(to: palmPts[0])
                palmPts.dropFirst().forEach { palmPath.addLine(to: $0) }
                palmPath.close()

                let palmLayer = CAShapeLayer()
                palmLayer.path = palmPath.cgPath
                palmLayer.strokeColor = UIColor.white.withAlphaComponent(0.5).cgColor
                palmLayer.fillColor = UIColor.white.withAlphaComponent(0.05).cgColor
                palmLayer.lineWidth = 1.5
                overlayLayer.addSublayer(palmLayer)
            }

            // --- Рисуем пальцы ---
            for (joints, color) in fingers {
                let fingerPts = joints.compactMap { pts[$0].map { convert($0.location, to: size) } }
                guard fingerPts.count >= 2 else { continue }

                // Линии пальца
                let fingerPath = UIBezierPath()
                fingerPath.move(to: fingerPts[0])
                fingerPts.dropFirst().forEach { fingerPath.addLine(to: $0) }

                let lineLayer = CAShapeLayer()
                lineLayer.path = fingerPath.cgPath
                lineLayer.strokeColor = color.withAlphaComponent(0.9).cgColor
                lineLayer.fillColor = UIColor.clear.cgColor
                lineLayer.lineWidth = 3
                lineLayer.lineCap = .round
                lineLayer.lineJoin = .round
                overlayLayer.addSublayer(lineLayer)

                // Точки суставов
                for pt in fingerPts {
                    let dot = CAShapeLayer()
                    dot.path = UIBezierPath(ovalIn: CGRect(x: pt.x-5, y: pt.y-5,
                                                           width: 10, height: 10)).cgPath
                    dot.fillColor = color.cgColor
                    dot.strokeColor = UIColor.white.cgColor
                    dot.lineWidth = 1
                    overlayLayer.addSublayer(dot)
                }
            }

            // --- Запястье ---
            if let wristPt = pts[.wrist].map({ convert($0.location, to: size) }) {
                let dot = CAShapeLayer()
                dot.path = UIBezierPath(ovalIn: CGRect(x: wristPt.x-7, y: wristPt.y-7,
                                                       width: 14, height: 14)).cgPath
                dot.fillColor = UIColor.white.cgColor
                overlayLayer.addSublayer(dot)
            }
        }
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

extension ViewController: AVCaptureVideoDataOutputSampleBufferDelegate {

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer,
                                            orientation: .up,
                                            options: [:])
        do {
            try handler.perform([handPoseRequest])
            let results = handPoseRequest.results ?? []
            DispatchQueue.main.async {
                self.drawHands(results)
            }
        } catch {
            print("Vision error: \(error)")
        }
    }
}
