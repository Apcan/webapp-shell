import SwiftUI

/// 顶层悬浮菜单按钮：可拖动、半透明，点击打开应用切换面板
struct FloatingMenuButton: View {
    let action: () -> Void
    @State private var offset: CGSize = .zero
    @State private var dragStart: CGSize = .zero
    @AppStorage("floatingButtonX") private var savedX: Double = 0
    @AppStorage("floatingButtonY") private var savedY: Double = 0

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let defaultX = size.width - 44
            let defaultY = size.height - 110
            let x = (savedX == 0 ? defaultX : savedX) + offset.width
            let y = (savedY == 0 ? defaultY : savedY) + offset.height

            Image(systemName: "square.grid.2x2.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(Color.accentColor.opacity(0.75), in: Circle())
                .shadow(radius: 6, y: 2)
                .position(x: x, y: y)
                .onTapGesture {
                    action()
                }
                .gesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { value in
                            offset = CGSize(
                                width: dragStart.width + value.translation.width,
                                height: dragStart.height + value.translation.height
                            )
                        }
                        .onEnded { _ in
                            let baseX = savedX == 0 ? defaultX : savedX
                            let baseY = savedY == 0 ? defaultY : savedY
                            savedX = min(max(baseX + offset.width, 36), size.width - 36)
                            savedY = min(max(baseY + offset.height, 60), size.height - 60)
                            offset = .zero
                            dragStart = .zero
                        }
                )
        }
    }
}

/// 应用切换面板
struct AppMenuView: View {
    @EnvironmentObject private var store: ShellStore
    @Environment(\.dismiss) private var dismiss
    @Binding var showingSettings: Bool

    private let columns = [GridItem(.adaptive(minimum: 84), spacing: 16)]

    var body: some View {
        NavigationStack {
            ScrollView {
                if store.apps.isEmpty {
                    emptyHint
                } else {
                    LazyVGrid(columns: columns, spacing: 20) {
                        ForEach(store.apps) { app in
                            Button {
                                dismiss()
                                store.select(app)
                            } label: {
                                VStack(spacing: 6) {
                                    ZStack(alignment: .topTrailing) {
                                        AppIconView(app: app, size: 56)
                                        if app.needsAuth {
                                            Image(systemName: "lock.fill")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Text(app.name)
                                        .font(.caption)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    RouteBadge(state: store.routes[app.id])
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("切换应用")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                        store.backToLauncher()
                    } label: {
                        Image(systemName: "house")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 16) {
                        Button {
                            store.openCurrentInSafari()
                        } label: {
                            Image(systemName: "safari")
                        }
                        Button {
                            Task { await store.probeAll() }
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                                showingSettings = true
                            }
                        } label: {
                            Image(systemName: "gearshape")
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var emptyHint: some View {
        VStack(spacing: 12) {
            Text("还没有应用")
                .font(.headline)
            Text("去设置里填写配置服务器地址并刷新")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("打开设置") {
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    showingSettings = true
                }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.top, 40)
    }
}

/// 启动台（应用列表）
struct LauncherView: View {
    @EnvironmentObject private var store: ShellStore
    @Binding var showingSettings: Bool

    private let columns = [GridItem(.adaptive(minimum: 88), spacing: 20)]

    var body: some View {
        NavigationStack {
            ScrollView {
                if store.apps.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "tray")
                            .font(.system(size: 44))
                            .foregroundStyle(.secondary)
                        Text("还没有配置应用")
                            .font(.headline)
                        Text("在设置中填写配置服务器地址，\n刷新后应用会出现在这里。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("打开设置") {
                            showingSettings = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.top, 80)
                } else {
                    LazyVGrid(columns: columns, spacing: 24) {
                        ForEach(store.apps) { app in
                            Button {
                                store.select(app)
                            } label: {
                                VStack(spacing: 6) {
                                    ZStack(alignment: .topTrailing) {
                                        AppIconView(app: app, size: 60)
                                        if app.needsAuth {
                                            Image(systemName: "lock.fill")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Text(app.name)
                                        .font(.caption)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    RouteBadge(state: store.routes[app.id])
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("WebShell")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 16) {
                        Button {
                            store.openCurrentInSafari()
                        } label: {
                            Image(systemName: "safari")
                        }
                        Button {
                            Task { await store.probeAll() }
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                        Button {
                            showingSettings = true
                        } label: {
                            Image(systemName: "gearshape")
                        }
                    }
                }
            }
            .refreshable {
                await store.refreshConfig(silent: true)
            }
        }
    }
}
