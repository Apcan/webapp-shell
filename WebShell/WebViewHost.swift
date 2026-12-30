import SwiftUI
import UIKit
import WebKit

/// 把保活池里的 WKWebView 装进 SwiftUI，负责进度、失败、下拉刷新。
struct WebViewHost: UIViewRepresentable {
    @EnvironmentObject private var store: ShellStore
    let app: WebApp

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store)
    }

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .systemBackground
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        let webView = store.pool.webView(for: app, limit: store.keepAliveLimit)
        if webView.superview !== container {
            container.subviews.forEach { $0.removeFromSuperview() }
            webView.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(webView)
            NSLayoutConstraint.activate([
                webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                webView.topAnchor.constraint(equalTo: container.topAnchor),
                webView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
            context.coordinator.attach(to: webView, appId: app.id)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let store: ShellStore
        private var progressObservation: NSKeyValueObservation?
        private var urlObservation: NSKeyValueObservation?
        private weak var currentWebView: WKWebView?
        private var currentAppId: String?
        private let refreshControl = UIRefreshControl()
        private var handledDeviceLoginURLs: Set<String> = []
        private var pollingDeviceLoginURLs: Set<String> = []

        init(store: ShellStore) {
            self.store = store
            super.init()
            refreshControl.addTarget(self, action: #selector(pullToRefresh), for: .valueChanged)
        }

        func attach(to webView: WKWebView, appId: String) {
            if let old = currentWebView, old !== webView {
                old.navigationDelegate = nil
                old.scrollView.refreshControl = nil
            }
            currentWebView = webView
            currentAppId = appId
            webView.navigationDelegate = self
            webView.scrollView.refreshControl = refreshControl
            urlObservation?.invalidate()
            urlObservation = webView.observe(\.url, options: [.new]) { [weak self] webView, _ in
                // SPA 前端路由跳转不触发 didFinish，靠 URL 变化捕获设备登录页
                self?.handleDeviceLoginPage(webView)
            }
            progressObservation?.invalidate()
            progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] webView, _ in
                Task { @MainActor [weak self] in
                    self?.store.progress = webView.estimatedProgress
                }
            }
        }

        @objc private func pullToRefresh() {
            currentWebView?.reload()
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            Task { @MainActor [store] in store.loadError = nil }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            refreshControl.endRefreshing()
            Task { @MainActor [store] in
                store.progress = 0
                store.loadError = nil
                webView.evaluateJavaScript("var m=document.querySelector('meta[name=theme-color]'); m ? m.content : ''") { result, _ in
                    Task { @MainActor [store] in
                        store.topBarColorHex = (result as? String).flatMap { $0.isEmpty ? nil : $0 }
                    }
                }
                store.injectDebugConsoleIfEnabled(into: webView)
            }
            handleDeviceLoginPage(webView)
        }

        /// Pocket ID「其他设备登录」页：提取页面上的设备码复制到剪贴板，
        /// 用系统 sheet 打开 /device?user_code= 批准页（通行证可用、共享 Safari 会话），
        /// 批准后本页轮询会自动完成登录，会话落在壳里。
        /// SPA 渲染慢，轮询提取最多 30 秒。
        private func handleDeviceLoginPage(_ webView: WKWebView, attempt: Int = 0) {
            guard let url = webView.url,
                  url.path.contains("/login/alternative/device"),
                  !handledDeviceLoginURLs.contains(url.absoluteString),
                  attempt > 0 || !pollingDeviceLoginURLs.contains(url.absoluteString),
                  let host = url.host else { return }
            pollingDeviceLoginURLs.insert(url.absoluteString)
            let script = """
            (function() {
              var text = (document.body ? document.body.innerText : '').replace(/\\s+/g, '');
              var m = text.match(/[A-Z0-9]{4}-[A-Z0-9]{4}/);
              return m ? m[0] : '';
            })()
            """
            webView.evaluateJavaScript(script) { [weak self, weak webView] result, _ in
                guard let self else { return }
                if let code = result as? String, !code.isEmpty {
                    self.handledDeviceLoginURLs.insert(url.absoluteString)
                    UIPasteboard.general.string = code
                    if let deviceURL = URL(string: "https://\(host)/device?user_code=\(code)") {
                        AuthSessionHandler.shared.openDeviceApproval(url: deviceURL)
                    }
                } else if attempt >= 30 {
                    self.pollingDeviceLoginURLs.remove(url.absoluteString)
                } else if let webView {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        self.handleDeviceLoginPage(webView, attempt: attempt + 1)
                    }
                }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handleFailure(error)
        }

        func webView(_ webView: WKWebView,
                     didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            handleFailure(error)
        }

        private func handleFailure(_ error: Error) {
            refreshControl.endRefreshing()
            let nsError = error as NSError
            // 主动取消（切线路/重试）不算失败
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return
            }
            let failing = nsError.userInfo[NSURLErrorFailingURLStringErrorKey] as? String ?? ""
            let message = "\(error.localizedDescription)\n\(nsError.domain) \(nsError.code)\(failing.isEmpty ? "" : "\n\(failing)")"
            Task { @MainActor [store] in
                store.progress = 0
                store.loadError = message
            }
        }

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // 非 http(s) 链接（tel:、其它 App 的 scheme）交给系统打开
            if let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme != "http" && scheme != "https" && scheme != "about" {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            if let url = navigationAction.request.url,
               AuthSessionHandler.shared.handleIfAuthRequest(url: url, webView: webView) {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
