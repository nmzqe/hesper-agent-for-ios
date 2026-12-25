<p align="center">
  <img src="文档/截图/icon.png" width="112" height="112" alt="Hesper 图标">
</p>

<h1 align="center">Hesper</h1>

<h3 align="center"><a href="README.en.md">🌐 Switch to English →</a></h3>

<p align="center">
  <strong>原生 iOS Agent</strong><br>
  Hesper 是一款用 Swift 编写的原生 iOS Agent，接入你自己配置的模型服务，在 iPhone 和 iPad 上调用工具完成任务。
</p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS%20%7C%20iPadOS-17%2B-1C1C1E?style=flat-square" alt="iOS | iPadOS 17+">
  <img src="https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6">
  <img src="https://img.shields.io/badge/UI-SwiftUI%20%2B%20UIKit-0A60C8?style=flat-square" alt="SwiftUI + UIKit">
  <img src="https://img.shields.io/badge/后端-无-2E7D32?style=flat-square" alt="无后端服务">
  <img src="https://img.shields.io/badge/license-GPL--3.0--or--later-8A5A2B?style=flat-square" alt="GPL-3.0-or-later">
</p>

<p align="center">
  <a href="https://apps.apple.com/cn/app/id6830583336">App Store（中国大陆）</a> ·
  <a href="../../releases">下载源码</a> ·
  <a href="#功能介绍">功能介绍</a> ·
  <a href="文档/功能详解.md">功能详解</a> ·
  <a href="#技术细节解析">技术细节解析</a>
</p>

## 简介

Hesper 接入用户自己的模型服务（官方接口、中转服务、自建服务，或同一局域网内电脑上运行的本地模型）。除对话外，它可以在 iPhone、iPad 上调用工具完成任务：运行代码、读写文件、操作内置浏览器、创建提醒和闹钟、检索历史对话。读写文件、打开网页、创建提醒等操作默认在执行前请求用户确认。

Hesper 是原生 iOS 应用，不是网页套壳，也没有使用跨平台框架。界面以 SwiftUI 为主，长文本、表格、代码块等对性能敏感的部分使用 UIKit 和 TextKit 2 实现；提醒、闹钟、相机、密钥存储和网页分别使用系统的 EventKit、AlarmKit、相机、钥匙串和 WebKit；LaTeX 公式由项目自研的 `FormulaEngine` 排版绘制，不依赖网页引擎。

App 不经过开发者的服务器：消息只发送给用户自己设置的模型服务商，对话、记忆和文件都保存在本机。

### App Store 版

App Store 上的 **Hesper Agent** 由本仓库作者用同一份代码构建并发布，**只在中国大陆 App Store 上架**。它已通过苹果审核并完成 App 备案，可以在 App Store 下载。

> 很抱歉，因为测试的疏忽，我没有及时发现 2.0 在 iOS 17、18 上一打开就闪退的致命问题，用 2.0 源码自己编译的也一样。对此，我作为开发者表示深深的歉意。2.1 已经修复，上架后更新就能正常打开。

- 基础对话、长期记忆、图片生成免费；Agent 模式为一次性内购。
- 需要自备 API Key，模型调用费用由所选服务商收取。
- 开源版放出的是已经稳定的版本，目前到 2.0（2）；各版本的源码快照和更新说明见 [Releases](../../releases)。App Store 版的收入用于支持项目持续开发。

## 功能介绍

### 模型接入

- 支持 10 种请求格式：Responses、Chat Completions、Messages、GenerateContent 等文本接口，以及多种图片生成接口。
- 可接入官方接口、中转服务、自建服务和局域网内的本地模型。
- **能力探测**：选好模型后，App 先查自带的表，定不下来的再发几个很小的测试请求，看它能不能看图、能不能深度思考、能不能联网搜索、支持哪些参数。参数、图片、联网各有「自动探测 / 手动指定 / 不传入」三种选法。探测结果拿不准时显示「未知」，不当成支持。
- 配置模型时可以先「测试模型」，失败会显示 HTTP 状态码和服务商返回的原文；没填完的配置会留成草稿。
- 思考强度设置简单，支持更多档位。
- 多个对话可以同时生成。
- **用量统计**：每次请求后记下服务商返回的 Token 数，按模型、对话和用途汇总；对话里显示缓存命中率。

### 看得见它在做什么

- **每一步先说意图。** 模型每次调用工具，都要先写一句给你看的说明，比如「我把 11 月的消费明细下载到这个对话的文件夹里」，在回答里逐字显示出来。说明不能只写「正在调用工具」，也不能带原始 JSON、报错堆栈、密钥和密码。
- **出错了说清楚。** 上一步失败，下一次调用的说明里要讲明错在哪、准备怎么改。
- **连续操作合成一行。** 在网页上连着点、填、翻页时，几步合成一行：上面是用到的工具，下面滚动显示正在做的那一步；点开能看到每一步的说明和结果。
- **动手前给你看清楚。** 询问卡写明要做什么，「详细信息」里放完整网址、要填的字、要跑的代码，全文不截断。
- **拿不准就问你。** 模型可以弹出选项跟你商量，你点一个，它接着做。

  <img src="文档/截图/ask-before-upload.png" width="260" alt="每一步的说明和上传前的询问卡"> <img src="文档/截图/store-06.png" width="260" alt="拿不准问你，动手前也问你">

### Agent 工具

- **子代理**可以分头处理任务。你能继续和主对话聊天，也能点开某个子代理看进度、补充要求或单独停止。

- **SSH** 可以在你配置的服务器上执行命令。密码和私钥保存在系统钥匙串。高危命令有独立的权限开关，开启完全权限后仍按该开关处理。

- **绘图与文件转换**支持 Three.js、D3、Matter.js 和二维码生成。AI 还可以在设备上将 PDF 转成 Word 文档。

- **代码执行**：模型编写的 JavaScript 在隔离、断网的沙箱中运行，内置 math.js、simple-statistics 等 15 个库，用于精确计算和数据分析；超时会自动停下。

  <img src="文档/截图/code-regression.png" width="260" alt="运行代码做线性回归">

- **图表与交互内容**：SVG 矢量图、Chart.js 图表，以及可拖动、可点击的交互组件和小游戏，直接显示在对话中。交互组件里的状态会存下来，重开对话还在；会动的 SVG 动画可以录成 MP4 视频，存进对话文件夹。

  <img src="文档/截图/widget-island.png" width="260" alt="SVG 3D 浮空小岛"> <img src="文档/截图/widget-gomoku.png" width="260" alt="五子棋小游戏"> <img src="文档/截图/svg-pelican.png" width="260" alt="SVG 鹈鹕骑自行车">

- **文件处理**：读取、修改和生成 Excel、Word、PowerPoint、PDF、CSV 等十余种格式的文件，支持预览和导出。

  **虚拟文件夹**：Hesper 在 App 内为每个对话提供一个虚拟文件夹。你可以从系统「文件」导入副本，让 Agent 按权限读取、编辑和生成文件，结果可以在 App 里预览或导出。Agent 的文件工具默认只访问当前对话的文件夹，可以在设置中开启跨对话读写。删掉的文件和被覆盖的旧版本进回收站，7 天内能找回。

  <img src="文档/截图/file-excel-chat.png" width="260" alt="在对话里整理 Excel"> <img src="文档/截图/file-folder.png" width="260" alt="对话文件夹">

- **内置浏览器**：模型可以打开网页、点击、填写表单、翻页、下载和上传文件，可以同时开几个网页对照着看，也能在网页邮箱里读信、写信。每一步对用户可见，用户可随时接手。登录、支付和验证码由用户自己完成。发送邮件前由模型核对，应用不会每次弹窗确认。打开邮件链接和访问局域网地址受单独的权限控制。

  <img src="文档/截图/browser-takeover.png" width="260" alt="内置浏览器，输密码时交给用户"> <img src="文档/截图/store-03.png" width="260" alt="替你上网办事，关键一步交给你">

- **提醒与闹钟**：写入系统「提醒事项」，到点由它发通知；设置系统闹钟（需要 iOS 26 及以上），静音和专注模式下也会响。已有的提醒和 Hesper 定的闹钟也能查看、修改、删除。

  <img src="文档/截图/store-05.png" width="260" alt="创建提醒和闹钟">

- **搜旧对话**：在本机搜你以前的其他对话，以前的工具记录也能搜到。模型先只拿到标题、日期和命中的一小段，要看前后文再读几条。

  <img src="文档/截图/search-history.png" width="260" alt="跨对话搜索">

### 对话与记忆

- **长期记忆**：保存你的偏好、习惯这类少量信息，存在本机，可以查看、修改和删除。默认关闭，可以全局打开，也可以只在某个对话里打开。
- **上下文压缩**：长对话接近上限时，把较早的部分整理成摘要，最近几轮原样保留，原始消息一条不删。可选自动、手动或关闭；一次回答调了很多工具、中途快满时也能先压一次再接着做。

  <img src="文档/截图/store-07.png" width="260" alt="长期记忆和上下文压缩"> <img src="文档/截图/memory.png" width="260" alt="长期记忆">

- 对话列表可以分组、多选、拖动排序，分组和收藏夹可以整块收起。
- 消息可以编辑后重新发送，回答可以重新生成，并保留多个版本。
- 回答可以打开「选择文本」页，跨段自由选择后复制、查询或翻译。
- 拍照使用系统相机，拍完可以裁剪和标注。
- Markdown、LaTeX 公式、代码高亮和表格在流式输出过程中实时排版。
- 回答还在写时屏幕不自动锁定，60 秒不碰会盖一层黑屏省电；切到后台时，可以选在每做完一步、整个回答写完时发通知；App Store 版在后台只能再写约 30 秒，到点会中断，已写的会留着，回来可以重试。
- App 被意外关掉时，没存完的回答下次打开会尽量找回。

### 安全与隐私

- 工具权限可以按类别设置为「询问」或「始终允许」；代码执行和搜旧对话默认就是「始终允许」，第一次用时会先问一次；其他默认「询问」。打开「完全权限」后，大部分工具不再逐项询问，但仍有几类需要确认，登录、密码和付款始终由用户本人完成。

  <img src="文档/截图/tool-permissions.png" width="260" alt="工具权限">

- 代码沙箱断网、不留数据；浏览器的互联网网页和局域网网页分开存登录数据，网址里带密钥、口令的不打开。
- API Key 保存在系统钥匙串。
- 没有后端服务，开发者不收集任何数据。
- AI 生成的内容可能有误，重要信息请自行核实。

## 技术细节解析

<p align="center">
  <img src="文档/截图/architecture.svg" width="860" alt="Hesper 结构图：对话界面、流式管线、Agent 循环、工具、本机存储">
</p>

### 技术速览

| 部分 | 怎么做的 | 源码 |
| --- | --- | --- |
| 界面 | SwiftUI 为主；长文、表格、代码块用 UIKit + TextKit 2 按块绘制，只留屏幕附近的绘制结果 | [`Views/`](ios开发/Wenxia/Views/) |
| 网络与流式 | 自己按字节切 SSE 事件，正文、思考、工具调用分开攒 | [`HTTPTransport.swift`](ios开发/Wenxia/Services/HTTPTransport.swift) |
| Markdown | swift-markdown（cmark-gfm）解析；写完的块转成富文本后一直复用；列表、表格、代码块边写边排，没写完的段落和公式先按纯文本显示 | [`MessageBubble.swift`](ios开发/Wenxia/Views/MessageBubble.swift) |
| 公式 | 自写 `FormulaEngine`：一次词法扫描 → 语法树 → 排版 → Core Text 绘制 | [`FormulaEngine/`](ios开发/FormulaEngine/) |
| Agent 循环 | 工具定义、意图说明、权限检查、执行、结果回传；浏览器、文件、SSH 等工具按需加载 | [`ToolCalling.swift`](ios开发/Wenxia/Services/ToolCalling.swift) |
| 上下文 | 精简版发给模型，全量档案留本机；长输出按编号取回；回答中途也能压缩 | [`ModelContext.swift`](ios开发/Wenxia/Services/ModelContext.swift) · [`CompactionEngine.swift`](ios开发/Wenxia/Services/CompactionEngine.swift) |
| 代码沙箱 | WKWebView 独立进程；内容规则拦掉全部网络，再加一层 CSP；数据不落盘，超时就销毁 | [`JavaScriptSandbox.swift`](ios开发/Wenxia/Services/JavaScriptSandbox.swift) |
| 动画转视频 | 换掉页面时钟逐帧定格截图，交给 AVAssetWriter 编 H.264，不用第三方库 | [`WidgetVideo.swift`](ios开发/Wenxia/Services/WidgetVideo.swift) |
| 浏览器 | 系统 WebKit；地址分类、互联网和局域网两个数据仓、敏感步骤交还用户 | [`WebBrowserTool.swift`](ios开发/Wenxia/Services/WebBrowserTool.swift) · [`WebBrowserPolicy.swift`](ios开发/Wenxia/Services/WebBrowserPolicy.swift) |
| 能力探测 | 先查内置表，定不下来的用很小的请求去试，拿不准按「未知」处理 | [`ParameterProbeEngine.swift`](ios开发/Wenxia/Services/ParameterProbeEngine.swift) |
| 存储 | 自己封装的 SQLite；出字时存草稿，启动时找回没存完的回答；API Key 在钥匙串 | [`ConversationDatabase.swift`](ios开发/Wenxia/Services/ConversationDatabase.swift) · [`KeychainStore.swift`](ios开发/Wenxia/Services/KeychainStore.swift) |
| 系统能力 | EventKit 提醒事项、AlarmKit 闹钟、系统相机、WebKit | [`RemindersTool.swift`](ios开发/Wenxia/Services/RemindersTool.swift) · [`AlarmsTool.swift`](ios开发/Wenxia/Services/AlarmsTool.swift) |
| 测试 | 模拟器里跑的回归测试，覆盖流式显示、交互、富文本排版 | [`tests/`](ios开发/tests/) |

### 1. 流式输出：接收、出字、滚动各管各的

模型的回答是一点点到的。一次网络回调可能只到半个汉字，也可能一次塞进好几条 SSE 事件。`HTTPTransport` 先按字节攒到完整的一行，再按 UTF-8 解码，把同一事件的多行 `data:` 拼起来交给协议层。正文和思考分开攒；工具调用到了，先把前面没交出去的文字交掉。

出字是另一条时间线：按最近的输入速度和屏幕上还积压多少字，决定每次放出多少。第一段尽快出现，突然来一大段时平滑追上。Markdown 不会每来一个字就把全文重新解析：没写完的段落、公式、引用先当纯文本显示，等边界确定了再交给富文本排版。列表、表格、代码块一开头就按富文本边写边排，表格写完一行收一行。排好的块一直复用。

滚动也不跟着网络跳。你一碰屏幕或列表还在惯性滑动，App 就不再写自动滚动的位置，但新行的高度照常提交：阅读位置归你的手指，回答照样往下长。

- [SSE 字节与事件解析](ios开发/Wenxia/Services/HTTPTransport.swift) · [流式增量与工具边界](ios开发/Wenxia/Services/OpenAIClient.swift) · [Markdown 安全边界](ios开发/Wenxia/Views/MessageBubble.swift) · [滚动与行高](ios开发/Wenxia/Views/PreparedConversationList.swift)
- 回归用例：[流式管线](ios开发/tests/StreamingPipelineRegression.swift) · [边界情况](ios开发/tests/StreamingBoundaryRegression.swift)

### 2. Agent 循环：先说意图，按需加载工具

一次回答里，模型可以连续调用工具：App 执行、把结果交回去，模型看完再决定下一步，直到它认为做完了。App 不限制调用次数，你随时可以点停止。

**意图是工具参数的一部分。** 除了读取技能的几个工具，每个工具的参数里都有必填的 `user_message`：一句给用户看的说明。系统提示里写明了它的规矩：要具体，不能只写「正在调用工具」；上一次失败了要说清原因和改法；不能带 JSON、报错堆栈、密钥、密码。这句话不放在参数列表里给你看，而是作为回答的一行逐字显示；连续的网页操作按调用编号把「说明 + 状态」配成一步，合成一行滚动显示。

**工具按需加载。** 每次请求只带常用的几个工具，比如运行代码、问你，开了记忆时还有记忆工具。浏览器、对话文件、提醒和闹钟、查询历史记录、SSH 和子代理等工具，平时只露出一个「读取技能」的入口（`load_browser_skill` 等）。模型调用它以后，App 才把这一套工具和使用规则加进后面的请求。工具说明少了，上下文省下来，模型也不容易选错工具。

**执行前过权限。** 每次调用先查这一类工具是「询问」还是「始终允许」，再看是不是「完全权限」也要问的那几类。要问的就出询问卡，你选允许一次、这个对话始终允许、所有对话始终允许、不允许，或者写一句别的要求，App 再执行或把你的意思告诉模型。

- [工具定义与按需加载](ios开发/Wenxia/Services/ToolCalling.swift) · [意图说明的规则](ios开发/Wenxia/Services/MemoryStore.swift) · [说明行和网页步骤的显示](ios开发/Wenxia/Views/MessageBubbleChrome.swift)

### 3. 每个对话一个文件夹，读写先声明

Agent 模式下发进对话的文件会放进这个对话自己的文件夹。模型可以列出文件，用 `read_file`、`write_file` 或 `process_files` 处理。别的对话的文件默认看不到，要在设置里单独打开。浏览器下载、上传也只在当前对话的文件夹里。

`process_files` 不会把文件路径直接交给 JavaScript。Swift 先按 `read_files` 准备好输入，按 `write_files` 检查能写出哪些名字、能不能覆盖，脚本只能通过 `wx.files` 读写。脚本想写一个没声明过的文件，整次执行失败，前面写好的也不落盘；事先不知道会写出哪些文件时，可以声明成 `*`，这时同名的旧文件不会被覆盖。成功后才写回；Office 文件还会检查压缩包和 XML 是否完整。覆盖已有文件要明说，旧版本进回收站，7 天内能找回。

```js
// write_files 里只声明了 "先写的.txt"
wx.files.write("先写的.txt", "1")
wx.files.write("没声明.txt", "2") // 整次失败，上一行写的也不会写回
```

- [对话文件夹与路径检查](ios开发/Wenxia/Services/ConversationFiles.swift) · [文件工具与写回规则](ios开发/Wenxia/Services/ConversationFileTools.swift)

### 4. 一段对话，两份上下文

**本机全量档案**：原始消息、附件、回答的各个版本、工具参数和结果、图片都在。压缩上下文不删任何东西：记录在 SQLite 里，附件原文在文件夹里。

**发给模型的精简版**：按当前这个回答分支整理。压缩后最近 3 轮原样保留，更早的变成摘要，附上工具编号、状态和一句说明。工具输出太长时，模型先只看到开头、结尾、总行数和查询提示，要中间的再用 `retrieve_tool_history` 按编号分段取回；压缩前的原话用 `retrieve_context` 查，压缩过的图片按编号取回。

所以一段 JavaScript 打印了 300 行，模型第一次可能只拿到截断的结果和编号 `tool_001`，要看第 150 行时再去档案里取。重新生成回答以后，旧分支的工具编号也取不到新分支的数据。

**回答做到一半也能压缩。** 一次回答调了很多工具，上下文会一路涨。每轮工具做完、发下一次请求前，App 按这几条决定：

- 剩下的空间不够再来一批（按这次回答里涨得最多的一批算，至少 1 万 token）：直接压缩。
- 超过压缩线 5 个百分点：不管进度，压缩。
- 刚到压缩线：在下一次请求里问一句进度，模型下次调工具时在 `progress` 里填「差一点」或「差不少」。差一点就让它先做完；差不少或没填就压缩。
- 压完从头算，再到线还会再问一次。

源码：[上下文构建](ios开发/Wenxia/Services/ModelContext.swift) · [压缩策略和中途压缩](ios开发/Wenxia/Services/CompactionEngine.swift) · [工具记录查询与分支检查](ios开发/Wenxia/Services/ToolCalling.swift)

<p align="center">
  <img src="文档/截图/context-compression.png" width="240" alt="长对话压缩后接着聊">
</p>

### 5. 代码沙箱、小部件和动画转视频

`run_javascript` 的代码跑在一个看不见的 `WKWebView` 里，由系统提供隔离环境，内置库随 App 分发：

- **单独进程**：网页内容跑在系统的 WebContent 进程里，死循环、吃内存不会拖垮 App。
- **断网**：内容规则（`WKContentRuleList`）拦掉全部请求，只放行 `data:`、`blob:`、`about:`；页面没有来源，再加一层 CSP（`connect-src 'none'`）兜底，任何导航都不放行。
- **不留数据**：用不落盘的数据仓。超时或你点停止，就把整个网页视图拆掉。
- **结果**：`return` 的值转成 JSON（`Map`、`Set`、`Date`、DOM 节点都转成能读的样子），连同 console 输出和报错一起交回模型。

要出画面的代码（图表、小部件），App 等页面渲染稳定（字体、图片加载完，内容大小连续几次不变，最多再等 2.5 秒），按实际内容定大小（最大 1024），再截图。可交互的小部件里的 `localStorage` 换成 App 自己的一份，每个小部件单独存，重开对话还在。

**动画转 MP4 不是录屏。** 只有自己会动、不能操作的页面才能转。录之前把页面里的时钟换成假的（`requestAnimationFrame`、`setTimeout`、`setInterval`、`performance.now`、`Date`），SMIL 动画用 `setCurrentTime`、CSS 和 Web Animations 用 `currentTime` 定到每一帧的时间；定好一帧截一张，交给系统的 `AVAssetWriter` 编成 H.264。手机再慢也不掉帧，时长是准的，只是录的时间可能比视频长。

- [沙箱](ios开发/Wenxia/Services/JavaScriptSandbox.swift) · [代码工具与小部件](ios开发/Wenxia/Services/AdvancedTools.swift) · [动画转视频](ios开发/Wenxia/Services/WidgetVideo.swift)

### 6. 浏览器：搜索、网页、接手分三层，安全规则按字面查

- **默认搜索引擎由你选，模型也能换。** 设置里可以把必应、百度、谷歌、搜狗、360 搜索或 DuckDuckGo 设成默认，没改过就是必应。模型用 `open_web_page(search:)` 时只给关键词，App 用默认的那家打开结果页；结果不合适，模型可以换关键词，也可以自己打开别家的搜索网址，不限于这几家。
- **网页跑在系统 WebKit 里。** `WKWebView` 加载真实网页，交给模型的是标题、正文和带编号的可操作元素。可以同时开几个网页（每个有编号 `p1`、`p2`），一个对话最多 6 个，全 App 最多 10 个，超了先关最久没用的，10 分钟没用的自动拆掉。
- **你随时能接手。** 遇到密码、验证码、付款或需要你判断的地方，Agent 停下来把网页交给你。你点「好了，交还」后，App 重新读一遍你最后看到的页面，旧的元素编号和没做完的操作全部作废，模型按新页面决定下一步。

安全规则都按网址字面查，每次导航（点链接、跳转、iframe）都查，加载完再核对一次最终网址：

- 只开 `http` 和 `https`。网址里带账号密码、或带着像密钥、口令的参数（`token`、`password` 这类）的不开，免得把对话里的秘密带出去。
- 地址分三类：普通域名照开；纯数字地址和 `.local`、`.home.arpa` 这类本地名字，每个对话第一次开都要问你；云服务的元数据地址、链路本地地址、写法不标准的 IP 一律不开。
- 互联网网页和局域网网页各用一份数据仓，cookie 和存储互相看不到。互联网网页想跳进局域网，当场问你。
- 登录状态只在 App 自己的数据仓里，模型拿不到 cookie。在登录过的网站上购买、下单，默认先问你；付款始终由你自己来。提交、发送或删除前由模型检查，有疑问时再询问你。
- 网页按钮或链接触发的下载会先暂存。Agent 按网页下载权限将文件保存到当前对话的文件夹。

已知限制：域名不先解析成 IP 再查（开着代理时会把所有域名解析成假地址，一查全拦），所以偷偷指向局域网的域名拦不住，靠询问和「密码只能你自己输」兜底。

- [搜索引擎与网页工具定义](ios开发/Wenxia/Services/WebBrowserToolDefinitions.swift) · [WebKit 页面、数据仓和安全措施](ios开发/Wenxia/Services/WebBrowserTool.swift) · [地址分类](ios开发/Wenxia/Services/WebBrowserPolicy.swift) · [网页上的操作和敏感步骤](ios开发/Wenxia/Services/WebBrowserInteraction.swift)

### 7. 自己写的公式引擎

模型回答里的 LaTeX 公式不交给网页渲染，由仓库里的本地 Swift 包 `FormulaEngine` 处理：一次词法扫描、一次语法解析得到公式的语法树，再一次测量排版、一次绘制，结果是一块透明的公式图层，和正文一起参与 TextKit 排版和滚动。矩阵、对齐环境、化学式这些常见写法都有单元测试。

- [解析](ios开发/FormulaEngine/Sources/WenxiaFormula/FormulaParser.swift) · [排版](ios开发/FormulaEngine/Sources/WenxiaFormula/FormulaLayout.swift) · [设计说明](ios开发/FormulaEngine/公式解析.md)

### 8. 模型能力：先查表，再猜，剩下的试

同一个模型名，换个服务商、网址或请求格式，支持的东西可能就不一样；中转站还可能不转发某些参数。所以 App 三样一起用：

- **查表**：App 自带几张手动维护的表。上下文和输出长度按模型名查；能不能看图、思考和联网用什么写法，要接口地址和请求格式都对得上才算，换了地址就不套用。能不能看图，表里有明确结论的直接用，不发请求去试。
- **猜**：上下文长度表里没有，就看名字：名字里写没写长度，是不是已知系列的下一代，属于哪个系列；都看不出来按 200,000 算。思考和联网，名字只用来排先试哪种写法，不能证明支持。
- **试**：还定不下来的，对「配置 + 请求格式 + 模型」这一组实际发很小的请求去试：内容尽量短，思考等级调到最低，能关思考就关掉再试。

服务商在模型列表或报错里给了真实的上下文长度，就以它为准；正式聊天时明确拒绝了某个参数，App 会记下来，以后不再发。你自己手动填的长度最优先。

有的中转站参数没生效也回「成功」，这种结果 App 认不出来，就显示「未知」或「不确定是否支持」，不当成支持。用量也一样：默认用服务商报回来的 Token 数；有的中转站报的数不对（比如把命中缓存的部分从输入里减掉了），可以改成本机按字数估算，免得自动压缩一直不触发。

- [看图的表](ios开发/Wenxia/Models/ImageInputCatalog.swift) · [思考写法的表](ios开发/Wenxia/Models/ReasoningRequestCatalog.swift) · [联网写法的表](ios开发/Wenxia/Models/APIProtocolMode.swift) · [上下文长度的表和按名字推断](ios开发/Wenxia/Models/APIConfiguration+ContextCatalog.swift) · [参数探测](ios开发/Wenxia/Services/ParameterProbeEngine.swift) · [探测流程](ios开发/Wenxia/Services/ChatStore+Probes.swift) · [用量账本和缓存命中率](ios开发/Wenxia/Services/UsageLedger.swift)

### 9. 存储：被打断也能找回

对话存在自己封装的 SQLite 里。回答在写的时候，新出来的字会存成草稿；App 被系统关掉或闪退，下次启动时从草稿和快照里把没存完的回答找回来。启动时不会把整个数据库检查一遍，读到坏掉的消息就单独隔离，在原来的位置放一张提示，别的照常打开。存新字之前会核对对话的版本，版本没变就不重读整个对话；没改过的消息和工具记录沿用上次的编码结果，长对话保存起来也不慢。

排好版的显示结果另外缓存在单独的目录里，跟数据库分开；写入是整份替换，写到一半被打断也不会留下读一半的文件。

- [数据库](ios开发/Wenxia/Services/ConversationDatabase.swift) · [启动时的恢复](ios开发/Wenxia/Services/ConversationDatabase+Recovery.swift) · [显示结果缓存](ios开发/Wenxia/Services/PresentationArchiveStore.swift)

### 目录说明

| 路径 | 放什么 |
| --- | --- |
| [`ios开发/Wenxia/Services/`](ios开发/Wenxia/Services/) | 模型接口、流式解析、Agent 工具、浏览器、存储 |
| [`ios开发/Wenxia/Views/`](ios开发/Wenxia/Views/) | 界面：对话列表、富文本、设置页 |
| [`ios开发/Wenxia/Resources/JSLibraries/`](ios开发/Wenxia/Resources/JSLibraries/) | 沙箱里用的 15 个 JavaScript 库 |
| [`ios开发/FormulaEngine/`](ios开发/FormulaEngine/) | 自写的 LaTeX 公式引擎（本地 Swift 包） |
| [`ios开发/tests/`](ios开发/tests/) | 模拟器回归测试 |
| [`文档/`](文档/) | 从第一天起的需求、问题和决策记录 |

## 本地编译

1. 在 macOS 上用 Xcode 打开 [`ios开发/Wenxia.xcodeproj`](ios开发/Wenxia.xcodeproj/)（`Wenxia` 是工程的早期内部名），最低支持 iOS 17。等 Swift Package Manager 拉好依赖，`FormulaEngine` 是仓库里的本地包。
2. 在 Signing & Capabilities 里选自己的开发团队，换一个自己的 Bundle ID，选 iPhone、iPad 或模拟器运行。
3. 在「设置 → 模型配置」里填服务地址、请求格式、模型 ID 和 API Key。先试普通对话，再选支持工具调用的模型试 Agent。

### 开发版和 App Store 版

| | 开发版（仓库默认） | App Store 版 |
| --- | --- | --- |
| Agent 模式 | 直接能用 | 一次性内购 |
| 诊断开关、后台保活 | 有（只在 Debug 配置里） | 没有 |
| Bundle ID | `local.wenxia.app` | 正式 ID |

## 开发记录

[`文档/`](文档/) 收录了历版需求、问题和决策记录，涉及个人信息的内容已删减或改写：[项目总览](文档/README.md) · [问题清单](文档/问题清单.md) · [决策目录](文档/决策目录.md) · [架构](文档/架构.md) · [流式显示技术约定](文档/流式显示技术约定.md) · [开源说明](文档/开源说明.md)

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

感谢以下开源项目及其作者和维护者。完整的 183 个组件（含各自带入的依赖）、许可证和版权声明见 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)，App 内「设置 → 开源声明」中也可查看。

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
