import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

// Builds a test-only copy. Production entry point, project and data are untouched.
const project = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const sourceProject = process.env.WENXIA_REGRESSION_BASELINE
  ? path.resolve(process.env.WENXIA_REGRESSION_BASELINE, 'ios开发') : project;
const output = path.resolve(process.argv[2] ?? path.join(project, 'tmp/presentation-regressions'));
if (!output.includes(`${path.sep}tmp${path.sep}`)) throw new Error('Output must be inside tmp');
fs.mkdirSync(output, { recursive: true });
for (const name of ['Wenxia', 'Wenxia.xcodeproj', 'FormulaEngine']) {
  fs.cpSync(path.join(sourceProject, name), path.join(output, name), {
    recursive: true,
    filter: source => !source.split(path.sep).some(part => ['.build', '.swiftpm', 'xcuserdata'].includes(part)),
  });
}
// 2026-11-04 第 171 条：ios发布 的工程是另一个 Bundle ID（`scripts/make-release.py`）；回归副本一律用 local.wenxia.app，
// 跑测试、装模拟器的脚本只认这一个。
{
  const projectFile = path.join(output, 'Wenxia.xcodeproj/project.pbxproj');
  fs.writeFileSync(projectFile, fs.readFileSync(projectFile, 'utf8')
    .replace(/PRODUCT_BUNDLE_IDENTIFIER = [^;]+;/g, 'PRODUCT_BUNDLE_IDENTIFIER = local.wenxia.app;'));
}
const original = fs.readFileSync(path.join(sourceProject, 'Wenxia/Views/MessageBubble.swift'), 'utf8');
const tests = fs.readFileSync(path.join(project, 'tests/CompletedPresentationRegression.swift'), 'utf8');
const boundaryTests = fs.readFileSync(path.join(project, 'tests/StreamingBoundaryRegression.swift'), 'utf8') +
  // 2026-10-09 第 24 条第 2 项：离线切分核对用的合成正文（make-fixtures.py 生成，开发自写）。
  ['streamingRichAuditSource:streaming-rich-audit-1009.md', 'streamingRichHazardSource:streaming-rich-hazards-1009.md']
    .map(entry => entry.split(':')).map(([name, file]) => `\nprivate let ${name} = ####"""\n` +
      fs.readFileSync(path.join(project, 'tests/Fixtures', file), 'utf8').replace(/\n$/, '') + '\n"""####\n').join('');
const scrollTests = fs.readFileSync(path.join(project, 'tests/CompletedScrollRegression.swift'), 'utf8') +
  '\nprivate let screenshotMessageFixture = ###"""\n' +
  fs.readFileSync(path.join(project, 'tests/Fixtures/completed-math-message.md'), 'utf8') + '\n"""###\n';
const persistenceTests = fs.readFileSync(path.join(sourceProject, 'tests/PersistentPresentationRegression.swift'), 'utf8');
const keyboardTestSource = fs.readFileSync(path.join(project, 'tests/KeyboardPresentationRegression.swift'), 'utf8');
const keyboardTests = (sourceProject === project ? keyboardTestSource
  : keyboardTestSource.replace('ChatMessageStack(messages: model.messages)', 'LazyVStack(spacing: 16)')) +
  '\nprivate let keyboardMessageFixture = ###"""\n' +
  fs.readFileSync(path.join(project, 'tests/Fixtures/interrupted-calculus-message.md'), 'utf8') + '\n"""###\n';
fs.writeFileSync(path.join(output, 'Wenxia/Views/MessageBubble.swift'), `${original}\n${boundaryTests}\n${tests}\n${scrollTests}\n${persistenceTests}\n${keyboardTests}`);
// 2026-10-09 第 24 条第 2 项：只在回归副本里给"空行后面那半行还可能是列表编号，先不下结论"那条分支计数，
// 并可退回改之前（StreamingBoundaryProbe.oldRule，测试里切换或 WENXIA_AB=oldListBoundary）。旧源码（基线对照）没有这条分支，不接。
if (sourceProject === project) {
  const bubblePath = path.join(output, 'Wenxia/Views/MessageBubble.swift');
  const anchor = '                        } else if !hasTerminatingNewline,\n                                  mayStillStartListItem(line) {\n';
  const source = fs.readFileSync(bubblePath, 'utf8');
  if (source.split(anchor).length - 1 !== 1) throw new Error('half-marker anchor not found exactly once');
  fs.writeFileSync(bubblePath, source.replace(anchor, anchor.replace('mayStillStartListItem(line) {',
    'mayStillStartListItem(line),\n                                  StreamingBoundaryProbe.holdsHalfMarker() {')));
}
// 2026-10-09 问题清单第 36 条：只在回归副本里数"收拾淡入那一步门槛到了却什么都没发布"的次数（RevealGateProbe.slotsKept，
// 改后这时不清零计数），并可退回改之前（RevealGateProbe.oldRule：门槛一到就清零）。旧源码（基线对照）没有这几行，不接。
if (sourceProject === project) {
  const bubblePath = path.join(output, 'Wenxia/Views/MessageBubble.swift');
  const anchor = '        let published = compactFadingSegments(at: Date().timeIntervalSinceReferenceDate)\n';
  const source = fs.readFileSync(bubblePath, 'utf8');
  if (source.split(anchor).length - 1 !== 1) throw new Error('fade gate anchor not found exactly once');
  fs.writeFileSync(bubblePath, source.replace(anchor,
    '        if RevealGateProbe.oldRule { markPublished() }\n' + anchor + '        if !published { RevealGateProbe.slotsKept += 1 }\n'));
}
// 2026-10-09 问题清单第 37 条：只在回归副本里把"能不能只换正在写的一段"的最后两条换成 TailRepairProbe.accepts：
// 数补全时屏幕又多放了字、照样只换一段的次数，并可退回改之前（显示的字数必须没变）。旧源码没有这两行，不接。
if (sourceProject === project) {
  const bubblePath = path.join(output, 'Wenxia/Views/MessageBubble.swift');
  const anchor = '           displayedCharacterCount >= receivedCharacterCount,\n'
    + '           pendingSourceCharacterCount == receivedCharacterCount - committedCharacterCount {\n';
  const source = fs.readFileSync(bubblePath, 'utf8');
  if (source.split(anchor).length - 1 !== 1) throw new Error('tail repair anchor not found exactly once');
  fs.writeFileSync(bubblePath, source.replace(anchor,
    '           TailRepairProbe.accepts(displayed: displayedCharacterCount, received: receivedCharacterCount,\n'
    + '                                   pending: pendingSourceCharacterCount, committed: committedCharacterCount) {\n'));
}
// 2026-10-09 列表里夹代码块（结束时卡一下）：只在回归副本里给"结束核对后重分页沿用原来每页的起点"那一行计数
// （PageAnchorProbe：沿用了几页、新出了几页），并可退回改之前（PageAnchorProbe.oldRule：贪心重分）。旧源码没有这一行，不接。
if (sourceProject === project) {
  const bubblePath = path.join(output, 'Wenxia/Views/MessageBubble.swift');
  const anchor = '        next.complete(with: reconciledBlocks, keepingStartsOf: presentation.pages)\n';
  const source = fs.readFileSync(bubblePath, 'utf8');
  if (source.split(anchor).length - 1 !== 1) throw new Error('page regroup anchor not found exactly once');
  fs.writeFileSync(bubblePath, source.replace(anchor,
    '        next.complete(with: reconciledBlocks, keepingStartsOf: PageAnchorProbe.oldRule ? [] : presentation.pages)\n'
    + '        PageAnchorProbe.note(before: presentation.pages, after: next.pages)\n'));
}
// 2026-10-08 第 24 条：只在回归副本里数分页时一共过了多少块（PageGroupingProbe，只记录，不改行为），
// 证明追加时只重排最后一页。锚点必须恰好出现一次。
{
  const bubblePath = path.join(output, 'Wenxia/Views/MessageBubble.swift');
  // 10-09 起分页多了"沿用原来每页的起点"那个参数；旧源码（基线对照）还是原来的写法，两种都认。
  const source = fs.readFileSync(bubblePath, 'utf8');
  const anchor = ['    static func pages(_ blocks: [StableMarkdownBlock], keepingStartsOf previous: [Self] = []) -> [Self] {\n',
    '    static func pages(_ blocks: [StableMarkdownBlock]) -> [Self] {\n'].find(a => source.split(a).length - 1 === 1);
  if (!anchor) throw new Error('page grouping anchor not found exactly once');
  fs.writeFileSync(bubblePath, source.replace(anchor, anchor + '        PageGroupingProbe.blocks += blocks.count\n'));
}
if (sourceProject === project) {
  fs.appendFileSync(path.join(output, 'Wenxia/Views/MessageBubble.swift'), '\n' +
    fs.readFileSync(path.join(project, 'tests/CodeSyntaxRegression.swift'), 'utf8') + '\n' +
    fs.readFileSync(path.join(project, 'tests/RichTextHighlightRegression.swift'), 'utf8') +
    '\nprivate let richTextScreenshotFixtures: [String] = [\n' +
    ['screenshot-formulas-0912-1.md', 'screenshot-formulas-0912-3.md'].map(name =>
      '###"""\n' + fs.readFileSync(path.join(project, 'tests/Fixtures', name), 'utf8') + '\n"""###').join(',\n') + '\n]\n');
  fs.appendFileSync(path.join(output, 'Wenxia/Views/MessageBubble.swift'), '\n' +
    fs.readFileSync(path.join(project, 'tests/SessionLoadingRegression.swift'), 'utf8'));
  fs.appendFileSync(path.join(output, 'Wenxia/Views/MessageBubble.swift'), '\n' +
    fs.readFileSync(path.join(project, 'tests/ChemicalTablePolishRegression.swift'), 'utf8') +
    '\nprivate let polishTableSource = ###"""\n' + fs.readFileSync(path.join(project, 'tests/Fixtures/table-polish-original.md'), 'utf8') + '\n"""###\n' +
    '\nprivate let polishChemicalSource = ###"""\n' + fs.readFileSync(path.join(project, 'tests/Fixtures/chemical-polish-original.md'), 'utf8') + '\n"""###\n');
  // 第 207 条（11-16，拆 MessageBubble.swift 之前）：找不到就报错，不再悄悄跳过。
  // 第 207 条第 3 步（11-16）：表格搬到了 MarkdownTableViews.swift，探针跟着插到那里（`PolishGridProbe` 因此不再 private）；
  // 拆之前的旧源码没有这个文件，还插在 MessageBubble.swift。
  const tableFile = path.join(output, 'Wenxia/Views/MarkdownTableViews.swift');
  const polishPath = fs.existsSync(tableFile) ? tableFile : path.join(output, 'Wenxia/Views/MessageBubble.swift');
  const polishAnchor = '    }\n\n    private func cell(\n';
  const polishSource = fs.readFileSync(polishPath, 'utf8');
  if (polishSource.split(polishAnchor).length - 1 !== 1) throw new Error('PolishGridProbe anchor not found exactly once');
  let polishPatched = polishSource.replace(
    polishAnchor, '        .background(PolishGridProbe())\n    }\n\n    private func cell(\n');
  // 第 181 条（11-18）：10-21 第 50 条起表格默认交给 UIKitMarkdownTable 画，上面那个 SwiftUI 网格不出现，探针一次都没挂上，
  // "table geometry is captured"6 条不过、"prepared table contains the actual grid height"6 条拿 0 去比白白通过。
  // UIKit 那条路也挂上（量的是整张表的实际高度）。旧源码没有这条路就不挂。
  const uikitAnchor = 'dynamicTypeSize: dynamicTypeSize, chunkRows: Self.uikitTableChunkRows)\n                    .frame(maxWidth: .infinity)\n';
  const uikitCount = polishPatched.split(uikitAnchor).length - 1;
  if (uikitCount > 1) throw new Error('PolishGridProbe UIKit anchor found more than once');
  fs.writeFileSync(polishPath, uikitCount === 1
    ? polishPatched.replace(uikitAnchor, uikitAnchor + '                    .background(PolishGridProbe())\n')
    : polishPatched);
  // Observe the actual production transition without exposing test hooks in the app.
  const chatPath = path.join(output, 'Wenxia/Views/ChatView.swift');
  let chat = fs.readFileSync(chatPath, 'utf8');
  // 每个记录点必须正好出现一次：找不到时原来的 replace 什么都不做，测试只会等到超时（2026-10-10 第 41 条改准备流程时补）。
  const record = (anchor, replacement) => {
    const occurrences = chat.split(anchor).length - 1;
    if (occurrences !== 1) throw new Error(`SessionLoadingRegression anchor expected once, found ${occurrences}: ${anchor}`);
    chat = chat.replace(anchor, replacement);
  };
  record('if session.messages.isEmpty && session.corruptionRecords.isEmpty {',
    'if session.messages.isEmpty && session.corruptionRecords.isEmpty {\n            SessionLoadingRegression.record("empty", session.id)');
  record('let trace = PresentationDiagnostics.begin("session.presentation.prepare")',
    'SessionLoadingRegression.record("loading", session.id)\n        let trace = PresentationDiagnostics.begin("session.presentation.prepare")');
  record('withTransaction(transaction) { layers.mount(session.id) }',
    'withTransaction(transaction) { layers.mount(session.id) }\n        SessionLoadingRegression.record("mounted", session.id)');
  record('PresentationDiagnostics.event("session.presentation.visible")',
    'SessionLoadingRegression.latestPresentation = layer.presentation\n        SessionLoadingRegression.record("visible", session.id)\n        PresentationDiagnostics.event("session.presentation.visible")');
  fs.writeFileSync(chatPath, chat);
  const archivePath = path.join(output, 'Wenxia/Services/PresentationArchiveStore.swift');
  fs.writeFileSync(archivePath, fs.readFileSync(archivePath, 'utf8').replace('guard !Thread.isMainThread else {',
    'guard !Thread.isMainThread else {\n            MainActor.assumeIsolated { SessionLoadingRegression.mainReadAttempts += 1 }'));
  fs.appendFileSync(path.join(output, 'Wenxia/Views/PreparedConversationList.swift'), '\n' +
    fs.readFileSync(path.join(project, 'tests/FullConversationRegression.swift'), 'utf8'));
}
fs.appendFileSync(path.join(output, 'Wenxia/Views/ChatScrollSupport.swift'), '\n' +
  fs.readFileSync(path.join(project, 'tests/ScrollStabilityRegression.swift'), 'utf8'));
fs.writeFileSync(path.join(output, 'Wenxia/WenxiaApp.swift'), `import SwiftUI
@main struct PresentationRegressionApp: App {
    var body: some Scene { WindowGroup { Color.white.task {
        ${sourceProject === project ? `if ProcessInfo.processInfo.environment["WENXIA_POLISH_TEST"] == "1" {
            await ChemicalTablePolishRegression.run()
        } else if ProcessInfo.processInfo.environment["WENXIA_RICHTEXT_TEST"] == "1" {
            await RichTextHighlightRegression.run()
        } else if ProcessInfo.processInfo.environment["WENXIA_SESSION_LOADING_TEST"] == "1" {
            await SessionLoadingRegression.run()
        } else ` : ''}if ProcessInfo.processInfo.environment["WENXIA_KEYBOARD_TEST"] == "1" {
            await KeyboardPresentationRegression.run()
        } else if let phase = ProcessInfo.processInfo.environment["WENXIA_CACHE_PHASE"] {
            await PersistentPresentationRegression.run(phase: phase)
        } else { await CompletedPresentationRegression.run() }
    } } }
}
`);
const sources = ['Views/MessageBubble.swift', 'Views/RichMarkdownRenderer.swift', 'Views/ChatScrollSupport.swift',
  'Views/MathView.swift', 'Views/ChatView.swift', 'Views/ContentView.swift',
  'Services/OpenAIClient.swift', 'Services/PresentationArchiveStore.swift', 'Services/ChatStore.swift',
  ...(sourceProject === project ? ['Services/CodeSyntaxHighlighter.swift', 'Services/ChatImagePresentationCache.swift',
    'Views/PreparedConversationList.swift', 'Views/MessageBubbleChrome.swift', 'Views/MarkdownInlineRenderer.swift', 'Views/PlainTextBlocks.swift', 'Views/MarkdownTableViews.swift',
    'Views/RichMarkdownASTConverter.swift', 'Views/MathPlaceholderPreprocessor.swift',
    'Services/ChatStore+ToolProcess.swift', 'Services/ChatStore+Cancellation.swift', 'Services/ChatStore+SessionPersistence.swift',
    'Services/DevelopmentDiagnostics.swift', 'Services/GeminiAPIClient.swift', 'Views/SettingsView.swift'] : [])];
const manifest = Object.fromEntries(sources.map(name => [`Wenxia/${name}`,
  crypto.createHash('sha256').update(fs.readFileSync(path.join(sourceProject, 'Wenxia', name))).digest('hex')]));
manifest['Wenxia.xcodeproj/project.pbxproj'] = crypto.createHash('sha256')
  .update(fs.readFileSync(path.join(sourceProject, 'Wenxia.xcodeproj/project.pbxproj'))).digest('hex');
fs.writeFileSync(path.join(output, 'source-manifest.json'), JSON.stringify(manifest, null, 2));
console.log(output);
