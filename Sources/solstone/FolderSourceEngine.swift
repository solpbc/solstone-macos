// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CryptoKit
import Foundation
import os
import SolstonePhotosCore

/// Only a complete listing can prove absence. The ledger already stores tracked
/// names, so remember just the exceptions, including whole deferred subtrees.
struct FolderInventory: Codable, Equatable, Sendable {
    struct Sight: Codable, Equatable, Sendable {
        var alreadyThere: Bool?
        var atMs: Int64
    }

    var through: Int64?
    private(set) var skipped: Set<String> = []
    var settling: [String: Sight] = [:]
    private var skippedLower: Set<String> = []

    enum CodingKeys: String, CodingKey {
        case through, skipped, settling
    }

    init(through: Int64? = nil, skipped: Set<String> = [], settling: [String: Sight] = [:]) {
        self.through = through
        self.skipped = skipped
        self.settling = settling
        self.skippedLower = Set(skipped.map(FolderSoftwarePackages.asciiLower))
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.through = try c.decodeIfPresent(Int64.self, forKey: .through)
        let decodedSkipped = try c.decodeIfPresent(Set<String>.self, forKey: .skipped) ?? []
        self.skipped = decodedSkipped
        self.settling = try c.decodeIfPresent([String: Sight].self, forKey: .settling) ?? [:]
        self.skippedLower = Set(decodedSkipped.map(FolderSoftwarePackages.asciiLower))
    }

    static func == (lhs: FolderInventory, rhs: FolderInventory) -> Bool {
        lhs.through == rhs.through && lhs.skipped == rhs.skipped && lhs.settling == rhs.settling
    }

    mutating func addSkipped(_ path: String) {
        if skipped.insert(path).inserted {
            skippedLower.insert(FolderSoftwarePackages.asciiLower(path))
        }
    }

    mutating func addSkipped<S: Sequence>(_ paths: S) where S.Element == String {
        for path in paths {
            addSkipped(path)
        }
    }

    private func isSkipped(_ path: String) -> Bool {
        if skippedLower.isEmpty { return false }
        if skippedLower.contains("") { return true }
        let lower = FolderSoftwarePackages.asciiLower(path)
        if skippedLower.contains(lower) { return true }
        let utf8 = lower.utf8
        var i = utf8.endIndex
        while i > utf8.startIndex {
            i = utf8.index(before: i)
            if utf8[i] == 0x2F, i > utf8.startIndex {
                if skippedLower.contains(String(decoding: utf8[..<i], as: UTF8.self)) {
                    return true
                }
            }
        }
        return false
    }

    func sight(_ path: String, modified: Int64, now: Int64, known: Bool = false) -> Sight {
        if let first = settling[path] { return first }
        if known || isSkipped(path) {
            return Sight(alreadyThere: true, atMs: min(modified, now))
        }
        guard let through else { return Sight(alreadyThere: nil, atMs: min(modified, now)) }
        return Sight(alreadyThere: false, atMs: modified < through ? now : min(modified, now))
    }

    mutating func coverPrefix(_ prefix: String) {
        let target = FolderSoftwarePackages.asciiLower(prefix)
        skipped = skipped.filter { FolderSoftwarePackages.asciiLower($0) != target }
        skippedLower.remove(target)
    }

    func recording<File>(
        _ paths: Set<String>, deferred: Set<String>, files: [String: File], now: Int64,
        complete: Bool, waiting: [String: Sight] = [:]
    ) -> Self {
        var next = complete ? Self(through: now) : self
        next.addSkipped(deferred)
        for path in paths {
            next.settling[path] = waiting[path]
            if files[path] == nil && waiting[path] == nil { next.addSkipped(path) }
        }
        return next
    }
}

/// Serial engine owning the durable per-folder ledger (`Solstone/folders/ledger.json`),
/// recursive non-hydrating scans, five-minute windowing, note edit coalescing & revert
/// suppression, one-hour document/transcript revision cool-down, inode/hash rename
/// matching, delete-before-send, pause-without-skipping, and Protocol v3 delivery batching.
///
/// Zero journal identity is stored in `ledger.json`.
actor FolderSourceEngine {
    static let ledgerFileName = "ledger.json"
    /// Lists that couldn't be used are kept under this name.
    private static let setAsideListPrefix = "ledger.unreadable-"
    static let ledgerVersion = 1
    /// Minimum interval between disk checkpoints that persist only an idle `inventory.through` advance.
    static let inventoryThroughPersistIntervalMs: Int64 = 300_000
    private static let leftNamesKept = 10_000
    private static let retryDelaysMs: [Int64] = [30_000, 120_000, 600_000, 1_800_000]

    struct OverlapContext: Sendable {
        var obsidian: (path: String, name: String)?
        var screenshots: (path: String, name: String)?
    }

    struct CloudFetchTarget: Equatable, Sendable {
        let folderID: String
        let rootPath: String
        let bookmark: Data?
        let relPath: String
        let absPath: String
    }

    struct CloudReleaseTarget: Equatable, Sendable {
        let rootPath: String
        let bookmark: Data?
        let absPath: String
        let sizeBytes: Int64
        let modifiedMs: Int64
    }

    struct ScanOutcome: Equatable, Sendable {
        var fetchTargets: [CloudFetchTarget] = []
        /// Arrived cloud files that failed to read or stage into `pending`, keyed by folderID,
        /// so `FolderSource` can set them aside and apply backoff instead of retrying every 10s.
        var failedCloudArrivals: [String: [String]] = [:]
    }

    struct PendingEvent: Codable, Equatable, Sendable {
        var id: String
        var relPath: String
        var previousPath: String?
        var verb: FolderActivityVerb
        var alreadyThere: Bool? = nil
        var kind: FolderFileKind
        var delivery: FolderDeliveryMode
        var eventMs: Int64
        var observedMs: Int64
        var atRFC3339: String
        var observedRFC3339: String
        var createdRFC3339: String?
        var modifiedRFC3339: String?
        var fileExtension: String?
        var sizeBytes: Int64?
        var window: ObsidianWindow
        var windowEndMs: Int64
        var contentHash: String?
        var inlineNoteText: String?
        var platform: FolderPlatformMetadata?
        var isRevision: Bool = false
        var backfill: Bool = false
        var isFallbackDetailsOnly: Bool = false
        var retryAtMs: Int64?
        var tries: Int = 0

        /// The file's own name, and the one it was renamed from.
        var names: [String] { previousPath.map { [relPath, $0] } ?? [relPath] }

        func isAbout(_ path: String) -> Bool { relPath == path || previousPath == path }

        var isPhotoContent: Bool { kind == .photos && delivery == .content }

        /// Whether this goes in turn with the other changes to its names. The journal ignores a note
        /// change older than the one it holds, but a removal takes away whatever note is there, and a
        /// rename says which name to remove. Text queued as a note keeps its turn whatever it turns out
        /// to be.
        var isInOrder: Bool { kind == .notes || inlineNoteText != nil || verb == .removed || verb == .renamed }

        /// Whether this reads its file when it goes, so it can only go while the file has the same bytes.
        var needsItsFile: Bool { delivery == .content && inlineNoteText == nil }

        /// Whether this is for `file` as it was last read. An earlier version could give a new version of a
        /// document the hash of the one before, so those never say.
        func isKnown(toMatch file: TrackedFile) -> Bool {
            !isRevision && contentHash == file.contentHash && sizeBytes == file.sizeBytes
                && eventMs == min(file.modifiedMs, observedMs)
        }

        /// A document's content replaces the note that had its name, so it goes after any note text
        /// still waiting there.
        var followsNoteText: Bool { kind.isText && !isInOrder && delivery == .content }

        /// Whether a newer change to the file at `path` in the same window takes this one's place.
        /// A rename and a removal each say something the newer change doesn't.
        func isReplaced(at path: String, in window: ObsidianWindow) -> Bool {
            relPath == path && self.window == window && verb != .renamed && verb != .removed
        }

        mutating func setTime(_ ms: Int64, folderID: String, timeZone: TimeZone) {
            let stamp = ObsidianStamp(milliseconds: ms, timeZone: timeZone)
            id = FolderSourceEngine.eventID(folderID: folderID, relPath: relPath, verb: verb, ms: ms)
            eventMs = ms
            atRFC3339 = stamp.rfc3339
            window = stamp.window
            windowEndMs = FolderSourceEngine.windowEndMilliseconds(stamp: stamp)
        }
    }

    struct TrackedFile: Codable, Equatable, Sendable {
        var relPath: String
        var device: UInt64
        var inode: UInt64
        var sizeBytes: Int64
        var modifiedMs: Int64
        var createdMs: Int64?
        var fileExtension: String
        var kind: FolderFileKind
        var delivery: FolderDeliveryMode
        var contentHash: String?
        var deliveredToJournal: Bool = false
        var excludedBeforeSpan: Bool = false
        var lastSentHash: String?
        var lastNoteText: String?
        /// Time of the last note change the journal took. `nil` in a list saved by an earlier version.
        var lastNoteMs: Int64?
        var pendingRevisionSaveMs: Int64?
        var pendingRevisionHash: String?
        var refusedContentHash: String?
        /// True when this app downloaded this file's bytes from cloud storage and has not yet released them.
        var fetchedFromCloud: Bool?
        /// True when a cloud-only file was downloaded, evaluated as `.ignore` under the current kinds,
        /// and released so it does not re-download in a loop unless modified or kinds change.
        var cloudEvaluatedUnwanted: Bool?
        /// True when a previously delivered file fell under a retired software-package prefix.
        /// Omitted from disk when false/nil.
        var excludedSoftwarePackage: Bool? = nil
        /// True when the journal rejected a batch containing this file as permanently invalid.
        /// Omitted from disk when false/nil so legacy ledgers decode cleanly.
        var refusedInvalid: Bool? = nil

        var isExcludedSoftwarePackage: Bool { excludedSoftwarePackage == true }
    }

    struct FolderRecord: Codable, Equatable, Sendable {
        var id: String
        var path: String
        var name: String
        var bookmark: Data?
        var mode: FolderMode = .settingUp
        var pausedBeforeSetup: Bool?
        var canDeliver: Bool { mode == .on || (mode == .settingUp && pausedBeforeSetup != true) }
        /// Set up again for a new pairing while a document edit the owner had already confirmed waits its hour.
        var hasCarriedRevision: Bool {
            mode == .settingUp && pausedBeforeSetup != nil && files.values.contains { $0.pendingRevisionSaveMs != nil }
        }
        var downloadsFromCloudOn: Bool { downloadsFromCloud == true }

        mutating func applyKindChoices() {
            let selected = kinds
            pending = pending.compactMap { event in
                if selected.includes(event.kind) { return event }
                guard selected.other else { return nil }
                var details = event
                details.delivery = .metadataOnly
                details.contentHash = nil
                details.inlineNoteText = nil
                return details
            }
            for key in files.keys {
                if let tracked = files[key], !selected.includes(tracked.kind) {
                    files[key]?.refusedContentHash = nil
                    files[key]?.refusedInvalid = nil
                }
            }
        }

        /// Gives text that waits the kind the journal's list says it is, judged by the text itself: its
        /// file may have changed since. Returns the files it had something for.
        mutating func sortWaitingText(by supported: FolderSupportedList) -> Set<String> {
            var sorted: Set<String> = []
            var waiting: [PendingEvent] = []
            for var change in pending {
                guard let text = change.inlineNoteText else {
                    waiting.append(change)
                    continue
                }
                let bytes = Data(text.utf8)
                let (kind, delivery) = FolderSourceClassify.classifyFile(
                    extension: change.fileExtension, sizeBytes: Int64(bytes.count), isScreenshot: false,
                    noteBytes: bytes, kinds: kinds, supported: supported
                )
                guard kind != change.kind, kind != .other else {
                    waiting.append(change)
                    continue
                }
                let path = change.relPath
                sorted.insert(path)
                if files[path]?.contentHash == change.contentHash {
                    files[path]?.kind = kind
                    files[path]?.delivery = delivery
                    if delivery == .ignore { forgetWhatWasDropped(at: path) }
                }
                change.kind = kind
                if delivery != .content {
                    change.delivery = .metadataOnly
                    change.contentHash = nil
                    change.inlineNoteText = nil
                }
                // A file that isn't taken in still has the name it was given.
                if delivery != .ignore || change.verb == .renamed { waiting.append(change) }
            }
            pending = waiting
            return sorted
        }

        /// Until the journal says what it takes, a file whose type the app's own list doesn't know waits as
        /// details, unread, and a chat as a document or as a note's details. Lets go of those, so the next
        /// look reads the files again and goes by the journal's list. Returns the files.
        mutating func findAgain(whatIsTakenBy supported: FolderSupportedList) -> Set<String> {
            let isSetUp = mode == .on || mode == .paused
            func mayBeChat(_ file: TrackedFile) -> Bool { supported.transcriptExtensions.contains(file.fileExtension) }
            let waiting = pending.filter { change in
                guard change.verb != .renamed, change.verb != .removed, change.inlineNoteText == nil,
                      let file = files[change.relPath] else { return false }
                // A document goes again unless it is a chat that isn't wanted, so this lets nothing else in.
                if change.delivery == .content { return change.kind == .documents && mayBeChat(file) }
                // A folder that is still to be set up gets no look that could find the others.
                guard isSetUp else { return false }
                // Left from before a new pairing, it can be older than what the owner chose to start from.
                if let spanFromMs, max(file.modifiedMs, change.observedMs) < spanFromMs { return false }
                if change.kind == .other {
                    return file.contentHash == nil && FolderSourceClassify.couldBeContent(
                        extension: file.fileExtension, sizeBytes: file.sizeBytes, kinds: kinds, supported: supported
                    )
                }
                return (change.kind == .notes || change.kind == .documents) && kinds.transcripts
                    && file.refusedContentHash == nil && mayBeChat(file)
            }
            // A document edit can also be in its hour, with nothing queued yet.
            var found = Set(files.filter {
                $0.value.pendingRevisionSaveMs != nil && $0.value.kind == .documents && mayBeChat($0.value)
            }.keys)
            let ids = Set(waiting.map(\.id))
            pending.removeAll { ids.contains($0.id) }
            for change in waiting {
                found.insert(change.relPath)
                guard change.delivery == .content, files[change.relPath]?.pendingRevisionSaveMs == nil else { continue }
                // Back in its hour, counted from when it was saved, so no span chosen before the next look
                // leaves it out.
                files[change.relPath]?.pendingRevisionSaveMs = change.eventMs
                files[change.relPath]?.pendingRevisionHash = change.contentHash
            }
            for path in found {
                // With no hash to match, the look goes by what was sent: an edit undone since ends its hour.
                files[path]?.contentHash = nil
                files[path]?.modifiedMs = 0
                // To the look, a copy the app downloaded has just arrived. It is released if nothing goes.
                if files[path]?.fetchedFromCloud == true { cloudRequested = (cloudRequested ?? []) + [path] }
            }
            // A file the journal hasn't had is simply a new one.
            for change in waiting where isSetUp && change.verb != .revised {
                let path = change.relPath
                if files[path]?.deliveredToJournal == false, !pending.contains(where: { $0.relPath == path && $0.verb == .renamed }) {
                    if inventory == nil { inventory = FolderInventory() }
                    if change.verb == .added {
                        inventory?.settling[path] = .init(alreadyThere: change.alreadyThere, atMs: change.eventMs)
                    } else {
                        inventory?.addSkipped(path)
                    }
                    files[path] = nil
                }
            }
            return found
        }

        /// Should the owner take in this kind again, the file is still to go.
        private mutating func forgetWhatWasDropped(at path: String) {
            let sent = files[path]?.lastSentHash
            files[path]?.contentHash = sent
            // A copy the app downloaded keeps its time, or it would be downloaded again.
            if files[path]?.fetchedFromCloud == true {
                files[path]?.cloudEvaluatedUnwanted = true
            } else {
                files[path]?.modifiedMs = 0
            }
        }

        /// Earlier versions kept changes whose bytes are gone. One could never go, and held everything
        /// else in its window.
        mutating func dropWhatEarlierVersionsLeft() {
            for (name, file) in files {
                if file.kind == .notes || file.delivery != .content {
                    files[name]?.pendingRevisionSaveMs = nil
                    files[name]?.pendingRevisionHash = nil
                }
                if file.kind != .notes, let text = file.lastNoteText, let sent = file.lastSentHash,
                   sent != SHA256.hash(data: Data(text.utf8)).map({ String(format: "%02x", $0) }).joined() {
                    // The journal has had the document since, so it no longer holds this text.
                    files[name]?.lastNoteText = nil
                }
            }
            pending.removeAll { [files] ev in
                guard ev.needsItsFile, ev.contentHash != nil else { return false }
                guard let file = files[ev.relPath] else { return true }
                // Some were marked as notes, but a note's change carries its text.
                return file.kind == .notes && file.contentHash != ev.contentHash
            }
        }

        /// Drops the waiting changes to a file that is no longer taken in, when they need the bytes it
        /// had. Returns whether there were any.
        mutating func dropChangesNeedingFile(at path: String) -> Bool {
            let count = pending.count
            pending.removeAll { $0.relPath == path && $0.needsItsFile }
            guard pending.count != count || files[path]?.pendingRevisionSaveMs != nil else { return false }
            files[path]?.pendingRevisionSaveMs = nil
            files[path]?.pendingRevisionHash = nil
            // Should those bytes come back, they are a change again.
            let sent = files[path]?.lastSentHash
            files[path]?.contentHash = sent
            return true
        }
        var returning: Bool = false
        var widening: Bool = false
        var kinds: FolderKinds = .allOn
        var facet: String?
        var span: FolderSpan = .last30Days
        var overlap: FolderOverlapInfo?
        var spanFromMs: Int64?
        var inventory: FolderInventory?
        var files: [String: TrackedFile] = [:]
        var pending: [PendingEvent] = []
        var backfillDone: Int = 0
        var deliveredTotal: Int = 0
        var lastAddedMs: Int64?
        var lastCheckedMs: Int64?
        var fallbackToDetails: Int = 0
        var attention: FolderAttention?
        var cantRead: Int = 0
        /// Owner opt-in to download cloud-only files on demand for this folder. Default off (`nil`).
        var downloadsFromCloud: Bool?
        /// Relative paths this app recently downloaded from cloud storage and has not yet folded into `files`.
        var cloudRequested: [String]?
        /// Count of cloud-only content-eligible files waiting in this folder as of the last scan/confirm.
        var cloudWaiting: Int?
        /// Total bytes of those waiting cloud-only files, shown in the confirmation prompt.
        var cloudWaitingBytes: Int64?
        /// True when this folder uses the shared journal-guided photo selection path.
        var photoPathOptedIn: Bool = false
        /// True once a historical photo range wider than `"none"` has been confirmed on the journal.
        var photoHistoryOptedIn: Bool = false
        /// True while the journal is awaiting the owner's initial photo range choice (`choose` / `awaiting_range`).
        /// Omitted from disk when nil/false.
        var photoAwaitingInitialRange: Bool? = nil
        /// Forward-only opt-in to keep supported original photo files (up to 64 MiB); default `false`.
        var keepOriginals: Bool = false
        /// Safe default `.mixed`; owner may choose `.personalPhotoCollection`.
        var photoInterpretation: FolderPhotoInterpretation = .mixed
        /// True while no look has seen the whole folder since it opted in, so which photos were already
        /// there isn't known. `nil` once one has, and in a list saved by an earlier version.
        var photoInventoryOwed: Bool?
        /// When a file last left each name a note can have, for names the journal has seen one leave: it
        /// skips a note with a time it has already had. `nil` when there are none.
        var leftNames: [String: Int64]?
        /// True once the files that were waiting when an earlier version saved this folder have been read
        /// again. `nil` until then.
        var waitingFilesReadAgain: Bool?
        /// Owner opt-in to include software packages for this folder. Default off (`nil`).
        var includeSoftwarePackages: Bool?
        /// Sorted relative paths of non-empty software packages left out while the switch is off.
        var excludedPackages: [String]?
        /// Silent software caches (`__pycache__`) and empty excluded packages left out while off.
        var silentExcludedPackages: [String]?
        /// Previously excluded prefixes awaiting span/arrival coverage after flipping ON.
        var softwareSpanPrefixes: [String]?
        /// Photo-side copy of newly uncovered software prefixes decoupled from folder-side scans.
        var photoUncoveredSoftwarePrefixes: [String]?

        var includesSoftwarePackages: Bool { includeSoftwarePackages == true }
        var excludedPackagesList: [String] { excludedPackages ?? [] }
        var silentExcludedPackagesList: [String] { silentExcludedPackages ?? [] }
        var softwareSpanPrefixSet: Set<String> { Set(softwareSpanPrefixes ?? []) }
        var photoUncoveredSoftwarePrefixList: [String] { photoUncoveredSoftwarePrefixes ?? [] }

        /// Take in a change the journal has.
        mutating func rememberNames(of change: PendingEvent, noteExtensions: Set<String>) {
            var names = leftNames ?? [:]
            leftNames = nil
            if change.verb != .removed { names[change.relPath] = nil }
            if let left = change.verb == .removed ? change.relPath : change.previousPath,
               noteExtensions.contains((left as NSString).pathExtension.lowercased()) {
                names[left] = change.eventMs
                if names.count > FolderSourceEngine.leftNamesKept, let oldest = names.min(by: { $0.value < $1.value }) {
                    names[oldest.key] = nil
                }
            }
            if !names.isEmpty { leftNames = names }
        }

        var sharedPhotoPathActive: Bool { photoPathOptedIn && kinds.photos }

        mutating func downgradePendingPhotoContentToMetadataOnly() -> Bool {
            var changed = false
            for i in pending.indices where pending[i].isPhotoContent {
                pending[i].delivery = .metadataOnly
                pending[i].contentHash = nil
                pending[i].inlineNoteText = nil
                changed = true
            }
            return changed
        }

        init(
            id: String,
            path: String,
            name: String,
            bookmark: Data? = nil,
            mode: FolderMode = .settingUp,
            pausedBeforeSetup: Bool? = nil,
            returning: Bool = false,
            widening: Bool = false,
            kinds: FolderKinds = .allOn,
            facet: String? = nil,
            span: FolderSpan = .last30Days,
            overlap: FolderOverlapInfo? = nil,
            spanFromMs: Int64? = nil,
            files: [String: TrackedFile] = [:],
            pending: [PendingEvent] = [],
            backfillDone: Int = 0,
            deliveredTotal: Int = 0,
            lastAddedMs: Int64? = nil,
            lastCheckedMs: Int64? = nil,
            fallbackToDetails: Int = 0,
            attention: FolderAttention? = nil,
            cantRead: Int = 0,
            downloadsFromCloud: Bool? = nil,
            cloudRequested: [String]? = nil,
            cloudWaiting: Int? = nil,
            cloudWaitingBytes: Int64? = nil,
            photoPathOptedIn: Bool = false,
            photoHistoryOptedIn: Bool = false,
            keepOriginals: Bool = false,
            photoInterpretation: FolderPhotoInterpretation = .mixed
        ) {
            self.id = id
            self.path = path
            self.name = name
            self.bookmark = bookmark
            self.mode = mode
            self.pausedBeforeSetup = pausedBeforeSetup
            self.returning = returning
            self.widening = widening
            self.kinds = kinds
            self.facet = facet
            self.span = span
            self.overlap = overlap
            self.spanFromMs = spanFromMs
            self.files = files
            self.pending = pending
            self.backfillDone = backfillDone
            self.deliveredTotal = deliveredTotal
            self.lastAddedMs = lastAddedMs
            self.lastCheckedMs = lastCheckedMs
            self.fallbackToDetails = fallbackToDetails
            self.attention = attention
            self.cantRead = cantRead
            self.downloadsFromCloud = downloadsFromCloud
            self.cloudRequested = cloudRequested
            self.cloudWaiting = cloudWaiting
            self.cloudWaitingBytes = cloudWaitingBytes
            self.photoPathOptedIn = photoPathOptedIn
            self.photoHistoryOptedIn = photoHistoryOptedIn
            self.keepOriginals = keepOriginals
            self.photoInterpretation = photoInterpretation
        }

        enum CodingKeys: String, CodingKey {
            case id, path, name, bookmark, mode, pausedBeforeSetup, returning, widening
            case kinds, facet, span, overlap, spanFromMs, inventory, files, pending
            case backfillDone, deliveredTotal, lastAddedMs, lastCheckedMs, fallbackToDetails
            case attention, cantRead, downloadsFromCloud, cloudRequested, cloudWaiting, cloudWaitingBytes
            case photoPathOptedIn, photoHistoryOptedIn, photoAwaitingInitialRange, keepOriginals, photoInterpretation, photoInventoryOwed, leftNames
            case waitingFilesReadAgain
            case includeSoftwarePackages, excludedPackages, silentExcludedPackages
            case softwareSpanPrefixes, photoUncoveredSoftwarePrefixes
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            path = try c.decode(String.self, forKey: .path)
            name = try c.decode(String.self, forKey: .name)
            bookmark = try c.decodeIfPresent(Data.self, forKey: .bookmark)
            mode = try c.decodeIfPresent(FolderMode.self, forKey: .mode) ?? .settingUp
            pausedBeforeSetup = try c.decodeIfPresent(Bool.self, forKey: .pausedBeforeSetup)
            returning = try c.decodeIfPresent(Bool.self, forKey: .returning) ?? false
            widening = try c.decodeIfPresent(Bool.self, forKey: .widening) ?? false
            kinds = try c.decodeIfPresent(FolderKinds.self, forKey: .kinds) ?? .allOn
            facet = try c.decodeIfPresent(String.self, forKey: .facet)
            span = try c.decodeIfPresent(FolderSpan.self, forKey: .span) ?? .last30Days
            overlap = try c.decodeIfPresent(FolderOverlapInfo.self, forKey: .overlap)
            spanFromMs = try c.decodeIfPresent(Int64.self, forKey: .spanFromMs)
            inventory = try c.decodeIfPresent(FolderInventory.self, forKey: .inventory)
            files = try c.decodeIfPresent([String: TrackedFile].self, forKey: .files) ?? [:]
            pending = try c.decodeIfPresent([PendingEvent].self, forKey: .pending) ?? []
            backfillDone = try c.decodeIfPresent(Int.self, forKey: .backfillDone) ?? 0
            deliveredTotal = try c.decodeIfPresent(Int.self, forKey: .deliveredTotal) ?? 0
            lastAddedMs = try c.decodeIfPresent(Int64.self, forKey: .lastAddedMs)
            lastCheckedMs = try c.decodeIfPresent(Int64.self, forKey: .lastCheckedMs)
            fallbackToDetails = try c.decodeIfPresent(Int.self, forKey: .fallbackToDetails) ?? 0
            attention = try c.decodeIfPresent(FolderAttention.self, forKey: .attention)
            cantRead = try c.decodeIfPresent(Int.self, forKey: .cantRead) ?? 0
            downloadsFromCloud = try c.decodeIfPresent(Bool.self, forKey: .downloadsFromCloud)
            cloudRequested = try c.decodeIfPresent([String].self, forKey: .cloudRequested)
            cloudWaiting = try c.decodeIfPresent(Int.self, forKey: .cloudWaiting)
            cloudWaitingBytes = try c.decodeIfPresent(Int64.self, forKey: .cloudWaitingBytes)
            // Backwards-compatible defaults for pre-upgrade ledger.json files:
            photoPathOptedIn = try c.decodeIfPresent(Bool.self, forKey: .photoPathOptedIn) ?? false
            photoHistoryOptedIn = try c.decodeIfPresent(Bool.self, forKey: .photoHistoryOptedIn) ?? false
            photoAwaitingInitialRange = try c.decodeIfPresent(Bool.self, forKey: .photoAwaitingInitialRange)
            keepOriginals = try c.decodeIfPresent(Bool.self, forKey: .keepOriginals) ?? false
            photoInterpretation = try c.decodeIfPresent(FolderPhotoInterpretation.self, forKey: .photoInterpretation) ?? .mixed
            photoInventoryOwed = try c.decodeIfPresent(Bool.self, forKey: .photoInventoryOwed)
            leftNames = try c.decodeIfPresent([String: Int64].self, forKey: .leftNames)
            waitingFilesReadAgain = try c.decodeIfPresent(Bool.self, forKey: .waitingFilesReadAgain)
            includeSoftwarePackages = try c.decodeIfPresent(Bool.self, forKey: .includeSoftwarePackages)
            excludedPackages = try c.decodeIfPresent([String].self, forKey: .excludedPackages)
            silentExcludedPackages = try c.decodeIfPresent([String].self, forKey: .silentExcludedPackages)
            softwareSpanPrefixes = try c.decodeIfPresent([String].self, forKey: .softwareSpanPrefixes)
            photoUncoveredSoftwarePrefixes = try c.decodeIfPresent([String].self, forKey: .photoUncoveredSoftwarePrefixes)
        }
    }

    private struct Ledger: Codable, Equatable {
        var v: Int
        var folders: [FolderRecord]
        var pendingPhotoTurnOffs: Set<String> = []

        init(v: Int, folders: [FolderRecord], pendingPhotoTurnOffs: Set<String> = []) {
            self.v = v
            self.folders = folders
            self.pendingPhotoTurnOffs = pendingPhotoTurnOffs
        }

        enum CodingKeys: String, CodingKey {
            case v, folders, pendingPhotoTurnOffs
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            v = try c.decode(Int.self, forKey: .v)
            folders = try c.decodeIfPresent([FolderRecord].self, forKey: .folders) ?? []
            pendingPhotoTurnOffs = try c.decodeIfPresent(Set<String>.self, forKey: .pendingPhotoTurnOffs) ?? []
        }
    }

    private let directory: URL
    private let ledgerURL: URL
    private let reader: any FolderSystemReading
    nonisolated internal var readerForTesting: any FolderSystemReading { reader }
    private let totals: SourceTotals?
    private let timeZone: @Sendable () -> TimeZone
    private let moveFile: @Sendable (URL, URL) throws -> Void
    private let onDelivered: @Sendable () async -> Void

    private var ledger: Ledger
    private var persistedInventoryThroughMs: [String: Int64] = [:]
    /// Why the saved list isn't in use. Until it is, nothing is taken in, sent, deleted or saved.
    private enum ListFault {
        /// It can't be read right now. The next look reads it again.
        case unreadable
        /// It is damaged or from a newer version. Only a folder the owner adds starts a new list, and
        /// this one is kept beside it.
        case unusable
    }
    private var listFault: ListFault?
    /// A journal was paired, and the folders in the saved list still have to be set up for it.
    private var isSetupOwed: Bool
    /// The same, for the next launch: a file beside the list, while the list doesn't have it.
    private var isSetupMarked: Bool
    /// The list has changes that couldn't be saved. Each look tries again.
    private var isUnsaved = false
    /// One of them is a choice the owner made.
    private var isListChoiceUnsaved = false
    /// Folders whose photo state couldn't be saved, and those of them where that was the owner's choice.
    private var unsavedPhotoStates: Set<String> = []
    private var unsavedPhotoChoices: Set<String> = []
    /// Until the choice that lets go of these is saved, a restart goes back to the one before it, which
    /// still needs them.
    private var photoStatesLetGo: Set<String> = []
    private var releasesOwed: [CloudReleaseTarget] = []
    nonisolated let look = FolderSyncLook()
    /// The folder whose changes are on their way to the journal. A look at it waits for the answer,
    /// so the answer can't be taken for a newer change.
    private var uploadingFolderID: String?
    private var supported: FolderSupportedList = .defaults
    /// Files that had a change waiting for their bytes when this launch began. An earlier version could
    /// save one with bytes the file no longer has, so the next look reads each of them again.
    private var filesToReadAgain: [String: Set<String>] = [:]
    private var previews: [String: FolderPreviewSummary] = [:]
    private var cloudReleaseTasks: [UUID: Task<Void, Never>] = [:]
    private var folderPhotosCapabilityListed: Bool? = nil
    private var photoStates: [String: FolderPhotoSyncState] = [:]
    /// Photos each folder found but left alone until the journal says how they may go.
    private var photosWaitingForAnswer: [String: Int] = [:]
    private var photoStateEpoch: [String: UInt64] = [:]
    private var photoConfigGen: [String: UInt64] = [:]
    private var softwarePackagesRechecking: Set<String> = []
    private var softwareChoiceEpoch: [String: UInt64] = [:]
    let photoIOCounters = FolderPhotoIOCounters()

    private func bumpPhotoStateEpoch(for folderID: String) {
        photoStateEpoch[folderID, default: 0] &+= 1
    }

    private func bumpSoftwareChoiceEpoch(for folderID: String) {
        softwareChoiceEpoch[folderID, default: 0] &+= 1
    }

    private func bumpPhotoConfigGen(for folderID: String) {
        photoConfigGen[folderID, default: 0] &+= 1
    }

    init(
        directory: URL,
        reader: any FolderSystemReading = FolderSourceMacReader(),
        totals: SourceTotals? = nil,
        timeZone: @escaping @Sendable () -> TimeZone = { .current },
        moveFile: @escaping @Sendable (URL, URL) throws -> Void = {
            try FileManager.default.moveItem(at: $0, to: $1)
        },
        onDelivered: @escaping @Sendable () async -> Void = {}
    ) {
        self.directory = directory
        self.ledgerURL = directory.appendingPathComponent(Self.ledgerFileName)
        self.reader = reader
        self.totals = totals
        self.timeZone = timeZone
        self.moveFile = moveFile
        self.onDelivered = onDelivered
        let isMarked = FileManager.default.fileExists(atPath: Self.setupOwedURL(in: directory).path)
        self.isSetupOwed = isMarked
        self.isSetupMarked = isMarked
        (self.ledger, self.listFault, self.filesToReadAgain) = Self.openList(in: directory)
        if self.listFault == nil {
            for folder in self.ledger.folders {
                if let through = folder.inventory?.through {
                    self.persistedInventoryThroughMs[folder.id] = through
                }
            }
        }
    }

    func setFolderPhotosCapabilityListed(_ listed: Bool?) {
        folderPhotosCapabilityListed = listed
        guard listed == true else { return }
        var changed = false
        for idx in ledger.folders.indices where ledger.folders[idx].sharedPhotoPathActive {
            if ledger.folders[idx].downgradePendingPhotoContentToMetadataOnly() { changed = true }
        }
        if changed { save() }
    }

    /// An opted-in folder's photos go whole only to a journal that said it can't take folder photos.
    private func sendsPhotoBytes(_ folder: FolderRecord) -> Bool {
        !folder.sharedPhotoPathActive || folderPhotosCapabilityListed == false
    }

    /// Until the journal says whether it takes folder photos, an opted-in folder's photos wait unread.
    private func holdsPhotos(_ folder: FolderRecord) -> Bool {
        folder.sharedPhotoPathActive && folderPhotosCapabilityListed == nil
    }

    func isFolderPhotosCapabilityListed() -> Bool? {
        folderPhotosCapabilityListed
    }

    func ioSnapshot() -> FolderPhotoIOSnapshot {
        photoIOCounters.snapshot()
    }

    func setSupportedList(_ list: FolderSupportedList) {
        guard list != supported else { return }
        supported = list
        sortWaitingChanges()
    }

    /// Changes can have been waiting since before the journal said what it takes.
    private func sortWaitingChanges() {
        var isChanged = false
        var releases: [CloudReleaseTarget] = []
        for idx in ledger.folders.indices {
            let sorted = ledger.folders[idx].sortWaitingText(by: supported)
            let found = ledger.folders[idx].findAgain(whatIsTakenBy: supported)
            if !sorted.isEmpty || !found.isEmpty { isChanged = true }
            releases += collectReadyCloudReleases(idx: idx, candidates: sorted)
        }
        guard isChanged else { return }
        save()
        scheduleCloudReleases(releases)
    }

    func supportedList() -> FolderSupportedList {
        supported
    }

    // MARK: - Path check & folder lifecycle

    private func checkAccessOffActor(path: String) async -> FolderWalkResult.RootStatus {
        let reader = self.reader
        return await Task.detached(priority: .utility) {
            reader.checkFolderAccess(path: path)
        }.value
    }

    private func walkOffActor(
        rootPath: String,
        bookmark: Data?,
        includeSoftwarePackages: Bool
    ) async -> FolderWalkResult {
        let reader = self.reader
        return await Task.detached(priority: .utility) {
            let canonical = FolderSourceClassify.canonicalPath(rootPath)
            if reader.isPackageDirectory(path: canonical, bookmark: bookmark) {
                return FolderWalkResult(status: .ok, complete: true, files: [], packagePrefixes: [""])
            }
            return reader.walk(
                rootPath: rootPath,
                bookmark: bookmark,
                includeSoftwarePackages: includeSoftwarePackages
            )
        }.value
    }

    func checkAndAddFolder(
        rawPath: String,
        bookmark: Data? = nil,
        overlapContext: OverlapContext,
        allowOverlap: Bool = false
    ) async -> FolderPickOutcome {
        let access = await checkAccessOffActor(path: rawPath)
        guard access == .ok else {
            return reader.isThirdPartyStoragePath(rawPath) ? .refusedStorageProvider : .refusedLocal
        }
        // The list comes back when it can be read, and may already have this folder.
        guard listFault != .unreadable else { return .notSaved }
        let canonical = FolderSourceClassify.canonicalPath(rawPath)
        if reader.isPackageDirectory(path: canonical, bookmark: bookmark) {
            return .refusedLocal
        }
        let name = FolderSourceClassify.usableFolderName(URL(fileURLWithPath: canonical).lastPathComponent)
        let existing = ledger.folders.map { (id: $0.id, path: $0.path, name: $0.name) }

        let check = FolderSourceClassify.detectOverlap(
            candidatePath: canonical,
            obsidian: overlapContext.obsidian,
            screenshots: overlapContext.screenshots,
            existingFolders: existing
        )

        var overlapInfo: FolderOverlapInfo?
        switch check {
        case .alreadyAdded(let id, let existingName):
            return .alreadyAdded(id: id, name: existingName)
        case .overlap(let info):
            if !allowOverlap {
                return .needsOverlapConfirmation(path: canonical, name: name, overlap: info)
            }
            overlapInfo = info
        case .none:
            break
        }

        let id = FolderSourceClassify.makeFolderID(name: name, canonicalPath: canonical)
        let enableSharedPhotos = folderPhotosCapabilityListed == true
        let suggestedInterp = FolderPhotoWire.suggestedInterpretation(forFolderName: name)
        let record = FolderRecord(
            id: id,
            path: canonical,
            name: name,
            bookmark: bookmark,
            mode: .settingUp,
            returning: false,
            widening: false,
            kinds: .allOn,
            facet: nil,
            span: .last30Days,
            overlap: overlapInfo,
            photoPathOptedIn: enableSharedPhotos,
            photoHistoryOptedIn: false,
            keepOriginals: false,
            photoInterpretation: suggestedInterp
        )
        if listFault == .unusable {
            guard startNewList(with: record) else { return .notSaved }
        } else {
            ledger.folders.append(record)
        }
        if enableSharedPhotos {
            var state = Self.newPhotoState()
            state.prepareNewFolderSetup()
            photoStates[id] = state
            savePhotoChoice(state, folderID: id)
        }
        saveChoice()
        return .added(id: id)
    }

    /// Re-point an existing folder (e.g. after it moved or permissions changed).
    func repointFolder(
        id: String,
        newPath: String,
        bookmark: Data? = nil
    ) async -> Bool {
        guard ledger.folders.contains(where: { $0.id == id }) else { return false }
        let access = await checkAccessOffActor(path: newPath)
        guard access == .ok else { return false }
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }) else { return false }

        let oldPath = ledger.folders[idx].path
        let oldBookmark = ledger.folders[idx].bookmark
        let oldProvider = reader.cloudProvider(for: oldPath)
        let canonical = FolderSourceClassify.canonicalPath(newPath)
        if reader.isPackageDirectory(path: canonical, bookmark: bookmark) {
            return false
        }
        let newProvider = reader.cloudProvider(for: canonical)
        let name = FolderSourceClassify.usableFolderName(URL(fileURLWithPath: canonical).lastPathComponent)

        var releases: [CloudReleaseTarget] = []
        if canonical != oldPath {
            for (relPath, tracked) in ledger.folders[idx].files where tracked.fetchedFromCloud == true {
                releases.append(CloudReleaseTarget(
                    rootPath: oldPath,
                    bookmark: oldBookmark,
                    absPath: (oldPath as NSString).appendingPathComponent(relPath),
                    sizeBytes: tracked.sizeBytes,
                    modifiedMs: tracked.modifiedMs
                ))
            }
            ledger.folders[idx].cloudRequested = nil
            ledger.folders[idx].cloudWaiting = nil
            ledger.folders[idx].cloudWaitingBytes = nil
            for key in ledger.folders[idx].files.keys {
                ledger.folders[idx].files[key]?.fetchedFromCloud = nil
                ledger.folders[idx].files[key]?.cloudEvaluatedUnwanted = nil
            }
            if oldProvider != newProvider {
                // Moving across cloud storage providers requires fresh owner confirmation
                // because iCloud Drive releases local copies while third-party storage does not.
                ledger.folders[idx].downloadsFromCloud = nil
            }
            if ledger.folders[idx].photoPathOptedIn {
                bumpPhotoStateEpoch(for: id)
                // The same folder at a new place: it is scanned again, and what was held out still is.
                if var state = loadPhotoSyncState(folderID: id) {
                    state.handleScanRestart()
                    state.needsWalkBeforeFullScan = true
                    photoStates[id] = state
                    savePhotoChoice(state, folderID: id)
                }
                ledger.folders[idx].photoHistoryOptedIn = false
                ledger.folders[idx].photoAwaitingInitialRange = nil
            }
            ledger.folders[idx].excludedPackages = nil
            ledger.folders[idx].silentExcludedPackages = nil
            ledger.folders[idx].softwareSpanPrefixes = nil
            ledger.folders[idx].photoUncoveredSoftwarePrefixes = nil
            softwarePackagesRechecking.remove(id)
            softwareChoiceEpoch[id] = (softwareChoiceEpoch[id] ?? 0) &+ 1
        }

        if ledger.folders[idx].path != canonical { ledger.folders[idx].inventory = nil }
        ledger.folders[idx].path = canonical
        ledger.folders[idx].name = name
        ledger.folders[idx].bookmark = bookmark
        ledger.folders[idx].attention = nil
        saveChoice()
        scheduleCloudReleases(releases)
        return true
    }

    func updateKinds(id: String, kinds: FolderKinds) -> Bool {
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }) else { return false }
        guard ledger.folders[idx].kinds != kinds else { return false }
        let wasSharedActive = ledger.folders[idx].sharedPhotoPathActive
        ledger.folders[idx].kinds = kinds
        ledger.folders[idx].applyKindChoices()
        let nowSharedActive = ledger.folders[idx].sharedPhotoPathActive
        if nowSharedActive, folderPhotosCapabilityListed == true {
            _ = ledger.folders[idx].downgradePendingPhotoContentToMetadataOnly()
        }
        if wasSharedActive && !nowSharedActive {
            bumpPhotoStateEpoch(for: id)
            ledger.pendingPhotoTurnOffs.insert(id)
            ledger.folders[idx].photoUncoveredSoftwarePrefixes = nil
            ledger.folders[idx].photoAwaitingInitialRange = nil
            photoStates[id]?.lastStatus = nil
        } else if !wasSharedActive && nowSharedActive {
            bumpPhotoStateEpoch(for: id)
            ledger.pendingPhotoTurnOffs.remove(id)
            ledger.folders[idx].photoUncoveredSoftwarePrefixes = nil
            ledger.folders[idx].photoAwaitingInitialRange = nil
            if var state = loadPhotoSyncState(folderID: id) {
                state.requestExplicitReenable()
                photoStates[id] = state
                savePhotoChoice(state, folderID: id)
            }
        }
        let unwantedKeys = ledger.folders[idx].files.compactMap { key, tracked in
            (!tracked.deliveredToJournal && tracked.cloudEvaluatedUnwanted == true) ? key : nil
        }
        for key in unwantedKeys {
            ledger.folders[idx].inventory?.addSkipped(key)
            ledger.folders[idx].files.removeValue(forKey: key)
        }
        let releases = collectReadyCloudReleases(idx: idx, candidates: Set(ledger.folders[idx].files.keys))
        saveChoice()
        scheduleCloudReleases(releases)
        return true
    }

    func setDownloadsFromCloud(id: String, on: Bool) -> Bool {
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }) else { return false }
        let next: Bool? = on ? true : nil
        guard ledger.folders[idx].downloadsFromCloud != next else { return false }
        ledger.folders[idx].downloadsFromCloud = next
        // Keep `cloudRequested` and `fetchedFromCloud` when turning off so copies this app
        // already downloaded still finish delivering and get released once the journal has them.
        saveChoice()
        return true
    }

    func setIncludeSoftwarePackages(id: String, on: Bool) -> Bool {
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }) else { return false }
        guard ledger.folders[idx].includesSoftwarePackages != on else { return false }

        bumpSoftwareChoiceEpoch(for: id)
        bumpPhotoStateEpoch(for: id)

        if on {
            ledger.folders[idx].includeSoftwarePackages = true
            softwarePackagesRechecking.remove(id)
            if ledger.folders[idx].mode == .on || ledger.folders[idx].mode == .paused {
                let uncovered = FolderSoftwarePackages.mergePackagePrefixesCI(
                    ledger.folders[idx].excludedPackagesList + ledger.folders[idx].silentExcludedPackagesList
                )
                if !uncovered.isEmpty {
                    let mergedSpan = FolderSoftwarePackages.mergePackagePrefixesCI(
                        (ledger.folders[idx].softwareSpanPrefixes ?? []) + uncovered
                    )
                    ledger.folders[idx].softwareSpanPrefixes = mergedSpan.isEmpty ? nil : mergedSpan
                    var inv = ledger.folders[idx].inventory ?? FolderInventory()
                    inv.addSkipped(uncovered)
                    ledger.folders[idx].inventory = inv

                    if ledger.folders[idx].sharedPhotoPathActive {
                        let mergedPhoto = FolderSoftwarePackages.mergePackagePrefixesCI(
                            ledger.folders[idx].photoUncoveredSoftwarePrefixList + uncovered
                        )
                        ledger.folders[idx].photoUncoveredSoftwarePrefixes = mergedPhoto.isEmpty ? nil : mergedPhoto
                        if var pState = loadPhotoSyncState(folderID: id) {
                            pState.needsWalkBeforeFullScan = true
                            photoStates[id] = pState
                            savePhotoChoice(pState, folderID: id)
                        }
                    }
                }
            }
            ledger.folders[idx].excludedPackages = nil
            ledger.folders[idx].silentExcludedPackages = nil
        } else {
            ledger.folders[idx].includeSoftwarePackages = nil
            let carriedPending = FolderSoftwarePackages.mergePackagePrefixesCI(
                ledger.folders[idx].silentExcludedPackagesList
                    + (ledger.folders[idx].softwareSpanPrefixes ?? [])
                    + ledger.folders[idx].photoUncoveredSoftwarePrefixList
            )
            ledger.folders[idx].silentExcludedPackages = carriedPending.isEmpty ? nil : carriedPending
            ledger.folders[idx].softwareSpanPrefixes = nil
            let hadPhotoUncovered = !(ledger.folders[idx].photoUncoveredSoftwarePrefixList.isEmpty)
            ledger.folders[idx].photoUncoveredSoftwarePrefixes = nil
            softwarePackagesRechecking.insert(id)
            if ledger.folders[idx].sharedPhotoPathActive,
               var pState = loadPhotoSyncState(folderID: id) {
                var photoChanged = Self.retireSoftwarePhotos(in: &pState, prefixes: carriedPending)
                if hadPhotoUncovered && (!pState.needsFullScan || pState.bootstrapZeroScanPending) && pState.needsWalkBeforeFullScan {
                    pState.needsWalkBeforeFullScan = false
                    photoChanged = true
                }
                if photoChanged {
                    photoStates[id] = pState
                    savePhotoChoice(pState, folderID: id)
                }
            }
        }
        saveChoice()
        return true
    }

    static func retireSoftwarePhotos(
        in state: inout FolderPhotoSyncState,
        prefixes: [String]
    ) -> Bool {
        guard !prefixes.isEmpty else { return false }
        var changed = false
        for (cid, item) in state.items where FolderSoftwarePackages.pathUnderPrefixesCI(item.relPath, prefixes: prefixes) {
            state.items.removeValue(forKey: cid)
            state.pendingWanted.removeValue(forKey: cid)
            if item.syncedRevision != nil || item.syncedRelPath != nil {
                state.pendingRemovedIDs.insert(cid)
            }
            changed = true
        }
        return changed
    }

    func isCloudDownloadActive(folderID: String) -> Bool {
        guard let folder = ledger.folders.first(where: { $0.id == folderID }) else { return false }
        return folder.mode == .on && folder.attention == nil && folder.downloadsFromCloudOn
    }

    /// Record that this app downloaded `relPath` from cloud storage.
    /// If the folder was turned off, removed, or repointed while the download was in flight,
    /// releases the downloaded copy immediately instead of stranding or attributing it to a new path.
    @discardableResult
    func recordCloudFetched(
        folderID: String,
        expectedRootPath: String,
        relPath: String,
        absPath: String,
        bookmark: Data?,
        sizeBytes: Int64,
        modifiedMs: Int64
    ) -> Bool {
        guard let idx = ledger.folders.firstIndex(where: { $0.id == folderID }),
              ledger.folders[idx].mode == .on,
              ledger.folders[idx].path == expectedRootPath else {
            scheduleCloudReleases([CloudReleaseTarget(
                rootPath: expectedRootPath,
                bookmark: bookmark,
                absPath: absPath,
                sizeBytes: sizeBytes,
                modifiedMs: modifiedMs
            )])
            return false
        }
        var requested = Set(ledger.folders[idx].cloudRequested ?? [])
        if requested.insert(relPath).inserted {
            ledger.folders[idx].cloudRequested = requested.sorted()
            save()
        }
        return true
    }

    func waitForCloudReleases() async {
        while !cloudReleaseTasks.isEmpty {
            let entries = Array(cloudReleaseTasks)
            for (id, task) in entries {
                await task.value
                cloudReleaseTasks.removeValue(forKey: id)
            }
        }
    }

    private func scheduleCloudReleases(_ newTargets: [CloudReleaseTarget]) {
        releasesOwed += newTargets
        guard !isUnsaved, !releasesOwed.isEmpty else { return }
        let targets = releasesOwed
        releasesOwed = []
        let reader = self.reader
        let taskID = UUID()
        let task = Task.detached(priority: .utility) {
            for target in targets {
                reader.releaseCloudDownload(
                    path: target.absPath,
                    rootPath: target.rootPath,
                    bookmark: target.bookmark,
                    sizeBytes: target.sizeBytes,
                    modifiedMs: target.modifiedMs
                )
            }
        }
        cloudReleaseTasks[taskID] = task
        Task { [weak self] in
            await task.value
            await self?.finishCloudReleaseTask(taskID)
        }
    }

    private func finishCloudReleaseTask(_ id: UUID) {
        cloudReleaseTasks.removeValue(forKey: id)
    }

    func updateFacet(id: String, facet: String?) -> Bool {
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }) else { return false }
        let cleaned = facet?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (cleaned?.isEmpty == true) ? nil : cleaned
        guard ledger.folders[idx].facet != value else { return false }
        ledger.folders[idx].facet = value
        if ledger.folders[idx].sharedPhotoPathActive {
            bumpPhotoConfigGen(for: id)
            if var state = loadPhotoSyncState(folderID: id) {
                state.markPostSetupFacetDirty()
                photoStates[id] = state
                savePhotoChoice(state, folderID: id)
            }
        }
        saveChoice()
        return true
    }

    func selectSpan(id: String, span: FolderSpan) -> Bool {
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }) else { return false }
        ledger.folders[idx].span = span
        saveChoice()
        return true
    }

    func startWidening(id: String) -> Bool {
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }) else { return false }
        guard ledger.folders[idx].mode == .on || ledger.folders[idx].mode == .paused else { return false }
        ledger.folders[idx].widening = true
        ledger.folders[idx].returning = true
        saveChoice()
        return true
    }

    func cancelWidening(id: String) {
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }) else { return }
        ledger.folders[idx].widening = false
        previews[id] = nil
        saveChoice()
    }

    func pauseFolder(id: String) -> Bool {
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }) else { return false }
        guard ledger.folders[idx].mode == .on else { return false }
        ledger.folders[idx].mode = .paused
        if ledger.folders[idx].sharedPhotoPathActive {
            bumpPhotoConfigGen(for: id)
            if var state = loadPhotoSyncState(folderID: id) {
                state.markPausedDirty()
                photoStates[id] = state
                savePhotoChoice(state, folderID: id)
            }
        }
        saveChoice()
        return true
    }

    func resumeFolder(id: String) -> Bool {
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }) else { return false }
        guard ledger.folders[idx].mode == .paused else { return false }
        ledger.folders[idx].mode = .on
        if ledger.folders[idx].sharedPhotoPathActive {
            bumpPhotoConfigGen(for: id)
            if var state = loadPhotoSyncState(folderID: id) {
                state.markPausedDirty()
                photoStates[id] = state
                savePhotoChoice(state, folderID: id)
            }
        }
        saveChoice()
        return true
    }

    func turnOffFolder(id: String) -> Bool {
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }) else { return false }
        let hadPhotoPath = ledger.folders[idx].photoPathOptedIn
        let rootPath = ledger.folders[idx].path
        let bookmark = ledger.folders[idx].bookmark
        var releases: [CloudReleaseTarget] = []
        for (relPath, tracked) in ledger.folders[idx].files where tracked.fetchedFromCloud == true {
            releases.append(CloudReleaseTarget(
                rootPath: rootPath,
                bookmark: bookmark,
                absPath: (rootPath as NSString).appendingPathComponent(relPath),
                sizeBytes: tracked.sizeBytes,
                modifiedMs: tracked.modifiedMs
            ))
        }
        ledger.folders[idx].mode = .off
        ledger.folders[idx].inventory = nil
        ledger.folders[idx].pausedBeforeSetup = nil
        ledger.folders[idx].widening = false
        ledger.folders[idx].pending.removeAll()
        ledger.folders[idx].backfillDone = 0
        ledger.folders[idx].attention = nil
        ledger.folders[idx].cantRead = 0
        ledger.folders[idx].cloudRequested = nil
        ledger.folders[idx].cloudWaiting = nil
        ledger.folders[idx].cloudWaitingBytes = nil
        ledger.folders[idx].softwareSpanPrefixes = nil
        ledger.folders[idx].photoUncoveredSoftwarePrefixes = nil
        softwarePackagesRechecking.remove(id)
        for key in ledger.folders[idx].files.keys {
            ledger.folders[idx].files[key]?.fetchedFromCloud = nil
            ledger.folders[idx].files[key]?.refusedContentHash = nil
            ledger.folders[idx].files[key]?.refusedInvalid = nil
            if ledger.folders[idx].files[key]?.deliveredToJournal == false {
                ledger.folders[idx].files[key]?.pendingRevisionSaveMs = nil
                ledger.folders[idx].files[key]?.pendingRevisionHash = nil
            }
        }
        if hadPhotoPath {
            bumpPhotoStateEpoch(for: id)
            ledger.pendingPhotoTurnOffs.insert(id)
            photoStates[id]?.lastStatus = nil
        }
        previews[id] = nil
        saveChoice()
        scheduleCloudReleases(releases)
        return true
    }

    func turnOnFolder(id: String) -> Bool {
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }) else { return false }
        guard ledger.folders[idx].mode == .off else { return false }
        ledger.folders[idx].mode = .settingUp
        ledger.folders[idx].returning = true
        ledger.folders[idx].widening = false
        ledger.folders[idx].cloudRequested = nil
        ledger.folders[idx].cloudWaiting = nil
        ledger.folders[idx].cloudWaitingBytes = nil
        if ledger.folders[idx].photoPathOptedIn {
            bumpPhotoStateEpoch(for: id)
            ledger.pendingPhotoTurnOffs.remove(id)
            if var state = loadPhotoSyncState(folderID: id) {
                state.requestExplicitReenable()
                photoStates[id] = state
                savePhotoChoice(state, folderID: id)
            }
        }
        saveChoice()
        return true
    }

    func removeFolder(id: String) -> Bool {
        var releases: [CloudReleaseTarget] = []
        let hadPhotoPath = ledger.folders.first(where: { $0.id == id })?.photoPathOptedIn == true
        for folder in ledger.folders where folder.id == id {
            for (relPath, tracked) in folder.files where tracked.fetchedFromCloud == true {
                releases.append(CloudReleaseTarget(
                    rootPath: folder.path,
                    bookmark: folder.bookmark,
                    absPath: (folder.path as NSString).appendingPathComponent(relPath),
                    sizeBytes: tracked.sizeBytes,
                    modifiedMs: tracked.modifiedMs
                ))
            }
        }
        let before = ledger.folders.count
        ledger.folders.removeAll { $0.id == id }
        previews[id] = nil
        softwarePackagesRechecking.remove(id)
        softwareChoiceEpoch.removeValue(forKey: id)
        bumpPhotoStateEpoch(for: id)
        letGoOfPhotoState(folderID: id)
        let removed = ledger.folders.count != before
        if removed {
            if hadPhotoPath {
                ledger.pendingPhotoTurnOffs.insert(id)
            }
            saveChoice()
            scheduleCloudReleases(releases)
        }
        return removed
    }

    /// A new pairing restarts history selection. Events the owner already confirmed
    /// can follow the new pairing as soon as the mark gate opens.
    func restartFirstSetup() {
        uploadingFolderID = nil
        isSetupOwed = listFault != nil
        guard !isSetupOwed else {
            markSetupOwed()
            return
        }
        for idx in ledger.folders.indices {
            if ledger.folders[idx].mode == .on || ledger.folders[idx].mode == .paused {
                ledger.folders[idx].pausedBeforeSetup = ledger.folders[idx].mode == .paused
                ledger.folders[idx].mode = .settingUp
                ledger.folders[idx].returning = true
            }
            ledger.folders[idx].widening = false
            for event in ledger.folders[idx].pending.indices {
                ledger.folders[idx].pending[event].retryAtMs = nil
                ledger.folders[idx].pending[event].tries = 0
            }
            ledger.folders[idx].backfillDone = 0
            ledger.folders[idx].deliveredTotal = 0
            ledger.folders[idx].cantRead = 0
            ledger.folders[idx].spanFromMs = nil
            ledger.folders[idx].inventory = nil
            ledger.folders[idx].cloudWaiting = nil
            ledger.folders[idx].cloudWaitingBytes = nil
            ledger.folders[idx].photoHistoryOptedIn = false
            ledger.folders[idx].photoAwaitingInitialRange = nil
            ledger.folders[idx].leftNames = nil
            ledger.folders[idx].softwareSpanPrefixes = nil
            ledger.folders[idx].photoUncoveredSoftwarePrefixes = nil
            for key in ledger.folders[idx].files.keys {
                ledger.folders[idx].files[key]?.deliveredToJournal = false
                ledger.folders[idx].files[key]?.contentHash = nil
                ledger.folders[idx].files[key]?.lastSentHash = nil
                ledger.folders[idx].files[key]?.lastNoteText = nil
                ledger.folders[idx].files[key]?.lastNoteMs = nil
                // A document edit in its one-hour wait was confirmed too, unless the folder was off.
                if ledger.folders[idx].pausedBeforeSetup == nil {
                    ledger.folders[idx].files[key]?.pendingRevisionSaveMs = nil
                    ledger.folders[idx].files[key]?.pendingRevisionHash = nil
                }
                ledger.folders[idx].files[key]?.refusedContentHash = nil
                ledger.folders[idx].files[key]?.refusedInvalid = nil
                ledger.folders[idx].files[key]?.cloudEvaluatedUnwanted = nil
                ledger.folders[idx].files[key]?.excludedSoftwarePackage = nil
            }
            let fid = ledger.folders[idx].id
            bumpPhotoStateEpoch(for: fid)
            if var state = loadPhotoSyncState(folderID: fid) {
                state.restartSetup()
                photoStates[fid] = state
                savePhotoSyncState(state, folderID: fid)
            }
        }
        ledger.pendingPhotoTurnOffs.removeAll()
        folderPhotosCapabilityListed = nil
        previews.removeAll()
        softwarePackagesRechecking.removeAll()
        if !save() { markSetupOwed() }
    }

    private static func setupOwedURL(in directory: URL) -> URL {
        directory.appendingPathComponent("setup-owed")
    }

    private func markSetupOwed() {
        if FileManager.default.createFile(atPath: Self.setupOwedURL(in: directory).path, contents: nil) { isSetupMarked = true }
    }

    private func clearSetupMark() {
        guard isSetupMarked else { return }
        isSetupMarked = false
        try? FileManager.default.removeItem(at: Self.setupOwedURL(in: directory))
    }

    // MARK: - Shared Folder-Photo Owner Mutations

    func setPhotoPath(id: String, enabled: Bool, includeHistory: Bool = false) -> Bool {
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }) else { return false }
        bumpPhotoStateEpoch(for: id)
        if enabled {
            // What is left of choices that were turned off isn't theirs to go on with.
            let earlier = photoStatesLetGo.contains(id) ? nil : loadPhotoSyncState(folderID: id)
            var state = earlier ?? Self.newPhotoState()
            ledger.folders[idx].photoPathOptedIn = true
            if folderPhotosCapabilityListed == true {
                _ = ledger.folders[idx].downgradePendingPhotoContentToMetadataOnly()
            }
            ledger.pendingPhotoTurnOffs.remove(id)
            let isConfigured = ledger.folders[idx].mode == .on || ledger.folders[idx].mode == .paused
            if isConfigured && !includeHistory {
                state.optInExistingFolder(existing: knownFiles(ledger.folders[idx]))
                state.markExplicitActivation()
                // The saved list misses cloud-only, unread and just-written files.
                ledger.folders[idx].photoInventoryOwed = true
            } else {
                state.prepareNewFolderSetup()
                if isConfigured {
                    state.markExplicitActivation()
                }
                ledger.folders[idx].photoInventoryOwed = nil
            }
            ledger.folders[idx].photoHistoryOptedIn = false
            ledger.folders[idx].photoAwaitingInitialRange = nil
            ledger.folders[idx].photoUncoveredSoftwarePrefixes = nil
            photoStates[id] = state
            let isStateSaved = savePhotoChoice(state, folderID: id)
            previews[id] = nil
            return saveChoice() && isStateSaved
        } else {
            ledger.folders[idx].photoPathOptedIn = false
            ledger.folders[idx].photoHistoryOptedIn = false
            ledger.folders[idx].photoAwaitingInitialRange = nil
            ledger.folders[idx].photoInventoryOwed = nil
            ledger.folders[idx].photoUncoveredSoftwarePrefixes = nil
            ledger.pendingPhotoTurnOffs.insert(id)
            letGoOfPhotoState(folderID: id)
            previews[id] = nil
            saveChoice()
            return true
        }
    }

    private func knownFiles(_ folder: FolderRecord) -> [(relPath: String, inode: FolderPhotoInode?)] {
        folder.files.values.map { tracked in
            (tracked.relPath, tracked.inode != 0 ? FolderPhotoInode(device: tracked.device, inode: tracked.inode) : nil)
        }
    }

    /// Keeps the photos that were already there when the folder opted in out of its photo choices.
    /// Until one look has seen the whole folder, every file it finds counts as already there.
    /// `isCurrent` is false for a look that began before the choice it would settle.
    private func keepOlderPhotosOut(idx: Int, walk: FolderWalkResult, isCurrent: Bool) -> Bool {
        let folderID = ledger.folders[idx].id
        guard isCurrent, ledger.folders[idx].sharedPhotoPathActive,
              var state = loadPhotoSyncState(folderID: folderID) else { return false }
        let isOwed = ledger.folders[idx].photoInventoryOwed == true
        let before = state.preOptInExcluded
        state.reconcileHeldOut(walk, inventory: isOwed)
        let isSettled = isOwed && state.sawAllHeldOut(in: walk)
        guard isSettled || state.preOptInExcluded != before else { return false }
        guard savePhotoSyncState(state, folderID: folderID) else { return false }
        photoStates[folderID] = state
        // A photo pass that is running has the list from before.
        bumpPhotoStateEpoch(for: folderID)
        if isSettled { ledger.folders[idx].photoInventoryOwed = nil }
        return isSettled
    }

    func setPhotoInterpretation(id: String, interpretation: FolderPhotoInterpretation) -> Bool {
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }) else { return false }
        guard ledger.folders[idx].photoInterpretation != interpretation else { return false }
        ledger.folders[idx].photoInterpretation = interpretation
        bumpPhotoConfigGen(for: id)
        if ledger.folders[idx].photoPathOptedIn, var state = loadPhotoSyncState(folderID: id) {
            state.markPostSetupInterpretationDirty()
            photoStates[id] = state
            savePhotoChoice(state, folderID: id)
        }
        saveChoice()
        return true
    }

    func setKeepOriginals(id: String, enabled: Bool) -> Bool {
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }) else { return false }
        guard ledger.folders[idx].keepOriginals != enabled else { return false }
        ledger.folders[idx].keepOriginals = enabled
        bumpPhotoConfigGen(for: id)
        if ledger.folders[idx].photoPathOptedIn, var state = loadPhotoSyncState(folderID: id) {
            state.markPostSetupKeepOriginalsDirty()
            photoStates[id] = state
            savePhotoChoice(state, folderID: id)
        }
        saveChoice()
        return true
    }

    func scanOlderPhotoHistory(id: String) -> Bool {
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }),
              ledger.folders[idx].photoPathOptedIn,
              var state = loadPhotoSyncState(folderID: id)
        else { return false }
        bumpPhotoConfigGen(for: id)
        state.scanOlderPhotoHistory()
        letOlderPhotosIn(idx: idx, state)
        return true
    }

    /// The owner asked for older photos, so which ones were there first no longer matters.
    private func letOlderPhotosIn(idx: Int, _ state: FolderPhotoSyncState) {
        let id = ledger.folders[idx].id
        photoStates[id] = state
        savePhotoChoice(state, folderID: id)
        if ledger.folders[idx].photoInventoryOwed != nil
            || ledger.folders[idx].photoUncoveredSoftwarePrefixes != nil
            || ledger.folders[idx].photoAwaitingInitialRange != nil {
            bumpPhotoStateEpoch(for: id)
            ledger.folders[idx].photoInventoryOwed = nil
            ledger.folders[idx].photoUncoveredSoftwarePrefixes = nil
            ledger.folders[idx].photoAwaitingInitialRange = nil
            saveChoice()
        }
    }

    func includePhotoHistory(id: String, range: PhotoRangeSpec) -> Bool {
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }),
              ledger.folders[idx].photoPathOptedIn,
              var state = loadPhotoSyncState(folderID: id)
        else { return false }
        bumpPhotoConfigGen(for: id)
        state.unlockHistory(range: range)
        letOlderPhotosIn(idx: idx, state)
        return true
    }

    func pendingPhotoTurnOffIDs() -> [String] {
        ledger.pendingPhotoTurnOffs.sorted()
    }

    func clearPendingPhotoTurnOff(id: String) {
        if ledger.pendingPhotoTurnOffs.remove(id) != nil {
            save()
        }
    }

    struct ActivePhotoFolderSpec: Sendable {
        var id: String
        var path: String
        var bookmark: Data?
        var stateEpoch: UInt64
        var photoInventoryOwed: Bool
        var includeSoftwarePackages: Bool
        var photoHistoryOptedIn: Bool
        var photoAwaitingInitialRange: Bool
        var photoUncoveredSoftwarePrefixes: [String]
        var preservedExcludedPackages: [String]
    }

    func activePhotoFolders() -> [ActivePhotoFolderSpec] {
        guard folderPhotosCapabilityListed == true else { return [] }
        return ledger.folders.compactMap { f in
            guard (f.mode == .on || f.mode == .paused), f.sharedPhotoPathActive, f.attention == nil else {
                return nil
            }
            if reader.isPackageDirectory(path: FolderSourceClassify.canonicalPath(f.path), bookmark: f.bookmark) {
                return nil
            }
            let preserved = f.includesSoftwarePackages
                ? []
                : FolderSoftwarePackages.mergePackagePrefixesCI(f.excludedPackagesList + f.silentExcludedPackagesList)
            return ActivePhotoFolderSpec(
                id: f.id,
                path: f.path,
                bookmark: f.bookmark,
                stateEpoch: photoStateEpoch[f.id] ?? 0,
                photoInventoryOwed: f.photoInventoryOwed == true,
                includeSoftwarePackages: f.includesSoftwarePackages,
                photoHistoryOptedIn: f.photoHistoryOptedIn,
                photoAwaitingInitialRange: f.photoAwaitingInitialRange == true,
                photoUncoveredSoftwarePrefixes: f.photoUncoveredSoftwarePrefixList,
                preservedExcludedPackages: preserved
            )
        }
    }

    /// Re-evaluates live folder authorization and settings for one in-flight photo sync pass.
    /// Returns `nil` whenever the folder was paused/turned off/disabled/removed/repointed or its
    /// epoch changed since the pass started.
    func livePhotoPolicy(
        folderID: String,
        expectedEpoch: UInt64,
        paired: Bool,
        ownerPaused: Bool,
        syncPaused: Bool,
        shuttingDown: Bool,
        cloudHoldReason: FolderCloudHoldReason?
    ) -> FolderPhotoLivePolicy? {
        guard folderPhotosCapabilityListed == true,
              paired,
              !shuttingDown,
              (photoStateEpoch[folderID] ?? 0) == expectedEpoch,
              let f = ledger.folders.first(where: { $0.id == folderID }),
              (f.mode == .on || f.mode == .paused),
              f.sharedPhotoPathActive,
              f.attention == nil
        else { return nil }

        let canTransfer = f.mode == .on && !ownerPaused && !syncPaused
        let allowRemote = canTransfer && f.downloadsFromCloudOn && cloudHoldReason == nil
        return FolderPhotoLivePolicy(
            folderID: f.id,
            displayName: f.name,
            interpretation: f.photoInterpretation,
            keepOriginals: f.keepOriginals,
            facet: f.facet,
            isPaused: f.mode == .paused,
            canSyncMetadata: true,
            canTransferPixels: canTransfer,
            allowRemoteCloudFetch: allowRemote,
            configGeneration: photoConfigGen[folderID] ?? 0
        )
    }

    func readPhotoSyncState(folderID: String) -> FolderPhotoSyncState? {
        loadPhotoSyncState(folderID: folderID)
    }

    func readPhotoSyncState(folderID: String, expectedEpoch: UInt64) -> FolderPhotoSyncState? {
        guard (photoStateEpoch[folderID] ?? 0) == expectedEpoch,
              let f = ledger.folders.first(where: { $0.id == folderID }),
              (f.mode == .on || f.mode == .paused),
              f.sharedPhotoPathActive,
              f.attention == nil
        else { return nil }
        let state = loadPhotoSyncState(folderID: folderID)
        // Finding the state lost starts a new epoch.
        return (photoStateEpoch[folderID] ?? 0) == expectedEpoch ? state : nil
    }

    /// Durably commits `state` ONLY if the folder still exists on `expectedEpoch` and remains
    /// opted into the shared photo path. Refuses stale writes so a stopped/deleted folder's
    /// `photos/<folder_id>.json` is never recreated.
    @discardableResult
    func commitPhotoSyncState(
        _ state: FolderPhotoSyncState,
        folderID: String,
        expectedEpoch: UInt64,
        status: PhotoCollectionStatus? = nil,
        uncoveredSoftwarePrefixes: [String]? = nil
    ) -> Bool {
        guard (photoStateEpoch[folderID] ?? 0) == expectedEpoch,
              let idx = ledger.folders.firstIndex(where: { $0.id == folderID }),
              (ledger.folders[idx].mode == .on || ledger.folders[idx].mode == .paused),
              ledger.folders[idx].sharedPhotoPathActive,
              ledger.folders[idx].attention == nil
        else { return false }

        var next = state
        if let status {
            next.hydrateStatus(status)
        }
        guard savePhotoSyncState(next, folderID: folderID) else {
            return false
        }
        photoStates[folderID] = next
        var ledgerDirty = false
        if let status {
            let opted = status.isPhotoHistoryOptedIn
            if ledger.folders[idx].photoHistoryOptedIn != opted {
                ledger.folders[idx].photoHistoryOptedIn = opted
                ledgerDirty = true
            }
            let awaiting: Bool? = (status.substate == "choose" || status.substate == "awaiting_range") ? true : nil
            if ledger.folders[idx].photoAwaitingInitialRange != awaiting {
                ledger.folders[idx].photoAwaitingInitialRange = awaiting
                ledgerDirty = true
            }
        }
        if let uncoveredSoftwarePrefixes {
            let normalized: [String]? = uncoveredSoftwarePrefixes.isEmpty
                ? nil
                : FolderSoftwarePackages.mergePackagePrefixesCI(uncoveredSoftwarePrefixes)
            if ledger.folders[idx].photoUncoveredSoftwarePrefixes != normalized {
                ledger.folders[idx].photoUncoveredSoftwarePrefixes = normalized
                ledgerDirty = true
            }
        }
        if ledgerDirty {
            save()
        }
        return true
    }

    func writePhotoSyncState(
        _ state: FolderPhotoSyncState,
        folderID: String,
        status: PhotoCollectionStatus? = nil
    ) {
        guard let epoch = photoStateEpoch[folderID] ?? (ledger.folders.contains(where: { $0.id == folderID && $0.sharedPhotoPathActive }) ? 0 : nil) else {
            return
        }
        _ = commitPhotoSyncState(state, folderID: folderID, expectedEpoch: epoch, status: status)
    }

    // MARK: - Preview & Confirm

    func setPreviewScanning(id: String) {
        var current = previews[id] ?? FolderPreviewSummary()
        current.scanning = true
        current.scanFailed = false
        previews[id] = current
    }

    /// Walk the folder locally (without hydrating evicted iCloud files) and compute preview counts
    /// plus the estimate payload for `POST /app/devices/ingest/folder/estimate`.
    func computePreview(
        id: String,
        now: Date
    ) async -> (summary: FolderPreviewSummary, estimateItems: [FolderEstimateItem])? {
        guard let initialIdx = ledger.folders.firstIndex(where: { $0.id == id }) else { return nil }
        let walkPath = ledger.folders[initialIdx].path
        let walkBookmark = ledger.folders[initialIdx].bookmark
        let includeSoftware = ledger.folders[initialIdx].includesSoftwarePackages
        let choiceEpoch = softwareChoiceEpoch[id] ?? 0
        var walk = await walkOffActor(
            rootPath: walkPath,
            bookmark: walkBookmark,
            includeSoftwarePackages: includeSoftware
        )
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }),
              ledger.folders[idx].path == walkPath,
              (softwareChoiceEpoch[id] ?? 0) == choiceEpoch else { return nil }
        let tz = timeZone()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        let nowMs = Self.ms(now)
        let cutoffMs = ledger.folders[idx].span.cutoffMilliseconds(now: now, calendar: calendar)

        let isSettingUp = ledger.folders[idx].mode == .settingUp
        if walk.status != .ok {
            if isSettingUp {
                softwarePackagesRechecking.remove(id)
            }
            var failed = FolderPreviewSummary(span: ledger.folders[idx].span, scanFailed: true, scanning: false)
            failed.estimateState = .idle
            previews[id] = failed
            return (failed, [])
        }

        if isSettingUp {
            softwarePackagesRechecking.remove(id)
        }
        let previewExcluded: [String]
        if !includeSoftware {
            let (mergedExcluded, mergedSilent, effectiveRetire) = Self.reconcileExcludedPackages(
                folder: ledger.folders[idx],
                walk: walk
            )
            if !effectiveRetire.isEmpty {
                walk.files.removeAll { FolderSoftwarePackages.pathUnderPrefixesCI($0.relativePath, prefixes: effectiveRetire) }
            }
            if isSettingUp {
                let nextExcluded: [String]? = mergedExcluded.isEmpty ? nil : mergedExcluded
                let nextSilent: [String]? = mergedSilent.isEmpty ? nil : mergedSilent
                if ledger.folders[idx].excludedPackages != nextExcluded
                    || ledger.folders[idx].silentExcludedPackages != nextSilent {
                    ledger.folders[idx].excludedPackages = nextExcluded
                    ledger.folders[idx].silentExcludedPackages = nextSilent
                    save()
                }
            }
            previewExcluded = mergedExcluded
        } else {
            if isSettingUp
                && (ledger.folders[idx].excludedPackages != nil
                    || ledger.folders[idx].silentExcludedPackages != nil) {
                ledger.folders[idx].excludedPackages = nil
                ledger.folders[idx].silentExcludedPackages = nil
                save()
            }
            previewExcluded = []
        }

        let folder = ledger.folders[idx]
        let canonicalRoot = FolderSourceClassify.canonicalPath(folder.path)
        let sharedPhotoPath = folder.sharedPhotoPathActive && folderPhotosCapabilityListed == true
        var summary = FolderPreviewSummary(
            span: folder.span,
            unreadable: walk.unreadableDirs,
            scanFailed: false,
            scanning: false,
            excludedPackages: previewExcluded
        )
        summary.earliestMs = cutoffMs
        summary.latestMs = cutoffMs == nil ? nil : nowMs
        var estimateItems: [FolderEstimateItem] = []

        for file in walk.files {
            if look.isChoiceAtRisk { return nil }
            if let cutoffMs, file.modifiedMs < cutoffMs {
                continue
            }
            if let existing = folder.files[file.relativePath] {
                if existing.deliveredToJournal { continue }
                if existing.cloudEvaluatedUnwanted == true,
                   existing.sizeBytes == file.sizeBytes,
                   existing.modifiedMs == file.modifiedMs {
                    continue
                }
            }

            if file.isPlaceholder {
                let isProvenScreenshot = sharedPhotoPath
                    && supported.isImageExtension(file.fileExtension)
                    && reader.isCloudScreenshotPlaceholder(path: file.absolutePath, rootPath: folder.path, bookmark: folder.bookmark)
                if FolderSourceClassify.couldBeContent(
                    extension: file.fileExtension,
                    sizeBytes: file.sizeBytes,
                    kinds: folder.kinds,
                    supported: supported,
                    sharedPhotoPath: sharedPhotoPath,
                    isProvenScreenshot: isProvenScreenshot
                ) {
                    let bytes = max(0, file.sizeBytes)
                    summary.cloudItems += 1
                    summary.cloudBytes += bytes
                    guard folder.downloadsFromCloudOn else { continue }

                    let expectedKind = FolderSourceClassify.expectedCloudKind(
                        extension: file.fileExtension,
                        sizeBytes: file.sizeBytes,
                        kinds: folder.kinds,
                        supported: supported
                    )
                    summary.totalItems += 1
                    summary.contentItems += 1
                    summary.contentBytes += bytes

                    let clampedMs = min(file.modifiedMs, nowMs)
                    summary.earliestMs = summary.earliestMs.map { min($0, clampedMs) } ?? clampedMs
                    summary.latestMs = summary.latestMs.map { max($0, clampedMs) } ?? clampedMs

                    if estimateItems.count < FolderSourceWireConstants.maxEstimateItems {
                        let stamp = ObsidianStamp(milliseconds: clampedMs, timeZone: tz)
                        let cleanExt = (!file.fileExtension.isEmpty && file.fileExtension.utf8.count <= 64) ? file.fileExtension : nil
                        estimateItems.append(FolderEstimateItem(
                            path: file.relativePath,
                            at: stamp.rfc3339,
                            fileType: cleanExt,
                            kindHint: expectedKind.kindHint,
                            contentHash: nil,
                            hasContent: true
                        ))
                    }
                    continue
                }
            }

            let isImage = supported.isImageExtension(file.fileExtension)
            let isScreenshot: Bool
            if !file.isPlaceholder {
                (isScreenshot, _) = reader.readMetadata(path: file.absolutePath, canonicalRoot: canonicalRoot, isImage: isImage)
            } else {
                isScreenshot = false
            }

            var noteData: Data?
            var contentHash: String?
            if !file.isPlaceholder && file.sizeBytes <= supported.classificationLimit(for: file.fileExtension) {
                if let read = reader.readAndHash(
                    path: file.absolutePath,
                    canonicalRoot: canonicalRoot,
                    expectedDevice: file.device,
                    expectedInode: file.inode,
                    maxInlineBytes: Int(supported.classificationLimit(for: file.fileExtension))
                ) {
                    noteData = read.inlineData
                    contentHash = read.sha256
                }
            }

            let (kind, delivery) = FolderSourceClassify.classifyFile(
                extension: file.fileExtension,
                sizeBytes: file.sizeBytes,
                isScreenshot: isScreenshot,
                noteBytes: noteData,
                kinds: folder.kinds,
                supported: supported,
                sharedPhotoPath: sharedPhotoPath
            )
            if delivery == .ignore { continue }

            summary.totalItems += 1
            if delivery == .content {
                summary.contentItems += 1
                summary.contentBytes += file.sizeBytes
            } else {
                summary.metadataOnlyItems += 1
            }

            let clampedMs = min(file.modifiedMs, nowMs)
            summary.earliestMs = summary.earliestMs.map { min($0, clampedMs) } ?? clampedMs
            summary.latestMs = summary.latestMs.map { max($0, clampedMs) } ?? clampedMs

            if estimateItems.count < FolderSourceWireConstants.maxEstimateItems {
                let stamp = ObsidianStamp(milliseconds: clampedMs, timeZone: tz)
                let hasContent = delivery == .content
                let cleanExt = (!file.fileExtension.isEmpty && file.fileExtension.utf8.count <= 64) ? file.fileExtension : nil
                estimateItems.append(FolderEstimateItem(
                    path: file.relativePath,
                    at: stamp.rfc3339,
                    fileType: cleanExt,
                    kindHint: hasContent ? kind.kindHint : nil,
                    contentHash: hasContent ? contentHash : nil,
                    hasContent: hasContent
                ))
            }
        }

        previews[id] = summary
        return (summary, estimateItems)
    }

    func applyEstimate(id: String, estimate: FolderBackfillEstimate?, state: FolderEstimateState) {
        guard var current = previews[id] else { return }
        current.estimate = estimate
        current.estimateState = state
        previews[id] = current
    }

    /// Confirm setup or "bring in older files" for one folder.
    /// Transitions to `.on`, or leaves a paused folder paused, records baseline for older files, and
    /// enqueues eligible files in span. Does nothing to a folder that is off.
    func confirmFolder(id: String, now: Date) async -> Bool {
        guard let initialIdx = ledger.folders.firstIndex(where: { $0.id == id }) else { return false }
        guard ledger.folders[initialIdx].mode != .off else { return false }
        guard ledger.folders[initialIdx].kinds.anySelected else { return false }
        let mode = ledger.folders[initialIdx].mode
        let widening = ledger.folders[initialIdx].widening
        let rootPath = ledger.folders[initialIdx].path
        let bookmark = ledger.folders[initialIdx].bookmark
        let includeSoftware = ledger.folders[initialIdx].includesSoftwarePackages
        let choiceEpoch = softwareChoiceEpoch[id] ?? 0

        var walk = await walkOffActor(
            rootPath: rootPath,
            bookmark: bookmark,
            includeSoftwarePackages: includeSoftware
        )
        // An Off, a pause, a software-package toggle, or a cancel chosen while listing is the later choice.
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }),
              ledger.folders[idx].path == rootPath,
              ledger.folders[idx].mode == mode,
              ledger.folders[idx].widening == widening,
              (softwareChoiceEpoch[id] ?? 0) == choiceEpoch,
              ledger.folders[idx].kinds.anySelected else { return false }

        let tz = timeZone()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        let nowMs = Self.ms(now)
        let nowStamp = ObsidianStamp(milliseconds: nowMs, timeZone: tz)
        let span = ledger.folders[idx].span
        let cutoffMs = span.cutoffMilliseconds(now: now, calendar: calendar)
        let kinds = ledger.folders[idx].kinds
        let sharedPhotoPath = ledger.folders[idx].sharedPhotoPathActive && folderPhotosCapabilityListed == true
        let holdsPhotos = holdsPhotos(ledger.folders[idx])
        let leavesPhotos = sharedPhotoPath || holdsPhotos
        let canonicalRoot = FolderSourceClassify.canonicalPath(rootPath)

        switch walk.status {
        case .ok:
            break
        case .missing:
            softwarePackagesRechecking.remove(id)
            ledger.folders[idx].attention = .missing
            save()
            return false
        case .accessOff:
            softwarePackagesRechecking.remove(id)
            ledger.folders[idx].attention = .accessOff
            save()
            return false
        case .unreadable:
            softwarePackagesRechecking.remove(id)
            ledger.folders[idx].attention = .unreadable
            save()
            return false
        }

        softwarePackagesRechecking.remove(id)
        let before = ledger.folders[idx]
        ledger.folders[idx].mode = before.mode == .paused || before.pausedBeforeSetup == true ? .paused : .on
        ledger.folders[idx].pausedBeforeSetup = nil
        ledger.folders[idx].returning = true
        ledger.folders[idx].widening = false
        ledger.folders[idx].attention = nil
        ledger.folders[idx].lastCheckedMs = nowMs
        ledger.folders[idx].cantRead = walk.unreadableDirs
        _ = retirePackageParts(idx: idx, packagePrefixes: walk.packagePrefixes)

        let effectiveRetirePackages: [String]
        let confirmRetireReleases: [CloudReleaseTarget]
        if !includeSoftware {
            let (mergedExcluded, mergedSilent, effectiveRetire) = Self.reconcileExcludedPackages(
                folder: ledger.folders[idx],
                walk: walk
            )
            if !effectiveRetire.isEmpty {
                walk.files.removeAll { FolderSoftwarePackages.pathUnderPrefixesCI($0.relativePath, prefixes: effectiveRetire) }
            }
            ledger.folders[idx].excludedPackages = mergedExcluded.isEmpty ? nil : mergedExcluded
            ledger.folders[idx].silentExcludedPackages = mergedSilent.isEmpty ? nil : mergedSilent
            confirmRetireReleases = retireSoftwarePackages(idx: idx, retirePrefixes: effectiveRetire).releases
            effectiveRetirePackages = effectiveRetire
        } else {
            ledger.folders[idx].excludedPackages = nil
            ledger.folders[idx].silentExcludedPackages = nil
            confirmRetireReleases = []
            effectiveRetirePackages = []
        }
        if let cutoffMs {
            if let existing = ledger.folders[idx].spanFromMs {
                ledger.folders[idx].spanFromMs = min(existing, cutoffMs)
            } else {
                ledger.folders[idx].spanFromMs = cutoffMs
            }
        } else {
            ledger.folders[idx].spanFromMs = Int64.min
        }

        // A plain rename doesn't give a new journal the file.
        let waitingPaths = Set(
            ledger.folders[idx].pending
                .filter { $0.verb != .removed && ($0.verb != .renamed || $0.delivery == .content) }
                .map(\.relPath)
        )
        if !ledger.folders[idx].pending.contains(where: \.backfill) && (ledger.folders[idx].cloudWaiting ?? 0) == 0 {
            ledger.folders[idx].backfillDone = 0
        }
        var cloudWaitingCount = 0
        var cloudWaitingBytes: Int64 = 0
        var removeAllPendingPaths: Set<String> = []
        var removeRenamedPendingPaths: Set<String> = []
        var appendedPending: [PendingEvent?] = []
        var appendedIndexByRelPath: [String: Int] = [:]
        for file in walk.files {
            // The choice at risk can be another folder's. This is undone rather than cut short, or older
            // files it hadn't got to would come in later, whatever span was chosen.
            if look.isChoiceAtRisk {
                ledger.folders[idx] = before
                return false
            }
            if waitingPaths.contains(file.relativePath) { continue }
            // A document edit that waits its hour goes as a revision, whatever span is chosen now.
            if let existing = ledger.folders[idx].files[file.relativePath],
               existing.deliveredToJournal || existing.pendingRevisionSaveMs != nil {
                if includeSoftware && existing.isExcludedSoftwarePackage {
                    ledger.folders[idx].files[file.relativePath]?.excludedSoftwarePackage = nil
                }
                continue
            }

            let sight = (before.inventory ?? FolderInventory()).sight(
                file.relativePath, modified: file.modifiedMs, now: nowMs,
                known: before.mode == .settingUp || before.files[file.relativePath] != nil
            )
            if let cutoffMs, file.modifiedMs < cutoffMs {
                // Record as baseline so existing older files aren't ingested unless later edited,
                // and aren't misreported as removed. Never open cloud-only files here.
                var baselineHash: String?
                var baselineText: String?
                if !file.isPlaceholder && supported.noteExtensions.contains(file.fileExtension) && file.sizeBytes <= supported.maxNoteBytes {
                    if let read = reader.readAndHash(
                        path: file.absolutePath,
                        canonicalRoot: canonicalRoot,
                        expectedDevice: file.device,
                        expectedInode: file.inode,
                        maxInlineBytes: Int(supported.maxNoteBytes)
                    ) {
                        baselineHash = read.sha256
                        baselineText = read.inlineData.flatMap(FolderSourceClassify.decodeText)
                    }
                }
                ledger.folders[idx].files[file.relativePath] = TrackedFile(
                    relPath: file.relativePath,
                    device: file.device,
                    inode: file.inode,
                    sizeBytes: file.sizeBytes,
                    modifiedMs: file.modifiedMs,
                    createdMs: file.createdMs,
                    fileExtension: file.fileExtension,
                    kind: .other,
                    delivery: .ignore,
                    contentHash: baselineHash,
                    deliveredToJournal: false,
                    excludedBeforeSpan: true,
                    lastSentHash: nil,
                    lastNoteText: baselineText
                )
                continue
            }

            if file.isPlaceholder {
                let isProvenScreenshot = leavesPhotos
                    && supported.isImageExtension(file.fileExtension)
                    && reader.isCloudScreenshotPlaceholder(path: file.absolutePath, rootPath: rootPath, bookmark: bookmark)
                if FolderSourceClassify.couldBeContent(
                    extension: file.fileExtension,
                    sizeBytes: file.sizeBytes,
                    kinds: kinds,
                    supported: supported,
                    sharedPhotoPath: leavesPhotos,
                    isProvenScreenshot: isProvenScreenshot
                ) {
                    if let existing = ledger.folders[idx].files[file.relativePath] {
                        if existing.cloudEvaluatedUnwanted == true,
                           existing.sizeBytes == file.sizeBytes,
                           existing.modifiedMs == file.modifiedMs {
                            continue
                        }
                        if !existing.deliveredToJournal {
                            ledger.folders[idx].files.removeValue(forKey: file.relativePath)
                        }
                    }
                    cloudWaitingCount += 1
                    cloudWaitingBytes += max(0, file.sizeBytes)
                    continue
                }
            }

            let isImage = supported.isImageExtension(file.fileExtension)
            let isScreenshot: Bool
            let platform: FolderPlatformMetadata?
            if !file.isPlaceholder {
                (isScreenshot, platform) = reader.readMetadata(path: file.absolutePath, canonicalRoot: canonicalRoot, isImage: isImage)
            } else {
                isScreenshot = false
                platform = nil
            }

            var noteData: Data?
            var hash: String?
            let isNoteCandidate = !file.isPlaceholder && file.sizeBytes <= supported.classificationLimit(for: file.fileExtension)
            if isNoteCandidate {
                if let read = reader.readAndHash(
                    path: file.absolutePath,
                    canonicalRoot: canonicalRoot,
                    expectedDevice: file.device,
                    expectedInode: file.inode,
                    maxInlineBytes: Int(supported.classificationLimit(for: file.fileExtension))
                ) {
                    noteData = read.inlineData
                    hash = read.sha256
                } else {
                    ledger.folders[idx].cantRead += 1
                    continue
                }
            }

            let (kind, delivery) = FolderSourceClassify.classifyFile(
                extension: file.fileExtension,
                sizeBytes: file.sizeBytes,
                isScreenshot: isScreenshot,
                noteBytes: noteData,
                kinds: kinds,
                supported: supported,
                sharedPhotoPath: sharedPhotoPath
            )
            if delivery == .ignore { continue }
            // Left unread and out of the list, so the look after the journal's answer finds it new.
            if holdsPhotos && kind == .photos {
                ledger.folders[idx].files[file.relativePath] = nil
                removeRenamedPendingPaths.insert(file.relativePath)
                continue
            }
            if delivery != .content, isImage, isUnopened(file, isScreenshot: isScreenshot, canonicalRoot: canonicalRoot) {
                ledger.folders[idx].cantRead += 1
                continue
            }

            if delivery == .content && hash == nil && !file.isPlaceholder {
                if let read = reader.readAndHash(
                    path: file.absolutePath,
                    canonicalRoot: canonicalRoot,
                    expectedDevice: file.device,
                    expectedInode: file.inode,
                    maxInlineBytes: nil
                ) {
                    hash = read.sha256
                } else {
                    ledger.folders[idx].cantRead += 1
                    continue
                }
            }

            let noteText: String? = (kind == .notes && delivery == .content)
                ? noteData.flatMap(FolderSourceClassify.decodeText)
                : nil

            let leftMs = kind == .notes ? ledger.folders[idx].leftNames?[file.relativePath] : nil
            let evMs = Self.changeMs(sight.atMs, sent: leftMs, waiting: nil, nowMs: nowMs)
            let evStamp = ObsidianStamp(milliseconds: evMs, timeZone: tz)
            guard evStamp.isRepresentable else { continue }
            let win = evStamp.window
            let winEndMs = Self.windowEndMilliseconds(stamp: evStamp)
            let isBackfill = winEndMs <= nowMs
            let createdRFC = file.createdMs.flatMap { ms -> String? in
                let s = ObsidianStamp(milliseconds: ms, timeZone: tz)
                return s.isRepresentable ? s.rfc3339 : nil
            }
            let modifiedRFC: String? = {
                let s = ObsidianStamp(milliseconds: file.modifiedMs, timeZone: tz)
                return s.isRepresentable ? s.rfc3339 : nil
            }()

            let evID = Self.eventID(folderID: id, relPath: file.relativePath, verb: .added, ms: evMs)
            removeAllPendingPaths.insert(file.relativePath)
            if let prior = appendedIndexByRelPath[file.relativePath] {
                appendedPending[prior] = nil
            }
            appendedIndexByRelPath[file.relativePath] = appendedPending.count
            appendedPending.append(PendingEvent(
                id: evID,
                relPath: file.relativePath,
                previousPath: nil,
                verb: .added,
                alreadyThere: sight.alreadyThere,
                kind: kind,
                delivery: delivery,
                eventMs: evMs,
                observedMs: nowMs,
                atRFC3339: evStamp.rfc3339,
                observedRFC3339: nowStamp.rfc3339,
                createdRFC3339: createdRFC,
                modifiedRFC3339: modifiedRFC,
                fileExtension: file.fileExtension.isEmpty ? nil : file.fileExtension,
                sizeBytes: file.sizeBytes,
                window: win,
                windowEndMs: winEndMs,
                contentHash: delivery == .content ? hash : nil,
                inlineNoteText: noteText,
                platform: platform,
                isRevision: false,
                backfill: isBackfill,
                retryAtMs: nil,
                tries: 0
            ))
            ledger.folders[idx].files[file.relativePath] = TrackedFile(
                relPath: file.relativePath,
                device: file.device,
                inode: file.inode,
                sizeBytes: file.sizeBytes,
                modifiedMs: file.modifiedMs,
                createdMs: file.createdMs,
                fileExtension: file.fileExtension,
                kind: kind,
                delivery: delivery,
                contentHash: hash,
                deliveredToJournal: false,
                excludedBeforeSpan: false,
                lastSentHash: nil,
                lastNoteText: nil
            )
        }

        if !removeAllPendingPaths.isEmpty || !removeRenamedPendingPaths.isEmpty {
            ledger.folders[idx].pending.removeAll { ev in
                removeAllPendingPaths.contains(ev.relPath)
                    || (ev.verb == .renamed && removeRenamedPendingPaths.contains(ev.relPath))
            }
        }
        if !appendedPending.isEmpty {
            ledger.folders[idx].pending.append(contentsOf: appendedPending.compactMap { $0 })
        }

        let walkedPaths = Set(walk.files.map(\.relativePath))
        var confirmDeferred = walk.deferredPaths
            .union(walk.skippedPaths)
            .union(walk.unreachablePrefixes)
            .union(walk.packagePrefixes)
        var confirmClearableSpan: [String] = []
        if !includeSoftware {
            confirmDeferred.formUnion(effectiveRetirePackages)
        } else {
            let spanPrefixes = ledger.folders[idx].softwareSpanPrefixSet
            var keptSpan: Set<String> = []
            for prefix in spanPrefixes {
                let blocked = walk.unreachablePrefixes.contains { FolderSoftwarePackages.prefixesOverlapCI(prefix, $0) }
                if blocked {
                    keptSpan.insert(prefix)
                } else {
                    confirmClearableSpan.append(prefix)
                }
            }
            confirmDeferred.formUnion(keptSpan)
        }

        var nextConfirmInventory = (before.inventory ?? FolderInventory()).recording(
            walkedPaths,
            deferred: confirmDeferred,
            files: ledger.folders[idx].files,
            now: nowMs,
            complete: walk.complete
        )
        if includeSoftware && !confirmClearableSpan.isEmpty {
            let dropKeys = ledger.folders[idx].files.compactMap { key, tracked -> String? in
                guard tracked.isExcludedSoftwarePackage,
                      !walkedPaths.contains(key),
                      !walk.deferredPaths.contains(key),
                      FolderSoftwarePackages.pathUnderPrefixesCI(key, prefixes: confirmClearableSpan)
                else { return nil }
                return key
            }
            for key in dropKeys {
                ledger.folders[idx].files.removeValue(forKey: key)
            }
            for key in Array(ledger.folders[idx].files.keys)
            where ledger.folders[idx].files[key]?.isExcludedSoftwarePackage == true
                && walk.deferredPaths.contains(key)
                && FolderSoftwarePackages.pathUnderPrefixesCI(key, prefixes: confirmClearableSpan) {
                ledger.folders[idx].files[key]?.excludedSoftwarePackage = nil
            }
            var remainingSpan = ledger.folders[idx].softwareSpanPrefixSet
            for prefix in confirmClearableSpan {
                remainingSpan.remove(prefix)
                nextConfirmInventory.coverPrefix(prefix)
            }
            ledger.folders[idx].softwareSpanPrefixes = remainingSpan.isEmpty ? nil : remainingSpan.sorted()
        }
        if includeSoftware && walk.complete {
            let staleRetired = ledger.folders[idx].files.compactMap { key, tracked -> String? in
                guard tracked.isExcludedSoftwarePackage,
                      !walkedPaths.contains(key),
                      !walk.deferredPaths.contains(key),
                      !walk.unreachablePrefixes.contains(where: { FolderSoftwarePackages.pathInPrefixCI(key, prefix: $0) })
                else { return nil }
                return key
            }
            for key in staleRetired {
                ledger.folders[idx].files.removeValue(forKey: key)
            }
        }
        ledger.folders[idx].inventory = nextConfirmInventory
        ledger.folders[idx].cloudWaiting = cloudWaitingCount > 0 ? cloudWaitingCount : nil
        ledger.folders[idx].cloudWaitingBytes = cloudWaitingBytes > 0 ? cloudWaitingBytes : nil
        if ledger.folders[idx].photoPathOptedIn, photoStates[id] == nil, case .missing = savedPhotoState(folderID: id) {
            var state = Self.newPhotoState()
            state.prepareNewFolderSetup()
            photoStates[id] = state
            savePhotoChoice(state, folderID: id)
        }
        previews[id] = nil
        saveChoice()
        scheduleCloudReleases(confirmRetireReleases)
        return true
    }

    // MARK: - Periodic scan (runs for both `on` AND `paused` folders so pause never skips)

    @discardableResult
    func scanAll(now: Date, cloudSkipPaths: [String: Set<String>] = [:]) async -> ScanOutcome {
        let nowMs = Self.ms(now)
        let targets: [(id: String, path: String, bookmark: Data?, includeSoftware: Bool, choiceEpoch: UInt64)] = ledger.folders.compactMap { f in
            guard f.mode == .on || f.mode == .paused || f.hasCarriedRevision else { return nil }
            return (f.id, f.path, f.bookmark, f.includesSoftwarePackages, softwareChoiceEpoch[f.id] ?? 0)
        }
        var dirty = false
        var allFetchTargets: [CloudFetchTarget] = []
        var allImmediateReleases: [CloudReleaseTarget] = []
        var allFailedArrivals: [String: [String]] = [:]
        for target in targets {
            let photoEpoch = photoStateEpoch[target.id]
            let held = photoStates[target.id]?.preOptInExcluded
            let walk = await walkOffActor(
                rootPath: target.path,
                bookmark: target.bookmark,
                includeSoftwarePackages: target.includeSoftware
            )
            guard let idx = ledger.folders.firstIndex(where: { $0.id == target.id }),
                  ledger.folders[idx].path == target.path,
                  (softwareChoiceEpoch[target.id] ?? 0) == target.choiceEpoch,
                  target.id != uploadingFolderID else {
                continue
            }
            if ledger.folders[idx].hasCarriedRevision {
                // Nothing newly found goes before setup is confirmed, but an edit confirmed earlier can.
                guard walk.status == .ok else { continue }
                let files = Dictionary(walk.files.map { ($0.relativePath, $0) }, uniquingKeysWith: { $1 })
                let due = queueDueRevisions(idx: idx, files: files, nowMs: nowMs)
                if due.changed { dirty = true }
                allImmediateReleases.append(contentsOf: due.releases)
                continue
            }
            guard ledger.folders[idx].mode == .on || ledger.folders[idx].mode == .paused else { continue }
            let skip = cloudSkipPaths[target.id] ?? []
            let result = scanOne(
                idx: idx, walk: walk, now: now, nowMs: nowMs, cloudSkipPaths: skip,
                isPhotoChoiceCurrent: photoStateEpoch[target.id] == photoEpoch && photoStates[target.id]?.preOptInExcluded == held
            )
            if result.changed { dirty = true }
            allFetchTargets.append(contentsOf: result.fetchTargets)
            allImmediateReleases.append(contentsOf: result.immediateReleases)
            if !result.failedArrivals.isEmpty {
                allFailedArrivals[target.id] = result.failedArrivals
            }
        }
        if dirty { save() }
        scheduleCloudReleases(allImmediateReleases)
        return ScanOutcome(fetchTargets: allFetchTargets, failedCloudArrivals: allFailedArrivals)
    }

    @discardableResult
    func scanFolder(id: String, now: Date, cloudSkipPaths: Set<String> = []) async -> ScanOutcome {
        guard let initialIdx = ledger.folders.firstIndex(where: { $0.id == id }) else { return ScanOutcome() }
        let initialMode = ledger.folders[initialIdx].mode
        guard initialMode == .on || initialMode == .paused else { return ScanOutcome() }
        let targetPath = ledger.folders[initialIdx].path
        let targetBookmark = ledger.folders[initialIdx].bookmark
        let includeSoftware = ledger.folders[initialIdx].includesSoftwarePackages
        let choiceEpoch = softwareChoiceEpoch[id] ?? 0
        let photoEpoch = photoStateEpoch[id]
        let held = photoStates[id]?.preOptInExcluded
        let walk = await walkOffActor(
            rootPath: targetPath,
            bookmark: targetBookmark,
            includeSoftwarePackages: includeSoftware
        )
        guard let idx = ledger.folders.firstIndex(where: { $0.id == id }),
              ledger.folders[idx].path == targetPath,
              (softwareChoiceEpoch[id] ?? 0) == choiceEpoch,
              id != uploadingFolderID,
              ledger.folders[idx].mode == .on || ledger.folders[idx].mode == .paused else {
            return ScanOutcome()
        }
        let nowMs = Self.ms(now)
        let result = scanOne(
            idx: idx, walk: walk, now: now, nowMs: nowMs, cloudSkipPaths: cloudSkipPaths,
            isPhotoChoiceCurrent: photoStateEpoch[id] == photoEpoch && photoStates[id]?.preOptInExcluded == held
        )
        if result.changed { save() }
        scheduleCloudReleases(result.immediateReleases)
        var failed: [String: [String]] = [:]
        if !result.failedArrivals.isEmpty {
            failed[id] = result.failedArrivals
        }
        return ScanOutcome(fetchTargets: result.fetchTargets, failedCloudArrivals: failed)
    }

    @discardableResult
    private func retirePackageParts(idx: Int, packagePrefixes: [String]) -> Bool {
        guard !packagePrefixes.isEmpty else { return false }
        let retireAll = packagePrefixes.contains("")
        let prefixes = packagePrefixes.filter { !$0.isEmpty }.map { $0 + "/" }
        let matches: (String) -> Bool = { rel in
            retireAll || prefixes.contains { rel.hasPrefix($0) }
        }
        let matchingKeys = ledger.folders[idx].files.keys.filter(matches)
        var removedAny = false
        for key in matchingKeys {
            ledger.folders[idx].files.removeValue(forKey: key)
            removedAny = true
        }
        let beforePending = ledger.folders[idx].pending.count
        ledger.folders[idx].pending.removeAll { matches($0.relPath) }
        if ledger.folders[idx].pending.count != beforePending {
            removedAny = true
        }
        if var requested = ledger.folders[idx].cloudRequested {
            let beforeReq = requested.count
            requested.removeAll(where: matches)
            if requested.count != beforeReq {
                ledger.folders[idx].cloudRequested = requested.isEmpty ? nil : requested
                removedAny = true
            }
        }
        if retireAll {
            if ledger.folders[idx].cloudWaiting != nil || ledger.folders[idx].cloudWaitingBytes != nil || ledger.folders[idx].backfillDone != 0 {
                ledger.folders[idx].cloudWaiting = nil
                ledger.folders[idx].cloudWaitingBytes = nil
                ledger.folders[idx].backfillDone = 0
                removedAny = true
            }
        }
        return removedAny
    }

    private static func reconcileExcludedPackages(
        folder: FolderRecord,
        walk: FolderWalkResult
    ) -> (excluded: [String], silent: [String], retire: [String]) {
        let blocked = walk.unreachablePrefixes
        let keptExcluded = folder.excludedPackagesList.filter { prefix in
            blocked.contains { FolderSoftwarePackages.prefixesOverlapCI(prefix, $0) }
        }
        let keptSilent = folder.silentExcludedPackagesList.filter { prefix in
            blocked.contains { FolderSoftwarePackages.prefixesOverlapCI(prefix, $0) }
        }
        let mergedExcluded = FolderSoftwarePackages.mergePackagePrefixesCI(walk.excludedPackages + keptExcluded)
        let mergedSilent = FolderSoftwarePackages.mergePackagePrefixesCI(walk.silentExcludedPackages + keptSilent)
            .filter { !FolderSoftwarePackages.pathUnderPrefixesCI($0, prefixes: mergedExcluded) }
        let retire = FolderSoftwarePackages.mergePackagePrefixesCI(mergedExcluded + mergedSilent)
        return (mergedExcluded, mergedSilent, retire)
    }

    @discardableResult
    private func retireSoftwarePackages(
        idx: Int,
        retirePrefixes: [String]
    ) -> (changed: Bool, releases: [CloudReleaseTarget]) {
        guard !retirePrefixes.isEmpty else { return (false, []) }
        let folderID = ledger.folders[idx].id
        let rootPath = ledger.folders[idx].path
        let bookmark = ledger.folders[idx].bookmark
        let matches: (String) -> Bool = { rel in
            FolderSoftwarePackages.pathUnderPrefixesCI(rel, prefixes: retirePrefixes)
        }
        var changed = false
        var releases: [CloudReleaseTarget] = []

        let beforePending = ledger.folders[idx].pending.count
        ledger.folders[idx].pending.removeAll { matches($0.relPath) }
        if ledger.folders[idx].pending.count != beforePending {
            changed = true
        }

        for key in Array(ledger.folders[idx].files.keys) where matches(key) {
            guard var tracked = ledger.folders[idx].files[key] else { continue }
            if tracked.fetchedFromCloud == true {
                releases.append(CloudReleaseTarget(
                    rootPath: rootPath,
                    bookmark: bookmark,
                    absPath: (rootPath as NSString).appendingPathComponent(key),
                    sizeBytes: tracked.sizeBytes,
                    modifiedMs: tracked.modifiedMs
                ))
            }
            if !tracked.deliveredToJournal {
                ledger.folders[idx].files.removeValue(forKey: key)
                changed = true
            } else {
                let wasMarked = tracked.isExcludedSoftwarePackage
                    && tracked.pendingRevisionSaveMs == nil
                    && tracked.pendingRevisionHash == nil
                    && tracked.fetchedFromCloud == nil
                    && tracked.cloudEvaluatedUnwanted == nil
                    && tracked.refusedContentHash == nil
                    && tracked.refusedInvalid == nil
                if !wasMarked {
                    tracked.excludedSoftwarePackage = true
                    tracked.pendingRevisionSaveMs = nil
                    tracked.pendingRevisionHash = nil
                    tracked.fetchedFromCloud = nil
                    tracked.cloudEvaluatedUnwanted = nil
                    tracked.refusedContentHash = nil
                    tracked.refusedInvalid = nil
                    ledger.folders[idx].files[key] = tracked
                    changed = true
                }
            }
        }

        if var requested = ledger.folders[idx].cloudRequested {
            let beforeReq = requested.count
            requested.removeAll(where: matches)
            if requested.count != beforeReq {
                ledger.folders[idx].cloudRequested = requested.isEmpty ? nil : requested
                changed = true
            }
        }
        if var retrySet = filesToReadAgain[folderID] {
            let before = retrySet.count
            retrySet = retrySet.filter { !matches($0) }
            if retrySet.count != before {
                filesToReadAgain[folderID] = retrySet
            }
        }
        return (changed, releases)
    }

    private func scanOne(
        idx: Int,
        walk initialWalk: FolderWalkResult,
        now: Date,
        nowMs: Int64,
        cloudSkipPaths: Set<String>,
        isPhotoChoiceCurrent: Bool
    ) -> (changed: Bool, fetchTargets: [CloudFetchTarget], immediateReleases: [CloudReleaseTarget], failedArrivals: [String]) {
        var walk = initialWalk
        let tz = timeZone()
        let nowStamp = ObsidianStamp(milliseconds: nowMs, timeZone: tz)
        let folderID = ledger.folders[idx].id
        let rootPath = ledger.folders[idx].path
        let bookmark = ledger.folders[idx].bookmark
        let kinds = ledger.folders[idx].kinds
        let sharedPhotoPath = ledger.folders[idx].sharedPhotoPathActive && folderPhotosCapabilityListed == true
        let holdsPhotos = holdsPhotos(ledger.folders[idx])
        let leavesPhotos = sharedPhotoPath || holdsPhotos
        let canonicalRoot = FolderSourceClassify.canonicalPath(rootPath)

        ledger.folders[idx].lastCheckedMs = nowMs

        switch walk.status {
        case .ok:
            if ledger.folders[idx].attention != nil {
                ledger.folders[idx].attention = nil
            }
            ledger.folders[idx].cantRead = walk.unreadableDirs
            softwarePackagesRechecking.remove(folderID)
        case .missing:
            softwarePackagesRechecking.remove(folderID)
            let changed = ledger.folders[idx].attention != .missing
            ledger.folders[idx].attention = .missing
            return (changed, [], [], [])
        case .accessOff:
            softwarePackagesRechecking.remove(folderID)
            let changed = ledger.folders[idx].attention != .accessOff
            ledger.folders[idx].attention = .accessOff
            return (changed, [], [], [])
        case .unreadable:
            softwarePackagesRechecking.remove(folderID)
            let changed = ledger.folders[idx].attention != .unreadable
            ledger.folders[idx].attention = .unreadable
            return (changed, [], [], [])
        }

        var changed = retirePackageParts(idx: idx, packagePrefixes: walk.packagePrefixes)
        let includeSoftware = ledger.folders[idx].includesSoftwarePackages
        let effectiveRetirePackages: [String]
        var immediateReleases: [CloudReleaseTarget] = []
        if !includeSoftware {
            let (mergedExcluded, mergedSilent, retire) = Self.reconcileExcludedPackages(
                folder: ledger.folders[idx],
                walk: walk
            )
            if !retire.isEmpty {
                walk.files.removeAll { FolderSoftwarePackages.pathUnderPrefixesCI($0.relativePath, prefixes: retire) }
            }
            let nextExcluded: [String]? = mergedExcluded.isEmpty ? nil : mergedExcluded
            let nextSilent: [String]? = mergedSilent.isEmpty ? nil : mergedSilent
            if ledger.folders[idx].excludedPackages != nextExcluded
                || ledger.folders[idx].silentExcludedPackages != nextSilent {
                ledger.folders[idx].excludedPackages = nextExcluded
                ledger.folders[idx].silentExcludedPackages = nextSilent
                changed = true
            }
            let retired = retireSoftwarePackages(idx: idx, retirePrefixes: retire)
            if retired.changed {
                changed = true
            }
            immediateReleases.append(contentsOf: retired.releases)
            effectiveRetirePackages = retire
        } else {
            if ledger.folders[idx].excludedPackages != nil || ledger.folders[idx].silentExcludedPackages != nil {
                ledger.folders[idx].excludedPackages = nil
                ledger.folders[idx].silentExcludedPackages = nil
                changed = true
            }
            effectiveRetirePackages = []
        }
        let spanPrefixes = includeSoftware ? ledger.folders[idx].softwareSpanPrefixSet : []
        if keepOlderPhotosOut(idx: idx, walk: walk, isCurrent: isPhotoChoiceCurrent) { changed = true }
        // Earlier versions left a renamed note's waiting changes under a name it no longer has, where
        // they can never go. A note's changes go in order now, so they would hold every later one.
        do {
            let files = ledger.folders[idx].files
            func isLeftBehind(_ ev: PendingEvent) -> Bool { ev.kind == .notes && ev.verb != .removed && files[ev.relPath] == nil }
            let left = ledger.folders[idx].pending.filter(isLeftBehind)
            if !left.isEmpty {
                ledger.folders[idx].pending.removeAll(where: isLeftBehind)
                changed = true
            }
            // Text among them can be the only copy of the note's last edit, which goes where the note is now.
            for var text in left where text.inlineNoteText != nil {
                let pending = ledger.folders[idx].pending
                guard let hash = text.contentHash, let note = files.values.filter({ file in
                    file.kind == .notes && file.contentHash == hash && file.lastSentHash != hash
                        && !pending.contains { $0.relPath == file.relPath && $0.inlineNoteText != nil }
                }).min(by: { $0.relPath < $1.relPath }) else { continue }
                text.relPath = note.relPath
                queueNote(text, afterTried: text.tries > 0, idx: idx, nowMs: nowMs)
            }
        }
        // They also gave a note put back with its old time that time, even with its removal still
        // waiting. It goes after the removal now, so it needs a later time, but not one that would put
        // it after its own later edits.
        var lastMs: [String: Int64] = [:]
        for at in ledger.folders[idx].pending.indices {
            let ev = ledger.folders[idx].pending[at]
            if ev.verb == .removed {
                lastMs[ev.relPath] = ev.eventMs
            } else if ev.verb != .renamed, ev.inlineNoteText != nil, let before = lastMs[ev.relPath] {
                if ev.eventMs <= before {
                    ledger.folders[idx].pending[at].setTime(before + 1, folderID: folderID, timeZone: tz)
                    changed = true
                }
                lastMs[ev.relPath] = max(ev.eventMs, before + 1)
            }
        }
        let previouslyRequested = Set(ledger.folders[idx].cloudRequested ?? [])
        var stillUnsettledRequested: Set<String> = []
        var arrivedFromCloud: Set<String> = []
        var readFailedArrivals: Set<String> = []

        let inventory = ledger.folders[idx].inventory ?? FolderInventory()
        var settling: [String: FolderInventory.Sight] = [:]
        var seenPaths: Set<String> = []
        var walkByRelPath: [String: FolderScannedFile] = [:]
        var cloudCandidates: [FolderScannedFile] = []
        var newCandidates: [FolderScannedFile] = []
        var modifiedCandidates: [FolderScannedFile] = []
        var unsettledNew: [FolderScannedFile] = []
        var unsettledPaths: Set<String> = []
        var yieldedEarly = false
        var photosWaiting = 0

        for file in walk.files {
            seenPaths.insert(file.relativePath)
            walkByRelPath[file.relativePath] = file

            if file.isPlaceholder {
                // File is no longer materialized locally (e.g. Optimize Mac Storage or Finder removed download);
                // clear `fetchedFromCloud` so it cannot pin the unreleased cloud download headroom.
                if ledger.folders[idx].files[file.relativePath]?.fetchedFromCloud == true {
                    ledger.folders[idx].files[file.relativePath]?.fetchedFromCloud = nil
                    changed = true
                }
                if includeSoftware,
                   ledger.folders[idx].files[file.relativePath]?.isExcludedSoftwarePackage == true {
                    ledger.folders[idx].files[file.relativePath]?.excludedSoftwarePackage = nil
                    changed = true
                }
                // Pre-span cloud placeholders newly uncovered under `softwareSpanPrefixes` must be
                // recorded as `excludedBeforeSpan` without opening them, matching `confirmFolder`,
                // so later hydration never bypasses `spanFromMs` once the prefix clears.
                if ledger.folders[idx].files[file.relativePath] == nil,
                   !spanPrefixes.isEmpty,
                   FolderSoftwarePackages.pathUnderPrefixesCI(file.relativePath, prefixes: spanPrefixes),
                   let spanFrom = ledger.folders[idx].spanFromMs,
                   file.modifiedMs < spanFrom {
                    ledger.folders[idx].files[file.relativePath] = TrackedFile(
                        relPath: file.relativePath,
                        device: file.device,
                        inode: file.inode,
                        sizeBytes: file.sizeBytes,
                        modifiedMs: file.modifiedMs,
                        createdMs: file.createdMs,
                        fileExtension: file.fileExtension,
                        kind: .other,
                        delivery: .ignore,
                        contentHash: nil,
                        deliveredToJournal: false,
                        excludedBeforeSpan: true
                    )
                    changed = true
                    continue
                }
                let isProvenScreenshot = leavesPhotos
                    && supported.isImageExtension(file.fileExtension)
                    && reader.isCloudScreenshotPlaceholder(path: file.absolutePath, rootPath: rootPath, bookmark: bookmark)
                if FolderSourceClassify.couldBeContent(
                    extension: file.fileExtension,
                    sizeBytes: file.sizeBytes,
                    kinds: kinds,
                    supported: supported,
                    sharedPhotoPath: leavesPhotos,
                    isProvenScreenshot: isProvenScreenshot
                ) {
                    cloudCandidates.append(file)
                    continue
                }
            }

            // Wait for freshly written files to settle before reading or hashing.
            // Future-dated timestamps (clock skew) are clamped to `nowMs` when queued and must not
            // stall forever or pin `stillUnsettledRequested`.
            var isWaiting = false
            if file.modifiedMs <= nowMs {
                let modDate = Date(timeIntervalSince1970: Double(file.modifiedMs) / 1000.0)
                isWaiting = !FolderSyncFiles.hasSettled(modified: modDate, now: now, delay: FolderSourceWireConstants.settleDelaySeconds)
            }
            if isWaiting && !(holdsPhotos && supported.isImageExtension(file.fileExtension)) && ledger.folders[idx].files[file.relativePath] == nil && !file.isPlaceholder {
                settling[file.relativePath] = inventory.sight(file.relativePath, modified: file.modifiedMs, now: nowMs)
            }
            // So does a new or changed photo until the journal says how it may go.
            if !isWaiting, holdsPhotos, supported.isImageExtension(file.fileExtension) {
                let known = ledger.folders[idx].files[file.relativePath]
                let isChanged = known?.sizeBytes != file.sizeBytes || known?.modifiedMs != file.modifiedMs
                if isChanged || previouslyRequested.contains(file.relativePath),
                   file.isPlaceholder || !reader.readMetadata(path: file.absolutePath, canonicalRoot: canonicalRoot, isImage: true).isScreenshot {
                    isWaiting = true
                    photosWaiting += 1
                }
            }
            if isWaiting {
                unsettledPaths.insert(file.relativePath)
                if !file.isPlaceholder && previouslyRequested.contains(file.relativePath) {
                    stillUnsettledRequested.insert(file.relativePath)
                }
                if ledger.folders[idx].files[file.relativePath] == nil { unsettledNew.append(file) }
                continue
            }

            if !file.isPlaceholder && previouslyRequested.contains(file.relativePath) {
                arrivedFromCloud.insert(file.relativePath)
            }

            if let tracked = ledger.folders[idx].files[file.relativePath] {
                if includeSoftware && tracked.isExcludedSoftwarePackage {
                    ledger.folders[idx].files[file.relativePath]?.excludedSoftwarePackage = nil
                    changed = true
                }
                if tracked.sizeBytes != file.sizeBytes || tracked.modifiedMs != file.modifiedMs
                    || (readsAgain(file.relativePath, idx: idx)
                        && !(holdsPhotos && supported.isImageExtension(file.fileExtension))) {
                    modifiedCandidates.append(file)
                } else if arrivedFromCloud.contains(file.relativePath),
                          !tracked.deliveredToJournal,
                          !tracked.excludedBeforeSpan,
                          tracked.cloudEvaluatedUnwanted != true,
                          !ledger.folders[idx].pending.contains(where: { $0.relPath == file.relativePath }) {
                    modifiedCandidates.append(file)
                }
            } else {
                newCandidates.append(file)
            }
        }

        photosWaitingForAnswer[folderID] = photosWaiting

        struct DeviceInode: Hashable {
            let device: UInt64
            let inode: UInt64
        }
        struct SizeHashKey: Hashable {
            let size: Int64
            let hash: String
        }

        // Only a complete walk may treat disappeared paths as renames or removals, and
        // evicted iCloud files / stubs / partial downloads / unreachable dirs / retired software
        // packages are protected.
        let disappearedPaths: [String]
        if walk.complete {
            let reclaimable = ledger.folders[idx].files.compactMap { rel, tracked -> String? in
                guard tracked.isExcludedSoftwarePackage else { return nil }
                if seenPaths.contains(rel) { return nil }
                if FolderSoftwarePackages.pathUnderPrefixesCI(rel, prefixes: effectiveRetirePackages) { return nil }
                if FolderSoftwarePackages.pathUnderPrefixesCI(rel, prefixes: spanPrefixes) { return nil }
                if walk.deferredPaths.contains(rel) { return nil }
                if walk.unreachablePrefixes.contains(where: { FolderSoftwarePackages.pathInPrefixCI(rel, prefix: $0) }) { return nil }
                return rel
            }
            for rel in reclaimable {
                ledger.folders[idx].files.removeValue(forKey: rel)
                changed = true
            }
            var unsettledDevInodes: Set<DeviceInode> = []
            unsettledDevInodes.reserveCapacity(unsettledNew.count)
            for file in unsettledNew where file.inode != 0 {
                unsettledDevInodes.insert(DeviceInode(device: file.device, inode: file.inode))
            }
            disappearedPaths = ledger.folders[idx].files.keys
                .filter { rel in
                    if seenPaths.contains(rel) { return false }
                    if ledger.folders[idx].files[rel]?.isExcludedSoftwarePackage == true { return false }
                    if FolderSoftwarePackages.pathUnderPrefixesCI(rel, prefixes: effectiveRetirePackages) { return false }
                    if walk.deferredPaths.contains(rel) { return false }
                    if walk.unreachablePrefixes.contains(where: { FolderSoftwarePackages.pathInPrefixCI(rel, prefix: $0) }) { return false }
                    // Renamed, and still being written or a photo that waits: a later look can tell what became of it.
                    if let old = ledger.folders[idx].files[rel],
                       old.inode != 0,
                       unsettledDevInodes.contains(DeviceInode(device: old.device, inode: old.inode)) {
                        return false
                    }
                    return true
                }
                .sorted()
        } else {
            disappearedPaths = []
        }

        // 1. Match renames first: same (device, inode), or same (sizeBytes, sha256).
        // 2. Delete-before-send & `removed` events (only when walk.complete == true).
        var remainingNew: [FolderScannedFile] = []
        if disappearedPaths.isEmpty {
            remainingNew = newCandidates
        } else {
            var matchedDisappeared: Set<String> = []
            var disappearedByDevInode: [DeviceInode: [String]] = [:]
            var devInodeCursor: [DeviceInode: Int] = [:]
            var disappearedBySizeHash: [SizeHashKey: [String]] = [:]
            var sizeHashCursor: [SizeHashKey: Int] = [:]
            var disappearedHashSizes: Set<Int64> = []
            for oldRel in disappearedPaths {
                guard let old = ledger.folders[idx].files[oldRel] else { continue }
                if old.inode != 0 {
                    disappearedByDevInode[DeviceInode(device: old.device, inode: old.inode), default: []].append(oldRel)
                }
                if let hash = old.contentHash {
                    disappearedBySizeHash[SizeHashKey(size: old.sizeBytes, hash: hash), default: []].append(oldRel)
                    disappearedHashSizes.insert(old.sizeBytes)
                }
            }

            func nextUnmatched<K: Hashable>(
                in buckets: [K: [String]],
                cursors: inout [K: Int],
                key: K
            ) -> String? {
                guard let list = buckets[key] else { return nil }
                var cursor = cursors[key] ?? 0
                while cursor < list.count {
                    let rel = list[cursor]
                    cursor += 1
                    if !matchedDisappeared.contains(rel) {
                        cursors[key] = cursor
                        return rel
                    }
                }
                cursors[key] = cursor
                return nil
            }

            // Take exclusive ownership of `pending` across Steps 1 and 2 via `PendingIndex` so
            // bulk renames and bulk removals touch only the events for each affected path.
            var pendingIndex = FolderPendingIndex(ledger.folders[idx].pending)
            ledger.folders[idx].pending = []
            defer { ledger.folders[idx].pending = pendingIndex.compact() }

            for cand in newCandidates {
                var matchedOld: String?
                var isEdited = false
                // Inode match
                if cand.inode != 0,
                   let oldRel = nextUnmatched(
                    in: disappearedByDevInode,
                    cursors: &devInodeCursor,
                    key: DeviceInode(device: cand.device, inode: cand.inode)
                   ),
                   let old = ledger.folders[idx].files[oldRel] {
                    matchedOld = oldRel
                    let oldReadsAgain = filesToReadAgain[folderID]?.contains(oldRel) == true
                        && pendingIndex.readsAgain(path: oldRel)
                    isEdited = old.sizeBytes != cand.sizeBytes || old.modifiedMs != cand.modifiedMs
                        || oldReadsAgain
                }
                // Content hash fallback match (local files only; never open cloud-only placeholders
                // or read still image bytes when the shared photo path owns photo reads).
                let allowHashRenameFallback = !(sharedPhotoPath && supported.isImageExtension(cand.fileExtension))
                if matchedOld == nil && allowHashRenameFallback && !cand.isPlaceholder && disappearedHashSizes.contains(cand.sizeBytes) {
                    if let read = reader.readAndHash(
                        path: cand.absolutePath,
                        canonicalRoot: canonicalRoot,
                        expectedDevice: cand.device,
                        expectedInode: cand.inode,
                        maxInlineBytes: nil
                    ) {
                        matchedOld = nextUnmatched(
                            in: disappearedBySizeHash,
                            cursors: &sizeHashCursor,
                            key: SizeHashKey(size: cand.sizeBytes, hash: read.sha256)
                        )
                    }
                }

                if let oldRel = matchedOld, var oldTracked = ledger.folders[idx].files.removeValue(forKey: oldRel) {
                    matchedDisappeared.insert(oldRel)
                    oldTracked.relPath = cand.relativePath
                    oldTracked.device = cand.device
                    oldTracked.inode = cand.inode
                    oldTracked.fileExtension = cand.fileExtension
                    if isEdited {
                        // Its old size and time stay, so the edit is read and queued with the others below.
                        modifiedCandidates.append(cand)
                    } else {
                        oldTracked.sizeBytes = cand.sizeBytes
                        oldTracked.modifiedMs = cand.modifiedMs
                    }
                    ledger.folders[idx].files[cand.relativePath] = oldTracked
                    renameWaitingChanges(
                        in: &pendingIndex, idx: idx, from: oldRel, to: cand, canonicalRoot: canonicalRoot, nowMs: nowMs
                    )
                    changed = true
                } else {
                    remainingNew.append(cand)
                }
            }

            // Inode-only rename match for cloud-only files so renaming an evicted file emits `.renamed`
            // without a false `.removed`. An edited one keeps its old size and time, so its new bytes
            // are still wanted.
            for cand in cloudCandidates where cand.inode != 0 && ledger.folders[idx].files[cand.relativePath] == nil {
                guard let oldRel = nextUnmatched(
                    in: disappearedByDevInode,
                    cursors: &devInodeCursor,
                    key: DeviceInode(device: cand.device, inode: cand.inode)
                ), var oldTracked = ledger.folders[idx].files.removeValue(forKey: oldRel) else { continue }
                matchedDisappeared.insert(oldRel)
                oldTracked.relPath = cand.relativePath
                oldTracked.fileExtension = cand.fileExtension
                oldTracked.fetchedFromCloud = nil
                ledger.folders[idx].files[cand.relativePath] = oldTracked
                renameWaitingChanges(
                    in: &pendingIndex, idx: idx, from: oldRel, to: cand, canonicalRoot: canonicalRoot, nowMs: nowMs
                )
                changed = true
            }

            // 2. Delete-before-send & `removed` events (only when walk.complete == true).
            if walk.complete {
                for oldRel in disappearedPaths where !matchedDisappeared.contains(oldRel) {
                    guard let old = ledger.folders[idx].files.removeValue(forKey: oldRel) else { continue }
                    // Drop unsent changes whose bytes are gone. A removal already waiting still has to go.
                    let rename = pendingIndex.firstRename(at: oldRel)
                    _ = pendingIndex.takeNonRemoved(at: oldRel)
                    if !old.deliveredToJournal {
                        // Delete before send: nothing leaves this Mac.
                        changed = true
                    } else if !old.excludedBeforeSpan {
                        changed = true
                        // The journal still has it under its old name when its rename hasn't gone. A note's
                        // removal goes at the time it left that name, before anything new there, unless an
                        // earlier version sent the new one first. Other kinds have no such order, so
                        // theirs is left out when the name is in use again.
                        let knownAs = rename?.previousPath ?? oldRel
                        // The journal may still hold its text as a note after it became a document.
                        let isNote = old.kind == .notes || old.lastNoteText != nil
                        let isTaken = isNote
                            ? ledger.folders[idx].files[knownAs]?.deliveredToJournal == true
                                && !pendingIndex.hasAny(at: knownAs)
                            : seenPaths.contains(knownAs) || walk.deferredPaths.contains(knownAs)
                        if isTaken { continue }
                        let leftMs = isNote ? rename?.eventMs : nil
                        let evMs = leftMs ?? Self.changeMs(
                            nowMs, waiting: pendingIndex.lastWaitingMs(naming: knownAs), nowMs: nowMs
                        )
                        let evStamp = ObsidianStamp(milliseconds: evMs, timeZone: tz)
                        let win = evStamp.window
                        let winEndMs = Self.windowEndMilliseconds(stamp: evStamp)
                        pendingIndex.append(PendingEvent(
                            id: Self.eventID(folderID: folderID, relPath: knownAs, verb: .removed, ms: evMs),
                            relPath: knownAs,
                            previousPath: nil,
                            verb: .removed,
                            kind: old.kind,
                            delivery: .metadataOnly,
                            eventMs: evMs,
                            observedMs: nowMs,
                            atRFC3339: evStamp.rfc3339,
                            observedRFC3339: nowStamp.rfc3339,
                            createdRFC3339: nil,
                            modifiedRFC3339: evStamp.rfc3339,
                            fileExtension: old.fileExtension.isEmpty ? nil : old.fileExtension,
                            sizeBytes: old.sizeBytes,
                            window: win,
                            windowEndMs: winEndMs,
                            contentHash: nil,
                            inlineNoteText: nil,
                            platform: nil
                        ))
                    }
                }
            }
        }

        // 3. Newly appeared files.
        var lastWaitingByName: [String: Int64] = [:]
        if !remainingNew.isEmpty {
            for ev in ledger.folders[idx].pending {
                for name in ev.names {
                    lastWaitingByName[name] = max(lastWaitingByName[name] ?? .min, ev.eventMs)
                }
            }
        }
        for file in remainingNew {
            // Something is waiting for the engine, so a file that would be read is left for the next look.
            if !file.isPlaceholder, look.isEnded {
                yieldedEarly = true
                if arrivedFromCloud.remove(file.relativePath) != nil { stillUnsettledRequested.insert(file.relativePath) }
                continue
            }
            let inSpanPrefix = !spanPrefixes.isEmpty
                && FolderSoftwarePackages.pathUnderPrefixesCI(file.relativePath, prefixes: spanPrefixes)
            if inSpanPrefix, let spanFrom = ledger.folders[idx].spanFromMs, file.modifiedMs < spanFrom {
                var baselineHash: String?
                var baselineText: String?
                if !file.isPlaceholder && supported.noteExtensions.contains(file.fileExtension) && file.sizeBytes <= supported.maxNoteBytes {
                    if let read = reader.readAndHash(
                        path: file.absolutePath,
                        canonicalRoot: canonicalRoot,
                        expectedDevice: file.device,
                        expectedInode: file.inode,
                        maxInlineBytes: Int(supported.maxNoteBytes)
                    ) {
                        baselineHash = read.sha256
                        baselineText = read.inlineData.flatMap(FolderSourceClassify.decodeText)
                    }
                }
                ledger.folders[idx].files[file.relativePath] = TrackedFile(
                    relPath: file.relativePath,
                    device: file.device,
                    inode: file.inode,
                    sizeBytes: file.sizeBytes,
                    modifiedMs: file.modifiedMs,
                    createdMs: file.createdMs,
                    fileExtension: file.fileExtension,
                    kind: .other,
                    delivery: .ignore,
                    contentHash: baselineHash,
                    deliveredToJournal: false,
                    excludedBeforeSpan: true,
                    lastSentHash: nil,
                    lastNoteText: baselineText
                )
                changed = true
                continue
            }
            let isImage = supported.isImageExtension(file.fileExtension)
            let isScreenshot: Bool
            let platform: FolderPlatformMetadata?
            if !file.isPlaceholder {
                (isScreenshot, platform) = reader.readMetadata(path: file.absolutePath, canonicalRoot: canonicalRoot, isImage: isImage)
            } else {
                isScreenshot = false
                platform = nil
            }

            var noteData: Data?
            var hash: String?
            let isNoteCandidate = !file.isPlaceholder && file.sizeBytes <= supported.classificationLimit(for: file.fileExtension)
            if isNoteCandidate {
                if let read = reader.readAndHash(
                    path: file.absolutePath,
                    canonicalRoot: canonicalRoot,
                    expectedDevice: file.device,
                    expectedInode: file.inode,
                    maxInlineBytes: Int(supported.classificationLimit(for: file.fileExtension))
                ) {
                    noteData = read.inlineData
                    hash = read.sha256
                } else {
                    ledger.folders[idx].cantRead += 1
                    if arrivedFromCloud.contains(file.relativePath) {
                        readFailedArrivals.insert(file.relativePath)
                    }
                    continue
                }
            }

            let (kind, delivery) = FolderSourceClassify.classifyFile(
                extension: file.fileExtension,
                sizeBytes: file.sizeBytes,
                isScreenshot: isScreenshot,
                noteBytes: noteData,
                kinds: kinds,
                supported: supported,
                sharedPhotoPath: sharedPhotoPath
            )
            if delivery == .ignore {
                if arrivedFromCloud.contains(file.relativePath) {
                    ledger.folders[idx].files[file.relativePath] = TrackedFile(
                        relPath: file.relativePath,
                        device: file.device,
                        inode: file.inode,
                        sizeBytes: file.sizeBytes,
                        modifiedMs: file.modifiedMs,
                        createdMs: file.createdMs,
                        fileExtension: file.fileExtension,
                        kind: kind,
                        delivery: .ignore,
                        contentHash: hash,
                        deliveredToJournal: false,
                        excludedBeforeSpan: false,
                        lastSentHash: nil,
                        lastNoteText: nil,
                        cloudEvaluatedUnwanted: true
                    )
                    changed = true
                }
                continue
            }
            if delivery != .content, isImage, isUnopened(file, isScreenshot: isScreenshot, canonicalRoot: canonicalRoot) {
                ledger.folders[idx].cantRead += 1
                if arrivedFromCloud.contains(file.relativePath) {
                    readFailedArrivals.insert(file.relativePath)
                }
                continue
            }

            if delivery == .content && hash == nil && !file.isPlaceholder {
                if let read = reader.readAndHash(
                    path: file.absolutePath,
                    canonicalRoot: canonicalRoot,
                    expectedDevice: file.device,
                    expectedInode: file.inode,
                    maxInlineBytes: nil
                ) {
                    hash = read.sha256
                } else {
                    ledger.folders[idx].cantRead += 1
                    if arrivedFromCloud.contains(file.relativePath) {
                        readFailedArrivals.insert(file.relativePath)
                    }
                    continue
                }
            }

            let noteText: String? = (kind == .notes && delivery == .content)
                ? noteData.flatMap(FolderSourceClassify.decodeText)
                : nil

            let sight = inventory.sight(file.relativePath, modified: file.modifiedMs, now: nowMs)
            let evMs = kind == .notes
                ? Self.changeMs(
                    sight.atMs, sent: ledger.folders[idx].leftNames?[file.relativePath],
                    waiting: lastWaitingByName[file.relativePath], nowMs: nowMs
                )
                : sight.atMs
            let evStamp = ObsidianStamp(milliseconds: evMs, timeZone: tz)
            guard evStamp.isRepresentable else {
                if arrivedFromCloud.contains(file.relativePath) {
                    readFailedArrivals.insert(file.relativePath)
                }
                continue
            }
            let win = evStamp.window
            let winEndMs = Self.windowEndMilliseconds(stamp: evStamp)

            ledger.folders[idx].pending.append(PendingEvent(
                id: Self.eventID(folderID: folderID, relPath: file.relativePath, verb: .added, ms: evMs),
                relPath: file.relativePath,
                previousPath: nil,
                verb: .added,
                alreadyThere: sight.alreadyThere,
                kind: kind,
                delivery: delivery,
                eventMs: evMs,
                observedMs: nowMs,
                atRFC3339: evStamp.rfc3339,
                observedRFC3339: nowStamp.rfc3339,
                createdRFC3339: file.createdMs.flatMap { Self.optionalRFC3339($0, tz: tz) },
                modifiedRFC3339: Self.optionalRFC3339(file.modifiedMs, tz: tz),
                fileExtension: file.fileExtension.isEmpty ? nil : file.fileExtension,
                sizeBytes: file.sizeBytes,
                window: win,
                windowEndMs: winEndMs,
                contentHash: delivery == .content ? hash : nil,
                inlineNoteText: noteText,
                platform: platform,
                backfill: inSpanPrefix && winEndMs <= nowMs
            ))
            ledger.folders[idx].files[file.relativePath] = TrackedFile(
                relPath: file.relativePath,
                device: file.device,
                inode: file.inode,
                sizeBytes: file.sizeBytes,
                modifiedMs: file.modifiedMs,
                createdMs: file.createdMs,
                fileExtension: file.fileExtension,
                kind: kind,
                delivery: delivery,
                contentHash: hash,
                deliveredToJournal: false,
                excludedBeforeSpan: false,
                lastSentHash: nil,
                lastNoteText: nil
            )
            changed = true
        }

        // 4. Modified files: notes coalesce in five-minute window (with revert suppression);
        // already-delivered documents/transcripts enter/reset the one-hour revision cool-down.
        for file in modifiedCandidates {
            // Something is waiting for the engine, so a file that would be read is left for the next look.
            if !file.isPlaceholder, look.isEnded {
                yieldedEarly = true
                if arrivedFromCloud.remove(file.relativePath) != nil { stillUnsettledRequested.insert(file.relativePath) }
                continue
            }
            let isImage = supported.isImageExtension(file.fileExtension)
            let isScreenshot: Bool
            let platform: FolderPlatformMetadata?
            if !file.isPlaceholder {
                (isScreenshot, platform) = reader.readMetadata(path: file.absolutePath, canonicalRoot: canonicalRoot, isImage: isImage)
            } else {
                isScreenshot = false
                platform = nil
            }

            var noteData: Data?
            var newHash: String?
            let isNoteCandidate = !file.isPlaceholder && file.sizeBytes <= supported.classificationLimit(for: file.fileExtension)
            if isNoteCandidate {
                if let read = reader.readAndHash(
                    path: file.absolutePath,
                    canonicalRoot: canonicalRoot,
                    expectedDevice: file.device,
                    expectedInode: file.inode,
                    maxInlineBytes: Int(supported.classificationLimit(for: file.fileExtension))
                ) {
                    noteData = read.inlineData
                    newHash = read.sha256
                } else {
                    ledger.folders[idx].cantRead += 1
                    if arrivedFromCloud.contains(file.relativePath) {
                        readFailedArrivals.insert(file.relativePath)
                    }
                    continue
                }
            }

            let (kind, rawDelivery) = FolderSourceClassify.classifyFile(
                extension: file.fileExtension,
                sizeBytes: file.sizeBytes,
                isScreenshot: isScreenshot,
                noteBytes: noteData,
                kinds: kinds,
                supported: supported,
                sharedPhotoPath: sharedPhotoPath
            )
            if rawDelivery != .content, isImage, isUnopened(file, isScreenshot: isScreenshot, canonicalRoot: canonicalRoot) {
                ledger.folders[idx].cantRead += 1
                if arrivedFromCloud.contains(file.relativePath) {
                    readFailedArrivals.insert(file.relativePath)
                }
                continue
            }
            if rawDelivery == .ignore {
                filesToReadAgain[folderID]?.remove(file.relativePath)
                if ledger.folders[idx].dropChangesNeedingFile(at: file.relativePath) {
                    changed = true
                    // Put back just as it was, with its old time, it is still to go. A file that hasn't
                    // changed since has nothing to put back.
                    if let tracked = ledger.folders[idx].files[file.relativePath],
                       tracked.sizeBytes != file.sizeBytes || tracked.modifiedMs != file.modifiedMs {
                        ledger.folders[idx].files[file.relativePath]?.modifiedMs = 0
                    }
                }
                if let tracked = ledger.folders[idx].files[file.relativePath],
                   tracked.sizeBytes != file.sizeBytes || tracked.modifiedMs != file.modifiedMs {
                    if tracked.refusedContentHash != nil || tracked.refusedInvalid != nil {
                        ledger.folders[idx].files[file.relativePath]?.refusedContentHash = nil
                        ledger.folders[idx].files[file.relativePath]?.refusedInvalid = nil
                        changed = true
                    }
                }
                // A copy the app downloaded keeps its time, or it would be downloaded again.
                if arrivedFromCloud.contains(file.relativePath),
                   var tracked = ledger.folders[idx].files[file.relativePath] {
                    tracked.sizeBytes = file.sizeBytes
                    tracked.modifiedMs = file.modifiedMs
                    tracked.fetchedFromCloud = nil
                    tracked.cloudEvaluatedUnwanted = true
                    ledger.folders[idx].files[file.relativePath] = tracked
                    changed = true
                }
                continue
            }

            if rawDelivery == .content && newHash == nil && !file.isPlaceholder {
                if let read = reader.readAndHash(
                    path: file.absolutePath,
                    canonicalRoot: canonicalRoot,
                    expectedDevice: file.device,
                    expectedInode: file.inode,
                    maxInlineBytes: nil
                ) {
                    newHash = read.sha256
                } else {
                    ledger.folders[idx].cantRead += 1
                    if arrivedFromCloud.contains(file.relativePath) {
                        readFailedArrivals.insert(file.relativePath)
                    }
                    continue
                }
            }

            guard var tracked = ledger.folders[idx].files[file.relativePath] else { continue }
            tracked.device = file.device
            tracked.inode = file.inode
            if tracked.lastNoteMs == nil, tracked.deliveredToJournal, tracked.kind == .notes {
                tracked.lastNoteMs = tracked.modifiedMs
            }
            filesToReadAgain[folderID]?.remove(file.relativePath)
            let isUntouched = tracked.sizeBytes == file.sizeBytes && tracked.modifiedMs == file.modifiedMs
                && tracked.contentHash == newHash
            tracked.sizeBytes = file.sizeBytes
            tracked.modifiedMs = file.modifiedMs
            tracked.fileExtension = file.fileExtension
            tracked.kind = kind
            if !arrivedFromCloud.contains(file.relativePath) && !file.isPlaceholder && !isUntouched {
                // Local edit by the owner or another app: never release this file as an app download.
                tracked.fetchedFromCloud = nil
            }
            tracked.cloudEvaluatedUnwanted = nil

            // Do not re-send previously refused bytes unless file bytes actually changed.
            let delivery: FolderDeliveryMode
            if rawDelivery == .content, let newHash, tracked.refusedContentHash == newHash {
                delivery = kinds.other ? .metadataOnly : .ignore
            } else {
                delivery = rawDelivery
                if let newHash, tracked.refusedContentHash != newHash {
                    tracked.refusedContentHash = nil
                } else if rawDelivery != .content {
                    tracked.refusedContentHash = nil
                }
            }
            let sameBytesNoOp = newHash != nil
                && newHash == tracked.contentHash
                && (tracked.deliveredToJournal || ledger.folders[idx].pending.contains { $0.relPath == file.relativePath })
            if !isUntouched && !sameBytesNoOp {
                tracked.refusedInvalid = nil
            }
            if delivery == .ignore {
                if arrivedFromCloud.contains(file.relativePath) {
                    tracked.cloudEvaluatedUnwanted = true
                    changed = true
                }
                ledger.folders[idx].files[file.relativePath] = tracked
                if ledger.folders[idx].dropChangesNeedingFile(at: file.relativePath) { changed = true }
                continue
            }
            tracked.delivery = delivery
            tracked.excludedBeforeSpan = false

            let original = ledger.folders[idx].pending.last { $0.relPath == file.relativePath && $0.verb == .added }
            // A change that needs other bytes than the file has now can never go, in any window. A note's
            // own change sees to that itself.
            if kind != .notes, let newHash {
                ledger.folders[idx].pending.removeAll {
                    $0.relPath == file.relativePath && $0.needsItsFile && $0.contentHash != nil && $0.contentHash != newHash
                }
            }
            let alreadyPending = ledger.folders[idx].pending.contains { $0.relPath == file.relativePath }
            if let newHash, newHash == tracked.contentHash, (tracked.deliveredToJournal || alreadyPending) {
                // Metadata-only touch with identical bytes on an already delivered/queued file: no duplicate send.
                ledger.folders[idx].files[file.relativePath] = tracked
                changed = true
                continue
            }
            tracked.contentHash = newHash

            let replacesAddition = delivery == .content && kind != .notes && !tracked.deliveredToJournal
            let evMs = replacesAddition && original?.alreadyThere == false
                ? (original?.eventMs ?? nowMs) : min(file.modifiedMs, nowMs)
            let evStamp = ObsidianStamp(milliseconds: evMs, timeZone: tz)
            guard evStamp.isRepresentable else {
                ledger.folders[idx].files[file.relativePath] = tracked
                if arrivedFromCloud.contains(file.relativePath) {
                    readFailedArrivals.insert(file.relativePath)
                }
                continue
            }
            let win = evStamp.window
            let winEndMs = Self.windowEndMilliseconds(stamp: evStamp)

            // A document edit that a new pairing carried over keeps waiting its hour.
            switch (kind, delivery, tracked.deliveredToJournal || tracked.pendingRevisionSaveMs != nil) {
            case (.notes, .content, _):
                ledger.folders[idx].files[file.relativePath] = tracked
                var note = Self.activity(
                    .edited, file: file, kind: .notes, platform: platform,
                    ms: evMs, nowMs: nowMs, folderID: folderID, timeZone: tz
                )
                note.delivery = .content
                note.contentHash = newHash
                note.inlineNoteText = noteData.flatMap(FolderSourceClassify.decodeText)
                queueNote(note, idx: idx, nowMs: nowMs)
                changed = true

            case (.documents, .content, true), (.transcripts, .content, true):
                // Already sent once: start or reset the one-hour revision cool-down.
                // Also drop any stale unsent revision queued earlier so the newer save wins.
                if newHash != tracked.lastSentHash {
                    ledger.folders[idx].pending.removeAll { $0.relPath == file.relativePath && $0.isRevision }
                    tracked.pendingRevisionSaveMs = evMs
                    tracked.pendingRevisionHash = newHash
                    changed = true
                } else {
                    // Back to what the journal has: nothing to revise.
                    ledger.folders[idx].pending.removeAll { $0.relPath == file.relativePath && $0.isRevision }
                    tracked.pendingRevisionSaveMs = nil
                    tracked.pendingRevisionHash = nil
                    changed = true
                }
                ledger.folders[idx].files[file.relativePath] = tracked

            case (.documents, .content, false), (.transcripts, .content, false),
                 (.photos, .content, false), (.screenshots, .content, false):
                // Not yet delivered: refresh its waiting upload in place.
                ledger.folders[idx].pending.removeAll { $0.relPath == file.relativePath && $0.verb != .renamed && $0.verb != .removed }
                ledger.folders[idx].pending.append(PendingEvent(
                    id: Self.eventID(folderID: folderID, relPath: file.relativePath, verb: .added, ms: evMs),
                    relPath: file.relativePath,
                    previousPath: nil,
                    verb: .added,
                    alreadyThere: original.map { $0.alreadyThere } ?? true,
                    kind: kind,
                    delivery: .content,
                    eventMs: evMs,
                    observedMs: nowMs,
                    atRFC3339: evStamp.rfc3339,
                    observedRFC3339: nowStamp.rfc3339,
                    createdRFC3339: file.createdMs.flatMap { Self.optionalRFC3339($0, tz: tz) },
                    modifiedRFC3339: Self.optionalRFC3339(file.modifiedMs, tz: tz),
                    fileExtension: file.fileExtension.isEmpty ? nil : file.fileExtension,
                    sizeBytes: file.sizeBytes,
                    window: win,
                    windowEndMs: winEndMs,
                    contentHash: newHash,
                    inlineNoteText: nil,
                    platform: platform
                ))
                ledger.folders[idx].files[file.relativePath] = tracked
                changed = true

            case (.photos, .content, true), (.screenshots, .content, true):
                if newHash != tracked.lastSentHash {
                    ledger.folders[idx].pending.removeAll { $0.isReplaced(at: file.relativePath, in: win) }
                    ledger.folders[idx].pending.append(PendingEvent(
                        id: Self.eventID(folderID: folderID, relPath: file.relativePath, verb: .edited, ms: evMs),
                        relPath: file.relativePath,
                        previousPath: nil,
                        verb: .edited,
                        kind: kind,
                        delivery: .content,
                        eventMs: evMs,
                        observedMs: nowMs,
                        atRFC3339: evStamp.rfc3339,
                        observedRFC3339: nowStamp.rfc3339,
                        createdRFC3339: file.createdMs.flatMap { Self.optionalRFC3339($0, tz: tz) },
                        modifiedRFC3339: Self.optionalRFC3339(file.modifiedMs, tz: tz),
                        fileExtension: file.fileExtension.isEmpty ? nil : file.fileExtension,
                        sizeBytes: file.sizeBytes,
                        window: win,
                        windowEndMs: winEndMs,
                        contentHash: newHash,
                        inlineNoteText: nil,
                        platform: platform
                    ))
                    changed = true
                }
                ledger.folders[idx].files[file.relativePath] = tracked

            case (_, .metadataOnly, _):
                ledger.folders[idx].pending.removeAll {
                    $0.isReplaced(at: file.relativePath, in: win) || ($0.relPath == file.relativePath && $0.needsItsFile)
                }
                tracked.pendingRevisionSaveMs = nil
                tracked.pendingRevisionHash = nil
                ledger.folders[idx].pending.append(PendingEvent(
                    id: Self.eventID(folderID: folderID, relPath: file.relativePath, verb: .edited, ms: evMs),
                    relPath: file.relativePath,
                    previousPath: nil,
                    verb: .edited,
                    kind: kind,
                    delivery: .metadataOnly,
                    eventMs: evMs,
                    observedMs: nowMs,
                    atRFC3339: evStamp.rfc3339,
                    observedRFC3339: nowStamp.rfc3339,
                    createdRFC3339: file.createdMs.flatMap { Self.optionalRFC3339($0, tz: tz) },
                    modifiedRFC3339: Self.optionalRFC3339(file.modifiedMs, tz: tz),
                    fileExtension: file.fileExtension.isEmpty ? nil : file.fileExtension,
                    sizeBytes: file.sizeBytes,
                    window: win,
                    windowEndMs: winEndMs,
                    contentHash: nil,
                    inlineNoteText: nil,
                    platform: platform
                ))
                ledger.folders[idx].files[file.relativePath] = tracked
                changed = true

            default:
                ledger.folders[idx].files[file.relativePath] = tracked
            }
        }

        // 5. Check one-hour revision cool-down across tracked documents & transcripts.
        let due = queueDueRevisions(idx: idx, files: walkByRelPath, nowMs: nowMs)
        if due.changed { changed = true }
        immediateReleases.append(contentsOf: due.releases)

        // 6. Reconcile files this app recently downloaded from cloud storage.
        for rel in arrivedFromCloud.sorted() {
            let hasContentPending = ledger.folders[idx].pending.contains {
                $0.relPath == rel && $0.delivery == .content && $0.verb != .removed
            }
            let hasCooldown = ledger.folders[idx].files[rel]?.pendingRevisionSaveMs != nil
            if hasContentPending || hasCooldown {
                ledger.folders[idx].files[rel]?.fetchedFromCloud = true
                for pIdx in ledger.folders[idx].pending.indices where ledger.folders[idx].pending[pIdx].relPath == rel {
                    if ledger.folders[idx].pending[pIdx].windowEndMs <= nowMs {
                        ledger.folders[idx].pending[pIdx].backfill = true
                    }
                }
                changed = true
            } else {
                ledger.folders[idx].files[rel]?.fetchedFromCloud = nil
                if let file = walkByRelPath[rel], !file.isPlaceholder {
                    immediateReleases.append(CloudReleaseTarget(
                        rootPath: rootPath,
                        bookmark: bookmark,
                        absPath: file.absolutePath,
                        sizeBytes: file.sizeBytes,
                        modifiedMs: file.modifiedMs
                    ))
                }
                changed = true
            }
        }

        let nextRequested = stillUnsettledRequested.sorted()
        let encodedRequested: [String]? = nextRequested.isEmpty ? nil : nextRequested
        if ledger.folders[idx].cloudRequested != encodedRequested {
            ledger.folders[idx].cloudRequested = encodedRequested
            changed = true
        }

        // 7. Count waiting cloud-only files and plan bounded downloads when the owner turned them on.
        let pendingContentRelPaths = Set(
            ledger.folders[idx].pending
                .filter { $0.delivery == .content && $0.verb != .removed }
                .map(\.relPath)
        )
        let pendingNonContentRelPaths = Set(
            ledger.folders[idx].pending
                .filter { $0.delivery != .content }
                .map(\.relPath)
        )

        let revWaitMs = supported.documentRevisionCooldownMs
        let needed = cloudCandidates.filter { file in
            let evStamp = ObsidianStamp(milliseconds: min(file.modifiedMs, nowMs), timeZone: tz)
            guard evStamp.isRepresentable else { return false }
            if file.modifiedMs <= nowMs {
                let modDate = Date(timeIntervalSince1970: Double(file.modifiedMs) / 1000.0)
                guard FolderSyncFiles.hasSettled(modified: modDate, now: now, delay: FolderSourceWireConstants.settleDelaySeconds) else {
                    return false
                }
            }
            if pendingContentRelPaths.contains(file.relativePath) { return true }
            if pendingNonContentRelPaths.contains(file.relativePath) { return false }
            if let tracked = ledger.folders[idx].files[file.relativePath] {
                if tracked.excludedBeforeSpan,
                   tracked.sizeBytes == file.sizeBytes,
                   tracked.modifiedMs == file.modifiedMs {
                    return false
                }
                if tracked.cloudEvaluatedUnwanted == true,
                   tracked.sizeBytes == file.sizeBytes,
                   tracked.modifiedMs == file.modifiedMs {
                    return false
                }
                if tracked.deliveredToJournal,
                   tracked.sizeBytes == file.sizeBytes,
                   tracked.modifiedMs == file.modifiedMs {
                    return false
                }
                if let saveMs = tracked.pendingRevisionSaveMs,
                   nowMs - saveMs < revWaitMs,
                   tracked.sizeBytes == file.sizeBytes,
                   tracked.modifiedMs == file.modifiedMs {
                    return false
                }
                return true
            }
            if let spanFromMs = ledger.folders[idx].spanFromMs, file.modifiedMs < spanFromMs {
                return false
            }
            return true
        }

        let nextWaiting: Int? = needed.isEmpty ? nil : needed.count
        let nextWaitingBytes: Int64? = needed.isEmpty ? nil : needed.reduce(0) { $0 + max(0, $1.sizeBytes) }
        if ledger.folders[idx].cloudWaiting != nextWaiting || ledger.folders[idx].cloudWaitingBytes != nextWaitingBytes {
            ledger.folders[idx].cloudWaiting = nextWaiting
            ledger.folders[idx].cloudWaitingBytes = nextWaitingBytes
            changed = true
        }

        let activeCloudWaiting = (ledger.folders[idx].mode == .on && ledger.folders[idx].attention == nil && ledger.folders[idx].downloadsFromCloudOn)
            ? (nextWaiting ?? 0)
            : 0
        if !ledger.folders[idx].pending.contains(where: \.backfill) && activeCloudWaiting == 0 && ledger.folders[idx].backfillDone > 0 {
            ledger.folders[idx].backfillDone = 0
            changed = true
        }

        var fetchTargets: [CloudFetchTarget] = []
        if ledger.folders[idx].mode == .on,
           ledger.folders[idx].attention == nil,
           ledger.folders[idx].downloadsFromCloudOn,
           !needed.isEmpty {
            let trackedUnreleased = ledger.folders[idx].files.values.filter { $0.fetchedFromCloud == true }.count
            let unreleasedCount = trackedUnreleased + stillUnsettledRequested.count
            let headroom = max(0, FolderSourceWireConstants.maxCloudDownloadsPerCheck - unreleasedCount)
            if headroom > 0 {
                let eligible = needed
                    .filter { !cloudSkipPaths.contains($0.relativePath) }
                    .sorted { lhs, rhs in
                        if lhs.modifiedMs != rhs.modifiedMs { return lhs.modifiedMs > rhs.modifiedMs }
                        return lhs.relativePath < rhs.relativePath
                    }
                for file in eligible.prefix(headroom) {
                    fetchTargets.append(CloudFetchTarget(
                        folderID: folderID,
                        rootPath: rootPath,
                        bookmark: bookmark,
                        relPath: file.relativePath,
                        absPath: file.absolutePath
                    ))
                }
            }
        }

        var scanDeferred = walk.deferredPaths
            .union(walk.skippedPaths)
            .union(walk.unreachablePrefixes)
            .union(walk.packagePrefixes)
        var clearableSpanPrefixes: [String] = []
        if !includeSoftware {
            scanDeferred.formUnion(effectiveRetirePackages)
        } else if !spanPrefixes.isEmpty {
            var keptSpan: Set<String> = []
            for prefix in spanPrefixes {
                let blocked = yieldedEarly
                    || walk.unreachablePrefixes.contains { FolderSoftwarePackages.prefixesOverlapCI(prefix, $0) }
                    || unsettledPaths.contains { FolderSoftwarePackages.pathInPrefixCI($0, prefix: prefix) }
                if blocked {
                    keptSpan.insert(prefix)
                } else {
                    clearableSpanPrefixes.append(prefix)
                }
            }
            scanDeferred.formUnion(keptSpan)
        }

        var next = inventory.recording(
            seenPaths, deferred: scanDeferred,
            files: ledger.folders[idx].files, now: nowMs, complete: walk.complete, waiting: settling
        )
        if includeSoftware && !clearableSpanPrefixes.isEmpty {
            let dropKeys = ledger.folders[idx].files.compactMap { key, tracked -> String? in
                guard tracked.isExcludedSoftwarePackage,
                      !seenPaths.contains(key),
                      !walk.deferredPaths.contains(key),
                      FolderSoftwarePackages.pathUnderPrefixesCI(key, prefixes: clearableSpanPrefixes)
                else { return nil }
                return key
            }
            for key in dropKeys {
                ledger.folders[idx].files.removeValue(forKey: key)
                changed = true
            }
            for key in Array(ledger.folders[idx].files.keys)
            where ledger.folders[idx].files[key]?.isExcludedSoftwarePackage == true
                && walk.deferredPaths.contains(key)
                && FolderSoftwarePackages.pathUnderPrefixesCI(key, prefixes: clearableSpanPrefixes) {
                ledger.folders[idx].files[key]?.excludedSoftwarePackage = nil
                changed = true
            }
            var remainingSpan = ledger.folders[idx].softwareSpanPrefixSet
            for prefix in clearableSpanPrefixes {
                remainingSpan.remove(prefix)
                next.coverPrefix(prefix)
            }
            let encodedSpan: [String]? = remainingSpan.isEmpty ? nil : remainingSpan.sorted()
            if ledger.folders[idx].softwareSpanPrefixes != encodedSpan {
                ledger.folders[idx].softwareSpanPrefixes = encodedSpan
                changed = true
            }
        }
        let previousInventory = ledger.folders[idx].inventory
        ledger.folders[idx].inventory = next
        let throughBecameKnown = previousInventory?.through == nil && next.through != nil
        let inventoryStructureChanged = (previousInventory?.skipped ?? []) != next.skipped
            || (previousInventory?.settling ?? [:]) != next.settling
        let throughCheckpointDue: Bool = {
            guard let nextThrough = next.through else { return false }
            guard let persisted = persistedInventoryThroughMs[folderID] else { return true }
            return nextThrough >= persisted && nextThrough - persisted >= Self.inventoryThroughPersistIntervalMs
        }()
        if throughBecameKnown || inventoryStructureChanged || throughCheckpointDue {
            changed = true
        }
        return (changed, fetchTargets, immediateReleases, readFailedArrivals.sorted())
    }

    /// Queue each document edit whose one-hour wait is over.
    private func queueDueRevisions(
        idx: Int, files: [String: FolderScannedFile], nowMs: Int64
    ) -> (changed: Bool, releases: [CloudReleaseTarget]) {
        let tz = timeZone()
        let nowStamp = ObsidianStamp(milliseconds: nowMs, timeZone: tz)
        let folderID = ledger.folders[idx].id
        let rootPath = ledger.folders[idx].path
        let bookmark = ledger.folders[idx].bookmark
        let kinds = ledger.folders[idx].kinds
        let canonicalRoot = FolderSourceClassify.canonicalPath(rootPath)
        var changed = false
        var releases: [CloudReleaseTarget] = []
        let revWaitMs = supported.documentRevisionCooldownMs
        let dueKeys = ledger.folders[idx].files.keys.sorted().filter { key in
            guard let t = ledger.folders[idx].files[key], let saveMs = t.pendingRevisionSaveMs else {
                return false
            }
            return nowMs - saveMs >= revWaitMs
        }

        for relPath in dueKeys {
            guard var tracked = ledger.folders[idx].files[relPath],
                  let saveMs = tracked.pendingRevisionSaveMs else { continue }
            if !kinds.includes(tracked.kind) && !kinds.other {
                let wasFetched = tracked.fetchedFromCloud == true
                tracked.pendingRevisionSaveMs = nil
                tracked.pendingRevisionHash = nil
                tracked.fetchedFromCloud = nil
                ledger.folders[idx].files[relPath] = tracked
                if wasFetched, let file = files[relPath], !file.isPlaceholder {
                    releases.append(CloudReleaseTarget(
                        rootPath: rootPath,
                        bookmark: bookmark,
                        absPath: file.absolutePath,
                        sizeBytes: file.sizeBytes,
                        modifiedMs: file.modifiedMs
                    ))
                }
                changed = true
                continue
            }
            // Changed since: the look that reads its new bytes starts the hour again.
            if let file = files[relPath] {
                if file.sizeBytes != tracked.sizeBytes || file.modifiedMs != tracked.modifiedMs { continue }
            } else if tracked.modifiedMs == 0 {
                // Still to be read, in a folder that couldn't be listed.
                continue
            }
            let absPath = (rootPath as NSString).appendingPathComponent(relPath)
            guard let probe = reader.probeFile(path: absPath, rootPath: rootPath, bookmark: bookmark),
                  (probe.isRegular || probe.isSymlink), !probe.isDataless else {
                continue
            }
            let (_, platform) = reader.readMetadata(path: absPath, canonicalRoot: canonicalRoot, isImage: false)
            let evStamp = ObsidianStamp(milliseconds: saveMs, timeZone: tz)
            guard evStamp.isRepresentable else { continue }
            let win = evStamp.window
            let winEndMs = Self.windowEndMilliseconds(stamp: evStamp)

            ledger.folders[idx].pending.append(PendingEvent(
                id: Self.eventID(folderID: folderID, relPath: relPath, verb: .revised, ms: saveMs),
                relPath: relPath,
                previousPath: nil,
                verb: .revised,
                kind: tracked.kind,
                delivery: kinds.includes(tracked.kind) ? .content : .metadataOnly,
                eventMs: saveMs,
                observedMs: nowMs,
                atRFC3339: evStamp.rfc3339,
                observedRFC3339: nowStamp.rfc3339,
                createdRFC3339: tracked.createdMs.flatMap { Self.optionalRFC3339($0, tz: tz) },
                modifiedRFC3339: Self.optionalRFC3339(tracked.modifiedMs, tz: tz),
                fileExtension: tracked.fileExtension.isEmpty ? nil : tracked.fileExtension,
                sizeBytes: tracked.sizeBytes,
                window: win,
                windowEndMs: winEndMs,
                contentHash: tracked.pendingRevisionHash ?? tracked.contentHash,
                inlineNoteText: nil,
                platform: platform,
                isRevision: true
            ))
            tracked.pendingRevisionSaveMs = nil
            tracked.pendingRevisionHash = nil
            ledger.folders[idx].files[relPath] = tracked
            changed = true
        }
        return (changed, releases)
    }

    // MARK: - Waiting changes

    /// The journal ignores a note change older than the one it holds, so a change whose file time isn't
    /// later than the last one sent or waiting is stamped with the time it was seen.
    private static func changeMs(_ fileMs: Int64, sent: Int64? = nil, waiting: Int64?, nowMs: Int64) -> Int64 {
        var ms = min(fileMs, nowMs)
        if let sent, ms <= sent { ms = nowMs }
        if let waiting, ms <= waiting { ms = max(nowMs, waiting + 1) }
        return ms
    }

    /// A details-only change to `file`.
    private static func activity(
        _ verb: FolderActivityVerb, file: FolderScannedFile, kind: FolderFileKind,
        platform: FolderPlatformMetadata?, ms: Int64, nowMs: Int64, folderID: String, timeZone: TimeZone
    ) -> PendingEvent {
        let stamp = ObsidianStamp(milliseconds: ms, timeZone: timeZone)
        return PendingEvent(
            id: eventID(folderID: folderID, relPath: file.relativePath, verb: verb, ms: ms),
            relPath: file.relativePath,
            previousPath: nil,
            verb: verb,
            kind: kind,
            delivery: .metadataOnly,
            eventMs: ms,
            observedMs: nowMs,
            atRFC3339: stamp.rfc3339,
            observedRFC3339: ObsidianStamp(milliseconds: nowMs, timeZone: timeZone).rfc3339,
            createdRFC3339: file.createdMs.flatMap { optionalRFC3339($0, tz: timeZone) },
            modifiedRFC3339: optionalRFC3339(file.modifiedMs, tz: timeZone),
            fileExtension: file.fileExtension.isEmpty ? nil : file.fileExtension,
            sizeBytes: file.sizeBytes,
            window: stamp.window,
            windowEndMs: windowEndMilliseconds(stamp: stamp),
            contentHash: nil,
            inlineNoteText: nil,
            platform: platform
        )
    }

    /// A screenshot's mark is on its file, so a picture that can't be opened just now may be one. The next
    /// look tries again.
    private func isUnopened(_ picture: FolderScannedFile, isScreenshot: Bool, canonicalRoot: String) -> Bool {
        !isScreenshot && !picture.isPlaceholder && !reader.canOpen(path: picture.absolutePath, canonicalRoot: canonicalRoot)
    }

    /// Whether a change that an earlier version left waiting still needs this file's bytes.
    private func readsAgain(_ path: String, idx: Int) -> Bool {
        let folder = ledger.folders[idx]
        return filesToReadAgain[folder.id]?.contains(path) == true
            && folder.pending.contains { $0.relPath == path && $0.needsItsFile }
    }

    /// Queue a note's current text, once per five-minute window. Text the journal already has goes
    /// again only while another change to the note is still waiting, or `afterTried` when one was
    /// sent without an answer: the journal may have it.
    private func queueNote(_ note: PendingEvent, afterTried: Bool = false, idx: Int, nowMs: Int64) {
        var backing = FolderPendingArrayBacking(events: ledger.folders[idx].pending)
        ledger.folders[idx].pending = []
        defer { ledger.folders[idx].pending = backing.events }
        queueNote(in: &backing, note, afterTried: afterTried, idx: idx, nowMs: nowMs)
    }

    private func queueNote<B: FolderPendingEventBacking>(
        in backing: inout B,
        _ note: PendingEvent,
        afterTried: Bool = false,
        idx: Int,
        nowMs: Int64
    ) {
        let path = note.relPath
        let isNote = ledger.folders[idx].files[path]?.kind == .notes
        if isNote {
            // It may have been a document until now.
            ledger.folders[idx].files[path]?.pendingRevisionSaveMs = nil
            ledger.folders[idx].files[path]?.pendingRevisionHash = nil
        }
        let tracked = ledger.folders[idx].files[path]
        let sentMs = [tracked?.lastNoteMs, ledger.folders[idx].leftNames?[path]].compactMap { $0 }.max()
        var change = note
        change.previousPath = nil
        change.verb = tracked?.lastNoteText != nil || tracked?.deliveredToJournal == true ? .edited : .added
        let original = backing.lastAdded(at: path)
        if change.verb == .added, note.verb != .added {
            change.alreadyThere = original.map { $0.alreadyThere } ?? true
        }
        change.retryAtMs = nil
        change.setTime(
            Self.changeMs(note.eventMs, sent: sentMs, waiting: backing.lastWaitingMs(naming: path), nowMs: nowMs),
            folderID: ledger.folders[idx].id, timeZone: timeZone()
        )

        // A document's bytes, or text that couldn't be read when it was queued, may never match the file
        // again. They would hold their whole window, and this change with it.
        let window = change.window
        func isReplaced(_ ev: PendingEvent) -> Bool {
            ev.isReplaced(at: path, in: window)
                || (isNote && ev.delivery == .content && ev.inlineNoteText == nil && ev.isReplaced(at: path, in: ev.window))
        }
        let wasTried = backing.removeReplaced(at: path, where: isReplaced) || afterTried
        change.tries = wasTried ? 1 : 0
        // A rename waiting in this window takes the text along in one line, unless it was already
        // tried or another file has had the name since.
        let rename = change.inlineNoteText == nil ? nil : backing.firstMergeableRenameIndex(at: path, in: change.window)
        let isUndone: Bool
        if let before = tracked?.lastNoteText, let after = change.inlineNoteText {
            isUndone = FolderSourceClassify.sameNoteText(before, after)
        } else {
            isUndone = false
        }
        let carriesText = !isUndone || wasTried || backing.hasOtherInlineNoteText(at: path, excluding: rename)
        if let rename {
            backing.mutateEvent(at: rename) { target in
                // The text's own kind, even when the file is a document by now.
                if carriesText { target.kind = change.kind }
                target.delivery = carriesText ? .content : .metadataOnly
                target.contentHash = carriesText ? change.contentHash : nil
                target.inlineNoteText = carriesText ? change.inlineNoteText : nil
                target.isFallbackDetailsOnly = false
                target.tries = change.tries
                target.backfill = target.backfill || change.backfill
                target.observedMs = change.observedMs
                target.observedRFC3339 = change.observedRFC3339
                target.modifiedRFC3339 = change.modifiedRFC3339
                target.sizeBytes = change.sizeBytes
                target.platform = change.platform
            }
        } else if carriesText {
            backing.append(change)
        }
    }

    /// Queue a renamed file's rename and bring its waiting changes along. The rename is a plain line,
    /// with the first one's time and old name when the file was renamed before. Text that was waiting
    /// follows as an ordinary change, so it can't pass what happened to another file of that name.
    private func renameWaitingChanges(
        in pendingIndex: inout FolderPendingIndex,
        idx: Int, from oldRel: String, to file: FolderScannedFile, canonicalRoot: String, nowMs: Int64
    ) {
        guard let tracked = ledger.folders[idx].files[file.relativePath] else { return }
        let tz = timeZone()
        let folderID = ledger.folders[idx].id
        let waiting = pendingIndex.takeNonRemoved(at: oldRel)

        let first = waiting.first { $0.verb == .renamed }
        let knownAs = first?.previousPath ?? oldRel
        if tracked.deliveredToJournal || first != nil, knownAs != file.relativePath {
            let last = [oldRel, file.relativePath].compactMap { pendingIndex.lastWaitingMs(naming: $0) }.max()
            let platform = file.isPlaceholder ? nil : reader.readMetadata(
                path: file.absolutePath, canonicalRoot: canonicalRoot,
                isImage: supported.isImageExtension(file.fileExtension)
            ).platform
            var rename = Self.activity(
                .renamed, file: file, kind: tracked.kind, platform: platform,
                ms: first?.eventMs ?? Self.changeMs(nowMs, waiting: last, nowMs: nowMs),
                nowMs: nowMs, folderID: folderID, timeZone: tz
            )
            rename.previousPath = knownAs
            rename.retryAtMs = first?.retryAtMs
            rename.tries = first?.tries ?? 0
            pendingIndex.append(rename)
        }

        for var event in waiting where event.verb != .renamed && event.inlineNoteText == nil {
            event.relPath = file.relativePath
            event.setTime(event.eventMs, folderID: folderID, timeZone: tz)
            pendingIndex.append(event)
        }
        let texts = waiting.filter { $0.inlineNoteText != nil }
        if var text = texts.max(by: { $0.eventMs < $1.eventMs }) {
            text.relPath = file.relativePath
            queueNote(in: &pendingIndex, text, afterTried: texts.contains { $0.tries > 0 }, idx: idx, nowMs: nowMs)
        }
    }

    /// A folder's changes that can go now, oldest first. A note's change waits until the one before it
    /// on each of its names can go in the same upload. A document's content waits for note text at its
    /// name, unless that is earlier and goes in the same upload.
    private static func readyChanges(_ pending: [PendingEvent], nowMs: Int64) -> [PendingEvent] {
        let oldestFirst = pending.indices.sorted { lhs, rhs in
            if pending[lhs].eventMs != pending[rhs].eventMs { return pending[lhs].eventMs < pending[rhs].eventMs }
            return pending[lhs].relPath < pending[rhs].relPath
        }
        // The window the latest change on each name goes in, or `.some(nil)` while it waits.
        var latest: [String: ObsidianWindow?] = [:]
        var lastTextMs: [String: Int64] = [:]
        for index in oldestFirst where pending[index].inlineNoteText != nil {
            lastTextMs[pending[index].relPath] = pending[index].eventMs
        }
        var ready: [PendingEvent] = []
        for index in oldestFirst {
            let ev = pending[index]
            var isReady = ev.windowEndMs <= nowMs && (ev.retryAtMs ?? .min) <= nowMs
            if ev.isInOrder {
                isReady = isReady && ev.names.allSatisfy { name in
                    guard let before = latest[name] else { return true }
                    return before == ev.window
                }
                for name in ev.names { latest.updateValue(isReady ? ev.window : nil, forKey: name) }
            } else if ev.followsNoteText, let textMs = lastTextMs[ev.relPath] {
                isReady = isReady && textMs <= ev.eventMs && latest[ev.relPath] == .some(ev.window)
            }
            if isReady { ready.append(ev) }
        }
        return ready
    }

    /// One bad file holds its whole window, so once notes there have used up their retry steps and
    /// newer changes wait behind them, they go one at a time, oldest first.
    private static func stuckNote(in ready: [PendingEvent], pending: [PendingEvent]) -> PendingEvent? {
        var older: Set<String> = []
        var first: PendingEvent?
        var holdsNewer = false
        for ev in ready where ev.isInOrder {
            if ev.tries >= retryDelaysMs.count {
                if first == nil, older.isDisjoint(with: ev.names) { first = ev }
                holdsNewer = holdsNewer || pending.contains { other in
                    (other.isInOrder || other.followsNoteText) && other.windowEndMs > ev.windowEndMs && ev.names.contains(where: other.isAbout)
                }
            }
            older.formUnion(ev.names)
        }
        return holdsNewer ? first : nil
    }

    // MARK: - Delivery selection & answer handling

    /// Pick the next closed, due five-minute segment across all `.on` folders (newest window first,
    /// but one note's changes go oldest first).
    /// Iterates candidate windows so an evicted/dataless file in one window cannot head-of-line block
    /// older windows or other folders. Returns `nil` while the whole Mac is paused or nothing is ready.
    func nextDelivery(now: Date, ownerPaused: Bool) -> FolderSegmentUpload? {
        uploadingFolderID = nil
        guard !ownerPaused else { return nil }
        let nowMs = Self.ms(now)

        struct CandidateWindow: Hashable {
            let idx: Int
            let window: ObsidianWindow
        }

        var retiredPackageRoot = false
        var readyByCandidate: [CandidateWindow: [PendingEvent]] = [:]
        for idx in ledger.folders.indices {
            let folder = ledger.folders[idx]
            guard folder.canDeliver, folder.attention == nil, !softwarePackagesRechecking.contains(folder.id) else { continue }
            if reader.isPackageDirectory(path: FolderSourceClassify.canonicalPath(folder.path), bookmark: folder.bookmark) {
                if retirePackageParts(idx: idx, packagePrefixes: [""]) {
                    retiredPackageRoot = true
                }
                continue
            }
            let pending = sendsPhotoBytes(folder) ? folder.pending : folder.pending.filter { !$0.isPhotoContent }
            let ready = Self.readyChanges(pending, nowMs: nowMs)
            for ev in ready {
                readyByCandidate[CandidateWindow(idx: idx, window: ev.window), default: []].append(ev)
            }
        }
        if retiredPackageRoot {
            save()
        }

        let orderedCandidates = readyByCandidate.keys.sorted { lhs, rhs in
            if lhs.window != rhs.window { return lhs.window > rhs.window }
            return lhs.idx < rhs.idx
        }

        for candidate in orderedCandidates {
            let idx = candidate.idx
            let targetWindow = candidate.window
            let rootPath = ledger.folders[idx].path
            let bookmark = ledger.folders[idx].bookmark
            let canonicalRoot = FolderSourceClassify.canonicalPath(rootPath)

            var windowEvents = readyByCandidate[candidate] ?? []
            if let alone = Self.stuckNote(in: windowEvents, pending: ledger.folders[idx].pending) {
                windowEvents = [alone]
            }

            var items: [FolderSegmentUpload.Item] = []
            var partCount = 0
            var chunkBytes: Int64 = 0
            // Names of the notes left out of this upload: a later change to one can't go without it.
            var leftOut: Set<String> = []

            for ev in windowEvents {
                guard items.count < FolderSourceWireConstants.maxFileLines else { break }
                let names = ev.isInOrder ? ev.names : []
                guard leftOut.isDisjoint(with: ev.followsNoteText ? ev.names : names) else {
                    leftOut.formUnion(names)
                    continue
                }

                let absPath = (rootPath as NSString).appendingPathComponent(ev.relPath)
                if ev.verb != .removed {
                    // A failed probe can also mean an unavailable folder. Let a complete scan
                    // reconcile removals, and keep other available items moving.
                    // Details-only deliveries and notes do not need local bytes, so dataless placeholders can send.
                    guard let probe = reader.probeFile(path: absPath, rootPath: rootPath, bookmark: bookmark),
                          probe.isRegular,
                          !ev.needsItsFile || !probe.isDataless else {
                        leftOut.formUnion(names)
                        continue
                    }
                }
                if ev.delivery == .content && ev.verb != .removed {
                    if partCount >= FolderSourceWireConstants.maxCompanionParts {
                        leftOut.formUnion(names)
                        continue
                    }
                    let estimatedSize = max(0, ev.sizeBytes ?? 0)
                    if partCount > 0 && chunkBytes + estimatedSize > FolderSourceWireConstants.maxChunkPayloadBytes {
                        leftOut.formUnion(names)
                        continue
                    }
                    let ext = (ev.fileExtension ?? "").lowercased()
                    let imageConversion = supported.imageConversion(for: ev.kind, extension: ext)
                    partCount += 1
                    chunkBytes += estimatedSize
                    items.append(FolderSegmentUpload.Item(
                        eventID: ev.id,
                        verb: ev.verb,
                        path: ev.relPath,
                        previousPath: ev.previousPath,
                        at: ev.atRFC3339,
                        observedAt: ev.observedRFC3339,
                        alreadyThere: ev.alreadyThere,
                        fileType: ev.fileExtension,
                        sizeBytes: ev.sizeBytes,
                        createdAt: ev.createdRFC3339,
                        modifiedAt: ev.modifiedRFC3339,
                        kindHint: ev.kind.kindHint,
                        platform: ev.platform,
                        sourcePath: absPath,
                        canonicalRoot: canonicalRoot,
                        expectedSHA256: ev.contentHash,
                        inlineNoteData: ev.inlineNoteText.map { Data($0.utf8) },
                        imageConversion: imageConversion
                    ))
                } else {
                    items.append(FolderSegmentUpload.Item(
                        eventID: ev.id,
                        verb: ev.verb,
                        path: ev.relPath,
                        previousPath: ev.previousPath,
                        at: ev.atRFC3339,
                        observedAt: ev.observedRFC3339,
                        alreadyThere: ev.alreadyThere,
                        fileType: ev.fileExtension,
                        sizeBytes: ev.sizeBytes,
                        createdAt: ev.createdRFC3339,
                        modifiedAt: ev.modifiedRFC3339,
                        kindHint: nil,
                        platform: ev.platform,
                        sourcePath: nil,
                        canonicalRoot: nil,
                        expectedSHA256: nil,
                        imageConversion: .none
                    ))
                }
            }

            if !items.isEmpty {
                let folder = ledger.folders[idx]
                uploadingFolderID = folder.id
                return FolderSegmentUpload(
                    folderID: folder.id,
                    folderName: folder.name,
                    rootPath: rootPath,
                    bookmark: bookmark,
                    facet: folder.facet,
                    kinds: folder.kinds,
                    day: targetWindow.day,
                    segment: targetWindow.segment,
                    items: items
                )
            }
        }

        return nil
    }

    func canSend(_ upload: FolderSegmentUpload) -> Bool {
        guard let folder = ledger.folders.first(where: { $0.id == upload.folderID }),
              folder.canDeliver, folder.attention == nil, !softwarePackagesRechecking.contains(folder.id),
              folder.path == upload.rootPath,
              folder.kinds == upload.kinds, folder.facet == upload.facet else { return false }
        return stillWaits(upload, in: folder) && upload.items.allSatisfy { item in
            if item.verb == .removed { return true }
            let path = (folder.path as NSString).appendingPathComponent(item.path)
            guard let probe = reader.probeFile(path: path, rootPath: folder.path, bookmark: folder.bookmark) else { return false }
            return probe.isRegular && (!item.requiresLocalBytes || !probe.isDataless)
        }
    }

    /// Whether each change in an upload still waits as it was when the upload was prepared: the same
    /// one can since have become details only, or another kind.
    private func stillWaits(_ upload: FolderSegmentUpload, in folder: FolderRecord) -> Bool {
        guard !softwarePackagesRechecking.contains(folder.id) else { return false }
        let waiting = Dictionary(folder.pending.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return upload.items.allSatisfy { item in
            guard let ev = waiting[item.eventID], ev.verb == item.verb else { return false }
            guard item.verb != .removed else { return true }
            guard item.carriesContent == (ev.delivery == .content) else { return false }
            guard item.carriesContent else { return true }
            return ev.contentHash == item.expectedSHA256 && ev.kind.kindHint == item.kindHint
                && (!ev.isPhotoContent || sendsPhotoBytes(folder))
        }
    }

    /// Lets go of an upload that didn't leave because its changes no longer wait as they did.
    /// Returns false when they still do, so that it is a failed try like any other.
    func dropIfStale(_ upload: FolderSegmentUpload) -> Bool {
        if let folder = ledger.folders.first(where: { $0.id == upload.folderID }), stillWaits(upload, in: folder) {
            return false
        }
        uploadingFolderID = nil
        return true
    }

    /// Record the journal's answer for one delivered segment chunk.
    func recordAnswer(_ answer: FolderDeliveryAnswer, for upload: FolderSegmentUpload, now: Date) async {
        uploadingFolderID = nil
        guard let idx = ledger.folders.firstIndex(where: { $0.id == upload.folderID }) else { return }
        let nowMs = Self.ms(now)
        // An unsent addition may have kept its date while its bytes changed.
        let pending = Dictionary(ledger.folders[idx].pending.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let matching = upload.items.filter { item in
            guard let event = pending[item.eventID], event.verb == item.verb else { return false }
            if item.verb == .removed { return true }
            guard item.carriesContent == (event.delivery == .content) else { return false }
            return !item.carriesContent || item.expectedSHA256 == event.contentHash
        }
        guard !matching.isEmpty else { return }
        let uploadedIDs = Set(matching.map(\.eventID))
        let uploadedPaths = Set(matching.map(\.path))

        switch answer {
        case .delivered(let localFallback):
            applyDelivered(idx: idx, uploadedIDs: uploadedIDs, serverRefused: [], localFallback: Set(localFallback), nowMs: nowMs)
            let releases = collectReadyCloudReleases(idx: idx, candidates: uploadedPaths)
            save()
            scheduleCloudReleases(releases)
            await onDelivered()

        case .deliveredWithRefused(let serverRefused, let localFallback):
            applyDelivered(idx: idx, uploadedIDs: uploadedIDs, serverRefused: Set(serverRefused), localFallback: Set(localFallback), nowMs: nowMs)
            let releases = collectReadyCloudReleases(idx: idx, candidates: uploadedPaths)
            save()
            scheduleCloudReleases(releases)
            await onDelivered()

        case .allFilesRefused(let refusedPaths):
            let refused = Set(refusedPaths)
            let targets = refused.isEmpty ? uploadedPaths : refused.intersection(uploadedPaths)
            degradeToDetailsOnly(idx: idx, uploadedIDs: uploadedIDs, refusedPaths: targets)
            let releases = collectReadyCloudReleases(idx: idx, candidates: targets)
            save()
            scheduleCloudReleases(releases)

        case .invalid:
            ledger.folders[idx].pending.removeAll { uploadedIDs.contains($0.id) }
            let nonRemovedPaths = Set(matching.filter { $0.verb != .removed }.map(\.path))
            for relPath in uploadedPaths {
                if var tracked = ledger.folders[idx].files[relPath] {
                    if nonRemovedPaths.contains(relPath) {
                        tracked.refusedInvalid = true
                    }
                    if !tracked.deliveredToJournal {
                        // Prevent permanently invalid items from re-downloading in a loop unless modified.
                        tracked.cloudEvaluatedUnwanted = true
                    }
                    ledger.folders[idx].files[relPath] = tracked
                }
            }
            let releases = collectReadyCloudReleases(idx: idx, candidates: uploadedPaths)
            save()
            scheduleCloudReleases(releases)

        case .ahead, .retry:
            for pIdx in ledger.folders[idx].pending.indices where uploadedIDs.contains(ledger.folders[idx].pending[pIdx].id) {
                let tries = ledger.folders[idx].pending[pIdx].tries
                let delay = Self.retryDelaysMs[min(tries, Self.retryDelaysMs.count - 1)]
                ledger.folders[idx].pending[pIdx].tries = tries + 1
                ledger.folders[idx].pending[pIdx].retryAtMs = nowMs + delay
            }
            save()
        }
    }

    private func collectReadyCloudReleases(idx: Int, candidates: Set<String>) -> [CloudReleaseTarget] {
        let remainingContentPaths = Set(
            ledger.folders[idx].pending
                .filter { $0.delivery == .content && $0.verb != .removed }
                .map(\.relPath)
        )
        let rootPath = ledger.folders[idx].path
        let bookmark = ledger.folders[idx].bookmark
        var targets: [CloudReleaseTarget] = []
        for relPath in candidates.sorted() {
            guard var tracked = ledger.folders[idx].files[relPath],
                  tracked.fetchedFromCloud == true,
                  !remainingContentPaths.contains(relPath),
                  tracked.pendingRevisionSaveMs == nil else {
                continue
            }
            tracked.fetchedFromCloud = nil
            ledger.folders[idx].files[relPath] = tracked
            let absPath = (rootPath as NSString).appendingPathComponent(relPath)
            targets.append(CloudReleaseTarget(
                rootPath: rootPath,
                bookmark: bookmark,
                absPath: absPath,
                sizeBytes: tracked.sizeBytes,
                modifiedMs: tracked.modifiedMs
            ))
        }
        return targets
    }

    private func applyDelivered(
        idx: Int,
        uploadedIDs: Set<String>,
        serverRefused: Set<String>,
        localFallback: Set<String>,
        nowMs: Int64
    ) {
        let folderID = ledger.folders[idx].id
        var remaining: [PendingEvent] = []
        var delivered: [PendingEvent] = []
        var backfillCount = 0
        var deliveredTotalIDs: [String] = []

        for var ev in ledger.folders[idx].pending {
            guard uploadedIDs.contains(ev.id) else {
                remaining.append(ev)
                continue
            }
            if serverRefused.contains(ev.relPath) {
                // Journal refused this file's bytes; never resend them unless changed on disk.
                // Count `fallbackToDetails` only once the re-queued details-only line actually lands.
                if let badHash = ev.contentHash {
                    ledger.folders[idx].files[ev.relPath]?.refusedContentHash = badHash
                }
                if ev.delivery == .content {
                    ev.delivery = .metadataOnly
                    ev.contentHash = nil
                    ev.inlineNoteText = nil
                    ev.isFallbackDetailsOnly = true
                    ev.retryAtMs = nil
                    ev.tries = 0
                    remaining.append(ev)
                }
                continue
            }

            if ev.isFallbackDetailsOnly || localFallback.contains(ev.relPath) {
                if let badHash = ev.contentHash {
                    ledger.folders[idx].files[ev.relPath]?.refusedContentHash = badHash
                }
                ledger.folders[idx].fallbackToDetails += 1
            } else if ev.verb != .removed {
                ledger.folders[idx].files[ev.relPath]?.refusedInvalid = nil
                if ev.delivery == .content {
                    ledger.folders[idx].files[ev.relPath]?.refusedContentHash = nil
                }
            }

            delivered.append(ev)
            if ev.backfill { backfillCount += 1 }
            if ev.verb != .removed {
                if ev.verb != .renamed || ev.delivery == .content {
                    ledger.folders[idx].files[ev.relPath]?.deliveredToJournal = true
                }
                if let hash = ev.contentHash, !localFallback.contains(ev.relPath) {
                    ledger.folders[idx].files[ev.relPath]?.lastSentHash = hash
                }
                if ev.kind == .notes, let text = ev.inlineNoteText {
                    ledger.folders[idx].files[ev.relPath]?.lastNoteText = text
                } else if ev.delivery == .content {
                    // The journal has it as something other than the note's text now.
                    ledger.folders[idx].files[ev.relPath]?.lastNoteText = nil
                }
                if ev.kind == .notes {
                    ledger.folders[idx].files[ev.relPath]?.lastNoteMs = ev.eventMs
                }
            }
            deliveredTotalIDs.append("\(folderID):\(ev.id)")
        }
        if !deliveredTotalIDs.isEmpty {
            _ = totals?.applyFolderItems(deliveredTotalIDs)
        }

        ledger.folders[idx].pending = remaining
        for ev in delivered.sorted(by: { $0.eventMs < $1.eventMs }) { ledger.folders[idx].rememberNames(of: ev, noteExtensions: supported.noteExtensions) }
        if !delivered.isEmpty {
            ledger.folders[idx].deliveredTotal += delivered.count
            ledger.folders[idx].lastAddedMs = nowMs
        }
        if backfillCount > 0 {
            ledger.folders[idx].backfillDone += backfillCount
        }
        let activeCloudWaiting = (ledger.folders[idx].mode == .on && ledger.folders[idx].attention == nil && ledger.folders[idx].downloadsFromCloudOn)
            ? (ledger.folders[idx].cloudWaiting ?? 0)
            : 0
        if !ledger.folders[idx].pending.contains(where: \.backfill) && activeCloudWaiting == 0 {
            ledger.folders[idx].backfillDone = 0
        }
    }

    private func degradeToDetailsOnly(idx: Int, uploadedIDs: Set<String>, refusedPaths: Set<String>) {
        var remaining: [PendingEvent] = []
        for var ev in ledger.folders[idx].pending {
            guard uploadedIDs.contains(ev.id) else {
                remaining.append(ev)
                continue
            }
            if refusedPaths.contains(ev.relPath) {
                if let badHash = ev.contentHash {
                    ledger.folders[idx].files[ev.relPath]?.refusedContentHash = badHash
                }
                if ev.delivery == .content {
                    ev.delivery = .metadataOnly
                    ev.contentHash = nil
                    ev.inlineNoteText = nil
                    ev.isFallbackDetailsOnly = true
                    ev.retryAtMs = nil
                    ev.tries = 0
                    remaining.append(ev)
                }
            } else {
                remaining.append(ev)
            }
        }
        ledger.folders[idx].pending = remaining
    }

    // MARK: - Snapshots

    func snapshot(
        paired: Bool,
        ownerPaused: Bool,
        journalNeedsUpdate: Bool,
        facets: [FolderFacet],
        facetsState: FolderFacetsState,
        cloudHoldReason: FolderCloudHoldReason? = nil,
        now: Date? = nil
    ) -> FoldersSnapshot {
        let nowMs = Self.ms(now ?? Date())
        let home = reader.homePath()
        let summaries: [FolderSummary] = ledger.folders.map { f in
            let state: DeckStateWord
            if f.mode == .settingUp {
                state = .settingUp
            } else if f.attention != nil {
                state = .needsAttention
            } else if f.mode == .off {
                state = .off
            } else if f.mode == .paused || ownerPaused {
                state = .paused
            } else {
                state = .on
            }
            let waitingBackfill = f.pending.count(where: \.backfill)
            let cloudWaiting = f.cloudWaiting ?? 0
            let activeCloudWaiting = (f.mode == .on && f.attention == nil && f.downloadsFromCloudOn) ? cloudWaiting : 0
            let backfillRemaining = waitingBackfill + activeCloudWaiting
            let preview = previews[f.id] ?? FolderPreviewSummary(span: f.span)
            let effectiveHold: FolderCloudHoldReason? = (activeCloudWaiting > 0 && !ownerPaused) ? cloudHoldReason : nil
            let pState = f.photoPathOptedIn ? loadPhotoSyncState(folderID: f.id) : nil
            let folderDeliverable = f.canDeliver
                && f.attention == nil
                && !journalNeedsUpdate
                && !reader.isPackageDirectory(path: FolderSourceClassify.canonicalPath(f.path), bookmark: f.bookmark)
            let sealedPending = folderDeliverable
                ? f.pending.count(where: { $0.windowEndMs <= nowMs })
                : 0
            let activePhotos = f.mode != .off && f.sharedPhotoPathActive && pState?.lastStatus?.state != "off"
            let eligiblePhotos = activePhotos ? (pState?.eligibleWantedCount ?? 0) : 0
            let sealedPhotoWaiting = (folderDeliverable && f.mode == .on && folderPhotosCapabilityListed == true
                && pState?.lastStatus?.state != "paused") ? eligiblePhotos : 0
            let holdsCopies = eligiblePhotos > sealedPhotoWaiting && folderPhotosCapabilityListed != false
            let photosHeld = holdsPhotos(f) ? photosWaitingForAnswer[f.id] ?? 0 : 0
            let waiting = f.pending.count + photosHeld
            let awaitingReturningSetup = f.mode == .settingUp && f.returning
                && sealedPending == 0 && sealedPhotoWaiting == 0
            let cloudWaitingToFetch = f.mode != .settingUp && f.mode != .off
                && f.downloadsFromCloudOn && cloudWaiting > 0
            let hasRefusedPhoto = activePhotos && eligiblePhotos < (pState?.pendingWanted.count ?? 0)
            let hasRefusedItem = f.mode != .off && (
                hasRefusedPhoto
                    || f.cantRead > 0
                    || f.files.values.contains { !$0.isExcludedSoftwarePackage && ($0.refusedContentHash != nil || $0.refusedInvalid == true) }
            )
            return FolderSummary(
                id: f.id,
                name: f.name,
                path: f.path,
                displayPath: FolderSourceClassify.displayPath(f.path, homePath: home),
                mode: f.mode,
                state: state,
                attention: f.attention,
                kinds: f.kinds,
                facet: f.facet,
                span: f.span,
                returning: f.returning,
                widening: f.widening,
                overlap: f.overlap,
                preview: preview,
                backfillDone: backfillRemaining > 0 ? f.backfillDone : 0,
                backfillTotal: backfillRemaining > 0 ? f.backfillDone + backfillRemaining : nil,
                waiting: waiting,
                sealedWaiting: sealedPending + sealedPhotoWaiting,
                holdsBack: f.mode != .off && (
                    holdsCopies
                        || photosHeld > 0
                        || (!folderDeliverable && waiting > 0)
                        || awaitingReturningSetup
                        || cloudWaitingToFetch
                ),
                deliveredTotal: f.deliveredTotal,
                lastAddedAt: f.lastAddedMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) },
                lastCheckedAt: f.lastCheckedMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) },
                cantRead: f.cantRead,
                fallbackToDetails: f.fallbackToDetails,
                pausedByMac: f.mode == .on && ownerPaused && f.attention == nil,
                cloudProvider: reader.cloudProvider(for: f.path),
                downloadsFromCloud: f.downloadsFromCloudOn,
                cloudWaiting: cloudWaiting,
                cloudWaitingBytes: f.cloudWaitingBytes ?? 0,
                cloudHoldReason: effectiveHold,
                photoPathOptedIn: f.photoPathOptedIn,
                photoHistoryOptedIn: f.photoHistoryOptedIn,
                photoInterpretation: f.photoInterpretation,
                keepOriginals: f.keepOriginals,
                hasHeldOutPhotoHistory: pState?.hasHeldOutPhotoHistory == true || f.photoInventoryOwed == true,
                olderPhotoHistoryScanned: pState?.olderPhotoHistoryScanned ?? false,
                recognizedExport: pState?.lastStatus?.recognizedExport ?? pState?.recognizedExport,
                photoStatus: pState?.statusSummary,
                hasRefusedPhoto: hasRefusedPhoto,
                hasRefusedItem: hasRefusedItem,
                includeSoftwarePackages: f.includesSoftwarePackages,
                excludedPackages: f.excludedPackagesList,
                softwarePackagesRechecking: softwarePackagesRechecking.contains(f.id)
            )
        }
        let busy = paired && !ownerPaused && ledger.folders.contains { f in
            guard f.canDeliver,
                  f.attention == nil,
                  !softwarePackagesRechecking.contains(f.id),
                  !f.pending.isEmpty
            else { return false }
            let pending = sendsPhotoBytes(f) ? f.pending : f.pending.filter { !$0.isPhotoContent }
            guard !Self.readyChanges(pending, nowMs: nowMs).isEmpty else { return false }
            return !reader.isPackageDirectory(path: FolderSourceClassify.canonicalPath(f.path), bookmark: f.bookmark)
        }
        var snapshot = FoldersSnapshot.compose(
            folders: summaries,
            paired: paired,
            ownerPaused: ownerPaused,
            journalNeedsUpdate: journalNeedsUpdate,
            folderPhotosCapabilityListed: folderPhotosCapabilityListed,
            facets: facets,
            facetsState: facetsState,
            busy: busy
        )
        snapshot.isRetryOwed = isRetryOwed
        snapshot.isChoiceUnsaved = isListChoiceUnsaved || !unsavedPhotoChoices.isEmpty
        return snapshot
    }

    func folderPaths() -> [(id: String, path: String, name: String)] {
        ledger.folders.map { ($0.id, $0.path, $0.name) }
    }

    func hasWorkNeedingServer() -> Bool {
        ledger.folders.contains { $0.mode != .off || !$0.pending.isEmpty }
            || !pendingPhotoTurnOffIDs().isEmpty
    }

    func hasPendingUploads() -> Bool {
        ledger.folders.contains {
            $0.canDeliver
                && $0.attention == nil
                && !$0.pending.isEmpty
                && !reader.isPackageDirectory(path: FolderSourceClassify.canonicalPath($0.path), bookmark: $0.bookmark)
        }
    }

    // MARK: - Persistence & helpers

    func photoSyncStateURL(for folderID: String) -> URL {
        directory
            .appendingPathComponent("photos", isDirectory: true)
            .appendingPathComponent("\(folderID).json")
    }

    /// Where photo state that made no sense is kept.
    private func unreadPhotoStateURL(for folderID: String) -> URL {
        photoSyncStateURL(for: folderID).appendingPathExtension("unread")
    }

    private enum SavedPhotoState {
        case state(FolderPhotoSyncState)
        case missing
        /// There, but it can't be read right now.
        case unavailable
        /// Read, and it makes no sense.
        case broken
    }

    private func savedPhotoState(folderID: String) -> SavedPhotoState {
        let data: Data
        do {
            data = try Data(contentsOf: photoSyncStateURL(for: folderID))
        } catch CocoaError.fileReadNoSuchFile {
            return .missing
        } catch {
            return .unavailable
        }
        guard var decoded = try? JSONDecoder().decode(FolderPhotoSyncState.self, from: data),
              decoded.schema == FolderPhotoSyncState.currentSchema else { return .broken }
        for cid in Array(decoded.pendingWanted.keys) {
            let valid = decoded.items[cid].map { $0.syncedRevision != nil && !$0.reprobeRequired } ?? false
            if !valid {
                decoded.pendingWanted[cid]?.boundRevision = nil
            }
        }
        return .state(decoded)
    }

    /// An opted-in folder's photo state. `nil` when it has none yet, or while it can't be read: then
    /// its photos wait, and the next look reads it again.
    private func loadPhotoSyncState(folderID: String) -> FolderPhotoSyncState? {
        if let cached = photoStates[folderID] { return cached }
        guard let idx = ledger.folders.firstIndex(where: { $0.id == folderID }),
              ledger.folders[idx].photoPathOptedIn else { return nil }
        switch savedPhotoState(folderID: folderID) {
        case .state(let state):
            photoStates[folderID] = state
            return state
        case .unavailable:
            return nil
        case .missing:
            // A folder has none before its setup is confirmed with photos on.
            guard ledger.folders[idx].mode != .settingUp, ledger.folders[idx].kinds.photos else { return nil }
        case .broken:
            let aside = unreadPhotoStateURL(for: folderID)
            try? FileManager.default.removeItem(at: aside)
            guard (try? moveFile(photoSyncStateURL(for: folderID), aside)) != nil else { return nil }
        }
        return replaceLostPhotoState(idx: idx)
    }

    /// Which photos were held out isn't known any more, so everything there is until the owner asks
    /// for older photos. The journal keeps the choices it already has.
    private func replaceLostPhotoState(idx: Int) -> FolderPhotoSyncState {
        let folderID = ledger.folders[idx].id
        Logger.upload.error("Folder photo state was lost")
        var state = Self.newPhotoState()
        state.optInExistingFolder(existing: knownFiles(ledger.folders[idx]))
        state.initialSetupSent = true
        state.initialSeedUnconfirmed = true
        ledger.folders[idx].photoInventoryOwed = true
        bumpPhotoStateEpoch(for: folderID)
        photoStates[folderID] = state
        save()
        savePhotoSyncState(state, folderID: folderID)
        return state
    }

    /// The journal can remember photo ids from an earlier state of the same folder, so new ones start
    /// past any it may know.
    private static func newPhotoState() -> FolderPhotoSyncState {
        var state = FolderPhotoSyncState()
        state.nextSeq = UInt64(max(1, ms(Date())))
        return state
    }

    @discardableResult
    private func savePhotoSyncState(_ state: FolderPhotoSyncState, folderID: String) -> Bool {
        guard writePhotoSyncState(state, folderID: folderID) else {
            unsavedPhotoStates.insert(folderID)
            return false
        }
        unsavedPhotoStates.remove(folderID)
        unsavedPhotoChoices.remove(folderID)
        return true
    }

    /// Saves the photo part of a choice the owner made.
    @discardableResult
    private func savePhotoChoice(_ state: FolderPhotoSyncState, folderID: String) -> Bool {
        let isSaved = savePhotoSyncState(state, folderID: folderID)
        if !isSaved { unsavedPhotoChoices.insert(folderID) }
        return isSaved
    }

    private func writePhotoSyncState(_ state: FolderPhotoSyncState, folderID: String) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(state) else { return false }
        let url = photoSyncStateURL(for: folderID)
        let parent = url.deletingLastPathComponent()
        let temp = parent.appendingPathComponent(".\(folderID).\(UUID().uuidString).tmp")
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            try data.write(to: temp, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: url)
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: temp)
            return false
        }
    }

    private func letGoOfPhotoState(folderID: String) {
        photoStates.removeValue(forKey: folderID)
        unsavedPhotoStates.remove(folderID)
        unsavedPhotoChoices.remove(folderID)
        photoStatesLetGo.insert(folderID)
    }

    private func deletePhotoStatesLetGo() {
        let inUse = Set(ledger.folders.lazy.filter(\.photoPathOptedIn).map(\.id))
        for folderID in photoStatesLetGo.subtracting(inUse) {
            try? FileManager.default.removeItem(at: photoSyncStateURL(for: folderID))
            try? FileManager.default.removeItem(at: unreadPhotoStateURL(for: folderID))
        }
        photoStatesLetGo = []
    }

    private enum SavedLedger {
        case ledger(Ledger)
        /// There is none yet.
        case missing
        case fault(ListFault)
    }

    private static func readLedger(at url: URL) -> SavedLedger {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return .missing
        } catch {
            Logger.upload.error("Folder ledger not read: \(describe(error), privacy: .public)")
            return .fault(.unreadable)
        }
        do {
            let decoded = try JSONDecoder().decode(Ledger.self, from: data)
            if decoded.v == ledgerVersion { return .ledger(decoded) }
            Logger.upload.error("Folder ledger has version \(decoded.v), expected \(ledgerVersion)")
        } catch {
            Logger.upload.error("Folder ledger makes no sense: \(describe(error), privacy: .public)")
        }
        return .fault(.unusable)
    }

    private static func openList(
        in directory: URL
    ) -> (ledger: Ledger, fault: ListFault?, filesToReadAgain: [String: Set<String>]) {
        var ledger = Ledger(v: ledgerVersion, folders: [])
        switch readLedger(at: directory.appendingPathComponent(ledgerFileName)) {
        case .ledger(let saved):
            ledger = saved
        case .missing:
            return (ledger, nil, [:])
        case .fault(let fault):
            return (ledger, fault, [:])
        }
        var filesToReadAgain: [String: Set<String>] = [:]
        for index in ledger.folders.indices {
            ledger.folders[index].applyKindChoices()
            ledger.folders[index].dropWhatEarlierVersionsLeft()
            let folder = ledger.folders[index]
            guard folder.waitingFilesReadAgain != true else { continue }
            filesToReadAgain[folder.id] = Set(folder.pending.lazy.filter { ev in
                ev.needsItsFile && ev.contentHash != nil
                    && folder.files[ev.relPath].map(ev.isKnown(toMatch:)) != true
            }.map(\.relPath))
        }
        deletePhotoStatesNoFolderHas(ledger, in: directory)
        return (ledger, nil, filesToReadAgain)
    }

    /// The app can stop between saving that a folder is gone and deleting its photo state.
    private static func deletePhotoStatesNoFolderHas(_ ledger: Ledger, in directory: URL) {
        let files = FileManager.default
        // Folders in a list that was set aside still own what is here.
        guard let names = try? files.contentsOfDirectory(atPath: directory.path),
              !names.contains(where: { $0.hasPrefix(setAsideListPrefix) }) else { return }
        let photos = directory.appendingPathComponent("photos", isDirectory: true)
        let inUse = Set(ledger.folders.flatMap { ["\($0.id).json", "\($0.id).json.unread"] })
        for name in (try? files.contentsOfDirectory(atPath: photos.path)) ?? [] {
            guard name.hasSuffix(".json") || name.hasSuffix(".json.unread"), !inUse.contains(name) else { continue }
            try? files.removeItem(at: photos.appendingPathComponent(name))
        }
    }

    /// Whether the next look has something to read or save again.
    var isRetryOwed: Bool {
        listFault == .unreadable || (isSetupOwed && listFault == nil) || isUnsaved || !unsavedPhotoStates.isEmpty
    }

    /// Reads a list that couldn't be read before. True when its folders are back, which then ask the
    /// journal afresh what it takes.
    func readListAgain() -> Bool {
        guard listFault == .unreadable else { return false }
        let opened = Self.openList(in: directory)
        guard opened.fault != .unreadable else { return false }
        (ledger, listFault, filesToReadAgain) = opened
        if listFault == nil {
            rebuildPersistedInventoryThrough()
        }
        folderPhotosCapabilityListed = nil
        // Setup for a new pairing comes first. Sorted as if the folders were still on, a change confirmed
        // before it could be left out by the span chosen in setup.
        if isSetupOwed, listFault == nil { restartFirstSetup() }
        // The app's own list knows fewer kinds than the one this was sorted by.
        if supported.fromJournal { sortWaitingChanges() }
        return listFault == nil
    }

    /// Finishes what couldn't be saved before, and optionally flushes in-memory-only
    /// `inventory.through` advances on clean shutdown.
    func saveWhatIsOwed(flushInventoryThrough: Bool = false) {
        if isSetupOwed, listFault == nil { restartFirstSetup() }
        for id in unsavedPhotoStates {
            if let state = photoStates[id] {
                savePhotoSyncState(state, folderID: id)
            } else {
                unsavedPhotoStates.remove(id)
                unsavedPhotoChoices.remove(id)
            }
        }
        if isUnsaved { save() }
        if flushInventoryThrough && !isUnsaved && listFault == nil {
            let hasUnflushedThrough = ledger.folders.contains { folder in
                folder.inventory?.through != persistedInventoryThroughMs[folder.id]
            }
            if hasUnflushedThrough { save() }
        }
    }

    private func rebuildPersistedInventoryThrough() {
        var next: [String: Int64] = [:]
        for folder in ledger.folders {
            if let through = folder.inventory?.through {
                next[folder.id] = through
            }
        }
        persistedInventoryThroughMs = next
    }

    /// Adding a folder starts a new list when the old one can't be used. Nothing changes if the old one
    /// can't be kept.
    private func startNewList(with folder: FolderRecord) -> Bool {
        ledger.folders = [folder]
        guard writeLedger(settingAsideOldList: true) else {
            ledger.folders = []
            return false
        }
        listFault = nil
        isSetupOwed = false
        clearSetupMark()
        return true
    }

    /// Error domain and code only: a description can carry a path.
    private static func describe(_ error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }

    @discardableResult
    private func save() -> Bool {
        guard listFault == nil else { return false }
        isUnsaved = !writeLedger()
        guard !isUnsaved else { return false }
        isListChoiceUnsaved = false
        clearSetupMark()
        deletePhotoStatesLetGo()
        scheduleCloudReleases([])
        return true
    }

    /// Saves a choice the owner made. It counts from now on either way, and the owner is told while it
    /// isn't saved.
    @discardableResult
    private func saveChoice() -> Bool {
        let isSaved = save()
        if !isSaved { isListChoiceUnsaved = true }
        return isSaved
    }

    private func writeLedger(settingAsideOldList: Bool = false) -> Bool {
        for idx in ledger.folders.indices where ledger.folders[idx].waitingFilesReadAgain != true {
            let folder = ledger.folders[idx]
            let left = filesToReadAgain[folder.id] ?? []
            if !folder.pending.contains(where: { $0.needsItsFile && left.contains($0.relPath) }) {
                ledger.folders[idx].waitingFilesReadAgain = true
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(ledger)
        } catch {
            Logger.upload.error("Folder ledger not encoded: \(Self.describe(error), privacy: .public)")
            return false
        }
        let temp = directory.appendingPathComponent(".ledger.\(UUID().uuidString).tmp")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: temp, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
            if settingAsideOldList {
                try setAsideUnreadLedger(replacingWith: temp)
            } else if FileManager.default.fileExists(atPath: ledgerURL.path) {
                _ = try FileManager.default.replaceItemAt(ledgerURL, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: ledgerURL)
            }
            rebuildPersistedInventoryThrough()
            return true
        } catch {
            Logger.upload.error("Folder ledger not saved: \(Self.describe(error), privacy: .public)")
            try? FileManager.default.removeItem(at: temp)
            return false
        }
    }

    /// Keeps the unread file beside the new one. The new ledger is already on disk at `temp`, and
    /// the old one goes back if the new one can't take its place, so the old bytes are never lost.
    private func setAsideUnreadLedger(replacingWith temp: URL) throws {
        let aside = directory.appendingPathComponent("\(Self.setAsideListPrefix)\(Self.ms(Date())).json")
        var movedAside = false
        do {
            try moveFile(ledgerURL, aside)
            movedAside = true
        } catch CocoaError.fileNoSuchFile {
            // Gone since launch: nothing to keep.
        }
        do {
            try moveFile(temp, ledgerURL)
        } catch {
            if movedAside {
                do {
                    try moveFile(aside, ledgerURL)
                } catch {
                    Logger.upload.error("Unread folder ledger left aside: \(Self.describe(error), privacy: .public)")
                }
            }
            throw error
        }
        if movedAside { Logger.upload.error("Folder ledger that could not be read was kept aside") }
    }

    private static func ms(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000.0).rounded(.towardZero))
    }

    private static func optionalRFC3339(_ ms: Int64, tz: TimeZone) -> String? {
        let stamp = ObsidianStamp(milliseconds: ms, timeZone: tz)
        return stamp.isRepresentable ? stamp.rfc3339 : nil
    }

    private static func windowEndMilliseconds(stamp: ObsidianStamp) -> Int64 {
        let windowSecs = FolderSourceWireConstants.windowSeconds
        let localWallSec = stamp.epochSeconds + Int64(stamp.offsetSeconds)
        let rem = ((localWallSec % windowSecs) + windowSecs) % windowSecs
        let endEpochSec = stamp.epochSeconds + (windowSecs - rem)
        return endEpochSec * 1000
    }

    private static func eventID(folderID: String, relPath: String, verb: FolderActivityVerb, ms: Int64) -> String {
        let seed = "\(folderID)|\(relPath)|\(verb.rawValue)|\(ms)"
        let digest = SHA256.hash(data: Data(seed.utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

extension FolderScannedFile {
    var photoListing: FolderPhotoWalkedFile {
        FolderPhotoWalkedFile(
            relativePath: relativePath,
            inode: inode != 0 ? FolderPhotoInode(device: device, inode: inode) : nil,
            sizeBytes: UInt64(max(0, sizeBytes)),
            mtimeMs: modifiedMs,
            isPlaceholder: isPlaceholder,
            birth: photoBirth,
            onMount: onMount
        )
    }
}

extension FolderPhotoSyncState {
    mutating func reconcileHeldOut(_ walk: FolderWalkResult, inventory: Bool) {
        guard walk.status == .ok, !walk.packagePrefixes.contains("") else { return }
        let whole = walk.complete && walk.deferredPaths.isEmpty
        followHeldOut(walk.files.map(\.photoListing), whole: whole ? walk.mountedDirectories : nil, inventory: inventory)
        guard inventory else { return }
        let held = Set(preOptInExcluded.map(\.relPath))
        for path in walk.deferredPaths.subtracting(held).sorted() {
            preOptInExcluded.append(FolderPhotoPreOptInEntry(relPath: path))
        }
    }

    /// Whether a listing missed nothing. An unplugged volume can leave an empty folder behind, and that
    /// lists without an error, so a held-out file that is gone with its volume says it wasn't all there.
    func sawAllHeldOut(in walk: FolderWalkResult) -> Bool {
        guard walk.complete, !walk.packagePrefixes.contains("") else { return false }
        func folder(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
        let paths = Set(walk.files.map(\.relativePath))
        let folders = Set(paths.map(folder))
        return preOptInExcluded.allSatisfy { entry in
            guard let volume = entry.inode?.device, !paths.contains(entry.relPath) else { return true }
            return walk.volumes.contains(volume) || folders.contains(folder(entry.relPath))
        }
    }
}

private protocol FolderPendingEventBacking {
    func lastAdded(at path: String) -> FolderSourceEngine.PendingEvent?
    func lastWaitingMs(naming path: String) -> Int64?
    mutating func removeReplaced(at path: String, where predicate: (FolderSourceEngine.PendingEvent) -> Bool) -> Bool
    func firstMergeableRenameIndex(at path: String, in window: ObsidianWindow) -> Int?
    func hasOtherInlineNoteText(at path: String, excluding index: Int?) -> Bool
    mutating func mutateEvent(at index: Int, _ body: (inout FolderSourceEngine.PendingEvent) -> Void)
    mutating func append(_ event: FolderSourceEngine.PendingEvent)
}

private struct FolderPendingArrayBacking: FolderPendingEventBacking {
    var events: [FolderSourceEngine.PendingEvent]

    func lastAdded(at path: String) -> FolderSourceEngine.PendingEvent? {
        events.last { $0.relPath == path && $0.verb == .added }
    }

    func lastWaitingMs(naming path: String) -> Int64? {
        events.lazy.filter { $0.isAbout(path) }.map(\.eventMs).max()
    }

    mutating func removeReplaced(at path: String, where predicate: (FolderSourceEngine.PendingEvent) -> Bool) -> Bool {
        let anyTried = events.contains { predicate($0) && $0.tries > 0 }
        events.removeAll(where: predicate)
        return anyTried
    }

    func firstMergeableRenameIndex(at path: String, in window: ObsidianWindow) -> Int? {
        events.indices.first { at in
            events[at].relPath == path && events[at].verb == .renamed && events[at].window == window
                && events[at].tries == 0
                && !events.indices.contains { $0 != at && events[$0].isAbout(path) && events[$0].eventMs >= events[at].eventMs }
        }
    }

    func hasOtherInlineNoteText(at path: String, excluding index: Int?) -> Bool {
        events.indices.contains {
            $0 != index && events[$0].relPath == path && events[$0].inlineNoteText != nil
        }
    }

    mutating func mutateEvent(at index: Int, _ body: (inout FolderSourceEngine.PendingEvent) -> Void) {
        body(&events[index])
    }

    mutating func append(_ event: FolderSourceEngine.PendingEvent) {
        events.append(event)
    }
}

/// Indexed mutable view over a folder's `pending` events for Step 1 renames and Step 2 removals.
/// Tombstones live in `slots`; `compact()` materializes the remaining events in original order.
private struct FolderPendingIndex: FolderPendingEventBacking {
    private var slots: [FolderSourceEngine.PendingEvent?]
    private var byRelPath: [String: [Int]]
    private var byName: [String: [Int]]

    init(_ pending: [FolderSourceEngine.PendingEvent]) {
        self.slots = pending.map { Optional($0) }
        self.byRelPath = Dictionary(minimumCapacity: pending.count)
        self.byName = Dictionary(minimumCapacity: pending.count)
        for (slotIdx, ev) in pending.enumerated() {
            byRelPath[ev.relPath, default: []].append(slotIdx)
            byName[ev.relPath, default: []].append(slotIdx)
            if let prev = ev.previousPath, prev != ev.relPath {
                byName[prev, default: []].append(slotIdx)
            }
        }
    }

    func readsAgain(path: String) -> Bool {
        guard let indices = byRelPath[path] else { return false }
        return indices.contains { slots[$0]?.needsItsFile == true }
    }

    func hasAny(at path: String) -> Bool {
        guard let indices = byRelPath[path] else { return false }
        return indices.contains { slots[$0] != nil }
    }

    func firstRename(at path: String) -> FolderSourceEngine.PendingEvent? {
        guard let indices = byRelPath[path] else { return nil }
        for slotIdx in indices {
            if let ev = slots[slotIdx], ev.verb == .renamed {
                return ev
            }
        }
        return nil
    }

    mutating func takeNonRemoved(at path: String) -> [FolderSourceEngine.PendingEvent] {
        guard let indices = byRelPath[path] else { return [] }
        var taken: [FolderSourceEngine.PendingEvent] = []
        for slotIdx in indices {
            if let ev = slots[slotIdx], ev.verb != .removed {
                taken.append(ev)
                slots[slotIdx] = nil
            }
        }
        return taken
    }

    func lastAdded(at path: String) -> FolderSourceEngine.PendingEvent? {
        guard let indices = byRelPath[path] else { return nil }
        for slotIdx in indices.reversed() {
            if let ev = slots[slotIdx], ev.verb == .added {
                return ev
            }
        }
        return nil
    }

    func lastWaitingMs(naming path: String) -> Int64? {
        guard let indices = byName[path] else { return nil }
        var maxMs: Int64?
        for slotIdx in indices {
            guard let ev = slots[slotIdx] else { continue }
            maxMs = maxMs.map { max($0, ev.eventMs) } ?? ev.eventMs
        }
        return maxMs
    }

    mutating func removeReplaced(
        at path: String,
        where predicate: (FolderSourceEngine.PendingEvent) -> Bool
    ) -> Bool {
        guard let indices = byRelPath[path] else { return false }
        var anyTried = false
        for slotIdx in indices {
            guard let ev = slots[slotIdx], predicate(ev) else { continue }
            if ev.tries > 0 { anyTried = true }
            slots[slotIdx] = nil
        }
        return anyTried
    }

    func firstMergeableRenameIndex(at path: String, in window: ObsidianWindow) -> Int? {
        guard let relIndices = byRelPath[path] else { return nil }
        let nameIndices = byName[path] ?? []
        for at in relIndices {
            guard let ev = slots[at], ev.relPath == path, ev.verb == .renamed, ev.window == window, ev.tries == 0 else {
                continue
            }
            let blocked = nameIndices.contains { other in
                other != at && slots[other].map { $0.isAbout(path) && $0.eventMs >= ev.eventMs } == true
            }
            if !blocked { return at }
        }
        return nil
    }

    func hasOtherInlineNoteText(at path: String, excluding index: Int?) -> Bool {
        guard let indices = byRelPath[path] else { return false }
        return indices.contains {
            $0 != index && slots[$0]?.inlineNoteText != nil
        }
    }

    mutating func mutateEvent(at index: Int, _ body: (inout FolderSourceEngine.PendingEvent) -> Void) {
        guard var ev = slots[index] else { return }
        body(&ev)
        slots[index] = ev
    }

    mutating func append(_ event: FolderSourceEngine.PendingEvent) {
        let slotIdx = slots.count
        slots.append(event)
        byRelPath[event.relPath, default: []].append(slotIdx)
        byName[event.relPath, default: []].append(slotIdx)
        if let prev = event.previousPath, prev != event.relPath {
            byName[prev, default: []].append(slotIdx)
        }
    }

    func compact() -> [FolderSourceEngine.PendingEvent] {
        slots.compactMap { $0 }
    }
}
