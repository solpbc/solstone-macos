// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os
import JournalLocalAccess
import JournalMarkKit
import SolstoneCore
import SolstoneSPL

struct SameMachinePairStartResponse: Decodable, Equatable, Sendable {
    let nonce: String
    let pairLink: String
    let expiresIn: Int
    let deviceLabel: String
    let caFingerprint: String

    /// Only for a link that already paired and is finishing its check: it never starts a ceremony.
    static func resumingVerification(caFingerprint: String) -> SameMachinePairStartResponse {
        SameMachinePairStartResponse(nonce: "", pairLink: "", expiresIn: 0, deviceLabel: "", caFingerprint: caFingerprint)
    }

    private enum CodingKeys: String, CodingKey {
        case nonce
        case pairLink = "pair_link"
        case expiresIn = "expires_in"
        case deviceLabel = "device_label"
        case caFingerprint = "ca_fingerprint"
    }
}

enum SameMachinePairStartFailureKind: Equatable, Sendable {
    case invalidURL
    case requestEncoding
    case transport
    /// Something answered for the journal on this Mac and it isn't this account's.
    case notOwnJournal
    case invalidResponse
    case httpStatus(Int)
    case decode
    case emptyPairLink
}

struct SameMachinePairStartFailure: Error, Equatable, Sendable {
    let kind: SameMachinePairStartFailureKind
    let detail: String

    init(kind: SameMachinePairStartFailureKind, detail: String = "") {
        self.kind = kind
        self.detail = detail
    }
}

#if SOLSTONE_SPL2
struct SameMachineKeyedPairStartResponse: Sendable {
    let expectedJID: String
    let fragment: WipedBytes
}

/// Fetches a loopback-only SPL/2 local invitation strictly over this account's
/// verified Unix owner socket (`POST /app/network/spl-local`). Never uses TCP
/// and never falls back to SPL/1 `pair-start`.
struct SameMachineKeyedPairClient: Sendable {
    private let client: JournalLocalHTTPClient

    init(client: JournalLocalHTTPClient) {
        self.client = client
    }

    func start() async -> Result<SameMachineKeyedPairStartResponse, SameMachinePairStartFailure> {
        let route: JournalLocalRoute
        do {
            route = try await client.verifySocketOnly()
        } catch is CancellationError {
            return .failure(SameMachinePairStartFailure(kind: .transport, detail: "same-machine keyed pair cancelled"))
        } catch JournalLocalHTTPError.notOwnJournal, JournalLocalHTTPError.refused {
            return .failure(SameMachinePairStartFailure(kind: .notOwnJournal, detail: "same-machine keyed pair refused: not own journal"))
        } catch {
            return .failure(SameMachinePairStartFailure(kind: .transport, detail: "same-machine keyed pair socket unavailable"))
        }

        guard route.socket != nil else {
            return .failure(SameMachinePairStartFailure(kind: .transport, detail: "same-machine keyed pair requires owner socket"))
        }

        var idRequest = URLRequest(url: URL(string: "http://localhost/app/link/api/identity")!, timeoutInterval: 5)
        idRequest.httpMethod = "GET"
        idRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        let expectedJID: String
        do {
            let (idData, idResponse) = try await client.send(idRequest, via: route)
            guard let http = idResponse as? HTTPURLResponse else {
                return .failure(SameMachinePairStartFailure(kind: .invalidResponse))
            }
            guard http.statusCode == 200 else {
                if http.statusCode == 409 {
                    return .failure(SameMachinePairStartFailure(kind: .notOwnJournal))
                }
                return .failure(SameMachinePairStartFailure(kind: .httpStatus(http.statusCode)))
            }
            guard let object = try? JSONSerialization.jsonObject(with: idData) as? [String: Any],
                  let rawID = object["instance_id"] as? String else {
                return .failure(SameMachinePairStartFailure(kind: .decode))
            }
            let normalized = rawID.lowercased()
            guard normalized.utf8.count == 36 else {
                return .failure(SameMachinePairStartFailure(kind: .decode))
            }
            expectedJID = normalized
        } catch is CancellationError {
            return .failure(SameMachinePairStartFailure(kind: .transport))
        } catch JournalLocalHTTPError.notOwnJournal, JournalLocalHTTPError.refused {
            return .failure(SameMachinePairStartFailure(kind: .notOwnJournal))
        } catch {
            return .failure(SameMachinePairStartFailure(kind: .transport))
        }

        var post = URLRequest(url: URL(string: "http://localhost/app/network/spl-local")!, timeoutInterval: 5)
        post.httpMethod = "POST"
        post.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
        post.setValue("application/json", forHTTPHeaderField: "Accept")
        post.httpBody = Data(expectedJID.utf8)

        var rawReply: Data
        let response: URLResponse
        do {
            (rawReply, response) = try await client.send(post, via: route)
        } catch is CancellationError {
            return .failure(SameMachinePairStartFailure(kind: .transport))
        } catch JournalLocalHTTPError.notOwnJournal, JournalLocalHTTPError.refused {
            return .failure(SameMachinePairStartFailure(kind: .notOwnJournal))
        } catch {
            return .failure(SameMachinePairStartFailure(kind: .transport))
        }
        defer { wipeDataInPlace(&rawReply) }

        guard let http = response as? HTTPURLResponse else {
            return .failure(SameMachinePairStartFailure(kind: .invalidResponse))
        }
        if http.statusCode == 409 {
            return .failure(SameMachinePairStartFailure(kind: .notOwnJournal))
        }
        guard http.statusCode == 200 else {
            return .failure(SameMachinePairStartFailure(kind: .httpStatus(http.statusCode)))
        }

        do {
            var fragmentData = try KeyedEnrollment.parseLocalInvitationReply(rawReply, expectedJID: expectedJID)
            defer { wipeDataInPlace(&fragmentData) }
            guard !fragmentData.isEmpty else {
                return .failure(SameMachinePairStartFailure(kind: .emptyPairLink))
            }
            return .success(SameMachineKeyedPairStartResponse(
                expectedJID: expectedJID,
                fragment: WipedBytes(copying: fragmentData)
            ))
        } catch KeyedEnrollment.LocalReplyError.differentJournal {
            return .failure(SameMachinePairStartFailure(kind: .notOwnJournal))
        } catch {
            return .failure(SameMachinePairStartFailure(kind: .decode))
        }
    }
}
#endif

struct SameMachinePairStartClient: Sendable {
    private struct RequestBody: Encodable, Sendable {
        let sameMachine: Bool
        let deviceLabel: String

        private enum CodingKeys: String, CodingKey {
            case sameMachine = "same_machine"
            case deviceLabel = "device_label"
        }
    }

    private let session: URLSession
    private let loader: (@Sendable (URLRequest) async throws -> (Data, URLResponse))?

    init(
        session: URLSession = .shared,
        loader: (@Sendable (URLRequest) async throws -> (Data, URLResponse))? = nil
    ) {
        self.session = session
        self.loader = loader
    }

    func start(
        baseURL: String,
        deviceLabel: String = SPLPairingDefaults.deviceLabel
    ) async -> Result<SameMachinePairStartResponse, SameMachinePairStartFailure> {
        let baseURL = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let endpoint = "\(baseURL)/app/network/pair-start"
        guard let url = URL(string: endpoint) else {
            return fail(.invalidURL, "same-machine pair-start unavailable: invalid-url \(endpoint)")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 5
        request.attachLoopbackCapability()

        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            request.httpBody = try encoder.encode(RequestBody(sameMachine: true, deviceLabel: deviceLabel))
        } catch {
            return fail(.requestEncoding, "same-machine pair-start encode failed: \(error)")
        }

        let data: Data
        let response: URLResponse
        do {
            if let loader {
                (data, response) = try await loader(request)
            } else {
                (data, response) = try await session.data(for: request)
            }
        } catch is CancellationError {
            return fail(.transport, "same-machine pair-start cancelled")
        } catch JournalLocalHTTPError.notOwnJournal, JournalLocalHTTPError.refused {
            return fail(.notOwnJournal, "same-machine pair-start refused: the answering journal is not this account's")
        } catch {
            return fail(.transport, "same-machine pair-start request failed: \(error)")
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            return fail(.invalidResponse, "same-machine pair-start response was not HTTP")
        }
        guard 200..<300 ~= httpResponse.statusCode else {
            return fail(.httpStatus(httpResponse.statusCode), "same-machine pair-start status \(httpResponse.statusCode)")
        }

        let decoded: SameMachinePairStartResponse
        do {
            decoded = try JSONDecoder().decode(SameMachinePairStartResponse.self, from: data)
        } catch {
            return fail(.decode, "same-machine pair-start decode failed: \(error)")
        }

        guard !decoded.pairLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return fail(.emptyPairLink, "same-machine pair-start pair_link was empty")
        }

        return .success(decoded)
    }

    private func fail(
        _ kind: SameMachinePairStartFailureKind,
        _ detail: String
    ) -> Result<SameMachinePairStartResponse, SameMachinePairStartFailure> {
        Logger.setup.notice("\(detail, privacy: .public)")
        return .failure(SameMachinePairStartFailure(kind: kind, detail: detail))
    }
}

enum SameMachinePairLinkRejection: Error, Equatable, Sendable {
    case lanCandidate
    case relayPairWindow
    case noCandidates
    case multipleCandidates
    case unparsable
}

func verifySameMachinePairLink(_ pairLink: String) -> Result<Void, SameMachinePairLinkRejection> {
    let pairURL: PairURL
    do {
        pairURL = try PairURL(string: pairLink)
    } catch {
        return .failure(.unparsable)
    }
    return verifySameMachinePairLink(kind: pairURL.kind, candidates: pairURL.candidates)
}

func verifySameMachinePairLink(
    kind: PairLinkKind,
    candidates: [PairCandidate]
) -> Result<Void, SameMachinePairLinkRejection> {
    guard kind == .direct else {
        return .failure(.relayPairWindow)
    }
    guard let candidate = candidates.first else {
        return .failure(.noCandidates)
    }
    guard candidates.count == 1 else {
        return .failure(.multipleCandidates)
    }
    guard LoopbackHost.isLoopbackHost(candidate.address) else {
        return .failure(.lanCandidate)
    }
    return .success(())
}

enum SameMachineStoredPairingState: Equatable, Sendable {
    case noneHeld
    case pairedHome
    case differentHomeHeld
    case unavailable
}

enum SameMachineHomePairingFailure: Equatable, Sendable {
    case pairStart(SameMachinePairStartFailureKind)
    case linkShape(SameMachinePairLinkRejection)
    case ceremony(PairingFlowState)
    case differentHomeAlreadyPaired
    case pairingUnavailable
    case notVerified
}

/// What Settings' link expects of the journal on this Mac, read before it pairs.
struct PendingSameComputerLink: Equatable, Sendable {
    let instanceID: String
    let caFingerprint: String
}

enum SameMachineHomePairingResult: Equatable, Sendable {
    case notEligible
    case pairingStarted
    case failed(SameMachineHomePairingFailure)
}

@MainActor
func performSameMachineHomePairing(
    baseURL: String,
    existingPairing: SameMachineStoredPairingState,
    startPairing: @escaping @MainActor @Sendable (
        _ baseURL: String,
        _ deviceLabel: String
    ) async -> Result<SameMachinePairStartResponse, SameMachinePairStartFailure>,
    verifyPairLink: @escaping @Sendable (String) -> Result<Void, SameMachinePairLinkRejection> = {
        verifySameMachinePairLink($0)
    },
    readDeviceLabel: @escaping @Sendable () -> String = { SPLPairingDefaults.deviceLabel },
    submitPairingLink: @escaping @MainActor @Sendable (_ exactPairLink: String) async -> PairingFlowState
) async -> SameMachineHomePairingResult {
    switch existingPairing {
    case .noneHeld:
        break
    case .pairedHome:
        return .notEligible
    case .differentHomeHeld:
        return .failed(.differentHomeAlreadyPaired)
    case .unavailable:
        return .failed(.pairingUnavailable)
    }

    let response: SameMachinePairStartResponse
    let deviceLabel = await SPLPairingDefaults.deviceLabelOffMainThread(readDeviceLabel)
    switch await startPairing(baseURL, deviceLabel) {
    case .success(let pairStartResponse):
        response = pairStartResponse
    case .failure(let failure):
        return .failed(.pairStart(failure.kind))
    }

    switch verifyPairLink(response.pairLink) {
    case .success:
        break
    case .failure(let rejection):
        return .failed(.linkShape(rejection))
    }

    let finalState = await submitPairingLink(response.pairLink)
    switch finalState {
    case .paired, .alreadyConnected:
        return .pairingStarted
    case .idle, .pairing, .switchConfirmPending, .switchMarkPending, .switchDeclined, .switched, .saveFailed, .failed:
        return .failed(.ceremony(finalState))
    }
}

enum SetupVerificationFailure: Equatable, Sendable {
    case pairStart(SameMachinePairStartFailureKind)
    case linkRejection(SameMachinePairLinkRejection)
    case fingerprintMismatch
    case caPinMismatch
    case ceremony(PairingFlowState)
    case durableInstanceMismatch
    case identityFailure(JournalIdentityFailure)
    case identityAbsent
    case recordFailed
}

enum SupportingConnectionOutcome: Equatable, Sendable {
    case recorded(JournalMark)
    case alreadyRecorded
    case notEligible
    case stillSettingUp(instanceID: String?)
    case pairStartFailed(SameMachinePairStartFailureKind)
    case linkRejected(SameMachinePairLinkRejection)
    case fingerprintOrPinMismatch
    case ceremonyFailed(PairingFlowState)
    case durableInstanceMismatch
    case fetchAbsent
    case fetchFailed(JournalIdentityFailure)
    case recordFailed
}

func decodeHexPrefix16(_ hex: String) -> [UInt8]? {
    guard hex.count >= 32 else { return nil }
    var bytes = [UInt8]()
    bytes.reserveCapacity(16)
    var index = hex.startIndex
    for _ in 0..<16 {
        let nextIndex = hex.index(index, offsetBy: 2)
        guard let byte = UInt8(hex[index..<nextIndex], radix: 16) else { return nil }
        bytes.append(byte)
        index = nextIndex
    }
    return bytes
}

func caFingerprintMatches(
    expectedLowerHex: String,
    responseFingerprint: String,
    pairURL: PairURL
) -> Bool {
    let expected = expectedLowerHex.lowercased()
    guard expected.count == 64,
          expected.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
        return false
    }
    guard responseFingerprint.lowercased() == expected else {
        return false
    }
    guard pairURL.caPin.kind == .certificateSHA256 else {
        return false
    }
    guard let prefix16 = decodeHexPrefix16(expected),
          pairURL.caPin.prefixBytes == prefix16 else {
        return false
    }
    return true
}

struct SupportingAdmission: Equatable, Sendable {
    let revision: PairingCredentialRevision
    let instanceID: String
    let caMatches: Bool

    init(revision: PairingCredentialRevision, instanceID: String, caMatches: Bool) {
        self.revision = revision
        self.instanceID = instanceID
        self.caMatches = caMatches
    }
}

func caChainContainsFingerprint(caChainPEM: String, expectedLowerHex: String) -> Bool {
    guard let certs = try? CertChain.certificates(fromPEM: caChainPEM) else {
        return false
    }
    return certs.contains { CertChain.sha256Fingerprint(of: $0) == expectedLowerHex }
}

@MainActor
func verifySupportingConnection(
    expectedInstanceID: String,
    expectedCAFingerprint: String,
    heldState: SameMachineStoredPairingState,
    isMarkAlreadyRecorded: Bool,
    operationIsCurrent: () -> Bool = { !Task.isCancelled },
    mayStartCeremony: () -> Bool = { !Task.isCancelled },
    captureAdmission: () -> SupportingAdmission?,
    confirmAdmission: (SupportingAdmission) -> Bool,
    startPairing: () async -> Result<SameMachinePairStartResponse, SameMachinePairStartFailure>,
    verifyLink: (String) -> Result<Void, SameMachinePairLinkRejection> = { verifySameMachinePairLink($0) },
    submit: (String) async -> PairingFlowState,
    durableInstanceID: () -> String?,
    resolveIdentity: () async -> JournalIdentityResolution,
    record: (PairingCredentialRevision) async -> JournalMark?
) async -> SupportingConnectionOutcome {
    guard operationIsCurrent() else { return .notEligible }
    func executeFetchAndAdmission(admission: SupportingAdmission) async -> SupportingConnectionOutcome {
        let resolution = await resolveIdentity()
        guard operationIsCurrent(), confirmAdmission(admission) else {
            return .durableInstanceMismatch
        }
        switch resolution {
        case .mark(_, let instanceID):
            // The answer over the tunnel proves this journal is the one on the other end. The mark
            // that's kept and shown is the one derived from the pinned CA, not the one it served.
            guard instanceID == expectedInstanceID, durableInstanceID() == expectedInstanceID else {
                return .durableInstanceMismatch
            }
            guard let mark = await record(admission.revision) else {
                return .recordFailed
            }
            return .recorded(mark)
        case .uncommitted(let instanceID):
            return .stillSettingUp(instanceID: instanceID)
        case .absent:
            return .fetchAbsent
        case .failed(let failure):
            return .fetchFailed(failure)
        }
    }

    if durableInstanceID() == expectedInstanceID {
        guard let admission = captureAdmission() else {
            return .fetchAbsent
        }
        guard admission.instanceID == expectedInstanceID, admission.caMatches else {
            return .fingerprintOrPinMismatch
        }
        if isMarkAlreadyRecorded {
            return .alreadyRecorded
        }
        return await executeFetchAndAdmission(admission: admission)
    }

    guard heldState == .noneHeld, mayStartCeremony() else {
        return .notEligible
    }

    let startResult = await startPairing()
    guard operationIsCurrent(), mayStartCeremony() else { return .notEligible }
    let response: SameMachinePairStartResponse
    switch startResult {
    case .success(let resp):
        response = resp
    case .failure(let failure):
        return .pairStartFailed(failure.kind)
    }

    switch verifyLink(response.pairLink) {
    case .success:
        break
    case .failure(let rejection):
        return .linkRejected(rejection)
    }

    guard let pairURL = try? PairURL(string: response.pairLink) else {
        return .linkRejected(.unparsable)
    }

    guard caFingerprintMatches(
        expectedLowerHex: expectedCAFingerprint,
        responseFingerprint: response.caFingerprint,
        pairURL: pairURL
    ) else {
        return .fingerprintOrPinMismatch
    }

    let flowState = await submit(response.pairLink)
    guard operationIsCurrent() else { return .notEligible }
    switch flowState {
    case .paired, .alreadyConnected:
        break
    default:
        return .ceremonyFailed(flowState)
    }

    guard durableInstanceID() == expectedInstanceID else {
        return .durableInstanceMismatch
    }

    guard let admission = captureAdmission() else {
        return .fetchAbsent
    }
    guard admission.instanceID == expectedInstanceID, admission.caMatches else {
        return .fingerprintOrPinMismatch
    }

    return await executeFetchAndAdmission(admission: admission)
}
