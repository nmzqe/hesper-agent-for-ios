<p align="center">
  <img src="icon.png" width="112" height="112" alt="Hesper 图标">
</p>

# Hesper 安卓版

原生安卓 Agent。接入你自己配置的模型服务，在手机上调用工具完成任务。

[English](#english) · [下载 2.2.0.0 beta](../../releases/tag/android-v2.2.0.0-beta) · [iOS 版](../../tree/main)

这个分支放安卓版的介绍和更新内容，安装包在 [Releases](../../releases/tag/android-v2.2.0.0-beta)。安卓版的源码目前没有放上来。

> **这是试用版（beta）。** 目前只在 Android 14 模拟器上测过，还没有在安卓真机上完整测过，重要的内容请自己另外留一份。

## 下载和安装

| | |
| --- | --- |
| 版本 | 2.2.0.0 beta |
| 安装包 | `Hesper-2.2.0.0-beta.apk`（21 MB） |
| 系统 | 安卓 8.0 及以上 |
| SHA-256 | `5e1689e8e8892683b78faf122b1723dc2e7606ec14e35419272dd2a9aa0761f0` |

1. 在 [Releases](../../releases/tag/android-v2.2.0.0-beta) 下载 `Hesper-2.2.0.0-beta.apk`。
2. 在手机上点开它，按提示允许安装来自浏览器或文件管理器的应用。
3. 打开后到“设置 → 模型配置”填上你自己的接口地址和 API Key。

装过 2.1.0.1 试用版的，直接覆盖安装，对话和设置都会保留；协议更新过，打开后会请你再同意一次。不要先卸载，卸载会删掉手机上的全部对话。

## 这一版更新了什么

- 新增蓝牙，可以控制你自己的低功耗蓝牙设备
- 新增聊天背景
- 新增全屏特效
- 新增 App 说明书，可以直接问模型怎么用
- 回答里可以直接放图片，AI 做的视频有播放条
- 优化长期记忆结构，记忆更精准
- 优化生成参数设置
- 优化富文本渲染、长对话的打开速度和内存占用
- 提高数据库可靠性，对话内容更有保障
- 更新用户协议和隐私政策
- 优化交互逻辑，提升使用体验，修复多处小问题

## 能做什么

- **接自己的模型**：支持 Responses、Chat Completions、Messages、GenerateContent 等请求格式和多种图片生成接口，官方接口、中转服务、自建服务、局域网里的本地模型都能接。
- **运行代码**：JavaScript 和 Python 都在手机上隔离、断网的环境里跑，可以计算、分析数据、画图表。
- **会动的图和全屏特效**：可以点、可以拖的图直接显示在对话里，几张能一起动；烟花、下雪、小游戏能铺满整个屏幕。
- **处理文件**：读取、修改和生成 Excel、Word、PowerPoint、PDF、CSV 等文件。每个对话有自己的文件夹，删掉的和被覆盖的 7 天内能找回。
- **内置浏览器**：AI 可以打开网页、点击、填表、上传和下载，每一步都看得见，随时能接手。密码、验证码、付款由你自己来。
- **子代理**：把任务分给几个助手同时做，你可以接着和主对话聊。
- **SSH 和 SFTP**：在你自己的服务器上执行命令、传文件。高危命令单独询问。
- **蓝牙**：控制你自己的低功耗蓝牙设备。
- **提醒和闹钟**：说一句话就能建。
- **手机系统命令**：运行安卓自带的命令，默认每一条都先给你看。这一项只有安卓版有。
- **长期记忆、旧对话搜索、长对话压缩、用量统计、聊天背景、对话分组。**

默认情况下，打开网页、改文件、运行命令这类操作会先问你。

## 数据在哪

没有我们的服务器。聊天内容只发给你自己设置的模型服务商，对话、记忆和文件都存在手机上，API Key 用系统密钥库加密。完整说明在 App 的“设置 → 隐私与协议”。

## 已经知道的限制

- 没有在安卓真机上完整测过；安卓 8 到 13、15 及以上也没有专门测过。
- 蓝牙控制没有用真的蓝牙设备试过。
- SSH 只连过测试用的服务器。
- Python 需要 110 或更新版本的系统网页组件（Android System WebView），用不了时在应用商店更新它。
- 有些手机的省电设置会停掉后台的 App，写到一半切出去可能会停。把 Hesper 的电池用量改成“不限制”会好一些。
- 特别多对话时，打开 App 会慢一点。

## 遇到问题

请开 [Issue](../../issues)，写清手机型号、安卓版本、用的请求格式，以及怎么重现。**不要贴 API Key**，也不要贴自己或别人的隐私信息。不接受 Pull Request。

## 许可

安卓版的程序和界面归作者所有，可以自己安装使用。用到的第三方组件按各自的许可证使用，名单和许可证原文在 App 的“设置 → 开源声明”。`main` 分支里的 iOS 源码按那边的许可证。

---

## English

Hesper for Android is a native agent app. You bring your own API key, and it talks directly to the model service you configure. There is no Hesper server; chats, memories and files stay on your phone.

This branch holds the Android notes. The APK is on the [release page](../../releases/tag/android-v2.2.0.0-beta). The Android source is not published here at the moment.

**This is a beta.** It has only been tested on an Android 14 emulator so far, not fully on a real phone.

- Requires Android 8.0 or later. Python needs Android System WebView 110 or later.
- If you have the 2.1.0.1 preview, install over it. Your chats and settings are kept. Uninstalling first deletes them.
- New in 2.2: Bluetooth LE device control, chat backgrounds, full-screen effects, a built-in manual the model can look up, pictures inside answers, better long-term memory, faster long chats and a more reliable database.
- The app is in Chinese.
- Found a problem? Please open an issue, and never post API keys.
