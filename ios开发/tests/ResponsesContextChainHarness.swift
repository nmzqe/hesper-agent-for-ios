import Foundation

@main
struct ResponsesContextChainHarness {
    private static var passed = 0
    private static var failed = 0

    static func main() throws {
        let configurationID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let otherConfigurationID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let sessionID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        let fakeKey = "unit-test-key-alpha-never-use"
        let otherFakeKey = "unit-test-key-beta-never-use"
        let fingerprint = require(
            ResponsesContextSource.credentialFingerprint(
                apiKey: fakeKey,
                configurationID: configurationID
            ),
            "credential fingerprint"
        )
        let source = require(
            ResponsesContextSource(
                configurationID: configurationID,
                normalizedBaseURL: "https://api.example.test/v1",
                protocolMode: "responses",
                model: "model-a",
                credentialFingerprint: fingerprint
            ),
            "source"
        )
        let createdAt = Date(timeIntervalSince1970: 1_800_000_000)
        let chain = require(
            ResponsesContextChain(
                responseID: "resp_test_001",
                source: source,
                sessionID: sessionID,
                branchFingerprint: "v3:branch-a",
                compactStateFingerprint: "v1:summary-a",
                createdAt: createdAt
            ),
            "chain"
        )

        expect(
            chain.validatedResponseID(
                enabled: true,
                requestedResponseID: "resp_test_001",
                source: source,
                sessionID: sessionID,
                branchFingerprint: "v3:branch-a",
                compactStateFingerprint: "v1:summary-a"
            ) == "resp_test_001",
            "same source, session, branch and summary is accepted"
        )

        let otherConfigurationSource = require(
            ResponsesContextSource(
                configurationID: otherConfigurationID,
                normalizedBaseURL: source.normalizedBaseURL,
                protocolMode: "responses",
                model: source.model,
                credentialFingerprint: require(
                    ResponsesContextSource.credentialFingerprint(
                        apiKey: fakeKey,
                        configurationID: otherConfigurationID
                    ),
                    "other configuration fingerprint"
                )
            ),
            "other configuration source"
        )
        expectReject(chain, source: otherConfigurationSource, label: "configuration UUID change")

        let otherBaseURLSource = require(
            ResponsesContextSource(
                configurationID: configurationID,
                normalizedBaseURL: "https://gateway.example.test/v1",
                protocolMode: "responses",
                model: source.model,
                credentialFingerprint: fingerprint
            ),
            "other Base URL source"
        )
        expectReject(chain, source: otherBaseURLSource, label: "Base URL change")

        let otherModelSource = require(
            ResponsesContextSource(
                configurationID: configurationID,
                normalizedBaseURL: source.normalizedBaseURL,
                protocolMode: "responses",
                model: "model-b",
                credentialFingerprint: fingerprint
            ),
            "other model source"
        )
        expectReject(chain, source: otherModelSource, label: "model change")

        let otherKeySource = require(
            ResponsesContextSource(
                configurationID: configurationID,
                normalizedBaseURL: source.normalizedBaseURL,
                protocolMode: "responses",
                model: source.model,
                credentialFingerprint: require(
                    ResponsesContextSource.credentialFingerprint(
                        apiKey: otherFakeKey,
                        configurationID: configurationID
                    ),
                    "other key fingerprint"
                )
            ),
            "other key source"
        )
        expectReject(chain, source: otherKeySource, label: "API key change")

        expect(
            ResponsesContextSource(
                configurationID: configurationID,
                normalizedBaseURL: source.normalizedBaseURL,
                protocolMode: "chatCompletions",
                model: source.model,
                credentialFingerprint: fingerprint
            ) == nil,
            "non-Responses protocol cannot create a source"
        )
        expect(
            ResponsesContextSource(
                configurationID: configurationID,
                normalizedBaseURL: source.normalizedBaseURL,
                protocolMode: "dashScopeImage",
                model: source.model,
                credentialFingerprint: fingerprint
            ) == nil,
            "image/task IDs cannot create a Responses source"
        )
        expect(
            chain.validatedResponseID(
                enabled: true,
                requestedResponseID: chain.responseID,
                source: source,
                sessionID: UUID(),
                branchFingerprint: chain.branchFingerprint,
                compactStateFingerprint: chain.compactStateFingerprint
            ) == nil,
            "conversation/session change is rejected"
        )
        expect(
            chain.validatedResponseID(
                enabled: true,
                requestedResponseID: chain.responseID,
                source: source,
                sessionID: sessionID,
                branchFingerprint: "v3:edited-or-switched-branch",
                compactStateFingerprint: chain.compactStateFingerprint
            ) == nil,
            "edited/retried/switched branch is rejected"
        )
        expect(
            chain.validatedResponseID(
                enabled: true,
                requestedResponseID: chain.responseID,
                source: source,
                sessionID: sessionID,
                branchFingerprint: chain.branchFingerprint,
                compactStateFingerprint: "v1:changed-summary"
            ) == nil,
            "changed compaction summary is rejected"
        )
        expect(
            chain.validatedResponseID(
                enabled: true,
                requestedResponseID: "request-or-task-id-substitution",
                source: source,
                sessionID: sessionID,
                branchFingerprint: chain.branchFingerprint,
                compactStateFingerprint: chain.compactStateFingerprint
            ) == nil,
            "a naked ID cannot be substituted into a valid chain"
        )
        expect(
            chain.validatedResponseID(
                enabled: false,
                requestedResponseID: chain.responseID,
                source: source,
                sessionID: sessionID,
                branchFingerprint: chain.branchFingerprint,
                compactStateFingerprint: chain.compactStateFingerprint
            ) == nil,
            "disabled previous_response_id mode is rejected"
        )

        let encoded = try JSONEncoder().encode(chain)
        let decoded = try JSONDecoder().decode(ResponsesContextChain.self, from: encoded)
        expect(decoded == chain, "Codable round trip preserves the complete identity")
        let encodedText = String(decoding: encoded, as: UTF8.self)
        expect(!encodedText.contains(fakeKey), "archive does not contain the raw API key")
        expect(
            encodedText.contains(fingerprint) && fingerprint != fakeKey,
            "archive contains only the one-way credential fingerprint"
        )
        expect(
            ResponsesContextSource.credentialFingerprint(
                apiKey: fakeKey,
                configurationID: configurationID
            ) == fingerprint,
            "credential fingerprint is deterministic"
        )
        expect(
            ResponsesContextSource.credentialFingerprint(
                apiKey: otherFakeKey,
                configurationID: configurationID
            ) != fingerprint,
            "different credentials produce different fingerprints"
        )

        let malformed = encodedText.replacingOccurrences(
            of: fingerprint,
            with: "not-a-valid-fingerprint"
        )
        expectThrows("malformed sourced archive is rejected") {
            _ = try JSONDecoder().decode(
                ResponsesContextChain.self,
                from: Data(malformed.utf8)
            )
        }

        try auditApplicationGates()

        print("ResponsesContextChainHarness: \(passed)/\(passed + failed) passed")
        if failed > 0 {
            Foundation.exit(1)
        }
    }

    private static func expectReject(
        _ chain: ResponsesContextChain,
        source: ResponsesContextSource,
        label: String
    ) {
        expect(
            chain.validatedResponseID(
                enabled: true,
                requestedResponseID: chain.responseID,
                source: source,
                sessionID: chain.sessionID,
                branchFingerprint: chain.branchFingerprint,
                compactStateFingerprint: chain.compactStateFingerprint
            ) == nil,
            "\(label) is rejected"
        )
    }

    private static func auditApplicationGates() throws {
        let chatSession = try String(
            contentsOfFile: "Wenxia/Models/ChatSession.swift",
            encoding: .utf8
        )
        expect(
            chatSession.contains("case responsesContextChain")
                && chatSession.contains(
                    "encodeIfPresent(responsesContextChain, forKey: .responsesContextChain)"
                ),
            "ChatSession persists the sourced chain"
        )
        expect(
            !chatSession.contains(
                "decodeIfPresent(String.self, forKey: .previousResponseID)"
            )
                && !chatSession.contains(
                    "encodeIfPresent(previousResponseID, forKey: .previousResponseID)"
                ),
            "legacy naked ChatSession ID is neither decoded nor re-encoded"
        )

        let responsesClient = try String(
            contentsOfFile: "Wenxia/Services/ResponsesAPIClient.swift",
            encoding: .utf8
        )
        expect(
            responsesClient.contains("validatedResponseID(")
                && responsesClient.contains("validatedPreviousResponseID"),
            "Responses encoder has its own final provenance gate"
        )

        let chatStore = try String(
            contentsOfFile: "Wenxia/Services/ChatStore.swift",
            encoding: .utf8
        )
        expect(
            chatStore.contains("responseID: nil,")
                && chatStore.contains(
                    "responsesContextChain: checkpointResponsesContextChain"
                ),
            "new tool checkpoints do not persist a naked request/task ID"
        )
        expect(
            chatStore.contains("responsesContextWriteLeaseIsCurrent")
                && chatStore.contains("activeSendIDs[session.id] == lease.sendID")
                && chatStore.contains("userBranchFingerprint"),
            "late completion writes require the original send and branch lease"
        )
    }

    private static func require<T>(_ value: T?, _ label: String) -> T {
        guard let value else {
            fatalError("Unable to build test fixture: \(label)")
        }
        return value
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

    private static func expectThrows(_ label: String, _ body: () throws -> Void) {
        do {
            try body()
            failed += 1
            print("FAIL: \(label)")
        } catch {
            passed += 1
            print("PASS: \(label)")
        }
    }
}
