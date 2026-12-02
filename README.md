<p align="center">
  <img src="文档/截图/icon.png" width="128" height="128" alt="Hesper 图标">
</p>

<h1 align="center">Hesper</h1>

<p align="center">
  <b>AI 不该只会聊天。</b><br>
  改表格、写文档、查网页、算数据、画图、定闹钟，说完就动手，做完给你看。动手之前，先问过你。
</p>

<p align="center">
  iPhone 上的 AI 助手 · 接你自己的模型 · 开发者没有服务器 · GPL-3.0 开源
</p>

<p align="center">
  <a href="https://apps.apple.com/cn/app/id6830583336">App Store：Hesper Agent</a> ·
  <a href="#自己编译">自己编译</a> ·
  <a href="THIRD-PARTY-NOTICES.md">开源组件与致谢</a> ·
  <a href="#english">English</a>
</p>

## App Store 上的 Hesper Agent

App Store 上的 **Hesper Agent** 就是用这个仓库的代码做的，和这个仓库是**同一个作者**。不想自己编译，直接去 App Store 下载就行（目前在中国区上架）：

**[App Store：Hesper Agent](https://apps.apple.com/cn/app/id6830583336)**

- 基础对话、长期记忆、生图免费用。
- 「Agent 模式」（运行代码和画图、小部件和小游戏、浏览器、对话文件夹、提醒和闹钟、跨对话搜索）在 App 里一次性购买，永久使用。买它就是对作者最直接的支持。
- 需要自备 API Key，费用由你选的服务商收取。

## 截图

| | |
| --- | --- |
| ![说一句，做个游戏、画幅画](文档/截图/01.jpg) | ![画面还能动起来](文档/截图/02.jpg) |
| ![改文件、算数据，交给它](文档/截图/03.jpg) | ![合同、报价单，它读得懂](文档/截图/04.jpg) |
| ![说一句，记进提醒事项](文档/截图/05.jpg) | ![说一句，帮你定闹钟](文档/截图/06.jpg) |
| ![拿不准先问，动手前也问](文档/截图/07.jpg) | ![看得见、能接手的浏览器](文档/截图/08.jpg) |
| ![越聊越懂你](文档/截图/09.jpg) | ![拖一下，数就重算](文档/截图/10.jpg) |

## 能做什么

**动手之前，先问过你**
- 读文件、改文件、打开网页、建提醒前，先问你
- 登录、支付、验证码，交给你自己来
- 拿不准时先问你，给出选项让你选

**文件：读得懂，也改得动**
- 表格、文档、幻灯片、PDF 等十多种格式，能读、能改、能生成新文件
- 在手机上本地解析文档，用代码精确计算
- 写好自动检查，能预览、能导出

**提醒和闹钟，说一句就定好**
- 写进系统「提醒事项」
- 定系统闹钟，到点就响（闹钟需要 iOS 26 及以上）

**画出来的东西，能动，也能玩**
- 曲线、图表、示意图，SVG 矢量图放大不糊
- 能拖、能点的交互图，拖一下就有反应
- 再进一步就是小游戏，还能做动画在对话里播放

**浏览器你看得见，也接得住**
- AI 自动打开网页、点按钮、填表、翻页
- 每一步都看得见，随时可以接手

**越聊越懂你**
- 长期记忆存在本机，可改可删
- 跨对话搜索，找回以前聊过的内容
- 长对话自动压缩，原文一条不删
- 编辑、重发，保留多个版本的回答

**你的模型，你做主**
- 接官方接口、中转站、自建服务，支持十种请求格式
- 也能接自己电脑上的本地模型（例如 LM Studio、Ollama），不用云端服务
- 自动探测模型能不能看图、深度思考、联网
- 接图像模型，对话里直接出图
- 多个对话同时进行

## 没有服务器，东西都在你手机上

- 开发者没有服务器，不收集你的数据。消息只发给你自己设置的 AI 服务商。
- API Key 存在系统钥匙串。
- AI 写的代码在断网的沙箱里运行。
- AI 生成的内容可能有误，重要信息请自己核实。

## 自己编译

需要一台 Mac 和 Xcode 27.2（iOS 27.2 SDK）。App 最低支持 iOS 17。

1. 打开 `ios开发/Wenxia.xcodeproj`（工程内部叫 Wenxia，是早期的名字）。Swift 包 swift-markdown 会自动下载；`ios开发/FormulaEngine` 是本地的公式排版包。
2. 在 Signing & Capabilities 里选你自己的开发团队，把 Bundle ID 换成你自己的。
3. 选你的 iPhone 或模拟器，运行。

说明：

- 仓库里是开发版配置：`ios开发/Wenxia/Services/AgentPurchase.swift` 里 `AppEdition.releaseBuild = false`，不显示购买页，另有诊断开关。Debug 配置还带一个只给开发版用的后台定位保活。App Store 版由 `ios开发/scripts/make-release.py` 从同一份代码生成：打开 `releaseBuild` 开关、换上正式的 Bundle ID 和名字，用 Release 配置编译（不带 Debug 里的代码）。
- `ios开发/scripts/` 里的编译、装机、回归脚本按作者自己的环境写，里面的 `<项目根目录>`、`<设备 UDID>` 等要换成你自己的。
- 回归测试在 `ios开发/tests/`，用 `ios开发/scripts/run-verification.py` 跑。

## 一路怎么做过来的

从第一天起的需求、问题和决定都记在 [`文档/`](文档/) 里，原样放出来，只删了涉及个人信息的行：

- [项目总览](文档/README.md)：做到哪了，每批交付了什么
- [问题清单](文档/问题清单.md)：每个需求和问题从提出到做完的全过程
- [决策目录](文档/决策目录.md)：每一条是哪天定的、为什么
- [待解决](文档/待解决.md)：现在还没解决的事
- [开源说明](文档/开源说明.md)：开源版和作者本机那份差在哪、去掉了什么
- [版本说明](文档/版本说明/)：每个上架版本改了什么

文档里指向测试记录、备份、上架材料的链接打不开，因为这些没放进仓库。

## 参与

- 欢迎在 Issues 里提问题、报 bug、提建议。
- 目前**不合并别人写的代码**（Pull Request）：App Store 版也用这份代码，收别人的代码要另外取得授权。详见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 许可证

本仓库里作者自己写的代码和文档，按 **GNU 通用公共许可证第 3 版或任何更新版本（GPL-3.0-or-later）** 发布，全文见 [LICENSE](LICENSE)。

简单说：可以用、改、再发布，也可以收费；但只要再发布（包括改过的版本），就必须同样按 GPL 开源并附上源码。

- App Store 上的 Hesper Agent 由作者本人发布，作者拥有这些代码的全部版权。
- 第三方组件按各自的许可证使用，见 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)。
- 名称和图标：按 GPL-3.0 第 7 条第 (e) 项，本许可证不授予使用「Hesper」「Hesper Agent」名称和 App 图标的权利。发布改版请换一个名字和图标。

## 致谢

感谢下面这些开源项目和它们的作者、维护者。完整的 141 个组件（含各自带进来的依赖）、许可证和版权声明见 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)，App 里「设置 → 开源声明」也能看到。

| 项目 | 许可证 | 在 App 里做什么 |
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
| [Emscripten](https://github.com/emscripten-core/emscripten)、[musl libc](https://musl.libc.org) | MIT 或 NCSA；MIT | 编译 sql.js 时带进来 |

## English

**Hesper** is an AI assistant app for iPhone, written in SwiftUI. You bring your own model: official APIs, relay services, self-hosted servers, or local models on your own computer (e.g. LM Studio, Ollama). In Agent mode it runs code in an offline sandbox, draws charts and interactive widgets, reads and writes files (Excel, Word, PowerPoint, PDF), drives a built-in browser you can watch and take over, creates reminders and alarms, and searches past chats. It asks before it acts. There is no server: the developer collects no data, and API keys stay in the iOS Keychain. The app UI and the docs are in Chinese.

- **Hesper Agent** on the App Store (China region) is built from this repository by the same author.
- Licensed under **GPL-3.0-or-later**, see [LICENSE](LICENSE). Under GPL-3.0 section 7(e), the names "Hesper" and "Hesper Agent" and the app icon are not licensed; please rename and re-icon any fork you distribute.
- Third-party components keep their own licenses, see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md). Many thanks to their authors.
- Issues are welcome. Pull requests are not merged for now.
