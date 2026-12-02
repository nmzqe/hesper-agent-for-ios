// Injected into the isolated app only; exercises the production collection and ChatView.
@MainActor
enum FullConversationRegression {
    static func check(_ passed: Bool, _ name: String) { SessionLoadingRegression.check(passed, name) }
    static func settle() async { try? await Task.sleep(for: .milliseconds(160)) }

    static func run(store: ChatStore, window: UIWindow) async {
        await storageChecks()
        await anchorChecks(window: window)
        await withinRowAnchorChecks(window: window)
        window.makeKeyAndVisible()
        await largeConversationChecks(store: store)
        await realConversationChecks(store: store)
    }

    static func storageChecks() async {
        let attachment = ChatAttachment(kind: .image, filename: "sample.png", mimeType: "image/png",
            byteCount: 1_000_000, base64Data: String(repeating: "A", count: 1_333_336))
        let message = ChatMessage(role: .user, text: "image", attachments: [attachment])
        let session = ChatSession(messages: [message, message.withNewIdentityForRegression()])
        let plan = await ConversationLoadingPlan.make(session)
        let repeated = await ConversationLoadingPlan.make(session)
        check(plan.storageBytes >= 1_000_000 && plan.storageBytes < 1_100_000,
              "stored-size decision counts an original once and excludes Base64 expansion")
        check(plan.rowKeys == repeated.rowKeys, "row cache identities are deterministic across preparations")
        var changed = session
        changed.messages[0].text += " changed"
        let changedPlan = await ConversationLoadingPlan.make(changed)
        check(changedPlan.rowKeys[message.id] != plan.rowKeys[message.id], "editing text invalidates its complete row height")
        let metadata = plan.storageBytes - 1_000_000
        var boundary = session
        // Eight-digit byte counts add one byte per serialized occurrence.
        for i in boundary.messages.indices { boundary.messages[i].attachments[0].byteCount = 20_000_000 - metadata - 2 }
        let limit = await ConversationLoadingPlan.make(boundary)
        check(limit.storageBytes == 20_000_000 && limit.preparesWholeConversation,
              "a complete stored conversation at exactly 20 MB uses full preparation")
        for i in boundary.messages.indices { boundary.messages[i].attachments[0].byteCount += 1 }
        let above = await ConversationLoadingPlan.make(boundary)
        check(above.storageBytes == 20_000_001 && !above.preparesWholeConversation,
              "one stored byte above 20 MB selects background batches")
        var branched = ChatMessage(role: .user, text: "edited")
        branched.userVariants = [UserMessageVariant(text: "old", attachments: [], continuationMessages: [message])]
        let branchPlan = await ConversationLoadingPlan.make(ChatSession(messages: [branched]))
        check(branchPlan.storageBytes >= 1_000_000 && branchPlan.storageBytes < 1_100_000,
              "inactive user branches count attachment bytes without Base64 expansion")
    }

    static func anchorChecks(window: UIWindow) async {
        let session = ChatSession(messages: (0..<100).map { ChatMessage(role: .user, text: "row \($0)") })
        let model = PreparedConversationPresentation()
        model.reset(session: session, position: nil)
        for message in session.messages { model.stage(message.id, height: 100) }
        model.publish(); model.isPreparing = false
        let scroll = ChatScrollController()
        let list = PreparedConversationList(session: session, presentation: model, scrollController: scroll,
            row: { _, message in AnyView(Text(message.text).frame(height: 100)) },
            footer: AnyView(EmptyView()), hasFooter: false, rowRevision: "first",
            onMetrics: { _ in }, onTap: {})
        let coordinator = PreparedConversationList.Coordinator(list)
        let controller = PreparedMessageListController()
        coordinator.connect(controller)
        let previous = window.rootViewController
        window.rootViewController = controller
        window.layoutIfNeeded(); coordinator.scheduleUpdate()
        await settle()
        scroll.suspendAutomaticFollowing()
        let anchorID = session.messages[50].id
        let origin = (controller.layout.y(for: anchorID) ?? 0) + 37
        controller.collection.setContentOffset(CGPoint(x: 0, y: origin), animated: false)
        await settle()
        let before = coordinator.capturePosition()
        model.stage(session.messages[2].id, height: 450)
        check(model.entries[session.messages[2].id]?.height == 100, "staging does not leak partial heights into the visible snapshot")
        model.publish(); coordinator.scheduleUpdate()
        await settle()
        let after = coordinator.capturePosition()
        check(before?.id == anchorID && after?.id == anchorID
            && abs((after?.offsetWithinMessage ?? 0) - 37) < 0.5,
              "an upper row growing 350 points preserves the visible message and intra-message pixel offset")
        let upperOffset = controller.collection.contentOffset.y
        model.stage(session.messages[90].id, height: 650)
        model.publish(); coordinator.scheduleUpdate()
        await settle()
        check(abs(controller.collection.contentOffset.y - upperOffset) < 0.5,
              "lower row growth cannot move the current reading position")
        scroll.beginDirectInteraction()
        model.stage(session.messages[4].id, height: 250)
        model.publish(); coordinator.scheduleUpdate()
        await settle()
        // 2026-09-24 手势期语义改为"高度照常提交、偏移一律不写"。这两条断言原先锁的是
        // 旧契约（手势期冻结行高 → cell 框不动 → clipsToBounds 把新字裁掉），现在反过来：
        // 高度必须落地，偏移必须一动不动。
        // 已知残留：messages[4] 在锚点上方长高 150pt，手势期不做锚点补偿（补偿就是写偏移），
        // 所以眼前内容会位移 150pt。这是"不延迟提交高度"（技术原则第 19 条）的代价，
        // 松手后第一轮 apply 会以最新可见内容为锚点稳住。
        check(controller.layout.height(for: session.messages[4].id) == 250,
              "a gesture commits row heights instead of freezing them")
        check(abs(controller.collection.contentOffset.y - upperOffset) < 0.5,
              "committing heights during a gesture writes no scroll offset (was \(upperOffset), now \(controller.collection.contentOffset.y))")
        scroll.endDirectInteraction()
        await settle()
        check(scroll.isAutomaticFollowingSuspended
            && abs(controller.collection.contentOffset.y - upperOffset) < 0.5,
              "releasing a gesture neither follows to the bottom nor yanks the position")
        model.isInteracting = { true }
        let gestureOffset = controller.collection.contentOffset.y
        model.stage(session.messages[3].id, height: 500)
        model.publish(); coordinator.scheduleUpdate()
        await settle()
        check(controller.layout.height(for: session.messages[3].id) == 500,
              "height publication is committed while a gesture or inertia owns scrolling")
        check(abs(controller.collection.contentOffset.y - gestureOffset) < 0.5,
              "inertia-period commits leave the scroll position entirely to the user")
        let nextID = session.messages[30].id
        controller.collection.contentOffset.y = (controller.layout.y(for: nextID) ?? 0) + 21
        model.isInteracting = { false }
        await settle()
        let rebased = coordinator.capturePosition()
        check(rebased?.id == nextID && abs((rebased?.offsetWithinMessage ?? 0) - 21) < 0.5,
              "the reading point tracks the user's own movement, not a deferred batch")
        check(controller.collection.visibleCells.count < 15 && controller.children.count < 25,
              "100 prepared rows keep only a bounded visible/reuse set of hosting controllers")
        coordinator.observer?.detach()
        controller.onResize = nil
        window.rootViewController = previous
        await settle()
    }

    final class Reflow: ObservableObject {
        @Published var above: CGFloat = 300
        @Published var below: CGFloat = 1000
    }
    struct ReflowRow: View {
        @ObservedObject var state: Reflow
        let id: UUID
        var body: some View {
            VStack(spacing: 0) {
                Color.clear.frame(height: state.above)
                Text("阅读这一块保持屏幕位置").frame(height: 80)
                    .background(ChatReadingAnchorMarker(id: id))
                Color.clear.frame(height: state.below)
            }
        }
    }
    static func withinRowAnchorChecks(window: UIWindow) async {
        let state = Reflow(), id = UUID()
        let session = ChatSession(messages: [ChatMessage(role: .assistant, text: "reflow")])
        let presentation = PreparedConversationPresentation()
        presentation.reset(session: session, position: nil)
        presentation.stage(session.messages[0].id, height: 1380)
        presentation.publish(); presentation.isPreparing = false
        let scroll = ChatScrollController()
        let list = PreparedConversationList(session: session, presentation: presentation, scrollController: scroll,
            row: { _, _ in AnyView(ReflowRow(state: state, id: id)) }, footer: AnyView(EmptyView()),
            hasFooter: false, rowRevision: "reflow", onMetrics: { _ in }, onTap: {})
        let coordinator = PreparedConversationList.Coordinator(list)
        let controller = PreparedMessageListController()
        coordinator.connect(controller)
        let previous = window.rootViewController
        window.rootViewController = controller; window.layoutIfNeeded()
        coordinator.scheduleUpdate(); await settle()
        scroll.suspendAutomaticFollowing()
        controller.collection.contentOffset.y = 270
        controller.collection.layoutIfNeeded(); await settle()
        func marker(_ view: UIView) -> UIView? {
            if let value = view as? ChatReadingAnchorMarker.Marker, value.identity == id { return value }
            for child in view.subviews { if let found = marker(child) { return found } }
            return nil
        }
        func screenY() -> CGFloat? { marker(controller.collection).map { $0.convert($0.bounds, to: window).minY } }
        let original = screenY()
        state.above = 520
        await settle()
        check(original != nil && screenY() != nil && abs(original! - screenY()!) < 0.5,
              "same-row reflow above a visible block uses its pre-layout screen position")
        let offset = controller.collection.contentOffset.y
        state.below = 1400
        await settle()
        check(abs(controller.collection.contentOffset.y - offset) < 0.5,
              "same-row growth below a visible block does not change the scroll position")
        state.above = 180
        await settle()
        check(original != nil && screenY() != nil && abs(original! - screenY()!) < 0.5,
              "same-row shrink above a visible block preserves its screen position")
        coordinator.observer?.detach()
        controller.onResize = nil; controller.collection.didLayout = nil
        window.rootViewController = previous
        await settle()
    }

    static func realConversationChecks(store: ChatStore) async {
        let directory = SessionLoadingRegression.directory
        let fixture = directory.appendingPathComponent("hno3-conversation.json")
        guard let data = try? Data(contentsOf: fixture) else {
            check(false, "real HNO3 fixture is installed in the isolated test app"); return
        }
        struct Fixture: Decodable {
            struct Record: Decodable { let payload: ChatMessage }
            let messages: [Record]
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { _ in Date(timeIntervalSinceReferenceDate: 0) }
        guard let parsed = try? decoder.decode(Fixture.self, from: data) else {
            check(false, "real HNO3 message payloads decode"); return
        }
        var session = ChatSession(title: "HNO3 regression", messages: parsed.messages.map(\.payload))
        for (index, name) in [(24, "image-25.jpeg"), (32, "image-33.png"), (40, "image-41.png")] {
            guard let image = try? Data(contentsOf: directory.appendingPathComponent(name)) else {
                check(false, "real attachment is available: \(name)"); return
            }
            session.messages[index].attachments[0].base64Data = image.base64EncodedString()
        }
        let plan = await ConversationLoadingPlan.make(session)
        check(plan.preparesWholeConversation && session.messages.count == 50,
              "the real 50-message image conversation is below 20 MB and selects full preparation")
        store.sessions.append(session)
        let start = SessionLoadingRegression.events.count
        store.selectSession(session)
        check(await SessionLoadingRegression.waitVisible(session.id, after: start), "real HNO3 conversation finishes its loading transition")
        check(SessionLoadingRegression.latestPresentation?.entries.values.filter(\.ready).count == 50,
              "all 50 real rows, including the three image rows, are ready at reveal")
        await settle()
        SessionLoadingRegression.screenshot("hno3-bottom")
        guard let controller = findList(SessionLoadingRegression.window?.rootViewController) else {
            check(false, "real ChatView contains the reusable native list"); return
        }
        let list = controller.collection
        let model = SessionLoadingRegression.latestPresentation
        let coordinator = model?.captureOwner as? PreparedConversationList.Coordinator
        let offsetBefore = list.contentOffset.y
        let heightBefore = list.contentSize.height
        await settle()
        check(abs(list.contentSize.height - heightBefore) < 1 && abs(list.contentOffset.y - offsetBefore) < 1,
              "real completed layout stays stable after reveal")
        var sizes: [CGSize] = []
        for index in [24, 32, 40] {
            let attachment = session.messages[index].attachments[0]
            let preview = await ChatImagePresentationCache.shared.prepare(digest: attachment.contentDigest, scale: 3) {
                attachment.rawData
            }
            if let preview { sizes.append(preview.size) }
            check(preview != nil && preview!.cost < 2_000_000 && max(preview!.image.cgImage!.width, preview!.image.cgImage!.height) <= 660,
                  "real image \(index + 1) uses at most 660px decoded thumbnails")
        }
        check(sizes.count == 3 && sizes[0].height > sizes[0].width,
              "the phone photo thumbnail honors EXIF portrait orientation")
        if let y = controller.layout.y(for: session.messages[24].id) {
            coordinator?.parent.scrollController.suspendAutomaticFollowing()
            list.contentOffset.y = y
            await settle()
            SessionLoadingRegression.screenshot("hno3-image")
            check(controller.layout.position(at: list.contentOffset.y)?.id == session.messages[24].id,
                  "the first real image row remains at the selected reading point")
        }
        var maximumDrift: CGFloat = 0
        var traversal: [[String: Any]] = []
        for message in session.messages.prefix(48).reversed() {
            guard let y = controller.layout.y(for: message.id) else { continue }
            coordinator?.parent.scrollController.suspendAutomaticFollowing()
            list.contentOffset.y = y + 5
            list.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(35))
            guard let newY = controller.layout.y(for: message.id) else { continue }
            maximumDrift = max(maximumDrift, abs(list.contentOffset.y - newY - 5))
            traversal.append(["id": message.id.uuidString, "initialY": y, "newY": newY,
                "offset": list.contentOffset.y, "height": controller.layout.height(for: message.id) ?? 0,
                "suspended": coordinator?.parent.scrollController.isAutomaticFollowingSuspended ?? false])
        }
        try? JSONSerialization.data(withJSONObject: traversal, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("real-traversal.json"))
        check(maximumDrift < 1, "first traversal of all real rows keeps reading-anchor drift below one point")
        check(list.visibleCells.count < 15, "real image history does not mount all 50 message views")
        let readingPoint = coordinator?.capturePosition()
        // 技术原则第 32 条：把实测值写进断言文本，否则失败时只知道"不相等"。
        func readingPointDescription(_ point: PreparedConversationPresentation.Position?) -> String {
            guard let point else { return "nil" }
            let row = session.messages.firstIndex(where: { $0.id == point.id }) ?? -1
            return "row \(row) +\(Int(point.offsetWithinMessage))pt"
        }
        let resizeStart = SessionLoadingRegression.events.count
        SessionLoadingRegression.viewport.width = 320
        check(await SessionLoadingRegression.waitVisible(session.id, after: resizeStart), "a width change rebuilds the selected conversation geometry")
        try? await Task.sleep(for: .milliseconds(250))
        let resized = SessionLoadingRegression.latestPresentation?.capturePosition?()
        check(resized?.id == readingPoint?.id
            && abs((resized?.offsetWithinMessage ?? 0) - (readingPoint?.offsetWithinMessage ?? 0)) < 1,
              "width recalculation keeps the current message and reading offset (before \(readingPointDescription(readingPoint)), after \(readingPointDescription(resized)))")
        SessionLoadingRegression.screenshot("hno3-narrow")
        let typeStart = SessionLoadingRegression.events.count
        SessionLoadingRegression.viewport.typeSize = .xxLarge
        check(await SessionLoadingRegression.waitVisible(session.id, after: typeStart), "larger system text invalidates and prepares row geometry")
        try? await Task.sleep(for: .milliseconds(250))
        let scaled = SessionLoadingRegression.latestPresentation?.capturePosition?()
        check(scaled?.id == readingPoint?.id,
              "larger text retains the selected reading message (before \(readingPointDescription(readingPoint)), after \(readingPointDescription(scaled)))")
        SessionLoadingRegression.screenshot("hno3-large-text")
    }

    static func largeConversationChecks(store: ChatStore) async {
        var session = ChatSession(title: "Large stored conversation", messages: (0..<60).map {
            ChatMessage(role: $0.isMultiple(of: 2) ? .user : .assistant,
                text: "Message \($0)\n\n" + String(repeating: "Stable content. ", count: 30))
        })
        // A stored binary file affects loading policy but has no image decoding work.
        session.messages[0].attachments = [ChatAttachment(kind: .file, filename: "large.bin",
            mimeType: "application/octet-stream", byteCount: 20_100_000, base64Data: "")]
        store.sessions.append(session)
        let start = SessionLoadingRegression.events.count
        store.selectSession(session)
        check(await SessionLoadingRegression.waitVisible(session.id, after: start), "a conversation above 20 MB reveals before finishing its whole history")
        guard let model = SessionLoadingRegression.latestPresentation,
              let coordinator = model.captureOwner as? PreparedConversationList.Coordinator,
              let controller = coordinator.controller else {
            check(false, "large-history production list is attached"); return
        }
        let initialCount = model.entries.values.filter(\.ready).count
        check(initialCount >= 12 && initialCount < 60, "large-history reveal prepares the latest twelve rows first")
        model.isInteracting = { true }
        coordinator.parent.scrollController.suspendAutomaticFollowing()
        let anchorID = session.messages[52].id
        controller.collection.contentOffset.y = (controller.layout.y(for: anchorID) ?? 0) + 12
        await settle()
        let gestureOffset = controller.collection.contentOffset.y
        await settle()
        // 2026-09-24：手势期不再冻结几何，所以旧断言（contentSize 不变）已不成立。
        // 大历史准备会把上方一批占位高度换成真高度，而手势期禁止写偏移、也就不做锚点
        // 补偿 → contentSize 会变、眼前内容可能位移。必须一动不动的只有"我们的偏移写入"。
        check(abs(controller.collection.contentOffset.y - gestureOffset) < 0.5,
              "large-history preparation writes no scroll offset while a gesture owns the list (was \(gestureOffset), now \(controller.collection.contentOffset.y))")
        model.isInteracting = { false }
        let atRelease = coordinator.capturePosition()
        for _ in 0..<400 {
            if !model.isPreparing { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        await settle()
        check(!model.isPreparing && model.entries.values.filter(\.ready).count == 60,
              "silent production batches eventually prepare every remaining message")
        let after = coordinator.capturePosition()
        check(after?.id == atRelease?.id
            && abs((after?.offsetWithinMessage ?? 0) - (atRelease?.offsetWithinMessage ?? 0)) < 1,
              "silent batches after a gesture hold the reading point the user was left at")

        // 2026-09-27（只算新的）：apply() 的记账改成"结构没变就按位置比，不再每轮把
        // 全部消息复制进字典"，就绪循环也只看真正变了的那几行。这两条都是新分支，
        // 必须有断言证明它们**真的走到过**——否则回归全绿也可能只是快路径从未启用
        // （2026-09-25 那批的恢复入口就是这么结构不可达却全绿的）。
        check(coordinator.positionalScanCount > 0,
              "steady rounds take the positional scan instead of rebuilding the whole-message dictionary (\(coordinator.positionalScanCount) rounds)")
        check(coordinator.readyNarrowScanCount > 0,
              "steady rounds narrow the readiness scan to the rows that actually changed (\(coordinator.readyNarrowScanCount) rounds)")
        let notReady = session.messages.filter { !coordinator.readyIDs.contains($0.id) }
        check(notReady.isEmpty,
              "narrowing the readiness scan leaves no row stuck on its placeholder (\(notReady.count) of 60 never became ready)")

        guard let sessionIndex = store.sessions.firstIndex(where: { $0.id == session.id }) else {
            check(false, "differential: the large conversation is still in the store")
            return
        }

        // 对拍一：就地改一条已就绪的历史消息。"哪几行变了"必须**恰好**是这一条——
        // 期望值由测试直接拿 id 构造，不复用生产代码的判定，所以这是一次真对拍。
        // 用并集而不是最后一轮：改动之后还会有空转轮，只看最后一轮必然读到空集。
        let editedID = session.messages[7].id
        coordinator.regressionMarkChangedIDs()
        let positionalBefore = coordinator.positionalScanCount
        store.sessions[sessionIndex].messages[7].text += "\n\n追加一段，用来触发这一条消息的变化。"
        await settle()
        check(coordinator.positionalScanCount > positionalBefore,
              "an in-place content edit stays on the positional scan (structure did not change)")
        check(coordinator.changedIDsSinceMark == [editedID],
              "an in-place edit reports exactly that one row as changed (got \(coordinator.changedIDsSinceMark.count): \(coordinator.changedIDsSinceMark == [editedID] ? "match" : "mismatch"))")
        check(coordinator.readyIDs.contains(editedID),
              "an edited row stays ready instead of falling back to its placeholder")

        // 对拍二：追加一条消息。这一轮结构变了，必须回退到字典路径，而且新行要被
        // 报成"变了"，否则它的 cell 不会 configure，屏幕上就是一条永远空白的行。
        let appendedID = UUID()
        coordinator.regressionMarkChangedIDs()
        let dictionaryBefore = coordinator.dictionaryScanCount
        store.sessions[sessionIndex].messages.append(
            ChatMessage(id: appendedID, role: .user, text: "新增一行，用来触发结构变化"))
        await settle()
        check(coordinator.dictionaryScanCount > dictionaryBefore,
              "appending a message falls back to the dictionary scan for that round")
        check(coordinator.changedIDsSinceMark == [appendedID],
              "appending reports exactly the new row as changed (got \(coordinator.changedIDsSinceMark.count))")
    }

    /// 第 41 条以后每个对话一层列表，几层同时挂着：找现在显示的那层。
    static func findList(_ controller: UIViewController?) -> PreparedMessageListController? {
        var found: [PreparedMessageListController] = []
        func visit(_ controller: UIViewController) {
            if let list = controller as? PreparedMessageListController { found.append(list); return }
            controller.children.forEach(visit)
        }
        if let controller { visit(controller) }
        return found.first(where: \.isShownLayer) ?? found.first
    }
}

private extension ChatMessage {
    func withNewIdentityForRegression() -> ChatMessage { var copy = self; copy.id = UUID(); return copy }
}
