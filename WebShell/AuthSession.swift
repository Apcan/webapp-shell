import AuthenticationServices
import UIKit
import WebKit

/// Pocket ID 通行证登录桥接：拦截授权请求，改写回调为 webshell://callback，
/// 用 ASWebAuthenticationSession（系统 sheet，通行证可用）完成登录，
/// 拿到授权码后拼到 TinyAuth 的 pocketidshell provider 回调地址在 WKWebView 里加载。
/// 前提：TinyAuth 已登记 pocketidshell provider（回调 webshell://callback），
/// Pocket ID 客户端白名单已加 webshell://callback。
final class AuthSessionHandler: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = AuthSessionHandler()
    private var session: ASWebAuthenticationSession?
    var authHosts: Set<String> = []

    /// 返回 true 表示已接管这次导航
    func handleIfAuthRequest(url: URL, webView: WKWebView) -> Bool {
        guard let host = url.host, authHosts.contains(host),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems,
              let redirect = items.first(where: { $0.name == "redirect_uri" })?.value,
              let originalRedirect = URL(string: redirect) else {
            return false
        }
        components.queryItems = items.map {
            $0.name == "redirect_uri"
                ? URLQueryItem(name: "redirect_uri", value: "webshell://callback")
                : $0
        }
        guard let authURL = components.url else { return false }

        let session = ASWebAuthenticationSession(url: authURL, callbackURLScheme: "webshell") { [weak self] callbackURL, _ in
            self?.session = nil
            guard let callbackURL,
                  let cb = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
                  var target = URLComponents(url: originalRedirect, resolvingAgainstBaseURL: false) else {
                return
            }
            // 发起已是 pocketidshell 时原回调就是 webshell://callback，
            // 目标改拼 TinyAuth 的 pocketidshell 回调地址（host 取当前登录页域名）。
            if target.scheme == "webshell", let loginHost = webView.url?.host {
                target.scheme = "https"
                target.host = loginHost
                target.path = "/api/oauth/callback/pocketidshell"
            } else if target.path.contains("/api/oauth/callback/") {
                target.path = target.path
                    .split(separator: "/").dropLast().joined(separator: "/")
                target.path = "/" + target.path + "/pocketidshell"
            }
            var query = target.queryItems ?? []
            query.append(contentsOf: cb.queryItems ?? [])
            target.queryItems = query
            if let final = target.url {
                DispatchQueue.main.async {
                    webView.load(URLRequest(url: final))
                }
            }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        self.session = session
        session.start()
        return true
    }

    /// 设备登录批准页：用系统 sheet 打开（通行证可用、共享 Safari 会话），
    /// 批准后用户点取消关闭 sheet，壳内等待页轮询自动完成登录。
    func openDeviceApproval(url: URL) {
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "webshell") { [weak self] _, _ in
            self?.session = nil
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        self.session = session
        session.start()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow } ?? ASPresentationAnchor()
    }
}
