import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: ShellStore
    @State private var showingMenu = false
    @State private var showingSettings = false

    var body: some View {
        ZStack {
            (store.topBarColorHex.flatMap { Color(hex: $0) } ?? Color(.systemBackground)).ignoresSafeArea()
            if let app = store.currentApp {
                WebViewHost(app: app)
                    .ignoresSafeArea(.container, edges: .bottom)
            } else if let lockedId = store.lockedAppId, let app = store.app(withId: lockedId) {
                LockView(app: app)
            } else {
                LauncherView(showingSettings: $showingSettings)
            }

            if store.progress > 0 && store.progress < 0.9, let app = store.currentApp {
                VStack(spacing: 16) {
                    Text(app.icon.flatMap { $0.count <= 2 ? $0 : nil } ?? "🌐").font(.system(size: 56))
                    Text(app.name).font(.headline)
                    ProgressView()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemBackground))
            }

            if store.progress > 0 && store.progress < 1 {
                VStack {
                    ProgressView(value: store.progress)
                        .progressViewStyle(.linear)
                    Spacer()
                }
            }

            if let error = store.loadError, store.currentApp != nil {
                LoadErrorView(message: error)
            }

            if store.floatingButtonEnabled {
                FloatingMenuButton {
                    showingMenu = true
                }
            }
        }
        .sheet(isPresented: $showingMenu) {
            AppMenuView(showingSettings: $showingSettings)
                .environmentObject(store)
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
                .environmentObject(store)
        }
        .onAppear {
            store.start()
        }
        .onReceive(NotificationCenter.default.publisher(for: .deviceDidShake)) { _ in
            store.toggleDebugConsole()
        }
    }
}

struct LockView: View {
    @EnvironmentObject private var store: ShellStore
    let app: WebApp

    var body: some View {
        VStack(spacing: 16) {
            AppIconView(app: app, size: 72)
            Text(app.name)
                .font(.title2.bold())
            Text("此应用需要验证身份")
                .foregroundStyle(.secondary)
            Button("使用 Face ID 解锁") {
                Task { await store.unlock(app) }
            }
            .buttonStyle(.borderedProminent)
            Button("返回应用列表") {
                store.backToLauncher()
            }
        }
        .padding()
    }
}

struct LoadErrorView: View {
    @EnvironmentObject private var store: ShellStore
    let message: String

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("页面加载失败")
                .font(.headline)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button("重试") {
                    store.retryCurrent()
                }
                .buttonStyle(.borderedProminent)
                if store.otherRouteAvailable {
                    Button("换另一条线路") {
                        store.retryOnOtherRoute()
                    }
                    .buttonStyle(.bordered)
                }
            }
            Button("返回应用列表") {
                store.backToLauncher()
            }
            .font(.footnote)
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(32)
    }
}

struct AppIconView: View {
    let app: WebApp
    var size: CGFloat = 48

    var body: some View {
        Group {
            if let icon = app.icon, icon.hasPrefix("http"), let url = URL(string: icon) {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    placeholder
                }
            } else if let icon = app.icon, !icon.isEmpty {
                Text(icon)
                    .font(.system(size: size * 0.55))
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.22))
    }

    private var placeholder: some View {
        Text(String(app.name.prefix(1)))
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(.secondary)
    }
}

struct RouteBadge: View {
    let state: RouteState?

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var color: Color {
        guard let state else { return .gray }
        if state.probing { return .gray }
        switch state.route {
        case .lan: return .green
        case .wan: return state.latencyMs == nil ? .red : .orange
        case .none: return .gray
        }
    }

    private var text: String {
        guard let state else { return "未检测" }
        if state.probing { return "检测中" }
        if let ms = state.latencyMs {
            return "\(state.route.label) \(ms)ms"
        }
        return state.route == .none ? "未检测" : "\(state.route.label) 不通"
    }
}


extension Color {
    init?(hex: String) {
        var h = hex.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let v = UInt64(h, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xff) / 255,
                  green: Double((v >> 8) & 0xff) / 255,
                  blue: Double(v & 0xff) / 255)
    }
}
