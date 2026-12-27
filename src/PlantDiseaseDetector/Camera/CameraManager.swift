import AVFoundation
import UIKit
import Combine

// MARK: - 相机管理器

class CameraManager: NSObject, ObservableObject {

    // MARK: Published
    @Published var capturedImage: UIImage?
    @Published var permissionStatus: PermissionStatus = .unknown
    @Published var isTorchOn = false

    enum PermissionStatus {
        case unknown, authorized, denied
    }

    // MARK: AVFoundation
    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let sessionQueue = DispatchQueue(label: "com.plantdisease.camera")
    private var currentDevice: AVCaptureDevice?

    // MARK: Setup

    func requestPermissionAndSetup() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            DispatchQueue.main.async { self.permissionStatus = .authorized }
            setupSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    self?.permissionStatus = granted ? .authorized : .denied
                }
                if granted { self?.setupSession() }
            }
        default:
            DispatchQueue.main.async { self.permissionStatus = .denied }
        }
    }

    private func setupSession() {
        sessionQueue.async { [weak self] in
            guard let self else { return }

            self.session.beginConfiguration()
            self.session.sessionPreset = .photo

            // 后置主摄
            guard let device = AVCaptureDevice.default(
                .builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: device) else {
                self.session.commitConfiguration()
                return
            }

            self.currentDevice = device

            if self.session.canAddInput(input) {
                self.session.addInput(input)
            }
            if self.session.canAddOutput(self.photoOutput) {
                self.session.addOutput(self.photoOutput)
                if #available(iOS 16.0, *) {
                    self.photoOutput.maxPhotoDimensions = .init(width: 4032, height: 3024)
                }
            }

            self.session.commitConfiguration()
            self.session.startRunning()
        }
    }

    // MARK: 拍照

    func capturePhoto() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let settings = AVCapturePhotoSettings()
            settings.flashMode = .auto
            if self.photoOutput.availablePhotoCodecTypes.contains(.hevc) {
                // 使用 HEVC 减小文件体积，不影响推理质量
            }
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    // MARK: 补光灯

    func toggleTorch() {
        guard let device = currentDevice, device.hasTorch else { return }
        try? device.lockForConfiguration()
        isTorchOn ? device.torchMode = .off : (try? device.setTorchModeOn(level: 0.7))
        device.unlockForConfiguration()
        DispatchQueue.main.async { self.isTorchOn.toggle() }
    }

    // MARK: 重置（重新拍照）

    func reset() {
        DispatchQueue.main.async { self.capturedImage = nil }
        sessionQueue.async {
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    func stopSession() {
        sessionQueue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }
}

// MARK: - AVCapturePhotoCaptureDelegate

extension CameraManager: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        guard error == nil,
              let data = photo.fileDataRepresentation(),
              let image = UIImage(data: data) else { return }

        // 修正方向
        let oriented = image.fixedOrientation()
        DispatchQueue.main.async {
            self.capturedImage = oriented
        }
        stopSession()
    }
}

// MARK: - UIImage 方向修正

private extension UIImage {
    func fixedOrientation() -> UIImage {
        guard imageOrientation != .up else { return self }
        UIGraphicsBeginImageContextWithOptions(size, false, scale)
        draw(in: CGRect(origin: .zero, size: size))
        let result = UIGraphicsGetImageFromCurrentImageContext() ?? self
        UIGraphicsEndImageContext()
        return result
    }
}
