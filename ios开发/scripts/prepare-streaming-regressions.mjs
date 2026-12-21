import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const project = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const output = path.resolve(process.argv[2]);
execFileSync(process.execPath, [path.join(project, 'scripts/prepare-presentation-regressions.mjs'), output], { stdio: 'inherit' });
const originalChat = fs.readFileSync(path.join(output, 'Wenxia/Services/ChatStore.swift'), 'utf8');
// 第 207 条第二轮（11-18）：ChatStore 有几段搬进了 ChatStore+*.swift。下面"有没有这个功能"的判断看全部 ChatStore 文件，
// 往源码里插东西仍只改 ChatStore.swift。
const servicesDir = path.join(output, 'Wenxia/Services');
const allChat = [originalChat, ...fs.readdirSync(servicesDir)
  .filter(name => name.startsWith('ChatStore+') && name.endsWith('.swift')).sort()
  .map(name => fs.readFileSync(path.join(servicesDir, name), 'utf8'))].join('\n');
// 第 68 条以后，设成"始终"的工具第一次用也先问：回归里的商店当作已经确认过，免得老测试卡在询问卡上；
// 测"第一次先问"的测试自己清掉。旧源码（A/B 对照）没有这个字段就不加。
const confirmTools = allChat.includes('asksBeforeUsing(')
  ? '\n        settings.confirmedAlwaysToolGroups = Set(AdvancedTools.PermissionGroup.allCases)' : '';
// 第 146 条（11-02）：新装默认关长期记忆。回归里的商店照旧开着（这些测试一直按开着写的）；"默认关"另有测试查 AppSettings.defaults。
const memoryOn = '\n        settings.persistentMemoryMode = .automatic';
// 第 138 条（11-01）：定位保活读设置的接线，回归里的商店也接上；旧源码没有就不加。
const connectBackgroundRun = allChat.includes('func connectAnswerBackgroundRun(')
  ? '\n        connectAnswerBackgroundRun()' : '';
// 第 181 条（11-18）：第 177 条起思考框开合记在 UserDefaults（所有测试共用、跨套件留着）；"手动收起"那几项一收，
// 后面按"展开"写的测试（stop/order、pipeline 思考逐步出现）就跟着挂。每建一个回归商店先清掉，回到"从没点过 = 展开"。
// 用原样的键名（不引用 ReasoningExpansionPreference），拆之前的旧源码做 A/B 也编得过。
const initializer = `    init(regressionSessions: [ChatSession]) {
        UserDefaults.standard.removeObject(forKey: "reasoning.expandsNewThinking")
        sessions = regressionSessions
        favoriteFolders = []
        settings = AppSettings.defaults
        apiKey = ""
        selectedSessionID = regressionSessions.first?.id
        conversationDatabaseState = .ready${confirmTools}${memoryOn}${connectBackgroundRun}
    }

`;
let storeTests = fs.readFileSync(path.join(project, 'tests/StreamingStoreRegression.swift'), 'utf8');
if (!allChat.includes('func streamingMessagePresentation(')) {
  storeTests = storeTests.replace(
    'let observer = unobserved.streamingMessagePresentation(for: assistant.id)\n        return observer.message?.text == "Already received"',
    'return unobserved.message(id: assistant.id)?.text == "Already received" // The baseline observes the whole store.');
}
// 第 207 条（11-16）：找不到就报错，不再悄悄跳过（回归用的 init(regressionSessions:) 没加上，测试会编不过或用错商店）。
if (originalChat.split('    init() {').length - 1 !== 1) throw new Error('ChatStore init() anchor not found exactly once');
fs.writeFileSync(path.join(output, 'Wenxia/Services/ChatStore.swift'),
  originalChat.replace('    init() {', initializer + '    init() {') + '\n' + storeTests);
// 第 75 条：浏览器要先读技能才有工具。老的浏览器测试脚本直接调浏览器工具，回归副本里默认当作已经读过；
// 测"要用再读、三轮收起"的那组（browserSkill）自己把 RegressionBrowserSkill.forced 清成 nil，走真的判断。
// 第 81 条起读过哪些技能由 loadedSkills 一处算（浏览器、文件），强制只改浏览器那一项。
// 11-18 第 207 条第二轮：browserSkillLoaded 搬进 WebBrowserToolDefinitions.swift；没有这个文件（拆之前的旧源码做对照）就照旧找 WebBrowserTool.swift。
const browserDefsPath = path.join(output, 'Wenxia/Services/WebBrowserToolDefinitions.swift');
const browserPath = fs.existsSync(browserDefsPath) ? browserDefsPath : path.join(output, 'Wenxia/Services/WebBrowserTool.swift');
const browserSource = fs.readFileSync(browserPath, 'utf8');
const skillAnchor = '        return loaded\n    }\n\n    func browserSkillLoaded(currentAssistantID: UUID?) -> Bool {\n';
const oldSkillAnchor = '    func browserSkillLoaded(currentAssistantID: UUID?) -> Bool {\n';
if (browserSource.includes(skillAnchor)) {
  fs.writeFileSync(browserPath, browserSource.replace(skillAnchor,
    '        if let forced = RegressionBrowserSkill.forced {\n'
    + '            if forced { loaded.insert(ToolDefinition.loadBrowserSkill.name) } else { loaded.remove(ToolDefinition.loadBrowserSkill.name) }\n'
    + '        }\n' + skillAnchor));
} else if (browserSource.includes(oldSkillAnchor)) {
  fs.writeFileSync(browserPath, browserSource.replace(oldSkillAnchor,
    oldSkillAnchor + '        if let forced = RegressionBrowserSkill.forced { return forced }\n'));
} else {
  // 11-18：原来两处都找不到就悄悄跳过，browserSkill 那组会测成真的判断；改成直接报错。
  throw new Error(`browserSkillLoaded 插点在 ${browserPath} 里找不到`);
}
const transportPath = path.join(output, 'Wenxia/Services/HTTPTransport.swift');
// 11-12 第 179 条起流式请求先建 configuration（放宽超时）再建 URLSession；两种写法都接得上。
fs.writeFileSync(transportPath, fs.readFileSync(transportPath, 'utf8')
  .replace('let configuration = URLSessionConfiguration.ephemeral\n        configuration.timeoutIntervalForRequest',
    'let configuration = StreamingReplayURLProtocol.configuration()\n        configuration.timeoutIntervalForRequest')
  .replace('URLSession(configuration: .ephemeral, delegate:',
    'URLSession(configuration: StreamingReplayURLProtocol.configuration(), delegate:'));
const source = fs.readFileSync(path.join(project, 'tests/Fixtures/streaming-richtext-0915.md'), 'utf8').replace(/\n$/, '');
const codeCardSource = fs.readFileSync(path.join(project, 'tests/Fixtures/streaming-codecards-1002.md'), 'utf8').replace(/\n$/, '');
let tests = fs.readFileSync(path.join(project, 'tests/StreamingPipelineRegression.swift'), 'utf8');
if (fs.readFileSync(path.join(output, 'Wenxia/Views/ChatView.swift'), 'utf8').includes('var isPresentationActive')) {
  tests = tests.replace('ChatView(store: store)', 'ChatView(store: store, isPresentationActive: !screen.showsSettings)');
}
fs.appendFileSync(path.join(output, 'Wenxia/Views/MessageBubble.swift'), '\n' + tests +
  '\n' + fs.readFileSync(path.join(project, 'tests/SceneReentryRegression.swift'), 'utf8') +
  '\n' + fs.readFileSync(path.join(project, 'tests/SessionSwitchProbeRegression.swift'), 'utf8') +
  '\n' + fs.readFileSync(path.join(project, 'tests/DiagnosticSwitchRegression.swift'), 'utf8') +
  '\n' + fs.readFileSync(path.join(project, 'tests/StreamingTailMeasureProbe.swift'), 'utf8') +
  '\n' + fs.readFileSync(path.join(project, 'tests/RichTextScrollJankProbe.swift'), 'utf8') +
  '\n' + fs.readFileSync(path.join(project, 'tests/RevealSmoothnessProbe.swift'), 'utf8') +
  '\n' + fs.readFileSync(path.join(project, 'tests/ReasoningSpreadProbe.swift'), 'utf8') +
  '\n' + fs.readFileSync(path.join(project, 'tests/MarkdownLayoutCadenceProbe.swift'), 'utf8') +
  '\n' + fs.readFileSync(path.join(project, 'tests/AppearanceFadeProbe.swift'), 'utf8') +
  // 第 336 条（12-14）：真杀进程的数据库测试（scripts/run-db-kill.py 驱动）。
  '\n' + fs.readFileSync(path.join(project, 'tests/DatabaseKillRegression.swift'), 'utf8') +
  '\nprivate let streamingScreenshotSource = ####"""\n' + source + '\n"""####\n' +
  '\nprivate let streamingCodeCardSource = ####"""\n' + codeCardSource + '\n"""####\n' +
  fs.readFileSync(path.join(project, 'tests/StreamingInteractionRegression.swift'), 'utf8') +
  '\n' + fs.readFileSync(path.join(project, 'tests/FrameLagProbe.swift'), 'utf8') +
  '\n' + fs.readFileSync(path.join(project, 'tests/ApplyCostProbe.swift'), 'utf8') +
  '\n' + fs.readFileSync(path.join(project, 'tests/WrapMotionProbe.swift'), 'utf8'));
const bubblePath = path.join(output, 'Wenxia/Views/MessageBubble.swift');
// 第 207 条（11-16，拆 MessageBubble.swift 之前）：找不到就报错，不再悄悄跳过——出字动画那段搬去别的文件后，
// 这里要跟着改目标文件，否则 ticks 一直是 0，scene-reentry 等组的检查白白通过。
const tickAnchor = 'private func tick(at timestamp: CFTimeInterval) {';
const tickSource = fs.readFileSync(bubblePath, 'utf8');
if (tickSource.split(tickAnchor).length - 1 !== 1) throw new Error('StreamingRenderProbe tick anchor not found exactly once');
fs.writeFileSync(bubblePath, tickSource.replace(
  tickAnchor,
  'private func tick(at timestamp: CFTimeInterval) {\n        StreamingRenderProbe.ticks += 1'));
// 2026-10-03 工具卡：只在回归副本里给中断卡片加出现/消失记录，测试据此确认卡片真的在屏幕上。
const chromePath = path.join(output, 'Wenxia/Views/MessageBubbleChrome.swift');
const chromeSource = fs.readFileSync(chromePath, 'utf8');
const cardAnchor = '        .onChange(of: recovery.isRetrying) { _, isRetrying in';
if (!chromeSource.includes(cardAnchor)) throw new Error('InterruptedToolRecoveryCard anchor not found');
fs.writeFileSync(chromePath, chromeSource.replace(cardAnchor,
  '        .onAppear { InterruptedToolCardProbe.shown[recovery.id] = title }\n' +
  '        .onDisappear { InterruptedToolCardProbe.shown[recovery.id] = nil }\n' + cardAnchor));
// 2026-10-03 思考按轮分开：只在回归副本里记下屏幕上有哪些思考框（按 sourceID），测试据此确认每轮都摆出来了。
{
  const bubbleSource = fs.readFileSync(bubblePath, 'utf8');
  // 2026-11-11：第 177 条（11-10）给展开条件加了 ReasoningExpansionPreference.expandsNewThinking，锚点跟着改（照抄 App 里的这一行）。
  const expandLine = '            if isStreaming, !hasUserControlledExpansion, ReasoningExpansionPreference.expandsNewThinking { isExpanded = true }';
  const boxAnchor = '        .onAppear {\n' + expandLine + '\n        }';
  if (!bubbleSource.includes(boxAnchor)) throw new Error('ReasoningDisclosure anchor not found');
  fs.writeFileSync(bubblePath, bubbleSource.replace(boxAnchor,
    '        .onAppear {\n            ReasoningBoxProbe.shown[sourceID] = text\n' +
    expandLine + '\n        }\n' +
    // 2026-10-05 按 source 观察：直接 onChange(of: text) 会在回归副本里把逐字比较加回去，尺子量到的就不是 App 本身。
    '        .onChange(of: source) { _, latest in ReasoningBoxProbe.shown[sourceID] = latest.text }\n' +
    '        .onDisappear { ReasoningBoxProbe.shown[sourceID] = nil }'));
}
const appPath = path.join(output, 'Wenxia/WenxiaApp.swift');
fs.writeFileSync(appPath, fs.readFileSync(appPath, 'utf8').replace('WindowGroup { Color.white.task {',
  'WindowGroup { Color.white.task {\n        if ProcessInfo.processInfo.environment["WENXIA_DB_KILL_PHASE"] != nil { await DatabaseKillRegression.run(); return }\n        if ProcessInfo.processInfo.environment["WENXIA_SCENE_REENTRY_TEST"] == "1" { await SceneReentryRegression.run(); return }\n        if ProcessInfo.processInfo.environment["WENXIA_STREAMING_INTERACTION_TEST"] == "1" { await StreamingInteractionRegression.run(); return }\n        if ProcessInfo.processInfo.environment["WENXIA_APPLY_COST_TEST"] == "1" { await ApplyCostProbe.runAndWrite(); return }\n        if ProcessInfo.processInfo.environment["WENXIA_TAIL_MEASURE_TEST"] == "1" { await StreamingTailMeasureProbe.runAndWrite(); return }\n        if ProcessInfo.processInfo.environment["WENXIA_SCROLL_JANK_TEST"] == "1" { await RichTextScrollJankProbe.runAndWrite(); return }\n        if ProcessInfo.processInfo.environment["WENXIA_REVEAL_SMOOTHNESS_TEST"] == "1" { await RevealSmoothnessProbe.runAndWrite(); return }\n        if ProcessInfo.processInfo.environment["WENXIA_REASONING_SPREAD_TEST"] == "1" { await ReasoningSpreadProbe.run(); return }\n        if ProcessInfo.processInfo.environment["WENXIA_MARKDOWN_LAYOUT_TEST"] == "1" { await MarkdownLayoutCadenceProbe.runAndWrite(); return }\n        if ProcessInfo.processInfo.environment["WENXIA_APPEARANCE_FADE_TEST"] == "1" { await AppearanceFadeProbe.runAndWrite(); return }\n        if ProcessInfo.processInfo.environment["WENXIA_FRAME_LAG_TEST"] == "1" { await FrameLagProbe.runAndWrite(); return }\n        if ProcessInfo.processInfo.environment["WENXIA_WRAP_MOTION_TEST"] == "1" { await WrapMotionProbe.runAndWrite(); return }\n        if ProcessInfo.processInfo.environment["WENXIA_STREAMING_TEST"] == "1" { await StreamingPipelineRegression.run(); return }'));
fs.writeFileSync(appPath, fs.readFileSync(appPath, 'utf8').replace('WindowGroup { Color.white.task {',
  'WindowGroup { Color.white.task {\n        if ProcessInfo.processInfo.environment["WENXIA_SESSION_SWITCH_PROBE_TEST"] != nil { await SessionSwitchProbeRegression.run(); return }'));
const listPath = path.join(output, 'Wenxia/Views/PreparedConversationList.swift');
fs.writeFileSync(listPath, fs.readFileSync(listPath, 'utf8')
  .replace('PresentationDiagnostics.event("session.presentation.mountTimeout")',
    'SessionSwitchHeightDrainRegression.mountTimeouts += 1\n        PresentationDiagnostics.event("session.presentation.mountTimeout")')
  .replace('final class PreparedMessageCollectionView: UICollectionView {',
    'final class PreparedMessageCollectionView: UICollectionView {\n    override func setContentOffset(_ contentOffset: CGPoint, animated: Bool) {\n        SessionSwitchHeightDrainRegression.offsetWriteCalls += 1\n        super.setContentOffset(contentOffset, animated: animated)\n    }')
  + '\n' + fs.readFileSync(path.join(project, 'tests/SessionSwitchHeightDrainRegression.swift'), 'utf8'));
fs.writeFileSync(appPath, fs.readFileSync(appPath, 'utf8').replace('WindowGroup { Color.white.task {',
  'WindowGroup { Color.white.task {\n        if ProcessInfo.processInfo.environment["WENXIA_HEIGHT_DRAIN_TEST"] == "1" { await SessionSwitchHeightDrainRegression.run(); return }'));
console.log(output);

fs.appendFileSync(path.join(output, 'Wenxia/Services/GeminiAPIClient.swift'), '\n' +
  fs.readFileSync(path.join(project, 'tests/DiagnosticNetworkProbeRegression.swift'), 'utf8'));
fs.writeFileSync(appPath, fs.readFileSync(appPath, 'utf8').replace('WindowGroup { Color.white.task {',
  'WindowGroup { Color.white.task {\n        if ProcessInfo.processInfo.environment["WENXIA_DIAGNOSTIC_SWITCH_TEST"] == "1" { await DiagnosticSwitchRegression.run(); return }'));

// 2026-10-03 只测量的压测探针：合成样本（开发自写，不含用户对话原文）+ 探针本体，仅 WENXIA_RICH_STRESS_PROBE=1 时运行。
const richStressSource = fs.readFileSync(path.join(project, 'tests/Fixtures/richtext-stress-synthetic-1003.md'), 'utf8').replace(/\n$/, '');
fs.appendFileSync(bubblePath, '\nprivate let richStressSyntheticSource = ####"""\n' + richStressSource + '\n"""####\n\n' +
  fs.readFileSync(path.join(project, 'tests/RichStressProbe.swift'), 'utf8'));
fs.writeFileSync(appPath, fs.readFileSync(appPath, 'utf8').replace('WindowGroup { Color.white.task {',
  'WindowGroup { Color.white.task {\n        if ProcessInfo.processInfo.environment["WENXIA_RICH_STRESS_PROBE"] == "1" { await RichStressProbe.run(); return }'));

// 2026-10-05 长思考端到端尺子：合成思考（开发自写，不含用户原文）+ 尺子本体，仅 WENXIA_LONG_REASONING_RULER=1 时运行。
// 只在回归副本里给测高草稿框加一个记录点（谁在量、按多宽量、调用栈抽样），正式 App 不带。
{
  const mirrorAnchor = '            let (mirror, created) = measureMirror(width: width)\n';
  const bubbleSource = fs.readFileSync(bubblePath, 'utf8');
  const occurrences = bubbleSource.split(mirrorAnchor).length - 1;
  if (occurrences !== 2) throw new Error(`measureMirror anchor expected twice, found ${occurrences}`);
  fs.writeFileSync(bubblePath, bubbleSource.split(mirrorAnchor).join(mirrorAnchor +
    '            LongReasoningRuler.noteMirror(coordinator: ObjectIdentifier(self), width: width, created: created)\n') +
    '\n' + fs.readFileSync(path.join(project, 'tests/LongReasoningRuler.swift'), 'utf8'));
  fs.writeFileSync(appPath, fs.readFileSync(appPath, 'utf8').replace('WindowGroup { Color.white.task {',
    'WindowGroup { Color.white.task {\n        if ProcessInfo.processInfo.environment["WENXIA_LONG_REASONING_RULER"] == "1" { await LongReasoningRuler.run(); return }'));
}

// 2026-10-05 公式重叠 A/B：WENXIA_AB_FORMULA_REVERT=1 时，只在回归副本里把块登记的公式写法退回改之前的
// 带定界符原文（math.source），用来确认新回归在旧写法上确实失败。正式 App 和平时的回归副本都不受影响。
if (process.env.WENXIA_AB_FORMULA_REVERT === '1') {
  const bubbleSource = fs.readFileSync(bubblePath, 'utf8');
  const anchors = ['            case .mathBlock(let math): sources.append(math.latex)\n',
                   '                case .math(let math): sources.append(math.latex)\n'];
  let reverted = bubbleSource;
  for (const anchor of anchors) {
    if (reverted.split(anchor).length - 1 !== 1) throw new Error(`formula A/B anchor not found exactly once: ${anchor.trim()}`);
    reverted = reverted.replace(anchor, anchor.replace('math.latex', 'math.source'));
  }
  fs.writeFileSync(bubblePath, reverted);
  console.log('A/B: formulaSources reverted to math.source in this regression copy only');
}

// 2026-10-05 公式重叠：只在回归副本里记下"公式块的高度什么时候、按多高进了缓存"和"图画好后作废了几个块"，
// 端到端回归据此报告改之前/之后的先后顺序（只记录，不改行为）。
{
  const bubbleSource = fs.readFileSync(bubblePath, 'utf8');
  const insertAnchor = '    static func insert(_ size: CGSize, for key: Key, persists: Bool = true) {\n';
  const publishAnchor = '    static func publishFormulaGeometryChange(source: String) {\n';
  const measureAnchor = '        let size = child.sizeThatFits(ProposedViewSize(width: width, height: nil))\n';
  for (const anchor of [insertAnchor, publishAnchor, measureAnchor]) {
    if (bubbleSource.split(anchor).length - 1 !== 1) throw new Error(`formula probe anchor not found exactly once: ${anchor.trim()}`);
  }
  fs.writeFileSync(bubblePath, bubbleSource
    .replace(insertAnchor, insertAnchor + '        FormulaOverlapProbe.note("insert", id: key.id, value: size.height)\n')
    .replace(publishAnchor, publishAnchor + '        FormulaOverlapProbe.note("publish", id: nil, value: Double(source.utf16.count))\n')
    .replace(measureAnchor, measureAnchor + '        FormulaOverlapProbe.note(provisional ? "measure-provisional" : "measure", id: id, value: size.height)\n'));
}

// 2026-10-05 正文越写越卡：只在回归副本里给正文那条路的各层入口加计数（`AnswerPathProbe`，只记录，不改行为），
// 尺子据此算每口每层被重算几次。每个锚点必须恰好出现一次，找不到就报错，免得悄悄漏数。
{
  const listPathForProbe = path.join(output, 'Wenxia/Views/PreparedConversationList.swift');
  const edits = [
    [bubblePath, '        let _ = PresentationDiagnostics.event("MessageBubble.body")\n',
      (a) => a + '        let _ = AnswerPathProbe.note(.bubbleBody)\n'],
    [bubblePath, '        let presentation = parseModel.presentation\n        let _ = preparationRevision\n',
      (a) => '        let _ = AnswerPathProbe.note(.documentBody)\n' + a],
    [bubblePath, '        StableMarkdownPageLayout(ids: page.ids, environment: layoutEnvironment) {\n',
      (a) => '        let _ = AnswerPathProbe.note(.pageBody)\n' + a],
    [bubblePath, '        StableMarkdownBlockLayout(\n            id: item.id, sessionID: sessionID, environment:',
      (a) => '        let _ = AnswerPathProbe.note(.blockBody)\n' + a],
    [bubblePath, '    var body: some View {\n        switch block {\n        case let .heading(level, content):\n',
      (a) => a.replace('        switch block {\n', '        let _ = AnswerPathProbe.note(.markdownBlockBody)\n        switch block {\n')],
    [bubblePath, '        VStack(alignment: .leading, spacing: 9) {\n            ForEach(Array(StreamingMarkdownTail.resumedSegments(text).enumerated()), id: \\.offset) { _, segment in\n',
      (a) => '        let _ = AnswerPathProbe.note(.tailBody)\n' + a],
    [bubblePath, '    private func measure(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache,\n                         placement: Bool) -> CGSize {\n',
      (a) => a + '        AnswerPathProbe.note(placement ? .pagePlaceMeasure : .pageMeasure)\n'],
    [bubblePath, '        let key = MarkdownBlockMeasurementCache.Key(id: id, width: width, environment: environment)\n        // A block whose formula',
      (a) => '        AnswerPathProbe.note(.blockMeasure)\n' + a],
    [bubblePath, '        let placeProbe = SessionSwitchDiagnostics.stamp(sessionID)\n        defer { SessionSwitchDiagnostics.end(.blockPlace, placeProbe) }\n',
      (a) => a + '        AnswerPathProbe.note(.blockPlace)\n'],
    [bubblePath, '        MarkdownBlockMeasurementCache.noteFormulas(id: id, sources: block.formulaSources)\n    }\n}\n',
      (a) => '        AnswerPathProbe.note(.blockCreated)\n' + a],
    [listPathForProbe, '        private func apply() {\n            guard isPresentationActive, let controller,',
      (a) => a.replace('        private func apply() {\n', '        private func apply() {\n            AnswerPathProbe.note(.listApply)\n')],
    // 2026-10-06 封存页：新建宿主、宿主当场量高、页里报回的高度和存的不一样，各记一次。
    [bubblePath, '        let host = UIHostingController(rootView: root(coordinator))\n',
      (a) => '        AnswerPathProbe.note(.sealedHostCreated)\n' + a],
    [bubblePath, '            let height = host.sizeThatFits(in: CGSize(width: width, height: 0)).height\n',
      (a) => '            AnswerPathProbe.noteSealedMeasure(width: width)\n            let probeMeasureStart = CACurrentMediaTime()\n' + a
        + '            AnswerPathProbe.sealedMeasureMS += (CACurrentMediaTime() - probeMeasureStart) * 1000\n'],
    [bubblePath, '    func makeUIViewController(context: Context) -> UIHostingController<SealedMarkdownPageRoot> {\n',
      (a) => a + '        let probeCreateStart = CACurrentMediaTime()\n        defer { AnswerPathProbe.sealedCreateMS += (CACurrentMediaTime() - probeCreateStart) * 1000 }\n'],
    [bubblePath, '        host.rootView = root(coordinator)\n',
      (a) => '        if let old = coordinator.key {\n'
        + '            let o = old.inherited, n = key.inherited\n'
        + '            AnswerPathProbe.noteSealedKeyChange([old.ids != key.ids ? "ids" : nil, old.sessionID != key.sessionID ? "session" : nil,\n'
        + '                old.layoutEnvironment != key.layoutEnvironment ? "layoutEnv" : nil,\n'
        + '                old.materialization != key.materialization ? "materialization" : nil,\n'
        + '                o.theme != n.theme ? "theme" : nil, o.typeSize != n.typeSize ? "typeSize" : nil,\n'
        + '                o.layoutDirection != n.layoutDirection ? "direction" : nil, o.legibility != n.legibility ? "legibility" : nil,\n'
        + '                o.locale != n.locale ? "locale" : nil, o.colorScheme != n.colorScheme ? "colorScheme" : nil,\n'
        + '                o.displayScale != n.displayScale ? "scale:\\(o.displayScale)->\\(n.displayScale)" : nil,\n'
        + '                o.lineSpacing != n.lineSpacing ? "lineSpacing" : nil, o.font != n.font ? "font" : nil,\n'
        + '                o.foregroundColor != n.foregroundColor ? "color" : nil, o.scrollController !== n.scrollController ? "scroll" : nil,\n'
        + '                o.presentationActivity !== n.presentationActivity ? "activity" : nil].compactMap { $0 })\n'
        + '        }\n' + a],
    [bubblePath, '            remember(width: size.width, height: size.height)\n            guard !remeasureScheduled else { return }\n',
      (a) => '            AnswerPathProbe.note(.sealedReport)\n' + a],
  ];
  for (const [file, anchor, replace] of edits) {
    const source = fs.readFileSync(file, 'utf8');
    const occurrences = source.split(anchor).length - 1;
    if (occurrences !== 1) throw new Error(`AnswerPathProbe anchor expected once, found ${occurrences}: ${anchor.slice(0, 80)}`);
    fs.writeFileSync(file, source.replace(anchor, replace(anchor)));
  }
  fs.appendFileSync(bubblePath, '\n' + fs.readFileSync(path.join(project, 'tests/AnswerPathProbe.swift'), 'utf8'));
}

// 2026-10-08 第 24 条"思考10w 输出10w"：只在回归副本里数结束时整篇核对走哪条路（CompletionPathProbe，只记录，不改行为）：
// 前缀对得上只追加最后几块，对不上就整篇换掉（10-02 手机上塌陷的那条）。每个锚点必须恰好出现一次。
{
  const edits = [
    ['            // only blocks that were not already on screen.\n            next.completedBlocks = nil\n',
      (a) => a + '            CompletionPathProbe.prefixMatches += 1\n            CompletionPathProbe.noteCommit()\n'],
    ['            next.replaceChunks([])\n            next.completedBlocks = wholeDocumentBlocks\n',
      (a) => '            CompletionPathProbe.noteMismatch(incremental: presentation.chunks.flatMap(\\.blocks), whole: wholeDocumentBlocks,\n'
        + '                committedCharacters: presentation.committedCharacterCount)\n'
        + a + '            CompletionPathProbe.wholeReplacements += 1\n            CompletionPathProbe.noteCommit()\n'],
  ];
  for (const [anchor, replace] of edits) {
    const source = fs.readFileSync(bubblePath, 'utf8');
    const occurrences = source.split(anchor).length - 1;
    if (occurrences !== 1) throw new Error(`CompletionPathProbe anchor expected once, found ${occurrences}: ${anchor.slice(0, 80)}`);
    fs.writeFileSync(bubblePath, source.replace(anchor, replace(anchor)));
  }
}

// 2026-10-09 第 24 条第 2 项（用户"多监控一下别的问题……又上下跳动 卡顿 不出字啥的……我不介意你多放几个探针"）：
// 只在回归副本里记（只记录，不改行为）：
// - RevealProgressProbe：正文那段逐字显示的模型登记自己（列表问"补完没有"的同一处），每次发布记已显示几个字，
//   每次收到新字记一共收到几个字。测试据此算"有字没显示、显示又一直不动"最长多久（不出字）。
// - ParseCadenceProbe：出字时一共提交了几段解析、未解析的尾巴最多积了多少（UTF-16）、有没有走"积压太多先按纯文字顶上"。
// 每个锚点必须恰好出现一次。
{
  const edits = [
    // 2026-10-10 第 41 条：改成登记函数，可以只登记某一条消息、记下同一条消息换过几次模型。不指定消息时和原来一样。
    ['            rowViewport?.noteReveal(model)\n',
      (a) => '            RevealProgressProbe.registerAnswer(model, messageID: messageID)\n' + a],
    // 同一条消息的思考模型也登记（只有指定了消息时才登记），看离开再回来时思考有没有重建。
    // 2026-10-12 第 38、39 条：思考框在这里多了一步登记（StreamingRevealProgress），锚点跟着改到它前面。
    ['            model.observePresentationActivity(presentationActivity)\n            if let progressMessageID {\n',
      (a) => '            RevealProgressProbe.registerReasoning(model, sourceID: source.sourceID)\n' + a],
    ['            presentation = StreamingRevealPresentation(\n',
      (a) => '            RevealProgressProbe.visible[ObjectIdentifier(self)] = visibleCharacterCount\n'
        + '            RevealProgressProbe.note(self, "publish", target: targetCharacters.count, revealed: visibleCharacterCount, link: displayLink != nil, active: isPresentationActive)\n' + a],
    ['        let timingBaselineCharacterCount = sourceWasReset ? 0 : previousTargetCount\n',
      (a) => '        RevealProgressProbe.target[ObjectIdentifier(self)] = targetCharacterCount\n' + a],
    // 正文模型的事件（查"收到了没显示"那几秒里发生了什么）：收到新字以后、显示时钟开/关、因为聊天不在前台没开成、前台/后台切换、发布。
    ['        if revealedCharacterCount < playableTargetCharacterCount {\n            if isFinishing {\n                nextRevealDeadline = nil\n',
      (a) => '        RevealProgressProbe.note(self, "update", target: targetCharacters.count, revealed: revealedCharacterCount, link: displayLink != nil, active: isPresentationActive)\n' + a],
    ['        isPresentationActive = active\n        if !active {\n',
      (a) => a.replace('        if !active {\n', '        RevealProgressProbe.note(self, active ? "active" : "inactive", target: targetCharacters.count, revealed: revealedCharacterCount, link: displayLink != nil, active: active)\n        if !active {\n')],
    // 2026-10-12 第 38 条：这里多了"正文在等思考"的一行说明和判断，锚点跟着改。
    ['    private func startDisplayLinkIfNeeded() {\n        // 正文在等思考放完（第 38 条）',
      (a) => a.replace('    private func startDisplayLinkIfNeeded() {\n', '    private func startDisplayLinkIfNeeded() {\n        if displayLink == nil { RevealProgressProbe.note(self, isPresentationActive ? "linkStart" : "linkStartBlockedInactive", target: targetCharacters.count, revealed: revealedCharacterCount, link: false, active: isPresentationActive) }\n')],
    // 2026-11-11：第 119 条（11-10）思考块计时器也有一个 stopDisplayLink，锚点多带一行 displayLinkTarget 才只对上正文那个。
    ['    private func stopDisplayLink() {\n        displayLink?.invalidate()\n        displayLink = nil\n        displayLinkTarget = nil\n',
      (a) => a.replace('    private func stopDisplayLink() {\n', '    private func stopDisplayLink() {\n        if displayLink != nil { RevealProgressProbe.note(self, "linkStop", target: targetCharacters.count, revealed: revealedCharacterCount, link: true, active: isPresentationActive) }\n')],
    ['    private func publishIncrementalCommit(\n        blocks: [RichMarkdownBlock],\n        characterCount: Int\n    ) {\n',
      (a) => a + '        ParseCadenceProbe.fragmentCommits += 1\n'],
    ['        PresentationDiagnostics.event(\n            "markdown.pendingTail.fallback",\n',
      (a) => '        ParseCadenceProbe.fallbacks += 1\n' + a],
    ['        receivedCharacterCount = displayedCharacterCount\n        publishPendingPreview()\n        scheduleIncrementalParseIfNeeded()\n',
      (a) => '        ParseCadenceProbe.maxPendingUTF16 = max(ParseCadenceProbe.maxPendingUTF16, pendingSourceUTF16Count)\n' + a],
    // 已显示的字被下一口补全时解析走哪条路（10-09 忽快忽慢那组：整段重解析时卡约 2 秒、半行被当成写完的段落）。
    ['            PresentationDiagnostics.event(\n                "markdown.displayedSourceReplacement.tail",\n',
      (a) => '            ParseCadenceProbe.tailRepairs += 1\n' + a],
    ['            PresentationDiagnostics.event(\n                "markdown.displayedSourceReplacement.deferred",\n',
      (a) => '            ParseCadenceProbe.deferredReplacements += 1\n' + a],
    ['        PresentationDiagnostics.event(\n            "markdown.displayedSourceReplacement.commit",\n',
      (a) => '        ParseCadenceProbe.fullReplacements += 1\n'
        + '        ParseCadenceProbe.fullReplacementLog.append((CACurrentMediaTime(), request.source.utf16.count))\n' + a],
  ];
  for (const [anchor, replace] of edits) {
    const source = fs.readFileSync(bubblePath, 'utf8');
    const occurrences = source.split(anchor).length - 1;
    if (occurrences !== 1) throw new Error(`RevealProgressProbe/ParseCadenceProbe anchor expected once, found ${occurrences}: ${anchor.slice(0, 80)}`);
    fs.writeFileSync(bubblePath, source.replace(anchor, replace(anchor)));
  }
}

// 2026-10-10 第 41 条：常驻行的四个时刻记进 LiveRowProbe（只记录，不改行为）：建、挂进格子、停到一边、收掉（带调用栈）。
{
  const listPath = path.join(output, 'Wenxia/Views/PreparedConversationList.swift');
  const edits = [
    ['        rows[id] = row\n        if sweepTimer == nil {\n',
      (a) => a.replace('        rows[id] = row\n', '        rows[id] = row\n        LiveRowProbe.note("begin", row.id)\n')],
    ['    private static func park(_ row: LiveRow, in window: UIWindow?) {\n',
      (a) => a + '        LiveRowProbe.note("park window \\(window != nil ? 1 : 0)", row.id)\n'],
    ['    static func release(_ row: LiveRow) {\n',
      (a) => a + '        LiveRowProbe.note("release", row.id, stack: true)\n'],
    ['    private func attach(_ live: LiveRow, parent: UIViewController) {\n        guard self.live !== live else { return }\n',
      (a) => a + '        LiveRowProbe.note("attach", live.id)\n'],
  ];
  for (const [anchor, replace] of edits) {
    const source = fs.readFileSync(listPath, 'utf8');
    const occurrences = source.split(anchor).length - 1;
    if (occurrences !== 1) throw new Error(`LiveRowProbe anchor expected once, found ${occurrences}: ${anchor.slice(0, 80)}`);
    fs.writeFileSync(listPath, source.replace(anchor, replace(anchor)));
  }
}

// 2026-10-05 正文越写越卡的对照开关（`AnswerPathAB`）：运行时 WENXIA_AB 打开才生效，不设时行为与正式 App 相同，
// 所以平时的回归也用这份副本。两项修复进 App 之后，开关改成"退回原来的做法"，用同一份编译对照新旧：
// bridgedText 让流式正文退回桥接字符串；inlinePages 让写完的页退回不封存（直接挂在整篇那棵树上）。
{
  const storePath = path.join(output, 'Wenxia/Services/ChatStore.swift');
  // 第 207 条第 3 步（11-16）：表格搬到了 MarkdownTableViews.swift，表格那 5 个开关跟着去那里改；
  // 拆之前的旧源码（A/B 对照的备份）没有这个文件，还在 MessageBubble.swift 里改。
  const tableFile = path.join(output, 'Wenxia/Views/MarkdownTableViews.swift');
  const tablePath = fs.existsSync(tableFile) ? tableFile : bubblePath;
  const edits = [
    [storePath, '        var value = textStorage.copy() as! String\n        value.makeContiguousUTF8()\n        return value\n',
      (a) => a.replace('        value.makeContiguousUTF8()\n', '        if AnswerPathAB.bridgedText { return value }\n        value.makeContiguousUTF8()\n')],
    [bubblePath, '    /// 回归副本里可以关掉，用同一份编译对照"封存 / 不封存"。\n    static let isEnabled = true\n',
      (a) => a.replace('static let isEnabled = true', 'static let isEnabled = !AnswerPathAB.inlinePages')],
    // 2026-10-07 第 24 条查因用过 syncPages（分页和正在写的那段字同一次更新）；10-08 这个做法已进 App，开关删了，
    // 改之前的对照数据见 tests/results/20261007-completion-jump/RESULTS.md §6。
    // 2026-10-10 第 41 条 oldOffscreen：正在写的那一行不常驻、离开聊天照旧跟着暂停（同一份编译对照改前改后）。
    [path.join(output, 'Wenxia/Views/PreparedConversationList.swift'),
      '            if live == nil, ready, id != footerID, messages[path.item].role == .assistant,\n',
      (a) => a.replace('if live == nil, ready,', 'if live == nil, !AnswerPathAB.oldOffscreen, ready,')],
    [path.join(output, 'Wenxia/Views/ChatView.swift'),
      '            || (message.role == .assistant && store.isGeneratingAnswer(message.id))\n',
      (a) => a.replace('|| (message.role', '|| (!AnswerPathAB.oldOffscreen && message.role')],
    // 2026-10-17 第 50 条：quoteHStack 让引用退回竖条和内容并排。
    [bubblePath, '    static let barInBackground = true\n',
      (a) => a.replace('static let barInBackground = true', 'static let barInBackground = !AnswerPathAB.quoteHStack')],
    // 2026-10-18 第 50 条实验：plainTailBlocks 让尾巴里的列表、引用、表格退回纯文本。
    [bubblePath, '    static let richBlocks = true\n',
      (a) => a.replace('static let richBlocks = true', 'static let richBlocks = !AnswerPathAB.plainTailBlocks')],
    // 2026-10-18 第 50 条：codeInText 让代码区退回整块一个 SwiftUI Text。
    [bubblePath, '    static let codeInTextView = true\n',
      (a) => a.replace('static let codeInTextView = true', 'static let codeInTextView = !AnswerPathAB.codeInText')],
    // 2026-10-18 第 50 条：gridTable 让表格退回系统网格。
    [tablePath, '    static let adaptiveLayout = true\n',
      (a) => a.replace('static let adaptiveLayout = true', 'static let adaptiveLayout = !AnswerPathAB.gridTable')],
    // 2026-10-19 第 50 条：noRowMemo 关掉表格量过的行跨视图记忆。
    [tablePath, '    static let crossViewMemo = true\n',
      (a) => a.replace('static let crossViewMemo = true', 'static let crossViewMemo = !AnswerPathAB.noRowMemo')],
    // 2026-10-21 第 50 条：表格进 App 改成 UIKit 画（12 行一块、扔远处图、看大多数折行）；swiftUITable 退回 SwiftUI 表格，
    // uikitOneChunk / uikitChunk8 / 12 / 32 一块几行，uikitNoCap 放开 400 行的小框门槛。10-19～10-21 比列宽规则用过的开关
    // （tableNoMin、tableWrap、tableAdaptive、tableFold、tableMajority 等）对应的做法已删，数据见 tests/实验.md 第 17～29 项。
    [tablePath, '    static let uikitTable = true\n',
      (a) => a.replace('static let uikitTable = true', 'static let uikitTable = !AnswerPathAB.swiftUITable')],
    [tablePath, '    static let uikitTableChunkRows = 12\n',
      (a) => a.replace('static let uikitTableChunkRows = 12', 'static let uikitTableChunkRows = AnswerPathAB.uikitChunkRows ?? 12')],
    [tablePath, '    static let boundedRowLimit = 400\n',
      (a) => a.replace('static let boundedRowLimit = 400', 'static let boundedRowLimit = AnswerPathAB.uikitNoCap ? 100_000 : 400')],
    // 2026-10-21 第 51 条：聊天框左右各 22、头像在正文上面进 App；narrowChat 退回原来的排法。
    [bubblePath, '    static let wideChat = true\n',
      (a) => a.replace('static let wideChat = true', 'static let wideChat = !AnswerPathAB.narrowChat')],
    // 2026-10-21 第 50 条：没写完的尾巴接着上次往下认；fullTailSplit 退回每次从头认。
    [bubblePath, '    static let resumesSplit = true\n',
      (a) => a.replace('static let resumesSplit = true', 'static let resumesSplit = !AnswerPathAB.fullTailSplit')],
  ];
  for (const [file, anchor, replace] of edits) {
    const source = fs.readFileSync(file, 'utf8');
    const occurrences = source.split(anchor).length - 1;
    if (occurrences !== 1) throw new Error(`AnswerPathAB anchor expected once, found ${occurrences}: ${anchor.slice(0, 80)}`);
    fs.writeFileSync(file, source.replace(anchor, replace(anchor)));
  }
  fs.appendFileSync(bubblePath, '\n' + fs.readFileSync(path.join(project, 'tests/AnswerPathAB.swift'), 'utf8'));
}

// 第 146 条（11-02）：发给服务商的请求没同意就不发（ProviderNetwork）。回归副本每次先卸载再装、没点过同意页，
// 开跑前先同意（等于用户点过）；放在最后替换，插在最前面、先于各组测试执行。旧源码（A/B 对照）没有同意页就不加。
if (fs.existsSync(path.join(output, 'Wenxia/Models/AppLegal.swift'))) {
  fs.writeFileSync(appPath, fs.readFileSync(appPath, 'utf8').replace('WindowGroup { Color.white.task {',
    'WindowGroup { Color.white.task {\n        PrivacyConsent.grant()'));
}

// 第 329 条（2.0，SSH）：假 SSH 服务器接到 SSHClient.swift 后面（那里已经 import 了 NIO）；测试私钥当场用 ssh-keygen 生成，
// 用完删掉临时文件夹，私钥不进代码库。旧源码（A/B 对照）没有 SSHClient.swift 就不加。
{
  const sshClientPath = path.join(output, 'Wenxia/Services/SSHClient.swift');
  if (fs.existsSync(sshClientPath)) {
    const os = await import('node:os');
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'wenxia-ssh-keys-'));
    const keys = {};
    try {
      const gen = (file, args) => execFileSync('ssh-keygen', ['-q', '-N', '', '-C', 'wenxia-test', '-f', path.join(dir, file), ...args]);
      gen('ed', ['-t', 'ed25519']);
      gen('ec', ['-t', 'ecdsa', '-b', '256']);
      gen('ec384', ['-t', 'ecdsa', '-b', '384']);
      gen('rsa', ['-t', 'rsa', '-b', '2048']);
      execFileSync('ssh-keygen', ['-q', '-t', 'ed25519', '-N', 'wenxia-test-pass', '-C', 'wenxia-test', '-f', path.join(dir, 'enc')]);
      fs.copyFileSync(path.join(dir, 'ec'), path.join(dir, 'ecpem'));
      execFileSync('ssh-keygen', ['-q', '-p', '-N', '', '-m', 'PEM', '-f', path.join(dir, 'ecpem')]);
      fs.copyFileSync(path.join(dir, 'ec'), path.join(dir, 'ecp8'));
      execFileSync('ssh-keygen', ['-q', '-p', '-N', '', '-m', 'PKCS8', '-f', path.join(dir, 'ecp8')]);
      for (const name of ['ed', 'ec', 'ec384', 'rsa', 'enc', 'ecpem', 'ecp8']) keys[name] = fs.readFileSync(path.join(dir, name), 'utf8');
      for (const name of ['ed', 'ec', 'ec384']) {
        keys[name + '.pub'] = fs.readFileSync(path.join(dir, name + '.pub'), 'utf8').trim();
        keys[name + '.fp'] = execFileSync('ssh-keygen', ['-l', '-E', 'sha256', '-f', path.join(dir, name + '.pub')], { encoding: 'utf8' }).split(' ')[1];
      }
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
    fs.appendFileSync(sshClientPath, '\n' + fs.readFileSync(path.join(project, 'tests/SSHFakeServer.swift'), 'utf8') +
      `\nlet sshTestKeyFixturesBase64 = "${Buffer.from(JSON.stringify(keys)).toString('base64')}"\n`);
  }
}
