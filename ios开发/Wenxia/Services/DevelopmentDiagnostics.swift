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

    static let thresholdMS = 100.0
    nonisolated static let fileByteLimit = 512 * 1024
    #if DEBUG
    private(set) static var recent: [Record] = []
    private static var link: CADisplayLink?
    private static var last: CFTimeInterval = 0
    private static var lastMark: (name: String, at: CFTimeInterval)?
    private static var appActive = true
    private static let ticker = Ticker()
    private static let writer = DispatchQueue(label: "local.wenxia.stall-recorder", qos: .utility)
    private static let log = Logger(subsystem: "local.wenxia.app", category: "Stall")
    #endif

    static var file: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Diagnostics/Stalls/stalls.jsonl")
    }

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
            last = 0
        } else if !on, let display = link {
            display.invalidate()
            link = nil
            last = 0
            lastMark = nil
        }
        #endif
    }

    #if DEBUG
    static var isRunning: Bool { link != nil }

    fileprivate static func tick() {
        let now = CACurrentMediaTime()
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
        writer.async { append(record, to: url) }
    }

    /// 文件里最近的几笔（新的在前）。诊断页打开时读一次。
    static func loadRecent(_ count: Int) -> [Record] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return text.split(separator: "\n").suffix(count).reversed()
            .compactMap { try? decoder.decode(Record.self, from: Data($0.utf8)) }
    }

    static func clear() {
        recent = []
        let url = file
        writer.async { try? FileManager.default.removeItem(at: url) }
    }

    /// 等写完（回归用）。
    static func flush() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.async { continuation.resume() }
        }
    }

    nonisolated private static func append(_ record: Record, to url: URL) {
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
        guard let size = (try? manager.attributesOfItem(atPath: url.path)[.size] as? Int), size > fileByteLimit,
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
