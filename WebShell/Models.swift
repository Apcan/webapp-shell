import Foundation

/// 服务端下发的完整配置，格式见 README / config.example.json
struct ShellConfig: Codable, Sendable {
    var version: Int?
    var defaultAppId: String?
    var apps: [WebApp]
    /// 走系统 sheet 通行证登录的授权域名（如 Pocket ID），不写死在 App 里
    var authHosts: [String]?
}

struct WebApp: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    /// emoji（如 "🏠"）或图标图片 URL
    var icon: String?
    var lanUrl: String?
    var wanUrl: String?
    var order: Int?
    /// 打开前是否需要 Face ID / 密码解锁
    var requiresAuth: Bool?

    var needsAuth: Bool { requiresAuth ?? false }

    func url(for route: Route) -> URL? {
        let raw: String?
        switch route {
        case .lan: raw = lanUrl ?? wanUrl
        case .wan: raw = wanUrl ?? lanUrl
        case .none: raw = lanUrl ?? wanUrl
        }
        guard let raw, !raw.isEmpty else { return nil }
        return URL(string: raw)
    }
}

enum Route: String, Sendable {
    case lan   // 内网
    case wan   // 外网
    case none  // 未探测 / 都不通

    var label: String {
        switch self {
        case .lan: return "内网"
        case .wan: return "外网"
        case .none: return "未检测"
        }
    }
}

struct RouteState: Sendable {
    var route: Route = .none
    var latencyMs: Int?
    var probing: Bool = false
}

enum LaunchBehavior: String, CaseIterable, Identifiable {
    case lastApp = "last"
    case defaultApp = "default"
    case launcher = "launcher"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .lastApp: return "上次使用的应用"
        case .defaultApp: return "默认应用"
        case .launcher: return "应用列表"
        }
    }
}
