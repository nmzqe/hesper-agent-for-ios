import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';

// Run only the isolated regression app produced by prepare-streaming-regressions.mjs.
const [simulator, outputPath, ...requested] = process.argv.slice(2);
if (!simulator || !outputPath) throw new Error('Usage: node run-streaming-regressions.mjs SIMULATOR OUTPUT [SUITE ...]');
const suites = {
  'diagnostics': ['WENXIA_DIAGNOSTIC_SWITCH_TEST', '1', 'diagnostic-switch-results.json'],
  'height-drain': ['WENXIA_HEIGHT_DRAIN_TEST', '1', 'session-switch-height-drain-results.json'],
  'switch-probe': ['WENXIA_SESSION_SWITCH_PROBE_TEST', 'enabled', 'session-switch-probe-results.json'],
  'switch-probe-relaunch': ['WENXIA_SESSION_SWITCH_PROBE_TEST', 'enabled', 'session-switch-probe-results.json'],
  'switch-probe-off': ['WENXIA_SESSION_SWITCH_PROBE_TEST', 'disabled', 'session-switch-probe-results.json'],
  'scene-reentry': ['WENXIA_SCENE_REENTRY_TEST', '1', 'scene-reentry-results.json'],
  pipeline: ['WENXIA_STREAMING_TEST', '1', 'streaming-results.json'],
  interaction: ['WENXIA_STREAMING_INTERACTION_TEST', '1', 'streaming-interaction-results.json'],
  presentation: [null, null, 'presentation-results.json'],
  session: ['WENXIA_SESSION_LOADING_TEST', '1', 'session-loading-results.json'],
  richtext: ['WENXIA_RICHTEXT_TEST', '1', 'richtext-highlighting-results.json'],
  polish: ['WENXIA_POLISH_TEST', '1', 'polish-results.json'],
  'cache-write': ['WENXIA_CACHE_PHASE', 'write', 'persistent-write-results.json'],
  'cache-read': ['WENXIA_CACHE_PHASE', 'read', 'persistent-read-results.json'],
  'tail-measure': ['WENXIA_TAIL_MEASURE_TEST', '1', 'streaming-tail-measure.json'],
  'scroll-jank': ['WENXIA_SCROLL_JANK_TEST', '1', 'rich-text-scroll-jank.json'],
  'apply-cost': ['WENXIA_APPLY_COST_TEST', '1', 'apply-cost.json'],
  'reveal-smoothness': ['WENXIA_REVEAL_SMOOTHNESS_TEST', '1', 'reveal-smoothness.json'],
  'reasoning-spread': ['WENXIA_REASONING_SPREAD_TEST', '1', 'reasoning-spread.json'],
  'markdown-layout': ['WENXIA_MARKDOWN_LAYOUT_TEST', '1', 'markdown-layout-cadence.json'],
  'appearance-fade': ['WENXIA_APPEARANCE_FADE_TEST', '1', 'appearance-fade.json'],
  'frame-lag': ['WENXIA_FRAME_LAG_TEST', '1', 'frame-lag.json'],
  'wrap-motion': ['WENXIA_WRAP_MOTION_TEST', '1', 'wrap-motion.json'],
};
const selected = requested.length ? requested : Object.keys(suites);
if (selected.some(name => !suites[name])) throw new Error('Unknown suite');
const output = path.resolve(outputPath);
fs.mkdirSync(output, { recursive: true });
const container = execFileSync('xcrun', ['simctl', 'get_app_container', simulator, 'local.wenxia.app', 'data'],
  { encoding: 'utf8' }).trim();
const documents = path.join(container, 'Documents');
if (selected.includes('session') && !['hno3-conversation.json', 'image-25.jpeg', 'image-33.png', 'image-41.png']
  .every(name => fs.existsSync(path.join(documents, name)))) {
  throw new Error('Session suite needs the HNO3 fixture and three images in simulator Documents');
}
const baseEnvironment = Object.fromEntries(Object.entries(process.env)
  .filter(([key]) => !key.startsWith('SIMCTL_CHILD_WENXIA_')));
const results = [];
for (const name of selected) {
  const [flag, value, filename] = suites[name];
  const started = Date.now();
  const env = { ...baseEnvironment, ...(flag ? { [`SIMCTL_CHILD_${flag}`]: value } : {}) };
  // Counter assertions explicitly opt in. A relaunch suite deliberately supplies no probe flags.
  if (name !== 'switch-probe-relaunch') {
    env.SIMCTL_CHILD_WENXIA_DIAGNOSTIC_PROBES = name === 'diagnostics' || name === 'switch-probe-off'
      ? '' : 'listLayout,scrollGeometry,markdownLayout,streaming';
  }
  // 2026-10-05 运行时对照开关（tests/AnswerPathAB.swift），例如 WENXIA_AB=inlinePages 让写完的页退回不封存，
  // 用同一份编译跑两遍、逐像素比截图。不设就和平时一样。
  if (process.env.WENXIA_AB) env.SIMCTL_CHILD_WENXIA_AB = process.env.WENXIA_AB;
  // 第 233 条（2026-11-18）：interaction 只跑某几个小组或块（见 tests/测试分组.md），不设就跑全套。
  if (name === 'interaction' && process.env.WENXIA_INTERACTION_ONLY) {
    env.SIMCTL_CHILD_WENXIA_INTERACTION_ONLY = process.env.WENXIA_INTERACTION_ONLY;
  }
  if (name === 'switch-probe-off') env.SIMCTL_CHILD_WENXIA_SESSION_SWITCH_PROBE = '0';
  if (name === 'switch-probe') env.SIMCTL_CHILD_WENXIA_SESSION_SWITCH_PROBE = '1';
  if (name === 'height-drain') {
    env.SIMCTL_CHILD_WENXIA_SESSION_SWITCH_PROBE = '1';
    env.SIMCTL_CHILD_WENXIA_SESSION_SWITCH_PROBE_TEST = 'enabled';
  }
  execFileSync('xcrun', ['simctl', 'launch', '--terminate-running-process', simulator, 'local.wenxia.app'],
    { env, stdio: 'pipe' });
  const resultPath = path.join(documents, filename);
  // 采样类探针（frame-lag 六场景）在提交滤波落地后每帧都走同帧贴底，模拟器上
  // 单场景要多做一倍布局，120s 已经不够；上限改成可用环境变量覆盖。
  // 2026-10-22：interaction 整组在 iOS 26.2 模拟器上已到 300 秒（浏览器、重试、小部件量尺寸都在等真渲染），默认上限放到 600 秒。
  // 2026-10-27：加了 imageCache、svgBox 以后这组在 iOS 27 上要 603 秒，第一次整组跑就超时了，放到 900 秒。
  // 2026-11-04：加了 widgetGap、answerEndGap 以后这组跑到第 1084 项时到了 900 秒（没有失败项），放到 1500 秒。
  const timeoutMS = Number(process.env.WENXIA_SUITE_TIMEOUT_MS ?? 1_500_000);
  while (!fs.existsSync(resultPath) || fs.statSync(resultPath).mtimeMs < started) {
    if (Date.now() - started > timeoutMS) {
      throw new Error(`${name} did not produce a fresh result within ${timeoutMS / 1000} seconds`);
    }
    await new Promise(resolve => setTimeout(resolve, 250));
  }
  const result = JSON.parse(fs.readFileSync(resultPath, 'utf8'));
  for (const file of fs.readdirSync(documents)) {
    const source = path.join(documents, file);
    if (/\.(json|png)$/.test(file) && fs.statSync(source).isFile() && fs.statSync(source).mtimeMs >= started) {
      fs.copyFileSync(source, path.join(output, file));
    }
  }
  const summary = { suite: name, passed: result.passed ?? result.samples?.length ?? 0, failed: result.failed ?? 0,
    startedAt: new Date(started).toISOString(), durationMS: Date.now() - started };
  results.push(summary);
  fs.writeFileSync(path.join(output, 'run-results.json'), JSON.stringify(results, null, 2) + '\n');
  console.log(JSON.stringify(summary));
  if (result.failed !== 0) {
    console.error(JSON.stringify(result.checks?.filter(check => !check.passed), null, 2));
    process.exitCode = 1;
  }
}
