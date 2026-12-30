import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: ShellStore
    @Environment(\.dismiss) private var dismiss
    @State private var showingClearConfirm = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://example.com/config.json", text: $store.configURLString)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        Task { await store.refreshConfig() }
                    } label: {
                        HStack {
                            Text("刷新配置")
                            Spacer()
                            if store.isRefreshingConfig {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(store.isRefreshingConfig)
                    if let message = store.configMessage {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("配置服务器")
                } footer: {
                    Text("配置 JSON 格式见项目 README。拉取失败时会保留上次缓存的配置。")
                }

                Section("启动行为") {
                    Picker("打开 App 时进入", selection: $store.launchBehavior) {
                        ForEach(LaunchBehavior.allCases) { behavior in
                            Text(behavior.label).tag(behavior)
                        }
                    }
                    Toggle("网络变化自动切换内外网线路", isOn: $store.autoSwitchRoute)
                }

                Section {
                    Stepper("保活应用数：\(store.keepAliveLimit)",
                            value: $store.keepAliveLimit, in: 1...8)
                    Toggle("悬浮菜单按钮", isOn: $store.floatingButtonEnabled)
                } header: {
                    Text("界面与性能")
                } footer: {
                    Text("保活的应用切回来不用重新加载，但占内存。悬浮按钮关闭后，可从应用列表页切换。")
                }

                Section("数据") {
                    Button("清除网页缓存与 Cookie", role: .destructive) {
                        showingClearConfirm = true
                    }
                }

                Section("关于") {
                    LabeledContent("版本", value: appVersion)
                    LabeledContent("已配置应用", value: "\(store.apps.count) 个")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .confirmationDialog("清除所有网页缓存与 Cookie？各应用需要重新登录。",
                                isPresented: $showingClearConfirm,
                                titleVisibility: .visible) {
                Button("清除", role: .destructive) {
                    store.clearWebData()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "-"
        return "\(version) (\(build))"
    }
}
