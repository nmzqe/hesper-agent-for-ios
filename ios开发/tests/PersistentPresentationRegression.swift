// Appended only to the isolated MessageBubble.swift copy. The runner invokes
// write/read in separate OS processes; no simulated cache reset substitutes for restart.
@MainActor
enum PersistentPresentationRegression {
    private struct Baseline: Codable {
        let ids: [UUID]
        let height: CGFloat
        let artifacts: [String: TimeInterval]
    }

    static func run(phase: String) async {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let identity = CompletedMarkdownIdentity(
            sessionID: UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!,
            streamID: UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!,
            sourceID: UUID(uuidString: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC")!)
        let context = MarkdownPreparationContext(width: 340, typeSize: .large, direction: .leftToRight,
            legibility: nil, locale: Locale(identifier: "zh_CN"), colorScheme: .light, scale: 3, lineSpacing: 3)
        var checks: [[String: Any]] = []
        var timings: [String: Double] = [:]
        func check(_ pass: Bool, _ name: String) { checks.append(["name": name, "passed": pass]) }
        do {
            if phase == "write" {
                PresentationArchiveStore.shared.removeAll()
                await PresentationArchiveStore.shared.flush()
                RichTextCacheCoordinator.clearAll()
                let parser = IncrementalMarkdownParseModel(identity: identity)
                parser.submitCompletion(generation: 1, source: screenshotMessageFixture,
                    characterCount: screenshotMessageFixture.count, sourceMutationRevision: 1)
                for _ in 0..<500 {
                    if parser.presentation.committedCharacterCount == screenshotMessageFixture.count { break }
                    try await Task.sleep(for: .milliseconds(10))
                }
                let blocks = parser.presentation.renderBlocks
                check(blocks.count == 86, "writer parses the full real message")
                let started = CACurrentMediaTime()
                await context.prepare(blocks, sessionID: identity.sessionID)
                timings["prepareMilliseconds"] = (CACurrentMediaTime() - started) * 1000
                let height = context.height(of: blocks) ?? 0
                check(height > 1000, "all blocks have exact prepared geometry without mounting a scroll view")
                var mismatches = 0
                var details: [[String: Any]] = []
                for block in blocks {
                    let host = UIHostingController(rootView: MarkdownBlockView(block: block.block, sessionID: identity.sessionID)
                        .dynamicTypeSize(.large).environment(\.locale, context.locale).environment(\.displayScale, 3).lineSpacing(3)
                        .environment(\.legibilityWeight, nil).environment(\.layoutDirection, .leftToRight)
                        .fixedSize(horizontal: false, vertical: true))
                    host.overrideUserInterfaceStyle = .light
                    let actual = host.sizeThatFits(in: CGSize(width: 340, height: 30_000))
                    let saved = MarkdownBlockMeasurementCache.value(for: .init(id: block.id, width: 340, environment: context.environment))
                    if abs(actual.height - (saved?.height ?? -100)) > 0.5 {
                        mismatches += 1
                        details.append(["block": String(describing: block.block).prefix(160).description,
                                        "actual": actual.height, "saved": saved?.height ?? -1])
                    }
                }
                check(mismatches == 0, "prepared block sizes match actual paragraph, table, list and formula layout")
                try JSONSerialization.data(withJSONObject: details, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent("measurement-differences.json"))
                let unseen = ChatMessage(role: .assistant, text: "# 未进入屏幕的历史消息\n\n$$\\frac{7}{9}$$\n\n完整段落。")
                let live = ChatMessage(role: .assistant, text: "$$unfinished", isStreaming: true)
                let session = ChatSession(messages: [unseen, live])
                await RichTextPresentationPreparation.prepare(session, width: 340, typeSize: .large,
                    direction: .leftToRight, legibility: nil, locale: context.locale, colorScheme: .light, scale: 3)
                let unseenIdentity = CompletedMarkdownIdentity(sessionID: session.id, streamID: unseen.id, sourceID: unseen.activeAssistantVariantID ?? unseen.id)
                let unseenParser = IncrementalMarkdownParseModel(identity: unseenIdentity, initialSource: unseen.text)
                check(!unseenParser.presentation.renderBlocks.isEmpty && context.height(of: unseenParser.presentation.renderBlocks) != nil,
                      "conversation warmup prepares unseen completed messages without mounting their views")
                let liveIdentity = CompletedMarkdownIdentity(sessionID: session.id, streamID: live.id, sourceID: live.activeAssistantVariantID ?? live.id)
                check(CompletedMarkdownPresentationCache.value(for: liveIdentity, source: live.text) == nil,
                      "whole-conversation warmup does not commit an unfinished streaming block")
                var changedSession = session
                changedSession.messages[1].streamRevision += 1
                check(RichTextPresentationPreparation.revision(session) == RichTextPresentationPreparation.revision(changedSession),
                      "streaming tokens do not restart whole-conversation preparation")
                changedSession.messages[1].isStreaming = false
                check(RichTextPresentationPreparation.revision(session) != RichTextPresentationPreparation.revision(changedSession),
                      "completion schedules the newly finished message")
                unseenParser.stop()
                await PresentationArchiveStore.shared.flush()
                let files = try artifacts()
                struct Metadata: Decodable { let request: FormulaRenderRequest }
                let modes = Set(files.keys.compactMap { file -> Bool? in
                    guard let data = try? Data(contentsOf: PresentationArchiveStore.shared.directory.appendingPathComponent(file)) else { return nil }
                    return (try? PropertyListDecoder().decode(Metadata.self, from: data))?.request.display
                })
                check(modes == Set([true, false]), "inline and display formula rasters are persisted")
                let baseline = Baseline(ids: blocks.map(\.id), height: height, artifacts: files)
                try JSONEncoder().encode(baseline).write(to: directory.appendingPathComponent("persistent-baseline.json"))
                parser.stop()
            } else {
                let baseline = try JSONDecoder().decode(Baseline.self, from: Data(contentsOf: directory.appendingPathComponent("persistent-baseline.json")))
                let started = CACurrentMediaTime()
                await CompletedMarkdownPresentationCache.restore(identity: identity, source: screenshotMessageFixture)
                let parser = IncrementalMarkdownParseModel(identity: identity, initialSource: screenshotMessageFixture)
                timings["restoreDocumentMilliseconds"] = (CACurrentMediaTime() - started) * 1000
                let blocks = parser.presentation.renderBlocks
                check(blocks.map(\.id) == baseline.ids, "fresh process immediately restores every block and its stable identity")
                await MarkdownBlockMeasurementCache.restore(blocks.map {
                    .init(id: $0.id, width: context.width, environment: context.environment)
                })
                let initialHeight = context.height(of: blocks) ?? 0
                check(abs(initialHeight - baseline.height) < 0.5, "fresh process restores full layout height before any raster preparation")
                let prepareStart = CACurrentMediaTime()
                await context.prepare(blocks, sessionID: identity.sessionID)
                timings["restoreRastersMilliseconds"] = (CACurrentMediaTime() - prepareStart) * 1000
                check(abs((context.height(of: blocks) ?? 0) - initialHeight) < 0.5,
                      "loading persisted formula images does not change document height")
                await PresentationArchiveStore.shared.flush()
                check(try artifacts() == baseline.artifacts, "restart loads PNG artifacts without rerasterizing or rewriting formulas")

                var changedWidth = context
                changedWidth = MarkdownPreparationContext(width: 240, typeSize: .large, direction: .leftToRight,
                    legibility: nil, locale: context.locale, colorScheme: .light, scale: 3, lineSpacing: 3)
                check(changedWidth.height(of: blocks) == nil, "new viewport width never borrows old block heights")
                let changedFont = MarkdownPreparationContext(width: 340, typeSize: .accessibility1, direction: .leftToRight,
                    legibility: nil, locale: context.locale, colorScheme: .light, scale: 3, lineSpacing: 3)
                check(changedFont.height(of: blocks) == nil, "new font size never borrows old block heights")
                let changedSpacing = MarkdownPreparationContext(width: 340, typeSize: .large, direction: .leftToRight,
                    legibility: nil, locale: context.locale, colorScheme: .light, scale: 3, lineSpacing: 0)
                check(changedSpacing.height(of: blocks) == nil, "line spacing participates in the geometry identity")
                let edited = "X" + screenshotMessageFixture.dropFirst()
                check(IncrementalMarkdownParseModel(identity: identity, initialSource: edited).presentation.renderBlocks.isEmpty,
                      "same-length content edits cannot restore another source's presentation")
                let variant = CompletedMarkdownIdentity(sessionID: identity.sessionID, streamID: identity.streamID, sourceID: UUID())
                check(IncrementalMarkdownParseModel(identity: variant, initialSource: screenshotMessageFixture).presentation.renderBlocks.isEmpty,
                      "different answer versions cannot share cached block identities")
                let reloaded = UIHostingController(rootView: VStack(alignment: .leading, spacing: 9) {
                    ForEach(blocks) { item in StableMarkdownBlockView(item: item, sessionID: identity.sessionID) }
                }.dynamicTypeSize(.large).environment(\.locale, context.locale).environment(\.displayScale, 3).lineSpacing(3)
                    .environment(\.legibilityWeight, nil).environment(\.layoutDirection, .leftToRight)
                    .fixedSize(horizontal: false, vertical: true))
                reloaded.overrideUserInterfaceStyle = .light
                let restoredLayout = reloaded.sizeThatFits(in: CGSize(width: 340, height: 30_000)).height
                checks.append(["name": "actual SwiftUI layout after restart matches the persisted document height",
                    "passed": abs(restoredLayout - initialHeight) < 1, "expectedHeight": initialHeight, "actualHeight": restoredLayout])
                try await storageChecks(directory: directory, check: check)
                let retainedID = CompletedMarkdownIdentity(sessionID: UUID(), streamID: UUID(), sourceID: UUID())
                var retained = IncrementalMarkdownPresentation.empty
                retained.completedBlocks = [.paragraph([.text("另一个对话保留缓存")])]
                retained.complete(with: [StableMarkdownBlock(id: UUID(), block: retained.completedBlocks![0])], keepingStartsOf: [])
                retained.committedCharacterCount = 10
                CompletedMarkdownPresentationCache.insert(retained, source: "另一个对话保留缓存", for: retainedID)
                await PresentationArchiveStore.shared.flush()
                let retainedBlocks = retained.renderBlocks.map(\.id)
                let oldLease = CompletedMarkdownPresentationCache.sessionEpoch(identity.sessionID)
                RichTextCacheCoordinator.removeSession(identity.sessionID)
                check(CompletedMarkdownPresentationCache.value(for: identity, source: screenshotMessageFixture) == nil,
                      "deleted conversation cannot restore its archive while background deletion is pending")
                check(CompletedMarkdownPresentationCache.sessionEpoch(identity.sessionID) != oldLease,
                      "session deletion invalidates the old preparation lease")
                check(CompletedMarkdownPresentationCache.value(for: retainedID, source: "另一个对话保留缓存")?.presentation.renderBlocks.map(\.id) == retainedBlocks,
                      "deleting one conversation preserves other visible in-memory presentations")
                await PresentationArchiveStore.shared.flush()
                CompletedMarkdownPresentationCache.clear()
                await CompletedMarkdownPresentationCache.restore(identity: retainedID, source: "另一个对话保留缓存")
                check(CompletedMarkdownPresentationCache.value(for: retainedID, source: "另一个对话保留缓存")?.presentation.renderBlocks.map(\.id) == retainedBlocks,
                      "deleting one conversation preserves another conversation on disk")
                check(await PresentationArchiveStore.shared.regressionRead(CompletedMarkdownPresentationCache.Archive.self,
                      kind: "document", key: identity.archiveKey) == nil,
                      "deleted conversation document is removed from disk")
                check(try artifacts() == baseline.artifacts, "session deletion keeps shared formula artifacts reusable")
                parser.stop()
            }
        } catch { check(false, "unexpected error: \(error)") }
        let failed = checks.filter { $0["passed"] as? Bool == false }.count
        let result: [String: Any] = ["phase": phase, "checks": checks, "passed": checks.count - failed,
                                     "failed": failed, "timings": timings, "processID": ProcessInfo.processInfo.processIdentifier]
        try! JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("persistent-\(phase)-results.json"))
    }

    private static func artifacts() throws -> [String: TimeInterval] {
        let files = try FileManager.default.contentsOfDirectory(at: PresentationArchiveStore.shared.directory,
            includingPropertiesForKeys: [.contentModificationDateKey])
        return try Dictionary(uniqueKeysWithValues: files.filter {
            $0.lastPathComponent.hasPrefix("formula-") && !$0.lastPathComponent.hasPrefix("formula-size-")
        }.map { ($0.lastPathComponent, try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!.timeIntervalSince1970) })
    }

    private static func storageChecks(directory: URL, check: (Bool, String) -> Void) async throws {
        struct Value: Codable, Sendable, Equatable { let text: String }
        let store = PresentationArchiveStore(directory: directory.appendingPathComponent("disposable-storage-test"))
        store.removeAll(); await store.flush()
        store.write(Value(text: "first"), kind: "test", key: "entry")
        store.write(Value(text: "latest"), kind: "test", key: "entry")
        await store.flush()
        check(await store.regressionRead(Value.self, kind: "test", key: "entry") == Value(text: "latest"), "atomic replacement preserves latest valid entry")
        let file = try FileManager.default.contentsOfDirectory(at: store.directory, includingPropertiesForKeys: nil)[0]
        try Data("truncated archive".utf8).write(to: file)
        check(await store.regressionRead(Value.self, kind: "test", key: "entry") == nil, "corrupt archive is treated as a cache miss")
        let lease = store.epoch
        store.removeAll()
        store.writeGenerated(kind: "test", key: "entry", lease: lease) { Value(text: "late") }
        await store.flush()
        check(await store.regressionRead(Value.self, kind: "test", key: "entry") == nil, "late work cannot recreate a cache cleared by deletion")
    }
}

private extension PresentationArchiveStore {
    func regressionRead<Value: Decodable & Sendable>(_ type: Value.Type, kind: String, key: String) async -> Value? {
        await Task.detached { self.read(type, kind: kind, key: key) }.value
    }
}
