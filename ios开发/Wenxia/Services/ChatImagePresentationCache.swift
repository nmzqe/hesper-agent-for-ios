import Foundation
import ImageIO
@preconcurrency import UIKit

/// Original attachments stay in the database. Only display-sized pixels live here.
/// 第 92 条（10-27，用户："我想的是对话20mb 整个35mb"）：每个对话最多 20MB、整个 App 最多 35MB，
/// 最久没看的先扔；整个 App 超了先扔别的对话的。屏幕上正显示着的那几张由格子自己拿着，不算在里面。
final class ChatImagePresentationCache: @unchecked Sendable {
    static let shared = ChatImagePresentationCache()
    struct Preview: @unchecked Sendable {
        let image: UIImage
        let size: CGSize
        let cost: Int
    }
    private struct Slot { let preview: Preview; let session: UUID? }
    private struct Archive: Codable, Sendable { let png: Data; let width: CGFloat; let height: CGFloat }
    private let lock = NSLock()
    private var values: [String: Slot] = [:]
    private var sizes: [String: CGSize] = [:]
    private var sizeOrder: [String] = []
    /// 最久没看的在前：上屏、预加载用到时挪到最后。
    private var order: [String] = []
    private var bytes = 0
    private var sessionBytes: [UUID?: Int] = [:]
    private var generation: UInt64 = 0
    static let sessionByteLimit = 20 * 1_024 * 1_024
    static let byteLimit = 35 * 1_024 * 1_024
    private let worker = Worker()

    static func key(digest: String, scale: CGFloat, generated: Bool = false) -> String {
        "\(digest)-\(generated ? 1080 : 660)-\(min(3, max(1, scale)))"
    }

    /// 一张缩略图最多占多少字节（框的点数 × 屏幕倍数）：预加载按它估着走多远。
    static func maximumCost(generated: Bool, scale: CGFloat) -> Int {
        let scale = min(3, max(1, scale))
        return generated ? Int(360 * 540 * scale * scale * 4) : Int(220 * 180 * scale * scale * 4)
    }

    /// `seen`：图上屏了、或预加载用到，算"看过"、往后排。量行高时也会走到图的 body，那时只查不算。
    func value(for key: String, seen: Bool = false) -> Preview? {
        lock.lock(); defer { lock.unlock() }
        guard let slot = values[key] else { return nil }
        if seen, let index = order.lastIndex(of: key), index != order.count - 1 { order.remove(at: index); order.append(key) }
        return slot.preview
    }

    func size(for key: String) -> CGSize? {
        lock.lock(); defer { lock.unlock() }
        return sizes[key]
    }

    /// `background`：打开对话时的后台准备，只用空位，不挤这个对话已经有的（别的对话的照样先扔）。
    private func insert(_ value: Preview, key: String, lease: UInt64, session: UUID?, background: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard lease == generation, values[key] == nil, value.cost <= Self.sessionByteLimit else { return }
        if sizes[key] == nil { sizeOrder.append(key) }
        sizes[key] = value.size
        while sizeOrder.count > 4096 { sizes.removeValue(forKey: sizeOrder.removeFirst()) }
        if (sessionBytes[session] ?? 0) + value.cost > Self.sessionByteLimit {
            guard !background else { return }
            while (sessionBytes[session] ?? 0) + value.cost > Self.sessionByteLimit,
                  let oldest = order.first(where: { values[$0]?.session == session }) { remove(oldest) }
        }
        while bytes + value.cost > Self.byteLimit || order.count >= 128 {
            guard let oldest = order.first(where: { values[$0]?.session != session }) ?? (background ? nil : order.first)
            else { return }
            remove(oldest)
        }
        // 后台准备从离屏幕近的往远处做：后做的排到最前，先扔。
        values[key] = Slot(preview: value, session: session)
        if background { order.insert(key, at: 0) } else { order.append(key) }
        bytes += value.cost; sessionBytes[session, default: 0] += value.cost
    }

    private func remove(_ key: String) {
        guard let slot = values.removeValue(forKey: key) else { return }
        if let index = order.firstIndex(of: key) { order.remove(at: index) }
        bytes -= slot.preview.cost
        sessionBytes[slot.session, default: 0] -= slot.preview.cost
        if sessionBytes[slot.session] == 0 { sessionBytes.removeValue(forKey: slot.session) }
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        values.removeAll(); order.removeAll(); sizes.removeAll(); sizeOrder.removeAll(); sessionBytes.removeAll()
        bytes = 0; generation &+= 1
    }

    private var epoch: UInt64 { lock.lock(); defer { lock.unlock() }; return generation }

    /// base64 或 data URL 解成字节。
    static func bytes(fromBase64 value: String) -> Data? {
        if value.hasPrefix("data:"), let comma = value.firstIndex(of: ",") {
            return Data(base64Encoded: String(value[value.index(after: comma)...]))
        }
        return Data(base64Encoded: value)
    }

    /// 一条消息在聊天里显示的图（发的照片、生成的图）。打开对话时的准备和滑动时的预加载共用。
    func prepare(_ message: ChatMessage, scale: CGFloat, session: UUID?, background: Bool) async {
        for attachment in message.attachments where attachment.kind == .image && attachment.hasContent {
            guard !Task.isCancelled else { return }
            _ = await prepare(digest: attachment.contentDigest, scale: scale, session: session,
                              background: background) { attachment.rawData }
        }
        if let image = message.imageDataURL, !Task.isCancelled {
            _ = await prepare(digest: message.imageDataURLDigest, scale: scale, generated: true, session: session,
                              background: background) { Self.bytes(fromBase64: image) }
        }
    }

    /// 这条消息的图要是都还没进缓存，大概占多少（按最大框估）；都在缓存里就是 0。
    func pendingCost(_ message: ChatMessage, scale: CGFloat) -> Int {
        var total = 0
        for attachment in message.attachments where attachment.kind == .image && attachment.hasContent
            && !contains(Self.key(digest: attachment.contentDigest, scale: scale)) {
            total += Self.maximumCost(generated: false, scale: scale)
        }
        if message.imageDataURL != nil, !contains(Self.key(digest: message.imageDataURLDigest, scale: scale, generated: true)) {
            total += Self.maximumCost(generated: true, scale: scale)
        }
        return total
    }

    private func contains(_ key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return values[key] != nil
    }

    private func hasRoom(session: UUID?, cost: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return (sessionBytes[session] ?? 0) + cost <= Self.sessionByteLimit
    }

    /// `load` 只在缩略图存档里没有时才调：附件只在文件里（第 46 条），存过缩略图的不再读原图。
    /// 后台准备为的是排版要的尺寸，顺手填空位：已经在缓存里、或者尺寸知道了而这个对话没空位了就不做，也不算"看过"。
    func prepare(digest: String, scale: CGFloat, generated: Bool = false, session: UUID? = nil, background: Bool = false,
                 load: @escaping @Sendable () -> Data?) async -> Preview? {
        let key = Self.key(digest: digest, scale: scale, generated: generated)
        if background {
            guard !contains(key) else { return nil }
            if let size = size(for: key) {
                let pixels = size.width * size.height * min(3, max(1, scale)) * min(3, max(1, scale))
                guard hasRoom(session: session, cost: Int(pixels * 4)) else { return nil }
            }
        } else if let cached = value(for: key, seen: true) { return cached }
        let lease = epoch
        let result = await worker.prepare(load: load, key: key, scale: scale, generated: generated, lease: lease,
                                          session: session, background: background)
        guard !Task.isCancelled else { return nil }
        return result
    }

#if DEBUG
    /// 回归用：缓存里这个对话和整个 App 各占多少字节、几张。
    func regressionUsage(session: UUID?) -> (session: Int, total: Int, count: Int) {
        lock.lock(); defer { lock.unlock() }
        return (sessionBytes[session] ?? 0, bytes, values.count)
    }
    /// 回归用：缓存里有没有这一张（不算"看过"）。
    func regressionHolds(_ key: String) -> Bool { contains(key) }
    /// 回归用：扔掉所有像素、留着尺寸（像被挤掉了一样，排版不变）。
    func regressionDropPixels() {
        lock.lock(); defer { lock.unlock() }
        values.removeAll(); order.removeAll(); sessionBytes.removeAll(); bytes = 0
    }
    /// 回归用：做缩略图前故意等一会儿，看加载转圈。
    nonisolated(unsafe) static var regressionRenderDelayMS = 0
    /// 回归用：图片上屏时缓存里没有（要现做）几次、转了几次圈。
    nonisolated(unsafe) static var regressionMisses = 0
    /// 回归打开时才记是哪几张（装机版也是 Debug，不能一直攒）。
    nonisolated(unsafe) static var regressionMissedKeys: [String]?
    nonisolated(unsafe) static var regressionSpinners = 0
#endif

    private actor Worker {
        func prepare(load: @Sendable () -> Data?, key: String, scale: CGFloat, generated: Bool, lease: UInt64,
                     session: UUID?, background: Bool) -> Preview? {
            guard let result = render(load: load, key: key, scale: scale, generated: generated) else { return nil }
            ChatImagePresentationCache.shared.insert(result, key: key, lease: lease, session: session, background: background)
            return result
        }

        func render(load: @Sendable () -> Data?, key: String, scale: CGFloat, generated: Bool) -> Preview? {
            guard !Task.isCancelled else { return nil }
            if let cached = ChatImagePresentationCache.shared.value(for: key) { return cached }
#if DEBUG
            if ChatImagePresentationCache.regressionRenderDelayMS > 0 {
                Thread.sleep(forTimeInterval: Double(ChatImagePresentationCache.regressionRenderDelayMS) / 1000)
            }
#endif
            if let archive = PresentationArchiveStore.shared.read(Archive.self, kind: "thumbnail", key: key),
               let source = CGImageSourceCreateWithData(archive.png as CFData, nil),
               let cgImage = CGImageSourceCreateImageAtIndex(source, 0,
                    [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
                return Preview(image: UIImage(cgImage: cgImage, scale: scale, orientation: .up),
                    size: CGSize(width: archive.width, height: archive.height),
                    cost: cgImage.bytesPerRow * cgImage.height)
            }
            let trace = PresentationDiagnostics.begin("image.thumbnail.prepare")
            defer { PresentationDiagnostics.end("image.thumbnail.prepare", id: trace) }
            guard let data = load(), !Task.isCancelled,
                  let source = CGImageSourceCreateWithData(data as CFData,
                    [kCGImageSourceShouldCache: false] as CFDictionary),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let widthNumber = properties[kCGImagePropertyPixelWidth] as? NSNumber,
                  let heightNumber = properties[kCGImagePropertyPixelHeight] as? NSNumber else { return nil }
            let width = CGFloat(widthNumber.doubleValue), height = CGFloat(heightNumber.doubleValue)
            guard width > 0, height > 0 else { return nil }
            let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
            let original = orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
            let box = generated ? CGSize(width: 360, height: 540) : CGSize(width: 220, height: 180)
            let ratio = min(box.width / original.width, box.height / original.height)
            let size = CGSize(width: original.width * ratio, height: original.height * ratio)
            let maximumPixel = max(size.width, size.height) * min(3, max(1, scale))
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, Int(ceil(maximumPixel))),
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary), !Task.isCancelled else { return nil }
            let image = UIImage(cgImage: cgImage, scale: scale, orientation: .up)
            if let png = image.pngData() {
                PresentationArchiveStore.shared.write(Archive(png: png, width: size.width, height: size.height),
                    kind: "thumbnail", key: key)
            }
            return Preview(image: image, size: size, cost: cgImage.bytesPerRow * cgImage.height)
        }
    }
}
