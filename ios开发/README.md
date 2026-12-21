# Hesper iOS（开发版）

> **2026-12-10 22:41 1.9 开发装机**（第 322 条 + 第 320 条补漏）：`Services/JavaScriptSandbox.swift` 的 `measureScript` 两帧最多等 0.3 秒（后台不画画面时不再量不到、卡在 200 高）；`Views/JSWidgetViews.swift` 新 `WidgetReference.shownCallIDs`（显示用的同一个解析器，标题/表格/代码块里的引用不算放过了），`MessageBubble.answerDisplayText` 改用它。测试 `widgetGrow`、`widgetRef` 各加检查。[RESULTS](tests/results/20261210-322-widget-height/RESULTS.md)
>
> **2026-12-10 22:18 1.9 开发装机**（第 321 条）：打字时一键收起键盘——`Views/ChatInputAccessoryViews.swift` 新的共用 `KeyboardHideButton`（"⌨ 收起"，Agent 那个样子），`AskOtherRow` 框有焦点时放框右边；`Views/ChatView.swift` `composerBottomRow` 输入框有焦点时放发送键左边，整排 `ViewThatFits`（空隙 6，放不下 2）；回车照旧换行。没验收。见 [RESULTS](tests/results/20261210-321-keyboard-hide/RESULTS.md)。
>
> **2026-12-09 22:41 1.9 开发装机**（第 320 条）：AI 画的图出在回答里引用的位置——`Services/AdvancedTools.swift`（工具说明、结果给 `widget.embed`、记录加 `answerRef`；`JSWidgetStore.toolLineWidget` / `referencedWidget` / `noteShownInline` / `unreferencedWidgets`）、`Views/JSWidgetViews.swift`（`JSWidgetCard.placement`、`WidgetReference`）、`RichMarkdownRenderer.swift` / `RichMarkdownASTConverter.swift`（新块 `.widget`）、`MessageBubble.swift`（`MarkdownWidgetBlock`、`WidgetAwareAnswerText`、`answerDisplayText`、尾巴藏引用、复制换字）、`ChatView.swift`、`MessageBubbleChrome.swift`。回归 widgetRef 等相关块过（r2 83 项全过）；只装手机。见 [RESULTS](tests/results/20261209-320-widget-ref/RESULTS.md)。
>
> **2026-12-09 01:17 1.9 开发装机**（第 319 条）：PDF 转 Word——新加 `Services/DocxWriter.swift`（自己写 docx 和 zip）、`PDFWordReader.swift`（读字、线、底色、图片、图形，扫描页交给系统认字）、`PDFWordLayout.swift`（页眉页脚、版心、分节）、`PDFWordPageBuilder.swift`（表格、图表、公式、栏、段落）、`PDFWordConverter.swift`（入口、报错、给 AI 的说明）；`ConversationFileTools.swift` 加 `convert_file`（权限按"改文件"问，后台转、能停）；`ChatStore+ToolProcess.swift` 挂文件卡片；`ToolActivityIcon.swift` 图标。回归 files、tools、legal 617 项全过；只装手机。见 [RESULTS](tests/results/20261209-319-pdf-word/RESULTS.md)。
>
> **2026-12-02 23:16 1.9（1）装机**（第 310、312、313 条第一批）：模型配置页输入框值没变不存（`ProviderDetailPage` Binding、`updateAPIKey`）、`ProviderSettingsFileRepository.saveProvider` 跳过没改的配置、上下文长度正则只建一次；回答时"+"、对话设置能点，工具循环里长期记忆和中途压缩按发送时那份（`ChatStore.memoryToolsOffered`）；输入框下面固定"+"、对话设置、`ConversationFolderButton`、Agent 标签，去掉联网标签。见 [RESULTS](tests/results/20261202-310-312-313-batch1/RESULTS.md)。
>
> **2026-12-02 20:43 1.9（1）装机**（第 311 条）：网页邮箱读到的内容照普通网页存进对话（`WebBrowserTool.noteMailHost`，删 `hidin网页邮箱Arguments`）；推广装 App 页面那句规则；加载超时、截图失败先分析原因告诉模型（`AppBackgroundClock`、`loadTimeoutAnalysis`、`MaskOutcome`）；iOS 27 相关三组 + pipeline 全过。见 [RESULTS](tests/results/20261202-311-mail-context/RESULTS.md)。
>
> **2026-12-02 11:58 1.8 重新上传**（第 309 条）：`Views/Settings/UsageCharts.swift` 用量统计图去掉"按住再拖"，手指放在图上页面能上下滑；构建号 4，开发版 1.8（3）传 TestFlight、发布版 1.8（4）传 App Store Connect（没送审）。快照 `源码版本/1.8（4）`。见 [RESULTS](tests/results/20261202-309-chart-scroll/RESULTS.md)。
>
> **2026-12-02 07:51 1.8 定版上传**：开发版 1.8（1）传 TestFlight、发布版 1.8（2）传 App Store Connect（没送审）；两台六组全套过（`tests/StreamingInteractionRegression.swift` 改了 3 条没跟上第 303、305 条界面的旧测试）；构建号 2，快照 `源码版本/1.8（2）`。装手机时手机连不上，待装。见 [RESULTS](tests/results/20261202-1.8-2-upload/RESULTS.md)。
>
> **2026-12-02 06:39 1.8（1）装机（只装手机，没测试）**：第 307 条侧栏——`ContentView` 数据库读好就建好侧栏藏着（`SessionListUpdates(store:live:)`），第一下拉出来不用现建；`SessionListView` 照 Codex 的"会话侧栏"稿改样子（行不带底色、当前行浅底 + 短线、新对话一行、分组 / 收藏夹前面图标、组里缩进加竖线），小图 `Assets.xcassets/HesperMark`。见 [RESULTS](tests/results/20261202-307-sidebar/RESULTS.md)。
>
> **2026-12-01 21:33 1.8（1）装机（手机；iPad 12-02 06:23 补装）**：第 306 条上下文数——`ClientTokenUsage.contextTokenCount` 改成输入 + 输出 − 思考（没思考数按 0），Claude 格式读 `output_tokens_details.thinking_tokens`、`message_start` 先报输入（`ChatStore.noteRequestInput` → `liveContextTokens`），`CompactionEngine.realContextTokens` 老回答调过工具不拿合计当上下文；`MARKETING_VERSION = 1.8`、`CURRENT_PROJECT_VERSION = 1`。`usage` 块加第 306 条 6 项。见 [RESULTS](tests/results/20261201-306-context-estimate/RESULTS.md)。
>
> **2026-12-01 01:52 1.8 开发版（包上版本号仍是 1.7（2））装机（手机 + iPad）**：第 305 条翻版本——写完的版本整段直接出（`switchesToFinishedVersion`）、解析模型翻版本先读缓存（`setCompletionIdentity(_:finished:)` + `submitCompletion`）、没缓存先量块高（`measureBeforeVersionCommit`）、换上那份带 `IncrementalMarkdownPresentation.versionSwitch` 让占位决定像刚进来一样、版本缓存 `RichTextPresentationPreparation.prepareNeighborVersions` + `CompletedMarkdownPresentationCache.pinVersions`（25MB/50MB，算进 `MarkdownDrawBudget` 500MB）、切换钮 `pinAnchor(_, duration: 1.5)`。新回归块 `versionSwitch`。见 [RESULTS](tests/results/20261201-305-version-switch-cache/RESULTS.md)。

> **2026-12-01 00:29 1.8 开发版（包上版本号仍是 1.7（2））装机（手机 + iPad）**：第 305 条你那条下面的重试存成你那条的新版本（`ChatStore.retryUserMessageAsNewVersion`，和编辑共用 `startUserVariant`，记忆撤销照旧），折起过程时回答最下面翻最早有版本的那一轮（`MessageBubble.messageActions(foldsProcess:)`）；没跑回归，见 [RESULTS](tests/results/20261201-305-retry-variant-side/RESULTS.md)。

> **2026-11-30 21:26 1.8 开发版（包上版本号仍是 1.7（2））装机（手机 + iPad）**：第 303 条侧栏（`SessionSidebar` 顶上 Hesper + 新对话、三段标题＋、平铺行、底下设置）、设置首页两行（`SettingsNavRow`，左上返回）、用量统计（深色卡片 `HesperArt`、三格菜单、柱状分输入输出、活跃日历）、编辑配置选中行、回答统计勾选表、第 304 条压缩 10%–90% 只填 Token；没跑回归（用户说的），见 [RESULTS](tests/results/20261130-303-sidebar-settings-usage/RESULTS.md)。

> **2026-11-30 01:44 1.7（2）定版、上传、装机（手机 + iPad）**：工程构建号 1 → 2；发布版 1.7（2）、开发版 TestFlight 1.7（1）上传（没送审）；快照 `源码版本/1.7（2）`。iPad 装机脚本原来拿错 DerivedData（拿了根目录工作区那个 = 手机上一次的包），改成按工作区路径找；以后照 `tests/results/20261130-1.7-2-upload/install-both.sh` 抄（第 298 条）。

> **2026-11-30 00:53 1.7（1）装机（手机 + iPad）**：第 297 条思考强度点"强制"不再先跳回去（`ParameterControl` 记住刚点的值）、改对话设置只存这一个对话（`ChatStore.persistChangedSession`）；第 296 条小窗卡片按聊天栏实际宽度算（`JavaScriptSandbox.chatCardWidth` / `measuredChatWidth`，iPhone 不变、iPad 不再被切）。两台六组全套，iOS 26 网页层偶发见 `tests/results/20261129-296-297-card-width-reasoning-pick/`。

> **2026-11-29 21:59 1.7（1）装机（手机 + iPad）**：App 内更新日志 1.7 补全成 11 行（`Resources/Help/changelog.md`，也是商店"新增内容"原文；`tests/results/20261129-1.7-changelog/`）。

> **2026-11-29 20:45 1.7（1）装机（手机 + iPad）**：第 293 条思考强度页选档都用 `ParameterControl.reasoningMenuRow`（一行"强度"菜单）：`.toggle` 不思考 / 开启，`.toggleWithEffort` 不思考 / 默认 / 各档（`toggleWithEffortBinding`），只能思考的"手动"、"强制"的强度也用它；去掉 `reasoningLevelPicker`；`ReasoningEffort.none.title` 改"不思考"（`tests/results/20261129-293-reasoning-menus/`）。已实施、待验收。

> **2026-11-29 18:53 1.7（1）装机（手机 + iPad）**：第 292 条网页编辑框进元素清单、`type` 用 execCommand 像真打字那样插字（`WebBrowserTool.extractScript` / `actionScript`）；第 285 条"强制"两行改成 `.menu`、选项 enabled / adaptive、去掉"实际发送"（`ParameterControl.forcedReasoningControls`）；第 286 条 `SessionFoldMotion` / `SessionFoldContainer` 折叠动画、点分组只 `saveFavoriteFolders`（`tests/results/20261129-285-286-forced-menu-fold/`）。已实施、待验收。

> **2026-11-29 17:28 1.7（1）装机（手机 + iPad）**：第 284 条点"开 / 自适应"、点强度只存这一个模型的能力文件（`ProviderSettingsFileRepository.saveParameterSupport(_:onlyModel:)`，`ChatStore+Probes` 两处）；第 286 条去掉侧栏"全部收起"小圆钮（`tests/results/20261129-284-286-switch-stutter/`）。已实施、待验收。

> **2026-11-29 15:38 1.7（1）装机（手机 + iPad）**：第 286 条收藏夹照对话分组来、两整块能收起、一键全部收起、每行菜单改成放入 / 更换 / 移出（`SessionListView.swift` 的 `SessionSections.folderBlock`、`SessionBlockTitle`；`ChatStore.dropSessions(_:before:into:from:)`）；第 285 条思考强度"强制"Anthropic 格式拆成开关 + 强度、加 extra、探测先试开关（`ReasoningRequestResolver.forcedSwitch`、`ParameterProbeEngine.probeReasoningEffortLevels`）；第 283 条画图工具说明加拖动方向规矩。iOS 27 全套全过，iOS 26 只掉网页小部件两条（单独重跑过）。见 [RESULTS](tests/results/20261129-283-285-286-folders-forced/RESULTS.md)。

> **2026-11-28 22:08 1.7（1）装机（手机 + iPad）**：第 282 条打开左边侧栏、用量统计第一下卡——侧栏先一屏、每帧补一批，关了留着、关着打字不跟着算，每行只在自己变了才重算；用量统计分帧出；开发版诊断开关加"卡顿记录"。iOS 27 全套全过，iOS 26 只剩网页层偶发。已实施、待验收。见 `tests/results/20261128-282-first-open-stall/RESULTS.md`。

> **2026-11-28 17:38 1.7（1）装机（手机 + iPad）**：第 280 条空收藏夹照常列着、第 281 条拖动落点改成两行中间一条线（`SessionDropLine`，`tests/results/20261128-280-281-sidebar-line/`）；16:34 第 275、277、278 条侧边栏对话分组（能收起的文件夹排最上面、"…"里"放入对话分组"）、"选择"全屏一次删 / 移几个、长按拖动（震一下、两行让开、拖到分组名上放进去），iPad 左栏同一套（`Views/SessionListView.swift` 的 `SessionSidebar`）；同天 15:10 第 273 条 iPad 上的字说"iPad"、15:15 第 276 条模型配置页"取消""保存"放顶栏；05:1x 第 274 条浏览器收起、工程改成 iPhone + iPad。证据 `tests/results/20261128-275-sidebar-groups/RESULTS.md`。

> **2026-11-27 17:5x 第 271 条：清单核对 + 模拟器点测**（没改 App 代码）：242～246、252、259、260、269、270 等 18 条状态改已解决；模拟器上点过 201、242～246、252、259、260 都对；**256（下载/上传权限、搜索引擎重开丢失）、258（联网检测结果行太高、图标名 `checkmark.circle.dashed` 不存在）实测还在**，等用户定。记录 `tests/results/20261127-271-ui-walkthrough/RESULTS.md`。

> **2026-11-27 09:5x 1.6（4）定版上传**：更新日志 1.6 加三行（修复缓存命中率低的 bug、更新交互逻辑、修复 SVG 渲染问题）；快照 `源码版本/1.6（4）`；装主力手机 1.6（4）；发布版 1.6（4）、开发版 1.6（3）已上传，没送审。见 `tests/results/20261127-1.6-4-upload/RESULTS.md`。

> **2026-11-27 03:33 已装机（主力手机，开发版 1.6（4））·第 268～270 条**：请求体按字母排序（`JSONEncoder.modelRequest()`，缓存命中）；思考强度"强制"（`ParameterOverride.forced`、`ReasoningRequestResolver.forced*`）、档位名英文；小部件卡片 AI 不写高度就自适应、活卡片内容变高跟着长（`sizeWatchScript` → `JSWidgetStore.grow`），写了就固定（`fixedHeight`）；系统提示和工具说明跟着改。证据 [20261127-269-270-thinking-widget](tests/results/20261127-269-270-thinking-widget/RESULTS.md)、[20261127-cache-sorted-keys](tests/results/20261127-cache-sorted-keys/RESULTS.md)。没上传。

> **2026-11-27 02:1x 已装机（主力手机，开发版 1.6（2））；1.6 定版，发布版 1.6（2）、开发版 1.6（1）02:09 已上传（没送审）**：1.6 这一版——动画导出成视频（第 265 条，第二版：两级带尖头的菜单选时长 / 码率 / 帧率，一个循环、完整、自定义手填最多 1000 秒，进度和剩余时间，跟 App 配色；`Services/WidgetVideo.swift`、`Views/WidgetVideoBar.swift`），回答里的图片点一下就看（第 266 条），上下文里的缓存命中率（第 216 条），去掉存相册。见 [265b RESULTS](tests/results/20261126-265b-export-menu/RESULTS.md)、[1.6 上传 RESULTS](tests/results/20261127-1.6-2-upload/RESULTS.md)、[266 / 216 RESULTS](tests/results/20261126-266-images-cache-1.6/RESULTS.md)。

> **2026-11-24 20:26 已装机（主力手机，开发版 1.5（1））·第 249 条②④存完读回、拼请求提速**：存对话时顺手核对每行"读回来会不会变样"（本来就解码一遍），都不变就留一份"读库会读出来的样子"（`committedSessions`），存完读回时库里版本号、指纹、时间没变就用它、照样挂附件，变了或有怪情况（坏行、编号重复、标题夹空字符）照旧整段读；拼请求时长回答不再整段比失败占位语（`isFailurePlaceholder`），工具目录每条记录那一行记住（`ContextDirectoryCache`）。整套、古怪场景、拔电、怪场景、长对话、两台全套都过（iOS 26 只有浏览器 / JS 老偶发），[RESULTS](tests/results/20261123-persistence-shadow/RESULTS.md)。

> **2026-11-24 04:39 已装机（主力手机，开发版 1.5（1））·第 249 条①③长对话存库提速**：出字时每 3 秒存新字前，对话版本号和指纹没变就直接存、不再读整个对话核对（`generationLeaseMatchesStoredSessionLocked`）；存整个对话时没变的消息、工具记录（库里那行指纹和位置也没变）不再重新编码和写入（`prepareSessionForPersistence`）。1.5 更新日志改成用户定的三条。两台全套（iOS 26 两项老偶发）、长对话、怪场景、断电都过，证据 [RESULTS](tests/results/20261123-persistence-shadow/RESULTS.md)。

> **2026-11-23 03:2x 已装机（主力手机，开发版 1.5（1））·第 249 条问题二第一刀 + 第 252 条**：格子被列表扔掉时把它的界面外壳从列表控制器上摘掉（`PreparedMessageCell.deinit`），长对话 30 分钟外壳不再跟着轮数涨；对话设置去掉一行小字。见 [RESULTS](tests/results/20261122-long-chat-cpu/RESULTS.md)「fix1」。

> **2026-11-20 00:2x 已装机（主力手机，开发版 1.4（1））·1.4 收尾 + 定版**：第 239 条 AI 改图只换同一条回答里的卡片，前面回答的留着（`JSWidgetStore.isFromEarlierAnswer`，结果 `widget.kept_earlier`）；第 235 条 faq 删点名服务商那问；第 237 条小补（`.lan`/`.home` 本地名字、上传卡字、`web_page_read_file` 走 `checkDownloadAddress`、`web_page_image` 纯数字地址先问、买东西前先确认）；更新日志 1.4 七条。iOS 27 六组全过。快照 `源码版本/1.4（1）/`，证据 `tests/results/20261119-1.4-final/`；00:38 开发版传 TestFlight 1.4（1）（`tests/results/20261120-1.4-1-testflight/`）。

> **2026-11-19 02:33 已装机（主力手机，开发版 1.4（1））·第 237 条第 4、6、7 条 + 两轮安全攻防**：互联网网页跳进局域网当场问（`.localRedirect`，`noteBlockedLocalTarget`）；邮件里的链接在跳转、直接开、读文件下载时问（`.mailLink`，`Navigation.mailHostShown`、`mailSeenSites`、`WebMailSites.isInsideMailbox(url)`）；接手时网页弹框上加 App 提醒框（`WebPageDialogController`）；付款按钮认得更全（`normalizedLabel`、`labelUnits`、`extraLabels`）。两台模拟器六组全过（iOS 26 两块单独重跑过）。UUID `CE5869D0-E6C8-3709-A82A-B36BA0358DC7`。证据 [RESULTS.md](tests/results/20261119-237-items-4-6-7/RESULTS.md)。

> **2026-11-18 21:52 已装机（主力手机，开发版 1.4（1））·第 236 条浏览器规则**：用完的网页及时关；打不开互联网上的 http 网页（苹果默认不让），先换 https；多次点击没反应别再点、告诉用户原因；App 内更新日志 1.4 加一行。只改提示词，只跑了 `browserSkill`、`legal` 两块（40 / 0）。见 [RESULTS](tests/results/20261118-236-click-rules/RESULTS.md)。

> **2026-11-18 20:15 已装机（主力手机，开发版 1.4（1））·第 207 条第二轮 + 第 234 条这一批（第 225、231、233 条）**：模型配置页按第三版改、没填完的留成草稿（UserDefaults `wenxia.configurationDrafts.v1` + Keychain）、测试模型（`ParameterProbeEngine.testModel`）；拍照改用系统相机 + 苹果标记（`CameraImageEditorView.swift`）；interaction 分 9 个小组（`suiteBlocks`，`VERIFY_ONLY`，对照表 [tests/测试分组.md](tests/测试分组.md)）；版本号 1.4（1）、更新日志写了 1.4。细节 `架构.md` §23～25，见 [RESULTS](tests/results/20261118-225-231-233/RESULTS.md)。

> **2026-11-17 03:02 已装机（主力手机，开发版 1.3（1），版本号没改）·第 213 条设置首页、对话设置改版**：首页分三组、小标题放缝里、状态写右边（`SettingsValueRow`）；对话设置首屏四块开关磁贴 + 六个二级页（`ConversationQuickSettingsSheet`）。只跑了交互组（用户"随便跑一下按钮能点开就行"）。见 [RESULTS](tests/results/20261117-213-settings-ui/RESULTS.md)。

> **2026-11-16 23:30 已装机（主力手机，开发版 1.3（1））；1.3（1）开发版 23:35 已传 TestFlight**：版本号改 1.3、更新日志加「## 1.3」，第 206、207 条在里面；快照 `源码版本/1.3（1）/`。见 [RESULTS](tests/results/20261116-1.3-1/RESULTS.md)。

> **2026-11-15 01:46 已装机（主力手机，开发版 1.1（7））·发送时"本地会话状态已变化"、拼音没选字就发送留一份（问题清单第 197、198 条）**：第 197 条：`ChatStore.reconcilePersistedSessionIfNeeded` 原来只要等待期间内存改过就整个跳过合并；改成内存改过、库里版本号不比内存旧（真会撞车）时，把库里已收尾的工具状态、附件降级、工具交互合进内存现在这份，版本号推过库里（`touchSession`）再补存一次；内存比库新（流式输出时的常态）照旧跳过。第 198 条：发送键先看输入框是不是在组字（`ComposerMarkedText`，`Views/ChatView.swift` 末尾）；在组字就先失去焦点、最多等 0.3 秒让键盘确认，再发送、清空，等的时候发送键不接第二下。回归：pipeline 组新加 5 条（`regressionRevisionRace` 3 条、组字 2 条），组字测试最后等 1 秒让键盘收完。见 [RESULTS](tests/results/20261115-197-198/RESULTS.md)。

> **2026-11-14 03:42 已装机（主力手机，开发版 1.1（7））；商店版 1.1（7）03:42 已上传**：第 183、184、186～190 条这一批（上下文数、标题、压缩、停下不冒图、改图 edit_of / 同名自动换 / 第 3 次改提醒、后台截图 20 秒、浏览器上传下载、搜索引擎、网页 6 / 10、局域网 / 互联网、更新日志）。两台全套四组 + 相关组没有新的没过项；商店版 archive 核对过（`com.example.hesper`、1.1、7、没有后台定位、没有调试代码），03:42 上传；TestFlight 用的开发版 build 8（商店包名、Agent 不用买、带定位保活，第 193 条）03:55 上传，送审只选 7；快照 `源码版本/1.1（7）/`。见 [RESULTS](tests/results/20261114-release-1.1/RESULTS.md)。

> **2026-11-12 02:10 已装机（主力手机，开发版 1.0（6）；发布版 1.0（6）02:14 已上传）·去掉 OpenAI 后台模式、"切到后台"只认真进后台、流式超时 3 分钟（问题清单第 179 条）**：`ResponsesAPIClient.swift`、`HTTPTransport.swift` 恢复成 11-11 22:55 加后台模式之前那份；`ChatStore` 到点不再 `park`，`appIsActive` / `lastInactiveAt` 换成 `appIsInBackground` / `lastInBackgroundAt`（`ContentView` 传 `scenePhase == .background`）；`HTTPTransport.streamIdleTimeout = 180`（请求和会话都设），超时仍是 `URLError(.timedOut)`、只换那句话；聊天页"正在接上回答"、设置"OpenAI 后台模式"、帮助和隐私政策那段去掉（同意版本仍 3）。回归准备脚本 HTTPTransport 锚点两种写法都接。回归四组全跑，12 项思考框旧问题没过（第 181 条，测试要清 `reasoning.expandsNewThinking`、分块期望跟上 780）。证据 [RESULTS](tests/results/20261112-release-1.0-6/RESULTS.md)。
>
> **2026-11-12 01:15 已装机（主力手机，只装开发版）·开发版加回定位保活（问题清单第 180 条）**：`Wenxia/Info-Dev.plist`（Debug 配置专用，多了后台定位和定位说明；Release 仍用 `Info.plist`，两份的其他键要一起改）；`AnswerBackgroundRun` 的定位保活全在 `#if DEBUG` 里（`willResignActive` 开、`didBecomeActive` / 全部写完关，UserDefaults `dev.locationKeepAlive` 默认开，`covers(_:)` 商店版恒 false）；`ChatStore.beginSendBackgroundTask` 到点先看 `covers`；设置"后台与提醒"最上面 `#if DEBUG` 开关。Release 另编核对没有定位；回归测试两项跟着改，回归副本只编译成功、没跑。证据 [RESULTS](tests/results/20261112-dev-location-keepalive/RESULTS.md)。
>
> **2026-11-11 23:40 已装机（主力手机，开发版 1.0（5））；发布版 1.0（5）已打包、没上传·补改 App 内帮助、回归测试跟上（问题清单第 173 条）**：`Resources/Help/faq.md` 去掉"定位保活"、三份协议，补"回答时屏幕不锁"、OpenAI 后台模式、图片"强制发送"；`tests/StreamingInteractionRegression.swift` 31 处跟上（后台模式、定位都没有，后台与提醒页，两份协议、同意版本 3，压缩不再保活，图片自动探测认单个模型的选择、强制发送）；`scripts/prepare-streaming-regressions.mjs` 两处锚点跟上 11-10 的思考框改动；`scripts/install-ios-device.sh` 的 `JOBS` 默认 0；`CURRENT_PROJECT_VERSION` = 5（1.0（4）打了包没上传，快照不覆盖所以加一）。回归副本只编译成功、没跑。证据 [RESULTS](tests/results/20261111-release-1.0-5/RESULTS.md)。
>
>
>
这是 Hesper（曾用名开发测试、问匣）的 iOS 开发版客户端，使用 SwiftUI 开发。功能设计和协议行为是安卓版本对齐的主要参考。当前工程 Bundle ID 是 `local.wenxia.app`，Xcode 安装显示名和 App 内主标题都是“开发测试”。

当前图片历史策略（2026-11-02 第 154 条起）：所有图（用户发的、回答里的、工具拿到的）都有 `img_` 短编号，跟对话存、不归零；消息末尾带"[附图编号（按顺序）：…]"，工具结果带 `image_ref`。没被压缩的消息里的图，请求格式/模型确认支持图片时一直带真实图片；压缩掉的列在 `[压缩前的图片]`（编号和来源），模型用 `view_earlier_image` 按编号取。`[历史图片]`、`read_image`、图片轻量摘要已删。（当时）当前图片历史策略（2026-10-24 第 76 条起；10-31 核对）：没被压缩的消息里的图，当前请求格式/模型确认支持图片时一直带真实图片；压缩掉的普通图片和 PDF 派生图不在上下文里，列在 `[压缩前的图片]`，模型用 `view_earlier_image` 按序号取（2026-08-30～10-23 是“最近 3 个已完成轮次”的窗口）；不向模型发送 `[历史图片]`、`image_ref` 或轻量图片摘要，也不开放 `read_image`。原图、PDF 原文件、派生图和 `img_###` 本地账本仍保留，仅供本地显示与恢复；当前轮新上传图片不受影响。

当前 PDF 输入策略（2026-08-31）：所有对话请求格式统一在本地把 PDF 转成逐页 Markdown 和独立真实图片块，原 PDF 字节不外发。模型输入按“本页 Markdown → 本页图片”逐页排列；支持图片的协议发送真实图片块，不支持图片时发送扁平 Markdown 和视觉省略说明。图片不写成本地 Markdown 路径，也不把 Base64 放进 Markdown。当前只保证页级顺序，不包含页内坐标级交错、OCR、复杂表格结构化或完整 PDF 版式恢复；非 PDF 文档保持原有编解码和文字 fallback。

## 本地运行

最方便的入口是项目根目录 workspace：

```text
<项目根目录>/Hesper.xcworkspace
```

也可以直接打开 iOS 子项目 workspace：

```text
<项目根目录>/ios开发/Hesper.xcworkspace
```

两者都会打开同一个 `Wenxia` scheme。根目录 workspace 只是快捷入口，实际 Xcode 工程仍在：

```text
<项目根目录>/ios开发/Wenxia.xcodeproj
```

打开 Xcode 后，选择可用的 iOS Simulator，点击运行 `Wenxia` scheme。

## 技术栈

| 项目 | 说明 |
| --- | --- |
| UI | SwiftUI |
| 语言 | Swift 6.0 |
| 最低系统 | iOS 17.0 |
| 工具 | Xcode 27.0 正式版（2026-10-01 起；Beta 版已移除） |
| Scheme | `Wenxia` |
| Bundle ID | `local.wenxia.app` |
| 安装显示名 | `Hesper`（11-04 第 163 条起；当时是 `开发测试`）；发布版见 `scripts/make-release.py`（默认临时 `Hesper 发布`、`local.wenxia.release`；11-04 19:4x 起加参数生成正式的 `Hesper`、`com.example.hesper`） |
| API Key 存储 | iOS Keychain |

## 文件结构

```text
ios开发/
├── README.md
├── Hesper.xcworkspace              ← 正确的 Xcode 打开入口
├── Wenxia.xcodeproj              ← Xcode 工程文件，不能删除
├── scripts/
│   ├── run-ios-sim.sh            ← 构建、安装并启动模拟器 app 的脚本
│   ├── install-ios-device.sh     ← 构建、安装并尝试启动真机 app 的脚本
│   ├── prepare-streaming-regressions.mjs   ← 生成隔离回归工程（把 tests/*.swift 追加进生产源码）
│   ├── prepare-presentation-regressions.mjs
│   ├── run-streaming-regressions.mjs       ← 在模拟器里跑指定套件并取回 JSON
│   └── inspect-conversations.py  ← 本地只读对话原文工具
├── tests/                     ← 回归与探针源码（非 XCTest）
│   └── results/<日期-主题>/    ← 每批的 RESULTS.md、JSON 证据、安装回执
├── FormulaEngine/             ← 自有公式引擎及其验证夹具
├── backups/ tmp/              ← 早期备份与隔离实验/构建产物，可再生成
└── Wenxia/
    ├── WenxiaApp.swift           ← App 入口
    ├── Models/                   ← 协议、设置、消息、会话模型
    ├── Services/                 ← 网络、存储、Keychain、请求路由
    ├── Views/                    ← 聊天、会话列表、设置等界面
    │   ├── ChatView.swift
    │   ├── ChatScrollSupport.swift ← 聊天滚动指标、跟随控制和 UIKit 观察器
    │   ├── ChatPickerSheets.swift ← 收藏夹、模型选择 Sheet 和模型选择按钮
    │   ├── ChatEmptyStateViews.swift ← 空会话（小点阵 + 模型名）和损坏会话提示视图
    │   ├── ChatInputAccessoryViews.swift ← 输入栏"+"菜单、Agent 模式说明页、询问卡 / 问题卡、附件条和消息编辑 Sheet
    │   ├── ChatProbeStatusViews.swift ← 参数探测状态展示
    │   ├── ConversationQuickSettingsSheet.swift ← 对话快捷设置 Sheet
    │   ├── MessageBubble.swift ← 气泡主体与中文富文本、流式播放、TextKit、CJK、LaTeX
    │   ├── MessageBubbleChrome.swift ← 工具时间线、工具行 / 浏览器行、小点阵（`DotMatrixSpinner`）、恢复卡、附件和生成图片等非富文本壳层
    │   ├── MarkdownInlineRenderer.swift ← 正文一行字怎么画：行内样式、`<mark>` 高亮、注音、行内公式、中文旁加粗/斜体记号整理和它们的缓存（第 207 条 11-16 从 MessageBubble.swift 原样拆出）
    │   ├── PlainTextBlocks.swift ← 思考区分块显示：思考的字按段冻成块、只建屏幕附近的、量高度、共用内存额度（第 207 条 11-16 从 MessageBubble.swift 原样拆出）
    │   ├── MarkdownTableViews.swift ← 表格：SwiftUI 表格、UIKit 分块画的表格、大表格的滑动框、横向滑动提示条（第 207 条 11-16 从 MessageBubble.swift 原样拆出）
    │   ├── RichMarkdownRenderer.swift ← reasoning 与 answer 共用的 Markdown/LaTeX 解析模型
    │   ├── RichMarkdownASTConverter.swift ← 语法树转成显示用的块和行内节点、网址自动识别、中文旁加粗斜体兼容（第 207 条 11-18 从 RichMarkdownRenderer.swift 原样拆出）
    │   ├── MathPlaceholderPreprocessor.swift ← 解析前把公式换成占位符、保护代码块和 HTML 块（第 207 条 11-18 从 RichMarkdownRenderer.swift 原样拆出）
    │   ├── SettingsView.swift    ← 设置入口；正在按职责逐批拆分
    │   └── Settings/
    │       ├── SettingsComponents.swift  ← 设置页与对话设置共用展示组件与按钮样式
    │       ├── RequestFormatViews.swift  ← 请求格式选择页和卡片
    │       ├── ContextWindowLimitControl.swift ← 上下文上限和自动压缩阈值控件
    │       ├── MemoryManagementViews.swift ← 持久化记忆管理页、列表行和编辑页
    │       ├── GeneralSettingsPage.swift ← 主题、字号、显示和通用设置页
    │       ├── ProviderListAndCreation.swift ← 供应商列表和空白配置创建页
    │       ├── ProviderDetailPage.swift      ← 供应商详情、上下文选择和模型选择 Sheet
    │       └── ModelListContent.swift        ← 默认模型页、模型列表和模型行
    ├── Assets.xcassets/          ← App 图标和颜色资源
    └── AssetSources/             ← 图标源文件
```

当前拆分状态（2026-10-31 按 `wc -l` 实测，含空行和注释）：`SettingsView.swift` 272 行；`ChatView.swift` 1,972 行，快捷设置文件 `ConversationQuickSettingsSheet.swift` 1,020 行；`ConversationDatabase.swift` 4,496 行；`ChatStore.swift` 11,428 行，另拆出的 `ContextWindowFeedbackParser.swift` 281 行；`MessageBubble.swift` 16,013 行，另拆出的非富文本 `MessageBubbleChrome.swift` 2,324 行；`Wenxia/` 下全部生产 Swift 106 个文件、103,406 行。这些文件在拆分之后一直在增长，数字以现测为准。2026-11-16 起按第 207 条继续拆 `MessageBubble.swift`（一块一块原样搬，不改行为）：第 1 步拆出 `MarkdownInlineRenderer.swift`，第 2 步拆出 `PlainTextBlocks.swift`，第 3 步拆出 `MarkdownTableViews.swift`，`MessageBubble.swift` 17,031 → 14,746 → 13,929 → 12,378 行，拆到这里先停；进度见[问题清单第 207 条](../文档/问题清单.md)。**11-18 第二轮**（同样原样搬、只改可见范围）：`AppSettings.swift` 3,474 → 357 行（拆出 `APIConfigurationTypes`、`APIConfiguration`、`APIConfiguration+ContextCatalog`、`ConfigurationTemplates`、`SettingsOptions`、`TextEncodingSettings`）；`WebBrowserTool.swift` 4,109 → 3,123（拆出 `WebBrowserToolDefinitions`、`WebBrowserPolicy`、`BrowserLiveWindow`、`BrowserSearchEngine`）；`ChatMessage.swift` 2,739 → 1,145（拆出 `ChatAttachment`、`TextAttachmentDecoder`）；`RichMarkdownRenderer.swift` 3,268 → 884（拆出 `RichMarkdownASTConverter`、`MathPlaceholderPreprocessor`）；`ChatStore.swift` 11,386 → 10,056（拆出 `ChatStore+ToolProcess`、`+Cancellation`、`+SessionPersistence`）；`ConversationDatabase.swift` 4,091 → 2,822（拆出 `ConversationDatabase+Recovery`）。`Wenxia/` 下 133 个 Swift 文件、109,439 行。证据 [RESULTS](tests/results/20261118-207-split-round2/RESULTS.md)。

拆分当时那两个大文件批次（拆分前后行数：`ConversationDatabase.swift` 5,090→3,758，`ChatStore.swift` 7,569→7,380，`MessageBubble.swift` 7,897→7,288；其余行数是拆分当时的值）的正文与主文件余量对账、工程登记、Debug/Release 构建和专项测试均通过，DeepSeek V4 Flash 最终只读审核均接受，阻塞/高/中问题为 0。两个主文件合计减少 798 行，全部生产 Swift 只净增 3 行。测试使用的专用模拟器已经关闭并删除，Simulator 已退出；本阶段没有安装到手机。

`MessageBubbleChrome.swift` 只保存工具时间线、恢复卡、错误详情、附件、头像、生成图片等非富文本壳层。中文富文本、reasoning、流式播放、Markdown 缓存、TextKit、CJK 和 LaTeX 核心仍原样留在主文件；当前生产解析器的 10 组中文样例已通过。后续继续按高风险处理，宁可少拆也不误删。每次只做一个自然小批，完成自查、必要测试、V4 审核和文档更新后停止；若启动模拟器，收尾时必须关闭。

主要服务文件：

```text
Services/
├── HTTPTransport.swift
├── OpenAIClient.swift
├── ResponsesAPIClient.swift
├── ChatCompletionsAPIClient.swift
├── AnthropicAPIClient.swift
├── GeminiAPIClient.swift
├── DashScopeAPIClient.swift
├── ImageGenerationAPIClient.swift
├── DashScopeImageAPIClient.swift
├── ParameterErrorParser.swift
├── ContextWindowFeedbackParser.swift
├── ParameterProbeEngine.swift
├── ChatStore.swift
├── ChatStore+SessionSignature.swift
├── ChatStore+ModelDiscovery.swift
├── ChatStore+ToolProcess.swift       ← 工具过程那几行、工具结果流式请求（第 207 条 11-18 原样拆出）
├── ChatStore+Cancellation.swift      ← 停止、中断、切后台（第 207 条 11-18 原样拆出）
├── ChatStore+SessionPersistence.swift ← 对话存盘和对账（第 207 条 11-18 原样拆出）
├── CompactionEngine.swift
├── MemoryStore.swift
├── ModelContext.swift
├── ToolCalling.swift
├── KeychainStore.swift
├── PersistenceStore.swift
├── ConversationDatabase.swift
├── ConversationDatabase+SQLite.swift
├── ConversationDatabase+Memory.swift
├── ConversationDatabase+Sessions.swift
├── ConversationDatabase+Generations.swift
├── ConversationDatabase+GenerationState.swift
├── ConversationDatabase+Tools.swift
├── ConversationDatabase+Recovery.swift ← 启动检查诊断、恢复没存完的回答（第 207 条 11-18 原样拆出）
└── ProviderSettingsFileRepository.swift
```

主要能力表与参数模型：

```text
Models/
├── APIProtocolMode.swift              ← 请求格式和服务端联网字段表
├── ProviderCapabilityCatalog.swift    ← 精确 URL、请求格式和模型匹配的公共规则
├── ImageInputCatalog.swift            ← 图片输入能力与图片请求编码策略表
├── ReasoningRequestCatalog.swift      ← 思考字段策略、可用选项和请求值映射表
├── ModelParameter.swift               ← 普通参数、推理选项及协议适用性
└── ModelParameterSupport.swift        ← 参数、图片、思考和联网探测缓存
```

请求路由大致为：

```text
ChatStore
  -> 图片 / 思考 / 联网能力解析
  -> ResolvedParameterPlan
  -> OpenAIClient
    -> ResponsesAPIClient
    -> ChatCompletionsAPIClient
    -> AnthropicAPIClient
    -> GeminiAPIClient
    -> DashScopeAPIClient
    -> ImageGenerationAPIClient
    -> DashScopeImageAPIClient
      -> HTTPTransport
```

图片和思考不是只按模型名判断。运行时使用：

```text
规范化后的精确 Base URL
+ APIProtocolMode
+ 模型名称或受控模型前缀
```

同一模型在 Chat Completions、Responses、Anthropic、Gemini 或 DashScope 格式下会读取不同策略。未命中内置表时才主动探测，探测成功后把实际字段策略保存到当前精确组合的缓存中。

## 工具位置

| 用途 | 位置 |
| --- | --- |
| Xcode | `/Applications/Xcode.app`（Xcode 27.0 正式版，2026-10-01 起唯一使用） |
| 命令行构建 | `DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer" xcodebuild` |
| 根目录快捷入口 | `<项目根目录>/Hesper.xcworkspace` |
| iOS 子项目入口 | `<项目根目录>/ios开发/Hesper.xcworkspace` |
| iOS 辅助脚本 | `<项目根目录>/ios开发/scripts/run-ios-sim.sh` |
| iOS 真机安装脚本 | `<项目根目录>/ios开发/scripts/install-ios-device.sh` |
| 默认 iOS 真机 | `<设备名>`，Xcode id `<设备 UDID>`，CoreDevice id `<CoreDevice ID>` |
| 安卓版工程 | `<项目根目录>/安卓开发/` |

iOS 不使用 `<旧项目根目录>/安卓开发环境/`。安卓工具链和 iOS 工具链互不影响。

## 打开和运行

Xcode 打开入口：

```text
<项目根目录>/Hesper.xcworkspace
```

如果只想打开 iOS 子项目，也可以使用 `<项目根目录>/ios开发/Hesper.xcworkspace`。

在 Xcode 中选择任意可用的 iOS Simulator 或真机，然后运行 `Wenxia` scheme。真机运行需要在 Xcode 的 `Signing & Capabilities` 中选择 Apple 开发团队。

当前默认真机是：

```text
<设备名>
```

命令行构建、安装并尝试启动到这台真机：

```bash
cd "<项目根目录>/ios开发"
DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer" ./scripts/install-ios-device.sh
```

如果手机锁屏，安装仍会成功，但远程启动会被 iOS 拒绝；解锁后在手机桌面点“开发测试”即可。

如果手机提示开发版 app 不可用、无法验证，或点开没有反应，优先检查开发签名描述文件是否过期。`scripts/install-ios-device.sh` 已带 `-allowProvisioningUpdates`，会在有可用 Apple 开发账号登录 Xcode 的情况下尝试自动刷新 `local.wenxia.app` 的开发描述文件；仍失败时，打开 Xcode 的 `Signing & Capabilities`，确认 Development Team 后重新运行。

命令行验证构建：

```bash
cd "<项目根目录>/ios开发"
DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer" \
  xcodebuild -workspace "Hesper.xcworkspace" -scheme Wenxia -configuration Debug -sdk iphonesimulator -destination "generic/platform=iOS Simulator" build
```

## 呈现性能诊断

开发版在「设置 → 诊断开关」按组开启性能探针，选择保存在本机并跨重启保留。默认全关；性能时间线组供 Instruments 的 Points of Interest/OSLog 查看 `Presentation` 类别。其余类别、启动覆盖、关闭成本和记录去向统一见 [技术约定 §7](../文档/流式显示技术约定.md#7-源码与验证入口)，开关及重启验证见 [RESULTS](tests/results/20260928-persistent-diagnostics/RESULTS.md)。Release 不提供此入口。

真机 `.ips` 由 iOS 独立生成，不受这些开关控制；采集入口见 [卡顿日志说明](../卡顿日志/README.md)。读取时核对同一进程、实际事件时间和二进制身份，不把系统卡顿报告与 App 分段计时混为一项。

> [2026-09-25 复核：本段"HangTracer"是**系统私有框架**，不是本项目集成的工具——仓库内（含全部 `backups/`）无同名文件或类型，只在真机报告的镜像表里出现（实测 `卡顿日志/0920/UIKit-runloop-Wenxia-2026-09-20-105847.ips:2618` `com.apple.HangTracer 1.0 (385)`），活动源码唯一命中是 `Views/MessageBubble.swift:3010`、`:3130` 两处注释；因此它**没有开关可关**，`Report threshold` 也只是报告字段（0918 起 13 份 0.25s、0909–0917 共 14 份 0.5s，我方无常量、无读点）。另：上面"主线程栈里带 `Wenxia.debug.dylib` 的帧就是归因入口"按现存 27 份核对为 **20 份含、7 份不含**（0909、0910、0911、0911-切换对话），这 7 份是 Release 构建还是当时产物布局不同**未判定**，读这份统计时别当成"每份都能归因"。逐帧/连续掉帧仍只能用 App 内探针（`tests/MarkdownLayoutCadenceProbe.swift:76` `FrameSampler`、`tests/FrameLagProbe.swift:1-16`，test-only 不进包）或本段的 signpost 通道，`.ips` 抓不到。]

### 隔离回归与探针

回归不是 XCTest，而是把 `tests/*.swift` 追加进生产源码后编译出一个隔离 app，在模拟器里跑完把 JSON 写到 app 容器再取回：

```bash
cd <项目根目录>/ios开发
node scripts/prepare-streaming-regressions.mjs tmp/regression-<日期-主题>
cd tmp/regression-<日期-主题> && xcodebuild -project Wenxia.xcodeproj -scheme Wenxia \
  -configuration Debug -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath dd build && cd ../..
SIM=<模拟器 UDID>; xcrun simctl boot "$SIM"
xcrun simctl install "$SIM" tmp/regression-<日期-主题>/dd/Build/Products/Debug-iphonesimulator/Wenxia.app
node scripts/run-streaming-regressions.mjs "$SIM" tmp/regression-<日期-主题>/results interaction
xcrun simctl shutdown "$SIM"
```

套件名见 `scripts/run-streaming-regressions.mjs` 顶部的 `suites`（`interaction`、`presentation`、`richtext`、`frame-lag`、`appearance-fade` 等）。四个必须记住的坑：**一次调用只跑一个采样类套件**（同调用里模拟器未 boot 完会抛未捕获异常）；**不要往已 prepare 过的 tmp 目录单文件覆盖**（会冲掉追加进去的测试代码，报 `cannot find '…Regression' in scope`，要改就整目录重新 prepare）；**采样类套件的 JSON 没有 `failed` 字段**，脚本会退出 1 并打印 `undefined`，判定看 `checks[].passed`；**运行前显式 `cd` 到 `ios开发`**，cwd 漂在 tmp 或备份目录是 MODULE_NOT_FOUND 的常见原因。每批实际用过的命令以该批 `tests/results/<日期-主题>/RESULTS.md` 的「复现」段为准。

模拟器只有约 20fps，**帧级指标一律用偏移速度 pt/s，不用单帧步长**，且所有模拟器数字不得外推到真机。

构建、安装并启动模拟器 app：

```bash
cd "<项目根目录>/ios开发"
DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer" ./scripts/run-ios-sim.sh
```

脚本默认使用 `<设备名>`。如需指定模拟器：

```bash
DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer" \
  DEVICE_NAME="iPhone 16 Pro" ./scripts/run-ios-sim.sh
```

每次代码修改后应做与风险相称的构建和测试。若使用上述脚本启动了模拟器，测试结束时必须关闭全部已启动模拟器并退出 Simulator。很小的清理或拆分批次不必马上安装真机，等到较有意义的阶段节点或项目负责人明确要求时，再使用真机安装脚本。

## 功能范围

- 多会话聊天；不同会话的主回答可以同时请求，切换或新建会话不会取消原会话的后台生成。停止、流式状态和持久化都按会话区分；同一会话仍只允许一个主回答任务
- 新会话的正式标题默认留空。第一次正式发送时，正常回答请求和只负责起标题的独立非流式请求同时启动；标题请求只读取首次发送内容。界面始终显示不落盘的“新对话”，不显示生成状态；标题结果即使先返回也只保存为隐藏候选值，必须等第一条正常回答完整成功后才一次性写入正式标题。失败时继续显示“新对话”，手动命名始终优先
- 多服务商配置
- 每个服务商配置独立保存 API Key
- 每个会话直接绑定所选模型所属的服务商；聊天请求不使用其他“全局当前服务商”兜底。删除已绑定的服务商后，该会话保持未配置并停止发送与探测，直到重新选择模型
- 当前对话可单独设置系统指令、请求格式、上下文方式、流式输出、联网搜索和生成参数
- 已接入上下文压缩、持久化记忆和工具调用辅助流程
- 思考设置按模型已确认的能力分成四类：只支持开关时显示“关闭 / 开启”；支持开关和等级时先显示“关闭 / 开启”，开启后再显示“默认 + 已确认等级”；只能思考、不能关闭时显示“自动 / 手动选择”，手动后再显示已确认等级；确认不支持思考时不提供操作，只提示“非思考模型”。控件继续使用原来的生成参数设置行、标题、说明和间距
- 思考等级菜单只显示最新一次探测或内置精确表明确确认 `supported` 的命名档位；关闭、开启和自动不会混入等级菜单。新探测结果会完整替换旧快照，不把历史支持项继续累加。自定义端点不根据 URL、服务商名称或模型名称推断协议和推理档位，只依据当前请求格式、内置精确端点表与实际探测响应。单纯 HTTP 2xx 只记为 `accepted`；只有选择性拒绝形成有效档位边界、响应回显实际档位，或开关前后出现明确推理内容 / Token 差异时，才提升为 `supported`
- 内置精确表与主动探测共用同一套思考分类和正式请求逻辑。能力已确认时，设置行状态与实际可选项保持一致；证据不足时显示“未确认”和可点击的小问号。“未确认”不等于“不支持”，也不会放宽等级菜单只使用 `supported` 档位的规则
- “关闭思考”继续使用独立探测和独立字段策略：按当前请求格式逐一尝试可用的关闭写法，并为每种写法发送同题的开启对照请求。只有确认存在关闭能力时才提供“关闭”；`.none` 只代表关闭，不再算作思考强度，也不会成为图片或联网探测使用的最低思考值。推理等级字段与关闭字段可以不同，正式请求会分别使用各自已确认的策略；“默认开启”使用服务商默认行为，不发送伪造的 `on` 等级字段
- 切换模型时，如果目标模型已有独立保存的配置，就恢复该模型自己的思考选择；如果目标模型没有独立配置，则清空从上一个模型带来的思考值，避免界面残留旧等级而正式请求又因能力不匹配将其忽略
- 生成参数探测会在本机保存最近 100 条历史，包含时间、服务商、模型、请求格式、Base URL、探测阶段、HTTP 状态码和服务商错误摘要；对话设置的“生成参数”区域可以查看或清空历史，清空历史不会删除已经确认的模型能力
- 联网字段与请求格式解耦保存：对话设置提供“检测”“全部检测”“手动选择”，检测结果按服务商配置、Base URL、模型和请求格式持久化；URL、服务商名称和模型名称不会把候选项硬缩减成某一种字段，手动选择只显示实际探测为 `supported` 的格式；从手动切回自动会复用当前精确组合以前的检测结果。Responses 同时覆盖正式、预览和版本化预览工具，Chat Completions 覆盖常见选项、布尔字段和工具结构，Gemini 同时覆盖 `google_search`、`googleSearch` 及新旧 retrieval 写法；联网探测若被缓存的思考字段干扰，会自动去掉思考字段重试
- 支持 OpenAI Responses 兼容格式
- 支持 OpenAI Chat Completions 兼容接口
- 支持 Anthropic Messages 兼容格式
- 支持 Gemini `generateContent` 兼容格式
- 支持 DashScope 文本生成和多模态生成两个独立兼容格式；端点由格式固定选择，不自动切换
- 支持 OpenAI Images 兼容生图接口
- 支持 Gemini、DashScope 千问和 DashScope 万相图片生成兼容格式
- 支持流式输出
- 支持图片和文件附件输入；最近 3 个完成轮次且当前能力允许时保留并发送真实历史图片，超出窗口的普通图片和 PDF 派生视觉直接从模型上下文省略，不生成历史图片引用、`image_ref`、轻量摘要，也不开放 `read_image`。原始附件和本地账本继续保存；DashScope 的 Chat Completions 兼容方式仍按通用能力发送当前/近期真实图片，DashScope 文本生成兼容格式不发送图片
- 普通文本附件加入输入栏后会在后台严格解析并显示“正在解析…”，完成前不能发送；自动识别覆盖 Unicode、常见中日韩与欧美旧编码，并综合 BOM、严格 UTF-8、系统建议、文字质量、语言和字节结构直接选择最可能的编码。候选接近时不再要求确认，第一候选全文失败会自动尝试下一候选；自动识别失败才阻止发送，不会用替换字符静默生成乱码。全局入口为“系统设置 → 文件编码解析”，点入后可在折叠项中竖向选择标准/广泛/全部/自定义自动范围或指定一种编码；不再提供单附件临时改选。0.5 MiB 以内用全文比较候选，更大文件只抽取首、中、尾合计 0.5 MiB
- PDF 对所有对话请求格式统一本地解析，不再按协议、供应商或模型区分“原生 PDF”。原 PDF 只留在本地完整消息档案，所有网络编码器都防御性过滤 PDF 字节。PDFKit 提取带页码的文字层；普通嵌入位图按页码和出现顺序提取；扫描页优先保留可解码的整页扫描位图，无法直接提取时再整页渲染；嵌套 Form、soft mask/不支持图片和明显复杂矢量页也使用整页兜底。符合当前规则线启发式的简单“直线 + 文字”表格通常保持文字表示；细长轴对齐规则线（包括常见 `re f`）会按表格线处理，非轴对齐/曲线/复杂填充或描边则使用整页兜底，这不是完整表格识别。只有当前请求格式与模型都已确认可携带普通图片时才发送当前轮或最近 3 个完成轮次的派生图；否则只发文字与“视觉未发送”说明。超出历史窗口的 PDF 派生图和普通图片直接省略，不生成“历史图片”引用、`image_ref` 或轻量摘要；原文件和派生图仍完整保存在本地。
- 支持联网搜索开关；内置表按“规范化后的精确 Base URL + 请求格式”匹配，同一 Base URL 在 Responses、Chat Completions、Anthropic、Gemini 或 DashScope 格式下可以对应不同字段。未知中转地址不会默认套用 OpenAI 字段；DeepSeek、Kimi 和 MiniMax 官方普通聊天接口当前没有简单内联联网字段，图片生成格式也不启用
- 支持请求失败后原地重试
- 模型列表严格跟随配置选择的请求格式：OpenAI 兼容格式读取兼容模型端点，Anthropic、Gemini 和 DashScope 格式使用各自对应的模型端点。DashScope 文本生成兼容格式固定使用 `text-generation`，多模态生成兼容格式固定使用 `multimodal-generation`；模型列表模态字段和图片附件都不能改变端点
- HTTP 错误在聊天中显示状态码和简短原因；原始服务端响应可通过“查看详情”打开、选择并完整复制
- 整条消息、代码、公式、工具过程文本和完整报错统一复制到系统剪贴板；保留 Universal Clipboard 跨设备使用，所有复制内容在写入 5 分钟后自动过期
- 本地聊天档案和 HTTP 错误详情不设置总大小硬限制；模型请求仍按上下文窗口和压缩状态生成轻量上下文
- 外观：跟随系统 / 浅色 / 深色；另有五套配色（新装默认米黄），设置页"外观与配色"里选（第 62 条，见 `架构.md` §2.1）。原来的"暖白"读成浅色
- 支持生图参数配置
- 新增配置只显示“对话 / Chat”和“图片生成 / Image Generation”两个空白用途入口；选择用途后进入详情时只建立内存草稿，不写入设置文件或 Keychain。配置名称、有效 Base URL、请求格式、模型名称和 API Key 全部完成后，点“保存”或完整后返回才一次性创建；未完成直接返回不会留下配置。草稿阶段的模型列表探测可发起网络请求，但结果只在内存使用，不落盘。不展示内置服务模板，也不预填服务名称、Base URL、模型或 API Key
- 代码执行工具（2026-10-21 第 52 条①，取代原来的 6 个数学工具）：`Services/JavaScriptSandbox.swift` 在一个断网、不留数据的 `WKWebView` 里运行模型给的 JavaScript，`Services/AdvancedTools.swift` 是工具定义 `run_javascript`、执行胶水和小部件文件仓；当前会话可通过输入框底部工具栏的"高级工具"按钮（原数学按钮，名字集中在 `AdvancedTools`）开启或关闭。默认关闭，只有支持本地工具的请求格式才注入 schema，并沿用现有工具记录、checkpoint、恢复和分支绑定。超时或点停止直接拆掉网页视图。行为细节见 `架构.md` §9.2。
- 10 月以来加的其他功能（浏览器、对话文件夹的子文件夹和回收站、提醒事项和闹钟、技能、选择文本、压缩改法、开源声明和隐私……）只在根 [README「功能概览」](../文档/README.md#功能概览) 最后一条列一次，细节见 `架构.md` §8、§9、§21、§22。

请求格式选择器分成“对话 / Chat”和“图片生成 / Image Generation”两组，当前支持十种格式：

| 分类 | 格式 | 路径 / 行为 | 常见用途 |
| --- | --- | --- | --- |
| 对话 / Chat | OpenAI Responses 兼容格式 | `/v1/responses` | 按 Responses 请求结构提供服务的接口 |
| 对话 / Chat | OpenAI Chat Completions 兼容格式 | `/v1/chat/completions` | 按 Chat Completions 请求结构提供服务的接口 |
| 对话 / Chat | Anthropic Messages 兼容格式 | `/v1/messages` | 按 Messages 请求结构提供服务的接口 |
| 对话 / Chat | Gemini `generateContent` 兼容格式 | `generateContent` | 按 `generateContent` 请求结构提供服务的接口 |
| 对话 / Chat | DashScope 文本生成兼容格式 | `text-generation` | 文本与 Function Calling；不接受图片附件 |
| 对话 / Chat | DashScope 多模态生成兼容格式 | `multimodal-generation` | 多模态、图片理解和 Function Calling |
| 图片生成 / Image Generation | OpenAI Images 兼容格式 | `/v1/images/generations` | 按 Images 请求结构提供图片生成服务的接口 |
| 图片生成 / Image Generation | Gemini 图片生成兼容格式 | `generateContent` + `responseModalities` | 文生图和带图编辑 |
| 图片生成 / Image Generation | DashScope 千问图片生成兼容格式 | `/api/v1/services/aigc/multimodal-generation/generation` | 同步图片生成 |
| 图片生成 / Image Generation | DashScope 万相图片生成兼容格式 | 异步任务 + `/api/v1/tasks/{task_id}` | 异步图片生成 |

Chat Completions 的 Base URL 可以填写服务根地址、以 `/v1` 结尾的地址，或与当前格式匹配的完整 `/chat/completions` 端点。App 会按所选请求格式补齐缺少的路径，完整端点不会重复追加。DashScope 兼容地址可以填写到 `/compatible-mode/v1` 或完整的 `/compatible-mode/v1/chat/completions`；两者都进入通用 `ChatCompletionsAPIClient`，不会改走 DashScope 专用 Client，也没有文本生成兼容格式的附件限制。若用户填写的是其他请求格式的完整端点，App 不会猜测并替用户切换格式，应由用户修正 URL 或请求格式。

Responses 提供“自动”“携带上下文”和 `previous_response_id` 三种方式。“自动”默认携带本地历史；“携带上下文”明确始终发送本地历史。服务端链不再保存为可单独复用的裸 ID，而是绑定配置 UUID、规范化 Base URL、Responses 协议、模型、不可逆 API Key 指纹、client、session、当前分支和压缩状态；这些身份在模型上下文构建和最终编码前各核对一次，任一变化都改用本地上下文。旧存档中的裸 ID 会在升级时丢弃。含图片历史的会话仍不复用 `previous_response_id` 链，避免旧链继续带出历史图片引用。

## 富文本渲染（当前实现，2026-09-20）

assistant 正文使用 CommonMark/GFM + LaTeX；思考内容改为完整展开的纯文本 SSE。详细参数、边界、源码符号和后续修改规则统一见 [当前技术约定](../文档/流式显示技术约定.md#当前技术约定)，本节只维护实现概况。

- `OpenAIClient.swift` 的 `StreamingDeltaBuffer` 首片立即交付，后续普通正文/思考约 100ms 合并；`ChatStore` 向单条消息发布，接收不依赖当前页面是否展示聊天。
- `MessageBubble.swift` 将接收源、播放游标和排版发布分开。排版发布闸门按**已揭示字符数**而非墙钟：`min(24, max(4, ceil(播放速率 / 30)))` —— 钉住频率（≤30Hz），慢输入 4 字、普通 10 字、积压追赶 24 字（旧的写死 12 字是"整块突然一突/一向下"的来源）。**注意 4/24 是"攒够多少字才发布"的门槛、不是每口上限**：每口实际是"上次发布以来已揭示的全部字符"，所以每口大小 = 发布间隔 × 播放速率。2026-09-22 删除了显示层另外压着的第二道 `Task.sleep(100ms)`（思考 `schedulePublish`、正文 `publishCurrentSource(immediately:)`）——它睡醒后把这段时间的字一次性交出去，把三四口合成一口，字符闸门形同虚设，实测提交间隔 130~280ms、单次长高 63~903pt，45 次里 40 次超过 44pt 同帧预算而走滑行 = 用户报的"先凸出一块、然后才向下滑"（正文与思考同一条路径）。删除后提交间隔 60~73ms、单次长高 21~42pt；代价是发布频率翻倍、模拟器帧率降 33~37%。`StreamingPlainTextView` 只对新追加字形做 `revealDuration = 0.30s`、透明度 0.18→1 的 easeOut 淡入，旧内容和文字高度稳定，支持减弱动态效果。内部显示时钟请求 60～120Hz，不是让全文按这个频率重排。
- 未闭合的 Markdown 活动尾部先显示纯文本；`StreamingMarkdownBoundary` 判断安全边界，闭合前缀后台解析后提交，呈现层再按块身份/环境异步补齐公式、代码颜色和测量缓存。流式闭块没有统一的“全部准备完才显示”门禁，UIKit 测量仍在主线程按块执行。稳定块复用解析结果、身份、测量和页面分组；尾部更新不会重新准备整个前缀。**"复用"包含每口发布的记账成本**（2026-09-23）：页尺寸缓存按提案宽度分槽、整页定型后 O(1) 返回、追加块只标新后缀，页身份建页时算一次，细则见 [当前技术约定](../文档/流式显示技术约定.md#当前技术约定) 的「富文本页布局尺寸复用」行。
- **流式接管的块不淡入**；淡入只保留给切换变体/编辑重发这类整段替换（0.08s、1.5s 窗口）。刚结束 3s 内的直播回答不算历史，仍逐字揭示。
- 流式尾部取消 320pt 内滚预览和最后 16,000 字符截断，按自然高度随外层延展。内部尾部工作集超过预算时转为稳定纯文本块，完整原文仍保留；完成且播放追上后全文核对，复用等价块身份，必要时纠正跨块语义。
- `PreparedConversationList` 以消息为单位复用；高度变化在**非手势期间同帧提交**[同一行末注：2026-09-24 起手势期同样同帧提交高度，"非手势期间"这个限定已作废]，流式行的瞬时收缩先挂 `pendingShrink` 宽限再定。`ChatScrollController` 在 pan 开始立即暂停跟随，拖动/惯性中暂缓高度提交[2026-09-24 作废：手势期改为"行高照常提交"，暂缓会让已画出的新字被 cell 裁掉（用户报的"手一碰就冻结"）。规格见 [流式显示技术约定.md §4](../文档/流式显示技术约定.md#4-滚动控制权与眼前内容锚定)]，结束后按最新可见内容锚定；流式期间的钉底跟随**一次提交 ≤44pt 时同帧精确贴底**（页面自己往上走一步），超过才走滑行时钟，回答结束同帧贴底。明确回底按钮可以接管惯性，普通高度变化不能擅自恢复追底。
- 已完成内容跨显示对象复用，派生呈现缓存持久化 Markdown、稳定身份及可复用尺寸/公式结果；宽度、字号、主题和内容变化按对应依赖失效。设置覆盖聊天时停止聊天呈现时钟，网络继续，返回后恢复阅读位置或底部跟随。
- `RichMarkdownRenderer.swift` 使用 swift-markdown/cmark-gfm 建立 block/inline 模型；完整原文保留并可复制。HTML 不执行；链接按允许的 scheme 处理。公式核心为本地 WenxiaFormula，具体语法能力与缺陷见 [公式解析.md](FormulaEngine/公式解析.md)。
- `CodeSyntaxHighlighter` 在后台 actor 上处理词法着色并复用语言正则和词法结果，呈现颜色按主题缓存；只改颜色，不改原文、字体和行高。超过 16,384 UTF-16 单元时跳过高亮而保留完整代码。已完成长代码块可以使用自己的有界视口，与流式活动尾部自然延展分开。
- CJK 粗体、斜体、粗斜体、下划线和删除线按需要进入 Compact TextKit 路径；Mermaid 和可执行 HTML/artifact 不属于本轮已实现能力。

最近一次交付的隔离回归是 interaction **79/79** + presentation **86/86** + richtext **135/135** + polish **14/14**，0 失败（2026-09-23"只算新的"，已装真机、用户真机体验验收未做；改前基线用回滚点源码另建副本跑同一批断言，interaction 79/79 + presentation 86/86）。上一批 2026-09-22 的相位切换断言窗口由 1.5s 改为 4500ms，实测 2400 字积压 3000ms 平滑放完。

## 设置和数据

新建模型配置时，“对话 / Chat”和“图片生成 / Image Generation”两个入口都先建立只在内存中的草稿。只有配置名称、有效 Base URL、请求格式、模型名称和 API Key 全部完成后，点“保存”或完整后返回才会一次性写入配置仓库与 Keychain；未完成离开不会留下空配置。草稿阶段允许用户主动获取模型列表，但探测结果不落盘，且离开后的迟到结果会被代次门禁丢弃。

设置页首页（2026-10-31 按 `Views/SettingsView.swift` 核对；第 69 条重排过）：

- 模型配置：添加时先选对话或图片用途，再手动选择同用途的请求格式；用途卡只创建内存草稿，配置完整后才能一次性保存，直接返回不会创建空配置；也可以选择、删除已有服务商并进入详情
- 外观（跟随系统 / 浅色 / 深色和配色）、首页、记忆与上下文、Agent 模式（工具和权限）、文件夹、用量统计、高级设置（重试、记忆撤销、文件、缓存、链接）、隐私与协议、开源声明、关于；Debug 版另有"诊断开关"

当前对话的设置不在设置页：点输入框"+"旁边的"对话设置"按钮（`ConversationSettingsButton`）打开 `Views/ConversationQuickSettingsSheet.swift`，里面是这个对话的系统提示和文件夹、模型能力（生成参数、图片输入、联网，能探测）、请求、上下文压缩、长期记忆、工具记录。

聊天页顶部的模型选择器可以按全部模型或当前提供方切换当前模型。

服务商详情页可以编辑 API Key、名称、模型列表、协议、Base URL、上下文方式和生图参数；生成参数放在对话设置里。

API Key 保存在 iOS Keychain。会话使用全新的 `Application Support/Conversations-v4/conversations.sqlite`，SQLite 运行在 WAL + `synchronous=FULL` 模式；`sessions`、`messages`、`tool_interactions`、`image_lightweight_summaries`、`attachments`、`generations`、`stream_chunks` 和 `tool_calls` 分工保存会话元数据、逐条内容、流式恢复状态和工具执行账。附件正文位于同目录的 `attachments/`，数据库只保存相对路径、大小、类型和摘要。开发阶段不读取或迁移旧会话仓库。

聊天主回答的 Task、send ID、assistant 消息 ID、iOS background task 和流式持久化状态都按会话管理，因此不同会话可以并行生成，取消或删除时也只影响目标会话；同一会话仍保持一个主回答任务。输入框里没发的字按会话各存一份（2026-10-23 第 73 条，`ChatStore.composerDrafts`，存在 UserDefaults，切换会话、重开 App 都还在）；待发送附件仍是 App 级状态，切换会话时跟着输入框走。

自动标题的状态、尚未展示的候选标题和第一条正常回答的成功终态标记保存在会话 metadata payload 中，正式标题保存在 `sessions.title`。界面的“新对话”只是空标题期间的视觉占位，不写入数据库，也没有“正在生成标题”提示。首次发送时标题请求与主回答并行，但它独立于正常聊天上下文，不使用联网、工具或 `previous_response_id`，只读取经过脱敏和截断的首次发送内容。标题请求必须完整返回后才形成候选值；正式标题还要继续等待第一条正常回答完整成功，取消、失败、中断或半截输出都不会解锁标题。两者无论谁先结束，都只会在两个条件同时满足时一次性提交标题。中途退出留下的 pending 状态会在下次启动补跑；若候选值已保存则不重复请求，只继续等待正常回答。明确失败保持空标题并显示“新对话”，手动命名会取消自动标题任务、清除候选值且不会被迟到结果覆盖。

2026-08-23 使用 Xcode 27.0（27A5218g）完成通用 iOS Simulator Debug 构建和签名 iPhoneOS Debug 构建，最终版已成功覆盖安装并启动到默认真机 `<设备名>`。本轮未读取或导入测试凭据，因此没有把真实双会话 API 并发和自动标题网络请求写成已验收；后续实网回归仍需分别确认 A/B 会话并行、按会话停止、首次发送双请求、主回答结束前标题仍显示“新对话”、取消/失败/中断不解锁标题、标题失败留空及手动命名优先。

每次真实会话修改都会推进单调递增的 `updatedAt`；未变化会话由时间戳缓存跳过，若某个新修改入口漏触发时间戳，完整内容签名会兜底发现差异并自动补推进后保存。重启加载时以 SQLite `sessions.updated_at` 作为权威 revision，避免会话 JSON 内的旧时间覆盖数据库实际时间。网络请求前必须先在同一事务保存并精确确认用户消息、assistant 骨架和唯一 generation；未确认时不启动模型、参数探测、预检或自动标题，也不回退成普通会话保存后继续联网。门禁失败会恢复发送前时间线，保留草稿和待发送附件，并显示只存在于 UI、不进入聊天消息或模型上下文的红色本地存储提示。外部 `SQLITE_BUSY` 静默等待的墙上总预算约 1 秒；同连接 `SQLITE_LOCKED` 只在语句清理且事务确认关闭后立即补试一次，磁盘满、数据库损坏、约束或版本冲突不盲目重试。流式正文每 3 秒只追加尚未保存的增量，没有新增内容时零写入，已有 flush 进行中时新请求会标记 dirty 并在结束后补写；每个 chunk 按 generation、序号、类型和内容摘要精确确认。确认失败时只取消对应 session/send/generation，界面退回最后确认落盘的正文与 reasoning，红色提示仍只存在于 UI；正文成功而 reasoning 失败时保留各自已经确认的部分，迟到的取消、错误或完成回调不能把未保存尾巴重新写回。完成、失败、取消和切后台会立即 flush。工具账在执行过程中使用 `planned/running`，稳定终态为 `finished/failed/not_executed`；旧数据中的 `unknown` 只在读取时按失败兼容，不再写入新的第四种用户状态。数据库确认状态会同步到 assistant 过程条和工具历史，均不自动重跑；非 generation 的工具保存也同时核对 revision 和完整内容签名。图片或附件写入、读取、大小或 SHA-256 校验失败时，只把对应媒体标记为丢失并提示，文字对话和其他会话继续保存；工具事务成功但图片降级时，会把数据库中的缺失标记和新时间戳回灌到内存。新会话数据库提交成功后才写入 `selectedSessionID`，失败则回滚内存选择。

坏行保留与占位、按 generation 收窄启动恢复、同一会话普通保存合并、工具登记失败后的统一停止和有限重试已经完成。仍未验收的强杀窄窗口、数据库/文件系统故障注入、真机 WAL 时序和性能统一记录在根目录 `问题清单.md`，完成前不能写成已经通过。

2026-10-26 起（问题清单第 90 条）数据库打开时不做 `integrity_check`，开 App 把会话完整读一遍（中断恢复真改了东西才再读一遍），删过期 generation 后读一遍 checkpoint 就发布；附件读出来不再算 SHA-256（发给模型前 `isAvailable` 仍核对内容）。孤儿附件清理（完整读取附件引用、遍历附件目录，两边都确认完成才删）挪到界面出来 2 秒后在后台做，失败只停止清理并保留数据。改前改后对照见 `tests/results/20261026-launch-reads/RESULTS.md`。

启动会话发布现在使用完整读取门禁：首次无副作用扫描、generation 恢复和二次会话扫描明确成功后，先完整扫描一次工具恢复 checkpoint 作为 maintenance 前门禁；保守 maintenance 结束或因不确定而停止清理后，再完整扫描一次 checkpoint，以当时的磁盘状态作为最终恢复列表，随后才允许旧分支绑定迁移、启动会话准备和 `ChatStore.ready`。maintenance 是 best-effort 清理，不是会话发布硬门禁；它的内部步骤失败会保留数据并停止后续清理。这样 checkpoint 读取失败时不会先运行清理，maintenance 级联清掉过期 generation/checkpoint 后也不会发布已经失效的恢复卡。sessions/messages/tools/image summaries/attachments/checkpoints 的 prepare、bind 或 step 失败都会保留具体失败类别并进入保护页；任何扫描前缀或失败后的空数组都不能成为可保存基线。工具 checkpoint 使用一次 JOIN 同时读取 generation lease，避免逐条二次查询失败又被误认为记录无效；坏 digest、旧坏 payload 和成功读取后的 lease 不匹配仍按既有隔离语义跳过，不让单个遗留坏 checkpoint 封锁全部聊天。

数据库重试不会无条件使用 `SQLITE_OPEN_CREATE`。主库缺失时，只有本进程此前从未观察到主库，并且 Conversations-v4 目录不存在或能完整确认为空（忽略 `.DS_Store`），才允许首次创建；存在 WAL/SHM、附件、备份或无法列目录时一律失败关闭。同进程首次建库在 configure/schema 阶段失败会保留 fresh 初始化身份，释放空间后点击重试可继续完成；App 启动前已经存在的 version 0 文件不会凭版本号自动初始化，跨 App 重启的未完成 version 0 文件也继续保守拒绝。2026-08-26 通用 iOS Simulator Debug 构建成功，并在专用模拟器完成空目录首次初始化、NOTADB 保护页、主库缺失时拒绝补建空库、恢复健康主库/WAL/SHM 后原地重试、`integrity_check = ok`、schema v9 且会话数保持 1 的回归。维护前后 checkpoint 双扫描补齐后再次完成最终构建、模拟器覆盖安装和健康启动，结果仍为 `ok / v9 / 1`。本批没有安装真机；真实 ENOSPC、物理 WAL 损坏、逐表 step 注入、跨进程首次初始化恢复和大库性能仍待验证。

普通设置、供应商、模型配置、收藏夹和能力结果保存在独立仓库：

```text
Application Support/Wenxia/Settings-v1/
├── settings.json
├── Providers/<供应商 UUID>/
│   ├── supplier.json
│   ├── Models/<模型 UUID>.json
│   └── Capabilities/<模型 UUID>.json
├── Favorites/
│   ├── manifest.json
│   └── Folders/<收藏夹 UUID>.json
└── Quarantine/
```

供应商 UUID 确实是一个目录；同一供应商中的每个模型配置和对应能力探测结果都按模型 UUID 单独保存。文件原子写入并保留 `.last-good`，单个模型损坏时只恢复或隔离该模型，不影响同供应商其他模型。有效的 `settings.json` 是供应商可见性和顺序的唯一权威清单：清单外的 UUID 目录只作为不可见残留保留，不会重新追加到界面；只有清单缺失或损坏时，启动加载才扫描全部供应商目录尝试恢复。

删除供应商现在按“保存仍保留的配置 → 原子提交并复读 `settings.json` → 清理供应商目录 → 删除 Keychain 项”的顺序执行。清单提交失败或仍保留的供应商无法安全表示时，删除立即停止，界面、原供应商目录和后续凭据清理都不继续；清单已成功但目录清理失败时，逻辑删除仍然成功，残留目录保持不可见且重启不复活。App 不跨启动主动扫描删除这类清单外残留，因为其中可能包含旧 App 无法识别的未来版本文件，安全上宁可留下少量磁盘残留，也不猜测删除。

如果清单仍引用某个供应商 UUID，但对应目录缺失、为空或已经无法恢复，运行时会用同一个 UUID 建立不落盘的 `.missing` 占位。列表和详情页显示“供应商配置已丢失 / 本地配置无法读取，请重新设置”；普通 `persist()`、模型探测和其他后台保存只保留清单 ID，不会生成新的空供应商目录。用户第一次真实修改配置时才用原 UUID 重新创建；若原目录含需要保护的未来 schema，编辑会失败并继续保留旧清单与原文件。

所有设置文件会先轻量读取 `schemaVersion`。较新版本文件提示更新 App，无法兼容的旧版本提示重新配置；主文件和 `.last-good` 都原地保留、不隔离、不覆盖，也不会再叠加“文件损坏”提示。供应商一旦进入版本保护，普通配置和派生能力文件都不再写入其目录。临时读取失败只提示“本地设置暂时无法读取，请重新打开 App 后再试”，不对无法确认的 API Key 状态作保证性描述。`UserDefaults` 只保留选中会话 ID、上次实际发送配置等小状态。

开发版不读取、不迁移旧 `UserDefaults` 设置或 legacy Keychain 凭据。启动时会区分确认有数据、首次空仓库、暂时无法读取和文件结构损坏：只有明确属于首次空仓库，且默认数据完整初始化、复读成功并写入仓库历史标记后，才允许清理本应用自身 `Wenxia.APIKey` 服务下的旧 Keychain 项。暂时读取失败时不隔离、不初始化、不覆盖任何配置或 API Key，只提示重新打开 App；确认文件结构损坏时会保留原仓库的损坏归档，提示“原配置无法恢复，请重新配置”，也不清 Keychain。历史标记位于 `Settings-v1` 之外，因此损坏仓库归档后立即崩溃，下次启动也不会把空目录误判为首次安装。不触碰其他 App 或其他 Keychain 服务。

2026-08-27 本轮设置事务专项夹具 9/9 通过：正常删除、清单写入失败、目录清理失败、受保护兄弟配置阻止半提交、清单外孤儿目录、missing 占位生命周期、受保护 missing 编辑、未来/旧 `settings.json` schema、未来供应商目录与能力文件保护均符合预期；最终 iOS Simulator Debug 构建成功。DeepSeek V4 Flash Vision 两轮只读审核在修补其发现的三个低风险窄口后给出“阻断问题 0”。本批未启动专用模拟器、未安装手机，也未读取真实凭据或真实聊天。

2026-08-28 完成思考设置四类交互和 P2-48 收口：关闭、默认开启、自动及命名等级分别处理，只有已确认能力才进入对应控件；“只能思考”的手动菜单只列已确认等级，“开关加等级”的开启区域才额外提供“默认”。界面显示开启时，正式请求会使用当前策略已经确认的 `on` 或 `auto`；如果接口只有命名等级，则省略等级字段并使用服务商默认行为。旧关闭状态继续显示并发送关闭，切换到无独立配置的新模型不会继承旧等级。分类与请求映射本地检查通过，最新通用 iOS Simulator Debug 和签名 iPhoneOS Debug 构建均成功；`deepseek/deepseek-v4-flash-vision-exp` 首轮发现的界面/请求不一致已修复，终审结论为“阻断问题 0”。开发版已成功覆盖安装到默认手机 `<设备名>`，但安装时设备锁屏，因此系统拒绝了远程自动启动；解锁后可直接从桌面启动。本批没有访问真实 API 或启动模拟器。

同日完成 P3-5：整条消息、代码、公式、工具过程文本和完整报错共 6 个复制入口统一进入同一系统剪贴板写入函数，明确保留 Universal Clipboard，并统一设置为写入 5 分钟后过期。活动源码全局检查确认没有其他直接剪贴板写入；Xcode 27 Beta 通用 iOS Simulator Debug 构建成功，最新 Vision 版 DeepSeek V4 Flash 只读终审为“阻断问题 0”。本批未启动模拟器、未安装手机，也未访问真实 API 或测试凭据；修改前快照位于 `backups/20260828-before-clipboard-five-minute-expiration/`。

同日完成 P3-8：新增配置页使用“对话 / Chat”和“图片生成 / Image Generation”双语用途卡，选择用途后进入无默认选中项的同用途请求格式页；只有明确选择格式后才创建、持久化配置并进入详情，返回不会留下空壳或切换活动配置。快速连续点击由一次性选择守卫收口，不会重复创建或二次裁剪导航。冗余的“均由你填写”文案已删除，空模型配置行只显示请求格式、不显示悬空分隔符；已有配置及其请求格式编辑保持原样。Xcode 27 Beta 通用 iOS Simulator Debug 构建成功，最新 `deepseek/deepseek-v4-flash-vision-exp` 首轮发现的双击问题已修复，终审为“阻断问题 0、确定问题 0”。本批未启动模拟器、未安装手机，也未访问真实 API 或测试凭据；修改前快照位于 `backups/20260828-before-explicit-request-format-selection/`。

同日完成 P2-29、P2-36：工具批次 checkpoint 已经推进或完成后，完全相同的持久化结果重试会直接按成功处理，不会重复追加结果或重复推进；独立“未执行”登记也会在同一数据库事务内识别已经保存的相同状态和结果。状态、文字结果或媒体不同，以及不存在、运行中、已完成、已失败等不相容情况仍会拒绝。临时 Swift + SQLite 内存夹具的幂等状态矩阵 14/14 通过，Xcode 27 Beta 通用 iOS Simulator Debug 构建成功；最新 `deepseek/deepseek-v4-flash-vision-exp` 只读终审为“阻断问题 0、确定问题 0”。本批未启动模拟器、未安装手机，也未访问真实 API 或测试凭据；修改前快照位于 `backups/20260828-before-tool-persistence-idempotency/`。

同日完成 P3-11：普通列表左滑已关闭 full-swipe 直接删除，必须明确点击红色“删除”；普通侧栏和收藏夹菜单也统一先进入同一个带真实会话标题的系统确认框。取消不会修改会话或附件，只有确认后才调用原有删除流程；回答停止、会话清理和持久化等底层语义保持原样。三个入口与唯一实际删除调用的静态检查通过，Xcode 27 Beta 通用 iOS Simulator Debug 构建成功。本批未启动模拟器、未安装手机，也未访问真实数据、API 或测试凭据；修改前快照位于 `backups/20260828-before-session-delete-confirmation/`。

同日完成 P3-12：原有系统设置页面和已有项目保持原样，只在“文件”区域增加“文件编码解析”入口；具体的自动识别范围、全局指定编码和自定义编码开关全部放在独立页面。自动范围使用默认收起的纵向选择，提供标准、广泛、全部和自定义四档。文本附件加入后先在后台解析；自动模式按综合评分直接选择最可能的编码，第一候选全文解码失败会按排名自动回退，不再等待用户确认，也不再提供单附件临时改选。解析中或全部候选失败时禁止发送。自动识别覆盖严格 UTF-8、带或不带 BOM 的 UTF-16/UTF-32，以及常见中日韩和欧美旧编码；不超过 0.5 MiB 时全文判断，超过后从首、中、尾合计抽取 0.5 MiB。最新 Vision 版 DeepSeek V4 Flash 首轮只读审核发现大文件三段虽完成解码、质量与语言评分却偏向首段；修复后每段分别参与质量、语言和系统建议投票，东亚多字节结构与强特征也改用首中尾均衡样本。生产源码抽取夹具覆盖各类编码、非法 UTF-8、二进制拒绝、设置往返，以及 2.39 MB 英文表头加后段 Shift-JIS/GB18030 内容；GB18030 四字节文件能自动识别并完整还原，天然歧义较大的旧编码则自动采用最高分结果。取消逐附件选择后的同源专项夹具覆盖 UTF-8、UTF-16 BOM、GB18030、Shift-JIS、旧单字节自动选择、全文失败回退、二进制拒绝、全局指定编码和 512 KiB 阈值；通用 iOS Simulator Debug 与签名 iPhoneOS Debug 构建通过，最新开发版已覆盖安装并成功启动到 `<设备名>`。删除逐附件选择后的最新 Vision 版 DeepSeek V4 Flash 只读终审复核了设置传递、异步代次、抽样边界、评分回退、发送拦截和 UI 残留，结论为“阻断问题 0、确定问题 0”；修改前快照位于 `backups/20260828-before-text-encoding-parser/`。

2026-08-31 在 PDF 统一本地解析基础上完成页级 Markdown/图片块路由。源 PDF attachment 持久化逐页 Markdown，旧消息可从本地 PDF 字节重建；当前轮、重试和历史请求都按“第 1 页 Markdown → 第 1 页图片 → 第 2 页 Markdown → 第 2 页图片”组装，五类协议只编码已经过图片能力与最近三轮门禁的真实视觉块。原文件不会进入网络请求，Markdown 不含图片 Base64、本地路径或 `image_ref`。六类 PDF 夹具仍生成 `0 / 3 / 0 / 1 / 1 / 1` 张视觉图；生产提取器到组装器联调 20/20、图片历史策略 11/11 通过，Poppler 复核未见裁切、黑块、简单表格误渲染或重复局部/整页图。无签名 iOS Simulator Debug、Simulator Release、iPhoneOS Debug 三种构建均成功；最终专项只读复核为阻断问题 0、确定问题 0，并再次独立重编译复跑上述三套验证。本批没有调用真实模型 API、读取凭据或安装手机，因此真实 API 以及 App 内完整“上传 → 发送 → 重试 → 工具续轮”仍是待验收边界，不写成已经完成。当前仅保证页级顺序，不实现页内坐标级交错、OCR、结构化复杂表格或完整 PDF 版式；非 PDF 文档仍沿用旧编解码和文字 fallback。修改前快照位于 `backups/20260831-before-pdf-markdown-blocks/`，更早 PDF 阶段快照继续保留。

2026-08-29 完成 GLM PDF 复核后的修正：注册并跟踪 `S/s` 描边以及曲线、斜线和非细规则线，纯描边图表不再静默丢失而会整页兜底；细长轴对齐 `re f`/`re f*` 规则线按当前表格启发式处理。增加内容流词法扫描，识别未被 `CGPDFScanner` 回调稳定覆盖的 `BI` 内联图片；同页已有局部图时仍会整页兜底并写入本地解析说明。重复 XObject 按出现顺序保留，但共享原始数据缓存，受每页 32 MiB 原始数据、128 次引用、24 项视觉和 8 MiB 总量限制；超过限制或内容流扫描失败时尝试整页渲染。损坏、截断、零页或完全不可读的 PDF 在发送前进入“解析失败”；解析说明写入源 PDF attachment，并在重试、编辑复制、工具续轮和数据库 hydrate 后保留。官方六类与审核边界夹具由最新生产源码重编译运行，结果保持 `0 / 3 / 0 / 1 / 1 / 1`；新增描边、规则线、内联、重复 XObject、SMask、CMYK、多页顺序和旋转页面均通过离线核对，图片历史策略 4/4 通过；最新无签名 iOS Simulator Debug 完整构建 `BUILD_EXIT=0`。这仍是启发式 PDF 解析，不包含 OCR、完整版式还原或结构化表格引擎；本批没有安装到手机、访问真实 API 或读取凭据。

2026-08-30 收口历史图片引用策略：最近 3 个完成轮次且当前请求格式/模型图片能力确认支持时继续发送真实图片；超出窗口的普通图片和 PDF 派生图直接从模型上下文省略，不生成“历史图片”/`image_ref`、不生成轻量图片摘要，也不开放 `read_image`。原图、PDF 原文件、派生图和本地账本继续保留；旧 checkpoint、工具档案、压缩摘要和长期记忆只在模型出站副本中清洗。含图片历史的 Responses 会话不复用旧 `previous_response_id` 链，且会递归检查消息版本树中的图片附件以兼容账本缺项的旧数据。更新后的 `tmp/pdfs/PDFImageHistoryHarness.swift` 11/11 通过，iOS Simulator Debug 完整构建 `BUILD_EXIT=0`；本轮修改前快照位于 `backups/20260830-032548-before-disable-historical-image-references/`。

2026-08-31 完成 P1-4 Responses 上下文链收口：新增带完整来源身份的 `ResponsesContextChain`；旧裸 `previousResponseID` 不再解码或写回，非 Responses 的 message/request/task ID 无法进入该链。普通回答、工具循环与中断恢复、手动/自动压缩锚点都只写类型化链；发送完成写回还要核对 send、assistant variant、分支、压缩状态和实时配置身份，最终编码 `previous_response_id` 前再次失败关闭。配置 UUID、Base URL、协议、模型、API Key 或上下文模式变化会主动清链。`tests/ResponsesContextChainHarness.swift` 最终复跑 23/23 通过；文档收口后使用全新 `tmp/DerivedData-p1-4-final` 的无签名 iOS Simulator Debug 完整构建成功，日志位于 `tmp/p1-4-final-build.log`。本批未调用真实 API、未读取任何真实凭据，也没有改动 PDF 本地解析或三轮历史图片策略。修改前快照位于 `backups/20260830-before-p1-4-responses-context-chain/`。

`ModelParameterSupport` 内部分开保存普通参数探测、图片/推理等模型能力，以及服务端联网格式记录。能力缓存包含规范化 Base URL、请求格式和模型；思考记录分别保存推理等级策略、关闭思考策略、各候选状态和可用档位，联网记录再按请求格式分层保存自动检测字段、手动字段、候选状态和最后检测时间。

上下文压缩、持久化记忆和工具调用辅助流程已经接入主 app，会按当前协议、模型、上下文状态和用户请求决定是否启用。当前本地工具循环覆盖 Responses、Chat Completions、Anthropic Messages、Gemini GenerateContent，以及 DashScope 文本生成和多模态生成兼容格式；Gemini 使用 `function_declarations`、`functionCall` 和 `functionResponse`，并保留服务端调用 ID 与 Gemini 3 `thoughtSignature`。代码执行工具与这些 native tools 共用同一调用、结果回填、持久化和恢复链路；高级工具开关关闭时不会注入它的 schema。

## 模型上下文资料

内置上下文资料已于 2026-07-24 按官方文档更新，覆盖 OpenAI GPT-5.3～5.6、Claude 4.x/5、Gemini 3.x、Grok 4.x，以及 Qwen、DeepSeek、Kimi、MiniMax、GLM、豆包和 ERNIE 等主要系列。资料分为三层，不能互相冒充：

| 层级 | 用途 | 界面含义 |
| --- | --- | --- |
| 官方精确表 | 厂商官方模型 ID、上下文窗口和已明确公布的最大输出 | 精确资料 |
| 第三方别名表 | 中转站命名、提供商前缀、已下线兼容别名 | 第三方资料 |
| 家族估算表 | 只有型号前缀能判断、没有精确官方 ID 的模型 | 估算资料 |

运行时请求反馈和模型接口返回的精确资料优先于内置表；模型名自带的 `128k`、`1m` 等显式窗口其次；最后才使用家族估算和默认兜底。上下文自动压缩始终读取合并后的最终 `effectiveContextWindowTokens`，不会绕过端点反馈。

DashScope 额外按请求格式分开：

- `DashScope 文本生成兼容格式` 只读取 `text-generation` 的文本端点上下文表。
- `DashScope 多模态生成兼容格式` 只读取 `multimodal-generation` 的多模态端点表；例如同一个 Qwen3.5 基座在文本端点可为 256K，而多模态端点只有 32K / 8K 输出。
- DashScope `/compatible-mode/v1` 使用通用 Chat Completions：最终请求视图含真实图片时按 `image_url` 内容块发送，否则发送普通文本；它使用通用资料与请求反馈，不进入两张专用端点表，也不自动切换到多模态生成端点。
- `qwen3.5-omni-plus` 当前属于 Chat Completions 兼容方式模型，不伪装成 DashScope 多模态生成格式的型号；`qwen-omni-turbo` 则保留多模态端点资料。
- 图片附件、模型列表模态字段和上下文资料都不能自动改变请求格式或端点。

Debug 运行时，应用只接受按配置 UUID 显式绑定的开发 Key。变量名格式为 `WENXIA_API_KEY_<CONFIGURATION_UUID_WITH_UNDERSCORES>`；配置名称、模型名称、Base URL 和 `QWEN_API_KEY` 等服务商通用变量都不会触发自动导入。写入前会保留已有 Keychain 值；同一 UUID 的多个来源出现不同值时直接跳过。模拟器配合 `scripts/run-ios-sim.sh` 可以在 Mac 用户目录的固定 Qwen/Codex/Claude 文件中查找同名 UUID 绑定；真机不能直接读取这些 Mac 文件，因此默认仍以设备 Keychain 或设置页手动输入为准。该机制只存在于 Debug，不会读取根目录 `url apikey.md`。

## 注意事项

- 不要删除 `Wenxia.xcodeproj` 或 `Hesper.xcworkspace`，workspace 依赖该 Xcode 工程。
- 根目录 `Hesper.xcworkspace` 是快捷入口，引用 `ios开发/Wenxia.xcodeproj`；iOS 子目录里的 `Hesper.xcworkspace` 也保留。
- Xcode 提示 Development Team 时，优先确认是在真机运行；模拟器通常不需要开发团队。
- 当前开发签名团队为 `<TEAM_ID>`。同一 Bundle ID 如果改用其他团队签名，iOS 不允许直接覆盖已安装版本；必须继续使用当前团队，或先卸载旧 App。
- HTTP 400 优先检查协议、Base URL 和模型名是否匹配服务商。聊天中的“查看详情”会保留服务端原始错误正文，便于进一步排查。
- 生图不显示时，先确认选择了与模型相符的 OpenAI、Gemini、DashScope Qwen 或 DashScope Wan 图片格式，再检查模型、Base URL、区域和当前配置的 API Key。
- API Key 不要写进 Swift 源码、README、Xcode project 文件、git、截图或公开 issue。Debug 本机导入只是把经过显式 UUID 绑定的 Key 写入当前设备或模拟器的 Keychain，不代表 Key 被编译进 app 包。泄露后应到服务商后台作废并重新生成。
