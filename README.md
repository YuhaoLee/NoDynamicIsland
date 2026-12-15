<div align="center">

<h1>NoDynamicIsland</h1>

<p>
  <a href="https://github.com/YuhaoLee/NoDynamicIsland/releases">
    <img src="https://img.shields.io/github/v/release/YuhaoLee/NoDynamicIsland?label=Version&color=blue" alt="Version">
  </a>
  <img src="https://img.shields.io/badge/Platform-iOS%2015.0%2B-lightgrey" alt="Platform">
  <img src="https://img.shields.io/badge/Tech-Objective--C%20Runtime-orange" alt="Objective-C">
  <a href="https://github.com/YuhaoLee/NoDynamicIsland/actions/workflows/build.yml">
    <img src="https://img.shields.io/github/actions/workflow/status/YuhaoLee/NoDynamicIsland/build.yml?label=Build" alt="Build">
  </a>
</p>

<p>轻量级 iOS 通用动态库插件（<code>.dylib</code>），解决非越狱自签 / 重签 App 在前台或桌面悬浮窗播放视频时，灵动岛持续显示「正在播放」媒体波形的问题。</p>

</div>

## 功能特性

| 分类 | 说明 |
| :--- | :--- |
| **前台播放屏蔽** | 默认开启，拦截应用内前台播放时的 `MPNowPlayingInfoCenter` 推送，阻止灵动岛亮起 |
| **桌面悬浮窗（画中画）** | 默认开启，通过 KVO 实时监听 `AVPictureInPictureController` 状态，悬浮窗开启时自动屏蔽、关闭时即时同步 |
| **后台 / 锁屏控制** | 默认关闭，自动缓存媒体封面与播放状态，切到纯后台或锁屏时正常保留播控；开启后可彻底屏蔽所有场景 |
| **全局手势开关** | 任意界面**双指长按 0.8 秒**呼出设置面板，支持连续点击切换、实时生效并持久化保存，不干扰视频缩放与日常滑动 |
| **缓存防残留** | 关闭视频时同步清空播控缓存，避免退回桌面后重复弹出旧视频灵动岛 |
| **版本与状态提示** | 首次安装 / 更新启动时底部弹出轻提示；支持在哔哩哔哩「设置」底部显示当前版本号与手势提示 |
| **零越狱依赖** | 纯原生 Objective-C Runtime 实现，无需 CydiaSubstrate / ElleKit，直接适配各类非越狱重签工具 |

## 下载与使用

前往 [**Releases**](https://github.com/YuhaoLee/NoDynamicIsland/releases) 下载最新版本的 `NoDynamicIsland.dylib`。

1. 使用 **LCsign**、**轻松签**、**全能签**、**Feather** 或 **Sideloadly** 等签名工具导入目标 `.ipa`。
2. 在注入插件选项中添加 `NoDynamicIsland.dylib`，选择证书完成签名安装。
3. 安装后在 App 内**双指长按屏幕约 0.8 秒**，即可随时开关各场景的灵动岛屏蔽策略。

> 如需自行编译，Fork 本仓库后在 **Actions** 页面运行 `Build Dylib` 工作流（或推送 `v*` 标签触发自动发版）即可生成 `arm64` 动态库。

## 说明

- 本插件仅拦截系统「正在播放（Now Playing）」播控推送；若宿主 App 额外触发了实时活动（Live Activity），可前往 iOS「设置 → App → 实时活动」关闭对应权限。
- 本项目仅供个人学习与体验优化使用。

- ## Star History

<a href="https://www.star-history.com/?repos=yuhaolee%2Fnodynamicisland&type=date&legend=top-left">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=yuhaolee/nodynamicisland&type=date&theme=dark&legend=top-left" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=yuhaolee/nodynamicisland&type=date&legend=top-left" />
   <img alt="Star History Chart" src="https://api.star-history.com/chart?repos=yuhaolee/nodynamicisland&type=date&legend=top-left" />
 </picture>
</a>
