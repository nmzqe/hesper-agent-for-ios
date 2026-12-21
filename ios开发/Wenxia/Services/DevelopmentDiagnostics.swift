import Foundation
import QuartzCore
#if DEBUG
import os
#endif

/// Performance diagnostics only. Cache contents, reveal clocks, model capability
/// detection and error reporting are functional state and never use these flags.
enum DevelopmentProbe: Int, CaseIterable, Sendable {
    case sessionSwitch, presentation, listLayout, scrollGeometry, markdownLayout, streaming, network
    /// 第 282 条：卡顿记录（`StallRecorder`）。排在最后，存下的开关位不变。
    case mainThreadStall

    var bit: UInt64 { 1 << UInt64(rawValue) }
    var name: String {
        switch self {
        case .sessionSwitch: "sessionSwitch"
        case .presentation: "presentation"
        case .listLayout: "listLayout"
        case .scrollGeometry: "scrollGeometry"
        case .markdownLayout: "markdownLayout"
        case .streaming: "streaming"
        case .network: "network"
        case .mainThreadStall: "mainThreadStall"
        }
    }
}

enum DevelopmentDiagnostics {
    static let sampleLimit = 4_000
    #if DEBUG
    static let preferences = DiagnosticPreferences()
    static var configuration: UInt64 { preferences.configuration }
    #else
    static var configuration: UInt64 { 0 }
    #endif

    @inline(__always)
    static func enabled(_ probe: DevelopmentProbe) -> Bool {
        configuration & probe.bit != 0
    }

    /// SwiftUI may ask for layout off-main. Diagnostic arrays/counters below
    /// observe main-thread work only; they never participate in layout results.
    @inline(__always)
    static func records(_ probe: DevelopmentProbe) -> Bool {
        enabled(probe) && Thread.isMainThread
    }

    struct Stamp {
        let configuration: UInt64
        let started: CFTimeInterval
    }

    static func start(_ probe: DevelopmentProbe) -> Stamp? {
        let state = configuration
        guard state & probe.bit != 0, Thread.isMainThread else { return nil }
        return Stamp(configuration: state, started: CACurrentMediaTime())
    }

    static func elapsed(_ stamp: Stamp?) -> Double? {
        guard let stamp, stamp.configuration == configuration, Thread.isMainThread else { return nil }
        return (CACurrentMediaTime() - stamp.started) * 1000
    }

    static func append<Value>(_ value: @autoclosure () -> Value, to values: inout [Value],
                              probe: DevelopmentProbe) {
        guard records(probe), values.count < sampleLimit else { return }
        values.append(value())
    }

    #if DEBUG
    @MainActor
    static func setEnabled(_ enabled: Bool, for probe: DevelopmentProbe) {
        var mask = preferences.configuration & DiagnosticPreferences.mask
        if enabled { mask |= probe.bit } else { mask &= ~probe.bit }
        if preferences.setMask(mask) { SessionSwitchDiagnostics.cancelCurrent() }
        StallRecorder.refresh()
    }

    @MainActor
    static func disableAll() {
        if preferences.setMask(0) { SessionSwitchDiagnostics.cancelCurrent() }
        StallRecorder.refresh()
    }
    #endif
}

#if DEBUG
/// One cached integer read under a lightweight lock; UserDefaults is accessed only on load
/// or a settings change. High bits invalidate spans across an off/on transition.
final class DiagnosticPreferences: @unchecked Sendable {
    static let key = "WenxiaDevelopmentDiagnostics.mask.v1"
    static let mask: UInt64 = (1 << DevelopmentProbe.allCases.count) - 1
    private let state: OSAllocatedUnfairLock<UInt64>
    private let writeLock = NSLock()
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard,
         arguments: [String] = ProcessInfo.processInfo.arguments,
         environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.defaults = defaults
        var mask = UInt64(truncatingIfNeeded: defaults.integer(forKey: Self.key)) & Self.mask
        var overridden = false
        // Explicit, exact list for isolated regressions or developer launches.
        // An empty list disables all; unknown names never enable a probe.
        if let names = environment["WENXIA_DIAGNOSTIC_PROBES"] {
            let selected = Set(names.split(separator: ",").map(String.init))
            mask = DevelopmentProbe.allCases.reduce(0) { $0 | (selected.contains($1.name) ? $1.bit : 0) }
            overridden = true
        }
        for (probe, argument, variable) in [
            (DevelopmentProbe.sessionSwitch, "-WenxiaSessionSwitchProbe", "WENXIA_SESSION_SWITCH_PROBE"),
            (.presentation, "-WenxiaPresentationDiagnostics", "WENXIA_PRESENTATION_DIAGNOSTICS")
        ] {
            let index = arguments.lastIndex(of: argument)
            let argumentValue = index.flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
            let value = argumentValue ?? environment[variable]
            guard value == "0" || value == "1" else { continue }
            if value == "1" { mask |= probe.bit } else { mask &= ~probe.bit }
            overridden = true
        }
        state = OSAllocatedUnfairLock(initialState: mask)
        if overridden { defaults.set(Int(mask), forKey: Self.key) }
    }

    var configuration: UInt64 { state.withLock { $0 } }

    @discardableResult
    func setMask(_ mask: UInt64) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        let old = configuration
        let nextMask = mask & Self.mask
        guard old & Self.mask != nextMask else { return false }
        defaults.set(Int(nextMask), forKey: Self.key)
        state.withLock { $0 = ((old & ~Self.mask) &+ (Self.mask + 1)) | nextMask }
        return true
    }
}
#endif

/// 第 282 条（11-28 用户："总会有检测不出来的莫名笑卡顿 比如打开用量统计……总是有250-350ms的卡顿 但是日志没有记录"）：卡顿记录。
/// 诊断开关里打开后，每帧看一眼主线程：两帧隔了 100ms 以上，就记一笔（什么时候、卡了多久、卡之前最近一次在做什么、
/// 隔了多久）。系统卡顿报告只记 250ms 以上的那种（技术原则第 28 条），100～250ms 这一段只能靠这里。
/// 关着时不建每帧的钟、`mark` 一进来就返回（技术原则第 35 条）；开着时 App 在后台、没在前台活动不记。
/// 记录写进 Documents/Diagnostics/Stalls/stalls.jsonl（一行一笔，超过 512KB 留后一半），诊断开关页列最近 20 笔。
/// 第 325 条（12-12 用户："卡顿我手机上真的无法重现 咋办"）：开着时另有 `StallStackSampler` 在卡住期间抓主线程的调用栈，
/// 记够一笔的那次连栈一起写进同目录 stacks.jsonl（超过 4MB 留后一半），拉回电脑用 `scripts/stall-stacks.py` 看卡在哪。
@MainActor
enum StallRecorder {
    struct Record: Codable, Sendable, Equatable {
        let at: Date
        /// 两帧隔了多久。
        let ms: Int
        /// 卡之前最近一次 `mark` 的是什么、离卡住开始隔了多久。
        let after: String?
        let afterMS: Int?
    }

    /// 卡住期间抓到的调用栈：`frames` 是去重后的每一帧（"库 0x库内偏移 符号"），`samples` 每次抓的栈（叶子在前，存 `frames` 的下标）。
    struct StackRecord: Codable, Sendable, Equatable {
        let at: Date
        let ms: Int
        let after: String?
        let frames: [String]
        let samples: [[Int]]
    }

    static let thresholdMS = 100.0
    nonisolated static let fileByteLimit = 512 * 1024
    nonisolated static let stackFileByteLimit = 4 * 1024 * 1024
    #if DEBUG
    private(set) static var recent: [Record] = []
    private static var link: CADisplayLink?
    private static var last: CFTimeInterval = 0
    private static var lastMark: (name: String, at: CFTimeInterval)?
    private static var appActive = true
    /// 第 330 条：开过一次钟以后再开，就是切回前台（或打开了卡顿记录开关）。
    private static var startedBefore = false
    private static var sampler: StallStackSampler?
    private static let ticker = Ticker()
    private static let writer = DispatchQueue(label: "local.wenxia.stall-recorder", qos: .utility)
    private static let log = Logger(subsystem: "local.wenxia.app", category: "Stall")
    #endif

    static var file: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Diagnostics/Stalls/stalls.jsonl")
    }

    static var stackFile: URL { file.deletingLastPathComponent().appendingPathComponent("stacks.jsonl") }

    /// 记一下"现在在做什么"（打开侧栏、打开用量统计……），之后的卡顿会带上它。
    static func mark(_ name: StaticString) {
        #if DEBUG
        guard link != nil else { return }
        lastMark = ("\(name)", CACurrentMediaTime())
        #endif
    }

    static func setAppActive(_ active: Bool) {
        #if DEBUG
        appActive = active
        refresh()
        #endif
    }

    /// 按开关和前后台开 / 停每帧的钟。
    static func refresh() {
        #if DEBUG
        let on = DevelopmentDiagnostics.enabled(.mainThreadStall) && appActive
        if on, link == nil {
            let display = CADisplayLink(target: ticker, selector: #selector(Ticker.tick(_:)))
            display.add(to: .main, forMode: .common)
            link = display
            sampler = StallStackSampler()
            // 第 330 条（用户："从后台切回来 会卡住一会 但是不触发卡顿日志"）：原来从第一帧才开始算，切回来到第一帧之间卡多久都不记。
            // 切回前台从这一刻算起、标"切回前台"；第一次开 App 照旧从第一帧算（开屏加载不算卡顿）。
            if startedBefore {
                let now = CACurrentMediaTime()
                last = now
                _ = sampler?.beat(now)
                lastMark = ("切回前台", now)
            } else {
                last = 0
            }
            startedBefore = true
        } else if !on, let display = link {
            display.invalidate()
            link = nil
            last = 0
            lastMark = nil
            sampler?.stop()
            sampler = nil
        }
        #endif
    }

    #if DEBUG
    static var isRunning: Bool { link != nil }
    static var isSampling: Bool { sampler != nil }

    fileprivate static func tick() {
        let now = CACurrentMediaTime()
        // 每帧报到一次；拿回的是上一帧以来抓到的栈（没卡就是空的）。
        let samples = sampler?.beat(now) ?? []
        defer { last = now }
        guard last > 0 else { return }
        let gap = (now - last) * 1000
        guard gap >= thresholdMS else { return }
        let stallStart = now - gap / 1000
        let mark = lastMark
        let record = Record(at: Date(), ms: Int(gap.rounded()), after: mark?.name,
                            afterMS: mark.map { Int(((stallStart - $0.at) * 1000).rounded()) })
        recent.append(record)
        if recent.count > 50 { recent.removeFirst(recent.count - 50) }
        log.notice("stall \(record.ms, privacy: .public)ms after \(record.after ?? "-", privacy: .public) +\(record.afterMS ?? -1, privacy: .public)ms")
        let url = file
        let stackURL = stackFile
        writer.async {
            append(record, to: url, limit: fileByteLimit)
            guard !samples.isEmpty else { return }
            let (frames, indexed) = StallStackSampler.symbolize(samples)
            append(StackRecord(at: record.at, ms: record.ms, after: record.after, frames: frames, samples: indexed),
                   to: stackURL, limit: stackFileByteLimit)
        }
    }

    /// 文件里最近的几笔（新的在前）。诊断页打开时读一次。
    static func loadRecent(_ count: Int) -> [Record] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return text.split(separator: "\n").suffix(count).reversed()
            .compactMap { try? decoder.decode(Record.self, from: Data($0.utf8)) }
    }

    /// 栈文件里最近的几笔（新的在前）。回归用。
    static func loadRecentStacks(_ count: Int) -> [StackRecord] {
        guard let text = try? String(contentsOf: stackFile, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return text.split(separator: "\n").suffix(count).reversed()
            .compactMap { try? decoder.decode(StackRecord.self, from: Data($0.utf8)) }
    }

    static func clear() {
        recent = []
        let urls = [file, stackFile]
        writer.async { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
    }

    /// 等写完（回归用）。
    static func flush() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.async { continuation.resume() }
        }
    }

    nonisolated private static func append<Value: Encodable>(_ record: Value, to url: URL, limit: Int) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard var line = try? encoder.encode(record) else { return }
        line.append(0x0A)
        let manager = FileManager.default
        try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
            try? handle.close()
        } else {
            try? line.write(to: url)
        }
        // 超过上限留后一半（按整行切）。
        guard let size = (try? manager.attributesOfItem(atPath: url.path)[.size] as? Int), size > limit,
              let data = try? Data(contentsOf: url) else { return }
        let tail = data.suffix(from: data.count / 2)
        guard let newline = tail.firstIndex(of: 0x0A) else { return }
        try? Data(tail[(newline + 1)...]).write(to: url, options: .atomic)
    }

    private final class Ticker: NSObject {
        @objc func tick(_ link: CADisplayLink) {
            MainActor.assumeIsolated { StallRecorder.tick() }
        }
    }
    #endif
}

#if DEBUG
/// 第 325 条：卡住时抓主线程的调用栈（只在卡顿记录开着、App 在前台时存在，和每帧的钟同生同灭）。
/// 一个后台线程每 10ms 看一眼主线程上次每帧报到是什么时候；隔了 50ms 还没报到，就把主线程暂停一下、
/// 读出它的调用栈、马上放开，最多攒 30 次。主线程下一次报到时把攒的取走：这次卡够了 100ms 就连记录一起存，不够就扔掉。
/// 暂停期间只读寄存器和主线程栈上的数，不分配内存、不加锁、不碰泛型类型（主线程这时可能正拿着内存分配或 Swift 运行时的锁，
/// 去要就会互相等死）。翻成函数名在放开以后、写文件的后台队列上做。
final class StallStackSampler: @unchecked Sendable {
    static let intervalMicroseconds: useconds_t = 10_000
    static let stuckMS = 50.0
    static let sampleLimit = 30
    static let depthLimit = 128

    private struct State {
        var lastBeat: CFTimeInterval = 0
        var stopped = false
        var samples: [[UInt]] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let mainThread: thread_act_t
    private let stackLow: UInt
    private let stackHigh: UInt
    /// 暂停期间用的两块内存，先分好。
    private let registers: UnsafeMutableRawPointer
    private let frames: UnsafeMutableRawPointer
    #if arch(arm64)
    private let stateWords = MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size
    private let pcOffset = MemoryLayout<arm_thread_state64_t>.offset(of: \.__pc) ?? 0
    private let lrOffset = MemoryLayout<arm_thread_state64_t>.offset(of: \.__lr) ?? 0
    private let fpOffset = MemoryLayout<arm_thread_state64_t>.offset(of: \.__fp) ?? 0
    #endif

    /// 在主线程上建。
    init() {
        mainThread = mach_thread_self()
        let me = pthread_self()
        stackHigh = UInt(bitPattern: pthread_get_stackaddr_np(me))
        stackLow = stackHigh - UInt(pthread_get_stacksize_np(me))
        registers = .allocate(byteCount: 1_024, alignment: 16)
        frames = .allocate(byteCount: Self.depthLimit * MemoryLayout<UInt>.size, alignment: 16)
        let thread = Thread { [self] in run() }
        thread.name = "local.wenxia.stall-sampler"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    deinit {
        registers.deallocate()
        frames.deallocate()
        mach_port_deallocate(mach_task_self_, mainThread)
    }

    func stop() {
        state.withLock { $0.stopped = true; $0.samples = [] }
    }

    /// 主线程每帧调一次：记下报到时间，取走上次报到以来抓到的栈。
    func beat(_ now: CFTimeInterval) -> [[UInt]] {
        state.withLock { state in
            state.lastBeat = now
            guard !state.samples.isEmpty else { return [] }
            defer { state.samples = [] }
            return state.samples
        }
    }

    private func run() {
        while true {
            usleep(Self.intervalMicroseconds)
            let beat = state.withLock { $0.stopped ? -1 : $0.lastBeat }
            if beat < 0 { return }
            guard beat > 0, (CACurrentMediaTime() - beat) * 1000 >= Self.stuckMS else { continue }
            let depth = capture()
            guard depth > 0 else { continue }
            let stack = (0..<depth).map { frames.load(fromByteOffset: $0 * MemoryLayout<UInt>.size, as: UInt.self) }
            state.withLock { state in
                // 抓的时候主线程已经报到过了：这一张不属于这次卡顿。
                guard !state.stopped, state.lastBeat == beat, state.samples.count < Self.sampleLimit else { return }
                state.samples.append(stack)
            }
        }
    }

    /// 暂停主线程、读栈、放开。返回读到几帧（叶子在前：当前指令、返回地址、再顺着栈帧往上）。
    private func capture() -> Int {
        #if arch(arm64)
        guard thread_suspend(mainThread) == KERN_SUCCESS else { return 0 }
        defer { thread_resume(mainThread) }
        var count = mach_msg_type_number_t(stateWords)
        let words = registers.assumingMemoryBound(to: natural_t.self)
        guard thread_get_state(mainThread, thread_state_flavor_t(ARM_THREAD_STATE64), words, &count) == KERN_SUCCESS
        else { return 0 }
        let step = MemoryLayout<UInt>.size
        frames.storeBytes(of: Self.strip(registers.load(fromByteOffset: pcOffset, as: UInt.self)), as: UInt.self)
        var depth = 1
        let lr = Self.strip(registers.load(fromByteOffset: lrOffset, as: UInt.self))
        var fp = registers.load(fromByteOffset: fpOffset, as: UInt.self)
        var first = true
        // 只读主线程自己的栈范围以内、按 8 对齐、一帧比一帧高的地址，读不到坏内存。
        while depth < Self.depthLimit, fp >= stackLow, fp <= stackHigh &- 16, fp & 0x7 == 0,
              let frame = UnsafeRawPointer(bitPattern: fp) {
            let next = frame.load(as: UInt.self)
            let back = Self.strip(frame.load(fromByteOffset: step, as: UInt.self))
            // 当前函数还没把返回地址存进栈帧时，调用它的那一层只在 lr 里。
            if first, lr != 0, lr != back {
                frames.storeBytes(of: lr, toByteOffset: depth * step, as: UInt.self)
                depth += 1
            }
            first = false
            guard back != 0, depth < Self.depthLimit else { break }
            frames.storeBytes(of: back, toByteOffset: depth * step, as: UInt.self)
            depth += 1
            guard next > fp else { break }
            fp = next
        }
        return depth
        #else
        return 0
        #endif
    }

    /// 返回地址高位可能带指针签名，去掉。
    @inline(__always)
    private static func strip(_ address: UInt) -> UInt {
        #if targetEnvironment(simulator)
        address & 0x0000_7FFF_FFFF_FFFF
        #else
        address & 0x0000_000F_FFFF_FFFF
        #endif
    }

    /// 翻成"库名 0x库内偏移 符号"，同一个地址只翻一次。返回地址减 1 再查，落在发起调用的那个函数里。
    /// 手机上系统库的内部函数查到的是它前面最近的公开名字，库内偏移可以拿回电脑用对应系统版本的符号重新翻。
    static func symbolize(_ samples: [[UInt]]) -> (frames: [String], samples: [[Int]]) {
        var index: [UInt: Int] = [:]
        var frames: [String] = []
        let indexed = samples.map { stack in
            stack.enumerated().map { position, address in
                let lookup = position == 0 ? address : address &- 1
                if let known = index[lookup] { return known }
                var text = "? 0x" + String(lookup, radix: 16)
                var info = Dl_info()
                if dladdr(UnsafeRawPointer(bitPattern: lookup), &info) != 0 {
                    let image = info.dli_fname.map { (String(cString: $0) as NSString).lastPathComponent } ?? "?"
                    text = image + " 0x" + String(lookup &- UInt(bitPattern: info.dli_fbase), radix: 16)
                    if let symbol = info.dli_sname { text += " " + String(cString: symbol) }
                }
                index[lookup] = frames.count
                frames.append(text)
                return frames.count - 1
            }
        }
        return (frames, indexed)
    }
}
#endif
