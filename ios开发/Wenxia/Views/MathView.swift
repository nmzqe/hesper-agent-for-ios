import SwiftUI
import UIKit
import WenxiaFormula
import ImageIO

/// Fully resolved value key: no dynamic UIColor or UIKit state enters the worker.
struct FormulaRenderRequest: Hashable, Sendable, Codable {
    let source: String
    let fontSize: CGFloat
    let scale: CGFloat
    let display: Bool
    let red: CGFloat
    let green: CGFloat
    let blue: CGFloat
    let alpha: CGFloat

    @MainActor
    init(source: String, fontSize: CGFloat, color: UIColor, scale: CGFloat, display: Bool) {
        self.source = source
        self.fontSize = fontSize
        self.scale = scale
        self.display = display
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        red = r; green = g; blue = b; alpha = a
    }
}

private struct ArchivedFormulaRaster: Codable, Sendable {
    let request: FormulaRenderRequest
    let size: CGSize
    let descent: CGFloat
    let png: Data
    let lineBreakOffsets: [CGFloat]
}

private extension FormulaRenderRequest {
    var archiveKey: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return PresentationArchiveStore.digest((try? encoder.encode(self)) ?? Data())
    }
}

/// CGImages are immutable after construction; the worker never creates UIImages.
private struct FormulaRaster: @unchecked Sendable {
    let image: CGImage
    let size: CGSize
    let descent: CGFloat
    let lineBreakOffsets: [CGFloat]
}

private struct FormulaCacheFailure: Error {
    let description: String
}

/// A bounded LRU owned by one executor. No locks or UIKit globals are required.
private struct FormulaLRU<Key: Hashable, Value> {
    private struct Entry { let value: Value; let cost: Int; var access: UInt64 }
    private var entries: [Key: Entry] = [:]
    private var cost = 0
    private var clock: UInt64 = 0
    let countLimit: Int
    let costLimit: Int

    init(countLimit: Int, costLimit: Int) {
        self.countLimit = countLimit
        self.costLimit = costLimit
    }

    mutating func value(for key: Key) -> Value? {
        guard var entry = entries[key] else { return nil }
        clock &+= 1
        entry.access = clock
        entries[key] = entry
        return entry.value
    }

    mutating func insert(_ value: Value, for key: Key, cost newCost: Int) {
        guard newCost <= costLimit else { return }
        if let old = entries.removeValue(forKey: key) { cost -= old.cost }
        while entries.count >= countLimit || cost + newCost > costLimit {
            guard let oldest = entries.min(by: { $0.value.access < $1.value.access }) else { break }
            cost -= oldest.value.cost
            entries.removeValue(forKey: oldest.key)
        }
        clock &+= 1
        entries[key] = Entry(value: value, cost: newCost, access: clock)
        cost += newCost
    }

    mutating func clear() { entries.removeAll(); cost = 0 }
}

/// Each instance is confined to its owner (main actor for inline / worker actor
/// for display). A long display formula cannot lock the main thread behind it.
private final class FormulaPipelineCache {
    private struct ParseKey: Hashable { let source: String; let display: Bool }
    private struct LayoutKey: Hashable { let parse: ParseKey; let fontSize: CGFloat }
    private var documents = FormulaLRU<ParseKey, Result<FormulaDocument, FormulaCacheFailure>>(
        countLimit: 256, costLimit: 2 * 1_024 * 1_024
    )
    private var layouts = FormulaLRU<LayoutKey, Result<FormulaLayout, FormulaCacheFailure>>(
        countLimit: 128, costLimit: 8 * 1_024 * 1_024
    )
    private var rasters = FormulaLRU<FormulaRenderRequest, Result<FormulaRaster, FormulaCacheFailure>>(
        countLimit: 200, costLimit: 48 * 1_024 * 1_024
    )

    func render(_ request: FormulaRenderRequest) -> FormulaRaster? {
        let archiveLease = PresentationArchiveStore.shared.epoch
        let count = request.source.utf16.count
        guard count > 0, count <= (request.display ? 8_000 : 2_000),
              request.fontSize.isFinite, (4...128).contains(request.fontSize),
              request.scale.isFinite, (1...4).contains(request.scale) else { return nil }
        if let result = rasters.value(for: request) { return try? result.get() }
        if !Thread.isMainThread,
           let archived = PresentationArchiveStore.shared.read(ArchivedFormulaRaster.self, kind: "formula", key: request.archiveKey),
           archived.request == request, archived.size.width.isFinite, archived.size.height.isFinite,
           archived.descent.isFinite,
           archived.size.width > 0, archived.size.height > 0, archived.size.width <= 4_096, archived.size.height <= 4_096,
           let source = CGImageSourceCreateWithData(archived.png as CFData, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int,
           let height = properties[kCGImagePropertyPixelHeight] as? Int,
           width > 0, height > 0, width <= 16_384, height <= 16_384, width * height <= 8_000_000,
           abs(CGFloat(width) - ceil(archived.size.width * request.scale)) < 1,
           abs(CGFloat(height) - ceil(archived.size.height * request.scale)) < 1,
           let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
            let raster = FormulaRaster(image: image, size: archived.size, descent: archived.descent,
                                       lineBreakOffsets: archived.lineBreakOffsets)
            rasters.insert(.success(raster), for: request, cost: image.bytesPerRow * image.height)
            return raster
        }
        let key = ParseKey(source: request.source, display: request.display)
        let layoutKey = LayoutKey(parse: key, fontSize: request.fontSize)
        do {
            let document: FormulaDocument
            if let cached = documents.value(for: key) {
                document = try cached.get()
            } else {
                let result: Result<FormulaDocument, FormulaCacheFailure>
                do {
                    result = .success(try FormulaCompiler.compile(
                        source: request.source, mode: request.display ? .display : .inline
                    ))
                } catch { result = .failure(FormulaCacheFailure(description: String(describing: error))) }
                documents.insert(result, for: key, cost: max(128, count * 96))
                document = try result.get()
            }
            let layout: FormulaLayout
            if let cached = layouts.value(for: layoutKey) {
                layout = try cached.get()
            } else {
                let result: Result<FormulaLayout, FormulaCacheFailure>
                do {
                    result = .success(try FormulaTypesetter.layout(
                        document: document,
                        style: FormulaStyle(
                            fontSize: request.fontSize,
                            mode: request.display ? .display : .inline
                        )
                    ))
                } catch { result = .failure(FormulaCacheFailure(description: String(describing: error))) }
                layouts.insert(result, for: layoutKey, cost: max(512, count * 256))
                layout = try result.get()
            }
            let size = layout.size
            let limit: CGFloat = request.display ? 4_096 : 2_048
            let area: CGFloat = request.display ? 8_000_000 : 2_000_000
            guard size.width.isFinite, size.height.isFinite,
                  size.width > 0, size.height > 0,
                  size.width <= limit, size.height <= limit,
                  size.width * size.height * request.scale * request.scale <= area else {
                throw FormulaCacheFailure(description: "imageBudget")
            }
            let image = try FormulaPainter.render(
                layout: layout,
                color: FormulaColor(red: request.red, green: request.green, blue: request.blue, alpha: request.alpha),
                scale: request.scale
            )
            let raster = FormulaRaster(image: image, size: size, descent: layout.descent,
                                       lineBreakOffsets: layout.lineBreakOffsets)
            rasters.insert(.success(raster), for: request, cost: image.bytesPerRow * image.height)
            PresentationArchiveStore.shared.writeGenerated(kind: "formula", key: request.archiveKey, lease: archiveLease) {
                let data = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil as ArchivedFormulaRaster? }
                CGImageDestinationAddImage(destination, raster.image, nil)
                guard CGImageDestinationFinalize(destination) else { return nil }
                return ArchivedFormulaRaster(request: request, size: raster.size, descent: raster.descent,
                    png: data as Data, lineBreakOffsets: raster.lineBreakOffsets)
            }
            return raster
        } catch {
            // Cache the diagnostic. A failed formula is never parsed or drawn
            // repeatedly during unrelated message updates.
            rasters.insert(.failure(FormulaCacheFailure(description: String(describing: error))),
                           for: request, cost: max(128, count * 2))
            return nil
        }
    }

    func cached(_ request: FormulaRenderRequest) -> FormulaRaster? {
        guard let result = rasters.value(for: request) else { return nil }
        return try? result.get()
    }

    func isResolved(_ request: FormulaRenderRequest) -> Bool { rasters.value(for: request) != nil }

    func clear() { documents.clear(); layouts.clear(); rasters.clear() }

    func accept(_ raster: FormulaRaster, request: FormulaRenderRequest) {
        rasters.insert(.success(raster), for: request, cost: raster.image.bytesPerRow * raster.image.height)
    }
}

private actor DisplayFormulaWorker {
    static let shared = DisplayFormulaWorker()
    private let pipeline = FormulaPipelineCache()

    func render(_ request: FormulaRenderRequest) -> FormulaRaster? {
        guard !Task.isCancelled else { return nil }
        // Actor isolation serializes identical requests: subsequent waiters hit
        // the cache. Cancellation of one SwiftUI view doesn't clear shared work.
        return pipeline.render(request)
    }

    func clear() { pipeline.clear() }
}

@MainActor
private enum InlineFormulaStore {
    static let pipeline = FormulaPipelineCache()
}

@MainActor
enum FormulaRenderCoordinator {
    private(set) static var epoch: UInt64 = 0
    static func clear() {
        epoch &+= 1
        InlineFormulaStore.pipeline.clear()
        BlockMathRenderer.clear()
        Task { await DisplayFormulaWorker.shared.clear() }
    }
}

/// Says which formulas are still waiting for a raster.
///
/// A block containing an inline or display formula measures differently before
/// and after its raster exists, so a size taken in between is a placeholder
/// rather than a final geometry. The old policy refused to cache any block
/// containing a formula at *any* time, which meant every display pass
/// re-measured it forever — measured 2026-09-18: one paragraph took the cold
/// path 3,022 times inside a single stream.
///
/// Identity here is the formula's source and the font size it is laid out at,
/// which is exactly what its size depends on. Colour and scale affect pixels,
/// not geometry, so they are deliberately not part of the key.
///
/// Read from `Layout`'s nonisolated context, so it is lock-protected rather
/// than actor-isolated. The lock is held for one set lookup, never across
/// measurement.
final class FormulaGeometryLedger: @unchecked Sendable {
    static let shared = FormulaGeometryLedger()
    struct Identity: Hashable {
        let source: String
        let fontSize: CGFloat
    }
    private let lock = NSLock()
    /// Formulas that are being rendered, or whose source failed to compile.
    private var unresolved: Set<Identity> = []
    /// The same formulas by source, so a block can be checked without knowing
    /// the font size each of its formulas is laid out at.
    private var pendingSources: Set<String> = []
    /// Formulas known to have produced a raster, so a repeated request does
    /// not re-enter the unresolved set and needlessly retire cached sizes.
    private var resolved: Set<Identity> = []
    /// Bumped when a formula moves between the two, which retires the sizes
    /// measured while it was still missing.
    private var revision: UInt64 = 0

    var currentRevision: UInt64 {
        lock.lock(); defer { lock.unlock() }
        return revision
    }

    func noteUnresolved(_ identity: Identity) {
        lock.lock()
        defer { lock.unlock() }
        // A formula whose raster already landed never becomes unresolved
        // again, and one already recorded as waiting is not news.
        guard !resolved.contains(identity) else { return }
        guard unresolved.insert(identity).inserted else { return }
        pendingSources.insert(identity.source)
        revision &+= 1
    }

    func noteResolved(_ identity: Identity) {
        lock.lock()
        defer { lock.unlock() }
        resolved.insert(identity)
        guard unresolved.remove(identity) != nil else { return }
        // The source stays pending while any size of it is still outstanding:
        // the same LaTeX can be laid out at more than one font size.
        if !unresolved.contains(where: { $0.source == identity.source }) {
            pendingSources.remove(identity.source)
        }
        revision &+= 1
    }

    /// The revision together with the sources still waiting for a raster, taken
    /// under one lock so the two always agree.
    ///
    /// Lets a caller classify many blocks against one snapshot instead of
    /// re-taking this lock per block. Matched on source rather than on the full
    /// identity because the caller holds the block, not the font size each of
    /// its formulas is laid out at; a source unresolved at any size is
    /// unresolved at the relevant one for every size a single block uses.
    func pendingSourceSnapshot() -> (revision: UInt64, sources: Set<String>) {
        lock.lock()
        defer { lock.unlock() }
        return (revision, pendingSources)
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        guard !resolved.isEmpty || !unresolved.isEmpty else { return }
        resolved.removeAll()
        unresolved.removeAll()
        pendingSources.removeAll()
        revision &+= 1
    }
}

@MainActor
enum InlineMathRenderer {
    struct Rendered { let image: UIImage; let descent: CGFloat; var fragments: [UIImage] = [] }

    private static func surface(_ raster: FormulaRaster, request: FormulaRenderRequest) -> Rendered {
        var result = Rendered(image: UIImage(cgImage: raster.image, scale: request.scale, orientation: .up), descent: raster.descent)
        guard raster.size.width > request.fontSize * 16, !raster.lineBreakOffsets.isEmpty else { return result }
        let cuts = raster.lineBreakOffsets.filter { $0.isFinite && $0 > 0 && $0 < raster.size.width }
            .map { Int(($0 * request.scale).rounded()) }.filter { $0 > 0 && $0 < raster.image.width }
        let edges = [0] + Array(Set(cuts)).sorted() + [raster.image.width]
        for (start, end) in zip(edges, edges.dropFirst()) where end > start {
            guard let slice = raster.image.cropping(to: CGRect(x: start, y: 0, width: end - start, height: raster.image.height)) else {
                result.fragments = []
                return result
            }
            result.fragments.append(UIImage(cgImage: slice, scale: request.scale, orientation: .up))
        }
        return result
    }

    static func prepare(request: FormulaRenderRequest) async {
        // A request that already produced a raster, or whose source failed to
        // compile, will produce the same answer forever. Only a genuinely
        // outstanding render keeps a block out of the size cache.
        if InlineFormulaStore.pipeline.isResolved(request) { return }
        let ledger = FormulaGeometryLedger.shared
        let identity = FormulaGeometryLedger.Identity(source: request.source, fontSize: request.fontSize)
        let lease = FormulaRenderCoordinator.epoch
        ledger.noteUnresolved(identity)
        // Released on every exit: a failed compile caches its diagnostic and
        // never retries, so the placeholder it leaves is that block's final
        // geometry and must not keep the block out of the cache forever.
        defer { ledger.noteResolved(identity) }
        guard let raster = await DisplayFormulaWorker.shared.render(request), !Task.isCancelled,
              lease == FormulaRenderCoordinator.epoch else { return }
        InlineFormulaStore.pipeline.accept(raster, request: request)
        // Blocks holding this source were measurable before now, against a
        // placeholder; their cached heights are wrong from this moment on.
        MarkdownBlockMeasurementCache.publishFormulaGeometryChange(source: request.source)
    }

    static func render(latex: String, fontSize: CGFloat, color: UIColor) -> Rendered? {
        let request = FormulaRenderRequest(
            source: latex, fontSize: fontSize,
            color: color.resolvedColor(with: UITraitCollection.current),
            scale: UIScreen.main.scale, display: false
        )
        guard let raster = InlineFormulaStore.pipeline.render(request) else { return nil }
        return surface(raster, request: request)
    }

    static func cached(latex: String, fontSize: CGFloat, color: UIColor) -> Rendered? {
        let request = FormulaRenderRequest(source: latex, fontSize: fontSize,
            color: color.resolvedColor(with: UITraitCollection.current), scale: UIScreen.main.scale, display: false)
        guard let raster = InlineFormulaStore.pipeline.cached(request) else { return nil }
        return surface(raster, request: request)
    }
}

@MainActor
enum BlockMathRenderer {
    struct Rendered { let image: UIImage; let size: CGSize }
    private struct GeometryKey: Hashable, Codable {
        let source: String
        let fontSize: CGFloat
        init(_ request: FormulaRenderRequest) { source = request.source; fontSize = request.fontSize }
        var archiveKey: String { "\(fontSize):" + source }
    }
    private struct ArchivedGeometry: Codable, Sendable { let source: String; let fontSize: CGFloat; let size: CGSize }
    private static var surfaces = FormulaLRU<FormulaRenderRequest, Rendered>(
        countLimit: 200, costLimit: 48 * 1_024 * 1_024
    )
    private static var epoch: UInt64 = 0
    // Geometry is much cheaper than pixels and independent of foreground color
    // and screen scale. Preserve it through raster eviction and theme changes.
    private static var geometries = FormulaLRU<GeometryKey, CGSize>(countLimit: 2_048, costLimit: 2 * 1_024 * 1_024)

    static func cachedSize(request: FormulaRenderRequest) -> CGSize? {
        geometries.value(for: GeometryKey(request))
    }

    static func cached(request: FormulaRenderRequest) -> Rendered? {
        surfaces.value(for: request)
    }

    static func clear() {
        epoch &+= 1
        surfaces.clear()
        geometries.clear()
        FormulaGeometryLedger.shared.clear()
    }

    static func render(request: FormulaRenderRequest) async -> Rendered? {
        if let cached = cached(request: request) { return cached }
        let lease = epoch
        let ledger = FormulaGeometryLedger.shared
        let identity = FormulaGeometryLedger.Identity(source: request.source, fontSize: request.fontSize)
        ledger.noteUnresolved(identity)
        defer { ledger.noteResolved(identity) }
        guard !Task.isCancelled,
              let raster = await DisplayFormulaWorker.shared.render(request),
              !Task.isCancelled, lease == epoch else { return nil }
        let rendered = Rendered(
            image: UIImage(cgImage: raster.image, scale: request.scale, orientation: .up),
            size: raster.size
        )
        surfaces.insert(rendered, for: request, cost: raster.image.bytesPerRow * raster.image.height)
        geometries.insert(raster.size, for: GeometryKey(request), cost: max(64, request.source.utf16.count * 2))
        // Same retirement as the inline path: any height cached for a block
        // containing this source was measured against the placeholder.
        MarkdownBlockMeasurementCache.publishFormulaGeometryChange(source: request.source)
        PresentationArchiveStore.shared.write(ArchivedGeometry(source: request.source, fontSize: request.fontSize, size: raster.size),
            kind: "formula-size", key: GeometryKey(request).archiveKey)
        return rendered
    }
}
