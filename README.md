# Hesper

<p align="center">
  <img src="文档/截图/icon.png" alt="Hesper 图标" width="128" height="128">
</p>

<p align="center">
  <strong>用 Swift 原生实现的 iOS 本地 Agent</strong><br>
  A local agent for iPhone and iPad, built in Swift
</p>

<p align="center">
  <a href="https://apps.apple.com/cn/app/id6830583336">App Store 中国大陆</a> ·
  <a href="../../releases">开源版本</a> ·
  <a href="#实现细节">实现细节</a> ·
  <a href="#本地编译">本地编译</a> ·
  <a href="#english">English</a>
</p>

Hesper 让模型服务和设备上的 Agent 分开。你可以配置 OpenAI、Anthropic、Gemini、百炼、中转服务，或者局域网里的模型端点。模型提出下一步，iPhone 或 iPad 上的 Swift 代码负责检查权限、执行工具、保存结果，再把结果交回模型。对话、文件夹和工具记录保存在本机，不需要部署 Hesper 后端。推理在哪运行，由你配置的端点决定，发送给端点的内容也由你的模型配置决定。

<p align="center">
  <img src="文档/截图/widget-island.png" width="260" alt="Agent 生成可拖动旋转的 SVG 小岛">
  <img src="文档/截图/file-excel-chat.png" width="260" alt="Agent 处理 Excel 并在对话中展示表格">
</p>

<p align="center"><sub>可以运行代码和交互组件，也可以在对话里处理真实文件。</sub></p>

## 你可以拿它做什么

### 一次完整的 Agent 任务

> 帮我下载 11 月消费明细，按类别汇总成 Excel，上传之前让我看一眼。

Hesper 可以依次完成这些步骤。它在浏览器里打开网页并读取明细，把下载文件放进当前对话的文件夹，在设备上的隔离 JavaScript 环境中处理 CSV，再把生成的 Excel 保存回同一个文件夹。上传前会显示权限卡片，登录、密码、验证码和付款步骤由你自己接手。

<p align="center">
  <img src="文档/截图/browser-takeover.png" width="260" alt="浏览器输入密码时交给用户接手">
  <img src="文档/截图/file-folder.png" width="260" alt="每个对话自己的文件夹">
  <img src="文档/截图/ask-before-upload.png" width="260" alt="上传文件前请求用户选择权限">
</p>

### 代码、图表和交互内容

代码工具在手机上的 WebKit 沙箱里运行，默认断网，数学库和图表库随 App 提供。模型可以生成回归图、SVG 插画、可拖动的 SVG 小岛或五子棋，结果直接出现在回答中。

<p align="center">
  <img src="文档/截图/code-regression.png" width="260" alt="用代码做线性回归">
  <img src="文档/截图/svg-pelican.png" width="260" alt="SVG 鹈鹕骑自行车">
  <img src="文档/截图/widget-gomoku.png" width="260" alt="一台手机上的双人五子棋">
</p>

### 对话、记忆和系统工具

长期记忆可以查看、修改和删除。对话支持跨对话搜索，也可以创建系统提醒事项和闹钟。长对话压缩时，原始记录仍然留在本机。

<p align="center">
  <img src="文档/截图/memory.png" width="260" alt="长期记忆管理">
  <img src="文档/截图/search-history.png" width="260" alt="跨对话搜索">
  <img src="文档/截图/reminders-alarm.png" width="260" alt="创建提醒和系统闹钟">
</p>

## 实现细节

这些部分是 Hesper 里比较值得从源码看的设计。它们都对应实际的用户行为和回归用例。

### 1. SSE 流式输出，接收、排版和滚动各自工作

模型输出不是一段完整文字。一次网络回调可能只到达半个汉字，也可能同时包含多条 SSE 事件。Hesper 的 `HTTPTransport` 先按字节缓存到完整换行，再用 UTF-8 解码，把同一事件的多行 `data:` 合并后交给协议客户端。正文和思考内容分开累计，工具调用到达时先交付之前积压的文字。

显示层又是另一条时间线。最近输入速度和屏幕上的积压量决定每次发布多少字，第一段尽快出现，突发输出时平滑追赶。Markdown 不会在每个 token 到达时把全文重新解析。活动尾部先以纯文本显示，等列表、代码块、公式或表格的边界确定后，再把稳定块交给富文本渲染器，已经排好的块继续复用。

滚动也不跟着网络回调硬跳。你开始拖动或列表进入惯性滚动时，App 停止写入自动滚动位置，但继续提交新行的高度。这样手指负责阅读位置，回答仍然可以继续增长。

- [SSE 字节与事件解析](ios开发/Wenxia/Services/HTTPTransport.swift)
- [流式增量与工具边界](ios开发/Wenxia/Services/OpenAIClient.swift)
- [Markdown 安全边界](ios开发/Wenxia/Views/MessageBubble.swift)
- [滚动位置与行高提交](ios开发/Wenxia/Views/PreparedConversationList.swift)
- [流式回归用例](ios开发/tests/StreamingPipelineRegression.swift) · [边界用例](ios开发/tests/StreamingBoundaryRegression.swift)

### 2. 每个对话一个虚拟文件夹，文件权限由调用参数决定

Agent 模式下，发送到对话里的文件会进入这个对话自己的文件夹。模型可以先列出文件，再用 `read_file`、`write_file` 或 `process_files` 处理。不同对话的文件默认互相看不到，设置里单独开启后才允许跨对话读写。浏览器上传和下载继续限制在当前对话文件夹。

`process_files` 不是把文件路径直接交给 JavaScript。Swift 先根据 `read_files` 准备输入，再根据 `write_files` 检查允许写出的名字和覆盖规则，脚本通过 `wx.files` 读写。脚本尝试写一个没有声明的文件时，整次执行失败，已经声明的第一份文件也不会落盘。代码运行成功后才写回文件，Office 文件还会做基本的压缩包和 XML 完整性检查。覆盖已有文件必须显式指定，旧版本进入回收站，七天内可以恢复。

```js
// write_files 只允许“先写的.txt”
wx.files.write("先写的.txt", "1")
wx.files.write("没声明.txt", "2") // 这次执行失败，前一个文件也不写回
```

- [虚拟文件夹与路径校验](ios开发/Wenxia/Services/ConversationFiles.swift)
- [文件工具与写回规则](ios开发/Wenxia/Services/ConversationFileTools.swift)
- [未声明读写的回归用例](ios开发/tests/StreamingInteractionRegression.swift)
- [Agent 工具权限界面](ios开发/Wenxia/Views/SettingsView.swift)

### 3. 同一段对话保留两种上下文视图

Hesper 同时维护两套东西。

**本地完整档案**保留原始消息、附件、回答分支、工具参数、工具结果和图片。上下文压缩不会删除它们，SQLite 负责保存记录，文件夹保存附件原文。

**发给模型的轻量上下文**按照当前回答分支组织内容。压缩后，最近三轮对话原样保留，较早内容变成摘要，并附上工具编号、状态和简要说明。工具输出过长时，模型先看到开头、结尾、总行数和查询提示，需要中间内容时再用 `retrieve_tool_history` 按编号分段取回。压缩前的对话片段由 `retrieve_context` 查询，压缩过的图片用编号按需取回。

因此，一段 JavaScript 打印 300 行时，模型第一次可以只收到截断结果和 `tool_001`。它需要第 150 行时再查完整档案。重新生成回答后，旧分支的工具编号也不能拿到新分支的数据。

- [上下文构建](ios开发/Wenxia/Services/ModelContext.swift)
- [压缩策略](ios开发/Wenxia/Services/CompactionEngine.swift)
- [工具记录查询与分支校验](ios开发/Wenxia/Services/ToolCalling.swift)
- [300 行工具输出回归用例](ios开发/tests/StreamingInteractionRegression.swift)

<p align="center">
  <img src="文档/截图/context-compression.png" width="260" alt="长对话压缩后继续讨论">
</p>

### 4. 浏览器搜索、网页内核和用户接手分成三层

浏览器里的“搜索引擎选择”和“网页渲染内核”是两件事。

- **搜索引擎由任务决定。** 用户可以在设置里选择必应、百度、谷歌、搜狗、360 搜索或 DuckDuckGo。模型调用 `open_web_page(search:)` 时只给关键词，App 按当前设置打开结果页；如果结果不合适，Agent 也可以在当前任务里改用另一个搜索网址交叉核对。
- **网页在原生 WebKit 里运行。** Hesper 使用系统 `WKWebView` 加载真实页面，返回标题、正文和带编号的可交互元素。互联网和局域网使用分开的 `WKWebsiteDataStore`，登录状态不会互相带过去。
- **你可以随时接手。** 页面遇到密码、验证码、付款或需要你判断的步骤时，Agent 停下，把网页交给你。你点“好了，交还”后，App 重新读取你最后看到的页面，旧的按钮编号和剩余操作作废，模型根据新的页面决定下一步。

- [搜索引擎与网页工具定义](ios开发/Wenxia/Services/WebBrowserToolDefinitions.swift)
- [WebKit 页面、沙箱和登录数据](ios开发/Wenxia/Services/WebBrowserTool.swift)
- [浏览器设置](ios开发/Wenxia/Views/Settings/BrowserSettingsPage.swift)
- [接手与交还回归用例](ios开发/tests/StreamingInteractionRegression.swift)

## 本地编译

1. 在 macOS 上用 Xcode 打开 [Wenxia.xcodeproj](ios开发/Wenxia.xcodeproj/)。`Wenxia` 是工程内部名称，最低支持 iOS 17。等待 Swift Package Manager 解析依赖，仓库里的 `FormulaEngine` 会一起使用。
2. 在 Signing & Capabilities 里选择自己的开发团队并设置唯一的 Bundle ID，选择 iPhone 或模拟器运行。
3. 在「设置 → 模型配置」填写服务地址、请求格式、模型 ID 和 API Key。先测试普通对话，再选择支持工具调用的模型试用 Agent。

仓库默认是开发配置，Agent 可以直接使用。App Store 版 [Hesper Agent](https://apps.apple.com/cn/app/id6830583336) 由同一份代码构建，通过一次性内购解锁 Agent。开发版有诊断和后台保活选项，正式版不包含这些开发功能。

- [开源版本说明](文档/开源说明.md)
- [架构说明](文档/架构.md)
- [流式显示技术约定](文档/流式显示技术约定.md)
- [回归测试](ios开发/tests/)
- [Issues](https://github.com/nmzqe/hesper-agent-for-ios/issues)

## 参与

欢迎通过 [Issues](https://github.com/nmzqe/hesper-agent-for-ios/issues) 提问、报告问题或提出建议。目前不合并外部 Pull Request。这个项目由作者独立维护，很多细节带着明确的产品取舍，希望继续保持一致。

## 许可证与致谢

作者编写的代码和文档采用 [GPL-3.0-or-later](LICENSE)。发布修改版时请更换名称和图标。感谢 swift-markdown、swift-cmark、math.js、Chart.js 等项目的维护者。第三方组件的版权和许可见 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)。

---

# English

<p align="center">
  <strong>Hesper is a native Swift local agent for iOS.</strong><br>
  It runs on iPhone and iPad and connects to the model service you choose.
</p>

Hesper separates the model service from the Agent that runs on the device. You can configure OpenAI, Anthropic, Gemini, DashScope, a relay, or a model endpoint on your local network. The model proposes the next step, while Swift code on the device checks permissions, runs the tool, stores the result, and sends it back. Conversations, conversation folders, and tool records stay on the device. The inference endpoint is your choice, and so is the data sent to it. API keys are stored in the iOS Keychain.

<p align="center">
  <img src="文档/截图/widget-island.png" width="260" alt="A draggable SVG island generated by the Agent">
  <img src="文档/截图/file-excel-chat.png" width="260" alt="The Agent processing an Excel file in a conversation">
</p>

## What you can do with it

### One complete Agent task

> Download the November expenses, group them by category in an Excel file, and ask me before uploading it.

Hesper can open the page in its built-in browser, download the source file into the current conversation folder, process the CSV in an isolated JavaScript environment on the device, and save the generated workbook back into the same folder. Before an upload, it shows a permission card. You take over for login, passwords, verification codes, and payments.

<p align="center">
  <img src="文档/截图/browser-takeover.png" width="260" alt="The browser handing a password step to the user">
  <img src="文档/截图/file-folder.png" width="260" alt="A folder belonging to one conversation">
  <img src="文档/截图/ask-before-upload.png" width="260" alt="A permission card before uploading a file">
</p>

### Code, charts, and interactive content

The code tool runs in a WebKit sandbox with network access blocked by default. Math and chart libraries ship with the app. The model can create a regression chart, an SVG illustration, a draggable SVG island, or a Gomoku board, and the result appears in the answer.

<p align="center">
  <img src="文档/截图/code-regression.png" width="260" alt="A linear regression made with code">
  <img src="文档/截图/svg-pelican.png" width="260" alt="An SVG pelican riding a bicycle">
  <img src="文档/截图/widget-gomoku.png" width="260" alt="A two-player Gomoku game on one phone">
</p>

### Conversations, memory, and system tools

Long-term memory can be viewed, edited, and deleted. Conversations can be searched across sessions. Native tools can create Reminders and alarms. When a long conversation is compacted, the original records remain on the device.

<p align="center">
  <img src="文档/截图/memory.png" width="260" alt="Long-term memory management">
  <img src="文档/截图/search-history.png" width="260" alt="Searching across conversations">
  <img src="文档/截图/reminders-alarm.png" width="260" alt="Creating a reminder and an alarm">
</p>

## Implementation details

These are the parts worth reading in the source because they correspond to visible product behavior and regression cases.

### 1. SSE streaming keeps receiving, rendering, and scrolling independent

A model response is not one complete string. A network callback can end in the middle of a UTF-8 character or contain several SSE events. `HTTPTransport` buffers bytes through a complete line before decoding UTF-8, joins multiple `data:` lines belonging to one event, and then hands the event to the protocol client. Text and reasoning are accumulated separately. When a tool call arrives, pending text is delivered before the tool event.

Rendering has its own clock. Recent input speed and visible backlog determine how much text is revealed at a time. The first delta appears quickly, while a burst catches up smoothly. Markdown is not reparsed from the beginning for every token. The unfinished tail is shown as plain text until a list, code block, formula, or table has a safe boundary. Stable blocks are reused.

Scrolling has its own ownership. When you drag or the list is decelerating, the app stops writing automatic offsets while it continues to commit new row heights. Your gesture controls the reading position while the answer continues to grow.

- [SSE byte and event parser](ios开发/Wenxia/Services/HTTPTransport.swift)
- [Streaming delta buffer](ios开发/Wenxia/Services/OpenAIClient.swift)
- [Markdown streaming boundary](ios开发/Wenxia/Views/MessageBubble.swift)
- [Row heights and scroll ownership](ios开发/Wenxia/Views/PreparedConversationList.swift)
- [Streaming regressions](ios开发/tests/StreamingPipelineRegression.swift) · [boundary cases](ios开发/tests/StreamingBoundaryRegression.swift)

### 2. One virtual folder per conversation, with declared file access

Files sent in Agent mode are copied into the current conversation's folder. The model can list them and use `read_file`, `write_file`, or `process_files`. Files from other conversations are hidden by default and require a separate setting to access. Browser uploads and downloads stay within the current conversation folder.

`process_files` does not hand file paths directly to JavaScript. Swift prepares the inputs declared in `read_files`, validates output names and overwrite rules declared in `write_files`, and exposes the files through `wx.files`. If a script tries to write an undeclared file, the run fails and even the first declared file is not written. Successful runs are written back afterward. Office files receive a basic archive and XML integrity check. Overwriting requires an explicit flag, and the old version goes to a seven-day trash area.

```js
// Only “先写的.txt” is declared in write_files
wx.files.write("先写的.txt", "1")
wx.files.write("没声明.txt", "2") // the run fails and neither file is written back
```

- [Conversation folders and path validation](ios开发/Wenxia/Services/ConversationFiles.swift)
- [File tools and write-back rules](ios开发/Wenxia/Services/ConversationFileTools.swift)
- [Undeclared access regression](ios开发/tests/StreamingInteractionRegression.swift)
- [Agent permission settings](ios开发/Wenxia/Views/SettingsView.swift)

### 3. Two context views for one conversation

Hesper keeps two views of the same conversation.

The **local complete archive** keeps original messages, attachments, answer variants, tool arguments, tool results, and images. Compaction does not delete them. SQLite stores the records, and the conversation folder stores file bytes.

The **model-facing lightweight context** is assembled for the active answer branch. After compaction, the last three rounds remain verbatim. Earlier content becomes a summary with a tool directory and image references. Long tool output is sent with its beginning, end, total size, and a lookup hint. If the model needs the middle, `retrieve_tool_history` reads it by reference in chunks. `retrieve_context` searches raw conversation material covered by a compaction. Compressed images can be fetched by reference.

So a JavaScript call that prints 300 lines can first return a capped result and `tool_001`. When the model needs line 150, it asks for the archived output. After regenerating an answer, a tool reference from the old branch cannot read data from the new branch.

- [Context construction](ios开发/Wenxia/Services/ModelContext.swift)
- [Compaction policy](ios开发/Wenxia/Services/CompactionEngine.swift)
- [Tool history lookup and branch checks](ios开发/Wenxia/Services/ToolCalling.swift)
- [300-line tool output regression](ios开发/tests/StreamingInteractionRegression.swift)

<p align="center">
  <img src="文档/截图/context-compression.png" width="260" alt="Continuing after context compaction">
</p>

### 4. Search engine choice, WebKit rendering, and user takeover are separate layers

The browser's search-engine choice and its rendering engine have different responsibilities.

- **The search engine follows the task.** Settings include Bing, Baidu, Google, Sogou, 360 Search, and DuckDuckGo. When the Agent calls `open_web_page(search:)`, the app opens a result page using the selected engine. The Agent can also open another search URL in the current task to cross-check results.
- **Pages run in native WebKit.** Hesper uses the system `WKWebView` for real pages, returning the title, readable text, and numbered interactive elements. Internet and local-network pages use separate `WKWebsiteDataStore` instances, so their login data stays separated.
- **You can take over at any point.** When a page reaches a password, verification code, payment, or another step that needs your judgment, the Agent stops and gives you the page. After you tap “Done, hand back”, Hesper rereads the page you last saw. Old element references and remaining actions are discarded, and the model chooses the next step from the new page.

- [Search and browser tool definitions](ios开发/Wenxia/Services/WebBrowserToolDefinitions.swift)
- [WebKit pages, sandboxes, and login data](ios开发/Wenxia/Services/WebBrowserTool.swift)
- [Browser settings](ios开发/Wenxia/Views/Settings/BrowserSettingsPage.swift)
- [Takeover regression](ios开发/tests/StreamingInteractionRegression.swift)

## Local build

1. On macOS, open [Wenxia.xcodeproj](ios开发/Wenxia.xcodeproj/). `Wenxia` is the internal project name. The minimum deployment target is iOS 17. Swift Package Manager resolves the dependencies, and `FormulaEngine` is included in the repository.
2. Choose your development team in Signing & Capabilities, set a unique Bundle ID, and run on an iPhone or simulator.
3. In Settings → Model configuration, enter the endpoint, request format, model ID, and API key. Test a normal chat first, then choose a model with tool calling for Agent mode.

The repository uses the development configuration. [Hesper Agent on the App Store](https://apps.apple.com/cn/app/id6830583336) is built from the same code, and Agent mode is unlocked by a one-time purchase. The development build includes diagnostics and a background keep-alive option. The App Store build does not include those development features.

- [Open-source release notes](文档/开源说明.md)
- [Architecture](文档/架构.md)
- [Streaming conventions](文档/流式显示技术约定.md)
- [Regression tests](ios开发/tests/)
- [Issues](https://github.com/nmzqe/hesper-agent-for-ios/issues)

## Contributing

Questions, bug reports, and suggestions are welcome in [Issues](https://github.com/nmzqe/hesper-agent-for-ios/issues). Pull requests are not merged at this time. The project is maintained independently, and many details reflect deliberate product choices.

## License and acknowledgements

The author's code and documentation are available under [GPL-3.0-or-later](LICENSE). Please use a different name and icon when publishing a modified build. Thanks to the maintainers of swift-markdown, swift-cmark, math.js, Chart.js, and the other projects listed in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
