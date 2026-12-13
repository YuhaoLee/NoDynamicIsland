# NoForegroundIsland

一个轻量级的 iOS 动态库插件（`.dylib`），用于解决部分非越狱自签 / 重签 App在**前台应用内播放视频时，灵动岛依然显示「正在播放」**的问题。

## 功能特点

- **纯原生实现**：基于 Objective-C Runtime（`method_exchangeImplementations`）编写，**不依赖 CydiaSubstrate、ElleKit 等越狱框架**，可直接用于非越狱设备重签注入。
- **仅屏蔽前台显示**：监听系统前后台生命周期通知，仅在 App 处于前台活跃状态时拦截 `MPNowPlayingInfoCenter` 的 `setNowPlayingInfo:` 调用。
- **保留后台播控**：切回桌面或锁屏进入后台后，自动恢复正常的媒体信息推送，不影响后台听视频与锁屏控制。

## 实现原理

1. 监听 `UIApplicationDidBecomeActiveNotification` 与 `UIApplicationWillResignActiveNotification` 维护当前前后台状态，并在回到前台时主动清空已有的 `nowPlayingInfo`。
2. Swizzle `MPNowPlayingInfoCenter` 的 `-setNowPlayingInfo:` 方法：当处于前台时将传入的媒体信息置为 `nil`，从源头阻止系统在前台渲染灵动岛播控胶囊。

## 使用方法

### 1. 获取 `NoForegroundIsland.dylib`
- **直接下载（推荐）**：前往本仓库右侧（或手机端页面下方）的 [**Releases**](https://github.com/YuhaoLee/NoForegroundIsland/releases) 页面，下载最新版本的 `NoForegroundIsland.dylib` 即可。
- **自行编译**：Fork 本仓库到你自己的账号后，在 **Actions** 页面手动触发 `Build Dylib` 工作流，即可在云端 macOS 环境自动编译生成 `arm64` 动态库。
### 2. 注入到 IPA
1. 打开常用 iOS 签名工具（如 **LCsign**、**轻松签**、**全能签**、**Feather**、**Sideloadly** 等）。
2. 导入需要处理的 `.ipa` 文件。
3. 在签名配置中添加 / 注入 `NoForegroundIsland.dylib`。
4. 选择证书完成签名并安装即可。

## 注意事项

- 本插件仅拦截前台 `MPNowPlayingInfoCenter` 信息推送；若宿主 App 通过其他非标准系统通道触发灵动岛实时活动（Live Activity），可同时在 iOS「设置 → App → 实时活动」中关闭对应权限。
- 仅用于个人学习与体验优化，请勿用于任何商业或违规用途。