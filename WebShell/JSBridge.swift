import AVFoundation
import CoreLocation
import Foundation
import LocalAuthentication
import UIKit
import WebKit

/// 网页侧 window.Shell.xxx，Promise 风格。用法见 README。
final class JSBridge: NSObject, WKScriptMessageHandler {
    weak var webView: WKWebView?
    private var locationHelper: LocationHelper?

    static let injectedScript = """
    (function() {
      if (window.Shell) return;
      var seq = 0;
      var pending = {};
      window.__shellResolve = function(id, ok, payload) {
        var p = pending[id];
        if (!p) return;
        delete pending[id];
        if (ok) { p.resolve(payload); }
        else { p.reject(new Error((payload && payload.message) || 'shell error')); }
      };
      function call(method, params) {
        return new Promise(function(resolve, reject) {
          var id = ++seq;
          pending[id] = { resolve: resolve, reject: reject };
          window.webkit.messageHandlers.shell.postMessage({ id: id, method: method, params: params || {} });
        });
      }
      window.Shell = {
        scanQR: function() { return call('scanQR'); },
        authenticate: function(reason) { return call('authenticate', { reason: reason || '' }); },
        getLocation: function() { return call('getLocation'); },
        vibrate: function(type) { return call('vibrate', { type: type || 'medium' }); },
        clipboard: {
          read: function() { return call('clipboardRead'); },
          write: function(text) { return call('clipboardWrite', { text: text || '' }); }
        },
        share: function(data) { return call('share', data || {}); },
        openExternal: function(url) { return call('openExternal', { url: url || '' }); },
        deviceInfo: function() { return call('deviceInfo'); }
      };
    })();
    """

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let id = (body["id"] as? NSNumber)?.intValue,
              let method = body["method"] as? String else { return }
        let params = body["params"] as? [String: Any] ?? [:]
        Task { @MainActor in
            do {
                let result = try await self.handle(method: method, params: params)
                self.resolve(id: id, ok: true, payload: result)
            } catch {
                self.resolve(id: id, ok: false, payload: ["message": error.localizedDescription])
            }
        }
    }

    @MainActor
    private func handle(method: String, params: [String: Any]) async throws -> [String: Any] {
        switch method {
        case "scanQR":
            let text = try await Scanner.present()
            return ["text": text]
        case "authenticate":
            let reason = params["reason"] as? String ?? ""
            let ok = await Biometrics.authenticate(reason: reason.isEmpty ? "验证身份" : reason)
            if !ok { throw BridgeError.message("认证未通过") }
            return ["ok": true]
        case "getLocation":
            let helper = LocationHelper()
            locationHelper = helper
            let location = try await helper.requestLocation()
            locationHelper = nil
            return [
                "latitude": location.coordinate.latitude,
                "longitude": location.coordinate.longitude,
                "accuracy": location.horizontalAccuracy
            ]
        case "vibrate":
            let type = params["type"] as? String ?? "medium"
            switch type {
            case "success":
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case "warning":
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            case "error":
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            case "light":
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            case "heavy":
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            default:
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
            return ["ok": true]
        case "clipboardRead":
            return ["text": UIPasteboard.general.string ?? ""]
        case "clipboardWrite":
            UIPasteboard.general.string = params["text"] as? String ?? ""
            return ["ok": true]
        case "share":
            var items: [Any] = []
            if let text = params["text"] as? String, !text.isEmpty { items.append(text) }
            if let urlString = params["url"] as? String, let url = URL(string: urlString) {
                items.append(url)
            }
            guard !items.isEmpty else { throw BridgeError.message("没有可分享的内容") }
            guard let presenter = UIViewController.topMost() else {
                throw BridgeError.message("无法打开分享面板")
            }
            let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
            if let popover = controller.popoverPresentationController {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(x: presenter.view.bounds.midX,
                                            y: presenter.view.bounds.midY,
                                            width: 1, height: 1)
            }
            presenter.present(controller, animated: true)
            return ["ok": true]
        case "openExternal":
            guard let urlString = params["url"] as? String,
                  let url = URL(string: urlString) else {
                throw BridgeError.message("URL 无效")
            }
            let opened = await UIApplication.shared.open(url)
            if !opened { throw BridgeError.message("无法打开该链接") }
            return ["ok": true]
        case "deviceInfo":
            let device = UIDevice.current
            return [
                "model": device.model,
                "systemName": device.systemName,
                "systemVersion": device.systemVersion,
                "appVersion": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
                "bundleId": Bundle.main.bundleIdentifier ?? ""
            ]
        default:
            throw BridgeError.message("未知方法：\(method)")
        }
    }

    @MainActor
    private func resolve(id: Int, ok: Bool, payload: [String: Any]) {
        guard let webView,
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.__shellResolve(\(id), \(ok), \(json))")
    }
}

enum BridgeError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

enum Biometrics {
    /// Face ID / Touch ID，失败可回退设备密码
    @MainActor
    static func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return false
        }
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }
}

extension UIViewController {
    @MainActor
    static func topMost() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
        var controller = window?.rootViewController
        while let presented = controller?.presentedViewController {
            controller = presented
        }
        return controller
    }
}

// MARK: - 定位

final class LocationHelper: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation, Error>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    @MainActor
    func requestLocation() async throws -> CLLocation {
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            switch manager.authorizationStatus {
            case .notDetermined:
                // 等用户授权后再真正请求，见 locationManagerDidChangeAuthorization
                manager.requestWhenInUseAuthorization()
            case .authorizedWhenInUse, .authorizedAlways:
                manager.requestLocation()
            default:
                self.continuation = nil
                continuation.resume(throwing: BridgeError.message("定位权限未授权"))
            }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard continuation != nil else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            manager.requestLocation()
        case .denied, .restricted:
            continuation?.resume(throwing: BridgeError.message("定位权限未授权"))
            continuation = nil
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        continuation?.resume(returning: location)
        continuation = nil
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

// MARK: - 扫码

enum Scanner {
    @MainActor
    static func present() async throws -> String {
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        guard granted else {
            throw BridgeError.message("相机权限未授权")
        }
        guard let presenter = UIViewController.topMost() else {
            throw BridgeError.message("无法打开扫码界面")
        }
        return try await withCheckedThrowingContinuation { continuation in
            let controller = ScannerViewController()
            controller.completion = { result in
                continuation.resume(with: result)
            }
            let navigation = UINavigationController(rootViewController: controller)
            presenter.present(navigation, animated: true)
        }
    }
}

final class ScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var completion: ((Result<String, Error>) -> Void)?
    private let session = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var finished = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        title = "扫码"
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .cancel, target: self, action: #selector(cancelTapped))
        setupSession()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !session.isRunning {
            DispatchQueue.global(qos: .userInitiated).async { [session] in
                session.startRunning()
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if session.isRunning {
            session.stopRunning()
        }
    }

    private func setupSession() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            finish(.failure(BridgeError.message("相机不可用")))
            return
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            finish(.failure(BridgeError.message("相机不可用")))
            return
        }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr, .ean13, .ean8, .code128, .code39]
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview)
        previewLayer = preview
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = object.stringValue else { return }
        finish(.success(value))
    }

    @objc private func cancelTapped() {
        finish(.failure(BridgeError.message("已取消扫码")))
    }

    private func finish(_ result: Result<String, Error>) {
        guard !finished else { return }
        finished = true
        dismiss(animated: true) { [completion] in
            completion?(result)
        }
    }
}
