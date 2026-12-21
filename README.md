<p align="center">
  <img src="文档/截图/icon.png" width="128" height="128" alt="Hesper icon">
</p>

<h1 align="center">Hesper</h1>

<p align="center">
  Hesper 是一款用 Swift 编写的轻量级原生 iOS Agent，支持接入你自己配置的模型服务。<br>
  Hesper is a lightweight native iOS agent written in Swift. It connects to the model service you configure.
</p>

<p align="center">
  iOS 17+ · Swift / SwiftUI · 无后端服务 No backend · GPL-3.0-or-later
</p>

<p align="center">
  <a href="#中文">中文</a> · <a href="#english">English</a>
</p>

本页先是中文说明，后面是完整的英文翻译，两部分内容相同。App 界面和项目文档目前只有中文。

This page is in Chinese first, followed by a complete English translation with the same content. The app UI and the project documentation are currently in Chinese only.

| 中文目录 | English contents |
| --- | --- |
| [简介](#简介) | [Overview](#overview) |
| [App Store 版](#app-store-版) | [App Store edition](#app-store-edition) |
| [功能](#功能) | [Features](#features) |
| [技术要点](#技术要点) | [Technical highlights](#technical-highlights) |
| [编译](#编译) | [Building](#building) |
| [开发版与 App Store 版](#开发版与-app-store-版) | [Development build vs. App Store edition](#development-build-vs-app-store-edition) |
| [开发记录](#开发记录) | [Development records](#development-records) |
| [参与](#参与) | [Contributing](#contributing) |
| [许可证](#许可证) | [License](#license) |
| [致谢](#致谢) | [Acknowledgements](#acknowledgements) |

---

# 中文

## 简介

Hesper 接入用户自己的模型服务（官方接口、中转服务、自建服务，或同一局域网内电脑上运行的本地模型）。除对话外，它可以在手机上调用工具完成任务：运行代码、读写文件、操作内置浏览器、创建提醒和闹钟、检索历史对话。读写文件、打开网页、创建提醒等操作默认在执行前请求用户确认。

App 不经过开发者的服务器：消息只发送给用户自己设置的模型服务商，对话、记忆和文件都保存在本机。

### App Store 版

App Store 上的 **Hesper Agent** 由本仓库作者用同一份代码构建并发布，**只在中国大陆 App Store 上架**。它已通过苹果审核并完成 App 备案，可以在 App Store 下载。

- 基础对话、长期记忆、图片生成免费；Agent 模式为一次性内购。
- 需要自备 API Key，模型调用费用由所选服务商收取。
- 开源版放出的是已经稳定的版本，目前到 1.9（2）；各版本的源码快照和更新说明见 [Releases](../../releases)。App Store 版的收入用于支持项目持续开发。

[App Store：Hesper Agent](https://apps.apple.com/cn/app/id6830583336)

## 功能

### 模型接入

- 支持 10 种请求格式：OpenAI Responses、OpenAI Chat Completions、Anthropic Messages、Gemini GenerateContent、百炼（DashScope）文本与多模态，以及 OpenAI、Gemini、百炼千问、百炼万相的图片生成接口。
- 可接入官方接口、中转服务、自建服务和本地模型（如 LM Studio、Ollama）。
- 自动探测模型是否支持图片输入、深度思考、联网搜索等能力。
- 配置模型时可以先测试能不能用；没填完的配置会留成草稿。
- 多个对话可以同时生成。

### Agent 工具

- **代码执行**：模型编写的 JavaScript 在隔离、断网的沙箱中运行，内置 math.js、simple-statistics 等库，用于精确计算和数据分析。

  <img src="文档/截图/code-regression.png" width="260" alt="运行代码做线性回归">

- **图表与交互内容**：SVG 矢量图、Chart.js 图表，以及可拖动、可点击的交互组件和小游戏，直接显示在对话中。

  <img src="文档/截图/widget-island.png" width="260" alt="SVG 3D 浮空小岛"> <img src="文档/截图/widget-gomoku.png" width="260" alt="五子棋小游戏"> <img src="文档/截图/svg-pelican.png" width="260" alt="SVG 鹈鹕骑自行车">

- **文件处理**：读取、修改和生成 Excel、Word、PowerPoint、PDF、CSV 等十余种格式的文件，支持预览和导出。

  **虚拟文件夹**：Hesper 在 App 内为每个对话提供一个虚拟文件夹。你可以从系统「文件」导入副本，让 Agent 按权限读取、编辑和生成文件，结果可以在 App 里预览或导出。Agent 的文件工具默认只访问当前对话的文件夹。你可以在设置中开启跨对话读写。

  <img src="文档/截图/file-excel-chat.png" width="260" alt="在对话里整理 Excel"> <img src="文档/截图/file-folder.png" width="260" alt="对话文件夹">

- **内置浏览器**：模型可以打开网页、点击、填写表单、翻页；每一步对用户可见，用户可随时接手。登录、支付和验证码由用户自己完成。发送邮件前由模型核对，应用不会每次弹窗确认。打开邮件链接和访问局域网地址受单独的权限控制。

  <img src="文档/截图/browser-takeover.png" width="260" alt="内置浏览器，输密码时交给用户">

- **提醒与闹钟**：写入系统「提醒事项」；设置系统闹钟（需要 iOS 26 及以上）。

  <img src="文档/截图/reminders-alarm.png" width="260" alt="创建提醒和闹钟">

- **对话管理**：对话文件夹、跨对话搜索。

  <img src="文档/截图/search-history.png" width="260" alt="跨对话搜索">

### 对话与记忆

- 长期记忆保存在本机，可以查看、修改和删除。

  <img src="文档/截图/memory.png" width="260" alt="长期记忆">

- 长对话自动压缩上下文，原始消息完整保留。

  <img src="文档/截图/context-compression.png" width="260" alt="长对话压缩后接着聊">

- 消息可以编辑后重新发送，回答可以重新生成，并保留多个版本。
- 拍照使用系统相机，拍完可以裁剪和标注。
- Markdown、LaTeX 公式、代码高亮和表格在流式输出过程中实时排版。

### 安全与隐私

- 工具权限可以按类别设置为「询问」或「始终允许」；设为始终允许的工具，第一次使用时仍会确认。

  <img src="文档/截图/tool-permissions.png" width="260" alt="工具权限"> <img src="文档/截图/ask-before-upload.png" width="260" alt="上传文件前先问用户">

- API Key 保存在系统钥匙串。
- 没有后端服务，开发者不收集任何数据。
- AI 生成的内容可能有误，重要信息请自行核实。

## 技术要点

- **界面**：以 SwiftUI 为主；长文本、表格、代码块等对性能敏感的部分用 UIKit 和 TextKit 2 实现，按块绘制，只保留屏幕附近内容的绘制结果。
- **Markdown 与公式**：Markdown 由 swift-markdown（cmark-gfm）解析；LaTeX 公式由仓库内的本地包 `FormulaEngine` 自行解析、排版和绘制（Core Text / Core Graphics），不依赖网页引擎。
- **代码沙箱**：基于系统 WKWebView，在独立进程中运行；内容规则拦截全部网络请求，并以 CSP 兜底；使用非持久化数据存储，超时即销毁。所用 JavaScript 库随 App 打包，离线可用。
- **存储**：对话保存在本机 SQLite 数据库；API Key 保存在钥匙串。
- **依赖**：Swift 包只有 swift-markdown 和 swift-cmark；不含统计分析或广告 SDK。
- **测试**：`ios开发/tests/` 下是回归测试，在模拟器中运行，覆盖流式显示、交互和富文本排版等。

## 编译

环境：macOS、Xcode 27.2（iOS 27.2 SDK）。App 最低支持 iOS 17。

1. 打开 `ios开发/Wenxia.xcodeproj`（工程内部名称 Wenxia 是早期名字）。Swift 包 swift-markdown 会自动下载；`ios开发/FormulaEngine` 是本地公式排版包。
2. 在 Signing & Capabilities 中选择你自己的开发团队，并把 Bundle ID 改成你自己的。
3. 选择 iPhone 或模拟器，运行。

说明：

- 仓库中是开发版配置，与 App Store 版的区别见下一节。App Store 版由 `ios开发/scripts/make-release.py` 从同一份代码生成：打开 `AppEdition.releaseBuild`、换上正式的 Bundle ID 和名称，以 Release 配置编译（不含 Debug 代码）。
- `ios开发/scripts/` 中的编译、安装和回归脚本按作者本机环境编写，其中的 `<项目根目录>`、`<设备 UDID>` 等需替换为你自己的值。
- 回归测试用 `ios开发/scripts/run-verification.py` 运行。

### 开发版与 App Store 版

| | 开发版（本仓库默认配置） | App Store 版 |
| --- | --- | --- |
| Agent 模式 | 无需购买 | 一次性内购 |
| 后台保活 | 有（仅 Debug 配置） | 无 |
| 诊断开关 | 有 | 无 |
| Bundle ID | `local.wenxia.app` | 正式 ID |

**后台保活**：iOS 一般只允许切到后台的 App 继续运行约 30 秒，之后会将其挂起，正在生成的回答随之中断。开发版在「设置 → 后台与提醒」中提供定位保活开关（默认开启）：回答生成过程中 App 离开前台时，开启精度最低（约 3 公里）的定位，使系统不挂起 App；回到前台或回答完成后立即关闭。位置数据不使用、不保存、不发送。

**App Store 版为什么没有**：App Store 审核指南 2.5.4 规定，后台服务只能用于其本来的用途（后台定位只能服务于与位置相关的功能）。App Store 版在审核中被要求移除后台定位，因此不含这项功能：相关代码全部在 `#if DEBUG` 中，后台定位权限只写在 Debug 用的 `ios开发/Wenxia/Info-Dev.plist`，Release 配置编译出的 App 不含任何定位代码和定位权限说明。App Store 版切到后台约 30 秒后停止生成；「回答时屏幕不锁」默认开启，回答生成期间屏幕不会自动锁定。如果你要发布自己编译的版本，同样需要注意这条审核规则。

## 开发记录

项目从第一天起的需求、问题和决策都记录在 [`文档/`](文档/) 中，原样公开，仅删去涉及个人信息的内容：

- [项目总览](文档/README.md)：当前进度和各批次交付内容
- [问题清单](文档/问题清单.md)：每个需求和问题从提出到完成的过程
- [决策目录](文档/决策目录.md)：每项决定的日期、原因和状态
- [待解决](文档/待解决.md)：尚未解决的问题
- [开源说明](文档/开源说明.md)：开源版与作者本机版本的差异、删去的内容
- [版本说明](文档/版本说明/)：每个上架版本的改动

文档中指向测试记录、备份和上架材料的链接无法打开，这些内容没有放进仓库。

## 参与

- 欢迎通过 Issues 提问、报告问题或提出建议。
- 目前不合并外部代码（Pull Request）。这个项目是我按自己心里理想的样子做的，很多细节都带着我自己的想法和风格，我想让它一直保持这样；而且我一个人开发，也没有精力看 PR。有想法欢迎在 Issues 里提。

## 许可证

本仓库中作者自己编写的代码和文档以 **GNU 通用公共许可证第 3 版或任何更新版本（GPL-3.0-or-later）** 发布，全文见 [LICENSE](LICENSE)。

简要说明：可以使用、修改和再发布，也可以收费；但再发布（包括修改后的版本）时，必须同样以 GPL 开源并提供源代码。

- App Store 上的 Hesper Agent 由作者本人发布，作者拥有这些代码的全部版权。
- 第三方组件按各自的许可证使用，见 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)。
- 名称和图标：依据 GPL-3.0 第 7 条第 (e) 项，本许可证不授予使用「Hesper」「Hesper Agent」名称及 App 图标的权利。发布修改版请更换名称和图标。

## 致谢

感谢以下开源项目及其作者和维护者。完整的 141 个组件（含各自带入的依赖）、许可证和版权声明见 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)，App 内「设置 → 开源声明」中也可查看。

| 项目 | 许可证 | 用途 |
| --- | --- | --- |
| [swift-markdown](https://github.com/swiftlang/swift-markdown) | Apache-2.0 | Markdown 解析 |
| [swift-cmark（cmark-gfm）](https://github.com/swiftlang/swift-cmark) | BSD-2-Clause（部分文件为 MIT） | Markdown 解析 |
| [math.js](https://www.npmjs.com/package/mathjs) | Apache-2.0 | 数学计算 |
| [Chart.js](https://www.npmjs.com/package/chart.js) | MIT | 图表 |
| [simple-statistics](https://www.npmjs.com/package/simple-statistics) | ISC | 统计计算 |
| [Papa Parse](https://www.npmjs.com/package/papaparse) | MIT | CSV 读写 |
| [ExcelJS](https://www.npmjs.com/package/exceljs) | MIT | Excel 读写 |
| [docx](https://www.npmjs.com/package/docx) | MIT | Word 生成 |
| [PptxGenJS](https://www.npmjs.com/package/pptxgenjs) | MIT | PowerPoint 生成 |
| [pdf-lib](https://www.npmjs.com/package/pdf-lib) | MIT | PDF 处理 |
| [JSZip](https://www.npmjs.com/package/jszip) | MIT（原为 MIT 或 GPL-3.0-or-later，选用 MIT） | ZIP 读写 |
| [sql.js](https://www.npmjs.com/package/sql.js) | MIT | SQLite 读写 |
| [js-yaml](https://www.npmjs.com/package/js-yaml) | MIT | YAML 读写 |
| [Emscripten](https://github.com/emscripten-core/emscripten)、[musl libc](https://musl.libc.org) | MIT 或 NCSA；MIT | 编译 sql.js 时带入 |

---

# English

## Overview

Hesper connects to the model service you configure yourself: official APIs, relay services, self-hosted servers, or local models running on a computer on the same local network. Beyond chat, it can use tools on the phone to get things done: run code, read and write files, operate a built-in browser, create reminders and alarms, and search past conversations. By default, it asks for your confirmation before actions such as reading or writing files, opening web pages, or creating reminders.

The app does not go through any server run by the developer: messages are sent only to the model provider you set up, and conversations, memories and files stay on the device.

### App Store edition

**Hesper Agent** on the App Store is built and published by the author of this repository from the same code, and is available **only on the China mainland App Store**. It has passed App Review and completed the China app filing (ICP), and can be downloaded from the App Store.

- Basic chat, long-term memory and image generation are free; Agent mode is a one-time in-app purchase.
- You need your own API key; model usage is billed by the provider you choose.
- Open-source releases are stable versions; the latest is 1.9 (build 2). Source snapshots and release notes for each version are listed under [Releases](../../releases). Revenue from the App Store edition funds continued development.

[App Store: Hesper Agent](https://apps.apple.com/cn/app/id6830583336)

## Features

### Model services

- 10 request formats: OpenAI Responses, OpenAI Chat Completions, Anthropic Messages, Gemini GenerateContent, DashScope (Alibaba Cloud Model Studio) text and multimodal chat, plus the image generation APIs of OpenAI, Gemini, DashScope Qwen Image and DashScope Wan.
- Works with official APIs, relay services, self-hosted servers and local models (such as LM Studio and Ollama).
- Automatically detects whether a model supports image input, extended thinking, web search and other capabilities.
- You can test a model while setting it up; unfinished configurations are kept as drafts.
- Several conversations can generate at the same time.

### Agent tools

- **Code execution**: JavaScript written by the model runs in an isolated, offline sandbox with bundled libraries such as math.js and simple-statistics, for exact calculation and data analysis.

  <img src="文档/截图/code-regression.png" width="260" alt="Running code for a linear regression">

- **Charts and interactive content**: SVG vector graphics, Chart.js charts, and draggable, tappable interactive widgets and mini-games, shown directly in the conversation.

  <img src="文档/截图/widget-island.png" width="260" alt="SVG 3D floating island"> <img src="文档/截图/widget-gomoku.png" width="260" alt="Gomoku mini-game"> <img src="文档/截图/svg-pelican.png" width="260" alt="SVG pelican riding a bicycle">

- **Files**: reads, edits and creates files in more than ten formats, including Excel, Word, PowerPoint, PDF and CSV, with preview and export.

  **Virtual folder**: Hesper creates a virtual folder inside the app for each conversation. You can import copies of files from the iOS Files app. Subject to your permissions, the agent can read, edit and create files, and you can preview or export the results in Hesper. By default, the agent's file tools can only access the current conversation's folder. You can enable cross-conversation read and write access in Settings.

  <img src="文档/截图/file-excel-chat.png" width="260" alt="Organizing an Excel file in a conversation"> <img src="文档/截图/file-folder.png" width="260" alt="Conversation folder">

- **Built-in browser**: the model can open web pages, click, fill in forms and turn pages. Every step is visible, and you can take over at any time. Sign-ins, payments and verification codes are left to you. The model checks email before sending it. The app does not prompt for every send. Links in email and local network access have separate permission checks.

  <img src="文档/截图/browser-takeover.png" width="260" alt="Built-in browser handing the password step to the user">

- **Reminders and alarms**: adds items to the system Reminders app and sets system alarms (alarms require iOS 26 or later).

  <img src="文档/截图/reminders-alarm.png" width="260" alt="Creating a reminder and an alarm">

- **Conversation management**: conversation folders and search across conversations.

  <img src="文档/截图/search-history.png" width="260" alt="Searching across conversations">

### Conversations and memory

- Long-term memory is stored on the device and can be viewed, edited and deleted.

  <img src="文档/截图/memory.png" width="260" alt="Long-term memory">

- Long conversations are compacted automatically, while the original messages are kept in full.

  <img src="文档/截图/context-compression.png" width="260" alt="Continuing after context compaction">

- Messages can be edited and resent, and answers can be regenerated, with multiple versions kept.
- Photos are taken with the system camera and can be cropped and marked up afterwards.
- Markdown, LaTeX formulas, code highlighting and tables are laid out live while the answer streams.

### Security and privacy

- Tool permissions can be set per category to "Ask" or "Always allow"; a tool set to always allow still asks for confirmation the first time it is used.

  <img src="文档/截图/tool-permissions.png" width="260" alt="Tool permissions"> <img src="文档/截图/ask-before-upload.png" width="260" alt="Asking before uploading a file">

- API keys are stored in the iOS Keychain.
- There is no backend service, and the developer collects no data.
- AI-generated content may contain errors; please verify important information yourself.

## Technical highlights

- **UI**: mainly SwiftUI. Performance-sensitive parts such as long text, tables and code blocks are built with UIKit and TextKit 2, drawn in chunks, and only content near the screen keeps its rendered result.
- **Markdown and formulas**: Markdown is parsed with swift-markdown (cmark-gfm). LaTeX formulas are parsed, typeset and drawn by `FormulaEngine`, a local package in this repository (Core Text / Core Graphics), without a web engine.
- **Code sandbox**: based on the system WKWebView and run in a separate process. Content rules block all network requests, with a Content Security Policy as a second layer; storage is non-persistent, and the sandbox is torn down on timeout. The JavaScript libraries ship with the app and work offline.
- **Storage**: conversations are stored in an on-device SQLite database; API keys are stored in the Keychain.
- **Dependencies**: the only Swift packages are swift-markdown and swift-cmark. No analytics or advertising SDKs.
- **Tests**: regression tests live in `ios开发/tests/` and run in the simulator, covering streaming display, interaction and rich-text layout.

## Building

Requirements: macOS with Xcode 27.2 (iOS 27.2 SDK). The app supports iOS 17 and later.

1. Open `ios开发/Wenxia.xcodeproj` (Wenxia is the project's early internal name). The swift-markdown package is downloaded automatically; `ios开发/FormulaEngine` is the local formula typesetting package.
2. In Signing & Capabilities, choose your own development team and change the Bundle ID to your own.
3. Select an iPhone or a simulator and run.

Notes:

- The repository uses the development configuration; see the next section for how it differs from the App Store edition. The App Store edition is generated from the same code by `ios开发/scripts/make-release.py`, which turns on `AppEdition.releaseBuild`, switches to the official Bundle ID and name, and builds with the Release configuration (no Debug code).
- The build, install and regression scripts in `ios开发/scripts/` were written for the author's own machine; replace placeholders such as `<项目根目录>` (project root) and `<设备 UDID>` (device UDID) with your own values.
- Run the regression tests with `ios开发/scripts/run-verification.py`.

### Development build vs. App Store edition

| | Development build (this repository's default) | App Store edition |
| --- | --- | --- |
| Agent mode | No purchase needed | One-time in-app purchase |
| Background keep-alive | Yes (Debug configuration only) | No |
| Diagnostic switches | Yes | No |
| Bundle ID | `local.wenxia.app` | Official ID |

**Background keep-alive**: iOS usually lets an app keep running for only about 30 seconds after it moves to the background, then suspends it, which interrupts any answer being generated. The development build has a location-based keep-alive switch under Settings → Background & Notifications (「后台与提醒」, on by default): when the app leaves the foreground while an answer is being generated, it turns on the lowest-accuracy location updates (about 3 km) so that the system does not suspend the app, and turns them off as soon as the app returns to the foreground or the answer finishes. The location data is never used, stored or sent.

**Why the App Store edition does not have it**: App Store Review Guideline 2.5.4 says background services may only be used for their intended purposes (background location only for location-related features). App Review asked for background location to be removed from the App Store edition, so it does not include this feature. All related code is inside `#if DEBUG`; the background location permission is declared only in `ios开发/Wenxia/Info-Dev.plist`, which the Debug configuration uses; an app built with the Release configuration contains no location code and no location permission text. In the App Store edition, generation stops about 30 seconds after the app moves to the background; "Keep screen on while answering" (「回答时屏幕不锁」) is on by default, so the screen does not lock automatically while an answer is being generated. If you publish your own build, keep this review rule in mind as well.

## Development records

All requirements, issues and decisions since day one are recorded in [`文档/`](文档/) and published as they are, with only content involving personal information removed. The documents are in Chinese.

- [Project overview](文档/README.md): current progress and what each batch delivered
- [Issue list](文档/问题清单.md): how each requirement and issue went from first report to completion
- [Decision index](文档/决策目录.md): the date, reason and status of each decision
- [Open issues](文档/待解决.md): issues not yet resolved
- [Open-source notes](文档/开源说明.md): how the open-source edition differs from the author's local copy, and what was removed
- [Release notes](文档/版本说明/): changes in each released version

Links in the documents that point to test records, backups and App Store submission materials do not work, because those are not included in the repository.

## Contributing

- Questions, bug reports and suggestions are welcome in Issues.
- Pull requests are not merged. This project is built the way I picture it, and many details reflect my own ideas and taste, which I'd like to keep. I also work on it alone and don't have time to review pull requests. Ideas and suggestions are welcome in Issues.

## License

The code and documentation written by the author in this repository are released under the **GNU General Public License, version 3 or any later version (GPL-3.0-or-later)**. See [LICENSE](LICENSE) for the full text.

In short: you may use, modify and redistribute it, including for a fee; but if you redistribute it (including modified versions), you must also release it under the GPL and provide the source code.

- Hesper Agent on the App Store is published by the author, who holds the full copyright to this code.
- Third-party components are used under their own licenses; see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
- Name and icon: under GPL-3.0 section 7(e), this license does not grant the right to use the names "Hesper" and "Hesper Agent" or the app icon. Please use a different name and icon if you publish a modified version.

## Acknowledgements

Many thanks to the following open-source projects and their authors and maintainers. The full list of 141 components (including their own dependencies), licenses and copyright notices is in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md), and can also be viewed in the app under Settings → Open-source notices (「开源声明」).

| Project | License | Used for |
| --- | --- | --- |
| [swift-markdown](https://github.com/swiftlang/swift-markdown) | Apache-2.0 | Markdown parsing |
| [swift-cmark (cmark-gfm)](https://github.com/swiftlang/swift-cmark) | BSD-2-Clause (some files MIT) | Markdown parsing |
| [math.js](https://www.npmjs.com/package/mathjs) | Apache-2.0 | Math |
| [Chart.js](https://www.npmjs.com/package/chart.js) | MIT | Charts |
| [simple-statistics](https://www.npmjs.com/package/simple-statistics) | ISC | Statistics |
| [Papa Parse](https://www.npmjs.com/package/papaparse) | MIT | CSV reading and writing |
| [ExcelJS](https://www.npmjs.com/package/exceljs) | MIT | Excel reading and writing |
| [docx](https://www.npmjs.com/package/docx) | MIT | Word document generation |
| [PptxGenJS](https://www.npmjs.com/package/pptxgenjs) | MIT | PowerPoint generation |
| [pdf-lib](https://www.npmjs.com/package/pdf-lib) | MIT | PDF processing |
| [JSZip](https://www.npmjs.com/package/jszip) | MIT (dual-licensed MIT or GPL-3.0-or-later; MIT chosen) | ZIP reading and writing |
| [sql.js](https://www.npmjs.com/package/sql.js) | MIT | SQLite reading and writing |
| [js-yaml](https://www.npmjs.com/package/js-yaml) | MIT | YAML reading and writing |
| [Emscripten](https://github.com/emscripten-core/emscripten), [musl libc](https://musl.libc.org) | MIT or NCSA; MIT | Included when building sql.js |
