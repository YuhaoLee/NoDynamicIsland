# NoDynamicIsland

一个轻量级的 iOS 动态库插件（`.dylib`），用于解决部分非越狱自签 / 重签 App在**前台应用内或桌面悬浮窗播放视频时，灵动岛依然显示「正在播放」媒体波形胶囊**的问题。

## 功能特点

- **纯原生实现**：基于 Objective-C Runtime 编写，**不依赖 CydiaSubstrate、ElleKit 等越狱框架**，可直接用于非越狱设备重签注入。
- **三场景独立开关（全局通用）**：在任意界面**双指长按约 0.8 秒**即可呼出设置面板（不干扰视频缩放与日常滑动，支持连续点击切换、实时生效并自动保存）：
  - **前台应用内播放**（默认开启）
  - **桌面悬浮窗 / 画中画**（默认开启）
  - **后台 / 锁屏**（默认关闭，开启后彻底屏蔽所有场景）
- **画中画精准同步与后台播控保留**：通过 KVO 实时监听画中画开启与关闭，自动缓存媒体信息与播放状态；切到纯后台或锁屏时正常恢复播控，关闭视频后自动清空缓存避免残留。
- **版本提示**：首次安装或更新启动时在底部弹出轻提示，同时支持在哔哩哔哩「设置」底部查看当前版本与手势入口。

## 实现原理

1. 监听系统前后台生命周期通知，并通过 KVO 精准追踪 `AVPictureInPictureController` 的 `pictureInPictureActive` 状态，结合用户开关实时决策是否屏蔽灵动岛播控。
2. Swizzle `MPNowPlayingInfoCenter` 的 `-setNowPlayingInfo:` 与 `-setPlaybackState:`：需要屏蔽时拦截置空，允许显示时自动还原缓存的媒体信息与播放状态。

## 使用方法

### 1. 获取动态库
- **直接下载（推荐）**：前往本仓库的 [**Releases**](https://github.com/YuhaoLee/NoDynamicIsland/releases) 页面，下载最新版本的 `NoDynamicIsland.dylib`。
- **自行编译**：Fork 本仓库后，在 **Actions** 页面手动触发（或推送 `v*` 标签自动触发并同步版本号）`Build Dylib` 工作流，即可在云端 macOS 环境编译生成 `arm64` 动态库。

### 2. 注入到 IPA
1. 打开常用 iOS 签名工具（如 **LCsign**、**轻松签**、**全能签**、**Feather**、**Sideloadly** 等）。
2. 导入需要处理的 `.ipa` 文件。
3. 在签名配置中添加 / 注入 `NoDynamicIsland.dylib`。
4. 选择证书完成签名并安装即可；安装后在 App 内**双指长按屏幕 0.8 秒**即可随时开关各场景。

## 注意事项

- 本插件仅拦截 `MPNowPlayingInfoCenter` 播控信息推送；若宿主 App 通过其他通道触发灵动岛实时活动（Live Activity），可同时在 iOS「设置 → App → 实时活动」中关闭对应权限。
- 仅用于个人学习与体验优化，请勿用于任何商业或违规用途。
