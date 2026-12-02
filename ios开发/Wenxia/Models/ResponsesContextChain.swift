import CryptoKit
import Foundation

enum ResponsesContextClientKind: String, Codable, Equatable, Hashable, Sendable {
    case responsesAPI = "responses_api"
}

/// The non-secret identity of the exact Responses service that produced a
/// server-side conversation token. The API key itself is never retained;
/// only a domain-separated SHA-256 fingerprint is persisted.
struct ResponsesContextSource: Codable, Equatable, Hashable, Sendable {
    let configurationID: UUID
    let normalizedBaseURL: String
    let protocolMode: String
    let model: String
    let credentialFingerprint: String
    let clientKind: ResponsesContextClientKind

    init?(
        configurationID: UUID,
        normalizedBaseURL: String,
        protocolMode: String,
        model: String,
        credentialFingerprint: String,
        clientKind: ResponsesContextClientKind = .responsesAPI
    ) {
        let endpoint = normalizedBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let protocolMode = protocolMode.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let fingerprint = credentialFingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !endpoint.isEmpty,
              protocolMode == "responses",
              !model.isEmpty,
              fingerprint.count == 64,
              fingerprint.allSatisfy({ $0.isHexDigit }) else {
            return nil
        }

        self.configurationID = configurationID
        self.normalizedBaseURL = endpoint
        self.protocolMode = protocolMode
        self.model = model
        self.credentialFingerprint = fingerprint.lowercased()
        self.clientKind = clientKind
    }

    static func credentialFingerprint(
        apiKey: String,
        configurationID: UUID
    ) -> String? {
        let credential = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !credential.isEmpty else {
            return nil
        }
        let material = [
            "wenxia.responses-context.credential.v1",
            configurationID.uuidString.lowercased(),
            credential
        ]
            .joined(separator: "\u{0}")
        return SHA256.hash(data: Data(material.utf8)).lowercaseHex
    }

    private enum CodingKeys: String, CodingKey {
        case configurationID
        case normalizedBaseURL
        case protocolMode
        case model
        case credentialFingerprint
        case clientKind
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let decoded = ResponsesContextSource(
            configurationID: try container.decode(UUID.self, forKey: .configurationID),
            normalizedBaseURL: try container.decode(String.self, forKey: .normalizedBaseURL),
            protocolMode: try container.decode(String.self, forKey: .protocolMode),
            model: try container.decode(String.self, forKey: .model),
            credentialFingerprint: try container.decode(
                String.self,
                forKey: .credentialFingerprint
            ),
            clientKind: try container.decode(
                ResponsesContextClientKind.self,
                forKey: .clientKind
            )
        ) else {
            throw DecodingError.dataCorrupted(
                .init(
                    codingPath: decoder.codingPath,
                    debugDescription: "Invalid Responses context source identity."
                )
            )
        }
        self = decoded
    }
}

/// A Responses `previous_response_id` together with every local fact needed
/// to prove where it came from and which conversation branch it belongs to.
struct ResponsesContextChain: Codable, Equatable, Hashable, Sendable {
    let responseID: String
    let source: ResponsesContextSource
    let sessionID: UUID
    let branchFingerprint: String
    let compactStateFingerprint: String?
    let createdAt: Date

    init?(
        responseID: String,
        source: ResponsesContextSource,
        sessionID: UUID,
        branchFingerprint: String,
        compactStateFingerprint: String?,
        createdAt: Date = Date()
    ) {
        let responseID = responseID.trimmingCharacters(in: .whitespacesAndNewlines)
        let branchFingerprint = branchFingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        let compactStateFingerprint = compactStateFingerprint?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !responseID.isEmpty,
              !branchFingerprint.isEmpty,
              createdAt.timeIntervalSinceReferenceDate.isFinite,
              compactStateFingerprint?.isEmpty != true else {
            return nil
        }

        self.responseID = responseID
        self.source = source
        self.sessionID = sessionID
        self.branchFingerprint = branchFingerprint
        self.compactStateFingerprint = compactStateFingerprint
        self.createdAt = createdAt
    }

    func matches(
        source expectedSource: ResponsesContextSource,
        sessionID expectedSessionID: UUID,
        branchFingerprint expectedBranchFingerprint: String,
        compactStateFingerprint expectedCompactStateFingerprint: String?
    ) -> Bool {
        source == expectedSource
            && sessionID == expectedSessionID
            && branchFingerprint == expectedBranchFingerprint
            && compactStateFingerprint == expectedCompactStateFingerprint
    }

    /// Final fail-closed gate used by the protocol encoder. A caller cannot
    /// substitute another naked ID while retaining this chain's provenance.
    func validatedResponseID(
        enabled: Bool,
        requestedResponseID: String?,
        source expectedSource: ResponsesContextSource,
        sessionID expectedSessionID: UUID,
        branchFingerprint expectedBranchFingerprint: String,
        compactStateFingerprint expectedCompactStateFingerprint: String?
    ) -> String? {
        guard enabled,
              requestedResponseID?.trimmingCharacters(in: .whitespacesAndNewlines) == responseID,
              matches(
                source: expectedSource,
                sessionID: expectedSessionID,
                branchFingerprint: expectedBranchFingerprint,
                compactStateFingerprint: expectedCompactStateFingerprint
              ) else {
            return nil
        }
        return responseID
    }

    private enum CodingKeys: String, CodingKey {
        case responseID
        case source
        case sessionID
        case branchFingerprint
        case compactStateFingerprint
        case createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let decoded = ResponsesContextChain(
            responseID: try container.decode(String.self, forKey: .responseID),
            source: try container.decode(ResponsesContextSource.self, forKey: .source),
            sessionID: try container.decode(UUID.self, forKey: .sessionID),
            branchFingerprint: try container.decode(String.self, forKey: .branchFingerprint),
            compactStateFingerprint: try container.decodeIfPresent(
                String.self,
                forKey: .compactStateFingerprint
            ),
            createdAt: try container.decode(Date.self, forKey: .createdAt)
        ) else {
            throw DecodingError.dataCorrupted(
                .init(
                    codingPath: decoder.codingPath,
                    debugDescription: "Invalid Responses context chain."
                )
            )
        }
        self = decoded
    }
}
