<p align="center">
  <img src="文档/截图/icon.png" width="112" height="112" alt="Hesper icon">
</p>

<h1 align="center">Hesper</h1>

<p align="center">
  <strong>A native iOS agent</strong><br>
  Hesper is a native iOS agent written in Swift. It connects to the model service you configure and uses tools to get things done on iPhone and iPad.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS%20%7C%20iPadOS-17%2B-1C1C1E?style=flat-square" alt="iOS | iPadOS 17+">
  <img src="https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6">
  <img src="https://img.shields.io/badge/UI-SwiftUI%20%2B%20UIKit-0A60C8?style=flat-square" alt="SwiftUI + UIKit">
  <img src="https://img.shields.io/badge/backend-none-2E7D32?style=flat-square" alt="No backend">
  <img src="https://img.shields.io/badge/license-GPL--3.0--or--later-8A5A2B?style=flat-square" alt="GPL-3.0-or-later">
</p>

<p align="center">
  <a href="https://apps.apple.com/cn/app/id6830583336">App Store (China mainland)</a> ·
  <a href="../../releases">Source releases</a> ·
  <a href="#features">Features</a> ·
  <a href="文档/功能详解.en.md">Features in detail</a> ·
  <a href="#technical-details">Technical details</a> ·
  <a href="README.md">中文</a>
</p>

## Overview

Hesper connects to a model service you set up yourself: an official API, a relay, a self-hosted service, or a local model running on a computer on the same network. Beyond chatting, it can use tools on iPhone and iPad to get work done: run code, read and write files, drive a built-in browser, create reminders and alarms, and search past conversations. Reading and writing files, opening web pages, creating reminders and similar actions ask for your confirmation first by default.

Hesper is a native iOS app. It is not a web wrapper and does not use a cross-platform framework. The interface is mostly SwiftUI; performance-sensitive parts such as long text, tables and code blocks use UIKit and TextKit 2. Reminders, alarms, the camera, key storage and web pages use the system's EventKit, AlarmKit, camera, Keychain and WebKit. LaTeX formulas are laid out and drawn by the project's own `FormulaEngine`, with no web engine involved.

The app never goes through a developer server: messages are sent only to the model provider you configure, and conversations, memories and files stay on the device.

### App Store version

**Hesper Agent** on the App Store is built from this same code and published by the author of this repository. It is **available only on the China mainland App Store**. It has passed Apple's review and completed China's app filing.

> I'm sorry: because of an oversight in my testing, I didn't catch in time that 2.0 crashes on launch on iOS 17 and 18, including when you build it yourself from the 2.0 source. As the developer, I sincerely apologize. This is fixed in 2.1; once it is on the App Store, updating will let the app open normally.

- Basic chat, long-term memory and image generation are free; Agent mode is a one-time in-app purchase.
- You bring your own API key; model usage is billed by the provider you choose.
- This repository publishes stable versions, currently up to 2.0 (2). Source snapshots and release notes for each version are in [Releases](../../releases). Revenue from the App Store version supports ongoing development.

## Features

### Model connections

- 10 request formats: text APIs such as Responses, Chat Completions, Messages and GenerateContent, plus several image generation APIs.
- Works with official APIs, relays, self-hosted services and local models on your network.
- **Capability probing**: after you pick a model, the app checks its built-in tables first, then sends a few tiny test requests for anything undecided: whether it accepts images, supports reasoning and web search, and which parameters it takes. Parameters, images and web search each offer three choices: probe automatically, set manually, or don't send. When a result is unclear, it shows "unknown" instead of assuming support.
- "Test model" checks a configuration before you save it; failures show the HTTP status and the provider's raw response. Unfinished configurations are kept as drafts.
- Reasoning effort is simple to set and supports more levels.
- Several conversations can generate at the same time.
- **Usage statistics**: after each request the app records the token counts returned by the provider and totals them by model, conversation and purpose; each conversation shows its cache hit rate.

### See what it's doing

- **Every step starts with its intent.** Each time the model calls a tool, it first writes one sentence for you, such as "I'll download November's expense details into this conversation's folder", which appears word by word in the answer. It can't just say "calling a tool", and it must not include raw JSON, error stacks, keys or passwords.
- **Errors are explained.** If the previous step failed, the next call has to say what went wrong and how it will fix it.
- **Consecutive actions fold into one line.** When it clicks, fills in and pages through a website, the steps fold into a single line: the tools used on top, the current step scrolling underneath. Tap it to see every step's intent and result.
- **You see what it will do before it does it.** Confirmation cards say what is about to happen; "Details" holds the full URL, the text to be entered or the code to run, never truncated.
- **It asks when unsure.** The model can offer you a few choices; pick one and it carries on.

  <img src="文档/截图/ask-before-upload.png" width="260" alt="Step intents and the confirmation card before an upload"> <img src="文档/截图/store-06.png" width="260" alt="Asks when unsure, and before acting">

### Agent tools

- **Subagents** can work on separate parts of a task while you keep chatting. Open any subagent’s conversation to follow its progress, give instructions or stop it.

- **SSH** lets the agent run commands on servers you configure. Passwords and keys stay in the system Keychain. High-risk commands have a separate permission, even with Full access enabled.

- **Drawing and files** support Three.js, D3, Matter.js and QR code generation. The agent can also convert PDFs to Word documents on device.

- **Code execution**: JavaScript written by the model runs in an isolated, offline sandbox with 15 bundled libraries such as math.js and simple-statistics, for exact calculation and data analysis. It stops automatically on timeout.

  <img src="文档/截图/code-regression.png" width="260" alt="Linear regression with code">

- **Charts and interactive content**: SVG graphics, Chart.js charts, and draggable, tappable widgets and mini games appear right in the conversation. A widget's state is saved and is still there when you reopen the conversation; animated SVG can be recorded as an MP4 video into the conversation folder.

  <img src="文档/截图/widget-island.png" width="260" alt="SVG 3D floating island"> <img src="文档/截图/widget-gomoku.png" width="260" alt="Gomoku mini game"> <img src="文档/截图/svg-pelican.png" width="260" alt="SVG pelican riding a bicycle">

- **Files**: reads, edits and creates more than ten formats, including Excel, Word, PowerPoint, PDF and CSV, with preview and export.

  **Virtual folders**: inside the app, every conversation has its own virtual folder. You can import copies from the system Files app and let the agent read, edit and create files within its permissions; results can be previewed in the app or exported. By default the agent's file tools only reach the current conversation's folder; cross-conversation access can be turned on in Settings. Deleted files and overwritten old versions go to a trash folder and can be restored within 7 days.

  <img src="文档/截图/file-excel-chat.png" width="260" alt="Organizing an Excel file in a conversation"> <img src="文档/截图/file-folder.png" width="260" alt="Conversation folder">

- **Built-in browser**: the model can open pages, click, fill in forms, page through results, download and upload files, keep several pages open side by side, and read and write mail in webmail. Every step is visible, and you can take over at any time. Sign-ins, payments and verification codes are always done by you. The model checks email before sending it. The app does not prompt for every send. Links in email and local network access have separate permission checks.

  <img src="文档/截图/browser-takeover.png" width="260" alt="Built-in browser handing over at the password field"> <img src="文档/截图/store-03.png" width="260" alt="Handles web tasks and hands the key step to you">

- **Reminders and alarms**: creates reminders in the system Reminders app, which sends the notification when due; sets system alarms (iOS 26 and later) that ring even in silent mode and Focus. Existing reminders and alarms set by Hesper can also be viewed, changed and deleted.

  <img src="文档/截图/store-05.png" width="260" alt="Creating reminders and alarms">

- **Search past conversations**: searches your other conversations on the device. Earlier tool records are searched too. The model first gets only titles, dates and a short matching snippet, and reads a few messages when it needs more context.

  <img src="文档/截图/search-history.png" width="260" alt="Searching across conversations">

### Conversations and memory

- **Long-term memory**: keeps a small amount of information such as your preferences and habits, stored on the device, where you can view, edit and delete it. It is off by default and can be turned on globally or for a single conversation.
- **Context compaction**: when a long conversation nears the limit, earlier parts are summarized while the last few rounds stay as they are; no original message is deleted. It can be automatic, manual or off, and it can also run mid-answer when many tool calls are filling the context.

  <img src="文档/截图/store-07.png" width="260" alt="Long-term memory and context compaction"> <img src="文档/截图/memory.png" width="260" alt="Long-term memory">

- The conversation list supports groups, multi-select and drag-to-reorder; groups and favorites can be collapsed as a whole.
- Messages can be edited and resent; answers can be regenerated, with every version kept.
- Any answer can be opened in a "Select text" page to select freely across paragraphs, then copy, look up or translate.
- Photos are taken with the system camera and can be cropped and marked up.
- Markdown, LaTeX, code highlighting and tables are laid out live while the answer streams.
- While an answer is being written the screen doesn't auto-lock; after 60 seconds without a touch it dims to black to save power. In the background, you can choose to be notified after each step and when the answer is finished. The App Store version can keep writing for only about 30 seconds in the background; after that the answer stops, what was written is kept, and you can retry when you return.
- If the app is closed unexpectedly, unsaved answers are recovered as far as possible the next time it opens.

### Security and privacy

- Tool permissions can be set per category to "Ask" or "Always allow"; running code and searching past conversations default to "Always allow" and ask once the first time they are used, while everything else defaults to "Ask". With "Full access" on, most tools stop asking one by one, but a few kinds still ask, and sign-ins, passwords and payments are always done by you.

  <img src="文档/截图/tool-permissions.png" width="260" alt="Tool permissions">

- The code sandbox is offline and keeps no data. The browser stores login data for internet pages and local network pages separately, and won't open URLs that carry keys or passwords.
- API keys are stored in the system Keychain.
- There is no backend; the developer collects no data.
- AI-generated content can be wrong; please verify anything important.

## Technical details

<p align="center">
  <img src="文档/截图/architecture.en.svg" width="860" alt="Hesper architecture: chat UI, streaming pipeline, agent loop, tools, on-device storage">
</p>

### At a glance

| Part | How it works | Source |
| --- | --- | --- |
| UI | Mostly SwiftUI; long text, tables and code blocks are drawn per block with UIKit + TextKit 2, keeping only what's near the screen | [`Views/`](ios开发/Wenxia/Views/) |
| Networking and streaming | SSE events are split from raw bytes by hand; text, reasoning and tool calls are collected separately | [`HTTPTransport.swift`](ios开发/Wenxia/Services/HTTPTransport.swift) |
| Markdown | Parsed with swift-markdown (cmark-gfm); finished blocks become rich text and are reused; lists, tables and code blocks are formatted as they are written, while unfinished paragraphs and formulas are shown as plain text | [`MessageBubble.swift`](ios开发/Wenxia/Views/MessageBubble.swift) |
| Formulas | Own `FormulaEngine`: one lexing pass → syntax tree → layout → Core Text drawing | [`FormulaEngine/`](ios开发/FormulaEngine/) |
| Agent loop | Tool definitions, intent sentences, permission checks, execution, returning results; tool sets such as the browser, files and SSH load on demand | [`ToolCalling.swift`](ios开发/Wenxia/Services/ToolCalling.swift) |
| Context | A compact version goes to the model, the full record stays on the device; long outputs are fetched back by ID; compaction can also run mid-answer | [`ModelContext.swift`](ios开发/Wenxia/Services/ModelContext.swift) · [`CompactionEngine.swift`](ios开发/Wenxia/Services/CompactionEngine.swift) |
| Code sandbox | Separate WKWebView process; content rules block all network access, plus a CSP layer; nothing is persisted; torn down on timeout | [`JavaScriptSandbox.swift`](ios开发/Wenxia/Services/JavaScriptSandbox.swift) |
| Animation to video | Swaps the page's clocks, freezes and snapshots each frame, encodes H.264 with AVAssetWriter; no third-party libraries | [`WidgetVideo.swift`](ios开发/Wenxia/Services/WidgetVideo.swift) |
| Browser | System WebKit; address classification, separate data stores for internet and local network, sensitive steps handed back to you | [`WebBrowserTool.swift`](ios开发/Wenxia/Services/WebBrowserTool.swift) · [`WebBrowserPolicy.swift`](ios开发/Wenxia/Services/WebBrowserPolicy.swift) |
| Capability probing | Built-in tables first, then tiny requests for anything undecided; unclear results are treated as "unknown" | [`ParameterProbeEngine.swift`](ios开发/Wenxia/Services/ParameterProbeEngine.swift) |
| Storage | Own SQLite wrapper; drafts are saved while text streams in, and unfinished answers are recovered at launch; API keys in the Keychain | [`ConversationDatabase.swift`](ios开发/Wenxia/Services/ConversationDatabase.swift) · [`KeychainStore.swift`](ios开发/Wenxia/Services/KeychainStore.swift) |
| System features | EventKit reminders, AlarmKit alarms, system camera, WebKit | [`RemindersTool.swift`](ios开发/Wenxia/Services/RemindersTool.swift) · [`AlarmsTool.swift`](ios开发/Wenxia/Services/AlarmsTool.swift) |
| Tests | Regression tests run in the simulator, covering streaming display, interaction and rich-text layout | [`tests/`](ios开发/tests/) |

### 1. Streaming: receiving, revealing and scrolling each run on their own

Answers arrive bit by bit. One network callback may carry half a Chinese character, or several SSE events at once. `HTTPTransport` first collects bytes into a complete line, then decodes UTF-8 and joins the multiple `data:` lines of one event before handing it to the protocol layer. Text and reasoning are collected separately; when a tool call arrives, any text not yet handed over is flushed first.

Revealing text is a separate timeline: how much to show each time depends on the recent input rate and how much is still waiting on screen. The first part appears as soon as possible, and a sudden burst is caught up with smoothly. Markdown is not re-parsed for every new character: unfinished paragraphs, formulas and quotes are shown as plain text and go to rich-text layout once their boundary is certain. Lists, tables and code blocks are formatted from the start as they are written, and tables take in each row once it is complete. Finished blocks are reused from then on.

Scrolling doesn't follow the network either. As soon as you touch the screen, or the list is still coasting, the app stops writing the auto-scroll position, while new line heights are still committed: your finger owns the reading position, and the answer keeps growing below.

- [SSE bytes and event parsing](ios开发/Wenxia/Services/HTTPTransport.swift) · [Streaming deltas and tool boundaries](ios开发/Wenxia/Services/OpenAIClient.swift) · [Markdown safe boundaries](ios开发/Wenxia/Views/MessageBubble.swift) · [Scrolling and row heights](ios开发/Wenxia/Views/PreparedConversationList.swift)
- Regression cases: [streaming pipeline](ios开发/tests/StreamingPipelineRegression.swift) · [edge cases](ios开发/tests/StreamingBoundaryRegression.swift)

### 2. The agent loop: state the intent first, load tools on demand

Within one answer the model can call tools in a row: the app runs each call and returns the result, and the model decides the next step until it considers the job done. The app doesn't cap the number of calls, and you can tap Stop at any time.

**The intent is part of the tool arguments.** Apart from the few tools that load skills, every tool has a required `user_message` argument: one sentence for the user. The system prompt spells out the rules: be specific, never just "calling a tool"; after a failure, explain the cause and the fix; no JSON, error stacks, keys or passwords. This sentence isn't shown in the argument list; it is shown as its own line in the answer, revealed word by word. Consecutive browser actions are paired by call ID into "intent + status" steps and folded into one scrolling line.

**Tools load on demand.** Each request carries only a few common tools, such as running code and asking you, plus the memory tools when memory is on. Tool sets such as the browser, conversation files, reminders and alarms, history lookup, SSH and subagents normally show only a "load skill" entry (`load_browser_skill` and so on). Once the model calls it, the app adds that set and its usage rules to the following requests. Fewer tool descriptions save context and make it less likely the model picks the wrong tool.

**Permissions are checked before running.** Each call first checks whether its category is "Ask" or "Always allow", then whether it is one of the kinds that still ask under "Full access". If it needs asking, a confirmation card appears: allow once, always allow in this conversation, always allow in all conversations, don't allow, or write a different instruction. The app then runs the call or passes your answer back to the model.

- [Tool definitions and on-demand loading](ios开发/Wenxia/Services/ToolCalling.swift) · [Rules for intent sentences](ios开发/Wenxia/Services/MemoryStore.swift) · [Intent lines and browser steps in the UI](ios开发/Wenxia/Views/MessageBubbleChrome.swift)

### 3. One folder per conversation; declare reads and writes first

In Agent mode, files sent into a conversation go into that conversation's own folder. The model can list them and work on them with `read_file`, `write_file` or `process_files`. Files of other conversations are invisible by default and have to be enabled separately in Settings. Browser downloads and uploads also stay within the current conversation's folder.

`process_files` never hands file paths to JavaScript. Swift prepares the inputs listed in `read_files`, checks which names may be written and whether they may overwrite according to `write_files`, and the script can only read and write through `wx.files`. If the script tries to write a file that wasn't declared, the whole run fails, and nothing it wrote earlier is saved. When the file names can't be known in advance, it can declare `*`, and existing files with the same name are then not overwritten. Results are written back only on success; Office files are also checked for a complete ZIP and XML structure. Overwriting an existing file must be stated explicitly; the old version goes to the trash and can be restored within 7 days.

```js
// write_files only declares "first.txt"
wx.files.write("first.txt", "1")
wx.files.write("undeclared.txt", "2") // the whole run fails; the line above isn't written back either
```

- [Conversation folders and path checks](ios开发/Wenxia/Services/ConversationFiles.swift) · [File tools and write-back rules](ios开发/Wenxia/Services/ConversationFileTools.swift)

### 4. One conversation, two contexts

**The full record on the device**: original messages, attachments, every version of an answer, tool arguments and results, and images are all kept. Compaction deletes nothing: records are in SQLite and original attachments are in the folder.

**The compact version sent to the model**: built from the current answer branch. After compaction the last 3 rounds stay verbatim; earlier ones become a summary with tool IDs, statuses and a one-line description. When a tool's output is too long, the model first sees only the beginning, the end, the total line count and a hint on how to query it, and fetches the middle in pieces by ID with `retrieve_tool_history`; pre-compaction messages are looked up with `retrieve_context`, and compacted images are fetched by ID.

So if a piece of JavaScript prints 300 lines, the model may first get a truncated result and the ID `tool_001`, and fetch line 150 from the record when it needs it. After an answer is regenerated, tool IDs from the old branch can't reach data in the new branch.

**Compaction can run mid-answer.** When one answer calls many tools, the context keeps growing. After each round of tool calls, before the next request, the app decides:

- If the remaining space can't fit another batch (sized by the largest batch so far in this answer, at least 10,000 tokens): compact right away.
- If usage is more than 5 percentage points past the compaction threshold: compact regardless of progress.
- If usage has just reached the threshold: ask about progress once in the next request; on its next tool call the model fills `progress` with "almost done" or "a lot left". Almost done lets it finish first; a lot left, or no answer, compacts.
- After compacting, the count starts over, and reaching the threshold again asks again.

Source: [Context building](ios开发/Wenxia/Services/ModelContext.swift) · [Compaction and mid-answer compaction](ios开发/Wenxia/Services/CompactionEngine.swift) · [Tool record lookup and branch checks](ios开发/Wenxia/Services/ToolCalling.swift)

<p align="center">
  <img src="文档/截图/context-compression.png" width="240" alt="Continuing a long conversation after compaction">
</p>

### 5. Code sandbox, widgets and animation to video

Code from `run_javascript` runs in an invisible `WKWebView`, with system isolation and locally bundled libraries:

- **Separate process**: page content runs in the system's WebContent process, so infinite loops or memory blow-ups can't take the app down.
- **Offline**: a content rule list (`WKContentRuleList`) blocks every request except `data:`, `blob:` and `about:`; the page has no origin, a CSP (`connect-src 'none'`) is added as a backstop, and no navigation is allowed.
- **No data kept**: a non-persistent data store is used. On timeout, or when you tap Stop, the whole web view is torn down.
- **Results**: the `return` value is converted to JSON (`Map`, `Set`, `Date` and DOM nodes are turned into something readable) and returned to the model together with console output and errors.

For code that draws (charts, widgets), the app waits until rendering settles (fonts and images loaded, content size unchanged several times in a row, at most 2.5 seconds more), sizes the view to the actual content (up to 1024), then takes a snapshot. In interactive widgets, `localStorage` is replaced with the app's own copy, stored per widget, so state survives reopening the conversation.

**Animation to MP4 is not screen recording.** Only pages that animate on their own and can't be interacted with can be converted. Before recording, the page's clocks are replaced with fake ones (`requestAnimationFrame`, `setTimeout`, `setInterval`, `performance.now`, `Date`); SMIL animations are set with `setCurrentTime`, and CSS and Web Animations with `currentTime`, to each frame's time. Each frame is frozen and snapshotted, then the system's `AVAssetWriter` encodes it as H.264. No frames are dropped however slow the device is, and the duration is exact; recording may just take longer than the video itself.

- [Sandbox](ios开发/Wenxia/Services/JavaScriptSandbox.swift) · [Code tool and widgets](ios开发/Wenxia/Services/AdvancedTools.swift) · [Animation to video](ios开发/Wenxia/Services/WidgetVideo.swift)

### 6. Browser: search, pages and takeover in three layers, with safety rules checked on the literal URL

- **You choose the default search engine, and the model can switch.** In Settings, the default can be Bing, Baidu, Google, Sogou, 360 Search or DuckDuckGo; it is Bing until you change it. With `open_web_page(search:)` the model only provides keywords, and the app opens the results page of the default engine. If the results aren't good enough, the model can change the keywords or open another search engine's URL itself, including ones not on this list.
- **Pages run in system WebKit.** `WKWebView` loads real pages; the model receives the title, the body text and numbered interactive elements. Several pages can be open at once (each with an ID such as `p1`, `p2`), up to 6 per conversation and 10 across the whole app; beyond that the least recently used is closed, and pages unused for 10 minutes are torn down.
- **You can take over at any time.** At passwords, verification codes, payments or anything needing your judgment, the agent stops and hands the page to you. When you tap "Done, hand back", the app re-reads the page you last saw, invalidates old element IDs and unfinished actions, and the model decides the next step from the new page.

Safety rules are checked against the literal URL on every navigation (link clicks, redirects, iframes), and the final URL is checked again after loading:

- Only `http` and `https` are opened. URLs containing credentials, or parameters that look like keys or passwords (`token`, `password` and the like), are not opened, so secrets from the conversation can't be carried out.
- Addresses fall into three classes: ordinary domains open normally; numeric IP addresses and local names such as `.local` and `.home.arpa` ask you the first time in each conversation; cloud metadata addresses, link-local addresses and non-standard IP notations are never opened.
- Internet pages and local network pages use separate data stores, so cookies and storage can't see each other. If an internet page tries to jump into the local network, you are asked on the spot.
- Login state lives only in the app's own data store, and the model can never read cookies. Buying or ordering on a site you are signed in to asks you first by default, and you always make the payment yourself. The model checks submissions, sends and deletions and asks you when unsure.
- Downloads triggered by buttons and links are staged temporarily. The agent checks download permissions before saving files to the current conversation’s folder.

Known limitation: domains are not resolved to IPs before checking (with a proxy on, every domain resolves to a fake address and would all be blocked), so a domain secretly pointing into the local network can't be caught; confirmation prompts and "only you enter passwords" are the backstop.

- [Search engines and web tool definitions](ios开发/Wenxia/Services/WebBrowserToolDefinitions.swift) · [WebKit pages, data stores and safety measures](ios开发/Wenxia/Services/WebBrowserTool.swift) · [Address classification](ios开发/Wenxia/Services/WebBrowserPolicy.swift) · [Page actions and sensitive steps](ios开发/Wenxia/Services/WebBrowserInteraction.swift)

### 7. A formula engine of its own

LaTeX formulas in answers aren't handed to a web renderer. The local Swift package `FormulaEngine` in this repository handles them: one lexing pass and one parsing pass produce the formula's syntax tree, then one measuring layout pass and one drawing pass produce a transparent formula layer that takes part in TextKit layout and scrolling together with the text. Common constructs such as matrices, alignment environments and chemical formulas are covered by unit tests.

- [Parsing](ios开发/FormulaEngine/Sources/WenxiaFormula/FormulaParser.swift) · [Layout](ios开发/FormulaEngine/Sources/WenxiaFormula/FormulaLayout.swift) · [Design notes (Chinese)](ios开发/FormulaEngine/公式解析.md)

### 8. Model capabilities: look up, infer, then test

The same model name can support different things with a different provider, URL or request format, and relays may not forward some parameters. So the app combines three methods:

- **Look up**: the app includes several manually maintained tables. Context and output lengths are looked up by model name. Image input and the request fields for reasoning and web search only count when both the endpoint URL and the request format match, and are never applied to a different URL. If a table gives a clear answer on image input, the app uses it without sending a test.
- **Infer**: if a context length isn't in the tables, the app looks at the name: whether it states a length, whether it is the next generation of a known series, and which series it belongs to. If none of that helps, it uses 200,000. For reasoning and web search, the name only decides which request fields to try first. It never proves support.
- **Test**: for anything still undecided, the app sends tiny real requests for the exact combination of configuration, request format and model: content as short as possible, the lowest reasoning level, and reasoning turned off when possible.

If the provider gives the real context length in its model list or in an error, that value is used. If it clearly rejects a parameter during a normal chat, the app remembers and stops sending it. A length you enter yourself always comes first.

Some relays answer "success" even when a parameter had no effect. The app can't tell those apart, so it shows "unknown" or "not sure it's supported" instead of treating it as supported. Usage works the same way: by default the app uses the token counts reported by the provider; some relays report wrong numbers (for example, subtracting cached input from the input), and you can switch to an on-device estimate based on text length so automatic compaction still triggers.

- [Image input table](ios开发/Wenxia/Models/ImageInputCatalog.swift) · [Reasoning field table](ios开发/Wenxia/Models/ReasoningRequestCatalog.swift) · [Web search field table](ios开发/Wenxia/Models/APIProtocolMode.swift) · [Context length tables and name inference](ios开发/Wenxia/Models/APIConfiguration+ContextCatalog.swift) · [Parameter probing](ios开发/Wenxia/Services/ParameterProbeEngine.swift) · [Probing flow](ios开发/Wenxia/Services/ChatStore+Probes.swift) · [Usage ledger and cache hit rate](ios开发/Wenxia/Services/UsageLedger.swift)

### 9. Storage: recoverable after interruption

Conversations are stored in the app's own SQLite wrapper. While an answer is being written, new text is saved as a draft; if the system kills the app or it crashes, the next launch recovers unfinished answers from drafts and snapshots. The app doesn't check the whole database at launch; if it reads a damaged message, it isolates that message, puts a notice in its place and opens everything else as usual. Before saving new text the app checks the conversation's version and skips re-reading the whole conversation if it hasn't changed; unchanged messages and tool records reuse their previous encoding, so long conversations still save quickly.

Laid-out display results are cached in a separate directory, apart from the database. Writes replace whole entries atomically, so an interrupted write never leaves a half-readable file.

- [Database](ios开发/Wenxia/Services/ConversationDatabase.swift) · [Recovery at launch](ios开发/Wenxia/Services/ConversationDatabase+Recovery.swift) · [Display result cache](ios开发/Wenxia/Services/PresentationArchiveStore.swift)

### Repository layout

| Path | Contents |
| --- | --- |
| [`ios开发/Wenxia/Services/`](ios开发/Wenxia/Services/) | Model APIs, stream parsing, agent tools, browser, storage |
| [`ios开发/Wenxia/Views/`](ios开发/Wenxia/Views/) | UI: conversation list, rich text, settings |
| [`ios开发/Wenxia/Resources/JSLibraries/`](ios开发/Wenxia/Resources/JSLibraries/) | The 15 JavaScript libraries used in the sandbox |
| [`ios开发/FormulaEngine/`](ios开发/FormulaEngine/) | The LaTeX formula engine (local Swift package) |
| [`ios开发/tests/`](ios开发/tests/) | Simulator regression tests |
| [`文档/`](文档/) | Requirements, issues and decisions since day one (in Chinese) |

## Building locally

1. On macOS, open [`ios开发/Wenxia.xcodeproj`](ios开发/Wenxia.xcodeproj/) in Xcode (`Wenxia` is the project's early internal name); the minimum is iOS 17. Wait for Swift Package Manager to fetch dependencies; `FormulaEngine` is a local package in the repository.
2. Under Signing & Capabilities, choose your own development team and change the Bundle ID to your own, then run on an iPhone, iPad or simulator.
3. In the app's model settings, enter the service URL, request format, model ID and API key. Try plain chat first, then pick a model that supports tool calling to try Agent mode.

### Development build vs. App Store build

| | Development build (repository default) | App Store build |
| --- | --- | --- |
| Agent mode | Available directly | One-time in-app purchase |
| Diagnostics switches, background keep-alive | Yes (Debug configuration only) | No |
| Bundle ID | `local.wenxia.app` | Official ID |

## Development records

The project's requirements, issues and decisions since day one are published as they are in [`文档/`](文档/) (in Chinese), with only personal information removed: [Project overview](文档/README.md) · [Issue list](文档/问题清单.md) · [Decision index](文档/决策目录.md) · [Architecture](文档/架构.md) · [Streaming display conventions](文档/流式显示技术约定.md) · [Open-source notes](文档/开源说明.md)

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

Many thanks to the following open-source projects and their authors and maintainers. The full list of 183 components (including their own dependencies), licenses and copyright notices is in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md), and can also be viewed in the app under Settings → Open-source notices (「开源声明」).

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
