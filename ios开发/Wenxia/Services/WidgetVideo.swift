// 2026-11-26（功能设想第 265 条）：AI 做的动画录成 .mp4。用户："考虑一下.mp4编码的问题 比如ai做出来svg视频可以叫他转换成.mp4存到文件夹内"、
// "svg转换成.mp4走苹果的解码"、"都要 1.6"（AI 能转 + 卡片按钮 + 存相册）、"只有视频不可交互的svg可以转.mp4 然后做一下试一试"；
// 19:4x "就是这个先默认存储到文件里面得了"、"3.a"，21:07 "去掉吧"：只存对话文件夹，存相册去掉了（不要相册权限）。
//
// - 能不能转：只有自己会动、不能操作的页面（像一段视频）。页面里有按钮、输入框、链接，登记了点按 / 拖动 / 按键这类事件，
//   或者 SVG 动画要点了才开始，都算能交互，不给转；不会动的也不转。工具出画面时在页面里查一遍（`Probe`），结果存进小部件记录。
// - 怎么录：不是实时录屏。录之前把页面里的时钟换成假的（requestAnimationFrame、setTimeout、setInterval、performance.now、Date），
//   SMIL 动画用 setCurrentTime、CSS / Web Animations 用 currentTime 定到每一帧的时间；定好一帧截一张，交给系统 AVAssetWriter 编 H.264。
//   手机再慢也不掉帧，时长是准的，只是录的时间可能比视频长。不用第三方库。
// - 入口：卡片下面的"导出视频"（`WidgetVideoBar`，存进对话文件夹，能分享）；AI 读文件技能后用 record_widget_video。
// - 11-26 22:xx 第二版（用户："既然是循环的 就按代码录下来一个循环不就好了""点击导出视频 两个折叠选项……码率要不多俩选项""对 还有帧率"
//   "尽量规范模型的输出 如果读不到就不现实 叫他们自己选""实际长度呗"）：时长分"一个循环"（几段循环周期的公倍数，首尾接得上）/
//   "完整"（只播一遍的）/ 自定义，读不出长度的只能自定义；码率五档（`Quality`）；帧率五档（含 23.976，`FrameRate`）；去掉 60 秒上限。

import AVFoundation
import Foundation
import UIKit
import WebKit

enum WidgetVideo {
    /// 自定义时长最多几秒（不循环、读得出长度的，最多就是它自己的长度）。
    static let maxCustomSeconds: Double = 1000
    /// 读不出长度时自定义先放几秒。
    static let defaultSeconds: Double = 10
    /// "一个循环"最长认到几秒：几段周期的公倍数（照实际长度录）超过它就当读不出，让用户自己选。和 pageScript 里的 1000 一样。
    /// 11-27 用户"最高的给到1000s"：自定义最多 1000 秒，一个循环也跟着认到 1000 秒。
    static let maxLoopSeconds: Double = 1000
    /// 视频长边最多多少像素（1080×1920 这一档）。
    static let maxLongSide: CGFloat = 1920
    /// 工具出画面时：没有 SMIL / CSS 动画的页面，再看这么久里页面自己的计时器、requestAnimationFrame 有没有在跑。
    static let probeWaitMS = 150
    /// 卡片下面那一行的高度（一开始就定，录的时候、录完都不变，聊天不跳）。第二版 44：导出时两行字（进度条、剩余时间和提示）。
    static let barHeight: CGFloat = 44
    /// 剩余时间超过这么多秒，进度下面提示"视频较长，耗时较久"（用户："超过5min的简单提示"）。
    static let longExportSeconds: Double = 300

    /// 帧率：23.976（24000/1001，电影常用）、24、25、30、60。
    struct FrameRate: Hashable, Sendable, ExpressibleByIntegerLiteral {
        var timescale: Int32
        var frameValue: Int64

        init(timescale: Int32, frameValue: Int64) { self.timescale = timescale; self.frameValue = max(1, frameValue) }
        init(_ fps: Int) { self.init(timescale: Int32(max(1, fps)), frameValue: 1) }
        init(integerLiteral value: Int) { self.init(value) }

        static let film = FrameRate(timescale: 24000, frameValue: 1001)
        static let standard: FrameRate = 30
        static let presets: [FrameRate] = [.film, 24, 25, 30, 60]

        /// 模型、设置里写的数（23.976、30……），不是那几档的给 nil。
        init?(number: Double) {
            guard let match = Self.presets.first(where: { abs($0.value - number) < 0.01 }) else { return nil }
            self = match
        }

        var value: Double { Double(timescale) / Double(frameValue) }
        /// "23.976"、"30"。
        var label: String { frameValue == 1 ? String(timescale) : String(format: "%.3f", value) }
        func time(ofFrame index: Int) -> CMTime { CMTime(value: CMTimeValue(index) * frameValue, timescale: timescale) }
    }

    /// 码率五档，每档是上一档的两倍；标准就是第一版的码率（每像素每帧 0.1 比特）。
    enum Quality: String, CaseIterable, Sendable {
        case minimal = "极简", compact = "精简", standard = "标准", high = "高清", ultra = "超清"

        var bitsPerPixel: Double {
            switch self {
            case .minimal: return 0.025
            case .compact: return 0.05
            case .standard: return 0.1
            case .high: return 0.2
            case .ultra: return 0.4
            }
        }
    }

    static func bitrate(width: Int, height: Int, fps: FrameRate, quality: Quality) -> Int {
        max(150_000, Int(Double(width * height) * fps.value * quality.bitsPerPixel))
    }

    /// 录多长。
    enum Length: Equatable, Sendable {
        /// 一个循环（读得出循环周期的）。
        case loop
        /// 完整（只播一遍、读得出长度的）。
        case full
        case custom(Double)
    }

    struct Options: Equatable, Sendable {
        var length: Length
        var fps: FrameRate
        var quality: Quality
    }

    /// 一个小部件能选哪些时长（工具出画面时查好、存在小部件记录里的）。
    struct Timing: Equatable, Sendable {
        var loopSeconds: Double?
        var loopStart: Double = 0
        var fullSeconds: Double?

        init(loopSeconds: Double? = nil, loopStart: Double = 0, fullSeconds: Double? = nil) {
            self.loopSeconds = loopSeconds; self.loopStart = loopStart; self.fullSeconds = fullSeconds
        }

        init(_ widget: JSWidgetStore.Widget) {
            self.init(loopSeconds: widget.videoLoopSeconds, loopStart: widget.videoLoopStart ?? 0,
                      fullSeconds: widget.videoLoopSeconds == nil ? widget.videoSeconds : nil)
        }

        /// 默认选哪个：循环的"一个循环"，只播一遍的"完整"，读不出的自定义。
        var defaultLength: Length {
            if loopSeconds != nil { return .loop }
            if fullSeconds != nil { return .full }
            return .custom(min(defaultSeconds, customMax))
        }

        /// 自定义最多几秒：不循环、读得出长度的就是它自己的长度（用户："若非循环则自定义时长为最大s数"）。
        var customMax: Double { loopSeconds == nil ? (fullSeconds ?? maxCustomSeconds) : maxCustomSeconds }

        /// 从第几秒开始、录几秒。读不出的退回自定义的默认值。
        func resolve(_ length: Length) -> (start: Double, seconds: Double) {
            switch length {
            case .loop:
                if let loopSeconds { return (loopStart, loopSeconds) }
            case .full:
                if let fullSeconds { return (0, fullSeconds) }
            case let .custom(seconds):
                return (0, min(max(seconds.isFinite ? seconds : defaultSeconds, 0.5), customMax))
            }
            return (0, min(defaultSeconds, customMax))
        }
    }

    /// 上次选的帧率、码率（所有对话通用）；时长每张卡片从默认开始。
    static var savedFPS: FrameRate {
        get { UserDefaults.standard.string(forKey: "WidgetVideo.fps").flatMap(Double.init).flatMap(FrameRate.init(number:)) ?? .standard }
        set { UserDefaults.standard.set(newValue.label, forKey: "WidgetVideo.fps") }
    }

    static var savedQuality: Quality {
        get { UserDefaults.standard.string(forKey: "WidgetVideo.quality").flatMap(Quality.init(rawValue:)) ?? .standard }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "WidgetVideo.quality") }
    }

    struct Probe: Equatable, Sendable {
        var interactive: Bool
        var reasons: [String]
        var animated: Bool
        /// 一个循环几秒（几段循环周期的公倍数），从第 loopStart 秒起首尾接得上；没有循环或读不出是 nil。
        var loopSeconds: Double?
        var loopStart: Double = 0
        /// 只播一遍的动画多长（最晚结束的那个）；有循环的、读不出的是 nil。
        var fullSeconds: Double?

        var ok: Bool { !interactive && animated }

        init(interactive: Bool, reasons: [String] = [], animated: Bool, loopSeconds: Double? = nil, loopStart: Double = 0,
             fullSeconds: Double? = nil) {
            self.interactive = interactive; self.reasons = reasons; self.animated = animated
            self.loopSeconds = loopSeconds; self.loopStart = loopStart; self.fullSeconds = fullSeconds
        }

        init?(_ value: Any?) {
            guard let object = value as? [String: Any], let interactive = object["interactive"] as? Bool,
                  let animated = object["animated"] as? Bool else { return nil }
            self.interactive = interactive
            self.reasons = (object["reasons"] as? [Any])?.compactMap { $0 as? String } ?? []
            self.animated = animated
            func positive(_ key: String) -> Double? {
                (object[key] as? NSNumber).map(\.doubleValue).flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
            }
            self.loopSeconds = positive("loop")
            self.loopStart = positive("loopStart") ?? 0
            self.fullSeconds = positive("full")
        }
    }

    static func clampedSeconds(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return defaultSeconds }
        return min(max(seconds, 0.5), maxCustomSeconds)
    }

    /// 视频的像素大小：页面大小 × 屏幕倍数，长边不超过 1920；H.264 要偶数。
    static func pixelSize(for size: CGSize, screenScale: CGFloat) -> CGSize {
        let longest = max(size.width, size.height, 1)
        let scale = min(max(screenScale, 1), maxLongSide / longest)
        func even(_ value: CGFloat) -> CGFloat { max(2, (value * scale / 2).rounded(.down) * 2) }
        return CGSize(width: even(size.width), height: even(size.height))
    }

    /// 文件名（不带 .mp4）：去掉路径符号和开头的点，最多 40 个字；空的叫"动画"。
    static func baseName(_ raw: String?) -> String {
        var name = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(".mp4") { name = String(name.dropLast(4)) }
        name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        while name.hasPrefix(".") { name.removeFirst() }
        name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        return name.isEmpty ? "动画" : name
    }

    /// 录的时候放在 pageScript 前面：页面里的时钟换成假的。
    static let recordFlagScript = "window.__wxVideoRecord = true;"
    static let probeCall = "return await window.__wxVideo.probe(waitMS);"
    static let seekCall = "return await window.__wxVideo.seek(ms);"
    /// 录之前等图片、字体加载完（用真的计时器，假时钟不走）。
    static let readyScript = #"""
    const real = window.__wxReal;
    try {
      const pending = Array.from(document.images).filter((i) => !i.complete);
      if (pending.length) {
        await Promise.race([
          Promise.all(pending.map((i) => new Promise((r) => { i.addEventListener('load', r, { once: true }); i.addEventListener('error', r, { once: true }); }))),
          new Promise((r) => real.setTimeout(r, 1000))
        ]);
      }
      if (document.fonts && document.fonts.ready) { await Promise.race([document.fonts.ready, new Promise((r) => real.setTimeout(r, 1000))]); }
    } catch (e) {}
    return true;
    """#

    /// 放在页面最前面（文档开头注入）：记下页面登记的操作事件、计时器和 requestAnimationFrame；录的时候（`__wxVideoRecord`）换成假时钟。
    /// `probe(waitMS)` 回报能不能操作、会不会动、动画多长；`seek(ms)` 把页面拨到第 ms 毫秒（只在录的时候用）。
    static let pageScript = #"""
    (() => {
      if (window.__wxVideo) return;
      const record = window.__wxVideoRecord === true;
      const inputTypes = new Set(['click', 'dblclick', 'auxclick', 'contextmenu', 'mousedown', 'mouseup', 'mousemove', 'mouseover', 'mouseout',
        'mouseenter', 'mouseleave', 'pointerdown', 'pointerup', 'pointermove', 'pointerover', 'pointerout', 'pointerenter', 'pointerleave',
        'touchstart', 'touchmove', 'touchend', 'keydown', 'keyup', 'keypress', 'wheel', 'input', 'change', 'submit',
        'dragstart', 'drag', 'dragend', 'dragenter', 'dragover', 'dragleave', 'drop', 'gesturestart', 'gesturechange', 'gestureend']);
      const props = ['onclick', 'ondblclick', 'oncontextmenu', 'onmousedown', 'onmouseup', 'onmousemove', 'onmouseover', 'onmouseout',
        'onpointerdown', 'onpointerup', 'onpointermove', 'ontouchstart', 'ontouchmove', 'ontouchend', 'onkeydown', 'onkeyup', 'onkeypress',
        'onwheel', 'oninput', 'onchange', 'onsubmit', 'ondragstart', 'ondrop'];
      const controls = 'input, button, select, textarea, a[href], summary, video[controls], audio[controls], [contenteditable]:not([contenteditable="false"])';
      const smil = 'animate, animateTransform, animateMotion, animateColor, set';
      const triggered = /(click|mouse|touch|pointer|focus|activate|key|accesskey)/i;
      const seen = new Set();
      const add = EventTarget.prototype.addEventListener;
      EventTarget.prototype.addEventListener = function (type, listener, options) {
        const t = String(type).toLowerCase();
        if (listener && inputTypes.has(t)) seen.add(t);
        return add.call(this, type, listener, options);
      };
      // 放完就从列表里消失的 CSS 动画（没写 forwards），查的时候已经看不到了：开始时记一下。
      let cssSeen = false;
      add.call(window, 'animationstart', () => { cssSeen = true; }, true);
      const real = {
        setTimeout: window.setTimeout.bind(window), clearTimeout: window.clearTimeout.bind(window),
        setInterval: window.setInterval.bind(window), clearInterval: window.clearInterval.bind(window),
        requestAnimationFrame: window.requestAnimationFrame.bind(window),
      };
      window.__wxReal = real;
      const counts = { raf: 0, timeouts: 0 };
      const intervals = new Set();
      // 假时钟（录的时候）：计时器和 requestAnimationFrame 只在 seek 里按顺序叫。
      let now = 0, nextTimer = 1, nextFrame = 1, nextTick = 0;
      const timers = new Map(), frames = new Map();
      if (record) {
        window.setTimeout = function (fn, ms, ...args) { const id = nextTimer++; timers.set(id, { fn, args, at: now + Math.max(1, Number(ms) || 0), every: 0 }); return id; };
        window.setInterval = function (fn, ms, ...args) { const every = Math.max(1, Number(ms) || 0); const id = nextTimer++; timers.set(id, { fn, args, at: now + every, every }); return id; };
        window.clearTimeout = window.clearInterval = function (id) { timers.delete(id); };
        window.requestAnimationFrame = function (cb) { const id = nextFrame++; frames.set(id, cb); return id; };
        window.cancelAnimationFrame = function (id) { frames.delete(id); };
        const origin = Date.now();
        try { Object.defineProperty(performance, 'now', { value: () => now, configurable: true }); } catch (e) {}
        const RealDate = Date;
        function FakeDate(...a) {
          if (!new.target) return new RealDate(origin + now).toString();
          return a.length ? new RealDate(...a) : new RealDate(origin + now);
        }
        FakeDate.prototype = RealDate.prototype;
        FakeDate.now = () => origin + now;
        FakeDate.parse = RealDate.parse;
        FakeDate.UTC = RealDate.UTC;
        window.Date = FakeDate;
      } else {
        window.requestAnimationFrame = function (cb) { counts.raf++; return real.requestAnimationFrame(cb); };
        window.setTimeout = function (fn, ms, ...args) { counts.timeouts++; return real.setTimeout(fn, ms, ...args); };
        window.setInterval = function (fn, ms, ...args) { const id = real.setInterval(fn, ms, ...args); intervals.add(id); return id; };
        window.clearInterval = function (id) { intervals.delete(id); return real.clearInterval(id); };
      }
      // 计时器回调之间让页面的 Promise 接着跑完（MessageChannel 不受 setTimeout 4ms 下限影响）。
      const channel = new MessageChannel();
      const waiters = [];
      channel.port1.onmessage = () => { const r = waiters.shift(); if (r) r(); };
      const flush = () => new Promise((r) => { waiters.push(r); channel.port2.postMessage(0); });
      const fire = (fn, args) => {
        try { if (typeof fn === 'function') fn.apply(window, args || []); else (0, eval)(String(fn)); }
        catch (e) { console.error(e); }
      };
      const births = new WeakMap();
      const sync = (ms) => {
        const t = ms / 1000;
        for (const svg of document.querySelectorAll('svg')) {
          if (svg.ownerSVGElement) continue;
          if (!births.has(svg)) births.set(svg, t);
          try { svg.pauseAnimations(); svg.setCurrentTime(Math.max(0, t - births.get(svg))); } catch (e) {}
        }
        for (const a of (document.getAnimations ? document.getAnimations() : [])) {
          if (!births.has(a)) births.set(a, t);
          try { a.pause(); a.currentTime = Math.max(0, t - births.get(a)) * 1000; } catch (e) {}
        }
      };
      const interactiveReasons = () => {
        const out = [];
        if (seen.size) out.push('登记了操作事件（' + Array.from(seen).slice(0, 4).join('、') + '）');
        const control = document.querySelector(controls);
        if (control) out.push('页面上有能操作的控件（' + control.tagName.toLowerCase() + '）');
        const roots = [window, document, document.documentElement, document.body];
        let handled = roots.some((r) => r && props.some((p) => typeof r[p] === 'function'));
        if (!handled) {
          const all = document.querySelectorAll('body *');
          for (let i = 0; i < Math.min(all.length, 3000) && !handled; i++) handled = props.some((p) => typeof all[i][p] === 'function');
        }
        if (handled) out.push('页面上有点按处理（on… 属性）');
        for (const el of document.querySelectorAll(smil)) {
          if (triggered.test((el.getAttribute('begin') || '') + ';' + (el.getAttribute('end') || ''))) { out.push('SVG 动画要点按才开始'); break; }
        }
        return out;
      };
      // 动画多长：循环的几段周期找公倍数（2 秒和 3 秒 → 6 秒，首尾接得上），超过 1000 秒算读不出；只播一遍的取最晚结束。
      // JS 自己画的（canvas、requestAnimationFrame）读不出，页面代码可以写 window.wxLoopSeconds（一圈几秒）或 window.wxDurationSeconds（总共几秒）。
      const timing = () => {
        const loops = [];
        let finite = 0, starts = 0;
        for (const el of document.querySelectorAll(smil)) {
          let start = 0, dur = NaN;
          try { start = el.getStartTime(); } catch (e) { start = 0; }
          try { dur = el.getSimpleDuration(); } catch (e) { dur = NaN; }
          if (!(dur > 0) || !isFinite(dur)) continue;
          const rc = (el.getAttribute('repeatCount') || '').trim(), rd = (el.getAttribute('repeatDur') || '').trim();
          if (rc === 'indefinite' || rd === 'indefinite') { loops.push(dur); starts = Math.max(starts, isFinite(start) ? start : 0); }
          else { const n = parseFloat(rc); finite = Math.max(finite, start + dur * (n > 0 ? n : 1)); }
        }
        for (const a of (document.getAnimations ? document.getAnimations() : [])) {
          const e = a.effect;
          if (!e || !e.getComputedTiming) continue;
          const t = e.getComputedTiming(), spec = e.getTiming ? e.getTiming() : {};
          const dur = (Number(t.duration) || 0) / 1000, delay = (Number(t.delay) || 0) / 1000;
          if (!(dur > 0)) continue;
          if (isFinite(t.endTime)) finite = Math.max(finite, t.endTime / 1000);
          else { loops.push(String(spec.direction || t.direction || '').indexOf('alternate') >= 0 ? dur * 2 : dur); starts = Math.max(starts, delay); }
        }
        const declaredLoop = Number(window.wxLoopSeconds), declaredFull = Number(window.wxDurationSeconds);
        if (declaredLoop > 0 && isFinite(declaredLoop)) loops.push(declaredLoop);
        else if (declaredFull > 0 && isFinite(declaredFull)) finite = Math.max(finite, declaredFull);
        if (loops.length) {
          const longest = Math.max(...loops);
          for (let k = 1; k * longest <= 1000 + 1e-6; k++) {
            const total = k * longest;
            if (loops.every((p) => { const n = Math.round(total / p); return n >= 1 && Math.abs(total - n * p) < 0.005; })) {
              return { loop: Math.round(total * 1000) / 1000, loopStart: Math.max(starts, finite), full: null };
            }
          }
          return { loop: null, loopStart: 0, full: null };
        }
        return { loop: null, loopStart: 0, full: finite > 0 ? finite : null };
      };
      window.__wxVideo = {
        async probe(waitMS) {
          const reasons = interactiveReasons();
          const hasSmil = Array.from(document.querySelectorAll(smil)).some((el) => !triggered.test(el.getAttribute('begin') || ''));
          const anims = document.getAnimations ? document.getAnimations() : [];
          const hasCss = cssSeen || anims.some((a) => a.playState === 'running' || (a.playState === 'paused' && record));
          let script = false;
          if (record) {
            script = frames.size > 0 || timers.size > 0;
          } else if (!reasons.length && !hasSmil && !hasCss) {
            const r0 = counts.raf, t0 = counts.timeouts;
            await new Promise((r) => real.setTimeout(r, Math.max(0, Number(waitMS) || 0)));
            script = counts.raf - r0 >= 3 || counts.timeouts - t0 >= 2 || intervals.size > 0;
          }
          const t = timing();
          return { interactive: reasons.length > 0, reasons, animated: hasSmil || hasCss || script, loop: t.loop, loopStart: t.loopStart, full: t.full };
        },
        // 拨到第 target 毫秒：中间的计时器按时间先后叫；requestAnimationFrame 和真的屏幕一样每 1/60 秒叫一轮
        // （按"每帧挪几像素"写的动画，速度和在聊天里看到的一样），视频每秒几帧都一样。
        async seek(target) {
          if (!record) return false;
          target = Math.max(now, Number(target) || 0);
          const runTimers = async (upTo) => {
            for (let guard = 0; guard < 5000; guard++) {
              let id = 0, best = null;
              for (const [key, timer] of timers) { if (timer.at <= upTo && (!best || timer.at < best.at)) { best = timer; id = key; } }
              if (!best) break;
              now = Math.max(now, best.at);
              if (best.every) best.at += best.every; else timers.delete(id);
              fire(best.fn, best.args);
              await flush();
            }
          };
          while (nextTick <= target + 1e-6) {
            await runTimers(nextTick);
            now = Math.max(now, nextTick);
            if (frames.size) {
              const list = Array.from(frames.values());
              frames.clear();
              for (const cb of list) fire(cb, [now]);
              await flush();
            }
            nextTick += 1000 / 60;
          }
          await runTimers(target);
          now = target;
          sync(now);
          return true;
        },
      };
    })();
    """#
}

enum WidgetVideoError: Error, Equatable {
    case unavailable
    case busy
    case loadFailed
    case interactive([String])
    case notAnimated
    case pageFailed
    case snapshotFailed
    case encodeFailed(String)
    case cancelled

    var code: String {
        switch self {
        case .unavailable: return "video_unavailable"
        case .busy: return "video_busy"
        case .loadFailed: return "load_failed"
        case .interactive: return "not_video_interactive"
        case .notAnimated: return "not_video_static"
        case .pageFailed: return "page_failed"
        case .snapshotFailed: return "snapshot_failed"
        case .encodeFailed: return "encode_failed"
        case .cancelled: return "cancelled"
        }
    }

    /// 卡片下面那一行放得下的一句。
    var shortMessage: String {
        switch self {
        case .unavailable: return "现在录不了，稍后再试"
        case .busy: return "正在导出另一个视频"
        case .loadFailed: return "页面没加载出来"
        case .interactive: return "能操作的动画不能转视频"
        case .notAnimated: return "页面不会动，不用转视频"
        case .pageFailed: return "页面出错了，没录完"
        case .snapshotFailed: return "没截到画面，没录完"
        case .encodeFailed: return "视频编码失败"
        case .cancelled: return "已取消"
        }
    }

    /// 给模型看的。
    var message: String {
        switch self {
        case let .interactive(reasons):
            return "这个页面能操作（\(reasons.joined(separator: "；"))），不能录成视频：只有自己会动、不用点按拖动的动画能录。"
        case .notAnimated:
            return "这个页面不会动（没有 SVG / CSS 动画，也没有在跑的计时器或 requestAnimationFrame），不用录成视频。"
        case let .encodeFailed(detail):
            return "视频编码失败" + (detail.isEmpty ? "。" : "：\(detail)")
        case .cancelled:
            return "用户已停止，没有录完。"
        default:
            return shortMessage + "。"
        }
    }
}

/// 一次录制：屏幕外建一个和卡片一样加固的页面（断网、不留数据、不放行导航），换上假时钟，一帧一帧拨、截、编码。
@MainActor
final class WidgetVideoRecorder: NSObject, WKNavigationDelegate {
    struct Output {
        var url: URL
        var probe: WidgetVideo.Probe
        var pixelSize: CGSize
        var frames: Int
    }

    private var onLoad: ((Bool) -> Void)?
    private var webView: WKWebView?
    private var terminated = false

    /// 从第 start 秒（循环开始接得上的地方）起录 seconds 秒。
    func record(_ widget: JSWidgetStore.Widget, start: Double = 0, seconds: Double, fps: WidgetVideo.FrameRate,
                quality: WidgetVideo.Quality = .standard, darkMode: Bool,
                progress: @escaping @MainActor (Double) -> Void) async throws -> Output {
        await JavaScriptSandbox.prepareRules()
        guard JavaScriptSandbox.hasBlockRules, let window = JavaScriptSandbox.hostWindow() else { throw WidgetVideoError.unavailable }
        let size = CGSize(width: max(1, widget.width), height: max(1, widget.height))
        let webView = JavaScriptSandbox.makeWebView(size: size, darkMode: darkMode, handler: nil, libraries: widget.libraries,
                                                    startScripts: [WidgetVideo.recordFlagScript, WidgetVideo.pageScript])
        webView.navigationDelegate = self
        webView.isUserInteractionEnabled = false
        // 要挂在窗口里才画（不在窗口里截图是空白），放到屏幕外。
        webView.frame = CGRect(origin: CGPoint(x: -4096 - size.width, y: -4096 - size.height), size: size)
        window.addSubview(webView)
        self.webView = webView
        defer { tearDown() }

        let loaded = await JavaScriptSandbox.withTimeout(seconds: 15) { finish in
            self.onLoad = { ok in finish(ok) }
            webView.loadHTMLString(JavaScriptSandbox.pageHTML(body: widget.html, darkMode: darkMode), baseURL: nil)
        }
        switch loaded {
        case .finished(true): break
        case .cancelled: throw WidgetVideoError.cancelled
        default: throw WidgetVideoError.loadFailed
        }
        // 跑代码：时钟是假的，等计时器的代码会停在那里，不等它结束（最多等 1 秒）。
        let code = widget.code
        if !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let body = """
            const __wxUser = async () => {
            \(code)
            };
            await __wxUser();
            return null;
            """
            let ran = await JavaScriptSandbox.withTimeout(seconds: 1) { finish in
                webView.callAsyncJavaScript(body, arguments: [:], in: nil, in: .page) { _ in finish(true) }
            }
            if case .cancelled = ran { throw WidgetVideoError.cancelled }
        }
        try checkCancelled()
        _ = await JavaScriptSandbox.evaluate(JavaScriptSandbox.fitScript, in: webView)
        _ = await JavaScriptSandbox.evaluate(WidgetVideo.readyScript, in: webView)
        try checkCancelled()
        guard await JavaScriptSandbox.evaluate(WidgetVideo.seekCall, arguments: ["ms": 0], in: webView) as? Bool == true,
              let probe = WidgetVideo.Probe(await JavaScriptSandbox.evaluate(WidgetVideo.probeCall, arguments: ["waitMS": 0], in: webView)) else {
            throw terminated ? WidgetVideoError.pageFailed : WidgetVideoError.loadFailed
        }
        if probe.interactive { throw WidgetVideoError.interactive(probe.reasons) }
        if !probe.animated { throw WidgetVideoError.notAnimated }

        let screenScale = window.screen.scale
        let pixel = WidgetVideo.pixelSize(for: size, screenScale: screenScale)
        let width = Int(pixel.width), height = Int(pixel.height)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("widget-video-\(UUID().uuidString).mp4")
        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: url, fileType: .mp4) } catch {
            throw WidgetVideoError.encodeFailed(error.localizedDescription)
        }
        let bitrate = WidgetVideo.bitrate(width: width, height: height, fps: fps, quality: quality)
        let keyFrames = max(1, Int(fps.value.rounded()))
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: fps.value,
                AVVideoMaxKeyFrameIntervalKey: keyFrames * 2
            ]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ])
        guard writer.canAdd(input) else { throw WidgetVideoError.encodeFailed("") }
        writer.add(input)
        guard writer.startWriting() else { throw WidgetVideoError.encodeFailed(writer.error?.localizedDescription ?? "") }
        writer.startSession(atSourceTime: .zero)
        var finished = false
        defer {
            if !finished {
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: url)
            }
        }

        let frames = max(1, Int((seconds * fps.value).rounded()))
        let configuration = WKSnapshotConfiguration()
        configuration.rect = CGRect(origin: .zero, size: size)
        configuration.afterScreenUpdates = true
        configuration.snapshotWidth = NSNumber(value: Double(pixel.width / screenScale))
        let background = darkMode ? CGColor(red: 0x1c / 255, green: 0x1c / 255, blue: 0x1e / 255, alpha: 1) : CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        var lastPercent = -1
        for index in 0..<frames {
            try checkCancelled()
            try await waitUntilActive()
            let ms = (max(0, start) + Double(index) / fps.value) * 1000
            guard await JavaScriptSandbox.evaluate(WidgetVideo.seekCall, arguments: ["ms": ms], in: webView) as? Bool == true else {
                throw WidgetVideoError.pageFailed
            }
            let shot = await JavaScriptSandbox.withTimeout(seconds: 10) { finish in
                webView.takeSnapshot(with: configuration) { image, _ in finish(image) }
            }
            guard case let .finished(image?) = shot, let cgImage = image.cgImage else {
                if case .cancelled = shot { throw WidgetVideoError.cancelled }
                throw terminated ? WidgetVideoError.pageFailed : WidgetVideoError.snapshotFailed
            }
            try await waitForInput(input)
            guard let buffer = Self.pixelBuffer(from: cgImage, pool: adaptor.pixelBufferPool, width: width, height: height, background: background),
                  adaptor.append(buffer, withPresentationTime: fps.time(ofFrame: index)) else {
                throw WidgetVideoError.encodeFailed(writer.error?.localizedDescription ?? "")
            }
            let percent = (index + 1) * 100 / frames
            if percent != lastPercent {
                lastPercent = percent
                progress(Double(index + 1) / Double(frames))
            }
        }
        input.markAsFinished()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting { continuation.resume() }
        }
        guard writer.status == .completed else { throw WidgetVideoError.encodeFailed(writer.error?.localizedDescription ?? "") }
        finished = true
        return Output(url: url, probe: probe, pixelSize: pixel, frames: frames)
    }

    private func checkCancelled() throws {
        if Task.isCancelled { throw WidgetVideoError.cancelled }
    }

    /// App 在后台时网页不画画面：停下等回到前台再接着录。
    private func waitUntilActive() async throws {
        while UIApplication.shared.applicationState != .active {
            try checkCancelled()
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private func waitForInput(_ input: AVAssetWriterInput) async throws {
        var waited = 0
        while !input.isReadyForMoreMediaData {
            try checkCancelled()
            guard waited < 10_000 else { throw WidgetVideoError.encodeFailed("编码器一直没准备好") }
            try? await Task.sleep(for: .milliseconds(5))
            waited += 5
        }
    }

    private static func pixelBuffer(from image: CGImage, pool: CVPixelBufferPool?, width: Int, height: Int,
                                    background: CGColor) -> CVPixelBuffer? {
        var created: CVPixelBuffer?
        if let pool {
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &created)
        } else {
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &created)
        }
        guard let buffer = created else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
            return nil
        }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(background)
        context.fill(rect)
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        return buffer
    }

    private func tearDown() {
        guard let webView else { return }
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.removeFromSuperview()
        self.webView = nil
        onLoad = nil
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated { onLoad?(true); onLoad = nil }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { onLoad?(false); onLoad = nil }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { onLoad?(false); onLoad = nil }
    }

    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        MainActor.assumeIsolated { terminated = true; onLoad?(false); onLoad = nil }
    }

    nonisolated func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                             decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        MainActor.assumeIsolated {
            decisionHandler(JavaScriptSandbox.isOwnPageLoad(navigationAction) ? .allow : .cancel)
        }
    }
}

/// 录好存进对话文件夹（卡片按钮和 AI 工具共用），卡片下面那一行的状态。同一时间只录一个。
@MainActor
final class WidgetVideoExporter: ObservableObject {
    static let shared = WidgetVideoExporter()

    enum Phase: Equatable {
        case recording(Progress)
        case done(String)
        case failed(String)
    }

    /// 导出进度：做了几成，按到现在的速度估还要几秒（刚开始估不出是 nil）。
    struct Progress: Equatable {
        var fraction: Double
        var remaining: Double?
    }

    struct Output {
        var info: ConversationFileInfo
        var start: Double
        var seconds: Double
        var fps: WidgetVideo.FrameRate
        var quality: WidgetVideo.Quality
        var frames: Int
        var pixelSize: CGSize
        var durationMS: Int
    }

    /// 卡片导出的进度和结果，按 `key(sessionID:callID:)`。
    @Published private(set) var phases: [String: Phase] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    private(set) var busy = false

    static func key(sessionID: UUID, callID: String) -> String { sessionID.uuidString + "/" + callID }

    func export(_ widget: JSWidgetStore.Widget, options: WidgetVideo.Options, fileName: String?, source: ConversationFileSource,
                progress: @escaping @MainActor (Double) -> Void) async throws -> Output {
        guard !busy else { throw WidgetVideoError.busy }
        busy = true
        defer { busy = false }
        let started = CACurrentMediaTime()
        let span = WidgetVideo.Timing(widget).resolve(options.length)
        let recorded = try await WidgetVideoRecorder().record(widget, start: span.start, seconds: span.seconds, fps: options.fps,
                                                               quality: options.quality, darkMode: JSToolExecutor.currentDarkMode(),
                                                               progress: progress)
        defer { try? FileManager.default.removeItem(at: recorded.url) }
        let data: Data
        do { data = try Data(contentsOf: recorded.url) } catch { throw WidgetVideoError.encodeFailed(error.localizedDescription) }
        let name = try await Self.availableName(WidgetVideo.baseName(fileName ?? widget.title), sessionID: widget.sessionID)
        let info = try await ConversationFileStore.shared.write(data, sessionID: widget.sessionID, name: name, source: source, overwrite: false)
        return Output(info: info, start: span.start, seconds: span.seconds, fps: options.fps, quality: options.quality,
                      frames: recorded.frames, pixelSize: recorded.pixelSize, durationMS: Int((CACurrentMediaTime() - started) * 1000))
    }

    /// 不覆盖已有的：动画.mp4、动画 2.mp4……
    static func availableName(_ base: String, sessionID: UUID) async throws -> String {
        for number in 1...500 {
            let name = number == 1 ? "\(base).mp4" : "\(base) \(number).mp4"
            let checked = try ConversationFiles.validatedPath(name)
            if await ConversationFileStore.shared.info(sessionID: sessionID, name: checked) == nil { return checked }
        }
        return try ConversationFiles.validatedPath("\(base) \(UUID().uuidString.prefix(6)).mp4")
    }

    /// 还要几秒：做了一成以上、或者已经过了 2 秒，按到现在的速度估；之前估不准，给 nil。
    static func remaining(fraction: Double, elapsed: Double) -> Double? {
        guard fraction > 0.001, fraction < 1, elapsed >= 2 || fraction >= 0.1 else { return nil }
        return elapsed / fraction * (1 - fraction)
    }

    /// 卡片下面的菜单里点"开始导出"。
    func start(_ widget: JSWidgetStore.Widget, options: WidgetVideo.Options) {
        let key = Self.key(sessionID: widget.sessionID, callID: widget.callID)
        guard tasks[key] == nil else { return }
        guard !busy else {
            phases[key] = .failed(WidgetVideoError.busy.shortMessage)
            return
        }
        phases[key] = .recording(Progress(fraction: 0, remaining: nil))
        let began = CACurrentMediaTime()
        tasks[key] = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let output = try await self.export(widget, options: options, fileName: nil, source: .user) { value in
                    self.phases[key] = .recording(Progress(fraction: value,
                                                           remaining: Self.remaining(fraction: value, elapsed: CACurrentMediaTime() - began)))
                }
                self.phases[key] = .done(output.info.name)
            } catch WidgetVideoError.cancelled {
                self.phases[key] = nil
            } catch let error as WidgetVideoError {
                self.phases[key] = .failed(error.shortMessage)
            } catch let error as ConversationFileError {
                self.phases[key] = .failed(error.message)
            } catch {
                self.phases[key] = .failed("导出失败")
            }
            self.tasks[key] = nil
        }
    }

    func cancel(sessionID: UUID, callID: String) {
        tasks[Self.key(sessionID: sessionID, callID: callID)]?.cancel()
    }
}

extension ToolDefinition {
    static let recordWidgetVideo = ToolDefinition(
        name: "record_widget_video",
        description: """
        把这个对话里 run_javascript 做好的动画录成 .mp4 视频，存进这个对话的文件夹（聊天里显示成文件卡片，用户能播放、分享）。\
        只有自己会动、不用操作的动画能录（像一段视频：自己从头播到尾或循环播放）；页面里有按钮、输入框、链接，登记了点按、拖动、按键事件，或者 SVG 动画要点了才开始，都算能交互，不能录；不会动的图也不能录。\
        run_javascript 出画面的结果里 widget.video_ok 为 true 的才能录。一帧一帧算出来的（不掉帧），比视频本身花的时间长，用户可以停。\
        不写 seconds 时：循环动画录一个循环（几段循环周期的公倍数，首尾接得上，结果里 widget.video_loop_seconds），只播一遍的录完整（widget.video_seconds）；两个都没有的读不出长度，一定要写 seconds。\
        用户要把能交互的做成视频：先用 run_javascript 做一个不用操作、自己播放的版本，再录那个。
        """,
        parameters: [
            "type": .string("object"),
            "properties": .object([
                "purpose": purposeParameter,
                "user_message": userMessageParameter,
                "widget": .object([
                    "type": .string("string"),
                    "description": .string("要录的那次 run_javascript 调用的 call_id 或 tool_ref。")
                ]),
                "seconds": .object([
                    "type": .string("number"),
                    "description": .string("可选。录多少秒，最多 1000；不写就录一个循环或完整的动画（读不出长度的必须写）。")
                ]),
                "fps": .object([
                    "type": .string("number"),
                    "enum": .array([.number(23.976), .number(24), .number(25), .number(30), .number(60)]),
                    "description": .string("可选。每秒几帧，默认 30。")
                ]),
                "quality": .object([
                    "type": .string("string"),
                    "enum": .array(WidgetVideo.Quality.allCases.map { .string($0.rawValue) }),
                    "description": .string("可选。码率，默认标准；每档是前一档的两倍，文件也大一倍。")
                ]),
                "file_name": .object([
                    "type": .string("string"),
                    "description": .string("可选。文件名（不用写 .mp4），默认用小部件的标题；同名的不覆盖，自动加编号。")
                ])
            ]),
            "required": .array([.string("purpose"), .string("user_message"), .string("widget")]),
            "additionalProperties": .bool(false)
        ]
    )
}

/// record_widget_video 的执行（文件工具那一套里分过来，权限组"改文件"）。
enum WidgetVideoTool {
    static func execute(_ toolCall: ToolCall, object: [String: Any], session: ChatSession) async -> ToolResult {
        guard let raw = (object["widget"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return failure(toolCall, code: "invalid_arguments", error: "缺少 widget。", guidance: "widget 填那次 run_javascript 的 call_id 或 tool_ref。")
        }
        // 参数先取成能跨线程的值，小部件记录、录制都在主线程上。
        let seconds = (object["seconds"] as? NSNumber)?.doubleValue
        let fps = (object["fps"] as? NSNumber).flatMap { WidgetVideo.FrameRate(number: $0.doubleValue) } ?? .standard
        let quality = (object["quality"] as? String).flatMap {
            WidgetVideo.Quality(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines))
        } ?? .standard
        let fileName = (object["file_name"] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        return await record(toolCall, raw: raw, seconds: seconds, fps: fps, quality: quality, fileName: fileName, session: session)
    }

    @MainActor
    private static func record(_ toolCall: ToolCall, raw: String, seconds: Double?, fps: WidgetVideo.FrameRate,
                               quality: WidgetVideo.Quality, fileName: String?, session: ChatSession) async -> ToolResult {
        let callID = JSEditResolver.resolveReplaces(raw, session: session)
        guard let widget = JSWidgetStore.shared.widget(sessionID: session.id, callID: callID), widget.kind != .none else {
            return failure(toolCall, code: "widget_not_found", error: "\(raw.prefix(40)) 不是这个对话里画出来的小部件或图。",
                           guidance: "widget 填出了画面的那次 run_javascript 的 call_id 或 tool_ref。")
        }
        let timing = WidgetVideo.Timing(widget)
        let length: WidgetVideo.Length
        if let seconds {
            length = .custom(seconds)
        } else if timing.loopSeconds != nil {
            length = .loop
        } else if timing.fullSeconds != nil {
            length = .full
        } else {
            return failure(toolCall, code: "video_length_unknown",
                           error: "读不出这个动画多长（JS 自己画的动画没写 window.wxLoopSeconds 或 window.wxDurationSeconds）。",
                           guidance: "写 seconds 说录几秒；以后做循环动画时在代码里写 window.wxLoopSeconds = 一圈的秒数。")
        }
        do {
            let output = try await WidgetVideoExporter.shared.export(widget, options: WidgetVideo.Options(length: length, fps: fps, quality: quality),
                                                                     fileName: fileName, source: .ai) { _ in }
            return ToolResult(toolCallID: toolCall.id, name: toolCall.name, content: JSToolExecutor.jsonString([
                "ok": true,
                "written": [ConversationFileTool.fileJSON(output.info, path: output.info.name)],
                "start": output.start,
                "seconds": output.seconds,
                "fps": Double(output.fps.label) ?? output.fps.value,
                "quality": output.quality.rawValue,
                "frames": output.frames,
                "width": Int(output.pixelSize.width),
                "height": Int(output.pixelSize.height),
                "duration_ms": output.durationMS,
                "note": "已存进对话文件夹，聊天里显示成文件卡片；用户点开能播放、分享。回答里说一下存了哪个文件就行。"
            ]))
        } catch let error as WidgetVideoError {
            let guidance: String
            switch error {
            case .interactive:
                guidance = "要录视频，先用 run_javascript 做一个不用操作、自己播放的版本（去掉按钮、输入框和点按、拖动、按键事件），再录那个；或者告诉用户这个能交互的不能转。"
            case .notAnimated:
                guidance = "不会动的图不用录视频，可以直接给用户看图。"
            case .cancelled:
                guidance = "用户已停止，不要再重试。"
            case .busy:
                guidance = "等一会儿再录，或者告诉用户先等另一个视频导出完。"
            default:
                guidance = "可以再试一次；还不行就告诉用户没录成。"
            }
            return failure(toolCall, code: error.code, error: error.message, guidance: guidance)
        } catch let error as ConversationFileError {
            return failure(toolCall, code: error.code, error: error.message, guidance: "换个 file_name 再试。")
        } catch {
            return failure(toolCall, code: "video_failed", error: error.localizedDescription, guidance: "可以再试一次；还不行就告诉用户没录成。")
        }
    }

    private static func failure(_ toolCall: ToolCall, code: String, error: String, guidance: String) -> ToolResult {
        ToolResult(toolCallID: toolCall.id, name: toolCall.name, content: JSToolExecutor.jsonString([
            "ok": false, "error_code": code, "error": error, "guidance": guidance
        ]))
    }
}
