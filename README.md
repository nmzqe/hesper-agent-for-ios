# Hesper

**用 Swift 原生实现的 iOS 本地 Agent。** [English](#english)

iPhone 或 iPad 直接请求你配置的模型服务。模型提出工具调用，设备上的 Swift 代码检查权限、执行工具、保存结果，再把结果交给模型。整个流程无需部署 Hesper 服务器。

这里的「本地」指 Agent 的调度、工具执行和状态管理。推理在哪里运行，由你配置的模型端点决定。可以用云端 API，也可以连到局域网内运行模型的电脑。消息、文件片段和工具结果可能随请求发往该端点。

[工具执行](#工具执行) · [中断恢复](#中断恢复) · [模型协议](#模型协议) · [上下文](#上下文) · [流式排版](#流式排版) · [编译与测试](#编译与测试)

## 工具执行

**如果模型已经建好了提醒，但最后一句“已完成”没收到，重试时还该再建一次吗？**

在 Hesper 里，一次回答可以跨越多次模型请求。工具有自己的调用 ID、执行状态和持久化结果。要追踪一次操作，先看 [ChatStore.sendWithMemoryTools](ios开发/Wenxia/Services/ChatStore.swift)，再看 [工具过程记录](ios开发/Wenxia/Services/ChatStore+ToolProcess.swift)。

```text
App → 模型    发送上下文和当前可用的工具定义
模型 → App    流式返回文字、调用 ID、工具名和参数
App 本机      记录计划 → 检查权限 → 按需确认 → 执行 → 保存结果
App → 模型    按调用 ID 回传结果
模型 → App    继续回答，或提出下一次调用
```

### 设备上的工具能访问什么

| 工具 | 执行方式 | 源码入口 |
| --- | --- | --- |
| 文件 | 从系统「文件」导入副本。默认在当前对话的虚拟文件夹里读写，跨对话访问需要单独开启。 | [路径解析与权限](ios开发/Wenxia/Services/ConversationFileTools.swift) · [文件管理](ios开发/Wenxia/Services/ConversationFiles.swift) |
| 计算与图表 | 用非持久化的 `WKWebView` 执行 JavaScript，内容规则和 CSP 限制网络访问。math.js、simple-statistics、Chart.js 等库随 App 提供。 | [JavaScriptSandbox](ios开发/Wenxia/Services/JavaScriptSandbox.swift) · [交互组件](ios开发/Wenxia/Views/JSWidgetViews.swift) |
| 网页 | WebKit 加载真实页面，Agent 可读取页面内容、点击或填写表单。需要用户操作时可以接手同一页面，完成后交回。 | [网页工具](ios开发/Wenxia/Services/WebBrowserTool.swift) · [接手界面](ios开发/Wenxia/Views/WebBrowserTakeoverController.swift) |
| 系统操作 | 经授权后创建提醒事项。系统闹钟需要 iOS 26 或更高版本。 | [提醒事项](ios开发/Wenxia/Services/RemindersTool.swift) · [闹钟](ios开发/Wenxia/Services/AlarmsTool.swift) |
| 历史与记忆 | 从本机查找旧对话。长期记忆有独立条目，可以查看、修改和删除。 | [历史搜索](ios开发/Wenxia/Services/ConversationSearch.swift) · [记忆存储](ios开发/Wenxia/Services/MemoryStore.swift) |

文件和网页采用不同的隔离方式。互联网和局域网各用一个持久化的 `WKWebsiteDataStore`。同一环境下，不同对话可以复用网站登录状态。新建对话会得到新的文件夹，但打开同一网站时可能仍然处于登录状态。[浏览环境策略](ios开发/Wenxia/Services/WebBrowserPolicy.swift)

### 一份 PDF 如何进入模型上下文

假设第三页同时有正文和一张图。把整份文档的文字放在前面、所有图片堆在最后，会丢掉图文之间的位置关系。

[PDFDocumentExtractor](ios开发/Wenxia/Services/PDFDocumentExtractor.swift) 在设备上按页提取文字和视觉内容。视觉内容带有页码和页内序号，扫描页也有对应的页面记录。组装多模态消息时，可以把图放回第三页文字旁边。普通对话的 PDF 解析路径保留原文件，发给模型的是提取后的内容。网页上传是另一项独立操作。

## 中断恢复

回到提醒的例子。网络中断只说明回答没有完整送达，无法据此推断系统是否已经创建提醒。Hesper 分开记录模型生成和工具执行。

| 中断时能查到的记录 | 恢复时能做的判断 |
| --- | --- |
| 只记录了执行计划 | 可以标记为未执行，无需猜测工具结果。 |
| 工具已经开始，但没有最终结果 | 把中断或状态不明告知后续流程，避免把缺失结果当成重新执行的许可。 |
| 同一次调用已经保存结果 | 可以把已有结果交回模型，让回答继续。 |

[ConversationDatabase+Tools](ios开发/Wenxia/Services/ConversationDatabase+Tools.swift) 的 `finishToolAndSession` 在 SQLite 事务中处理工具结果和会话更新。即使数据库已经提交、调用方却没收到成功回执，再次提交时也能核对 `generation_id`、`call_id`、最终状态和结果。[ChatStore](ios开发/Wenxia/Services/ChatStore.swift) 的 `replayedToolResult` 负责为已记录的调用构造返回值。

**保证范围止于可核对的记录。** 如果系统已经创建提醒，App 却在写回结果前中断，本地数据库无法替系统证明结果。此时先去「提醒事项」里核对，再决定是否重新执行。新的调用 ID 也可能代表相同意图。

### 迟到的结果属于哪一版回答

用户编辑消息或重新生成时，同一个对话里可以有多条回答分支。只检查对话 ID，会漏掉“对话还在，但答案已经换了”的情况。

工具循环开始时，`makeToolLoopBranchLease` 记录会话、锚点消息、分支指纹和当前回答版本。恢复异步工作时，`refreshedToolLoopSession` 检查取消状态并重新匹配这些信息。分支已经变化就退出这次处理，避免把旧任务的结果接到新答案上。[分支核对](ios开发/Wenxia/Services/ChatStore.swift) · [取消与版本切换](ios开发/Wenxia/Services/ChatStore+Cancellation.swift)

## 模型协议

同一个模型名可能出现在多个服务地址上。有的接口支持图片，有的只接收文字，还有的把思考强度放在不同字段里。Hesper 把服务地址、请求格式和模型一起纳入能力判断。[配置探测](ios开发/Wenxia/Services/ChatStore+Probes.swift) · [参数探测](ios开发/Wenxia/Services/ParameterProbeEngine.swift)

| 协议 | 请求与事件解析 |
| --- | --- |
| OpenAI | [Responses](ios开发/Wenxia/Services/ResponsesAPIClient.swift) · [Chat Completions](ios开发/Wenxia/Services/ChatCompletionsAPIClient.swift) |
| Anthropic | [Messages](ios开发/Wenxia/Services/AnthropicAPIClient.swift) |
| Gemini | [GenerateContent](ios开发/Wenxia/Services/GeminiAPIClient.swift) |
| 百炼 | [DashScope 文本与多模态](ios开发/Wenxia/Services/DashScopeAPIClient.swift) · [图片生成](ios开发/Wenxia/Services/DashScopeImageAPIClient.swift) |

### 一个汉字被拆到两次网络回调里怎么办

UTF-8 中的“中”占三个字节 `E4 B8 AD`。如果一次回调止于 `E4 B8`，下一次才收到 `AD`，分别解码两段数据可能产生替换字符。

[HTTPTransport](ios开发/Wenxia/Services/HTTPTransport.swift) 的 SSE 读取路径先把字节追加到 `pendingLineData`，读到换行再解码。它也处理被拆开的 CRLF，把同一事件的多行 `data:` 用换行拼起来，遇到空行再交给协议客户端。一次网络回调可以只含半行，也可以包含多个事件。

## 上下文

### 压缩对话以后，旧图片还在吗

[CompactionEngine](ios开发/Wenxia/Services/CompactionEngine.swift) 在这一版保留最近三轮原文，较早内容可以压缩为摘要。压缩改变后续请求携带的内容，本机原始消息仍然保留。生成摘要需要模型请求。

图片还有单独的规则。在支持图片输入的配置下，未压缩消息中的可用图片可以继续随请求发送。已经压缩的图片可通过 `img_` 编号和 `view_earlier_image` 工具按需取回。最近三轮是文本压缩策略的一部分，不能用它推断第四轮起就移除图片。[历史图片策略](ios开发/Wenxia/Services/ImageHistoryContextPolicy.swift) · [请求上下文](ios开发/Wenxia/Services/ModelContext.swift)

### 缓存命中率为什么不能直接求平均

对话中的命中率按输入 token 数加权。假设两次回答的输入分别是 1,000 和 9,000 个 token，命中量分别是 500 和 9,000。累计命中率是 `9,500 / 10,000 = 95%`。把两次百分比直接平均会得到 75%。

[UsageLedger](ios开发/Wenxia/Services/UsageLedger.swift) 在这个指标里统计回答和工具调用，排除起标题、压缩、整理记忆等请求。只合计提供命中量的请求。一次都没提供时，界面显示「-」，以区分未知和零命中。

## 流式排版

网络收到数据、界面发布新文字、富文本布局和屏幕绘制各有自己的时机。比如一段回答可以已经收到完整代码块，而用户眼前刚显示到代码块的一半。

### 出字速度与发布门槛

[MessageBubble.swift](ios开发/Wenxia/Views/MessageBubble.swift) 里的 `StreamingRevealModel` 根据近期输入和积压调整播放速度。`publicationGate()` 再决定常规更新需要等待多少新字符。1.7（2）的计算可以简写为：

```swift
min(24, max(4, Int(ceil(smoothedRevealRate / 30))))
```

每秒播放 300 字时，门槛是 10 字。检查时如果已经积累 13 字，这 13 字都可以发布。公式中的 24 只限制等待门槛，不能拿来推算单次更新的最大长度或设备帧率。

### 半张表格和一条还没写完的公式

输出第一行 `| 商品 | 数量 |` 时，竖线可能只是正文。下一行 `| --- | --- |` 到达后，才有足够信息识别表格。Hesper 先用纯文本显示尚未确定的尾部，复用前面已经就绪的块，等结构稳定再进行富文本排版。思考内容始终按纯文本显示。

- **Markdown** 由 swift-markdown 与 cmark-gfm 解析。[语法树转换](ios开发/Wenxia/Views/RichMarkdownASTConverter.swift)和[原生渲染](ios开发/Wenxia/Views/RichMarkdownRenderer.swift)分开处理。SwiftUI 组织页面，UIKit 和 TextKit 2 负责长文本等内容的分块显示。
- **公式** 由本地 Swift 包 [FormulaEngine](ios开发/FormulaEngine/) 处理。例如 `\frac{x_i^2}{1+y}`，分子里的上下标先决定分子高度，分数布局再据此计算分母位置和整式基线。行内排版可直接使用上伸、下伸和基线指标。绘制使用 Core Text 与 Core Graphics。[解析器](ios开发/FormulaEngine/Sources/WenxiaFormula/FormulaParser.swift) · [布局与测量](ios开发/FormulaEngine/Sources/WenxiaFormula/FormulaLayout.swift)
- **滚动** 由[手势控制](ios开发/Wenxia/Views/ChatScrollSupport.swift)和[消息列表](ios开发/Wenxia/Views/PreparedConversationList.swift)协调。手指开始拖动或列表仍在惯性滚动时，自动跟随暂停，行高继续更新。恢复时以可见内容为锚点，吸收上方内容高度变化。

### 为什么排版缓存可以丢，对话不能丢

[SQLite](ios开发/Wenxia/Services/ConversationDatabase.swift) 保存对话，[Keychain](ios开发/Wenxia/Services/KeychainStore.swift) 保存 API Key。[PresentationArchiveStore](ios开发/Wenxia/Services/PresentationArchiveStore.swift) 单独保存可以重新生成的呈现结果。缓存目录带有格式版本和系统版本，写入采用原子替换。升级渲染器后可以重建排版，原始消息仍从对话库读取。

## 编译与测试

对应 [1.7（2）](https://github.com/nmzqe/hesper-agent-for-ios/releases/tag/v1.7.0-build.2)，最低部署目标为 iOS 17。App 界面和仓库内的开发文档以中文为主。

1. 在 macOS 上用 Xcode 打开 [Wenxia.xcodeproj](ios开发/Wenxia.xcodeproj/)。`Wenxia` 是内部工程名。等待 Swift Package Manager 解析依赖，本地公式包已随仓库提供。
2. 选择 `Wenxia` 和模拟器运行。装真机时，在 Signing & Capabilities 选择自己的开发团队并设置唯一的 Bundle ID。
3. 在「设置 → 模型配置」中填写服务地址、请求格式、模型 ID 和所需的 API Key。先测试普通对话，再选择支持工具调用的模型试用 Agent。服务商可能收取调用费用。

仓库默认开发配置可直接使用 Agent，包含诊断选项。Debug 构建的「后台与提醒」里有默认开启的定位保活开关，生成期间切到后台时会请求低精度定位更新。App Store 版不含该功能，Agent 通过一次性内购解锁。[版本配置](ios开发/Wenxia/Services/AgentPurchase.swift)

**从一个行为读到对应测试**

| 想核对的行为 | 回归源码 |
| --- | --- |
| 未闭合的 Markdown 什么时候可以排版 | [StreamingBoundaryRegression](ios开发/tests/StreamingBoundaryRegression.swift) |
| 网络分包与文字发布 | [StreamingPipelineRegression](ios开发/tests/StreamingPipelineRegression.swift) |
| 拖动和惯性期间如何保持阅读位置 | [ScrollStabilityRegression](ios开发/tests/ScrollStabilityRegression.swift) |
| 公式的实际绘制效果 | [FormulaScreenshotProbe](ios开发/tests/FormulaScreenshotProbe.swift) |

[测试目录](ios开发/tests/)包含回归源码与夹具。部分脚本依赖作者的本机路径和设备配置。查设计取舍可读[架构](文档/架构.md)、[流式显示技术约定](文档/流式显示技术约定.md)和[决策目录](文档/决策目录.md)。历史记录中提到的本机测试产物和备份未随仓库公开。

## 参与

- 欢迎通过 [Issues](https://github.com/nmzqe/hesper-agent-for-ios/issues) 提问、报告问题或提出建议。
- 目前不合并外部代码（Pull Request）。这个项目是我按自己心里理想的样子做的，很多细节都带着我自己的想法和风格，我想让它一直保持这样；而且我一个人开发，也没有精力看 PR。有想法欢迎在 Issues 里提。

## 许可证与致谢

作者编写的代码和文档采用 [GPL-3.0-or-later](LICENSE)。发布修改版时请更换 Hesper、Hesper Agent 名称和 App 图标。感谢 swift-markdown、swift-cmark、math.js、Chart.js 等项目的维护者。第三方组件各自的版权和许可见 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)。

---

# English

**Hesper is a local agent built in Swift for iOS.** [中文](#hesper)

Your iPhone or iPad calls the model endpoint you configure. The model requests an action. Swift code on the device checks permissions, executes the tool, stores the result and sends it back to the model. There is no Hesper server to deploy.

“Local” describes orchestration, tool execution and state. Inference runs wherever you host or access the model, from a cloud API to a computer on your LAN. Requests can include messages, file excerpts and tool results.

[Tools](#tools) · [Recovery](#recovery) · [Protocols](#protocols) · [Context](#context) · [Streaming](#streaming) · [Build and tests](#build-and-tests)

## Tools

**A reminder was created, but the connection dropped before the final confirmation. Should a retry create it again?**

One answer can span multiple model requests. Each tool call has an ID, an execution state and a durable result. Follow [ChatStore.sendWithMemoryTools](ios开发/Wenxia/Services/ChatStore.swift) and the [tool activity log](ios开发/Wenxia/Services/ChatStore+ToolProcess.swift) to trace a call.

```text
Model service                     iPhone / iPad
     |  <--- context and tool definitions --- |
     |  --- text deltas and tool calls -----> |
     |                                        | record plan, check permissions
     |                                        | ask the user when required
     |                                        | execute and persist the result
     |  <--- call ID and result ------------- |
     |  --- answer or another call ---------> |
```

### What a tool can access

| Tool | Execution | Source |
| --- | --- | --- |
| Files | Import a copy from Files. Operations default to the current conversation folder. Cross-conversation access is opt-in. | [Path resolution](ios开发/Wenxia/Services/ConversationFileTools.swift) · [Storage](ios开发/Wenxia/Services/ConversationFiles.swift) |
| Calculations and charts | A nonpersistent `WKWebView` runs JavaScript. Content rules and CSP restrict network access. math.js, simple-statistics and Chart.js ship with the app. | [Sandbox](ios开发/Wenxia/Services/JavaScriptSandbox.swift) · [Widgets](ios开发/Wenxia/Views/JSWidgetViews.swift) |
| Web | WebKit loads the page. The agent can read, click and fill forms. Take over the same page and hand it back when ready. | [Browser](ios开发/Wenxia/Services/WebBrowserTool.swift) · [Handoff](ios开发/Wenxia/Views/WebBrowserTakeoverController.swift) |
| System actions | Create reminders with permission. System alarms require iOS 26 or later. | [Reminders](ios开发/Wenxia/Services/RemindersTool.swift) · [Alarms](ios开发/Wenxia/Services/AlarmsTool.swift) |
| History and memory | Search local conversations. View, edit or delete individual long-term memories. | [Search](ios开发/Wenxia/Services/ConversationSearch.swift) · [Memory](ios开发/Wenxia/Services/MemoryStore.swift) |

Internet and LAN browsing each use a persistent `WKWebsiteDataStore`. Conversations in the same environment can share website sessions. A new conversation gets its own folder, but you may still be signed in to a website. [Browser policy](ios开发/Wenxia/Services/WebBrowserPolicy.swift)

### How a PDF reaches the model

Suppose page three contains text and a chart. Sending all the text first and every image at the end would lose that relationship.

[PDFDocumentExtractor](ios开发/Wenxia/Services/PDFDocumentExtractor.swift) extracts content locally, page by page. Visual items carry a page number and a sequence number. Scanned pages get page records too. A multimodal request can place the chart beside the text from page three. The chat attachment path keeps the source PDF locally and sends extracted content. Uploading a file to a website is a separate action.

## Recovery

Losing the final reply tells us little about whether the system created the reminder. Hesper tracks generation and execution separately.

| Last known state | What the app can infer |
| --- | --- |
| Planned only | The call can be marked as unexecuted. |
| Started without a terminal result | Report the interruption. A missing result alone does not authorize another execution. |
| Result already recorded for this call | Return the stored result to the model and continue the reply. |

In [ConversationDatabase+Tools](ios开发/Wenxia/Services/ConversationDatabase+Tools.swift), `finishToolAndSession` handles the tool result and conversation update in a SQLite transaction. If the commit succeeds but the caller misses the acknowledgment, a repeated write can check `generation_id`, `call_id`, terminal status and result. [ChatStore](ios开发/Wenxia/Services/ChatStore.swift) uses `replayedToolResult` to construct a response for a recorded call.

**The record has limits.** A reminder can be created before the app persists the outcome. In that window, check Reminders before retrying. A new call ID can also represent the same intent.

### Which answer owns a late result?

Editing or regenerating can create several branches within a conversation. Checking only the conversation ID would miss a change of answer.

At the start of a tool loop, `makeToolLoopBranchLease` records the session, anchor message, branch fingerprint and selected answer variant. When asynchronous work resumes, `refreshedToolLoopSession` checks cancellation and matches those values again. A stale branch stops processing so its result cannot be appended to the new answer through this path. [Branch checks](ios开发/Wenxia/Services/ChatStore.swift) · [Cancellation and variants](ios开发/Wenxia/Services/ChatStore+Cancellation.swift)

## Protocols

An identical model name can appear on endpoints with different image support or reasoning controls. Hesper considers the endpoint, request format and model together. [Configuration probes](ios开发/Wenxia/Services/ChatStore+Probes.swift) · [Parameter probes](ios开发/Wenxia/Services/ParameterProbeEngine.swift)

| Protocol | Request and event adapters |
| --- | --- |
| OpenAI | [Responses](ios开发/Wenxia/Services/ResponsesAPIClient.swift) · [Chat Completions](ios开发/Wenxia/Services/ChatCompletionsAPIClient.swift) |
| Anthropic | [Messages](ios开发/Wenxia/Services/AnthropicAPIClient.swift) |
| Gemini | [GenerateContent](ios开发/Wenxia/Services/GeminiAPIClient.swift) |
| DashScope | [Text and multimodal](ios开发/Wenxia/Services/DashScopeAPIClient.swift) · [Image generation](ios开发/Wenxia/Services/DashScopeImageAPIClient.swift) |

### What if a character spans two network callbacks?

The UTF-8 representation of 中 is `E4 B8 AD`. Decoding `E4 B8` and `AD` separately can introduce replacement characters.

The SSE reader in [HTTPTransport](ios开发/Wenxia/Services/HTTPTransport.swift) accumulates bytes in `pendingLineData` and decodes a complete line. It handles split CRLF pairs, joins multiple `data:` lines with newlines and emits an event at the blank line. A single callback might contain half a line or multiple events.

## Context

### Where do earlier images go after compression?

In this version [CompactionEngine](ios开发/Wenxia/Services/CompactionEngine.swift) keeps the most recent three rounds verbatim. Earlier content can be summarized through a model request. This changes future requests while preserving the original messages locally.

For models with image support, eligible images in uncompressed messages can travel with the request. The model can retrieve a compressed-out image by its `img_` identifier via `view_earlier_image`. The three-round rule governs compression. It does not discard an image just because the conversation reached round four. [Image history](ios开发/Wenxia/Services/ImageHistoryContextPolicy.swift) · [Model context](ios开发/Wenxia/Services/ModelContext.swift)

### Why weight cache hits by input size?

Suppose two replies use 1,000 and 9,000 input tokens, with 500 and 9,000 cache hits. The combined hit rate is `9,500 / 10,000 = 95%`. Averaging the two percentages would give 75%.

[UsageLedger](ios开发/Wenxia/Services/UsageLedger.swift) includes replies and tool calls in this metric and excludes title generation, compression and memory maintenance. Only requests with reported cache data contribute. A dash means no request supplied the field.

## Streaming

Network arrival, text publication, rich text layout and drawing happen at different times. A complete code block may have arrived while the reader can still see only half of it.

### Reveal speed and the publication threshold

In [MessageBubble.swift](ios开发/Wenxia/Views/MessageBubble.swift), `StreamingRevealModel` adjusts the reveal speed to recent input and backlog. The regular update threshold in `publicationGate()` for 1.7 (build 2) simplifies to:

```swift
min(24, max(4, Int(ceil(smoothedRevealRate / 30))))
```

At 300 characters per second the threshold is 10. If 13 characters are ready at the next check, all 13 can appear together. The upper bound of 24 applies to the waiting threshold. It says nothing about the maximum update size or display frame rate.

### Half a table and an unfinished equation

A line such as `| Item | Count |` might be ordinary text. The next line, `| --- | --- |`, can establish a table. Hesper shows the uncertain tail in plain text, reuses earlier blocks and typesets the new structure when ready. Reasoning stays in plain text throughout.

- **Markdown.** swift-markdown and cmark-gfm parse the source. [AST conversion](ios开发/Wenxia/Views/RichMarkdownASTConverter.swift) and [native rendering](ios开发/Wenxia/Views/RichMarkdownRenderer.swift) are separate. SwiftUI organizes the interface. UIKit and TextKit 2 present long text in blocks.
- **Math.** In `\frac{x_i^2}{1+y}`, the scripts affect the numerator’s height, which affects the fraction’s layout. The local [FormulaEngine](ios开发/FormulaEngine/) package exposes ascent, descent and baseline metrics for inline layout and draws with Core Text and Core Graphics. [Parser](ios开发/FormulaEngine/Sources/WenxiaFormula/FormulaParser.swift) · [Measurement](ios开发/FormulaEngine/Sources/WenxiaFormula/FormulaLayout.swift)
- **Scrolling.** The [scroll controller](ios开发/Wenxia/Views/ChatScrollSupport.swift) and [message list](ios开发/Wenxia/Views/PreparedConversationList.swift) suspend automatic following during a drag and deceleration while row heights continue to update. A visible anchor helps account for changes above the reader when following resumes.

### Disposable layout, durable messages

[SQLite](ios开发/Wenxia/Services/ConversationDatabase.swift) stores conversations. The [Keychain](ios开发/Wenxia/Services/KeychainStore.swift) stores API keys. [PresentationArchiveStore](ios开发/Wenxia/Services/PresentationArchiveStore.swift) writes replaceable layout artifacts atomically in a separate directory keyed by format and OS version. A renderer upgrade can rebuild the layout from the original messages.

## Build and tests

This guide covers [1.7 (build 2)](https://github.com/nmzqe/hesper-agent-for-ios/releases/tag/v1.7.0-build.2). The deployment target is iOS 17. The app and project documentation are primarily in Chinese.

1. Open [Wenxia.xcodeproj](ios开发/Wenxia.xcodeproj/) in Xcode on macOS. `Wenxia` is the internal project name. Allow Swift Package Manager to resolve dependencies. The formula package is included.
2. Select `Wenxia` and a simulator. For a device build, choose your team and set a unique bundle identifier in Signing & Capabilities.
3. In Settings → Model configuration (设置 → 模型配置), enter the endpoint, protocol, model ID and API key as required. Test a plain message before trying Agent mode with a tool-capable model. Your provider may charge for requests.

The development configuration includes Agent mode and diagnostics. Debug builds include a location-based background option under Background & Notifications, on by default. It requests low-accuracy updates during background generation. The App Store edition omits it and unlocks Agent mode through a one-time purchase. [Edition settings](ios开发/Wenxia/Services/AgentPurchase.swift)

**Trace a behavior to a regression case**

| Behavior | Test source |
| --- | --- |
| Finding a safe Markdown boundary | [StreamingBoundaryRegression](ios开发/tests/StreamingBoundaryRegression.swift) |
| Delivering packets and publishing text | [StreamingPipelineRegression](ios开发/tests/StreamingPipelineRegression.swift) |
| Reading position during a drag or deceleration | [ScrollStabilityRegression](ios开发/tests/ScrollStabilityRegression.swift) |
| Inspecting rendered formulas | [FormulaScreenshotProbe](ios开发/tests/FormulaScreenshotProbe.swift) |

The [tests](ios开发/tests/) include source and fixtures. Some scripts depend on local paths or device settings. See the [architecture](文档/架构.md), [streaming notes](文档/流式显示技术约定.md) and [decision log](文档/决策目录.md) for design history. Local test artifacts and backups mentioned in historical records are omitted.

## Contributing

- Questions, bug reports and suggestions are welcome in [Issues](https://github.com/nmzqe/hesper-agent-for-ios/issues).
- Pull requests are not merged. This project is built the way I picture it, and many details reflect my own ideas and taste, which I'd like to keep. I also work on it alone and don't have time to review pull requests. Ideas and suggestions are welcome in [Issues](https://github.com/nmzqe/hesper-agent-for-ios/issues).

## License and acknowledgements

The author's code and documentation are available under [GPL-3.0-or-later](LICENSE). Please use a different name and icon when publishing a modified build. Thanks to the maintainers of swift-markdown, swift-cmark, math.js, Chart.js and the other projects listed with their licenses in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
