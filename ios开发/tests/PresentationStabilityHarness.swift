import Foundation

/// Standalone contract harness for the rich streaming presentation path.
///
/// The app currently has no XCTest target and the incremental parser is private
/// to MessageBubble.swift. This file therefore does two deliberately separate
/// things:
///
/// 1. It runs a small, deterministic reference model for the externally visible
///    contracts (grapheme-safe cursors, bounded pending tails, safe Markdown
///    boundaries, and atomic completion hand-off).
/// 2. It performs a source audit for the production gates that cannot be called
///    from an independent executable without changing access control.
///
/// It is intentionally not added to the Xcode target. Run it from the iOS
/// project directory with:
///
///   swiftc -parse-as-library tests/PresentationStabilityHarness.swift \
///     -o tmp/PresentationStabilityHarness && tmp/PresentationStabilityHarness
@main
struct PresentationStabilityHarness {
    private static var passed = 0
    private static var failed = 0

    static func main() throws {
        run("grapheme and source identity", testGraphemeAndSourceIdentity)
        run("reveal cadence and long first packet", testRevealCadenceAndLongFirstPacket)
        run("pending cursor and UTF-16 budget", testPendingCursorAndBudget)
        run("Markdown safe boundaries", testMarkdownSafeBoundaries)
        run("completion hand-off and latest wins", testCompletionHandoff)
        run("replacement lifecycle", testReplacementLifecycle)
        run("generation lease", testGenerationLease)
        run("production presentation gates", testProductionPresentationGates)

        print("PresentationStabilityHarness: \(passed)/\(passed + failed) passed")
        guard failed == 0 else {
            throw HarnessError.failed("\(failed) assertion(s) failed")
        }
    }

    // MARK: - Test cases

    private static func testGraphemeAndSourceIdentity() {
        let sourceID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        var reveal = RevealReference()

        let decomposedE = "e\u{301}"
        expect(decomposedE.count == 1, "combining fixture is one Character")
        reveal.apply("e", sourceID: sourceID, revision: 1)
        reveal.revealAllForTest()
        let beforeMutationRevision = reveal.sourceMutationRevision

        reveal.apply(decomposedE, sourceID: sourceID, revision: 2)
        expect(
            reveal.sourceMutationRevision > beforeMutationRevision,
            "combining mark advances the mutation revision even at equal Character count"
        )
        reveal.revealAllForTest()
        expect(reveal.visibleText == decomposedE, "combining mark replaces the released glyph")
        expect(reveal.stableTail == decomposedE, "stable tail has the recomposed glyph")

        let heart = "\u{2764}"
        let heartWithVariationSelector = "\u{2764}\u{FE0F}"
        expect(heart.count == heartWithVariationSelector.count, "variation selector fixture is one Character")
        reveal.apply(heart, sourceID: sourceID, revision: 3)
        reveal.revealAllForTest()
        let beforeVariationRevision = reveal.sourceMutationRevision
        reveal.apply(heartWithVariationSelector, sourceID: sourceID, revision: 4)
        expect(
            reveal.sourceMutationRevision > beforeVariationRevision,
            "variation selector changes the released grapheme revision"
        )
        reveal.revealAllForTest()
        expect(reveal.visibleText == heartWithVariationSelector, "variation selector is not left stale")

        let woman = "\u{1F469}"
        let developer = "\u{1F469}\u{200D}\u{1F4BB}"
        expect(woman.count == developer.count, "ZWJ fixture is one Character")
        reveal.apply(woman, sourceID: sourceID, revision: 5)
        reveal.revealAllForTest()
        let beforeZWJRevision = reveal.sourceMutationRevision
        reveal.apply(developer, sourceID: sourceID, revision: 6)
        expect(reveal.sourceMutationRevision > beforeZWJRevision, "ZWJ changes the released grapheme revision")
        reveal.revealAllForTest()
        expect(reveal.visibleText == developer, "ZWJ sequence replaces the old glyph")

        let plainReplacementBefore = reveal.sourceMutationRevision
        reveal.apply("abc", sourceID: sourceID, revision: 7)
        reveal.revealAllForTest()
        reveal.apply("xyz", sourceID: sourceID, revision: 8)
        expect(reveal.sourceMutationRevision > plainReplacementBefore, "non-prefix correction advances the mutation revision")
        reveal.revealAllForTest()
        expect(reveal.visibleText == "xyz", "non-prefix correction does not retain stale prefix")

        let oldGeneration = reveal.generation
        let retryID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        reveal.apply("retry", sourceID: retryID, revision: 1)
        expect(reveal.generation > oldGeneration, "a new source identity starts a new generation")
        expect(reveal.visibleText.isEmpty, "a new source is not accidentally appended to the old variant")
        reveal.revealAllForTest()
        expect(reveal.visibleText == "retry", "new variant can be revealed independently")
    }

    private static func testRevealCadenceAndLongFirstPacket() {
        let sourceID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        let longText = String(repeating: "0123456789abcdef", count: 8_000) // 128K Characters.
        var reveal = RevealReference()
        reveal.apply(longText, sourceID: sourceID, revision: 1)

        expect(reveal.displayedCharacterCount == 0, "a large first snapshot does not render synchronously")
        reveal.tick()
        expect(reveal.displayedCharacterCount <= RevealReference.maximumCharactersPerFrame, "one frame is bounded")
        let countAfterFirstFrame = reveal.displayedCharacterCount

        for _ in 0..<40 {
            reveal.tick()
        }
        expect(
            reveal.displayedCharacterCount - countAfterFirstFrame <= 40 * RevealReference.maximumCharactersPerFrame,
            "display cadence remains capped during a burst"
        )
        expect(reveal.displayedCharacterCount < longText.count, "a burst is not dumped in one update")
        expect(reveal.stableTail.count <= RevealReference.maximumStableTailCharacters, "stable tail is bounded")

        reveal.apply(longText, sourceID: sourceID, revision: 2, isFinishing: true)
        reveal.revealAllForTest()
        expect(reveal.displayedCharacterCount == longText.count, "completion drains the authoritative source")
        expect(reveal.visibleText == longText, "long first packet remains lossless")
        expect(reveal.stableTail == String(longText.suffix(RevealReference.maximumStableTailCharacters)), "tail keeps newest text")

        // A provider may split CRLF between two snapshots. A lone CR is held
        // out of the playable cursor until the following LF (or completion).
        var crlfReveal = RevealReference()
        let crlfID = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!
        crlfReveal.apply("line\r", sourceID: crlfID, revision: 1)
        crlfReveal.tick()
        crlfReveal.tick()
        expect(crlfReveal.displayedCharacterCount == 4, "a lone CR is not released as a visible glyph")
        crlfReveal.apply("line\r\nnext", sourceID: crlfID, revision: 2)
        crlfReveal.revealAllForTest()
        expect(crlfReveal.visibleText == "line\r\nnext", "CRLF split recomposes without dropping the newline")
    }

    private static func testPendingCursorAndBudget() {
        var pending = PendingTailReference()
        var source = ""
        let pieces = [
            "alpha ",
            "e\u{301}",
            "\r\n",
            "👩\u{200D}\u{1F4BB}",
            "\n```swift\nlet value = 42\n```,\n",
            "$$\nx^2\n$$\n"
        ]

        for piece in pieces {
            source.append(piece)
            pending.submitDisplayed(source)
            expect(
                pending.pendingCharacterCount == pending.displayedCharacterCount - pending.committedCharacterCount,
                "pending cursor uses Character counts after Unicode append"
            )
            expect(
                pending.pendingUTF16Count <= PendingTailReference.maximumPendingUTF16,
                "pending source stays under the UTF-16 hard budget"
            )
            expect(pending.representedText == source, "pending plus committed text is lossless")
        }

        let largeSource = String(repeating: "x", count: 100_000)
        pending = PendingTailReference()
        pending.submitDisplayed(largeSource)
        expect(pending.displayedCharacterCount == largeSource.count, "100K first packet updates the absolute cursor")
        expect(pending.pendingUTF16Count <= PendingTailReference.maximumPendingUTF16, "100K first packet is trimmed to budget")
        expect(pending.pendingUTF16Count <= PendingTailReference.retainedPendingUTF16, "ASCII pressure leaves only the retained pending tail")
        expect(
            pending.pendingCharacterCount == pending.displayedCharacterCount - pending.committedCharacterCount,
            "trimmed first packet keeps the cursor invariant"
        )
        expect(pending.representedText == largeSource, "budget pressure moves exact prefix into fallback chunks")
        expect(!pending.fallbackChunks.isEmpty, "budget pressure creates bounded fallback chunks")

        let preview = pending.preview(maximumUTF16: 4_096)
        expect(preview.utf16.count <= 4_096, "published preview is bounded by UTF-16")
        expect(largeSource.hasSuffix(preview), "published preview is the newest suffix")

        let extendedSource = largeSource + "tail"
        pending.submitDisplayed(extendedSource)
        expect(pending.representedText == extendedSource, "appending after budget trimming does not duplicate the retained tail")
        expect(
            pending.pendingCharacterCount == pending.displayedCharacterCount - pending.committedCharacterCount,
            "post-trim append keeps the absolute Character cursor invariant"
        )

        let emojiSource = String(repeating: "👩\u{200D}\u{1F4BB}", count: 20_000)
        pending = PendingTailReference()
        pending.submitDisplayed(emojiSource)
        expect(pending.pendingUTF16Count <= PendingTailReference.maximumPendingUTF16, "emoji first packet respects UTF-16 budget")
        expect(
            pending.pendingCharacterCount == pending.displayedCharacterCount - pending.committedCharacterCount,
            "emoji first packet keeps Character and absolute cursors aligned"
        )
        expect(pending.representedText == emojiSource, "emoji budget trimming preserves complete graphemes")
        let emojiPreview = pending.preview(maximumUTF16: 4_096)
        expect(emojiPreview.utf16.count <= 4_096, "emoji preview stays within UTF-16 budget")
        expect(emojiSource.hasSuffix(emojiPreview), "emoji preview never splits the newest grapheme")
    }

    private static func testMarkdownSafeBoundaries() {
        let fenceOpen = "Intro paragraph.\n\n```swift\nlet value = 42\n"
        let fenceOpenEnd = MarkdownBoundaryReference.safePrefixEnd(in: fenceOpen)
        expect(
            slice(fenceOpen, characters: fenceOpenEnd) == "Intro paragraph.\n\n",
            "an unclosed fence leaves only the preceding paragraph safe"
        )

        let fenceClosed = fenceOpen + "```\n\nAfter the code."
        let fenceClosedEnd = MarkdownBoundaryReference.safePrefixEnd(in: fenceClosed)
        let safeFenceText = slice(fenceClosed, characters: fenceClosedEnd)
        expect(safeFenceText.contains("```swift\nlet value = 42\n```\n"), "a closed fence becomes one safe block")
        expect(!safeFenceText.hasSuffix("After the code."), "an active trailing paragraph remains pending")

        let displayMathOpen = "Before.\n\n$$\nx^2 + 1\n"
        let displayMathOpenEnd = MarkdownBoundaryReference.safePrefixEnd(in: displayMathOpen)
        expect(slice(displayMathOpen, characters: displayMathOpenEnd) == "Before.\n\n", "unclosed display math stays in the tail")

        let displayMathClosed = displayMathOpen + "$$\n\nAfter."
        let displayMathClosedEnd = MarkdownBoundaryReference.safePrefixEnd(in: displayMathClosed)
        let safeMathText = slice(displayMathClosed, characters: displayMathClosedEnd)
        expect(safeMathText.contains("$$\nx^2 + 1\n$$\n"), "closed display math becomes safe")
        expect(!safeMathText.hasSuffix("After."), "text after math remains pending")

        let bracketMath = "Before\r\n\r\n\\[\r\nx + y\r\n\\]\r\r\nTail"
        let bracketEnd = MarkdownBoundaryReference.safePrefixEnd(in: bracketMath)
        let bracketSafe = slice(bracketMath, characters: bracketEnd)
        expect(bracketSafe.contains("\\]\r"), "bracket math closes across CRLF input")
        expect(bracketSafe.utf16.count > 0 && bracketEnd <= bracketMath.count, "CRLF offsets remain valid Character offsets")

        let heading = "Body\n\n# Heading\n\nTail"
        let headingEnd = MarkdownBoundaryReference.safePrefixEnd(in: heading)
        expect(slice(heading, characters: headingEnd).hasSuffix("# Heading\n\n"), "heading and its separating blank line are safe")
    }

    private static func testCompletionHandoff() {
        let fullSource = """
        Intro paragraph.

        ```swift
        let answer = 42
        ```

        $$
        x^2 + y^2
        $$

        Final paragraph with 👩‍💻 and é.
        """

        var handoff = CompletionHandoffReference()
        var cursor = fullSource.startIndex
        var prefixes: [String] = []
        while cursor < fullSource.endIndex {
            let next = fullSource.index(cursor, offsetBy: 5, limitedBy: fullSource.endIndex) ?? fullSource.endIndex
            prefixes.append(String(fullSource[..<next]))
            cursor = next
        }

        for prefix in prefixes {
            handoff.submitDisplayed(prefix)
            expect(handoff.representedText == prefix, "incremental chunks plus pending tail stay lossless")
            expect(handoff.pendingCharacterCount == prefix.count - handoff.committedCharacterCount, "handoff cursor stays in Character units")
        }
        expect(!handoff.pendingText.isEmpty, "the final active paragraph remains a single pending tail")

        let firstRequest = handoff.requestCompletion()
        let secondRequest = handoff.requestCompletion()
        let beforeStaleResolve = handoff.renderedText
        expect(!handoff.resolveCompletion(firstRequest.revision, source: fullSource + " stale"), "stale completion result is discarded")
        expect(handoff.renderedText == beforeStaleResolve, "stale result cannot blank or replace the mounted surface")
        expect(handoff.resolveCompletion(secondRequest.revision, source: fullSource), "latest completion result commits")
        expect(handoff.completedText == fullSource, "completion uses the authoritative full source")
        expect(handoff.renderedText == fullSource, "completion hand-off is lossless")
        expect(handoff.didPublishAtomicCompletion, "completion publishes one non-empty atomic surface")
    }

    private static func testReplacementLifecycle() {
        var lifecycle = ReplacementLifecycleReference(mountedText: "0123456789")

        let firstRequest = lifecycle.requestReplacement(
            source: "abcdefghij",
            displayedCharacterCount: 10,
            sourceMutationRevision: 1
        )
        expect(firstRequest != nil, "a bounded source replacement is queued")

        // A newer correction can arrive while the first detached parse is
        // still running. The old result must never overwrite the newer source.
        let secondRequest = lifecycle.requestReplacement(
            source: "ABCDEFGHIJ",
            displayedCharacterCount: 10,
            sourceMutationRevision: 2
        )
        expect(secondRequest != nil && secondRequest != firstRequest, "new mutation supersedes an in-flight replacement")
        if let firstRequest {
            expect(!lifecycle.resolve(firstRequest, source: "abcdefghij"), "stale replacement result is ignored")
        }
        if let secondRequest {
            expect(lifecycle.resolve(secondRequest, source: "ABCDEFGHIJ"), "latest replacement result commits")
        }
        expect(lifecycle.mountedText == "ABCDEFGHIJ", "latest same-count bytes remain mounted")
        expect(!lifecycle.requiresFullReplacement, "a committed replacement releases the full-repair latch")
        expect(lifecycle.canApplyTailMutation(sourceMutationRevision: 3), "a later tail mutation can use the fast path after commit")

        // While a full replacement is still detached, a newer mutation must
        // not sneak through the tail path. It has to supersede the old parse
        // with another full replacement, then release the latch only after
        // that newest request commits.
        lifecycle = ReplacementLifecycleReference(mountedText: "old")
        let inFlightRequest = lifecycle.requestReplacement(
            source: "first correction",
            displayedCharacterCount: 16,
            sourceMutationRevision: 10
        )!
        expect(!lifecycle.canApplyTailMutation(sourceMutationRevision: 11), "new mutation cannot append onto an in-flight full replacement")
        let supersedingRequest = lifecycle.requestReplacement(
            source: "second correction",
            displayedCharacterCount: 17,
            sourceMutationRevision: 11
        )
        expect(supersedingRequest != nil && supersedingRequest != inFlightRequest, "newer mutation queues a replacement instead of tail-appending")
        expect(!lifecycle.resolve(inFlightRequest, source: "first correction"), "superseded full replacement remains stale")
        if let supersedingRequest {
            expect(lifecycle.resolve(supersedingRequest, source: "second correction"), "superseding replacement commits")
        }
        expect(!lifecycle.requiresFullReplacement, "newest replacement clears the full-repair latch")

        // A correction may also shrink the displayed source while a parse is
        // in flight. The old count cannot be used as a permanent defer marker.
        lifecycle = ReplacementLifecycleReference(mountedText: "0123456789")
        let longRequest = lifecycle.requestReplacement(
            source: "abcdefghij",
            displayedCharacterCount: 10,
            sourceMutationRevision: 3
        )!
        let shrinkRequest = lifecycle.requestReplacement(
            source: "short",
            displayedCharacterCount: 5,
            sourceMutationRevision: 4
        )
        expect(shrinkRequest != nil, "a shrink creates a replacement for the new cursor")
        expect(!lifecycle.resolve(longRequest, source: "abcdefghij"), "old-count parse cannot commit after shrink")
        if let shrinkRequest {
            expect(lifecycle.resolve(shrinkRequest, source: "short"), "shrunk replacement commits")
        }
        expect(lifecycle.mountedText == "short", "shrink does not resurrect stale suffix")

        // Detaching a lazy row cancels the worker but does not acknowledge the
        // mutation. Re-attachment must retry the same revision exactly once.
        lifecycle = ReplacementLifecycleReference(mountedText: "old")
        let detachedRequest = lifecycle.requestReplacement(
            source: "new",
            displayedCharacterCount: 3,
            sourceMutationRevision: 5
        )!
        lifecycle.stop()
        let retryRequest = lifecycle.resume(
            source: "new",
            displayedCharacterCount: 3,
            sourceMutationRevision: 5
        )
        expect(retryRequest != nil && retryRequest != detachedRequest, "cancelled replacement retries on re-attach")
        expect(!lifecycle.resolve(detachedRequest, source: "new"), "cancelled worker cannot commit after re-attach")
        if let retryRequest {
            expect(lifecycle.resolve(retryRequest, source: "new"), "re-attach retry commits")
        }
        expect(lifecycle.resume(source: "new", displayedCharacterCount: 3, sourceMutationRevision: 5) == nil, "handled retry is not scheduled twice")

        // Oversized live corrections stay deferred while the source grows, and
        // completion is the authority that clears that defer state.
        lifecycle = ReplacementLifecycleReference(mountedText: "seed")
        expect(
            lifecycle.requestReplacement(
                source: String(repeating: "x", count: 100_000),
                displayedCharacterCount: 100_000,
                sourceMutationRevision: 6
            ) == nil,
            "oversized replacement is deferred"
        )
        expect(lifecycle.isDeferred, "oversized replacement records a defer marker")
        expect(
            lifecycle.requestReplacement(
                source: String(repeating: "x", count: 100_001),
                displayedCharacterCount: 100_001,
                sourceMutationRevision: 6
            ) == nil,
            "appending to a deferred oversized source stays deferred"
        )
        lifecycle.complete(source: String(repeating: "x", count: 100_001), sourceMutationRevision: 6)
        expect(!lifecycle.isDeferred && lifecycle.completed, "completion clears deferred replacement state")
        expect(
            lifecycle.resume(
                source: String(repeating: "x", count: 100_001),
                displayedCharacterCount: 100_001,
                sourceMutationRevision: 6
            ) == nil,
            "completed source does not rerun replacement after re-attach"
        )

        // Completion also wins over an in-flight bounded replacement.
        lifecycle = ReplacementLifecycleReference(mountedText: "old")
        let abandonedRequest = lifecycle.requestReplacement(
            source: "new",
            displayedCharacterCount: 3,
            sourceMutationRevision: 7
        )!
        lifecycle.stop()
        lifecycle.complete(source: "authoritative", sourceMutationRevision: 7)
        expect(!lifecycle.resolve(abandonedRequest, source: "new"), "completion invalidates a cancelled replacement")
        expect(lifecycle.mountedText == "authoritative", "completion remains authoritative after stop")

        // A same-generation window slide has no source mutation revision, but
        // it still invalidates the mounted tree. Its commit must release the
        // full-repair latch so the next ordinary append is not forced through
        // a whole-document replacement forever.
        lifecycle = ReplacementLifecycleReference(mountedText: "window-old")
        let windowRequest = lifecycle.requestWindowReplacement(
            source: "window-new",
            displayedCharacterCount: 10
        )
        expect(windowRequest != nil, "same-generation window replacement is queued")
        if let windowRequest {
            expect(lifecycle.resolve(windowRequest, source: "window-new"), "window replacement commits")
        }
        expect(!lifecycle.requiresFullReplacement, "window replacement releases the full-repair latch")
        expect(lifecycle.canApplyTailMutation(sourceMutationRevision: 12), "append after window replacement is not permanently deferred")
    }

    private static func testProductionPresentationGates() throws {
        let messageBubble = try readProjectFile("Wenxia/Views/MessageBubble.swift")
        let scrollSupport = try readProjectFile("Wenxia/Views/ChatScrollSupport.swift")
        let chatView = try readProjectFile("Wenxia/Views/ChatView.swift")

        expect(messageBubble.contains("CADisplayLink"), "production reveal clock is display-link driven")
        expect(messageBubble.contains("sourceMutationRevision"), "production tracks same-count grapheme mutations")
        expect(messageBubble.contains("sourceMutationCanReplacePendingTail"), "production has a bounded tail replacement path")
        expect(messageBubble.contains("maximumPendingSourceUTF16 = 64_000"), "production bounds an unclosed pending source")
        expect(messageBubble.contains("maximumDisplayedReplacementUTF16 = 64_000"), "production bounds long live replacements")
        expect(messageBubble.contains("completionRequestIsCurrent"), "production rejects stale completion parses")
        expect(messageBubble.contains("matchingIncrementalPrefix"), "production compares incremental AST before completion splice")
        // 第 181 条（11-18）：10-09 第 37 条起核对的是"正在写的这一段恰好是已提交到已收到之间的字"，写法跟着改。
        expect(messageBubble.contains("pendingSourceCharacterCount == receivedCharacterCount - committedCharacterCount"), "production checks pending Character cursor before tail replacement")
        expect(messageBubble.contains("handledSourceMutationRevision"), "production acknowledges handled mutation revisions")
        expect(messageBubble.contains("pendingReplacementMutationRevision"), "production tracks in-flight replacement revision")
        expect(messageBubble.contains("deferredReplacementMutationRevision"), "production tracks deferred replacement revision")
        expect(messageBubble.contains("needsReconcileOnResume"), "production retries cancelled replacement after re-attach")
        expect(messageBubble.contains("generationReplacementPending"), "production keeps a generation replacement lease")
        expect(messageBubble.contains("preservingPresentation: true"), "generation reset preserves the mounted surface")
        expect(messageBubble.contains("publicationIsCurrent"), "completion waits for an atomic cursor publication")
        expect(messageBubble.contains(".id(streamID)"), "parser identity is stable across source generations")
        expect(!messageBubble.contains(".id(StreamingMarkdownOwnerIdentity"), "generation changes do not destroy the parser owner")
        expect(messageBubble.contains("deferredOversizedReplacementCharacterCount = nil"), "production clears oversized defer markers")
        let replacementCommitBody = sourceRegion(
            messageBubble,
            from: "private func commitDisplayedReplacement",
            to: "private func commitIncrementalFragment"
        )
        expect(
            replacementCommitBody.contains("requiresFullReplacement = false"),
            "replacement commit releases the full-repair latch"
        )
        expect(
            replacementCommitBody.contains("request.isWindowReplacement"),
            "replacement commit distinguishes same-generation window repairs"
        )
        expect(scrollSupport.contains("ownerID"), "scroll observer teardown is owner-scoped")
        expect(scrollSupport.contains("requestScrollToBottomAfterLayout"), "scroll support has an explicit post-layout follow path")
        expect(scrollSupport.contains("contentOffsetChanged"), "scroll metrics observe programmatic offset changes")
        expect(chatView.contains("streamRevision"), "ChatView uses a revision signal instead of recounting full text")

        // The 2026-09-09 native engine replaced the old frame-budget queue.
        let mathView = try readProjectFile("Wenxia/Views/MathView.swift")
        expect(
            mathView.contains("private actor DisplayFormulaWorker"),
            "display formula parsing and painting stay on the worker actor"
        )
        expect(
            messageBubble.contains("BlockMathRenderer.cached(request: request)"),
            "remounted formulas synchronously reuse an already painted surface"
        )
        expect(
            mathView.contains("lease == epoch"),
            "memory clear invalidates a pending surface-cache insertion"
        )
        expect(
            messageBubble.contains("func retryDeferredOversizedReplacement"),
            "deferred oversized replacement has its one-shot retry entry"
        )
        expect(
            messageBubble.contains("isWindowReplacement: isWindowReplacement")
                && messageBubble.contains("sourceMutationRevision: isWindowReplacement ? nil : sourceMutationRevision"),
            "replacement request records window vs mutation identity"
        )
        let chatStore = try readProjectFile("Wenxia/Services/ChatStore.swift")
        expect(
            chatStore.contains("failRunningToolProcessSegments(in: &session.messages[location.messageIndex])"),
            "ordinary assistant error terminates running tool segments"
        )
        expect(
            messageBubble.contains("nonisolated static func =="),
            "message bubble equality is nonisolated and value-based"
        )
        expect(
            chatView.contains(".equatable()"),
            "message rows evaluate equality so unchanged rows are skipped"
        )

        // 2026-09-04 <mark> highlight support
        let renderer = try readProjectFile("Wenxia/Views/RichMarkdownRenderer.swift")
        expect(
            renderer.contains("case highlight([RichMarkdownInline])"),
            "rich inline has a highlight node"
        )
        // 第 207 条第二轮（2026-11-18）：语法树转换从 RichMarkdownRenderer.swift 原样搬到了 RichMarkdownASTConverter.swift，这两条跟着去那里找。
        let astConverter = try readProjectFile("Wenxia/Views/RichMarkdownASTConverter.swift")
        expect(
            astConverter.contains("case \"mark\": style = .highlight"),
            "mark open/close tags are recognized (2026-10-07: matched by tag name, attributes ignored)"
        )
        expect(
            astConverter.contains(".highlight(nestedContent)"),
            "mark pair folds into a highlight node"
        )
        // 第 207 条第 1 步（2026-11-16）：行内渲染从 MessageBubble.swift 原样搬到了 MarkdownInlineRenderer.swift，这两条跟着去那里找。
        let inlineRenderer = try readProjectFile("Wenxia/Views/MarkdownInlineRenderer.swift")
        expect(
            inlineRenderer.contains("isHighlighted"),
            "highlight carries into rendering traits"
        )
        expect(
            inlineRenderer.contains("systemYellow") && inlineRenderer.contains("withAlphaComponent(0.32)"),
            "highlight renders a soft yellow background"
        )
        // Streaming tail must not re-parse Markdown on every delta.
        // 第 181 条（11-18）：正在写的尾巴后来交给 StreamingMarkdownTailView，按段分：普通文字仍是不解析的
        // PendingMarkdownText，代码、列表、表格那几段走各自的轻量显示。检查跟着改成这两处。
        expect(
            messageBubble.contains("StreamingMarkdownTailView(text: presentation.pendingText")
                && messageBubble.contains("PendingMarkdownText(text: value, usesStreamingThreshold: true)"),
            "active tail uses a plain preview surface while streaming"
        )

        // 2026-09-18 用户要求："真正的回到底部再自动跟随，而不是向下滑一点
        // 就跟随"。恢复跟随的位置判定改用真正的物理底部（0.75pt），24pt 的
        // 宽松带不再参与 rearm，否则流式期间页面持续增长时，用户往上滑看
        // 历史、停在离底十几点的位置就会被拽回底部。
        expect(
            chatView.contains("trueBottomThreshold = ChatScrollController.physicalBottomThreshold"),
            "resuming automatic following requires the true physical bottom"
        )
        expect(
            chatView.contains("if isTrulyAtBottom, mayResumeFollowing {"),
            "only a true bottom position re-arms automatic following"
        )
        expect(
            !chatView.contains("if isActuallyAtBottom, mayResumeFollowing {"),
            "the loose 24pt band no longer re-arms automatic following"
        )
        expect(
            chatView.contains("bottomVisibleCorrectionThreshold: CGFloat = 12"),
            "following corrects only after a visible band of growth"
        )
    }

    private static func testGenerationLease() {
        var lease = GenerationLeaseReference(mountedText: "old surface")
        lease.beginGeneration(2)
        expect(lease.mountedText == "old surface", "generation reset keeps the last valid surface mounted")
        expect(lease.isReplacementPending, "generation reset creates a replacement lease")

        let firstRequest = lease.queueReplacement(source: "new surface")
        expect(firstRequest != nil, "first visible source queues a generation replacement")
        if let firstRequest {
            lease.deferSource("newer surface")
            expect(!lease.resolve(firstRequest, source: "new surface"), "a superseded generation result cannot commit")
            let secondRequest = lease.queueReplacement(source: "newer surface")
            expect(secondRequest != nil, "a newer source supersedes the first replacement")
            if let secondRequest {
                expect(lease.resolve(secondRequest, source: "newer surface"), "the newest replacement commits atomically")
            }
        }
        expect(lease.mountedText == "newer surface", "replacement commit swaps the surface without an empty state")
        expect(!lease.isReplacementPending, "replacement commit releases the generation lease")

        lease.beginGeneration(3)
        let completion = lease.submitCompletion("authoritative")
        expect(lease.mountedText == "newer surface", "completion parsing keeps the previous surface mounted")
        expect(lease.resolveCompletion(completion), "completion authority can replace a pending generation lease")
        expect(lease.mountedText == "authoritative", "completion publishes the authoritative source")
    }

    private static func sourceRegion(
        _ source: String,
        from startMarker: String,
        to endMarker: String
    ) -> String {
        guard let startRange = source.range(of: startMarker),
              let endRange = source.range(
                  of: endMarker,
                  range: startRange.upperBound..<source.endIndex
              ) else {
            return ""
        }
        return String(source[startRange.lowerBound..<endRange.lowerBound])
    }

    private static func readProjectFile(_ relativePath: String) throws -> String {
        let fileManager = FileManager.default
        let currentDirectory = URL(fileURLWithPath: fileManager.currentDirectoryPath)
        let harnessURL = URL(
            fileURLWithPath: #filePath,
            relativeTo: currentDirectory
        ).standardizedFileURL
        let harnessProjectRoot = harnessURL
            .deletingLastPathComponent() // tests/
            .deletingLastPathComponent() // ios project root
        let candidates = [
            currentDirectory.appendingPathComponent(relativePath),
            harnessProjectRoot.appendingPathComponent(relativePath)
        ]
        for candidate in candidates {
            if fileManager.fileExists(atPath: candidate.path) {
                return try String(contentsOf: candidate, encoding: .utf8)
            }
        }
        throw HarnessError.failed(
            "unable to locate project file \(relativePath) from \(currentDirectory.path)"
        )
    }

    // MARK: - Runner

    private static func run(_ name: String, _ body: () throws -> Void) {
        let startedAt = Date()
        let beforeFailures = failed
        do {
            try body()
        } catch {
            failed += 1
            print("FAIL [\(name)]: \(error) (elapsed \(Date().timeIntervalSince(startedAt))s)")
            return
        }
        let elapsed = String(format: "%.3fs", Date().timeIntervalSince(startedAt))
        if failed == beforeFailures {
            print("CASE PASS: \(name) (\(elapsed))")
        } else {
            print("CASE FAIL: \(name) (\(elapsed))")
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ label: String) {
        if condition() {
            passed += 1
            print("PASS: \(label)")
        } else {
            failed += 1
            print("FAIL: \(label)")
        }
    }

    private static func slice(_ text: String, characters: Int) -> String {
        guard characters > 0 else { return "" }
        let end = text.index(
            text.startIndex,
            offsetBy: min(characters, text.count),
            limitedBy: text.endIndex
        ) ?? text.endIndex
        return String(text[..<end])
    }
}

// MARK: - Reveal reference

private struct RevealReference {
    static let maximumCharactersPerFrame = 3
    static let maximumStableTailCharacters = 12_000

    private(set) var targetText = ""
    private(set) var displayedCharacterCount = 0
    private(set) var generation: UInt64 = 0
    private(set) var sourceMutationRevision: UInt64 = 0
    private(set) var stableTail = ""

    private var targetCharacters: [Character] = []
    private var sourceID: UUID?
    private var sourceRevision: Int?
    private var isFinishing = false

    var visibleText: String {
        String(targetCharacters.prefix(displayedCharacterCount))
    }

    mutating func apply(
        _ text: String,
        sourceID incomingID: UUID,
        revision incomingRevision: Int,
        isFinishing: Bool = false
    ) {
        if let sourceID, sourceID != incomingID {
            resetForNewSource()
        }
        if let sourceRevision, incomingRevision < sourceRevision {
            resetForNewSource()
        }

        let oldText = targetText
        let oldCharacters = targetCharacters
        let oldUTF8Count = oldText.utf8.count
        let incomingUTF8Count = text.utf8.count
        let hasBytePrefix = text.utf8.starts(with: oldText.utf8)
        let appendedText = hasBytePrefix && incomingUTF8Count > oldUTF8Count
            ? String(decoding: text.utf8.dropFirst(oldUTF8Count), as: UTF8.self)
            : ""

        var mutatesReleasedGrapheme = false
        if hasBytePrefix,
           !appendedText.isEmpty,
           !oldCharacters.isEmpty,
           displayedCharacterCount >= oldCharacters.count,
           let oldLast = oldCharacters.last {
            let recomposed = Array(String(oldLast) + appendedText)
            mutatesReleasedGrapheme = recomposed.first != oldLast
        }

        let replacement = !oldText.isEmpty && (!hasBytePrefix || mutatesReleasedGrapheme)
        if replacement {
            sourceMutationRevision &+= 1
        }

        targetText = text
        targetCharacters = Array(text)
        self.sourceID = incomingID
        self.sourceRevision = incomingRevision
        self.isFinishing = isFinishing
        displayedCharacterCount = min(displayedCharacterCount, targetCharacters.count)
        if replacement {
            rebuildStableTail()
        }
    }

    mutating func tick() {
        let playableCount = (!isFinishing && targetText.last == "\r")
            ? max(0, targetCharacters.count - 1)
            : targetCharacters.count
        guard displayedCharacterCount < playableCount else {
            rebuildStableTail()
            return
        }
        let step = min(Self.maximumCharactersPerFrame, playableCount - displayedCharacterCount)
        let oldDisplayedCharacterCount = displayedCharacterCount
        displayedCharacterCount += step
        appendToStableTail(
            String(targetCharacters[oldDisplayedCharacterCount..<displayedCharacterCount])
        )
    }

    mutating func revealAllForTest() {
        isFinishing = true
        while displayedCharacterCount < targetCharacters.count {
            tick()
        }
    }

    private mutating func resetForNewSource() {
        generation &+= 1
        targetText = ""
        targetCharacters = []
        displayedCharacterCount = 0
        stableTail = ""
        sourceMutationRevision = 0
        sourceID = nil
        sourceRevision = nil
    }

    private mutating func rebuildStableTail() {
        let end = min(displayedCharacterCount, targetCharacters.count)
        let start = max(0, end - Self.maximumStableTailCharacters)
        stableTail = String(targetCharacters[start..<end])
    }

    private mutating func appendToStableTail<S: StringProtocol>(_ characters: S) {
        guard !characters.isEmpty else { return }
        stableTail.append(contentsOf: characters)
        if stableTail.count > Self.maximumStableTailCharacters {
            stableTail = String(stableTail.suffix(Self.maximumStableTailCharacters))
        }
    }
}

// MARK: - Pending-tail reference

private struct PendingTailReference {
    static let maximumPendingUTF16 = 64_000
    static let retainedPendingUTF16 = 32_000
    static let fallbackChunkUTF16 = 16_384

    private(set) var committedText = ""
    private(set) var pendingText = ""
    private(set) var displayedCharacterCount = 0
    private(set) var committedCharacterCount = 0
    private(set) var fallbackChunks: [String] = []

    var pendingCharacterCount: Int { pendingText.count }
    var pendingUTF16Count: Int { pendingText.utf16.count }
    var representedText: String { committedText + pendingText }

    mutating func submitDisplayed(_ source: String) {
        if !source.hasPrefix(representedText) {
            // A source rewrite is a new owner in production. Keeping this
            // branch explicit makes accidental append-after-rewrite visible.
            committedText = ""
            pendingText = ""
            committedCharacterCount = 0
            fallbackChunks.removeAll()
        }

        let representedCount = representedText.count
        let delta = String(source.dropFirst(representedCount))
        pendingText.append(contentsOf: delta)
        displayedCharacterCount = source.count
        enforceBudget()
    }

    func preview(maximumUTF16: Int) -> String {
        pendingText.suffix(upToUTF16Count: maximumUTF16)
    }

    private mutating func enforceBudget() {
        guard pendingUTF16Count > Self.maximumPendingUTF16 else { return }
        let trimBudget = max(1, pendingUTF16Count - Self.retainedPendingUTF16)
        let prefix = pendingText.prefix(upToUTF16Count: trimBudget)
        guard !prefix.isEmpty else { return }

        var cursor = prefix.startIndex
        var chunkStart = cursor
        var chunkUTF16 = 0
        while cursor < prefix.endIndex {
            let next = prefix.index(after: cursor)
            chunkUTF16 += prefix[cursor..<next].utf16.count
            cursor = next
            if chunkUTF16 >= Self.fallbackChunkUTF16 || cursor == prefix.endIndex {
                let chunk = String(prefix[chunkStart..<cursor])
                if !chunk.isEmpty {
                    fallbackChunks.append(chunk)
                }
                chunkStart = cursor
                chunkUTF16 = 0
            }
        }

        committedText.append(contentsOf: prefix)
        committedCharacterCount += prefix.count
        pendingText = String(pendingText.dropFirst(prefix.count))
    }
}

// MARK: - Markdown boundary reference

private enum MarkdownBoundaryReference {
    private enum OpenContainer {
        case list
        case blockquote
    }

    static func safePrefixEnd(in text: String) -> Int {
        var fenceMarker: Character?
        var fenceLength = 0
        var displayDollarOpen = false
        var bracketMathOpen = false
        var openContainer: OpenContainer?
        var pendingContainerBlankEnd: Int?
        var lastSafeIndex = 0
        var consumedCharacters = 0
        var currentLine = ""
        var lines: [(text: String, hasTerminatingNewline: Bool, end: Int)] = []

        for character in text {
            consumedCharacters += 1
            if character.isNewlineForHarness {
                lines.append((currentLine, true, consumedCharacters))
                currentLine.removeAll(keepingCapacity: true)
            } else {
                currentLine.append(character)
            }
        }
        lines.append((currentLine, false, consumedCharacters))

        for lineInfo in lines {
            let line = lineInfo.text
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasTerminatingNewline = lineInfo.hasTerminatingNewline
            let lineEnd = lineInfo.end

            if let marker = fenceMarker {
                if trimmed.first == marker {
                    let count = trimmed.prefix { $0 == marker }.count
                    if count >= fenceLength,
                       trimmed.dropFirst(count).allSatisfy(\.isWhitespace) {
                        fenceMarker = nil
                        fenceLength = 0
                        if hasTerminatingNewline {
                            lastSafeIndex = lineEnd
                        }
                    }
                }
                continue
            } else if let first = trimmed.first,
                      first == "`" || first == "~" {
                let count = trimmed.prefix { $0 == first }.count
                if count >= 3 {
                    fenceMarker = first
                    fenceLength = count
                    continue
                }
            }

            let displayDollarCount = countOccurrences(of: "$$", in: trimmed)
            if displayDollarCount % 2 == 1 {
                displayDollarOpen.toggle()
                if !displayDollarOpen, hasTerminatingNewline {
                    lastSafeIndex = lineEnd
                }
            }

            if trimmed.contains("\\[") {
                bracketMathOpen = true
            }
            if trimmed.contains("\\]") {
                bracketMathOpen = false
                if hasTerminatingNewline {
                    lastSafeIndex = lineEnd
                }
            }

            if !displayDollarOpen, !bracketMathOpen {
                if let container = openContainer {
                    if trimmed.isEmpty {
                        if hasTerminatingNewline {
                            pendingContainerBlankEnd = lineEnd
                        }
                    } else if let pendingBoundary = pendingContainerBlankEnd {
                        if continues(container, rawLine: line, trimmed: trimmed) {
                            pendingContainerBlankEnd = nil
                        } else {
                            lastSafeIndex = pendingBoundary
                            openContainer = containerStarted(by: line, trimmed: trimmed)
                            pendingContainerBlankEnd = nil
                            if openContainer == nil,
                               hasTerminatingNewline,
                               isSelfContainedLineBlock(trimmed) {
                                lastSafeIndex = lineEnd
                            }
                        }
                    }
                } else if trimmed.isEmpty, hasTerminatingNewline {
                    lastSafeIndex = lineEnd
                } else {
                    openContainer = containerStarted(by: line, trimmed: trimmed)
                    if openContainer == nil,
                       hasTerminatingNewline,
                       isSelfContainedLineBlock(trimmed) {
                        lastSafeIndex = lineEnd
                    }
                }
            }
        }

        return lastSafeIndex
    }

    private static func containerStarted(by rawLine: String, trimmed: String) -> OpenContainer? {
        if isBlockquoteLine(rawLine) { return .blockquote }
        if isTopLevelListMarker(rawLine) { return .list }
        return nil
    }

    private static func continues(_ container: OpenContainer, rawLine: String, trimmed: String) -> Bool {
        switch container {
        case .blockquote:
            return isBlockquoteLine(rawLine)
        case .list:
            return leadingSpaceCount(in: rawLine) >= 2 || isTopLevelListMarker(rawLine)
        }
    }

    private static func isBlockquoteLine(_ line: String) -> Bool {
        let leading = leadingSpaceCount(in: line)
        guard leading <= 3 else { return false }
        return line.dropFirst(leading).first == ">"
    }

    private static func isTopLevelListMarker(_ line: String) -> Bool {
        let leading = leadingSpaceCount(in: line)
        guard leading <= 3 else { return false }
        let content = line.dropFirst(leading)
        guard let first = content.first else { return false }
        if first == "-" || first == "+" || first == "*" {
            let after = content.index(after: content.startIndex)
            return after < content.endIndex && content[after].isWhitespace
        }

        var cursor = content.startIndex
        var digitCount = 0
        while cursor < content.endIndex, content[cursor].isNumber, digitCount < 9 {
            digitCount += 1
            cursor = content.index(after: cursor)
        }
        guard digitCount > 0,
              cursor < content.endIndex,
              content[cursor] == "." || content[cursor] == ")" else {
            return false
        }
        cursor = content.index(after: cursor)
        return cursor < content.endIndex && content[cursor].isWhitespace
    }

    private static func leadingSpaceCount(in line: String) -> Int {
        line.prefix { $0 == " " }.count
    }

    private static func isSelfContainedLineBlock(_ line: String) -> Bool {
        if line.hasPrefix("#") {
            let hashes = line.prefix { $0 == "#" }.count
            if (1...6).contains(hashes) {
                let rest = line.dropFirst(hashes)
                if rest.first?.isWhitespace == true { return true }
            }
        }
        let compact = line.filter { !$0.isWhitespace }
        if compact.count >= 3,
           let marker = compact.first,
           marker == "-" || marker == "*" || marker == "_",
           compact.allSatisfy({ $0 == marker }) {
            return true
        }
        return false
    }

    private static func countOccurrences(of needle: String, in haystack: String) -> Int {
        var count = 0
        var range = haystack.startIndex..<haystack.endIndex
        while let found = haystack.range(of: needle, range: range) {
            count += 1
            range = found.upperBound..<haystack.endIndex
        }
        return count
    }
}

private extension Character {
    var isNewlineForHarness: Bool {
        unicodeScalars.allSatisfy { CharacterSet.newlines.contains($0) }
    }
}

// MARK: - Completion reference

private struct CompletionHandoffReference {
    struct CompletionRequest {
        let revision: UInt64
    }

    private(set) var chunks: [String] = []
    private(set) var pendingText = ""
    private(set) var committedCharacterCount = 0
    private(set) var completedText: String?
    private(set) var didPublishAtomicCompletion = false

    private var latestRevision: UInt64 = 0

    var representedText: String { chunks.joined() + pendingText }
    var renderedText: String { completedText ?? representedText }
    var pendingCharacterCount: Int { pendingText.count }

    mutating func submitDisplayed(_ source: String) {
        if !source.hasPrefix(representedText) {
            chunks.removeAll()
            pendingText = ""
            committedCharacterCount = 0
        }
        pendingText.append(contentsOf: source.dropFirst(representedText.count))
        commitSafePrefixes()
    }

    mutating func requestCompletion() -> CompletionRequest {
        latestRevision &+= 1
        return CompletionRequest(revision: latestRevision)
    }

    mutating func resolveCompletion(_ revision: UInt64, source: String) -> Bool {
        guard revision == latestRevision else { return false }
        // This assignment models the production atomic publication: old chunks
        // remain mounted until the full detached parse has won the revision
        // check, then the authoritative document replaces the surface once.
        completedText = source
        pendingText = ""
        chunks = [source]
        committedCharacterCount = source.count
        didPublishAtomicCompletion = true
        return true
    }

    private mutating func commitSafePrefixes() {
        while !pendingText.isEmpty {
            let safeEnd = MarkdownBoundaryReference.safePrefixEnd(in: pendingText)
            guard safeEnd > 0 else { return }
            let safe = String(pendingText.prefix(safeEnd))
            guard !safe.isEmpty else { return }
            chunks.append(safe)
            committedCharacterCount += safe.count
            pendingText = String(pendingText.dropFirst(safe.count))
        }
    }
}

// MARK: - Replacement lifecycle reference

/// Minimal state machine for the replacement lease. It models only the
/// observable ownership rules; Markdown parsing itself is covered by the
/// boundary reference above and remains private to the app source file.
private struct ReplacementLifecycleReference {
    private(set) var mountedText: String
    private(set) var completed = false
    private(set) var isDeferred = false
    private(set) var requiresFullReplacement = false

    private var latestRequestID: UInt64 = 0
    private var pendingRequestID: UInt64?
    private var pendingMutationRevision: UInt64?
    private var handledMutationRevision: UInt64 = 0
    private var deferredMutationRevision: UInt64?
    private var needsResume = false
    private var replacementInFlight = false

    init(mountedText: String) {
        self.mountedText = mountedText
    }

    mutating func requestReplacement(
        source: String,
        displayedCharacterCount: Int,
        sourceMutationRevision: UInt64,
        maximumUTF16: Int = 64_000
    ) -> UInt64? {
        guard !completed else { return nil }
        let canRetry = sourceMutationRevision == pendingMutationRevision
            || sourceMutationRevision == deferredMutationRevision
        guard sourceMutationRevision > handledMutationRevision || canRetry else {
            return nil
        }

        if sourceMutationRevision > handledMutationRevision {
            deferredMutationRevision = nil
            isDeferred = false
        }

        guard source.utf16.count <= maximumUTF16 else {
            replacementInFlight = false
            pendingRequestID = nil
            pendingMutationRevision = nil
            requiresFullReplacement = true
            deferredMutationRevision = sourceMutationRevision
            isDeferred = true
            handledMutationRevision = max(handledMutationRevision, sourceMutationRevision)
            return nil
        }

        // A newer request invalidates the old detached parse before the new
        // one is queued. This is the latest-wins rule used by the app worker.
        latestRequestID &+= 1
        pendingRequestID = latestRequestID
        pendingMutationRevision = sourceMutationRevision
        replacementInFlight = true
        requiresFullReplacement = true
        isDeferred = false
        needsResume = false
        _ = displayedCharacterCount
        return latestRequestID
    }

    mutating func requestWindowReplacement(
        source: String,
        displayedCharacterCount: Int
    ) -> UInt64? {
        guard !completed, !source.isEmpty || displayedCharacterCount == 0 else {
            return nil
        }
        latestRequestID &+= 1
        pendingRequestID = latestRequestID
        pendingMutationRevision = nil
        replacementInFlight = true
        requiresFullReplacement = true
        isDeferred = false
        needsResume = false
        _ = source
        _ = displayedCharacterCount
        return latestRequestID
    }

    mutating func resolve(_ requestID: UInt64, source: String) -> Bool {
        guard replacementInFlight,
              pendingRequestID == requestID,
              !completed else {
            return false
        }
        mountedText = source
        completed = false
        replacementInFlight = false
        pendingRequestID = nil
        if let mutationRevision = pendingMutationRevision {
            handledMutationRevision = max(handledMutationRevision, mutationRevision)
        }
        pendingMutationRevision = nil
        deferredMutationRevision = nil
        isDeferred = false
        needsResume = false
        requiresFullReplacement = false
        return true
    }

    mutating func canApplyTailMutation(sourceMutationRevision: UInt64) -> Bool {
        guard !completed,
              !replacementInFlight,
              !requiresFullReplacement,
              deferredMutationRevision == nil,
              sourceMutationRevision > handledMutationRevision else {
            return false
        }
        handledMutationRevision = sourceMutationRevision
        mountedText = mountedText + "*"
        return true
    }

    mutating func stop() {
        needsResume = replacementInFlight || pendingRequestID != nil
        replacementInFlight = false
        pendingRequestID = nil
        latestRequestID &+= 1
    }

    mutating func resume(
        source: String,
        displayedCharacterCount: Int,
        sourceMutationRevision: UInt64
    ) -> UInt64? {
        guard needsResume, !completed else { return nil }
        needsResume = false
        return requestReplacement(
            source: source,
            displayedCharacterCount: displayedCharacterCount,
            sourceMutationRevision: sourceMutationRevision
        )
    }

    mutating func complete(source: String, sourceMutationRevision: UInt64) {
        mountedText = source
        completed = true
        replacementInFlight = false
        pendingRequestID = nil
        pendingMutationRevision = nil
        deferredMutationRevision = nil
        isDeferred = false
        needsResume = false
        requiresFullReplacement = false
        handledMutationRevision = max(handledMutationRevision, sourceMutationRevision)
    }
}

/// Reference state machine for the cross-generation lease. It intentionally
/// models only ownership and publication ordering; the production parser's
/// Markdown semantics are exercised by the boundary and completion cases.
private struct GenerationLeaseReference {
    private(set) var mountedText: String
    private(set) var isReplacementPending = false

    private var nextRequestID: UInt64 = 0
    private var pendingRequestID: UInt64?
    private var pendingSource: String?
    private var deferredSource: String?
    private var completionRequestID: UInt64?

    init(mountedText: String) {
        self.mountedText = mountedText
    }

    mutating func beginGeneration(_ generation: UInt64) {
        _ = generation
        nextRequestID &+= 1
        pendingRequestID = nil
        pendingSource = nil
        deferredSource = nil
        completionRequestID = nil
        isReplacementPending = true
    }

    mutating func queueReplacement(source: String) -> UInt64? {
        guard isReplacementPending, completionRequestID == nil else {
            return nil
        }
        nextRequestID &+= 1
        pendingRequestID = nextRequestID
        pendingSource = source
        return nextRequestID
    }

    mutating func deferSource(_ source: String) {
        deferredSource = source
    }

    mutating func resolve(_ requestID: UInt64, source: String) -> Bool {
        guard pendingRequestID == requestID,
              completionRequestID == nil else {
            return false
        }
        guard deferredSource == nil || deferredSource == source else {
            return false
        }
        mountedText = source
        pendingRequestID = nil
        pendingSource = nil
        deferredSource = nil
        isReplacementPending = false
        return true
    }

    mutating func submitCompletion(_ source: String) -> UInt64 {
        nextRequestID &+= 1
        pendingRequestID = nil
        pendingSource = nil
        deferredSource = nil
        completionRequestID = nextRequestID
        pendingSource = source
        return nextRequestID
    }

    mutating func resolveCompletion(_ requestID: UInt64) -> Bool {
        guard completionRequestID == requestID,
              let source = pendingSource else {
            return false
        }
        mountedText = source
        pendingSource = nil
        completionRequestID = nil
        isReplacementPending = false
        return true
    }
}

private extension StringProtocol {
    func prefix(upToUTF16Count maximum: Int) -> String {
        guard maximum > 0, !isEmpty else { return "" }
        var end = startIndex
        var used = 0
        while end < endIndex {
            let next = index(after: end)
            let cluster = self[end..<next]
            let width = cluster.utf16.count
            guard used + width <= maximum else {
                if end == startIndex { return String(cluster) }
                break
            }
            used += width
            end = next
        }
        return String(self[..<end])
    }

    func suffix(upToUTF16Count maximum: Int) -> String {
        guard maximum > 0, !isEmpty else { return "" }
        var start = endIndex
        var used = 0
        while start > startIndex {
            let previous = index(before: start)
            let cluster = self[previous..<start]
            let width = cluster.utf16.count
            guard used + width <= maximum else {
                if start == endIndex { return String(cluster) }
                break
            }
            used += width
            start = previous
        }
        return String(self[start...])
    }
}

private enum HarnessError: Error, CustomStringConvertible {
    case failed(String)

    var description: String {
        switch self {
        case let .failed(message): return message
        }
    }
}
