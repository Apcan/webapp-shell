import UIKit
import Foundation
import Network
import WebKit

@MainActor
final class ShellStore: ObservableObject {
    // MARK: - 配置与状态
    @Published var config: ShellConfig? {
        didSet { AuthSessionHandler.shared.authHosts = Set(config?.authHosts ?? []) }
    }
    @Published var routes: [String: RouteState] = [:]
    @Published var currentAppId: String?
    @Published var lockedAppId: String?          // 等待 Face ID 解锁的应用
    @Published var progress: Double = 0
    @Published var loadError: String?
    @Published var topBarColorHex: String?
    @Published var configMessage: String?        // 配置刷新结果提示
    @Published var isRefreshingConfig = false

    // MARK: - 设置（持久化）
    @Published var configURLString: String {
        didSet { defaults.set(configURLString, forKey: Keys.configURL) }
    }
    @Published var launchBehavior: LaunchBehavior {
        didSet { defaults.set(launchBehavior.rawValue, forKey: Keys.launchBehavior) }
    }
    @Published var keepAliveLimit: Int {
        didSet {
            defaults.set(keepAliveLimit, forKey: Keys.keepAlive)
            pool.trim(limit: keepAliveLimit, keeping: currentAppId)
        }
    }
    @Published var floatingButtonEnabled: Bool {
        didSet { defaults.set(floatingButtonEnabled, forKey: Keys.floating) }
    }
    @Published var autoSwitchRoute: Bool {
        didSet { defaults.set(autoSwitchRoute, forKey: Keys.autoSwitch) }
    }

    let pool = WebViewPool()
    private let defaults = UserDefaults.standard
    private var unlockedAppIds: Set<String> = []
    private let monitor = NWPathMonitor()
    private var probeTask: Task<Void, Never>?
    private var started = false

    private enum Keys {
        static let configURL = "configURL"
        static let launchBehavior = "launchBehavior"
        static let keepAlive = "keepAliveLimit"
        static let floating = "floatingButtonEnabled"
        static let autoSwitch = "autoSwitchRoute"
        static let cachedConfig = "cachedConfigJSON"
        static let lastAppId = "lastAppId"
    }

    init() {
        configURLString = defaults.string(forKey: Keys.configURL) ?? ""
        launchBehavior = LaunchBehavior(rawValue: defaults.string(forKey: Keys.launchBehavior) ?? "") ?? .lastApp
        let savedKeepAlive = defaults.integer(forKey: Keys.keepAlive)
        keepAliveLimit = savedKeepAlive > 0 ? savedKeepAlive : 3
        floatingButtonEnabled = defaults.object(forKey: Keys.floating) as? Bool ?? true
        autoSwitchRoute = defaults.object(forKey: Keys.autoSwitch) as? Bool ?? true
        if let data = defaults.data(forKey: Keys.cachedConfig),
           let cached = try? JSONDecoder().decode(ShellConfig.self, from: data) {
            config = cached
        }
    }

    var apps: [WebApp] {
        (config?.apps ?? []).sorted { ($0.order ?? 0) < ($1.order ?? 0) }
    }

    var currentApp: WebApp? {
        apps.first { $0.id == currentAppId }
    }

    func app(withId id: String?) -> WebApp? {
        guard let id else { return nil }
        return apps.first { $0.id == id }
    }

    // MARK: - 启动

    func start() {
        guard !started else { return }
        started = true
        selectInitialApp()
        startNetworkMonitor()
        Task {
            if !configURLString.isEmpty {
                await refreshConfig(silent: true)   // 内部会探测
            } else {
                await probeAll()
            }
            // 配置刷新后若还没选中的应用（首次使用），再选一次
            if currentAppId == nil && lockedAppId == nil {
                selectInitialApp()
            }
        }
    }

    private func selectInitialApp() {
        guard !apps.isEmpty else { return }
        switch launchBehavior {
        case .lastApp:
            if let last = app(withId: defaults.string(forKey: Keys.lastAppId)) {
                select(last)
            } else if let def = app(withId: config?.defaultAppId) ?? apps.first {
                select(def)
            }
        case .defaultApp:
            if let def = app(withId: config?.defaultAppId) ?? apps.first {
                select(def)
            }
        case .launcher:
            break
        }
    }

    // MARK: - 应用切换

    func select(_ app: WebApp) {
        if app.needsAuth && !unlockedAppIds.contains(app.id) {
            lockedAppId = app.id
            currentAppId = nil
            Task { await unlock(app) }
            return
        }
        show(app)
    }

    func unlock(_ app: WebApp) async {
        let ok = await Biometrics.authenticate(reason: "解锁「\(app.name)」")
        if ok {
            unlockedAppIds.insert(app.id)
            if lockedAppId == app.id { lockedAppId = nil }
            show(app)
        }
    }

    private func show(_ app: WebApp) {
        lockedAppId = nil
        loadError = nil
        currentAppId = app.id
        defaults.set(app.id, forKey: Keys.lastAppId)
        let route = routes[app.id]?.route ?? .none
        if let url = app.url(for: route) {
            pool.loadIfNeeded(app: app, url: url, route: route, limit: keepAliveLimit)
        }
    }

    func backToLauncher() {
        currentAppId = nil
        lockedAppId = nil
        loadError = nil
    }

    // MARK: - 配置刷新

    func refreshConfig(silent: Bool = false) async {
        let trimmed = configURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme == "http" || url.scheme == "https" else {
            if !silent { configMessage = "配置地址无效，请填写完整的 http/https 地址" }
            return
        }
        isRefreshingConfig = true
        defer { isRefreshingConfig = false }
        do {
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 10
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }
            let decoded = try JSONDecoder().decode(ShellConfig.self, from: data)
            config = decoded
            defaults.set(data, forKey: Keys.cachedConfig)
            if !silent {
                configMessage = "配置已更新，共 \(decoded.apps.count) 个应用"
            }
            // 当前应用被配置删掉时回列表
            if let current = currentAppId, app(withId: current) == nil {
                backToLauncher()
            }
            await probeAll()
        } catch {
            // 失败保留缓存配置
            if !silent {
                configMessage = config == nil
                    ? "拉取配置失败：\(error.localizedDescription)"
                    : "拉取配置失败，已保留上次缓存：\(error.localizedDescription)"
            }
            await probeAll()
        }
    }

    // MARK: - 内外网探测

    func probeAll() async {
        probeTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            let list = self.apps
            for app in list {
                var state = self.routes[app.id] ?? RouteState()
                state.probing = true
                self.routes[app.id] = state
            }
            await withTaskGroup(of: (String, RouteState).self) { group in
                for app in list {
                    group.addTask {
                        (app.id, await RouteProber.probe(app: app))
                    }
                }
                for await (id, state) in group {
                    if Task.isCancelled { return }
                    let old = self.routes[id]?.route
                    self.routes[id] = state
                    self.handleRouteChange(appId: id, old: old, new: state.route)
                }
            }
        }
        probeTask = task
        await task.value
    }

    private func handleRouteChange(appId: String, old: Route?, new: Route) {
        guard autoSwitchRoute, new != .none else { return }
        guard appId == currentAppId, let app = app(withId: appId),
              let base = app.url(for: new) else { return }
        // 当前页面实际加载的线路与探测结果不一致才切换（含首次探测）
        guard let loaded = pool.loadedRoute(for: appId), loaded != new else { return }
        // 网络环境变了（回家/出门）：把当前页面换到新线路的同路径地址
        pool.switchRoute(app: app, baseURL: base, route: new)
    }

    private func startNetworkMonitor() {
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // 防抖：等网络稳定 1 秒再重探
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                await self.probeAll()
            }
        }
        monitor.start(queue: DispatchQueue(label: "webappshell.network-monitor"))
    }

    // MARK: - 加载失败处理

    func retryCurrent() {
        guard let app = currentApp else { return }
        loadError = nil
        let route = routes[app.id]?.route ?? .none
        if let url = app.url(for: route) {
            pool.forceLoad(app: app, url: url, route: route, limit: keepAliveLimit)
        }
    }

    /// 手动切到另一条线路重试
    func retryOnOtherRoute() {
        guard let app = currentApp else { return }
        let current = routes[app.id]?.route ?? .none
        let other: Route = (current == .lan) ? .wan : .lan
        loadError = nil
        if let url = app.url(for: other) {
            var state = routes[app.id] ?? RouteState()
            state.route = other
            routes[app.id] = state
            pool.forceLoad(app: app, url: url, route: other, limit: keepAliveLimit)
        }
    }

    var otherRouteAvailable: Bool {
        guard let app = currentApp else { return false }
        let current = routes[app.id]?.route ?? .none
        return current == .lan ? app.wanUrl != nil : app.lanUrl != nil
    }

    /// 在 Safari 打开当前页面（通行证登录等 WKWebView 不支持的场景）
    func openCurrentInSafari() {
        guard let app = currentApp else { return }
        let webView = pool.webView(for: app, limit: keepAliveLimit)
        if let url = webView.url {
            UIApplication.shared.open(url)
        }
    }

    // MARK: - 调试控制台（摇一摇注入 vConsole，再摇一次关闭）

    var debugConsoleEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "debugConsoleEnabled") }
        set { UserDefaults.standard.set(newValue, forKey: "debugConsoleEnabled") }
    }

    func toggleDebugConsole() {
        debugConsoleEnabled.toggle()
        guard let app = currentApp else { return }
        let webView = pool.webView(for: app, limit: keepAliveLimit)
        if debugConsoleEnabled {
            injectDebugConsole(into: webView)
        } else {
            webView.evaluateJavaScript(
                "if (window.__webshellVConsole) { window.__webshellVConsole.destroy(); window.__webshellVConsole = null; }",
                completionHandler: nil)
        }
    }

    /// 调试开关开着时，每个新页面加载完自动注入 vConsole（跳转不丢）
    func injectDebugConsoleIfEnabled(into webView: WKWebView) {
        if debugConsoleEnabled { injectDebugConsole(into: webView) }
    }

    private func injectDebugConsole(into webView: WKWebView) {
        let create = """
        if (!window.__webshellVConsole && window.VConsole) {
            window.__webshellVConsole = new window.VConsole();
        }
        window.VConsole ? 'ok' : 'missing';
        """
        webView.evaluateJavaScript(create) { result, _ in
            guard (result as? String) == "missing",
                  let url = Bundle.main.url(forResource: "vconsole.min", withExtension: "js"),
                  let js = try? String(contentsOf: url, encoding: .utf8) else { return }
            webView.evaluateJavaScript(js) { _, _ in
                webView.evaluateJavaScript(create, completionHandler: nil)
            }
        }
    }

    // MARK: - 缓存清理

    func clearWebData() {
        pool.removeAll()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {}
        if let app = currentApp {
            let route = routes[app.id]?.route ?? .none
            if let url = app.url(for: route) {
                pool.forceLoad(app: app, url: url, route: route, limit: keepAliveLimit)
            }
        }
    }
}

enum RouteProber {
    /// 优先探内网（1.5s 超时），不通再探外网。任何 HTTP 响应都算可达。
    static func probe(app: WebApp) async -> RouteState {
        if let lan = app.lanUrl, let url = URL(string: lan) {
            if let ms = await ping(url) {
                return RouteState(route: .lan, latencyMs: ms, probing: false)
            }
        }
        if let wan = app.wanUrl, let url = URL(string: wan) {
            if let ms = await ping(url) {
                return RouteState(route: .wan, latencyMs: ms, probing: false)
            }
        }
        // 都不通：有外网地址就先指外网（可能是探测被拦），否则内网
        let fallback: Route = app.wanUrl != nil ? .wan : (app.lanUrl != nil ? .lan : .none)
        return RouteState(route: fallback, latencyMs: nil, probing: false)
    }

    private static func ping(_ url: URL) async -> Int? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 1.5
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.5
        config.timeoutIntervalForResource = 2
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        let start = Date()
        do {
            let (_, response) = try await session.data(for: request)
            session.invalidateAndCancel()
            guard response is HTTPURLResponse else { return nil }
            return Int(Date().timeIntervalSince(start) * 1000)
        } catch {
            session.invalidateAndCancel()
            return nil
        }
    }
}
