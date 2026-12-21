// 2026-10-21（问题清单第 52 条①）：让模型调用一段 JavaScript，在手机自带的网页引擎（WKWebView）里隔离运行，把结果交回模型。
// 原型见 调研/JS工具原型-20261021/prototype/JavaScriptSandbox.swift（模拟器 37/37 项核对），这里是搬进主工程的正式版。
//
// 隔离做法（都是系统自带能力，没有第三方库）：
// - 单独进程：WKWebView 的网页内容跑在系统另开的 WebContent 进程里，死循环、吃内存都不会拖垮 App 本身。
// - 断网：内容规则（WKContentRuleList）拦截全部请求，只放行 data: / blob: / about:；页面本身用 loadHTMLString(baseURL: nil)，没有来源；
//   再加一层 CSP（connect-src 'none'）兜底。页面里任何导航一律不放行。
// - 不留数据：nonPersistent 数据仓，cookie / localStorage 不落盘（localStorage 在无来源页面上本来就不可用）。
//   第 74 条（10-23 用户："我建议记住交互 这个比较重要 不能重开就没了"）：页面里的 localStorage 换成 App 自己的一份（bootstrapScript 末尾），
//   只在聊天里的活小部件上真存：每个小部件一份，存在它的记录旁边（JSWidgetStore），下次打开先放回去。工具自己跑的页面里是空的、不存。
// - 限时：超时（或用户点停止）就把整个网页视图拆掉（WebContent 进程随之结束），返回 timeout / cancelled。
// - 结果：代码里 return 的值（经 JSON 化，BigInt/Map/Set/Date/DOM 节点都转成能读的样子）、console 输出、错误。
// - 画面：display 为 static / interactive 时，页面先按 width/height 建，代码跑完后等页面渲染稳定（字体、图片加载完，内容大小连续几次不变，
//   最多再等 2.5 秒），再按实际内容大小定页面大小（宁大勿小，最大 1024；10-22 用户："根据实际渲染的来搞 出图可以等他一下"，
//   真机上模型报的高度比内容矮、底下的按钮被切掉），改了大小再等一次稳定，然后截一张图（takeSnapshot）。量出来的大小存进小部件记录，
//   卡片一出来就是这个大小、以后不变；补另一种深浅色的截图按记录里的大小（fixedSize），不再量。
//
// 已知边界（原型核实）：页面没有来源（origin null），所以 crypto.subtle / crypto.randomUUID 不可用、isSecureContext 为 false；
// WKProcessPool 自 iOS 15 起无作用，多个 WKWebView 可能共用一个 WebContent 进程，拆视图只结束这一页的脚本，不保证单独结束进程。

import Foundation
import WebKit
import UIKit

@MainActor
final class JavaScriptSandbox: NSObject {
    enum Display: String, Sendable {
        case none
        case `static`
        case interactive
    }

    struct RunRequest {
        var code: String
        /// 小部件存过的 localStorage（第 74 条）：补另一种深浅色的截图时放回去，截出来的是用户操作过的样子。
        var savedState: [String: String] = [:]
        var html: String = ""
        var timeout: TimeInterval = 5
        var display: Display = .none
        var width: CGFloat = 320
        var height: CGFloat = 200
        /// 多次调用之间保留变量（同一个页面不重建）。只对 display == .none 且没给 html 的调用有效。
        var keepContext: Bool = false
        var darkMode: Bool = false
        /// 要注入的内置库（`JSLibraryCatalog.all` 里的名字），页面建好时先于用户代码加载。
        var libraries: [String] = []
        /// 按给的 width/height 截图、不量内容（给已存的小部件补另一种深浅色的截图用，大小要和记录一致）。
        var fixedSize: Bool = false
        /// 第 270 条：AI 写了 height，就按它写的高度，不按内容加高或收（宽度照旧量）。
        var fixedHeight: Bool = false
        /// process_files（第 81 条）：页面里有 wx.files，能读 `inputFiles`（名字 → 内容）、写 `outputFileNames` 里的名字；
        /// 不保留变量，时限上限按 `maxFileTimeout`。
        var filesEnabled: Bool = false
        var inputFiles: [String: Data] = [:]
        var outputFileNames: [String] = []
        /// 第 265 条：出画面的页面查一遍能不能录成视频（自己会动、不能操作），结果在 `RunResult.video`。
        var videoProbe: Bool = false
    }

    struct RunResult {
        var ok: Bool
        var errorCode: String?
        var error: String?
        /// return 的值，JSON 文本。第 108 条起不在这里按给模型的 1 万字截，只按档案的防爆上限（`archiveCharacters`）截；
        /// `valueTruncated` / `logsTruncated` 是"超过防爆上限、后面的没收"。给模型的那份由 `JSToolExecutor.fillOutput` 截。
        var valueJSON: String?
        var valueTruncated = false
        var logs: [String]
        var logsTruncated = false
        var durationMS: Int
        var snapshot: UIImage?
        var snapshotError: String?
        /// 实际用的页面大小（display 不为 none 时有；按实际内容调整过）。
        var pageSize: CGSize?
        /// 画好以后自查出的问题（第 78 条④；出画面且跑成功时有，空 = 没发现问题）。
        var selfCheck: [String]?
        /// 文件运行写出的文件（名字 → 内容）；跑失败的没有。
        var outputFiles: [String: Data] = [:]
        /// 第 96 条：各段用了多少毫秒（load 加载页面、run 跑代码，出画面的再有 layout 缩放量大小、check 自查、snapshot 截图）。
        /// 只有 load、run 算在 timeout 里。加载失败、超时、停止的没有。
        var timing: [String: Int]?
        /// 第 265 条：能不能录成视频（`videoProbe` 且跑成功、出画面时有）。
        var video: WidgetVideo.Probe?
    }

    // 上限：给模型的结果最多 1 万字（第 54 条，10-22 用户定；打印和结果合起来也不超过 1 万，见 JSToolExecutor）；
    // 给模型的 console 最多 100 行、8 千字；时限最多 60 秒（第 97 条，原来 20 秒）；页面最大 1024×1024。
    // 第 108 条：这几个是给模型那份的上限（`JSToolExecutor.fillOutput` 按它截、留开头结尾）；沙盒自己收到 `archiveCharacters`。
    nonisolated static let maxValueCharacters = 10_000
    nonisolated static let maxLogLines = 100
    nonisolated static let maxLogCharacters = 8_000
    /// 第 108 条（10-30 用户："全量上下文 必须得全"）：结果、打印各自最多收这么多字，完整进档案；只防死循环打印把手机撑爆。
    nonisolated static let archiveCharacters = 1_000_000
    static let defaultTimeout: TimeInterval = 5
    /// 第 97 条：原来 20 秒，和处理文件一样放到 60 秒（默认还是 5 秒，用户随时能停）。
    static let maxTimeout: TimeInterval = 60
    /// process_files 处理大表格、合并 PDF 要久一些（第 81 条）。
    nonisolated static let maxFileTimeout: TimeInterval = 60
    static let minWidth: CGFloat = 64
    static let minHeight: CGFloat = 48
    static let maxWidth: CGFloat = 1_024
    static let maxHeight: CGFloat = 1_024

    private static var librarySourceCache: [String: String] = [:]

    /// 读 App 包里的库文件（读一次留在内存）；没有这个库或文件缺失返回 nil。
    /// 带 wasm 的（sql.js，第 83 条）：wasm 以 base64 接在后面，`initSqlJs()` 不给参数就用它（页面不联网，取不到外面的文件）。
    static func librarySource(_ name: String) -> String? {
        if let cached = librarySourceCache[name] { return cached }
        guard let library = JSLibraryCatalog.library(named: name),
              let url = Bundle.main.url(forResource: library.file, withExtension: nil, subdirectory: "JSLibraries"),
              var source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        if let wasm = library.wasm {
            guard let wasmURL = Bundle.main.url(forResource: wasm, withExtension: nil, subdirectory: "JSLibraries"),
                  let bytes = try? Data(contentsOf: wasmURL) else { return nil }
            source += """

            ;(() => {
              const load = window.\(library.global);
              const encoded = "\(bytes.base64EncodedString())";
              let binary = null;
              window.\(library.global) = (config) => {
                if (!binary) {
                  const raw = atob(encoded);
                  binary = new Uint8Array(raw.length);
                  for (let i = 0; i < raw.length; i++) binary[i] = raw.charCodeAt(i);
                }
                return load(Object.assign({ wasmBinary: binary }, config || {}));
              };
            })();
            """
        }
        librarySourceCache[name] = source
        return source
    }

    private static var blockAllRules: WKContentRuleList?
    private static var rulesCompileError: String?

    /// 保留着的页面（keepContext 用）。
    private var retainedWebView: WKWebView?
    private var retainedHandler: MessageHandler?
    private var retainedLibraries: [String] = []

    static func clampedSize(width: CGFloat, height: CGFloat) -> CGSize {
        CGSize(width: min(max(minWidth, width), maxWidth), height: min(max(minHeight, height), maxHeight))
    }

    /// 截图一共最多等这么久（第 183 条，11-14 用户定 20 秒）。
    static let snapshotTimeout: TimeInterval = 20
    static let snapshotTimeoutMessage = "截图 20 秒没出来，这次没有截图；self_check 照常做了。"
    static let backgroundSnapshotMessage = "App 在后台，系统不画画面，这次没截到图；self_check 照常做了。先按自查和日志判断，别为了看图反复重画；卡片的图等用户回到 App 时补上。"

    /// 后台直接截出来的图是不是一片纯色（空白）：缩成 24×24 看每个像素和左上角差多少，都差不到 3 就算空白。
    static func isBlank(_ image: UIImage) -> Bool {
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let cgImage = image.cgImage,
                  let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return true }
        let first = Array(pixels[0..<4])
        for index in stride(from: 0, to: pixels.count, by: 4) {
            for channel in 0..<4 where abs(Int(pixels[index + channel]) - Int(first[channel])) >= 3 {
                return false
            }
        }
        return true
    }

    /// 代码跑完后最多再等这么久让页面稳定；改过大小后再等的上限。
    static let settleBudget: TimeInterval = 2.5
    static let resettleBudget: TimeInterval = 1.0
    /// 内容比声明的小这么多以上才收（小一点点不动，免得把撑满型页面量错）。
    static let shrinkSlack: CGFloat = 40

    /// 声明的大小和量出来的内容大小 → 页面大小：内容更大就放大（宁大勿小）；明显更小才收一点；都夹在 64～1024。
    static func pageSize(declared: CGSize, measured: CGSize) -> CGSize {
        func pick(_ declared: CGFloat, _ measured: CGFloat) -> CGFloat {
            guard measured > 0 else { return declared }
            if measured > declared + 0.5 { return measured.rounded(.up) }
            if measured < declared - shrinkSlack { return measured.rounded(.up) }
            return declared
        }
        return clampedSize(width: pick(declared.width, measured.width), height: pick(declared.height, measured.height))
    }

    /// 聊天里小部件卡片能用的宽度（第 78 条⑤，10-24 用户："先修一下这个svg不能自适应的问题"）：回答左右各留 22、卡片再缩进 8。
    /// 原来写死 340：宽屏手机用不满，窄屏手机放不下。工具出画面时页面按这个宽度建，卡片最宽也是它。
    ///
    /// 第 296 条（11-29 做 iPad 截图时发现小窗右边被切；用户："既然都是实际测量 那为什么还有这个裁剪的问题"、"行"）：
    /// 原来按"整个窗口宽 − 52"算。iPhone 竖屏窗口就是聊天区，碰巧放得下；iPad 回答正文最宽 760、左栏开着时聊天区更窄，
    /// 卡片按窗口算（1032 − 52 = 980）比正文宽，右边被切。改成按聊天区实际宽度（`ChatView` 量到的消息列表宽，记在 `measuredChatWidth`）：
    /// 卡片最宽 = 回答正文宽（`MessageBubble.assistantBodyWidth`，和文字排版同一个式子）− 8。
    /// iPhone 竖屏和原来一样（390 → 338、402 → 350、430 → 378、440 → 388）；还没量到时照旧按窗口宽。
    static let chatCardIndent: CGFloat = 8
    /// 第 296 条：聊天区实际宽度（`ChatView` 的 `onGeometryChange` 写进来）；0 = 还没量到。
    static var measuredChatWidth: CGFloat = 0

    static func chatCardWidth(chatWidth: CGFloat? = nil) -> CGFloat {
        let chat = chatWidth ?? (measuredChatWidth > 0 ? measuredChatWidth : hostWindow()?.bounds.width ?? 390)
        let body = MessageBubble.assistantBodyWidth(rowWidth: chat - MessageBubble.rowSideMargin * 2, showsAvatar: false)
        return max(minWidth, (body - chatCardIndent).rounded(.down))
    }

    /// 被压窄的 SVG 等比缩小（第 78 条⑤）：页面样式里 SVG 最宽是 100%，可模型常写 width="600" height="400"、不写 viewBox——
    /// 宽被压到卡片宽以后图不缩、右边被切；有 viewBox 的会缩，但高度还是 400，上下留白。这里只动"被压窄了"的最外层 SVG：
    /// 宽高是数字的补上 viewBox，高度改成跟着宽走。工具跑完代码后、量大小之前做一次；聊天里活的小部件代码跑完也做一次。
    static let fitScript = #"""
    let fixed = 0;
    const numeric = /^\s*[\d.]+(px)?\s*$/;
    for (const svg of document.querySelectorAll('body svg')) {
      if (svg.ownerSVGElement) continue;
      const wText = svg.getAttribute('width') || '', hText = svg.getAttribute('height') || '';
      if (!numeric.test(wText) || !numeric.test(hText)) continue;
      const w = parseFloat(wText), h = parseFloat(hText);
      if (!(w > 0) || !(h > 0) || svg.getBoundingClientRect().width >= w - 1) continue;
      if (!svg.getAttribute('viewBox')) svg.setAttribute('viewBox', '0 0 ' + w + ' ' + h);
      svg.style.height = 'auto';
      fixed++;
    }
    return fixed;
    """#

    /// 画好以后的自查（第 78 条④，用户："4两个都做如果能看图两个都给 不能就给一个"）：模型看不到画面时靠这个知道哪里不对。
    /// 只报能确定的：内容比画面宽、元素出了画面、文字被框裁掉、按钮的字折成两行、字小于 10 像素、画布像素不够会发虚。最多 8 条。
    ///
    /// 第 96 条（10-27，DeepSeek 用完的反馈，用户："简单 可靠就行"）：
    /// - 画面大小用 App 最后定下的页面大小（`pageWidth`/`pageHeight`，截图也按它截），不读 `innerWidth/innerHeight`：
    ///   刚改过大小时网页里可能还是旧的（DS 报过"底在 378，画面高 370"，最后卡片是 378；原因没查实）。
    /// - `<defs>`、`<symbol>`、渐变、遮罩这类只当模板、不直接画的不量（按自己的坐标量出来总在画面外）。
    /// - SVG 里面的东西不按整页报出界：出了 SVG 自己的框就被 SVG 裁掉，不会出页面；SVG 本身出界照报。
    ///   SVG 里的字按实际显示的大小算（viewBox 缩放过），原来按写的字号算，缩小显示的报不出、放大显示的会误报。
    /// - 出界时带上该填的数。
    static let selfCheckScript = #"""
    const W = pageWidth, H = pageHeight, maxH = maxHeight, out = [];
    const templates = new Set(['defs', 'symbol', 'clippath', 'mask', 'marker', 'pattern', 'lineargradient', 'radialgradient', 'filter', 'title', 'desc', 'metadata', 'style', 'script']);
    const owningSVG = (el) => el.parentElement ? el.parentElement.closest('svg') : null;
    const inTemplate = (el, svg) => {
      for (let p = el; p && p !== svg; p = p.parentElement) if (templates.has(p.localName.toLowerCase())) return true;
      return false;
    };
    const name = (el) => {
      let s = el.tagName.toLowerCase();
      if (el.id) s += '#' + el.id; else if (el.classList && el.classList.length) s += '.' + el.classList[0];
      const t = (el.textContent || '').trim().replace(/\s+/g, ' ').slice(0, 12);
      return t ? s + '“' + t + '”' : s;
    };
    const sw = document.documentElement.scrollWidth;
    if (sw > W + 1) out.push('页面内容宽 ' + sw + '，比画面宽 ' + W + ' 多 ' + (sw - W) + ' 像素，右边会被切掉');
    const all = document.querySelectorAll('body *');
    for (let i = 0; i < Math.min(all.length, 3000) && out.length < 8; i++) {
      const el = all[i], svg = owningSVG(el);
      if (svg && inTemplate(el, svg)) continue;
      const cs = getComputedStyle(el);
      if (cs.display === 'none' || cs.visibility === 'hidden' || cs.opacity === '0') continue;
      const r = el.getBoundingClientRect();
      if (r.width < 1 || r.height < 1) continue;
      if (!svg && (r.right > W + 2 || r.left < -2)) {
        const over = Math.ceil(Math.max(r.right - W, -r.left));
        out.push(name(el) + ' 超出画面左右（' + Math.round(r.left) + '～' + Math.round(r.right) + '，画面宽 ' + W + '），要往里收 ' + over + ' 像素，宽度别写死，用百分比');
        continue;
      }
      if (!svg && r.bottom > H + 2) {
        const need = Math.ceil(r.bottom);
        out.push(name(el) + ' 超出画面下边（底在 ' + Math.round(r.bottom) + '，画面高 ' + H + '），'
          + (need <= maxH ? '要放下 height 至少填 ' + need : '页面最高 ' + maxH + '，得把内容缩短 ' + (need - maxH) + ' 像素'));
        continue;
      }
      const tag = el.tagName;
      const clips = cs.overflowX === 'hidden' || cs.overflowY === 'hidden' || cs.overflowX === 'clip' || cs.overflowY === 'clip';
      if (!svg && clips && tag !== 'CANVAS' && tag !== 'svg' && el.clientWidth > 0
          && (el.scrollWidth > el.clientWidth + 2 || el.scrollHeight > el.clientHeight + 2)) {
        out.push(name(el) + ' 里的内容被裁掉了（内容 ' + el.scrollWidth + '×' + el.scrollHeight + '，框 ' + el.clientWidth + '×' + el.clientHeight + '）');
        continue;
      }
      if (tag === 'BUTTON' || el.getAttribute('role') === 'button') {
        const line = parseFloat(cs.lineHeight) || parseFloat(cs.fontSize) * 1.25;
        const inner = el.clientHeight - parseFloat(cs.paddingTop) - parseFloat(cs.paddingBottom);
        if ((el.textContent || '').trim() && inner > line * 1.6) { out.push('按钮' + name(el) + ' 的字折成了两行'); continue; }
      }
      let size = parseFloat(cs.fontSize);
      if (svg && el.getScreenCTM) {
        const m = el.getScreenCTM();
        if (m) size = Math.round(size * Math.hypot(m.a, m.b) * 10) / 10;
      }
      if (size < 10 && Array.from(el.childNodes).some((n) => n.nodeType === 3 && n.textContent.trim())) {
        out.push(name(el) + ' 的字只有 ' + size + ' 像素，手机上看不清'); continue;
      }
      if (tag === 'CANVAS' && el.width < r.width * Math.min(window.devicePixelRatio || 1, 2) * 0.75) {
        out.push('画布' + name(el) + ' 只有 ' + el.width + '×' + el.height + ' 像素，显示成 ' + Math.round(r.width) + '×' + Math.round(r.height) + '，会发虚（像素宽至少给显示宽的 2 倍）');
      }
    }
    return out;
    """#

    /// 马上量一次页面内容大小（CSS 像素）：取 body 的滚动大小和所有元素外框的并集（绝对定位、canvas 都算进去），
    /// 元素被带 overflow 的祖先裁掉的部分、藏起来的（display: none）不算。只在 body 里量，最多看 3000 个元素。返回 [宽, 高]。
    /// 工具出画面时（`measureScript`）和聊天里活的卡片（`sizeWatchScript`，第 270 条）用这同一份。
    static let measureNowFunction = #"""
    const __wxMeasureNow = () => {
      const body = document.body;
      if (!body) return [0, 0];
      let w = body.scrollWidth, h = body.scrollHeight;
      const sx = window.scrollX || 0, sy = window.scrollY || 0;
      const clipOf = (el) => {
        let right = Infinity, bottom = Infinity;
        for (let p = el.parentElement; p && p !== body; p = p.parentElement) {
          const cs = getComputedStyle(p);
          if (cs.overflowX !== 'visible' || cs.overflowY !== 'visible') {
            const r = p.getBoundingClientRect();
            if (cs.overflowX !== 'visible') right = Math.min(right, r.right);
            if (cs.overflowY !== 'visible') bottom = Math.min(bottom, r.bottom);
          }
        }
        return [right, bottom];
      };
      const all = body.querySelectorAll('*');
      const n = Math.min(all.length, 3000);
      for (let i = 0; i < n; i++) {
        const el = all[i];
        const cs = getComputedStyle(el);
        if (cs.display === 'none' || cs.visibility === 'hidden' || cs.position === 'fixed') continue;
        const r = el.getBoundingClientRect();
        if (r.width === 0 && r.height === 0) continue;
        const [cr, cb] = clipOf(el);
        w = Math.max(w, Math.ceil(Math.min(r.right, cr) + sx));
        h = Math.max(h, Math.ceil(Math.min(r.bottom, cb) + sy));
      }
      return [w, h];
    };
    """#

    /// 量页面内容大小：先等字体、图片加载完、再等两帧，再用 `measureNowFunction` 量。返回 [宽, 高]。
    static let measureScript = #"""
    try {
      const pending = Array.from(document.images).filter((i) => !i.complete);
      if (pending.length) {
        await Promise.race([
          Promise.all(pending.map((i) => new Promise((r) => { i.addEventListener('load', r, { once: true }); i.addEventListener('error', r, { once: true }); }))),
          new Promise((r) => setTimeout(r, 1000))
        ]);
      }
      if (document.fonts && document.fonts.ready) { await Promise.race([document.fonts.ready, new Promise((r) => setTimeout(r, 1000))]); }
    } catch (e) {}
    // 第 322 条（12-10 用户："有的时候ai仍然画的图高度不好"）：App 在后台时系统不画画面，这两帧不来，原来干等到 3 秒超时、
    // 量不到，高度停在默认的 200、内容下半截被切（自查不等帧，量得到）。最多等 0.3 秒，等不到就直接量——量位置不用等画面。
    await Promise.race([new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))), new Promise((r) => setTimeout(r, 300))]);
    """# + measureNowFunction + "return __wxMeasureNow();"

    /// 第 270 条：聊天里活的卡片，内容长高了（切到更高的页签、点开了什么）报给 App（`wxSize`，[宽, 高]），App 把卡片加高。
    /// 只在 body 大小变了（ResizeObserver）、页面加载完、点完一下（pointerup）之后量，不跟着每一帧的动画量；同样的高度不重复报。
    static let sizeWatchScript = #"""
    (() => {
    """# + measureNowFunction + #"""
      let last = -1, timer = 0;
      const report = () => {
        timer = 0;
        let size;
        try { size = __wxMeasureNow(); } catch (e) { return; }
        if (Math.abs(size[1] - last) < 1) return;
        last = size[1];
        try { window.webkit.messageHandlers.wxSize.postMessage(size); } catch (e) {}
      };
      const soon = (ms) => { if (!timer) timer = setTimeout(() => requestAnimationFrame(report), ms); };
      const start = () => {
        try { new ResizeObserver(() => soon(120)).observe(document.body); } catch (e) {}
        soon(0);
      };
      if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start); else start();
      window.addEventListener('load', () => soon(0));
      window.addEventListener('pointerup', () => soon(250), true);
    })();
    """#

    // MARK: - 页面模板

    /// 注入到每个页面最前面的脚本：抓 console、未捕获错误，提供 wx.* 小工具，和把返回值 JSON 化。
    static let bootstrapScript = #"""
    (function () {
      const post = (type, payload) => { try { window.webkit.messageHandlers.wx.postMessage({ type, payload }); } catch (e) {} };
      const fmt = (args) => args.map((x) => {
        try {
          if (typeof x === 'string') return x;
          if (x instanceof Error) return (x.name || 'Error') + ': ' + x.message;
          return JSON.stringify(x, (k, v) => typeof v === 'bigint' ? v.toString() + 'n' : v);
        } catch (e) { return String(x); }
      }).join(' ');
      for (const level of ['log', 'info', 'warn', 'error', 'debug']) {
        const original = console[level];
        console[level] = (...args) => { post('log', { level, text: fmt(args) }); try { original.apply(console, args); } catch (e) {} };
      }
      window.addEventListener('error', (e) => post('log', { level: 'error', text: 'Uncaught: ' + (e.message || String(e)) }));
      window.addEventListener('unhandledrejection', (e) => post('log', { level: 'error', text: 'Unhandled rejection: ' + ((e.reason && e.reason.message) || String(e.reason)) }));
      window.wx = {
        html(markup) { document.body.innerHTML = markup; return document.body; },
        svg(markup) { document.body.innerHTML = markup; return document.body.firstElementChild; },
        canvas(width, height) { const c = document.createElement('canvas'); c.width = width; c.height = height; document.body.appendChild(c); return c; },
        sleep(ms) { return new Promise((resolve) => setTimeout(resolve, ms)); },
      };
      // 第 74 条：localStorage 换成 App 的一份。开头的值是 App 放进来的（__wxSavedState），改动发给 App 存（只有聊天里的活小部件接）。
      (function () {
        const data = new Map();
        const saved = window.__wxSavedState;
        if (saved && typeof saved === 'object') { for (const k of Object.keys(saved)) { if (typeof saved[k] === 'string') data.set(k, saved[k]); } }
        const save = (op, key, value) => { try { window.webkit.messageHandlers.wxState.postMessage({ op, key, value }); } catch (e) {} };
        const limit = 2 * 1024 * 1024;
        const used = () => { let n = 0; for (const [k, v] of data) n += k.length + v.length; return n; };
        const storage = {
          get length() { return data.size; },
          key(i) { const keys = Array.from(data.keys()); return i >= 0 && i < keys.length ? keys[i] : null; },
          getItem(key) { key = String(key); return data.has(key) ? data.get(key) : null; },
          setItem(key, value) {
            key = String(key); value = String(value);
            const old = data.get(key);
            data.set(key, value);
            if (used() > limit) {
              if (old === undefined) data.delete(key); else data.set(key, old);
              throw new DOMException('每个小部件最多存 2MB', 'QuotaExceededError');
            }
            save('set', key, value);
          },
          removeItem(key) { key = String(key); if (data.delete(key)) save('remove', key); },
          clear() { if (data.size) { data.clear(); save('clear'); } },
        };
        try { Object.defineProperty(window, 'localStorage', { value: storage, configurable: true }); } catch (e) {}
      })();
      window.__wxSerialize = function (value) {
        const seen = new WeakSet(); let count = 0;
        const walk = (x, depth) => {
          count += 1; if (count > 20000) return '[…]';
          if (x === undefined || x === null) return null;
          const t = typeof x;
          if (t === 'bigint') return x.toString();
          if (t === 'number') return Number.isFinite(x) ? x : String(x);
          if (t === 'string' || t === 'boolean') return x;
          if (t === 'function') return '[Function ' + (x.name || '') + ']';
          if (t === 'symbol') return x.toString();
          if (x instanceof Error) return { name: x.name, message: x.message, stack: String(x.stack || '').split('\n').slice(0, 4).join('\n') };
          if (x instanceof Date) return isNaN(x) ? 'Invalid Date' : x.toISOString();
          if (x instanceof RegExp) return x.toString();
          if (typeof Node !== 'undefined' && x instanceof Node) return x.outerHTML || x.textContent;
          if (typeof Promise !== 'undefined' && x instanceof Promise) return '[Promise]';
          if (depth > 12) return '[…]';
          if (seen.has(x)) return '[Circular]';
          seen.add(x);
          if (Array.isArray(x)) return x.slice(0, 5000).map((e) => walk(e, depth + 1));
          if (ArrayBuffer.isView(x)) return Array.from(x.subarray ? x.subarray(0, 5000) : x).map((e) => walk(e, depth + 1));
          if (x instanceof ArrayBuffer) return '[ArrayBuffer ' + x.byteLength + ' bytes]';
          if (x instanceof Map) return Array.from(x.entries()).slice(0, 5000).map(([k, v]) => [walk(k, depth + 1), walk(v, depth + 1)]);
          if (x instanceof Set) return Array.from(x).slice(0, 5000).map((e) => walk(e, depth + 1));
          const out = {}; let n = 0;
          for (const key of Object.keys(x)) { if (n > 2000) { out['…'] = 'more'; break; } n += 1; out[key] = walk(x[key], depth + 1); }
          return out;
        };
        return JSON.stringify(walk(value, 0));
      };
    })();
    """#

    /// 聊天里活的小部件（第 78 条②，10-24 用户："上下滑动的时候屏幕还是会上下动"）：报告页面里自己处理拖动的地方——
    /// 登记了按下 / 移动事件的元素、touch-action 不让上下滑的、滑杆；登记在 window / document / body 上的按下算整页。
    /// 手指按在这些地方时外面的聊天列表不滑（`PreparedMessageCollectionView.gestureRecognizerShouldBegin`）。
    /// 坐标是页面视口里的 CSS 像素，和小部件视图的点一样（viewport 是 device-width、不缩放）。
    static let grabScript = #"""
    (() => {
      const kinds = new Set(['pointerdown', 'pointermove', 'touchstart', 'touchmove', 'mousedown', 'mousemove']);
      const props = ['onpointerdown', 'onpointermove', 'ontouchstart', 'ontouchmove', 'onmousedown', 'onmousemove'];
      const marked = new WeakSet();
      let wholePage = false;
      const add = EventTarget.prototype.addEventListener;
      const isRoot = (target) => target === window || target === document || target === document.documentElement || target === document.body;
      EventTarget.prototype.addEventListener = function (type, listener, options) {
        if (kinds.has(type)) {
          if (isRoot(this)) { if (type.endsWith('down') || type.endsWith('start')) wholePage = true; }
          else if (this instanceof Element) marked.add(this);
        }
        return add.call(this, type, listener, options);
      };
      const grabs = (el) => {
        if (marked.has(el) || props.some((p) => el[p])) return true;
        if (el.tagName === 'INPUT' && el.type === 'range') return true;
        const action = getComputedStyle(el).touchAction;
        return !!action && action !== 'auto' && action !== 'manipulation' && !action.includes('pan-y');
      };
      const regions = () => {
        const roots = [window, document, document.documentElement, document.body];
        if (wholePage || roots.some((target) => target && props.some((p) => target[p]))) return [[0, 0, innerWidth, innerHeight]];
        const out = [];
        for (const el of document.querySelectorAll('body *')) {
          if (!grabs(el)) continue;
          const r = el.getBoundingClientRect();
          if (r.width < 1 || r.height < 1) continue;
          out.push([r.left, r.top, r.width, r.height]);
          if (out.length >= 64) break;
        }
        return out;
      };
      let timer = 0;
      const report = () => {
        clearTimeout(timer);
        timer = 0;
        try { window.webkit.messageHandlers.wxGrab.postMessage(regions()); } catch (e) {}
      };
      const soon = (ms) => { if (!timer) timer = setTimeout(report, ms); };
      window.__wxReportGrab = report;
      add.call(document, 'DOMContentLoaded', () => {
        new MutationObserver(() => soon(300)).observe(document.documentElement,
          { subtree: true, childList: true, attributes: true, attributeFilter: ['style', 'class'] });
        soon(0);
      });
      add.call(window, 'resize', () => soon(100));
      add.call(window, 'scroll', () => soon(100), true);
      add.call(window, 'pointerup', () => soon(50), true);
      add.call(window, 'pointercancel', () => soon(50), true);
    })();
    """#

    /// `scrollable`：聊天里活的小部件给 true（body 可滚）；卡片里真能不能上下滑由 `JSWidgetLiveView` 定：第 270 条起卡片跟着内容长高，
    /// 只有长到 1024 还装不下才让滑（屏幕外跑、截图的页面不滚）。
    static func pageHTML(body: String, darkMode: Bool, scrollable: Bool = false) -> String {
        // CSP：不许联网（connect-src 'none'）、只许内联脚本/样式、图片只许 data:/blob:。
        // 配合内容规则（拦截全部请求）双保险。
        """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval' blob:; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:; connect-src 'none'; worker-src blob:; child-src blob:;">
        <style>
        :root { color-scheme: \(darkMode ? "dark" : "light"); }
        html, body { margin: 0; padding: 0; background: \(darkMode ? "#1c1c1e" : "#ffffff"); }
        body { font-family: -apple-system, system-ui, "PingFang SC", sans-serif; color: \(darkMode ? "#f2f2f7" : "#1c1c1e"); overflow: \(scrollable ? "auto" : "hidden"); }
        svg, canvas, img { display: block; max-width: 100%; }
        </style>
        </head>
        <body>\(body)</body>
        </html>
        """
    }

    // MARK: - 配置（给工具执行和聊天里的互动小部件共用）

    static func prepareRules() async {
        guard blockAllRules == nil, rulesCompileError == nil else { return }
        // 先拦截一切，再放行 data: / blob: / about:（画布导出的图、Worker 的 blob 脚本要用）。
        // 规则里的 url-filter 是受限的正则：不支持 `|`（原型第一版写 "^(data|blob|about):" 编译失败），所以分三条写。
        let rules = """
        [
          {"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
          {"trigger": {"url-filter": "^data:"}, "action": {"type": "ignore-previous-rules"}},
          {"trigger": {"url-filter": "^blob:"}, "action": {"type": "ignore-previous-rules"}},
          {"trigger": {"url-filter": "^about:"}, "action": {"type": "ignore-previous-rules"}}
        ]
        """
        do {
            blockAllRules = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "wenxia-js-sandbox-block-all",
                encodedContentRuleList: rules
            )
        } catch {
            rulesCompileError = String(describing: error)
        }
    }

    static var rulesStatus: String {
        if blockAllRules != nil { return "compiled" }
        return rulesCompileError ?? "not compiled"
    }

    /// 断网规则编好了没有。活的小部件只在编好之后才加载页面（CSP 和导航拦截之外的第二道保险不能缺）。
    static var hasBlockRules: Bool { blockAllRules != nil }

    /// `savedState`：先放进页面的 localStorage（第 74 条）；`stateHandler`：接页面里 localStorage 的改动（只有聊天里的活小部件给）。
    /// `startScripts`（第 265 条）：最先注入的几段（录视频的假时钟、查能不能录），要在内置库之前——库加载时会记下 requestAnimationFrame。
    static func makeConfiguration(handler: MessageHandler?, libraries: [String] = [], savedState: [String: String] = [:],
                                  stateHandler: WKScriptMessageHandler? = nil,
                                  grabHandler: WKScriptMessageHandler? = nil,
                                  sizeHandler: WKScriptMessageHandler? = nil,
                                  startScripts: [String] = []) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        if let rules = blockAllRules {
            configuration.userContentController.add(rules)
        }
        for source in startScripts {
            configuration.userContentController.addUserScript(
                WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
            )
        }
        if !savedState.isEmpty,
           let data = try? JSONSerialization.data(withJSONObject: savedState),
           let json = String(data: data, encoding: .utf8) {
            // 要在 bootstrapScript 之前：它建 localStorage 时读这个。
            configuration.userContentController.addUserScript(
                WKUserScript(source: "window.__wxSavedState = \(json);", injectionTime: .atDocumentStart, forMainFrameOnly: true)
            )
        }
        configuration.userContentController.addUserScript(
            WKUserScript(source: bootstrapScript, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        // 内置库：在页面脚本之前注入（照原样的 UMD 文件，会挂成全局变量）；要先有别的库的（pptxgenjs 要 JSZip）先注入那个。
        for name in JSLibraryCatalog.withRequirements(libraries) {
            if let source = librarySource(name) {
                configuration.userContentController.addUserScript(
                    WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
                )
            }
        }
        if let handler {
            configuration.userContentController.add(handler, contentWorld: .page, name: "wx")
        }
        if let stateHandler {
            configuration.userContentController.add(stateHandler, contentWorld: .page, name: "wxState")
        }
        if let grabHandler {
            // 要在页面脚本之前换掉 addEventListener，和 bootstrapScript 一样放在文档开头。
            configuration.userContentController.addUserScript(
                WKUserScript(source: grabScript, injectionTime: .atDocumentStart, forMainFrameOnly: true)
            )
            configuration.userContentController.add(grabHandler, contentWorld: .page, name: "wxGrab")
        }
        if let sizeHandler {
            configuration.userContentController.addUserScript(
                WKUserScript(source: sizeWatchScript, injectionTime: .atDocumentStart, forMainFrameOnly: true)
            )
            configuration.userContentController.add(sizeHandler, contentWorld: .page, name: "wxSize")
        }
        return configuration
    }

    static func makeWebView(size: CGSize, darkMode: Bool, handler: MessageHandler?, libraries: [String] = [],
                            savedState: [String: String] = [:], stateHandler: WKScriptMessageHandler? = nil,
                            grabHandler: WKScriptMessageHandler? = nil, sizeHandler: WKScriptMessageHandler? = nil,
                            startScripts: [String] = []) -> WKWebView {
        let configuration = makeConfiguration(handler: handler, libraries: libraries, savedState: savedState,
                                              stateHandler: stateHandler, grabHandler: grabHandler, sizeHandler: sizeHandler,
                                              startScripts: startScripts)
        let webView = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.overrideUserInterfaceStyle = darkMode ? .dark : .light
        return webView
    }

    // MARK: - 运行

    func run(_ request: RunRequest) async -> RunResult {
        let started = CACurrentMediaTime()
        await Self.prepareRules()
        let timeout = min(max(0.2, request.timeout), request.filesEnabled ? Self.maxFileTimeout : Self.maxTimeout)
        let size = Self.clampedSize(width: request.width, height: request.height)
        func elapsedMS() -> Int { Int((CACurrentMediaTime() - started) * 1000) }
        var timing: [String: Int] = [:]
        var phaseStarted = started
        func mark(_ phase: String) {
            let now = CACurrentMediaTime()
            timing[phase] = Int((now - phaseStarted) * 1000)
            phaseStarted = now
        }

        let handler: MessageHandler
        let webView: WKWebView
        let reusesContext = request.keepContext && !request.filesEnabled && request.display == .none && request.html.isEmpty
            && retainedWebView != nil && retainedHandler != nil && retainedLibraries == request.libraries
        if reusesContext, let retained = retainedWebView, let retainedHandler {
            webView = retained
            handler = retainedHandler
            handler.reset()
        } else {
            tearDownRetained()
            handler = MessageHandler()
            webView = Self.makeWebView(size: size, darkMode: request.darkMode, handler: handler, libraries: request.libraries,
                                       savedState: request.savedState,
                                       startScripts: request.videoProbe && request.display != .none ? [WidgetVideo.pageScript] : [])
            // 要出画面的，挂到窗口里但放到屏幕外（竞品 OpenMinis KaTeXRenderer 的教训：
            // 不在 window 里、或者 alpha=0，网页引擎都不画，截图是空白）。
            if request.display != .none, let window = Self.hostWindow() {
                webView.frame = CGRect(origin: CGPoint(x: -2048 - size.width, y: -2048 - size.height), size: size)
                webView.isUserInteractionEnabled = false
                window.addSubview(webView)
            }
            let loaded = await load(webView: webView, html: Self.pageHTML(body: request.html, darkMode: request.darkMode),
                                    handler: handler, timeout: timeout)
            if case let .failure(message, code) = loaded {
                tearDown(webView)
                return RunResult(ok: false, errorCode: code, error: message, logs: handler.collectedLogs(),
                                 durationMS: elapsedMS())
            }
        }

        // 跑代码：用户代码包进一个 async 函数，return 的值经 __wxSerialize 变成 JSON 文本。
        // 文件运行（第 81 条）：先建 wx.files，读进来的文件以 base64 作为参数 __wxIn 传进去；跑完连写出的文件一起交回。
        let functionBody = request.filesEnabled
            ? Self.filesPrelude + """
            const __wxUser = async () => {
            \(request.code)
            };
            const __wxValue = await __wxUser();
            return await __wxFiles.finish(window.__wxSerialize(__wxValue));
            """
            : """
            const __wxUser = async () => {
            \(request.code)
            };
            const __wxValue = await __wxUser();
            return window.__wxSerialize(__wxValue);
            """
        let arguments: [String: Any] = request.filesEnabled
            ? ["__wxIn": request.inputFiles.mapValues { $0.base64EncodedString() }, "__wxOut": request.outputFileNames]
            : [:]
        mark("load")
        let remaining = max(0.1, timeout - (CACurrentMediaTime() - started))
        // 回调里的值是 Any（不是 Sendable），当场转成 ScriptReturn 再交出去；我们的包装代码保证 return 的是 JSON 文本
        // （文件运行是 {v: JSON 文本, f: {名字: base64}}）。
        let outcome = await Self.withTimeout(seconds: remaining) { finish in
            webView.callAsyncJavaScript(functionBody, arguments: arguments, in: nil, in: .page) { result in
                finish(result.map(Self.scriptReturn))
            }
        }

        mark("run")
        var runResult: RunResult
        switch outcome {
        case .timedOut, .cancelled:
            // 超时 / 用户点了停止：整个视图拆掉，页面脚本随之终止。保留着的上下文也一起作废。
            tearDown(webView)
            if webView === retainedWebView { retainedWebView = nil; retainedHandler = nil }
            let timedOut = outcome.isTimeout
            return RunResult(ok: false, errorCode: timedOut ? "timeout" : "cancelled",
                             error: timedOut
                                ? "代码运行超过 \(Int(timeout * 1000)) 毫秒，已被终止；运行环境已重置。"
                                : "用户已停止本次回答，代码运行被终止。",
                             logs: handler.collectedLogs(), logsTruncated: handler.logsTruncated, durationMS: elapsedMS())
        case let .finished(.failure(error)):
            let nsError = error as NSError
            let message = (nsError.userInfo["WKJavaScriptExceptionMessage"] as? String)
                ?? nsError.localizedDescription
            let code: String
            if nsError.domain == WKError.errorDomain, nsError.code == WKError.webContentProcessTerminated.rawValue {
                code = "web_process_terminated"
            } else if handler.processTerminated {
                code = "web_process_terminated"
            } else {
                code = "javascript_error"
            }
            runResult = RunResult(ok: false, errorCode: code, error: message, logs: handler.collectedLogs(),
                                  logsTruncated: handler.logsTruncated, durationMS: elapsedMS())
        case let .finished(.success(value)):
            var json = value.json
            var truncated = false
            if json.count > Self.archiveCharacters {
                json = String(json.prefix(Self.archiveCharacters))
                truncated = true
            }
            runResult = RunResult(ok: true, valueJSON: json, valueTruncated: truncated, logs: handler.collectedLogs(),
                                  logsTruncated: handler.logsTruncated, durationMS: elapsedMS())
            runResult.outputFiles = value.files
        }

        if request.display != .none {
            // 被压窄的 SVG 先等比缩好（第 78 条⑤），补截图也做，和聊天里活的小部件一样。
            if runResult.ok { _ = await Self.evaluate(Self.fitScript, in: webView) }
            // 按实际渲染出来的内容定页面大小（10-22 用户定）：等稳定、量、改大小、再等一次稳定；补截图（fixedSize）和跑失败的不量。
            var pageSize = size
            if runResult.ok, !request.fixedSize {
                if let measured = await settledContentSize(webView: webView, budget: Self.settleBudget) {
                    pageSize = Self.pageSize(declared: size, measured: measured)
                    // 第 270 条：AI 写了高度就按它的（11-27 用户："不说就自适应 反之按照他的选择"）。
                    if request.fixedHeight { pageSize.height = size.height }
                    if pageSize != size {
                        webView.frame = CGRect(origin: webView.frame.origin, size: pageSize)
                        // 改了大小文字可能重新换行、长出来：再量一次，只放大不再收。
                        if let again = await settledContentSize(webView: webView, budget: Self.resettleBudget) {
                            let grown = Self.clampedSize(width: max(pageSize.width, again.width.rounded(.up)),
                                                         height: request.fixedHeight ? pageSize.height : max(pageSize.height, again.height.rounded(.up)))
                            if grown != pageSize {
                                pageSize = grown
                                webView.frame = CGRect(origin: webView.frame.origin, size: pageSize)
                                try? await Task.sleep(for: .milliseconds(120))
                            }
                        }
                    }
                }
            }
            runResult.pageSize = pageSize
            mark("layout")
            if runResult.ok, !request.fixedSize {
                let pageArguments: [String: Any] = ["pageWidth": Double(pageSize.width), "pageHeight": Double(pageSize.height),
                                                    "maxHeight": Double(Self.maxHeight)]
                var issues = (await Self.evaluate(Self.selfCheckScript, arguments: pageArguments, in: webView) as? [Any])?
                    .compactMap { $0 as? String } ?? []
                let cardWidth = Self.chatCardWidth()
                if pageSize.width > cardWidth + 0.5 {
                    issues.insert("页面宽 \(Int(pageSize.width))，比聊天里的卡片宽 \(Int(cardWidth)) 宽，会整体缩小显示（字跟着变小）；宽度定在 \(Int(cardWidth)) 以内，SVG 用 viewBox + width=\"100%\"", at: 0)
                }
                runResult.selfCheck = Array(issues.prefix(8))
                mark("check")
                // 第 265 条：能不能录成视频。没有 SVG / CSS 动画的再看 150 毫秒里页面自己的计时器在不在跑。
                if request.videoProbe {
                    runResult.video = WidgetVideo.Probe(await Self.evaluate(WidgetVideo.probeCall,
                                                                            arguments: ["waitMS": WidgetVideo.probeWaitMS], in: webView))
                    mark("video")
                }
            }
            // 让它画一帧再截图；网页引擎说"好了"时像素可能还没出来（Kelivo 的教训），失败就隔 120ms 再试，最多 3 次。
            try? await Task.sleep(for: .milliseconds(80))
            let configuration = WKSnapshotConfiguration()
            configuration.rect = CGRect(origin: .zero, size: pageSize)
            // 截图按卡片显示的宽度存（第 78 条⑤）：比卡片宽的页面在卡片里本来就缩小显示，存原尺寸白占内存。
            configuration.snapshotWidth = NSNumber(value: Double(min(pageSize.width, Self.chatCardWidth())))
            // 第 183 条（11-14 用户："拍不了就继续干 别干等着 还有放宽到20s"）：截图一共最多等 20 秒，原来没有上限——
            // App 在后台时系统不画画面，"等画面更新再截"会一直等到用户回来（手机上那段 3D 对话等过 4～7 分钟）。
            // 在后台不等画面更新、直接截一张；截出来一片纯色（空白）就算没截到，接着往下走，卡片的图等回到前台再补。
            let deadline = CACurrentMediaTime() + Self.snapshotTimeout
            for attempt in 0..<3 {
                let active = UIApplication.shared.applicationState == .active
                configuration.afterScreenUpdates = active
                let remaining = deadline - CACurrentMediaTime()
                guard remaining > 0 else {
                    runResult.snapshotError = Self.snapshotTimeoutMessage
                    break
                }
                let outcome = await Self.withTimeout(seconds: remaining) { finish in
                    webView.takeSnapshot(with: configuration) { image, _ in finish(image) }
                }
                if case let .finished(image?) = outcome, active || !Self.isBlank(image) {
                    runResult.snapshot = image
                    runResult.snapshotError = nil
                    break
                }
                if case .timedOut = outcome {
                    runResult.snapshotError = active ? Self.snapshotTimeoutMessage : Self.backgroundSnapshotMessage
                    break
                }
                if case .cancelled = outcome {
                    runResult.snapshotError = "已停止，没有截图。"
                    break
                }
                runResult.snapshotError = active ? "没有截到图。" : Self.backgroundSnapshotMessage
                if attempt < 2 { try? await Task.sleep(for: .milliseconds(active ? 120 : 1_000)) }
            }
            mark("snapshot")
            runResult.durationMS = elapsedMS()
        }
        runResult.timing = timing

        if request.keepContext, request.display == .none, request.html.isEmpty, runResult.ok {
            retainedWebView = webView
            retainedHandler = handler
            retainedLibraries = request.libraries
        } else {
            tearDown(webView)
        }
        return runResult
    }

    /// 丢掉保留着的上下文（变量清空）。
    func resetContext() {
        tearDownRetained()
    }

    /// 在页面里跑一段函数体（可 await），3 秒拿不到就算了。
    static func evaluate(_ functionBody: String, arguments: [String: Any] = [:], in webView: WKWebView) async -> Any? {
        let outcome = await withTimeout(seconds: 3) { finish in
            webView.callAsyncJavaScript(functionBody, arguments: arguments, in: nil, in: .page) { result in
                finish(result.map { value -> String in
                    guard JSONSerialization.isValidJSONObject([value]),
                          let data = try? JSONSerialization.data(withJSONObject: [value]) else { return "[]" }
                    return String(decoding: data, as: UTF8.self)
                })
            }
        }
        guard case let .finished(.success(text)) = outcome,
              let array = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Any] else { return nil }
        return array.first
    }

    /// 量一次内容大小；量不到（脚本出错、页面没了）返回 nil。
    private func measureContent(_ webView: WKWebView) async -> CGSize? {
        let outcome = await Self.withTimeout(seconds: 3) { finish in
            webView.callAsyncJavaScript(Self.measureScript, arguments: [:], in: nil, in: .page) { result in
                finish(result.map { value -> [Double] in
                    ((value as? [Any]) ?? []).compactMap { ($0 as? NSNumber)?.doubleValue }
                })
            }
        }
        guard case let .finished(.success(numbers)) = outcome, numbers.count == 2, numbers.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        return CGSize(width: numbers[0], height: numbers[1])
    }

    /// 等内容大小稳定：连续三次一样就算稳；动画类页面一直在变的，到上限按见过的最大算。
    private func settledContentSize(webView: WKWebView, budget: TimeInterval) async -> CGSize? {
        let deadline = CACurrentMediaTime() + budget
        var last: CGSize?
        var stableRuns = 0
        var largest = CGSize.zero
        while !Task.isCancelled {
            guard let measured = await measureContent(webView) else { return last }
            largest = CGSize(width: max(largest.width, measured.width), height: max(largest.height, measured.height))
            if let previous = last, abs(previous.width - measured.width) < 1, abs(previous.height - measured.height) < 1 {
                stableRuns += 1
            } else {
                stableRuns = 0
            }
            last = measured
            if stableRuns >= 2 { return measured }
            if CACurrentMediaTime() > deadline { return largest }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return last
    }

    // MARK: - 内部

    private enum LoadOutcome {
        case success
        case failure(String, String)
    }

    private func load(webView: WKWebView, html: String, handler: MessageHandler, timeout: TimeInterval) async -> LoadOutcome {
        let navigation = NavigationWaiter()
        webView.navigationDelegate = navigation
        handler.navigation = navigation
        let outcome = await Self.withTimeout(seconds: timeout) { finish in
            navigation.onFinish = { @MainActor result in finish(result) }
            webView.loadHTMLString(html, baseURL: nil)
        }
        switch outcome {
        case .timedOut:
            return .failure("页面加载超时（html 太大或脚本卡住）。", "timeout")
        case .cancelled:
            return .failure("用户已停止本次回答，代码运行被终止。", "cancelled")
        case let .finished(.failure(error)):
            return .failure("页面加载失败：\(error.localizedDescription)", "load_failed")
        case .finished(.success):
            return .success
        }
    }

    private func tearDown(_ webView: WKWebView) {
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.removeFromSuperview()
    }

    private func tearDownRetained() {
        if let retained = retainedWebView { tearDown(retained) }
        retainedWebView = nil
        retainedHandler = nil
        retainedLibraries = []
    }

    static func hostWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }

    /// 代码跑完交回来的：return 的 JSON 文本，文件运行还有写出的文件。
    struct ScriptReturn: Sendable {
        var json: String
        var files: [String: Data] = [:]
    }

    static func scriptReturn(_ value: Any) -> ScriptReturn {
        if let text = value as? String { return ScriptReturn(json: text) }
        guard let object = value as? [String: Any] else { return ScriptReturn(json: "null") }
        let files = ((object["f"] as? [String: Any]) ?? [:]).compactMapValues { ($0 as? String).flatMap { Data(base64Encoded: $0) } }
        return ScriptReturn(json: (object["v"] as? String) ?? "null", files: files)
    }

    /// 文件运行（第 81 条 process_files）放在用户代码前面：建 wx.files。只有 read_files 里的能读、write_files 里的名字能写；
    /// 写出的先留在页面里，代码跑完（Blob 也转完）才一起交回，跑失败就一个也不交。
    static let filesPrelude = #"""
    const __wxFiles = (() => {
      const inputs = new Map(Object.entries(__wxIn || {}));
      const allowed = new Set(__wxOut || []);
      const written = new Map();
      const pending = [];
      const decoded = new Map();
      const decode = (b64) => { const bin = atob(b64); const out = new Uint8Array(bin.length); for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i); return out; };
      const encode = (bytes) => { let s = ''; for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000)); return btoa(s); };
      const toBytes = (data) => {
        if (typeof data === 'string') return new TextEncoder().encode(data);
        if (data instanceof Uint8Array) return data;
        if (data instanceof ArrayBuffer) return new Uint8Array(data);
        if (ArrayBuffer.isView(data)) return new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
        throw new TypeError('wx.files.write 的数据要是字符串、Uint8Array、ArrayBuffer 或 Blob');
      };
      const api = {
        names() { return Array.from(inputs.keys()); },
        read(name) {
          name = String(name);
          if (!inputs.has(name)) throw new Error('没有读进来的文件“' + name + '”：要读的文件名先写进 read_files（能读的：' + Array.from(inputs.keys()).join('、') + '）');
          if (!decoded.has(name)) decoded.set(name, decode(inputs.get(name)));
          return decoded.get(name).slice();
        },
        readText(name) { return new TextDecoder('utf-8').decode(api.read(name)); },
        write(name, data) {
          name = String(name);
          // write_files 里有 "*"：这个对话的文件夹里写什么名字都行（第 97 条），第 98 条起可以带子文件夹；别的对话的（编号开头）照旧要写明。
          if (!allowed.has(name) && !(allowed.has('*') && !/^\s*c[0-9a-f]{8}\//.test(name))) throw new Error('不能写“' + name + '”：要写的文件名先写进 write_files，不知道名字时写 "*"（能写的：' + Array.from(allowed).join('、') + '）');
          if (typeof Blob !== 'undefined' && data instanceof Blob) {
            const job = data.arrayBuffer().then((buffer) => { written.set(name, new Uint8Array(buffer)); });
            pending.push(job);
            return job;
          }
          written.set(name, toBytes(data));
          return Promise.resolve();
        },
        async finish(valueJSON) {
          await Promise.all(pending);
          const files = {};
          for (const [name, bytes] of written) files[name] = encode(bytes);
          return { v: valueJSON, f: files };
        },
      };
      return api;
    })();
    window.wx.files = { names: __wxFiles.names, read: __wxFiles.read, readText: __wxFiles.readText, write: __wxFiles.write };

    """#

    enum TimeoutOutcome<Value: Sendable>: Sendable {
        case finished(Value)
        case timedOut
        case cancelled

        var isTimeout: Bool {
            if case .timedOut = self { return true }
            return false
        }
    }

    /// 等一个回调，最多等 seconds 秒。回调、超时、任务被取消（用户点停止）谁先到算谁，后到的忽略。
    static func withTimeout<Value: Sendable>(
        seconds: TimeInterval,
        start: @MainActor (@escaping @MainActor @Sendable (Value) -> Void) -> Void
    ) async -> TimeoutOutcome<Value> {
        let gate = OneShot<Value>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<TimeoutOutcome<Value>, Never>) in
                gate.continuation = continuation
                gate.timer = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
                    gate.resume(.timedOut)
                }
                start { value in gate.resume(.finished(value)) }
            }
        } onCancel: {
            Task { @MainActor in gate.resume(.cancelled) }
        }
    }

    @MainActor
    private final class OneShot<Value: Sendable> {
        var continuation: CheckedContinuation<TimeoutOutcome<Value>, Never>?
        var timer: Task<Void, Never>?
        func resume(_ outcome: TimeoutOutcome<Value>) {
            guard let continuation else { return }
            self.continuation = nil
            timer?.cancel()
            continuation.resume(returning: outcome)
        }
    }

    /// 收 console / 错误消息；也记下 WebContent 进程有没有被系统杀掉。
    final class MessageHandler: NSObject, WKScriptMessageHandler {
        private var logs: [String] = []
        private var logCharacters = 0
        private(set) var logsTruncated = false
        var processTerminated = false
        weak var navigation: NavigationWaiter?

        func reset() {
            logs.removeAll()
            logCharacters = 0
            logsTruncated = false
            processTerminated = false
        }

        func collectedLogs() -> [String] { logs }

        nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated {
                guard let body = message.body as? [String: Any], body["type"] as? String == "log",
                      let payload = body["payload"] as? [String: Any] else { return }
                let level = (payload["level"] as? String) ?? "log"
                let text = (payload["text"] as? String) ?? ""
                let line = level == "log" ? text : "[\(level)] \(text)"
                // 第 108 条：全收到档案上限为止（每行多算 1 字，空行刷屏也有头）；给模型的在 `JSToolExecutor.fillOutput` 里截。
                guard logCharacters + line.count + 1 <= JavaScriptSandbox.archiveCharacters else {
                    logsTruncated = true
                    return
                }
                logs.append(line)
                logCharacters += line.count + 1
            }
        }
    }

    final class NavigationWaiter: NSObject, WKNavigationDelegate {
        var onFinish: (@MainActor (Result<Void, Error>) -> Void)?
        var processTerminated = false

        nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            MainActor.assumeIsolated {
                onFinish?(.success(()))
                onFinish = nil
            }
        }

        nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            MainActor.assumeIsolated {
                onFinish?(.failure(error))
                onFinish = nil
            }
        }

        nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            MainActor.assumeIsolated {
                onFinish?(.failure(error))
                onFinish = nil
            }
        }

        nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            MainActor.assumeIsolated {
                processTerminated = true
                onFinish?(.failure(NSError(domain: WKError.errorDomain, code: WKError.webContentProcessTerminated.rawValue,
                                           userInfo: [NSLocalizedDescriptionKey: "网页进程被系统终止（可能内存超限）。"])))
                onFinish = nil
            }
        }

        // 页面里任何导航（点链接、location = ...）一律不放行；只有我们自己 loadHTMLString 那一次允许。
        nonisolated func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            MainActor.assumeIsolated {
                decisionHandler(JavaScriptSandbox.isOwnPageLoad(navigationAction) ? .allow : .cancel)
            }
        }
    }

    /// 只有 App 自己 loadHTMLString 那一次导航（about:blank 来源、非用户触发）算自己人。
    static func isOwnPageLoad(_ navigationAction: WKNavigationAction) -> Bool {
        navigationAction.navigationType == .other && navigationAction.request.url?.scheme == "about"
    }
}

/// 内置的 JS 库清单（第 52 条③，2026-10-21 用户同意打包这 4 个；第 341 条加了 three、d3、matter-js、qrcode）：名字 → App 包里 Resources/JSLibraries 下的文件、页面里的全局名。
/// 来源、版本、许可证（连同打包进去的小库）见设置 → 开源声明（App 包 OpenSourceNotices/，第 114 条）。放在 MainActor 外面，工具定义（非隔离的静态常量）也能读。
enum JSLibraryCatalog {
    struct Library: Sendable {
        let name: String
        let file: String
        let global: String
        let summary: String
        /// 要先加载的库（pptxgenjs 用全局的 JSZip）。
        var requires: [String] = []
        /// 一起带进页面的 wasm 文件（sql.js），见 `JavaScriptSandbox.librarySource`。
        var wasm: String? = nil
    }

    static let all: [Library] = [
        Library(name: "mathjs", file: "mathjs.min.js", global: "math", summary: "表达式求值、单位换算、矩阵、分数、大数、简单符号运算"),
        Library(name: "chartjs", file: "chart.umd.js", global: "Chart", summary: "在 canvas 上画折线、柱状、饼图等图表"),
        Library(name: "simple-statistics", file: "simple-statistics.min.js", global: "ss", summary: "描述统计、回归、分布"),
        Library(name: "papaparse", file: "papaparse.min.js", global: "Papa", summary: "CSV 解析与生成"),
        // 第 341 条（12-14 用户："库一定要开源程度高的 不限制的""开源上一定要记得写上"）：画图、游戏用的四个，许可证都是 MIT / ISC，
        // 声明在开源声明里。three 新版只发 ES 模块，用 esbuild 原样打成一个带全局 THREE 的文件（连 OrbitControls），文件头写着怎么打的。
        Library(name: "three", file: "three.min.js", global: "THREE",
                summary: "3D（WebGL）：场景、相机、灯光、几何体、材质、动画；带 THREE.OrbitControls（拖动转、双指缩放）"),
        Library(name: "d3", file: "d3.min.js", global: "d3", summary: "数据可视化：比例尺、坐标轴、力导向关系图、树图、地图投影，画进 SVG"),
        Library(name: "matter-js", file: "matter.min.js", global: "Matter", summary: "2D 物理：刚体、碰撞、重力、约束，做小游戏和物理演示"),
        Library(name: "qrcode", file: "qrcode.js", global: "qrcode",
                summary: "生成二维码（有中文先写 qrcode.stringToBytes = qrcode.stringToBytesFuncs['UTF-8']）")
    ]

    /// 只给 process_files 的文件库（第 81 条，10-26 用户："可以新加更多的库 但是注意开源问题"、"库啥的你看着下载"）；
    /// run_javascript 的清单不变。来源、版本、许可证（连同各自打包进去的库）见 OpenSourceNotices/。
    static let fileLibraries: [Library] = [
        Library(name: "exceljs", file: "exceljs.min.js", global: "ExcelJS",
                summary: "读写 Excel（xlsx）：工作表、单元格、公式、样式、合并单元格"),
        Library(name: "docx", file: "docx.iife.js", global: "docx",
                summary: "新建 Word（docx）：标题、段落、表格、图片、页眉页脚"),
        Library(name: "pptxgenjs", file: "pptxgen.min.js", global: "PptxGenJS",
                summary: "新建 PPT（pptx）：幻灯片、文字、图片、表格、图表", requires: ["jszip"]),
        Library(name: "pdf-lib", file: "pdf-lib.min.js", global: "PDFLib",
                summary: "改 PDF：合并、拆分、删页、旋转、加文字和图片、填表单"),
        Library(name: "jszip", file: "jszip.min.js", global: "JSZip",
                summary: "读写 zip；也用来改已有 docx、pptx、xlsx 里的 XML"),
        Library(name: "sqljs", file: "sql-wasm-browser.js", global: "initSqlJs",
                summary: "SQLite：读写 .db、.sqlite，跑 SQL（const SQL = await initSqlJs()）", wasm: "sql-wasm-browser.wasm"),
        Library(name: "js-yaml", file: "js-yaml.min.js", global: "jsyaml",
                summary: "YAML 解析与生成")
    ]

    static func library(named name: String) -> Library? { (all + fileLibraries).first { $0.name == name } }

    /// 按加载顺序排好：每个库前面先放它要的库，重复的只留一个。
    static func withRequirements(_ names: [String]) -> [String] {
        var ordered: [String] = []
        func add(_ name: String) {
            guard !ordered.contains(name) else { return }
            library(named: name)?.requires.forEach(add)
            ordered.append(name)
        }
        names.forEach(add)
        return ordered
    }
}
