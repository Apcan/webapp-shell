import Foundation
import WebKit

/// 每个应用一个独立 WKWebView 保活，超过上限按 LRU 释放最久未用的。
@MainActor
final class WebViewPool {
    private var webViews: [String: WKWebView] = [:]
    private var bridges: [String: JSBridge] = [:]
    private var loadedRoute: [String: Route] = [:]
    private var lru: [String] = []   // 末尾是最近使用的

    func webView(for app: WebApp, limit: Int) -> WKWebView {
        if let existing = webViews[app.id] {
            touch(app.id)
            return existing
        }
        let bridge = JSBridge()
        let controller = WKUserContentController()
        controller.add(bridge, name: "shell")
        controller.addUserScript(WKUserScript(
            source: JSBridge.injectedScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        // TinyAuth 登录页自动跳转按 pocketid 发起，壳里改走 pocketidshell provider，
        // 使 OAuth session cookie / state / 回调 / 换 token 全程同一 provider。
        controller.addUserScript(WKUserScript(
            source: """
            (function(){
              console.log('[WebShell] oauth rewrite installed on ' + location.href);
              var origFetch = window.fetch;
              window.fetch = function(input, init){
                try {
                  var url = (typeof input === 'string') ? input : input.url;
                  if (url && (url.endsWith('/api/oauth/url/pocketid') || url.indexOf('/api/oauth/url/pocketid?') !== -1)) {
                    var rewritten = url.replace('/api/oauth/url/pocketid', '/api/oauth/url/pocketidshell');
                    console.log('[WebShell] fetch rewrite: ' + url + ' -> ' + rewritten);
                    input = (typeof input === 'string') ? rewritten : new Request(rewritten, input);
                  }
                } catch(e) {}
                return origFetch.call(this, input, init);
              };
              var origOpen = XMLHttpRequest.prototype.open;
              XMLHttpRequest.prototype.open = function(method, url){
                try {
                  if (typeof url === 'string' && (url.endsWith('/api/oauth/url/pocketid') || url.indexOf('/api/oauth/url/pocketid?') !== -1)) {
                    var rewritten = url.replace('/api/oauth/url/pocketid', '/api/oauth/url/pocketidshell');
                    console.log('[WebShell] xhr rewrite: ' + url + ' -> ' + rewritten);
                    arguments[1] = rewritten;
                  }
                } catch(e) {}
                return origOpen.apply(this, arguments);
              };
            })();
            """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        let config = WKWebViewConfiguration()
        config.userContentController = controller
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        bridge.webView = webView

        webViews[app.id] = webView
        bridges[app.id] = bridge
        touch(app.id)
        trim(limit: limit, keeping: app.id)
        return webView
    }

    func existingWebView(for appId: String) -> WKWebView? {
        webViews[appId]
    }

    func loadedRoute(for appId: String) -> Route? {
        loadedRoute[appId]
    }

    /// 首次打开或线路变化时才加载，避免切回来刷新页面
    func loadIfNeeded(app: WebApp, url: URL, route: Route, limit: Int) {
        let webView = webView(for: app, limit: limit)
        if webView.url == nil || loadedRoute[app.id] != route {
            loadedRoute[app.id] = route
            webView.load(URLRequest(url: url))
        }
    }

    func forceLoad(app: WebApp, url: URL, route: Route, limit: Int) {
        let webView = webView(for: app, limit: limit)
        loadedRoute[app.id] = route
        webView.load(URLRequest(url: url))
    }

    /// 线路切换：保留当前路径/查询，换到新线路的 scheme+host+port
    func switchRoute(app: WebApp, baseURL: URL, route: Route) {
        guard let webView = webViews[app.id] else { return }
        loadedRoute[app.id] = route
        var target = baseURL
        if let current = webView.url,
           var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) {
            components.path = current.path
            components.query = current.query
            if let merged = components.url {
                target = merged
            }
        }
        webView.load(URLRequest(url: target))
    }

    func trim(limit: Int, keeping keepId: String?) {
        let effectiveLimit = max(limit, 1)
        while webViews.count > effectiveLimit {
            guard let victim = lru.first(where: { $0 != keepId }) else { break }
            release(victim)
        }
    }

    func removeAll() {
        for id in Array(webViews.keys) {
            release(id)
        }
    }

    private func release(_ appId: String) {
        if let webView = webViews[appId] {
            webView.stopLoading()
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "shell")
            webView.removeFromSuperview()
        }
        webViews[appId] = nil
        bridges[appId] = nil
        loadedRoute[appId] = nil
        lru.removeAll { $0 == appId }
    }

    private func touch(_ appId: String) {
        lru.removeAll { $0 == appId }
        lru.append(appId)
    }
}
