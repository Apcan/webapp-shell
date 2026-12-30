# WebShell

一个 iOS 网页 App 壳：把多个自托管网页 App（Home Assistant、Vaultwarden、fnOS 等）装进一个原生 App，自动检测内外网、优先内网打开，顶层悬浮菜单快速切换。用 SideStore 自签安装，不上架 App Store。

## 功能

- **配置下发**：App 列表从服务端 JSON 拉取，改配置不用更新壳。配置服务器地址在 App 设置里填写，可手动刷新；拉取失败保留上次缓存。
- **内外网自动切换**：每个应用探测内网地址（1.5 秒超时），通则走内网，不通走外网；WiFi/蜂窝切换时自动重探，当前页面无感换线路（保留路径）。菜单里每个应用显示线路状态：绿=内网、橙=外网、红=不通，附延迟。
- **打开直达**：可配置打开时进入上次应用 / 默认应用 / 应用列表。
- **悬浮菜单**：顶层悬浮按钮可拖动、半透明，点击打开切换面板；可在设置里关闭。
- **独立保活**：每个应用独立 WKWebView，切走再切回来页面状态还在；保活数量可配（默认 3，LRU 释放）。
- **Face ID 锁**：配置里标记的应用，打开前需 Face ID / 密码解锁。
- **JS Bridge**：网页调用原生能力（扫码、定位、震动、剪贴板、分享、Face ID、打开外部链接、设备信息），Promise 风格。
- 下拉刷新、加载进度条、加载失败重试页（可一键换另一条线路）。

## 配置格式

把下面这样的 JSON 放到任意能访问的地址（自己的服务器、NPM 静态文件等），在 App 设置里填这个地址并刷新。示例见 `config.example.json`。

```json
{
  "version": 1,
  "defaultAppId": "ha",
  "apps": [
    {
      "id": "ha",
      "name": "家里",
      "icon": "🏠",
      "lanUrl": "http://192.168.1.10:8123",
      "wanUrl": "https://ha.example.com",
      "order": 1,
      "requiresAuth": false
    },
    {
      "id": "vault",
      "name": "密码库",
      "icon": "🔐",
      "lanUrl": "http://192.168.1.10:8222",
      "wanUrl": "https://vault.example.com",
      "order": 2,
      "requiresAuth": true
    }
  ]
}
```

字段说明：

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `version` | 否 | 配置版本号，预留 |
| `defaultAppId` | 否 | 默认应用的 `id` |
| `apps[].id` | 是 | 唯一标识，改了会丢该应用的保活状态 |
| `apps[].name` | 是 | 显示名称 |
| `apps[].icon` | 否 | emoji，或图标图片 URL（http/https 开头） |
| `apps[].lanUrl` | 否* | 内网地址 |
| `apps[].wanUrl` | 否* | 外网地址 |
| `apps[].order` | 否 | 排序，越小越靠前 |
| `apps[].requiresAuth` | 否 | 打开前是否需要 Face ID 解锁 |

\* `lanUrl`、`wanUrl` 至少填一个。只填内网的应用在外网会打不开；只填外网的始终走外网。

注意：探测以「内网地址有 HTTP 响应」为可达标准。连到别人 WiFi 时若内网地址恰好有别的设备响应，可能误判走内网，加载失败页可手动换线路。

## JS Bridge

网页里直接调用 `window.Shell`，全部返回 Promise：

```js
const { text } = await Shell.scanQR();              // 扫码
await Shell.authenticate('确认操作');                 // Face ID / 密码
const { latitude, longitude } = await Shell.getLocation();
await Shell.vibrate('success');                       // success/warning/error/light/medium/heavy
const { text } = await Shell.clipboard.read();
await Shell.clipboard.write('hello');
await Shell.share({ text: '分享内容', url: 'https://example.com' });
await Shell.openExternal('https://example.com');      // 系统浏览器/外部 App 打开
const info = await Shell.deviceInfo();                // model/systemVersion/appVersion 等
```

失败时 Promise reject，`error.message` 是原因（如用户取消扫码、认证未通过）。

## 安装（SideStore）

1. 从 GitHub Release 下载 `WebShell-vX.Y.Z.ipa`（未签名包）。
2. 用 SideStore 打开该 IPA 安装（SideStore 会用你的 Apple ID 签名）。
3. 首次打开在设置里填写配置服务器地址，点「刷新配置」。
4. 首次访问内网地址时系统会询问本地网络权限，选允许。

自签有效期 7 天，靠 SideStore 自动续签；壳本身不需要更新，应用增删改配置即可。

## 开发与发版

- 工程由 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 从 `project.yml` 生成，不提交 `.xcodeproj`：本地 `brew install xcodegen && xcodegen generate` 后用 Xcode 打开。
- iOS 16+，SwiftUI + WKWebView，无第三方依赖。Bundle ID `cn.apcan.webappshell`。
- **发版**：推一个 `v*` tag（如 `v0.1.0`），GitHub Actions 自动未签名编译、打包 IPA 并发布到 Release。
- **手动构建**：Actions 页手动触发 `Build IPA` workflow，只上传 artifact，不发 Release。

## 已知限制

- WKWebView 不是 Safari：个别网页的登录、文件上传、摄像头行为可能与 Safari 不同，逐个应用验证。
- 所有应用共享同一 Cookie 存储（WKWebsiteDataStore.default），同域名不同应用会共享登录态。
- 扫码/定位/相机权限按需弹窗，拒绝后对应 Bridge 调用会 reject。
