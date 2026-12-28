import Foundation
import QuartzCore
#if DEBUG
import os
#endif

/// Performance diagnostics only. Cache contents, reveal clocks, model capability
/// detection and error reporting are functional state and never use these flags.
enum DevelopmentProbe: Int, CaseIterable, Sendable {
    case sessionSwitch, presentation, listLayout, scrollGeometry, markdownLayout, streaming, network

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
    }

    @MainActor
    static func disableAll() {
        if preferences.setMask(0) { SessionSwitchDiagnostics.cancelCurrent() }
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
