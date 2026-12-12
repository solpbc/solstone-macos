// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! Canonical folder-photo state machine, read/hash counter instrumentation,
//! and wanted-item preparation coordinator shared by desktop folder senders.

use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};

use serde::{Deserialize, Serialize};

use crate::photo_contract::{
    CloudAvailability, CollectionWantedItem, DEFAULT_CHANGES_CHUNK_ITEMS, FolderInterpretation,
    FolderOriginSignal, FolderPhotoCandidate, FolderPhotoConfigureRequest,
    FolderPhotoScanBatchRequest, FolderPhotoScanChangesRequest, FolderPhotoScanFinishRequest,
    FolderPhotoScanStartRequest, MAX_SCAN_BATCH_ITEMS, META_PHOTO_VERSION, MetaPhotoUpload,
    MetadataAck, ORIGINAL_MAX_BYTES, PREVIEW_512_MAX_BYTES, PREVIEW_512_MAX_EDGE,
    PREVIEW_SUBMITTED_FILENAME, PhotoCollectionRef, PhotoCollectionState, PhotoCollectionStatus,
    PhotoDeliveryMode, PixelReceiptAck, RangeSpec, RecognizedExportHint, RenditionIdentity,
    RenditionKind, SidecarPairingState, WantedNonCopyReport, WantedNonCopyStatus,
    original_submitted_filename,
};
use crate::photo_metadata::{
    ExtractedPhotoMetadata, SidecarMatch, detect_recognized_export, format_epoch_ms_rfc3339,
    is_photo_library_package_path, jpeg_has_metadata_segments, merge_sidecar_xmp,
    pair_xmp_sidecars,
};

const PHOTO_STATE_SCHEMA: u32 = 1;

/// Bounded cadence (in milliseconds) for refreshing `PhotoCollectionStatus`
/// while awaiting owner history confirmation or while the collection is paused.
pub const PHOTO_STATUS_REFRESH_INTERVAL_MS: i64 = 10_000;

/// Thread-safe I/O counters tracking header reads, sidecar reads, full reads,
/// original SHA-256 hashes, remote hydrations, and copy preparations across
/// both the photo edge and local folder I/O helpers.
#[derive(Debug, Default)]
pub struct PhotoIoCounters {
    pub header_reads: AtomicU64,
    pub header_bytes: AtomicU64,
    pub sidecar_reads: AtomicU64,
    pub sidecar_bytes: AtomicU64,
    pub full_reads: AtomicU64,
    pub original_hashes: AtomicU64,
    pub remote_hydrations: AtomicU64,
    pub preview_preparations: AtomicU64,
    pub original_preparations: AtomicU64,
}

/// Immutable point-in-time snapshot of [`PhotoIoCounters`].
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct PhotoIoSnapshot {
    pub header_reads: u64,
    pub header_bytes: u64,
    pub sidecar_reads: u64,
    pub sidecar_bytes: u64,
    pub full_reads: u64,
    pub original_hashes: u64,
    pub remote_hydrations: u64,
    pub preview_preparations: u64,
    pub original_preparations: u64,
}

impl PhotoIoCounters {
    pub fn record_header_read(&self, bytes: u64) {
        self.header_reads.fetch_add(1, Ordering::Relaxed);
        self.header_bytes.fetch_add(bytes, Ordering::Relaxed);
    }

    pub fn record_sidecar_read(&self, bytes: u64) {
        self.sidecar_reads.fetch_add(1, Ordering::Relaxed);
        self.sidecar_bytes.fetch_add(bytes, Ordering::Relaxed);
    }

    pub fn record_full_read(&self) {
        self.full_reads.fetch_add(1, Ordering::Relaxed);
    }

    pub fn record_original_hash(&self) {
        self.original_hashes.fetch_add(1, Ordering::Relaxed);
    }

    pub fn record_remote_hydration(&self) {
        self.remote_hydrations.fetch_add(1, Ordering::Relaxed);
    }

    pub fn record_preview_preparation(&self) {
        self.preview_preparations.fetch_add(1, Ordering::Relaxed);
    }

    pub fn record_original_preparation(&self) {
        self.original_preparations.fetch_add(1, Ordering::Relaxed);
    }

    #[must_use]
    pub fn snapshot(&self) -> PhotoIoSnapshot {
        PhotoIoSnapshot {
            header_reads: self.header_reads.load(Ordering::Relaxed),
            header_bytes: self.header_bytes.load(Ordering::Relaxed),
            sidecar_reads: self.sidecar_reads.load(Ordering::Relaxed),
            sidecar_bytes: self.sidecar_bytes.load(Ordering::Relaxed),
            full_reads: self.full_reads.load(Ordering::Relaxed),
            original_hashes: self.original_hashes.load(Ordering::Relaxed),
            remote_hydrations: self.remote_hydrations.load(Ordering::Relaxed),
            preview_preparations: self.preview_preparations.load(Ordering::Relaxed),
            original_preparations: self.original_preparations.load(Ordering::Relaxed),
        }
    }
}

/// Platform-neutral stat result for a single photo file.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PhotoFileStat {
    Present {
        inode: Option<(u64, u64)>,
        size_bytes: u64,
        mtime_ms: i64,
        resident: bool,
        is_placeholder: bool,
    },
    Missing,
    Unmounted,
    Unavailable,
}

/// Result of bounded header (+ optional sidecar) inspection by the platform edge.
#[derive(Clone, Debug, PartialEq)]
pub enum PhotoEdgeMetadataResult {
    Extracted(Box<ExtractedPhotoMetadata>),
    CloudOnly,
    NotSupportedStill,
    Unavailable,
}

/// Failure modes when preparing pixels for a leased wanted item.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PhotoPrepareFailure {
    Missing,
    Unmounted,
    CloudWaiting,
    RevisionChanged,
    DecodeFailed(String),
    ExceedsMaxBytes,
    Unavailable(String),
}

/// Prepared pixel bytes ready to upload under `POST /app/devices/ingest` (`source = "photos"`).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PreparedPhotoBytes {
    pub bytes: Vec<u8>,
    pub original_sha256: Option<String>,
}

/// Platform edge operations supplied by Linux (`solstone-linux` + `gdk-pixbuf`)
/// or Windows (`solstone-windows` + WIC / Cloud Files).
pub trait PhotoEdge: Send + Sync {
    /// Inspect bounded header metadata and optional unique `.xmp` sidecar
    /// without full pixel decoding, full-file hashing, or unauthorized cloud hydration.
    fn inspect_metadata(
        &self,
        root: &Path,
        rel_path: &str,
        sidecar_path: Option<&str>,
        sidecar_state: SidecarPairingState,
        allow_remote: bool,
    ) -> PhotoEdgeMetadataResult;

    /// Metadata-only existence/size/mtime/residency check (never opens file data).
    fn stat_photo(&self, root: &Path, rel_path: &str) -> PhotoFileStat;

    /// Compute SHA-256 of accessible original bytes on the selected path ONLY.
    fn hash_accessible_original(
        &self,
        root: &Path,
        rel_path: &str,
        max_bytes: u64,
        allow_remote: bool,
    ) -> Result<(String, u64), PhotoPrepareFailure>;

    /// Decode, apply EXIF orientation, downscale to `<= max_edge` (never
    /// upscaling), strip all metadata segments, and encode JPEG `<= max_bytes`.
    fn prepare_preview_512(
        &self,
        root: &Path,
        rel_path: &str,
        max_edge: u32,
        max_bytes: u64,
        allow_remote: bool,
    ) -> Result<Vec<u8>, PhotoPrepareFailure>;

    /// Read exact untouched original bytes (`<= max_bytes`) and return their SHA-256.
    fn read_original_for_upload(
        &self,
        root: &Path,
        rel_path: &str,
        max_bytes: u64,
        allow_remote: bool,
    ) -> Result<PreparedPhotoBytes, PhotoPrepareFailure>;
}

/// One walked file summary passed from the folder walker into photo reconciliation.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct WalkedPhotoFile {
    pub rel_path: String,
    pub inode: Option<(u64, u64)>,
    pub size_bytes: u64,
    pub mtime_ms: i64,
    pub resident: bool,
    pub is_placeholder: bool,
    pub is_screenshot: bool,
    pub extension: Option<String>,
}

/// Request for bounded metadata inspection executed outside the engine lock.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PhotoMetadataProbeRequest {
    pub rel_path: String,
    pub sidecar_path: Option<String>,
    pub sidecar_state: SidecarPairingState,
    pub sidecar_sig: Option<(u64, i64)>,
    pub inode: Option<(u64, u64)>,
    pub size_bytes: u64,
    pub mtime_ms: i64,
    pub resident: bool,
}

/// Completed metadata inspection returned from the bounded I/O gate.
#[derive(Clone, Debug, PartialEq)]
pub struct PhotoMetadataProbeResult {
    pub request: PhotoMetadataProbeRequest,
    pub outcome: PhotoEdgeMetadataResult,
}

/// Pre-opt-in excluded file tracked by both path and optional inode so renames
/// never leak pre-existing files into `scan/changes`.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct PreOptInEntry {
    pub rel_path: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub inode: Option<(u64, u64)>,
}

/// Durable per-photo record held in `state/folders/photos/<folder_id>.json`.
/// Stores zero journal identity.
#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
pub struct TrackedPhotoItem {
    pub candidate_id: String,
    pub rel_path: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub inode: Option<(u64, u64)>,
    pub size_bytes: u64,
    pub mtime_ms: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sidecar_path: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sidecar_sig: Option<(u64, i64)>,
    pub revision: String,
    #[serde(default)]
    pub edited: bool,
    pub candidate: FolderPhotoCandidate,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub synced_revision: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub synced_rel_path: Option<String>,
    #[serde(default)]
    pub synced_availability: Option<CloudAvailability>,
    /// True when the item arrived after an existing-folder opt-in so it travels
    /// via `scan/changes` after the 0-item bootstrap `configure(range: "none")`.
    #[serde(default)]
    pub deferred_post_opt_in: bool,
    /// True when a local disk change or mid-read TOCTOU was detected before the
    /// next walk probed headers; prevents emitting stale metadata until re-probed.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub reprobe_required: bool,
}

/// Persisted pending wanted lease bound to the exact acknowledged local file
/// revision (`synced_revision`) in effect when the lease was recorded.
///
/// Legacy state files written without `bound_revision` deserialize cleanly with
/// `bound_revision: None`, forcing safe `RevisionChanged` recovery before any
/// pixel delivery.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct PendingWantedLease {
    #[serde(flatten)]
    pub item: CollectionWantedItem,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bound_revision: Option<String>,
}

/// Deterministic local revision key distinguishing byte/mtime edits AND unique
/// `.xmp` sidecar updates.
#[must_use]
pub fn build_revision(size_bytes: u64, mtime_ms: i64, sidecar_sig: Option<(u64, i64)>) -> String {
    match sidecar_sig {
        Some((xs, xm)) => format!("sz:{size_bytes}:mt:{mtime_ms}:xmp:{xs}:{xm}"),
        None => format!("sz:{size_bytes}:mt:{mtime_ms}"),
    }
}

/// Whether `rev` (built by [`build_revision`]) has the same image-file
/// `(size_bytes, mtime_ms)` prefix, ignoring any `.xmp` sidecar suffix.
#[must_use]
fn revision_matches_image_file(rev: &str, size_bytes: u64, mtime_ms: i64) -> bool {
    let prefix = format!("sz:{size_bytes}:mt:{mtime_ms}");
    rev == prefix
        || rev
            .strip_prefix(&prefix)
            .is_some_and(|rest| rest.starts_with(":xmp:"))
}

/// Result of preparing a single leased [`CollectionWantedItem`] for delivery.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum WantedPreparationOutcome {
    /// Runtime `collection` (`device_cid`) is not hydrated yet after restart;
    /// hydrate via `status`/`wanted` before attempting upload or non-copy.
    NeedsCollectionHydration,
    /// Folder or mount is offline/unmounted; hold without reporting `gone`.
    HoldOffline,
    /// Ready to upload to `POST /app/devices/ingest` (`source = "photos"`).
    Upload {
        filename: String,
        bytes: Vec<u8>,
        meta_photo: MetaPhotoUpload,
        captured_at: Option<String>,
    },
    /// Report a non-copy status to `POST /app/devices/ingest/folder/photos/non-copy`.
    NonCopy(WantedNonCopyReport),
}

/// Snapshot of one-shot pre-send full-scan spend flags taken before an adapter
/// durably persists state, so persistence failures can roll back cleanly with
/// zero network I/O.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PreSendFullScanSpendSnapshot {
    activate_on_full_scan: bool,
    initial_seed_pending: bool,
    needs_initial_seed_reconcile: bool,
}

/// Persisted per-folder photo synchronization state (zero journal identity).
#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
pub struct PhotoFolderState {
    pub schema: u32,
    pub next_seq: u64,
    #[serde(default)]
    pub items: BTreeMap<String, TrackedPhotoItem>,
    /// Unchanged corrupt/non-still files cached by `(size_bytes, mtime_ms)` so
    /// repeated walks do not re-open or re-read them.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub rejected_headers: BTreeMap<String, (u64, i64)>,
    /// Files present before an existing configured folder opted into the shared
    /// photo path (untouched until the owner explicitly chooses history).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub pre_opt_in_excluded: Vec<PreOptInEntry>,
    /// True once an initial full scan finished cleanly for this pairing.
    #[serde(default)]
    pub scan_completed: bool,
    /// One-shot pre-confirm initial seed intent (`interpretation`, non-default
    /// `keep_originals: true`, `facet`) for the first `POST .../scan/start`.
    /// Durably spent atomically alongside `activate_on_full_scan` before sending
    /// `scan/start` so lost replies and retries never replay initial setup seeds
    /// over journal-side edits on `15.9` or `15.10`/`16.0` journals.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub initial_seed_pending: bool,
    /// Persisted reconciliation marker set atomically when `initial_seed_pending`
    /// is spent before sending `scan/start`, and cleared on `scan/start` ACK or
    /// `POST .../status` reconciliation. If the first `scan/start` never arrived
    /// (`ReadyToSetUp` / `"never_set_up"` with `interpretation == None`), status
    /// reconciliation safely re-arms `initial_seed_pending`.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub needs_initial_seed_reconcile: bool,
    /// True when a full scan (`scan/start -> scan/batch -> scan/finish`) is required.
    #[serde(default = "default_true")]
    pub needs_full_scan: bool,
    /// True when an existing configured folder opted in without history and must
    /// run a 0-item `scan/start -> scan/finish -> configure(initial_range: "none")`
    /// before sending any post-opt-in arrivals via `scan/changes`.
    #[serde(default)]
    pub bootstrap_zero_scan_pending: bool,
    /// True when the owner explicitly re-enabled this folder or its photos on
    /// this device (`activate: true`) to clear a journal `turned_off` tombstone.
    /// Durably spent before sending `scan/start` so lost replies, routine
    /// rescans, and retries send `activate: false` and never resurrect a
    /// journal-side turn-off. Serialized under `owner_reactivate_on_full_scan`
    /// so the ambiguous legacy `activate_on_full_scan` key written by older
    /// pre-hardening builds is ignored on load.
    #[serde(
        default,
        skip_serializing_if = "std::ops::Not::not",
        rename = "owner_reactivate_on_full_scan"
    )]
    pub activate_on_full_scan: bool,
    /// True when a complete walk + bounded metadata probe must finish before
    /// `build_full_scan` may run (prevents sending an empty/stale scan).
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub needs_walk_before_full_scan: bool,
    /// True after the owner explicitly requested scanning held-out older photos
    /// (`ScanOlderPhotoHistory`) until the journal confirms a historical range.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub older_photo_history_scan_requested: bool,
    /// Pending conditional future-only `initial_range` (`"none"`) to send once
    /// the full scan completes and live status confirms no range is chosen yet.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pending_initial_range: Option<RangeSpec>,
    /// True when `interpretation` was explicitly changed locally and must be flushed.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub interpretation_dirty: bool,
    /// True when `keep_originals` was explicitly changed locally and must be flushed.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub keep_originals_dirty: bool,
    /// True when `facet` was explicitly changed locally (including a deliberate
    /// named → none clear, which encodes `"facet": null`) and must be flushed.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub facet_dirty: bool,
    /// True when per-folder `paused` state was explicitly changed locally and must be flushed.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub pause_dirty: bool,
    /// Legacy pre-fix field deserialized only to sanitize on upgrade load; never serialized.
    #[serde(default, skip_serializing, rename = "pending_range")]
    legacy_pending_range: Option<RangeSpec>,
    /// Legacy pre-fix field deserialized only to sanitize on upgrade load; never serialized.
    #[serde(default, skip_serializing, rename = "pending_widen_range")]
    legacy_pending_widen_range: Option<RangeSpec>,
    /// Legacy pre-fix field deserialized only to sanitize on upgrade load; never serialized.
    #[serde(default, skip_serializing, rename = "config_dirty")]
    legacy_config_dirty: Option<bool>,
    /// Candidate IDs removed on a complete listing awaiting `scan/changes`.
    #[serde(default, skip_serializing_if = "BTreeSet::is_empty")]
    pub pending_removed_ids: BTreeSet<String>,
    /// Active leased wanted items keyed by `candidate_id`, each bound to the
    /// acknowledged file revision it was issued against. Never cleared by
    /// `MetadataAck`; cleared only by matching `PixelReceiptAck` (`Delivered` / `NotWanted`).
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub pending_wanted: BTreeMap<String, PendingWantedLease>,
    /// Last recognized archive export hint (e.g. Google Takeout), if any.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub recognized_export: Option<RecognizedExportHint>,
    /// Runtime-only server collection identity (`device_cid` + `folder_id`).
    /// Never written to disk (zero journal/device identity in persisted state).
    #[serde(skip)]
    pub runtime_collection: Option<PhotoCollectionRef>,
    /// Runtime-only status snapshot returned by the journal.
    #[serde(skip)]
    pub last_status: Option<PhotoCollectionStatus>,
    /// Runtime-only flag requesting an immediate `POST .../status` refresh after
    /// wanted-response drift (`selection_revision`/`paused`/`range`) or receipt landing.
    #[serde(skip)]
    pub status_refresh_needed: bool,
    /// Runtime-only last `range` echoed by `GET .../wanted`.
    #[serde(skip)]
    pub last_wanted_range: Option<RangeSpec>,
    /// Runtime-only clock timestamp of the last `PhotoCollectionStatus` hydration.
    #[serde(skip)]
    pub last_status_refreshed_ms: Option<i64>,
    /// Runtime-only pause state reported by the journal via `GET .../wanted` or
    /// `PhotoCollectionStatus`. Gates Step 7 local reads/uploads while retaining
    /// leases in `pending_wanted` until the journal unpauses.
    #[serde(skip)]
    pub journal_paused: bool,
    /// Runtime-only backoff deadline after `423 photos_scan_busy` or transient error.
    #[serde(skip)]
    pub retry_after_ms: Option<i64>,
    /// Runtime-only last access state reported via `POST .../status`.
    #[serde(skip)]
    pub last_reported_access: Option<(String, Option<String>)>,
}

fn default_true() -> bool {
    true
}

impl Default for PhotoFolderState {
    fn default() -> Self {
        Self {
            schema: PHOTO_STATE_SCHEMA,
            next_seq: 1,
            items: BTreeMap::new(),
            rejected_headers: BTreeMap::new(),
            pre_opt_in_excluded: Vec::new(),
            scan_completed: false,
            initial_seed_pending: false,
            needs_initial_seed_reconcile: false,
            needs_full_scan: true,
            bootstrap_zero_scan_pending: false,
            activate_on_full_scan: false,
            needs_walk_before_full_scan: false,
            older_photo_history_scan_requested: false,
            pending_initial_range: None,
            interpretation_dirty: false,
            keep_originals_dirty: false,
            facet_dirty: false,
            pause_dirty: false,
            legacy_pending_range: None,
            legacy_pending_widen_range: None,
            legacy_config_dirty: None,
            pending_removed_ids: BTreeSet::new(),
            pending_wanted: BTreeMap::new(),
            recognized_export: None,
            runtime_collection: None,
            last_status: None,
            status_refresh_needed: false,
            last_wanted_range: None,
            last_status_refreshed_ms: None,
            journal_paused: false,
            retry_after_ms: None,
            last_reported_access: None,
        }
    }
}

impl PhotoFolderState {
    /// Load persisted state from JSON bytes, falling back cleanly on corruption
    /// or schema mismatch, sanitizing legacy pre-fix unsent range/widen fields,
    /// and enforcing strict `bound_revision` hygiene on pending leases.
    #[must_use]
    pub fn from_json_bytes(bytes: &[u8]) -> Self {
        let mut state = serde_json::from_slice::<Self>(bytes)
            .ok()
            .filter(|st| st.schema == PHOTO_STATE_SCHEMA)
            .unwrap_or_default();
        let had_legacy_fields = state.legacy_pending_range.is_some()
            || state.legacy_pending_widen_range.is_some()
            || state.legacy_config_dirty.is_some();
        if had_legacy_fields {
            let had_pending_range = state.legacy_pending_range.is_some();
            let had_pending_widen = state.legacy_pending_widen_range.is_some();
            // Discard any unattributed legacy non-"none" pending_range and any
            // legacy pending_widen_range; never infer interpretation/keep_originals/pause
            // dirty flags from coarse legacy config_dirty.
            if (had_pending_range || had_pending_widen || !state.scan_completed)
                && state.pending_initial_range.is_none()
            {
                state.pending_initial_range = Some(RangeSpec::none());
            }
            if state.needs_full_scan && !state.bootstrap_zero_scan_pending {
                state.needs_walk_before_full_scan = true;
            }
            // Never infer explicit photo re-enable activation from legacy state;
            // brand-new collections accept `activate: false` and turned-off
            // tombstones must stay off until explicitly re-enabled by the owner.
            state.activate_on_full_scan = false;
            state.legacy_pending_range = None;
            state.legacy_pending_widen_range = None;
            state.legacy_config_dirty = None;
        }
        for (cid, lease) in &mut state.pending_wanted {
            let has_valid_sync = state
                .items
                .get(cid)
                .is_some_and(|item| item.synced_revision.is_some() && !item.reprobe_required);
            if !has_valid_sync {
                lease.bound_revision = None;
            }
        }
        state
    }

    /// Serialize state for atomic persistence (contains zero journal identity).
    pub fn to_json_bytes(&self) -> Result<Vec<u8>, serde_json::Error> {
        serde_json::to_vec_pretty(self)
    }

    fn alloc_candidate_id(&mut self) -> String {
        let id = format!("fp-{}", self.next_seq);
        self.next_seq = self.next_seq.saturating_add(1);
        id
    }

    /// Prepare a brand-new folder entering the shared photo path: requires a
    /// complete walk + metadata probe before full scan, and queues a conditional
    /// future-only `initial_range: "none"` (never unlocking historical photos).
    /// Leaves `activate_on_full_scan = false` because new collections have no
    /// journal tombstone and accept `activate: false`.
    pub fn prepare_new_folder_setup(&mut self) {
        self.initial_seed_pending = true;
        self.needs_initial_seed_reconcile = false;
        self.bootstrap_zero_scan_pending = false;
        self.needs_full_scan = true;
        self.activate_on_full_scan = false;
        self.needs_walk_before_full_scan = true;
        self.pending_initial_range = Some(RangeSpec::none());
        self.interpretation_dirty = false;
        self.keep_originals_dirty = false;
        self.facet_dirty = false;
        self.older_photo_history_scan_requested = false;
        self.journal_paused = false;
    }

    /// Configure an existing folder opting into the shared photo path without
    /// bringing in pre-existing files. Captures both path and inode of every
    /// pre-existing file so renames cannot leak excluded files into `scan/changes`.
    pub fn opt_in_existing_folder(
        &mut self,
        existing: impl IntoIterator<Item = (String, Option<(u64, u64)>)>,
    ) {
        let mut seen = BTreeSet::new();
        self.pre_opt_in_excluded.clear();
        for (rel_path, inode) in existing {
            if seen.insert(rel_path.clone()) {
                self.pre_opt_in_excluded
                    .push(PreOptInEntry { rel_path, inode });
            }
        }
        self.items.clear();
        self.pending_removed_ids.clear();
        self.pending_wanted.clear();
        self.scan_completed = false;
        self.initial_seed_pending = true;
        self.needs_initial_seed_reconcile = false;
        self.needs_full_scan = true;
        self.bootstrap_zero_scan_pending = true;
        self.activate_on_full_scan = true;
        self.needs_walk_before_full_scan = false;
        self.older_photo_history_scan_requested = false;
        self.pending_initial_range = Some(RangeSpec::none());
        self.interpretation_dirty = false;
        self.keep_originals_dirty = false;
        self.facet_dirty = false;
        self.pause_dirty = false;
        self.runtime_collection = None;
        self.last_status = None;
        self.status_refresh_needed = false;
        self.last_wanted_range = None;
        self.last_status_refreshed_ms = None;
        self.journal_paused = false;
        self.retry_after_ms = None;
        self.last_reported_access = None;
    }

    /// Explicitly scan held-out pre-opt-in older photos (metadata-only) so the
    /// journal can compute history estimates for owner review in the journal UI.
    /// Never sets an explicit historical `range` or `widen_range`.
    pub fn scan_older_photo_history(&mut self) {
        self.pre_opt_in_excluded.clear();
        self.bootstrap_zero_scan_pending = false;
        // Preserve item.deferred_post_opt_in so mid-bootstrap arrivals remain
        // queued for prospective scan/changes after the full scan finishes.
        self.older_photo_history_scan_requested = true;
        self.needs_full_scan = true;
        self.needs_walk_before_full_scan = true;
        self.retry_after_ms = None;
        if !self.scan_completed
            || !self
                .last_status
                .as_ref()
                .is_some_and(PhotoCollectionStatus::has_chosen_range)
        {
            self.pending_initial_range = Some(RangeSpec::none());
        }
    }

    /// Whether pre-opt-in older files are currently held out of photo metadata scanning.
    #[must_use]
    pub fn has_held_out_photo_history(&self) -> bool {
        !self.pre_opt_in_excluded.is_empty()
    }

    /// Whether an owner-initiated metadata-only scan of older photos has finished
    /// and is awaiting journal-side history confirmation.
    #[must_use]
    pub fn older_photo_history_scanned(&self) -> bool {
        self.older_photo_history_scan_requested
            && self.scan_completed
            && !self.needs_full_scan
            && !self.needs_walk_before_full_scan
    }

    /// Whether any conditional bootstrap or locally edited field awaits `POST .../configure`.
    #[must_use]
    pub fn has_pending_configure(&self) -> bool {
        self.pending_initial_range.is_some()
            || self.interpretation_dirty
            || self.keep_originals_dirty
            || self.facet_dirty
            || self.pause_dirty
    }

    /// Whether the folder is in a state where live journal status should refresh
    /// on a bounded cadence (awaiting H range confirmation or paused).
    #[must_use]
    pub fn needs_periodic_status_refresh(&self) -> bool {
        self.scan_completed
            && (self.older_photo_history_scan_requested
                || self.journal_paused
                || self.last_status.as_ref().is_none_or(|st| {
                    !st.has_chosen_range() || st.state == PhotoCollectionState::Paused
                }))
    }

    /// Reset server-side sync cursors on new pairing while preserving owner
    /// opt-in boundaries and local candidate IDs.
    pub fn restart_setup(&mut self) {
        self.scan_completed = false;
        self.initial_seed_pending = true;
        self.needs_initial_seed_reconcile = false;
        self.needs_full_scan = true;
        self.activate_on_full_scan = false;
        self.needs_walk_before_full_scan = !self.bootstrap_zero_scan_pending;
        self.pending_initial_range = Some(RangeSpec::none());
        self.interpretation_dirty = false;
        self.keep_originals_dirty = false;
        self.facet_dirty = false;
        self.older_photo_history_scan_requested = false;
        self.pending_removed_ids.clear();
        self.pending_wanted.clear();
        self.runtime_collection = None;
        self.last_status = None;
        self.status_refresh_needed = false;
        self.last_wanted_range = None;
        self.last_status_refreshed_ms = None;
        self.journal_paused = false;
        self.retry_after_ms = None;
        self.last_reported_access = None;
        for item in self.items.values_mut() {
            item.synced_revision = None;
            item.synced_rel_path = None;
            item.synced_availability = None;
            item.reprobe_required = false;
        }
    }

    /// Hydrate runtime collection reference from any server response
    /// (`scan/start`, `scan/finish`, `scan/changes`, `status`, `configure`, `wanted`).
    pub fn hydrate_collection(&mut self, collection: PhotoCollectionRef) {
        if collection.validate().is_ok() {
            self.runtime_collection = Some(collection);
        }
    }

    /// Record successful `POST .../scan/start`, hydrating `runtime_collection`
    /// and clearing one-shot pre-send activation/seed/reconciliation markers.
    ///
    /// Explicit dirty settings (`interpretation_dirty`, `keep_originals_dirty`,
    /// `facet_dirty`) are intentionally NOT cleared here so explicit device edits
    /// always flow once through `POST .../configure` and clear only on configure ACK.
    pub fn mark_scan_started(&mut self, collection: PhotoCollectionRef) {
        self.hydrate_collection(collection);
        self.initial_seed_pending = false;
        self.needs_initial_seed_reconcile = false;
        self.activate_on_full_scan = false;
    }

    /// Hydrate runtime status and collection reference from a journal status snapshot.
    /// Returns `true` if persisted state changed and should be saved.
    pub fn hydrate_status(&mut self, status: PhotoCollectionStatus) -> bool {
        self.hydrate_collection(status.collection.clone());
        let mut persisted_changed = false;
        if self.needs_initial_seed_reconcile {
            self.needs_initial_seed_reconcile = false;
            if !self.scan_completed
                && status.state == PhotoCollectionState::ReadyToSetUp
                && status.substate == "never_set_up"
                && status.interpretation.is_none()
            {
                self.initial_seed_pending = true;
            }
            persisted_changed = true;
        }
        if status.has_chosen_range() && self.pending_initial_range.take().is_some() {
            persisted_changed = true;
        }
        if status.is_photo_history_opted_in() && self.older_photo_history_scan_requested {
            self.older_photo_history_scan_requested = false;
            persisted_changed = true;
        }
        self.journal_paused = status.state == PhotoCollectionState::Paused;
        self.status_refresh_needed = false;
        self.last_status = Some(status);
        persisted_changed
    }

    /// Record acknowledgment of a `POST .../configure` call, clearing only dirty
    /// flags whose sent values still match the current desired local state, and
    /// unconditionally clearing `pending_initial_range` when `sent.initial_range`
    /// was supplied (failing closed without fallback on older pre-15.10.0 journals).
    pub fn mark_configure_applied(
        &mut self,
        sent: &FolderPhotoConfigureRequest,
        current_interpretation: FolderInterpretation,
        current_keep_originals: bool,
        current_facet: Option<&str>,
        current_paused: bool,
        status: PhotoCollectionStatus,
    ) {
        if sent.initial_range.is_some() {
            self.pending_initial_range = None;
        }
        if sent.interpretation == Some(current_interpretation) {
            self.interpretation_dirty = false;
        }
        if sent.keep_originals == Some(current_keep_originals) {
            self.keep_originals_dirty = false;
        }
        let normalized_facet = current_facet.map(str::trim).filter(|s| !s.is_empty());
        if sent.facet.as_ref().map(|opt| opt.as_deref()) == Some(normalized_facet) {
            self.facet_dirty = false;
        }
        if sent.paused == Some(current_paused) {
            self.pause_dirty = false;
        }
        let _ = self.hydrate_status(status);
    }

    /// Return whether `rel_path` is currently held out by `pre_opt_in_excluded`.
    #[must_use]
    pub fn is_pre_opt_in_excluded(&self, rel_path: &str) -> bool {
        self.pre_opt_in_excluded
            .iter()
            .any(|entry| entry.rel_path == rel_path)
    }

    /// Plan bounded metadata probes for a completed walk WITHOUT doing any disk I/O.
    ///
    /// Also updates `pre_opt_in_excluded` renames by inode so renaming a
    /// pre-existing file never leaks it into photo discovery.
    pub fn plan_metadata_probes(
        &mut self,
        all_walked_files: &[WalkedPhotoFile],
        photo_files: &[WalkedPhotoFile],
        allow_remote: bool,
    ) -> Vec<PhotoMetadataProbeRequest> {
        // Track renames of pre-opt-in excluded files via inode before filtering.
        let present_paths: BTreeSet<&str> = all_walked_files
            .iter()
            .map(|f| f.rel_path.as_str())
            .collect();
        let tracked_paths: BTreeSet<&str> =
            self.items.values().map(|i| i.rel_path.as_str()).collect();
        for entry in &mut self.pre_opt_in_excluded {
            if present_paths.contains(entry.rel_path.as_str()) {
                continue;
            }
            if let Some(ino) = entry.inode
                && let Some(renamed) = all_walked_files
                    .iter()
                    .find(|f| f.inode == Some(ino) && !tracked_paths.contains(f.rel_path.as_str()))
            {
                entry.rel_path = renamed.rel_path.clone();
            }
        }

        let all_paths: Vec<&str> = all_walked_files
            .iter()
            .map(|f| f.rel_path.as_str())
            .collect();
        let sidecar_map = pair_xmp_sidecars(&all_paths);
        let sidecar_meta: BTreeMap<&str, (u64, i64)> = all_walked_files
            .iter()
            .filter(|f| f.extension.as_deref() == Some("xmp"))
            .map(|f| (f.rel_path.as_str(), (f.size_bytes, f.mtime_ms)))
            .collect();

        let mut by_path: BTreeMap<&str, &TrackedPhotoItem> = BTreeMap::new();
        let mut by_inode: BTreeMap<(u64, u64), &TrackedPhotoItem> = BTreeMap::new();
        for item in self.items.values() {
            by_path.insert(item.rel_path.as_str(), item);
            if let Some(ino) = item.inode {
                by_inode.insert(ino, item);
            }
        }

        let mut probes = Vec::new();
        for file in photo_files {
            if file.is_screenshot || is_photo_library_package_path(&file.rel_path) {
                continue;
            }
            if self.is_pre_opt_in_excluded(&file.rel_path) {
                continue;
            }
            if self
                .rejected_headers
                .get(&file.rel_path)
                .is_some_and(|&(sz, mt)| sz == file.size_bytes && mt == file.mtime_ms)
            {
                continue;
            }

            let sidecar_match = sidecar_map
                .get(&file.rel_path)
                .cloned()
                .unwrap_or(SidecarMatch::None);
            let sidecar_state = sidecar_match.state();
            let sidecar_path = sidecar_match.unique_path().map(str::to_owned);
            let sidecar_sig = sidecar_path
                .as_deref()
                .and_then(|sp| sidecar_meta.get(sp).copied());

            // Cloud-only / placeholder when remote reads are off: ZERO open, ZERO probe.
            let readable_now = (file.resident && !file.is_placeholder) || allow_remote;
            if !readable_now {
                continue;
            }

            let existing = by_path
                .get(file.rel_path.as_str())
                .copied()
                .or_else(|| file.inode.and_then(|ino| by_inode.get(&ino).copied()));

            if let Some(tracked) = existing {
                let rev = build_revision(file.size_bytes, file.mtime_ms, sidecar_sig);
                let avail_unchanged =
                    tracked.candidate.availability == CloudAvailability::LocalAvailable;
                let sidecar_state_unchanged = tracked.candidate.sidecar == sidecar_state;
                if tracked.revision == rev
                    && avail_unchanged
                    && sidecar_state_unchanged
                    && !tracked.reprobe_required
                {
                    continue;
                }
            }

            probes.push(PhotoMetadataProbeRequest {
                rel_path: file.rel_path.clone(),
                sidecar_path,
                sidecar_state,
                sidecar_sig,
                inode: file.inode,
                size_bytes: file.size_bytes,
                mtime_ms: file.mtime_ms,
                resident: file.resident,
            });
        }
        probes
    }

    /// Reconcile walked files and completed bounded metadata probes into
    /// `PhotoFolderState`. Returns `true` if persisted state changed.
    #[allow(clippy::too_many_arguments)]
    pub fn apply_walk_and_probes(
        &mut self,
        all_walked_files: &[WalkedPhotoFile],
        photo_files: &[WalkedPhotoFile],
        probes: Vec<PhotoMetadataProbeResult>,
        complete_listing: bool,
        downed_submounts: &BTreeSet<String>,
        allow_remote: bool,
    ) -> bool {
        let mut changed = false;

        let all_paths: Vec<&str> = all_walked_files
            .iter()
            .map(|f| f.rel_path.as_str())
            .collect();
        let export_hint = detect_recognized_export(&all_paths);
        if self.recognized_export != export_hint {
            self.recognized_export = export_hint;
            changed = true;
        }

        let sidecar_map = pair_xmp_sidecars(&all_paths);
        let sidecar_meta: BTreeMap<&str, (u64, i64)> = all_walked_files
            .iter()
            .filter(|f| f.extension.as_deref() == Some("xmp"))
            .map(|f| (f.rel_path.as_str(), (f.size_bytes, f.mtime_ms)))
            .collect();

        let probe_by_path: BTreeMap<String, PhotoMetadataProbeResult> = probes
            .into_iter()
            .map(|p| (p.request.rel_path.clone(), p))
            .collect();

        let mut seen_candidate_ids: BTreeSet<String> = BTreeSet::new();
        let mut missing_probe = false;

        for file in photo_files {
            if file.is_screenshot || is_photo_library_package_path(&file.rel_path) {
                continue;
            }
            if self.is_pre_opt_in_excluded(&file.rel_path) {
                continue;
            }

            let sidecar_match = sidecar_map
                .get(&file.rel_path)
                .cloned()
                .unwrap_or(SidecarMatch::None);
            let sidecar_state = sidecar_match.state();
            let sidecar_path = sidecar_match.unique_path().map(str::to_owned);
            let sidecar_sig = sidecar_path
                .as_deref()
                .and_then(|sp| sidecar_meta.get(sp).copied());
            let revision = build_revision(file.size_bytes, file.mtime_ms, sidecar_sig);
            let readable_now = (file.resident && !file.is_placeholder) || allow_remote;

            // Match existing candidate by exact path first, then metadata-only inode (rename).
            let existing_id = self
                .items
                .values()
                .find(|item| item.rel_path == file.rel_path)
                .or_else(|| {
                    let ino = file.inode?;
                    self.items.values().find(|item| item.inode == Some(ino))
                })
                .map(|item| item.candidate_id.clone());

            if let Some(cid) = existing_id {
                seen_candidate_ids.insert(cid.clone());
                let Some(tracked) = self.items.get_mut(&cid) else {
                    continue;
                };
                if tracked.rel_path != file.rel_path {
                    tracked.rel_path = file.rel_path.clone();
                    tracked.candidate.relative_path = file.rel_path.clone();
                    changed = true;
                }
                if tracked.inode != file.inode {
                    tracked.inode = file.inode;
                    changed = true;
                }

                if !readable_now {
                    if tracked.candidate.availability != CloudAvailability::CloudOnly
                        || tracked.revision != revision
                        || tracked.reprobe_required
                    {
                        tracked.size_bytes = file.size_bytes;
                        tracked.mtime_ms = file.mtime_ms;
                        tracked.sidecar_path = sidecar_path;
                        tracked.sidecar_sig = sidecar_sig;
                        tracked.revision = revision.clone();
                        tracked.candidate.availability = CloudAvailability::CloudOnly;
                        tracked.candidate.file_bytes = Some(file.size_bytes);
                        tracked.candidate.file_modified_at =
                            Some(format_epoch_ms_rfc3339(file.mtime_ms));
                        tracked.candidate.revision = Some(revision);
                        tracked.candidate.sidecar = sidecar_state;
                        tracked.reprobe_required = false;
                        changed = true;
                    }
                    continue;
                }

                if let Some(probe) = probe_by_path.get(&file.rel_path) {
                    match &probe.outcome {
                        PhotoEdgeMetadataResult::Extracted(extracted) => {
                            let file_changed = tracked.size_bytes != file.size_bytes
                                || tracked.mtime_ms != file.mtime_ms;
                            if file_changed
                                && tracked.synced_revision.is_some()
                                && tracked.candidate.availability
                                    == CloudAvailability::LocalAvailable
                            {
                                tracked.edited = true;
                            }
                            tracked.size_bytes = file.size_bytes;
                            tracked.mtime_ms = file.mtime_ms;
                            tracked.sidecar_path = sidecar_path;
                            tracked.sidecar_sig = sidecar_sig;
                            tracked.revision = revision.clone();
                            tracked.candidate.revision = Some(revision);
                            tracked.reprobe_required = false;
                            apply_extracted_to_candidate(
                                &mut tracked.candidate,
                                extracted,
                                sidecar_state,
                                file.size_bytes,
                                file.mtime_ms,
                                CloudAvailability::LocalAvailable,
                            );
                            self.rejected_headers.remove(&file.rel_path);
                            changed = true;
                        }
                        PhotoEdgeMetadataResult::CloudOnly => {
                            if tracked.candidate.availability != CloudAvailability::CloudOnly {
                                tracked.candidate.availability = CloudAvailability::CloudOnly;
                                changed = true;
                            }
                            if tracked.revision == revision && tracked.reprobe_required {
                                tracked.reprobe_required = false;
                                changed = true;
                            }
                        }
                        PhotoEdgeMetadataResult::NotSupportedStill => {
                            self.rejected_headers
                                .insert(file.rel_path.clone(), (file.size_bytes, file.mtime_ms));
                            if let Some(removed) = self.items.remove(&cid) {
                                self.pending_wanted.remove(&cid);
                                if removed.synced_revision.is_some()
                                    || removed.synced_rel_path.is_some()
                                {
                                    self.pending_removed_ids.insert(cid);
                                }
                            }
                            changed = true;
                        }
                        PhotoEdgeMetadataResult::Unavailable => {
                            if tracked.candidate.availability != CloudAvailability::Unavailable {
                                tracked.candidate.availability = CloudAvailability::Unavailable;
                                changed = true;
                            }
                            if tracked.revision == revision && tracked.reprobe_required {
                                tracked.reprobe_required = false;
                                changed = true;
                            }
                        }
                    }
                } else {
                    let avail_unchanged =
                        tracked.candidate.availability == CloudAvailability::LocalAvailable;
                    let sidecar_state_unchanged = tracked.candidate.sidecar == sidecar_state;
                    if tracked.revision != revision
                        || !avail_unchanged
                        || !sidecar_state_unchanged
                        || tracked.reprobe_required
                    {
                        missing_probe = true;
                    }
                }
                continue;
            }

            // Skip unchanged corrupt/non-still files already cached in rejected_headers
            // (matching plan_metadata_probes so they never deadlock needs_walk_before_full_scan).
            if self
                .rejected_headers
                .get(&file.rel_path)
                .is_some_and(|&(sz, mt)| sz == file.size_bytes && mt == file.mtime_ms)
            {
                continue;
            }

            // Brand-new photo candidate.
            if !readable_now {
                let cid = self.alloc_candidate_id();
                let mut cand = FolderPhotoCandidate {
                    candidate_id: cid.clone(),
                    item_id: cid.clone(),
                    relative_path: file.rel_path.clone(),
                    media_type: "photo".to_owned(),
                    origin_signal: FolderOriginSignal::None,
                    sidecar: sidecar_state,
                    availability: CloudAvailability::CloudOnly,
                    file_bytes: Some(file.size_bytes),
                    file_modified_at: Some(format_epoch_ms_rfc3339(file.mtime_ms)),
                    revision: Some(revision.clone()),
                    ..FolderPhotoCandidate::default()
                };
                // Never infer photographer or albums from directory path.
                cand.album_ids.clear();
                self.items.insert(
                    cid.clone(),
                    TrackedPhotoItem {
                        candidate_id: cid.clone(),
                        rel_path: file.rel_path.clone(),
                        inode: file.inode,
                        size_bytes: file.size_bytes,
                        mtime_ms: file.mtime_ms,
                        sidecar_path,
                        sidecar_sig,
                        revision,
                        edited: false,
                        candidate: cand,
                        synced_revision: None,
                        synced_rel_path: None,
                        synced_availability: None,
                        deferred_post_opt_in: self.bootstrap_zero_scan_pending,
                        reprobe_required: false,
                    },
                );
                seen_candidate_ids.insert(cid);
                changed = true;
                continue;
            }

            let Some(probe) = probe_by_path.get(&file.rel_path) else {
                missing_probe = true;
                continue;
            };
            match &probe.outcome {
                PhotoEdgeMetadataResult::Extracted(extracted) => {
                    let cid = self.alloc_candidate_id();
                    let mut cand = FolderPhotoCandidate {
                        candidate_id: cid.clone(),
                        item_id: cid.clone(),
                        relative_path: file.rel_path.clone(),
                        media_type: "photo".to_owned(),
                        origin_signal: FolderOriginSignal::None,
                        revision: Some(revision.clone()),
                        ..FolderPhotoCandidate::default()
                    };
                    apply_extracted_to_candidate(
                        &mut cand,
                        extracted,
                        sidecar_state,
                        file.size_bytes,
                        file.mtime_ms,
                        CloudAvailability::LocalAvailable,
                    );
                    self.items.insert(
                        cid.clone(),
                        TrackedPhotoItem {
                            candidate_id: cid.clone(),
                            rel_path: file.rel_path.clone(),
                            inode: file.inode,
                            size_bytes: file.size_bytes,
                            mtime_ms: file.mtime_ms,
                            sidecar_path,
                            sidecar_sig,
                            revision,
                            edited: false,
                            candidate: cand,
                            synced_revision: None,
                            synced_rel_path: None,
                            synced_availability: None,
                            deferred_post_opt_in: self.bootstrap_zero_scan_pending,
                            reprobe_required: false,
                        },
                    );
                    seen_candidate_ids.insert(cid);
                    self.rejected_headers.remove(&file.rel_path);
                    changed = true;
                }
                PhotoEdgeMetadataResult::CloudOnly => {
                    let cid = self.alloc_candidate_id();
                    let cand = FolderPhotoCandidate {
                        candidate_id: cid.clone(),
                        item_id: cid.clone(),
                        relative_path: file.rel_path.clone(),
                        media_type: "photo".to_owned(),
                        origin_signal: FolderOriginSignal::None,
                        sidecar: sidecar_state,
                        availability: CloudAvailability::CloudOnly,
                        file_bytes: Some(file.size_bytes),
                        file_modified_at: Some(format_epoch_ms_rfc3339(file.mtime_ms)),
                        revision: Some(revision.clone()),
                        ..FolderPhotoCandidate::default()
                    };
                    self.items.insert(
                        cid.clone(),
                        TrackedPhotoItem {
                            candidate_id: cid.clone(),
                            rel_path: file.rel_path.clone(),
                            inode: file.inode,
                            size_bytes: file.size_bytes,
                            mtime_ms: file.mtime_ms,
                            sidecar_path,
                            sidecar_sig,
                            revision,
                            edited: false,
                            candidate: cand,
                            synced_revision: None,
                            synced_rel_path: None,
                            synced_availability: None,
                            deferred_post_opt_in: self.bootstrap_zero_scan_pending,
                            reprobe_required: false,
                        },
                    );
                    seen_candidate_ids.insert(cid);
                    changed = true;
                }
                PhotoEdgeMetadataResult::NotSupportedStill => {
                    self.rejected_headers
                        .insert(file.rel_path.clone(), (file.size_bytes, file.mtime_ms));
                    changed = true;
                }
                PhotoEdgeMetadataResult::Unavailable => {}
            }
        }

        // Only a complete listing proves removal; never remove files under downed submounts.
        if complete_listing {
            let disappeared: Vec<String> = self
                .items
                .values()
                .filter(|item| {
                    !seen_candidate_ids.contains(&item.candidate_id)
                        && !downed_submounts
                            .iter()
                            .any(|sub| path_under_dir(&item.rel_path, sub))
                })
                .map(|item| item.candidate_id.clone())
                .collect();
            for cid in disappeared {
                if let Some(removed) = self.items.remove(&cid) {
                    self.pending_wanted.remove(&cid);
                    if removed.synced_revision.is_some() || removed.synced_rel_path.is_some() {
                        self.pending_removed_ids.insert(cid);
                    }
                    changed = true;
                }
            }
            let live_paths: BTreeSet<&str> = all_walked_files
                .iter()
                .map(|f| f.rel_path.as_str())
                .collect();
            let before_rej = self.rejected_headers.len();
            self.rejected_headers
                .retain(|p, _| live_paths.contains(p.as_str()));
            if self.rejected_headers.len() != before_rej {
                changed = true;
            }
            if !missing_probe && self.needs_walk_before_full_scan {
                self.needs_walk_before_full_scan = false;
                changed = true;
            }
        }

        changed
    }

    /// Build requests for a full scan (`scan/start`, chunked `scan/batch`, `scan/finish`).
    /// When `bootstrap_zero_scan_pending` is true, emits an explicit 0-item scan
    /// so post-opt-in arrivals remain queued for `scan/changes` after `configure(range: "none")`.
    #[allow(clippy::too_many_arguments)]
    #[must_use]
    pub fn build_full_scan(
        &self,
        folder_id: &str,
        scan_id: String,
        display_name: &str,
        device_name: &str,
        device_kind: &str,
        interpretation: FolderInterpretation,
        keep_originals: bool,
        facet: Option<&str>,
    ) -> (
        FolderPhotoScanStartRequest,
        Vec<FolderPhotoScanBatchRequest>,
        FolderPhotoScanFinishRequest,
    ) {
        let candidates: Vec<FolderPhotoCandidate> = if self.bootstrap_zero_scan_pending {
            Vec::new()
        } else {
            self.items
                .values()
                .filter(|item| !item.deferred_post_opt_in && !item.reprobe_required)
                .map(|item| item.candidate.clone())
                .collect()
        };
        let total = candidates.len() as u64;
        let seed_initial_defaults = !self.scan_completed && self.initial_seed_pending;
        let start = FolderPhotoScanStartRequest {
            folder_id: folder_id.to_owned(),
            scan_id: Some(scan_id.clone()),
            activate: self.activate_on_full_scan,
            display_name: Some(display_name.to_owned()),
            device_name: Some(device_name.to_owned()),
            device_kind: Some(device_kind.to_owned()),
            access_state: Some("authorized".to_owned()),
            total_items: total,
            // Include `interpretation` on explicit device re-enable too: both 15.9
            // and 15.10+/16.0 treat scan/start `interpretation` as write-if-none,
            // so a rapid TurnOff -> TurnOn after a journal-side turn_off recreates
            // the collection with an interpretation (avoiding 400 on initial_range)
            // without ever overwriting an existing collection's journal-side edits.
            interpretation: (seed_initial_defaults || self.activate_on_full_scan)
                .then_some(interpretation),
            keep_originals: (seed_initial_defaults && !self.keep_originals_dirty && keep_originals)
                .then_some(true),
            facet: (seed_initial_defaults && !self.facet_dirty)
                .then(|| {
                    facet
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                        .map(str::to_owned)
                })
                .flatten(),
            recognized_export: self.recognized_export.clone(),
        };
        let mut batches = Vec::new();
        let mut checked = 0u64;
        for (idx, chunk) in candidates.chunks(MAX_SCAN_BATCH_ITEMS).enumerate() {
            checked = checked.saturating_add(chunk.len() as u64);
            batches.push(FolderPhotoScanBatchRequest {
                folder_id: folder_id.to_owned(),
                scan_id: Some(scan_id.clone()),
                batch_index: idx as u32,
                candidates: chunk.to_vec(),
                items_checked: checked,
            });
        }
        let finish = FolderPhotoScanFinishRequest {
            folder_id: folder_id.to_owned(),
            scan_id: Some(scan_id),
            items_checked: total,
            earliest_item_at: None,
            access_state: Some("authorized".to_owned()),
            waiting_count: self.waiting_count(),
            recognized_export: self.recognized_export.clone(),
        };
        (start, batches, finish)
    }

    /// Apply the one-shot pre-send spend transition for `activate_on_full_scan`
    /// and `initial_seed_pending` (arming `needs_initial_seed_reconcile` when an
    /// initial seed is spent), returning `Some(snapshot)` when the caller MUST
    /// durably persist state before transmitting `scan/start`.
    ///
    /// On persistence error, pass `snapshot` to
    /// [`Self::rollback_pre_send_full_scan_spend`] and abort without network I/O.
    #[must_use]
    pub fn spend_pre_send_full_scan(&mut self) -> Option<PreSendFullScanSpendSnapshot> {
        if !self.activate_on_full_scan && !self.initial_seed_pending {
            return None;
        }
        let snapshot = PreSendFullScanSpendSnapshot {
            activate_on_full_scan: self.activate_on_full_scan,
            initial_seed_pending: self.initial_seed_pending,
            needs_initial_seed_reconcile: self.needs_initial_seed_reconcile,
        };
        self.activate_on_full_scan = false;
        if self.initial_seed_pending {
            self.initial_seed_pending = false;
            self.needs_initial_seed_reconcile = true;
        }
        Some(snapshot)
    }

    /// Restore pre-send full-scan spend flags from `snapshot` when durable
    /// persistence fails before sending `scan/start`.
    pub fn rollback_pre_send_full_scan_spend(&mut self, snapshot: PreSendFullScanSpendSnapshot) {
        self.activate_on_full_scan = snapshot.activate_on_full_scan;
        self.initial_seed_pending = snapshot.initial_seed_pending;
        self.needs_initial_seed_reconcile = snapshot.needs_initial_seed_reconcile;
    }

    /// Record successful completion of a full scan (updating synced revisions
    /// for every candidate that was included in the scan).
    pub fn mark_full_scan_completed(&mut self, status: PhotoCollectionStatus) {
        let was_bootstrap = self.bootstrap_zero_scan_pending;
        let _ = self.hydrate_status(status);
        self.scan_completed = true;
        self.initial_seed_pending = false;
        self.needs_initial_seed_reconcile = false;
        self.needs_full_scan = false;
        self.activate_on_full_scan = false;
        self.bootstrap_zero_scan_pending = false;
        self.pending_removed_ids.clear();
        if !was_bootstrap {
            for item in self.items.values_mut() {
                if !item.deferred_post_opt_in && !item.reprobe_required {
                    item.synced_revision = Some(item.revision.clone());
                    item.synced_rel_path = Some(item.rel_path.clone());
                    item.synced_availability = Some(item.candidate.availability);
                }
            }
        }
    }

    /// Build chunked `scan/changes` requests for unsynced additions, edits,
    /// renames, availability changes, and removals (only when `complete_listing`
    /// is true; never sends non-empty `removed_ids` with `complete_listing = false`).
    #[must_use]
    pub fn build_pending_changes(
        &self,
        folder_id: &str,
        complete_listing: bool,
    ) -> Vec<FolderPhotoScanChangesRequest> {
        if !self.scan_completed
            || self.needs_full_scan
            || self.needs_walk_before_full_scan
            || self.pending_initial_range.is_some()
        {
            return Vec::new();
        }
        let dirty_candidates: Vec<FolderPhotoCandidate> = self
            .items
            .values()
            .filter(|item| {
                !item.reprobe_required
                    && (item.synced_revision.as_deref() != Some(item.revision.as_str())
                        || item.synced_rel_path.as_deref() != Some(item.rel_path.as_str())
                        || item.synced_availability != Some(item.candidate.availability))
            })
            .map(|item| item.candidate.clone())
            .collect();
        let removed: Vec<String> = if complete_listing {
            self.pending_removed_ids.iter().cloned().collect()
        } else {
            Vec::new()
        };
        if dirty_candidates.is_empty() && removed.is_empty() {
            return Vec::new();
        }
        let mut reqs = Vec::new();
        if dirty_candidates.is_empty() {
            reqs.push(FolderPhotoScanChangesRequest {
                folder_id: folder_id.to_owned(),
                added_or_updated: Vec::new(),
                removed_ids: removed,
                complete_listing,
                access_state: Some("authorized".to_owned()),
                waiting_count: self.waiting_count(),
                recognized_export: self.recognized_export.clone(),
            });
            return reqs;
        }
        let chunks: Vec<&[FolderPhotoCandidate]> = dirty_candidates
            .chunks(DEFAULT_CHANGES_CHUNK_ITEMS)
            .collect();
        let last_idx = chunks.len().saturating_sub(1);
        for (i, chunk) in chunks.into_iter().enumerate() {
            reqs.push(FolderPhotoScanChangesRequest {
                folder_id: folder_id.to_owned(),
                added_or_updated: chunk.to_vec(),
                removed_ids: if i == last_idx {
                    removed.clone()
                } else {
                    Vec::new()
                },
                complete_listing: if i == last_idx && !removed.is_empty() {
                    true
                } else {
                    complete_listing
                },
                access_state: Some("authorized".to_owned()),
                waiting_count: self.waiting_count(),
                recognized_export: self.recognized_export.clone(),
            });
        }
        reqs
    }

    /// Record acknowledgment of one `scan/changes` request chunk.
    pub fn mark_changes_applied(
        &mut self,
        req: &FolderPhotoScanChangesRequest,
        status: PhotoCollectionStatus,
    ) {
        let _ = self.hydrate_status(status);
        for cand in &req.added_or_updated {
            if let Some(item) = self.items.get_mut(&cand.candidate_id) {
                item.deferred_post_opt_in = false;
                if !item.reprobe_required
                    && item.revision == cand.revision.as_deref().unwrap_or("")
                    && item.rel_path == cand.relative_path
                {
                    item.synced_revision = Some(item.revision.clone());
                    item.synced_rel_path = Some(item.rel_path.clone());
                    item.synced_availability = Some(cand.availability);
                }
            }
        }
        for removed_id in &req.removed_ids {
            self.pending_removed_ids.remove(removed_id);
        }
    }

    /// Record a full `GET .../wanted` response, flagging `status_refresh_needed`
    /// whenever the journal's live `selection_revision`, `paused`, or `range`
    /// differs from the last cached status snapshot.
    pub fn record_wanted_response(
        &mut self,
        collection: PhotoCollectionRef,
        selection_revision: Option<String>,
        paused: bool,
        range: Option<RangeSpec>,
        wanted: Vec<CollectionWantedItem>,
    ) {
        let status_changed = match self.last_status.as_ref() {
            None => true,
            Some(st) => {
                (selection_revision.is_some() && st.selection_revision != selection_revision)
                    || (paused != (st.state == PhotoCollectionState::Paused))
                    || (range.is_some() && self.last_wanted_range != range)
            }
        };
        if status_changed {
            self.status_refresh_needed = true;
        }
        self.journal_paused = paused;
        if range.is_some() {
            self.last_wanted_range = range;
        }
        self.record_wanted_batch(collection, wanted);
    }

    /// Record leased wanted items from `GET .../wanted`, binding each new
    /// lease to the item's currently acknowledged `synced_revision` while
    /// preserving any existing lease's original binding if the same
    /// `wanted_revision` is re-polled.
    pub fn record_wanted_batch(
        &mut self,
        collection: PhotoCollectionRef,
        wanted: Vec<CollectionWantedItem>,
    ) {
        self.hydrate_collection(collection);
        for item in wanted {
            if item.validate().is_ok() {
                let bound_revision = match self.pending_wanted.get(&item.candidate_id) {
                    Some(existing) if existing.item.wanted_revision == item.wanted_revision => {
                        existing.bound_revision.clone()
                    }
                    _ => self
                        .items
                        .get(&item.candidate_id)
                        .filter(|tracked| !tracked.reprobe_required)
                        .and_then(|tracked| tracked.synced_revision.clone()),
                };
                self.pending_wanted.insert(
                    item.candidate_id.clone(),
                    PendingWantedLease {
                        item,
                        bound_revision,
                    },
                );
            }
        }
    }

    /// Apply a metadata-only folder segment acknowledgment.
    /// Strictly verifies `releases_pending_pixels == false` and NEVER clears
    /// any entry from `pending_wanted`.
    pub fn apply_metadata_ack(&self, ack: &MetadataAck) -> Result<(), String> {
        ack.validate().map_err(|e| e.to_string())?;
        if ack.releases_pending_pixels {
            return Err("metadata ack attempted to release pending pixels".to_owned());
        }
        Ok(())
    }

    /// Apply a pixel upload receipt acknowledgment bound to the submitted upload.
    /// Removes `pending_wanted[ack.candidate_id]` ONLY when `ack.releases_pending_pixels()`
    /// (`Delivered | NotWanted`), `ack` matches the submitted upload's
    /// `(collection, asset_id, wanted_revision)`, `ack.collection` matches
    /// `runtime_collection` when hydrated, AND `wanted_revision` matches the queued lease.
    /// Canonical `ack.rendition` metadata on duplicates is preserved without requiring
    /// equality with `submitted.rendition`.
    /// Returns `true` if a pending item was released.
    pub fn apply_pixel_receipt_ack(
        &mut self,
        submitted: &MetaPhotoUpload,
        ack: &PixelReceiptAck,
    ) -> bool {
        if ack.validate().is_err()
            || !ack.releases_pending_pixels()
            || !ack.matches_upload(submitted)
        {
            return false;
        }
        if let Some(expected) = self.runtime_collection.as_ref()
            && &ack.collection != expected
        {
            return false;
        }
        let matches_rev = self
            .pending_wanted
            .get(&ack.candidate_id)
            .is_some_and(|w| w.item.wanted_revision == ack.wanted_revision);
        if matches_rev {
            self.pending_wanted.remove(&ack.candidate_id);
            self.status_refresh_needed = true;
            true
        } else {
            false
        }
    }

    /// Release a pending wanted lease after `409 photo_not_wanted` for
    /// `(candidate_id, wanted_revision)`. Returns `true` if removed.
    pub fn release_wanted_not_wanted(&mut self, candidate_id: &str, wanted_revision: &str) -> bool {
        if self
            .pending_wanted
            .get(candidate_id)
            .is_some_and(|w| w.item.wanted_revision == wanted_revision)
        {
            self.pending_wanted.remove(candidate_id);
            true
        } else {
            false
        }
    }

    /// Release a pending wanted lease after the journal accepts a `POST .../non-copy`
    /// report (`200 OK`) for `(candidate_id, wanted_revision)`.
    ///
    /// Every accepted non-copy status — including `cloud_waiting` and `unavailable` —
    /// concludes the current server lease so the sender does not resend duplicate
    /// non-copy reports on every check tick; the journal will re-lease the candidate
    /// later if availability or revision changes via `scan/changes`.
    pub fn release_wanted_after_non_copy(
        &mut self,
        candidate_id: &str,
        wanted_revision: &str,
        _status: WantedNonCopyStatus,
    ) {
        if self
            .pending_wanted
            .get(candidate_id)
            .is_some_and(|w| w.item.wanted_revision == wanted_revision)
        {
            self.pending_wanted.remove(candidate_id);
        }
    }

    /// Record that a pending lease encountered a revision mismatch or mid-read
    /// change on disk.
    ///
    /// - Preserves `synced_revision` when `current_revision` matches a revision
    ///   that was already probed and acknowledged (e.g. rejecting a stale lease A
    ///   after newer metadata B was already synced, or rejecting an unbound
    ///   pre-restart lease right after re-acknowledgement).
    /// - Otherwise clears `synced_revision` and any pending lease binding, marks
    ///   `reprobe_required = true` when the disk revision differs from
    ///   `tracked.revision` (or is unknown after TOCTOU), and marks
    ///   `tracked.edited = true` only when the image file's `(size_bytes, mtime_ms)`
    ///   actually changed after a synced local state (not on sidecar-only edits).
    pub fn note_revision_changed(
        &mut self,
        candidate_id: &str,
        current_revision: Option<&str>,
    ) -> bool {
        let Some(tracked) = self.items.get_mut(candidate_id) else {
            return false;
        };
        if let Some(cur_rev) = current_revision
            && tracked.revision == cur_rev
            && tracked.synced_revision.as_deref() == Some(cur_rev)
            && !tracked.reprobe_required
        {
            return false;
        }
        let was_synced = tracked.synced_revision.is_some();
        let was_local = tracked.candidate.availability == CloudAvailability::LocalAvailable;
        tracked.synced_revision = None;
        if let Some(lease) = self.pending_wanted.get_mut(candidate_id) {
            lease.bound_revision = None;
        }
        let disk_differs_from_tracked = current_revision.is_none_or(|cur| tracked.revision != cur);
        if disk_differs_from_tracked {
            tracked.reprobe_required = true;
        }
        let image_file_changed = current_revision.is_none_or(|cur| {
            !revision_matches_image_file(cur, tracked.size_bytes, tracked.mtime_ms)
        });
        if image_file_changed && was_synced && was_local {
            tracked.edited = true;
        }
        true
    }

    /// Count of local items waiting to sync (cloud-only or pending wanted).
    #[must_use]
    pub fn waiting_count(&self) -> u64 {
        let cloud = self
            .items
            .values()
            .filter(|i| i.candidate.availability == CloudAvailability::CloudOnly)
            .count() as u64;
        cloud.saturating_add(self.pending_wanted.len() as u64)
    }

    /// Prepare one leased [`CollectionWantedItem`] for upload or non-copy report.
    ///
    /// - Refuses when `runtime_collection` is `None` (preventing empty `device_cid` → 403).
    /// - Holds offline when the folder is unmounted/unhealthy (never reports `gone`).
    /// - Detects local edits by comparing current local revision against
    ///   `tracked.synced_revision` (NOT opaque `item.wanted_revision`), and echoes
    ///   `item.wanted_revision` verbatim.
    /// - Verifies before/after stat around `Preview512` hash+conversion to guard TOCTOU.
    /// - Computes original SHA-256 ONLY on accessible selected files (never hydrating
    ///   cloud-only files when `!allow_remote`).
    pub fn prepare_wanted_upload(
        &mut self,
        edge: &dyn PhotoEdge,
        root: &Path,
        item: &CollectionWantedItem,
        allow_remote: bool,
        folder_healthy: bool,
    ) -> WantedPreparationOutcome {
        let Some(collection) = self.runtime_collection.clone() else {
            return WantedPreparationOutcome::NeedsCollectionHydration;
        };
        if !folder_healthy {
            return WantedPreparationOutcome::HoldOffline;
        }

        let make_non_copy =
            |status: WantedNonCopyStatus, current_revision: Option<String>, detail: &str| {
                WantedPreparationOutcome::NonCopy(WantedNonCopyReport {
                    collection: collection.clone(),
                    candidate_id: item.candidate_id.clone(),
                    submitter_local_id: item.submitter_local_id.clone(),
                    wanted_revision: item.wanted_revision.clone(),
                    status,
                    current_revision,
                    detail: Some(detail.to_owned()),
                })
            };

        let Some((rel_path, tracked_item_id, synced_revision, sidecar_path, edited)) =
            self.items.get(&item.candidate_id).map(|t| {
                (
                    t.rel_path.clone(),
                    t.candidate.item_id.clone(),
                    t.synced_revision.clone(),
                    t.sidecar_path.clone(),
                    t.edited,
                )
            })
        else {
            let status = if item.can_report_gone {
                WantedNonCopyStatus::Gone
            } else {
                WantedNonCopyStatus::NotPresent
            };
            return make_non_copy(status, None, "Candidate no longer tracked in folder");
        };

        let bound_revision = self
            .pending_wanted
            .get(&item.candidate_id)
            .filter(|lease| lease.item.wanted_revision == item.wanted_revision)
            .and_then(|lease| lease.bound_revision.clone());

        let before_stat = edge.stat_photo(root, &rel_path);
        let (before_inode, before_size, before_mtime, resident, is_placeholder) = match before_stat
        {
            PhotoFileStat::Present {
                inode,
                size_bytes,
                mtime_ms,
                resident,
                is_placeholder,
            } => (inode, size_bytes, mtime_ms, resident, is_placeholder),
            PhotoFileStat::Unmounted => return WantedPreparationOutcome::HoldOffline,
            PhotoFileStat::Missing => {
                let status = if item.can_report_gone {
                    WantedNonCopyStatus::Gone
                } else {
                    WantedNonCopyStatus::NotPresent
                };
                return make_non_copy(status, None, "Photo file is no longer present on disk");
            }
            PhotoFileStat::Unavailable => {
                return make_non_copy(
                    WantedNonCopyStatus::Unavailable,
                    None,
                    "Photo file could not be inspected",
                );
            }
        };

        if (!resident || is_placeholder) && !allow_remote {
            return make_non_copy(
                WantedNonCopyStatus::CloudWaiting,
                None,
                "Photo resides on a cloud or remote mount while mount reading is off",
            );
        }

        let current_sidecar_sig = if let Some(sp) = sidecar_path.as_deref() {
            match edge.stat_photo(root, sp) {
                PhotoFileStat::Present {
                    size_bytes,
                    mtime_ms,
                    ..
                } => Some((size_bytes, mtime_ms)),
                PhotoFileStat::Missing => None,
                PhotoFileStat::Unmounted => return WantedPreparationOutcome::HoldOffline,
                PhotoFileStat::Unavailable => {
                    return make_non_copy(
                        WantedNonCopyStatus::Unavailable,
                        None,
                        "Photo sidecar could not be inspected",
                    );
                }
            }
        } else {
            None
        };
        let current_rev = build_revision(before_size, before_mtime, current_sidecar_sig);
        if synced_revision.as_deref() != Some(current_rev.as_str())
            || bound_revision.as_deref() != Some(current_rev.as_str())
        {
            self.note_revision_changed(&item.candidate_id, Some(&current_rev));
            let detail = if synced_revision.is_none() || bound_revision.is_none() {
                "Pending photo lease is not bound to an acknowledged file revision"
            } else {
                "Photo file changed locally before upload"
            };
            return make_non_copy(
                WantedNonCopyStatus::RevisionChanged,
                Some(current_rev),
                detail,
            );
        }

        match item.delivery_mode {
            PhotoDeliveryMode::Original => {
                let ext = Path::new(&rel_path)
                    .extension()
                    .and_then(|e| e.to_str())
                    .unwrap_or("");
                let Some(filename) = original_submitted_filename(ext) else {
                    return make_non_copy(
                        WantedNonCopyStatus::UnsupportedOriginal,
                        Some(current_rev),
                        "Original format is not directly supported by journal original retention",
                    );
                };
                let max_bytes = item.max_bytes.min(ORIGINAL_MAX_BYTES);
                if before_size > max_bytes {
                    return make_non_copy(
                        WantedNonCopyStatus::UnsupportedOriginal,
                        Some(current_rev),
                        "Original photo exceeds maximum part size limit",
                    );
                }
                match edge.read_original_for_upload(root, &rel_path, max_bytes, allow_remote) {
                    Ok(prepared) => {
                        match edge.stat_photo(root, &rel_path) {
                            PhotoFileStat::Present {
                                inode,
                                size_bytes,
                                mtime_ms,
                                ..
                            } if inode == before_inode
                                && size_bytes == before_size
                                && mtime_ms == before_mtime
                                && prepared.bytes.len() as u64 == before_size => {}
                            PhotoFileStat::Unmounted => {
                                return WantedPreparationOutcome::HoldOffline;
                            }
                            PhotoFileStat::Missing => {
                                return make_non_copy(
                                    if item.can_report_gone {
                                        WantedNonCopyStatus::Gone
                                    } else {
                                        WantedNonCopyStatus::NotPresent
                                    },
                                    None,
                                    "Photo vanished during original read",
                                );
                            }
                            PhotoFileStat::Unavailable => {
                                return make_non_copy(
                                    WantedNonCopyStatus::Unavailable,
                                    None,
                                    "Photo could not be re-verified after original read",
                                );
                            }
                            PhotoFileStat::Present { .. } => {
                                self.note_revision_changed(&item.candidate_id, None);
                                return make_non_copy(
                                    WantedNonCopyStatus::RevisionChanged,
                                    None,
                                    "Photo changed during original read",
                                );
                            }
                        }
                        let rendition_kind = if edited {
                            RenditionKind::Edited
                        } else {
                            RenditionKind::Original
                        };
                        let meta_photo = MetaPhotoUpload {
                            v: META_PHOTO_VERSION,
                            asset_id: item.candidate_id.clone(),
                            cloud_id: item.cloud_id.clone(),
                            collection,
                            wanted_revision: item.wanted_revision.clone(),
                            delivery_mode: PhotoDeliveryMode::Original,
                            rendition_kind,
                            sender_original_sha256: prepared.original_sha256,
                            submitter_local_id: Some(tracked_item_id),
                            rendition: Some(RenditionIdentity {
                                rendition_kind,
                                revision: Some(current_rev),
                                edit_id: None,
                                parent_original_sha256: None,
                                transform_reason: None,
                            }),
                        };
                        WantedPreparationOutcome::Upload {
                            filename,
                            bytes: prepared.bytes,
                            meta_photo,
                            captured_at: item.captured_at.clone(),
                        }
                    }
                    Err(PhotoPrepareFailure::Unmounted) => WantedPreparationOutcome::HoldOffline,
                    Err(PhotoPrepareFailure::Missing) => make_non_copy(
                        if item.can_report_gone {
                            WantedNonCopyStatus::Gone
                        } else {
                            WantedNonCopyStatus::NotPresent
                        },
                        None,
                        "Photo vanished during original read",
                    ),
                    Err(PhotoPrepareFailure::CloudWaiting) => make_non_copy(
                        WantedNonCopyStatus::CloudWaiting,
                        None,
                        "Photo is cloud-only",
                    ),
                    Err(PhotoPrepareFailure::RevisionChanged) => {
                        self.note_revision_changed(&item.candidate_id, None);
                        make_non_copy(
                            WantedNonCopyStatus::RevisionChanged,
                            None,
                            "Photo changed while reading original",
                        )
                    }
                    Err(PhotoPrepareFailure::ExceedsMaxBytes) => make_non_copy(
                        WantedNonCopyStatus::UnsupportedOriginal,
                        Some(current_rev),
                        "Original photo exceeds maximum size",
                    ),
                    Err(
                        PhotoPrepareFailure::DecodeFailed(msg)
                        | PhotoPrepareFailure::Unavailable(msg),
                    ) => make_non_copy(WantedNonCopyStatus::Unavailable, None, &msg),
                }
            }
            PhotoDeliveryMode::Preview512 => {
                let max_edge = item
                    .max_edge
                    .unwrap_or(PREVIEW_512_MAX_EDGE)
                    .clamp(1, PREVIEW_512_MAX_EDGE);
                let max_bytes = item.max_bytes.min(PREVIEW_512_MAX_BYTES);

                // Compute original SHA-256 ONLY when original bytes are accessible locally
                // (or on an owner-authorized mount within limit); never hydrate cloud-only files.
                let sender_original_sha256 = if before_size <= ORIGINAL_MAX_BYTES {
                    match edge.hash_accessible_original(
                        root,
                        &rel_path,
                        ORIGINAL_MAX_BYTES,
                        allow_remote,
                    ) {
                        Ok((sha, _)) => Some(sha),
                        Err(PhotoPrepareFailure::Unmounted) => {
                            return WantedPreparationOutcome::HoldOffline;
                        }
                        Err(PhotoPrepareFailure::Missing) => {
                            return make_non_copy(
                                if item.can_report_gone {
                                    WantedNonCopyStatus::Gone
                                } else {
                                    WantedNonCopyStatus::NotPresent
                                },
                                None,
                                "Photo vanished before preview preparation",
                            );
                        }
                        Err(PhotoPrepareFailure::CloudWaiting) => {
                            return make_non_copy(
                                WantedNonCopyStatus::CloudWaiting,
                                None,
                                "Photo is cloud-only",
                            );
                        }
                        Err(PhotoPrepareFailure::RevisionChanged) => {
                            self.note_revision_changed(&item.candidate_id, None);
                            return make_non_copy(
                                WantedNonCopyStatus::RevisionChanged,
                                None,
                                "Photo changed during original hash",
                            );
                        }
                        Err(_) => None,
                    }
                } else {
                    None
                };

                let bytes = match edge.prepare_preview_512(
                    root,
                    &rel_path,
                    max_edge,
                    max_bytes,
                    allow_remote,
                ) {
                    Ok(bytes) => bytes,
                    Err(PhotoPrepareFailure::Unmounted) => {
                        return WantedPreparationOutcome::HoldOffline;
                    }
                    Err(PhotoPrepareFailure::Missing) => {
                        return make_non_copy(
                            if item.can_report_gone {
                                WantedNonCopyStatus::Gone
                            } else {
                                WantedNonCopyStatus::NotPresent
                            },
                            None,
                            "Photo vanished during preview preparation",
                        );
                    }
                    Err(PhotoPrepareFailure::CloudWaiting) => {
                        return make_non_copy(
                            WantedNonCopyStatus::CloudWaiting,
                            None,
                            "Photo is cloud-only",
                        );
                    }
                    Err(PhotoPrepareFailure::RevisionChanged) => {
                        self.note_revision_changed(&item.candidate_id, None);
                        return make_non_copy(
                            WantedNonCopyStatus::RevisionChanged,
                            None,
                            "Photo changed during preview preparation",
                        );
                    }
                    Err(PhotoPrepareFailure::ExceedsMaxBytes) => {
                        return make_non_copy(
                            WantedNonCopyStatus::Unavailable,
                            None,
                            "Prepared preview exceeded max_bytes limit",
                        );
                    }
                    Err(
                        PhotoPrepareFailure::DecodeFailed(msg)
                        | PhotoPrepareFailure::Unavailable(msg),
                    ) => {
                        return make_non_copy(WantedNonCopyStatus::Unavailable, None, &msg);
                    }
                };

                // TOCTOU check: confirm the source file did not change between hashing and decode.
                match edge.stat_photo(root, &rel_path) {
                    PhotoFileStat::Present {
                        inode,
                        size_bytes,
                        mtime_ms,
                        ..
                    } if inode == before_inode
                        && size_bytes == before_size
                        && mtime_ms == before_mtime => {}
                    PhotoFileStat::Unmounted => {
                        return WantedPreparationOutcome::HoldOffline;
                    }
                    PhotoFileStat::Missing => {
                        return make_non_copy(
                            if item.can_report_gone {
                                WantedNonCopyStatus::Gone
                            } else {
                                WantedNonCopyStatus::NotPresent
                            },
                            None,
                            "Photo vanished after preview preparation",
                        );
                    }
                    PhotoFileStat::Unavailable => {
                        return make_non_copy(
                            WantedNonCopyStatus::Unavailable,
                            None,
                            "Photo could not be re-verified after preview preparation",
                        );
                    }
                    PhotoFileStat::Present { .. } => {
                        self.note_revision_changed(&item.candidate_id, None);
                        return make_non_copy(
                            WantedNonCopyStatus::RevisionChanged,
                            None,
                            "Photo changed between hash and preview preparation",
                        );
                    }
                }
                if bytes.len() as u64 > max_bytes || jpeg_has_metadata_segments(&bytes) {
                    return make_non_copy(
                        WantedNonCopyStatus::Unavailable,
                        None,
                        "Prepared preview violated size or metadata-strip invariant",
                    );
                }

                let meta_photo = MetaPhotoUpload {
                    v: META_PHOTO_VERSION,
                    asset_id: item.candidate_id.clone(),
                    cloud_id: item.cloud_id.clone(),
                    collection,
                    wanted_revision: item.wanted_revision.clone(),
                    delivery_mode: PhotoDeliveryMode::Preview512,
                    rendition_kind: RenditionKind::Preview,
                    sender_original_sha256,
                    submitter_local_id: Some(tracked_item_id),
                    rendition: Some(RenditionIdentity {
                        rendition_kind: RenditionKind::Preview,
                        revision: Some(current_rev),
                        edit_id: None,
                        parent_original_sha256: None,
                        transform_reason: None,
                    }),
                };
                WantedPreparationOutcome::Upload {
                    filename: PREVIEW_SUBMITTED_FILENAME.to_owned(),
                    bytes,
                    meta_photo,
                    captured_at: item.captured_at.clone(),
                }
            }
        }
    }
}

fn apply_extracted_to_candidate(
    cand: &mut FolderPhotoCandidate,
    extracted: &ExtractedPhotoMetadata,
    sidecar_state: SidecarPairingState,
    size_bytes: u64,
    mtime_ms: i64,
    availability: CloudAvailability,
) {
    // Do not synthesize an `"edited"` owner mark from filesystem byte-size
    // changes; `tracked.edited` is reserved for `RenditionKind::Edited` on
    // selected photo uploads so unmarked files in mixed folders are never
    // auto-admitted by a disk rewrite.
    cand.edited = false;
    cand.capture_time = extracted.capture_time.clone();
    cand.file_modified_at = Some(format_epoch_ms_rfc3339(mtime_ms));
    cand.location = extracted.location.clone();
    cand.rating = extracted.rating.clone();
    cand.caption = extracted.caption.clone();
    cand.keywords = extracted.keywords.clone();
    cand.label = extracted.label.clone();
    cand.camera_make = extracted.camera_make.clone();
    cand.camera_model = extracted.camera_model.clone();
    cand.sidecar = sidecar_state;
    cand.availability = availability;
    cand.file_bytes = Some(size_bytes);
    cand.width = extracted.width;
    cand.height = extracted.height;
    // Never populate album_ids from filesystem subdirectories, and never compute
    // sender_original_sha256 during metadata-only candidate scanning.
    cand.album_ids.clear();
    cand.sender_original_sha256 = None;
}

fn path_under_dir(rel_path: &str, dir_rel: &str) -> bool {
    rel_path == dir_rel
        || rel_path
            .strip_prefix(dir_rel)
            .is_some_and(|rest| rest.starts_with('/'))
}

/// Convenience helper for platform edges implementing `inspect_metadata`:
/// applies an optional sidecar XMP buffer onto extracted embedded metadata and
/// updates `PhotoIoCounters`.
pub fn finalize_edge_metadata(
    mut extracted: ExtractedPhotoMetadata,
    sidecar_state: SidecarPairingState,
    sidecar_bytes: Option<&[u8]>,
    counters: &PhotoIoCounters,
) -> ExtractedPhotoMetadata {
    counters.record_header_read(extracted.header_bytes_read);
    if let Some(sb) = sidecar_bytes {
        counters.record_sidecar_read(sb.len() as u64);
    }
    merge_sidecar_xmp(&mut extracted, sidecar_state, sidecar_bytes);
    extracted
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::photo_contract::{
        CaptureTimeEvidence, CaptureTimePrecision, CaptureTimeProvenance, FolderPhotoUpgradeState,
        MetadataProvenance, PhotoCollectionCounts, PhotoSegmentCoordinate, PixelReceiptClientClass,
        RatedValue,
    };
    use crate::photo_metadata::StillFormat;
    use std::sync::{Arc, Mutex};

    type MockFileEntry = (PhotoFileStat, Option<ExtractedPhotoMetadata>, Vec<u8>);

    struct MockEdge {
        counters: Arc<PhotoIoCounters>,
        files: Mutex<BTreeMap<String, MockFileEntry>>,
    }

    impl MockEdge {
        fn new() -> Self {
            Self {
                counters: Arc::new(PhotoIoCounters::default()),
                files: Mutex::new(BTreeMap::new()),
            }
        }

        fn put(
            &self,
            path: &str,
            stat: PhotoFileStat,
            meta: Option<ExtractedPhotoMetadata>,
            bytes: Vec<u8>,
        ) {
            self.files
                .lock()
                .unwrap()
                .insert(path.to_owned(), (stat, meta, bytes));
        }
    }

    impl PhotoEdge for MockEdge {
        fn inspect_metadata(
            &self,
            _root: &Path,
            rel_path: &str,
            _sidecar_path: Option<&str>,
            sidecar_state: SidecarPairingState,
            allow_remote: bool,
        ) -> PhotoEdgeMetadataResult {
            let map = self.files.lock().unwrap();
            let Some((stat, meta, _)) = map.get(rel_path) else {
                return PhotoEdgeMetadataResult::Unavailable;
            };
            if let PhotoFileStat::Present {
                resident,
                is_placeholder,
                ..
            } = stat
                && (!resident || *is_placeholder)
                && !allow_remote
            {
                return PhotoEdgeMetadataResult::CloudOnly;
            }
            match meta {
                Some(m) => PhotoEdgeMetadataResult::Extracted(Box::new(finalize_edge_metadata(
                    m.clone(),
                    sidecar_state,
                    None,
                    &self.counters,
                ))),
                None => PhotoEdgeMetadataResult::NotSupportedStill,
            }
        }

        fn stat_photo(&self, _root: &Path, rel_path: &str) -> PhotoFileStat {
            self.files
                .lock()
                .unwrap()
                .get(rel_path)
                .map(|(s, _, _)| *s)
                .unwrap_or(PhotoFileStat::Missing)
        }

        fn hash_accessible_original(
            &self,
            _root: &Path,
            rel_path: &str,
            max_bytes: u64,
            allow_remote: bool,
        ) -> Result<(String, u64), PhotoPrepareFailure> {
            let map = self.files.lock().unwrap();
            let Some((stat, _, bytes)) = map.get(rel_path) else {
                return Err(PhotoPrepareFailure::Missing);
            };
            if let PhotoFileStat::Present {
                resident,
                is_placeholder,
                ..
            } = stat
                && (!resident || *is_placeholder)
                && !allow_remote
            {
                return Err(PhotoPrepareFailure::CloudWaiting);
            }
            if bytes.len() as u64 > max_bytes {
                return Err(PhotoPrepareFailure::ExceedsMaxBytes);
            }
            self.counters.record_full_read();
            self.counters.record_original_hash();
            Ok((crate::files::sha256_hex(bytes), bytes.len() as u64))
        }

        fn prepare_preview_512(
            &self,
            _root: &Path,
            rel_path: &str,
            _max_edge: u32,
            _max_bytes: u64,
            allow_remote: bool,
        ) -> Result<Vec<u8>, PhotoPrepareFailure> {
            let map = self.files.lock().unwrap();
            let Some((stat, _, _)) = map.get(rel_path) else {
                return Err(PhotoPrepareFailure::Missing);
            };
            if let PhotoFileStat::Present {
                resident,
                is_placeholder,
                ..
            } = stat
                && (!resident || *is_placeholder)
                && !allow_remote
            {
                return Err(PhotoPrepareFailure::CloudWaiting);
            }
            self.counters.record_preview_preparation();
            // Minimal valid metadata-free JPEG SOI + SOF0 + SOS + EOI.
            Ok(vec![
                0xff, 0xd8, 0xff, 0xc0, 0x00, 0x0b, 0x08, 0x00, 0x10, 0x00, 0x10, 0x01, 0x01, 0x11,
                0x00, 0xff, 0xda, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3f, 0x00, 0x00, 0xff, 0xd9,
            ])
        }

        fn read_original_for_upload(
            &self,
            _root: &Path,
            rel_path: &str,
            max_bytes: u64,
            allow_remote: bool,
        ) -> Result<PreparedPhotoBytes, PhotoPrepareFailure> {
            let map = self.files.lock().unwrap();
            let Some((stat, _, bytes)) = map.get(rel_path) else {
                return Err(PhotoPrepareFailure::Missing);
            };
            if let PhotoFileStat::Present {
                resident,
                is_placeholder,
                ..
            } = stat
                && (!resident || *is_placeholder)
                && !allow_remote
            {
                return Err(PhotoPrepareFailure::CloudWaiting);
            }
            if bytes.len() as u64 > max_bytes {
                return Err(PhotoPrepareFailure::ExceedsMaxBytes);
            }
            self.counters.record_full_read();
            self.counters.record_original_hash();
            self.counters.record_original_preparation();
            Ok(PreparedPhotoBytes {
                original_sha256: Some(crate::files::sha256_hex(bytes)),
                bytes: bytes.clone(),
            })
        }
    }

    fn sample_meta(ts: &str) -> ExtractedPhotoMetadata {
        ExtractedPhotoMetadata {
            format: Some(StillFormat::Jpeg),
            width: Some(1600),
            height: Some(1200),
            capture_time: CaptureTimeEvidence::ExactInstant {
                instant: ts.to_owned(),
                recorded_offset_seconds: Some(0),
                precision: CaptureTimePrecision::Second,
                provenance: CaptureTimeProvenance::EmbeddedExif,
            },
            rating: Some(RatedValue {
                value: 4.0,
                provenance: MetadataProvenance::EmbeddedXmp,
            }),
            header_bytes_read: 512,
            ..ExtractedPhotoMetadata::default()
        }
    }

    #[test]
    fn restart_hydration_guard_and_zero_identity_on_disk() {
        let edge = MockEdge::new();
        edge.put(
            "a.jpg",
            PhotoFileStat::Present {
                inode: Some((1, 10)),
                size_bytes: 1000,
                mtime_ms: 1_700_000_000_000,
                resident: true,
                is_placeholder: false,
            },
            Some(sample_meta("2026-07-01T10:00:00Z")),
            vec![1u8; 1000],
        );

        let walked = vec![WalkedPhotoFile {
            rel_path: "a.jpg".to_owned(),
            inode: Some((1, 10)),
            size_bytes: 1000,
            mtime_ms: 1_700_000_000_000,
            resident: true,
            is_placeholder: false,
            is_screenshot: false,
            extension: Some("jpg".to_owned()),
        }];

        let mut st = PhotoFolderState::default();
        let reqs = st.plan_metadata_probes(&walked, &walked, false);
        let probes: Vec<_> = reqs
            .into_iter()
            .map(|r| PhotoMetadataProbeResult {
                outcome: edge.inspect_metadata(
                    Path::new("/root"),
                    &r.rel_path,
                    r.sidecar_path.as_deref(),
                    r.sidecar_state,
                    false,
                ),
                request: r,
            })
            .collect();
        st.apply_walk_and_probes(&walked, &walked, probes, true, &BTreeSet::new(), false);

        // Zero full reads / hashes on unselected scan!
        assert_eq!(edge.counters.snapshot().full_reads, 0);
        assert_eq!(edge.counters.snapshot().original_hashes, 0);

        let col = PhotoCollectionRef::Folder {
            device_cid: "sha256:device-secret-cid".to_owned(),
            folder_id: "photos-1".to_owned(),
        };
        st.hydrate_collection(col.clone());
        let cid = st.items.keys().next().unwrap().clone();
        let wanted = CollectionWantedItem {
            candidate_id: cid.clone(),
            submitter_local_id: Some(cid.clone()),
            cloud_id: None,
            relative_path: Some("a.jpg".to_owned()),
            wanted_revision: "wrev-opaque-99".to_owned(),
            selection_revision: "srev-1".to_owned(),
            delivery_mode: PhotoDeliveryMode::Preview512,
            max_edge: Some(512),
            max_bytes: PREVIEW_512_MAX_BYTES,
            captured_at: Some("2026-07-01T10:00:00Z".to_owned()),
            reason_kind: "keep".to_owned(),
            can_report_gone: true,
            lease_expires_at: None,
        };
        // Before scan acknowledgement (synced_revision == None), preparation must fail closed.
        st.record_wanted_batch(col.clone(), vec![wanted.clone()]);
        assert!(matches!(
            st.prepare_wanted_upload(&edge, Path::new("/root"), &wanted, false, true),
            WantedPreparationOutcome::NonCopy(ref rep) if rep.status == WantedNonCopyStatus::RevisionChanged
        ));
        assert_eq!(edge.counters.snapshot().original_hashes, 0);
        st.release_wanted_after_non_copy(
            &cid,
            "wrev-opaque-99",
            WantedNonCopyStatus::RevisionChanged,
        );

        // Acknowledge scan, then record lease -> bound_revision persists across restart!
        st.mark_full_scan_completed(PhotoCollectionStatus {
            contract_version: 1,
            collection: col.clone(),
            display_name: "Photos".to_owned(),
            state: crate::photo_contract::PhotoCollectionState::On,
            substate: "ready".to_owned(),
            interpretation: Some(FolderInterpretation::PersonalPhotoCollection),
            keep_originals: false,
            selection_revision: Some("srev-1".to_owned()),
            attention: None,
            device_attention: Vec::new(),
            counts: Default::default(),
            history_estimates: BTreeMap::new(),
            upgrade_state: crate::photo_contract::FolderPhotoUpgradeState::SharedPhotoPathActive,
            recognized_export: None,
        });
        st.record_wanted_batch(col.clone(), vec![wanted.clone()]);

        // Persist and reload across simulated restart: ZERO device_cid on disk!
        let persisted = st.to_json_bytes().unwrap();
        assert!(!String::from_utf8_lossy(&persisted).contains("device-secret-cid"));
        let mut reloaded = PhotoFolderState::from_json_bytes(&persisted);
        assert!(reloaded.runtime_collection.is_none());

        // Before hydrating collection, prepare_wanted_upload refuses cleanly (never sends empty cid).
        assert_eq!(
            reloaded.prepare_wanted_upload(&edge, Path::new("/root"), &wanted, false, true),
            WantedPreparationOutcome::NeedsCollectionHydration
        );

        // Hydrate from wanted/status response -> preparation succeeds and echoes opaque wanted_revision.
        reloaded.hydrate_collection(col.clone());
        let prep = reloaded.prepare_wanted_upload(&edge, Path::new("/root"), &wanted, false, true);
        let submitted_meta = match prep {
            WantedPreparationOutcome::Upload {
                filename,
                meta_photo,
                ..
            } => {
                assert_eq!(filename, PREVIEW_SUBMITTED_FILENAME);
                assert_eq!(meta_photo.asset_id, cid);
                assert_eq!(meta_photo.wanted_revision, "wrev-opaque-99");
                assert_eq!(meta_photo.collection, col);
                assert!(meta_photo.sender_original_sha256.is_some());
                meta_photo
            }
            other => panic!("expected Upload, got {other:?}"),
        };
        assert_eq!(edge.counters.snapshot().original_hashes, 1);
        assert_eq!(edge.counters.snapshot().preview_preparations, 1);

        // MetadataAck never releases pending_wanted; stale PixelReceiptAck does not release either.
        let meta_ack = MetadataAck::new(
            col.clone(),
            PhotoSegmentCoordinate {
                day: "20261207".to_owned(),
                stream: "folder_photos".to_owned(),
                segment: "120000_01".to_owned(),
            },
            1,
            1,
        );
        reloaded.apply_metadata_ack(&meta_ack).unwrap();
        assert!(reloaded.pending_wanted.contains_key(&cid));

        let stale_ack = PixelReceiptAck {
            ack_kind: crate::photo_contract::PIXEL_RECEIPT_ACK_KIND.to_owned(),
            collection: col.clone(),
            candidate_id: cid.clone(),
            wanted_revision: "wrev-old-0".to_owned(),
            rendition: RenditionIdentity {
                rendition_kind: RenditionKind::Preview,
                revision: None,
                edit_id: None,
                parent_original_sha256: None,
                transform_reason: None,
            },
            receipt_id: Some("r-1".to_owned()),
            coordinate: None,
            digests: None,
            client_class: PixelReceiptClientClass::Delivered,
        };
        assert!(!reloaded.apply_pixel_receipt_ack(&submitted_meta, &stale_ack));
        assert!(reloaded.pending_wanted.contains_key(&cid));

        let mut matching_ack = stale_ack;
        matching_ack.wanted_revision = "wrev-opaque-99".to_owned();
        matching_ack.client_class = PixelReceiptClientClass::Hold;
        assert!(!reloaded.apply_pixel_receipt_ack(&submitted_meta, &matching_ack));
        assert!(reloaded.pending_wanted.contains_key(&cid));

        matching_ack.client_class = PixelReceiptClientClass::Delivered;
        let mut wrong_collection_ack = matching_ack.clone();
        wrong_collection_ack.collection = PhotoCollectionRef::Folder {
            device_cid: "dev-other".to_owned(),
            folder_id: "photos-1".to_owned(),
        };
        assert!(!reloaded.apply_pixel_receipt_ack(&submitted_meta, &wrong_collection_ack));
        assert!(reloaded.pending_wanted.contains_key(&cid));

        assert!(reloaded.apply_pixel_receipt_ack(&submitted_meta, &matching_ack));
        assert!(!reloaded.pending_wanted.contains_key(&cid));

        // Swapped ACK regression: two pending items A & B; uploading A and receiving an ACK
        // naming B releases NEITHER. Duplicate ACK for A with canonical RenditionKind::Original
        // releases A while preserving B; valid retry for B then releases B.
        let wanted_a = wanted.clone();
        let wanted_b = CollectionWantedItem {
            candidate_id: "fp-99".to_owned(),
            submitter_local_id: Some("fp-99".to_owned()),
            relative_path: Some("b.jpg".to_owned()),
            wanted_revision: "wrev-b-99".to_owned(),
            ..wanted.clone()
        };
        reloaded.record_wanted_batch(col.clone(), vec![wanted_a, wanted_b]);
        assert_eq!(reloaded.pending_wanted.len(), 2);

        let ack_for_b = PixelReceiptAck {
            ack_kind: crate::photo_contract::PIXEL_RECEIPT_ACK_KIND.to_owned(),
            collection: col.clone(),
            candidate_id: "fp-99".to_owned(),
            wanted_revision: "wrev-b-99".to_owned(),
            rendition: RenditionIdentity {
                rendition_kind: RenditionKind::Preview,
                revision: None,
                edit_id: None,
                parent_original_sha256: None,
                transform_reason: None,
            },
            receipt_id: Some("r-b".to_owned()),
            coordinate: None,
            digests: None,
            client_class: PixelReceiptClientClass::Delivered,
        };
        assert!(
            !reloaded.apply_pixel_receipt_ack(&submitted_meta, &ack_for_b),
            "swapped ACK naming pending item B must not apply to upload A"
        );
        assert!(reloaded.pending_wanted.contains_key(&cid));
        assert!(reloaded.pending_wanted.contains_key("fp-99"));

        let mut dup_canonical_ack_a = matching_ack.clone();
        dup_canonical_ack_a.rendition = RenditionIdentity {
            rendition_kind: RenditionKind::Original,
            revision: Some("canonical-orig".to_owned()),
            edit_id: None,
            parent_original_sha256: None,
            transform_reason: None,
        };
        assert!(
            reloaded.apply_pixel_receipt_ack(&submitted_meta, &dup_canonical_ack_a),
            "duplicate ACK carrying canonical Original rendition metadata must release matching upload A"
        );
        assert!(!reloaded.pending_wanted.contains_key(&cid));
        assert!(reloaded.pending_wanted.contains_key("fp-99"));

        let mut submitted_b = submitted_meta.clone();
        submitted_b.asset_id = "fp-99".to_owned();
        submitted_b.wanted_revision = "wrev-b-99".to_owned();
        assert!(reloaded.apply_pixel_receipt_ack(&submitted_b, &ack_for_b));
        assert!(reloaded.pending_wanted.is_empty());

        // Accepted cloud_waiting non-copy releases the current lease so it does not loop.
        reloaded.record_wanted_batch(col, vec![wanted]);
        assert!(reloaded.pending_wanted.contains_key(&cid));
        reloaded.release_wanted_after_non_copy(
            &cid,
            "wrev-opaque-99",
            WantedNonCopyStatus::CloudWaiting,
        );
        assert!(!reloaded.pending_wanted.contains_key(&cid));
    }

    #[test]
    fn pre_opt_in_rename_stays_excluded_and_mid_bootstrap_arrival_waits_for_scan_changes() {
        let edge = MockEdge::new();
        edge.put(
            "old.jpg",
            PhotoFileStat::Present {
                inode: Some((1, 100)),
                size_bytes: 500,
                mtime_ms: 1_700_000_000_000,
                resident: true,
                is_placeholder: false,
            },
            Some(sample_meta("2025-05-01T10:00:00Z")),
            vec![2u8; 500],
        );
        edge.put(
            "new.jpg",
            PhotoFileStat::Present {
                inode: Some((1, 200)),
                size_bytes: 600,
                mtime_ms: 1_795_000_000_000,
                resident: true,
                is_placeholder: false,
            },
            Some(sample_meta("2026-07-01T10:00:00Z")),
            vec![3u8; 600],
        );

        let mut st = PhotoFolderState::default();
        st.opt_in_existing_folder([("old.jpg".to_owned(), Some((1, 100)))]);

        // Rename old.jpg -> old-renamed.jpg AND drop new.jpg BEFORE bootstrap 0-item scan finishes.
        let walked = vec![
            WalkedPhotoFile {
                rel_path: "old-renamed.jpg".to_owned(),
                inode: Some((1, 100)),
                size_bytes: 500,
                mtime_ms: 1_700_000_000_000,
                resident: true,
                is_placeholder: false,
                is_screenshot: false,
                extension: Some("jpg".to_owned()),
            },
            WalkedPhotoFile {
                rel_path: "new.jpg".to_owned(),
                inode: Some((1, 200)),
                size_bytes: 600,
                mtime_ms: 1_795_000_000_000,
                resident: true,
                is_placeholder: false,
                is_screenshot: false,
                extension: Some("jpg".to_owned()),
            },
        ];

        let reqs = st.plan_metadata_probes(&walked, &walked, false);
        // Only new.jpg is probed; old-renamed.jpg was matched by inode and stays excluded!
        assert_eq!(reqs.len(), 1);
        assert_eq!(reqs[0].rel_path, "new.jpg");
        let probes: Vec<_> = reqs
            .into_iter()
            .map(|r| PhotoMetadataProbeResult {
                outcome: edge.inspect_metadata(
                    Path::new("/root"),
                    &r.rel_path,
                    None,
                    SidecarPairingState::None,
                    false,
                ),
                request: r,
            })
            .collect();
        st.apply_walk_and_probes(&walked, &walked, probes, true, &BTreeSet::new(), false);

        // Bootstrap full scan MUST emit 0 items so new.jpg travels via scan/changes after range=none!
        let (start, batches, finish) = st.build_full_scan(
            "photos-1",
            "scan-1".to_owned(),
            "Photos",
            "Workstation",
            "linux",
            FolderInterpretation::PersonalPhotoCollection,
            false,
            None,
        );
        assert_eq!(start.total_items, 0);
        assert!(batches.is_empty());
        assert_eq!(finish.items_checked, 0);

        let dummy_status = PhotoCollectionStatus {
            contract_version: 1,
            collection: PhotoCollectionRef::Folder {
                device_cid: "cid-1".to_owned(),
                folder_id: "photos-1".to_owned(),
            },
            display_name: "Photos".to_owned(),
            state: crate::photo_contract::PhotoCollectionState::On,
            substate: "ready".to_owned(),
            interpretation: Some(FolderInterpretation::PersonalPhotoCollection),
            keep_originals: false,
            selection_revision: Some("srev-1".to_owned()),
            attention: None,
            device_attention: Vec::new(),
            counts: Default::default(),
            history_estimates: BTreeMap::new(),
            upgrade_state: crate::photo_contract::FolderPhotoUpgradeState::SharedPhotoPathActive,
            recognized_export: None,
        };
        st.mark_full_scan_completed(dummy_status.clone());

        // Before conditional initial_range:"none" applies, build_pending_changes MUST wait!
        assert!(
            st.build_pending_changes("photos-1", true).is_empty(),
            "post-opt-in arrivals must not hit scan/changes while pending_initial_range is set"
        );
        let init_cfg = FolderPhotoConfigureRequest {
            folder_id: "photos-1".to_owned(),
            initial_range: Some(RangeSpec::none()),
            ..FolderPhotoConfigureRequest::default()
        };
        st.mark_configure_applied(
            &init_cfg,
            FolderInterpretation::PersonalPhotoCollection,
            false,
            None,
            false,
            dummy_status,
        );

        // Now build_pending_changes emits ONLY new.jpg!
        let changes = st.build_pending_changes("photos-1", true);
        assert_eq!(changes.len(), 1);
        assert_eq!(changes[0].added_or_updated.len(), 1);
        assert_eq!(changes[0].added_or_updated[0].relative_path, "new.jpg");
        assert!(changes[0].removed_ids.is_empty());
    }

    #[test]
    fn equal_length_mtime_edit_kept_lease_a_and_missing_synced_revision_reject_stale_sends() {
        let col = PhotoCollectionRef::Folder {
            device_cid: "cid-1".to_owned(),
            folder_id: "photos-1".to_owned(),
        };
        let make_status = || PhotoCollectionStatus {
            contract_version: 1,
            collection: col.clone(),
            display_name: "Photos".to_owned(),
            state: crate::photo_contract::PhotoCollectionState::On,
            substate: "ready".to_owned(),
            interpretation: Some(FolderInterpretation::PersonalPhotoCollection),
            keep_originals: false,
            selection_revision: Some("srev-1".to_owned()),
            attention: None,
            device_attention: Vec::new(),
            counts: Default::default(),
            history_estimates: BTreeMap::new(),
            upgrade_state: crate::photo_contract::FolderPhotoUpgradeState::SharedPhotoPathActive,
            recognized_export: None,
        };
        let t1 = 1_700_000_000_000i64;
        let t2 = 1_700_000_060_000i64;
        let meta = sample_meta("2026-07-01T10:00:00Z");

        for mode in [PhotoDeliveryMode::Preview512, PhotoDeliveryMode::Original] {
            let edge = MockEdge::new();
            edge.put(
                "shot.jpg",
                PhotoFileStat::Present {
                    inode: Some((1, 42)),
                    size_bytes: 1000,
                    mtime_ms: t1,
                    resident: true,
                    is_placeholder: false,
                },
                Some(meta.clone()),
                vec![0x11u8; 1000],
            );
            let walked_a = vec![WalkedPhotoFile {
                rel_path: "shot.jpg".to_owned(),
                inode: Some((1, 42)),
                size_bytes: 1000,
                mtime_ms: t1,
                resident: true,
                is_placeholder: false,
                is_screenshot: false,
                extension: Some("jpg".to_owned()),
            }];
            let mut st = PhotoFolderState::default();
            let reqs_a = st.plan_metadata_probes(&walked_a, &walked_a, false);
            let probes_a: Vec<_> = reqs_a
                .into_iter()
                .map(|r| PhotoMetadataProbeResult {
                    outcome: edge.inspect_metadata(
                        Path::new("/root"),
                        &r.rel_path,
                        None,
                        SidecarPairingState::None,
                        false,
                    ),
                    request: r,
                })
                .collect();
            st.apply_walk_and_probes(
                &walked_a,
                &walked_a,
                probes_a,
                true,
                &BTreeSet::new(),
                false,
            );
            st.mark_full_scan_completed(make_status());
            assert_eq!(edge.counters.snapshot().full_reads, 0);

            let cid = st.items.keys().next().unwrap().clone();
            let rev_a = build_revision(1000, t1, None);
            let rev_b = build_revision(1000, t2, None);
            assert_eq!(
                st.items[&cid].synced_revision.as_deref(),
                Some(rev_a.as_str())
            );

            let lease_a = CollectionWantedItem {
                candidate_id: cid.clone(),
                submitter_local_id: Some(cid.clone()),
                cloud_id: None,
                relative_path: Some("shot.jpg".to_owned()),
                wanted_revision: "wrev-lease-a".to_owned(),
                selection_revision: "srev-1".to_owned(),
                delivery_mode: mode,
                max_edge: (mode == PhotoDeliveryMode::Preview512).then_some(512),
                max_bytes: if mode == PhotoDeliveryMode::Preview512 {
                    PREVIEW_512_MAX_BYTES
                } else {
                    ORIGINAL_MAX_BYTES
                },
                captured_at: Some("2026-07-01T10:00:00Z".to_owned()),
                reason_kind: "keep".to_owned(),
                can_report_gone: true,
                lease_expires_at: None,
            };
            st.record_wanted_batch(col.clone(), vec![lease_a.clone()]);

            // Same-length pixel edit with changed mtime and identical extracted metadata.
            edge.put(
                "shot.jpg",
                PhotoFileStat::Present {
                    inode: Some((1, 42)),
                    size_bytes: 1000,
                    mtime_ms: t2,
                    resident: true,
                    is_placeholder: false,
                },
                Some(meta.clone()),
                vec![0x22u8; 1000],
            );

            // 1. Before walk: prepare_wanted_upload must reject old lease A with zero full reads.
            let mut st_before_walk = st.clone();
            let pre_walk = st_before_walk.prepare_wanted_upload(
                &edge,
                Path::new("/root"),
                &lease_a,
                false,
                true,
            );
            match pre_walk {
                WantedPreparationOutcome::NonCopy(rep) => {
                    assert_eq!(rep.status, WantedNonCopyStatus::RevisionChanged);
                    assert_eq!(rep.wanted_revision, "wrev-lease-a");
                    assert_eq!(rep.current_revision.as_deref(), Some(rev_b.as_str()));
                }
                other => {
                    panic!("mode={mode:?}: expected RevisionChanged before walk, got {other:?}")
                }
            }
            assert_eq!(edge.counters.snapshot().full_reads, 0);

            // 2. Walk reconciliation must advance revision to B and emit scan/changes.
            let walked_b = vec![WalkedPhotoFile {
                rel_path: "shot.jpg".to_owned(),
                inode: Some((1, 42)),
                size_bytes: 1000,
                mtime_ms: t2,
                resident: true,
                is_placeholder: false,
                is_screenshot: false,
                extension: Some("jpg".to_owned()),
            }];
            let reqs_b = st.plan_metadata_probes(&walked_b, &walked_b, false);
            assert_eq!(reqs_b.len(), 1);
            let probes_b: Vec<_> = reqs_b
                .into_iter()
                .map(|r| PhotoMetadataProbeResult {
                    outcome: edge.inspect_metadata(
                        Path::new("/root"),
                        &r.rel_path,
                        None,
                        SidecarPairingState::None,
                        false,
                    ),
                    request: r,
                })
                .collect();
            st.apply_walk_and_probes(
                &walked_b,
                &walked_b,
                probes_b,
                true,
                &BTreeSet::new(),
                false,
            );
            assert_eq!(st.items[&cid].revision, rev_b);
            let changes = st.build_pending_changes("photos-1", true);
            assert_eq!(
                changes.len(),
                1,
                "mode={mode:?}: equal-length mtime edit must emit scan/changes"
            );
            assert_eq!(
                changes[0].added_or_updated[0].revision.as_deref(),
                Some(rev_b.as_str())
            );

            // 3. Acknowledge newer metadata B while lease A is STILL kept; re-polling
            // wrev-lease-a must preserve A's old binding rather than re-binding A to B.
            st.mark_changes_applied(&changes[0], make_status());
            assert_eq!(
                st.items[&cid].synced_revision.as_deref(),
                Some(rev_b.as_str())
            );
            st.record_wanted_batch(col.clone(), vec![lease_a.clone()]);
            assert_eq!(
                st.pending_wanted[&cid].bound_revision.as_deref(),
                Some(rev_a.as_str()),
                "mode={mode:?}: re-polling lease A must keep A's original bound_revision"
            );
            let retry_a =
                st.prepare_wanted_upload(&edge, Path::new("/root"), &lease_a, false, true);
            match retry_a {
                WantedPreparationOutcome::NonCopy(rep) => {
                    assert_eq!(rep.status, WantedNonCopyStatus::RevisionChanged);
                    assert_eq!(rep.wanted_revision, "wrev-lease-a");
                    assert_eq!(rep.current_revision.as_deref(), Some(rev_b.as_str()));
                }
                other => panic!(
                    "mode={mode:?}: retrying kept lease A after B acked must return RevisionChanged, got {other:?}"
                ),
            }
            assert_eq!(edge.counters.snapshot().full_reads, 0);
            // Rejecting stale lease A after B was already acked must NOT clobber synced_revision
            // or trigger redundant scan/changes or extra header re-probes.
            assert_eq!(
                st.items[&cid].synced_revision.as_deref(),
                Some(rev_b.as_str())
            );
            assert!(!st.items[&cid].reprobe_required);
            assert!(st.build_pending_changes("photos-1", true).is_empty());
            assert!(
                st.plan_metadata_probes(&walked_b, &walked_b, false)
                    .is_empty()
            );

            // Release lease A, then record fresh lease B -> uploads B once.
            st.release_wanted_after_non_copy(
                &cid,
                "wrev-lease-a",
                WantedNonCopyStatus::RevisionChanged,
            );
            let mut lease_b = lease_a.clone();
            lease_b.wanted_revision = "wrev-lease-b".to_owned();
            lease_b.selection_revision = "srev-2".to_owned();
            st.record_wanted_batch(col.clone(), vec![lease_b.clone()]);
            assert_eq!(
                st.pending_wanted[&cid].bound_revision.as_deref(),
                Some(rev_b.as_str())
            );
            match st.prepare_wanted_upload(&edge, Path::new("/root"), &lease_b, false, true) {
                WantedPreparationOutcome::Upload { meta_photo, .. } => {
                    assert_eq!(meta_photo.wanted_revision, "wrev-lease-b");
                    assert_eq!(
                        meta_photo.sender_original_sha256.as_deref(),
                        Some(crate::files::sha256_hex(&vec![0x22u8; 1000]).as_str())
                    );
                    if mode == PhotoDeliveryMode::Original {
                        assert_eq!(meta_photo.rendition_kind, RenditionKind::Edited);
                    } else {
                        assert_eq!(meta_photo.rendition_kind, RenditionKind::Preview);
                    }
                }
                other => panic!("mode={mode:?}: expected Upload on fresh lease B, got {other:?}"),
            }

            // 4. Absent synced_revision must refuse with RevisionChanged and zero full reads.
            let full_before_absent = edge.counters.snapshot().full_reads;
            st.items.get_mut(&cid).unwrap().synced_revision = None;
            let absent_outcome =
                st.prepare_wanted_upload(&edge, Path::new("/root"), &lease_b, false, true);
            match absent_outcome {
                WantedPreparationOutcome::NonCopy(rep) => {
                    assert_eq!(rep.status, WantedNonCopyStatus::RevisionChanged);
                    assert_eq!(rep.current_revision.as_deref(), Some(rev_b.as_str()));
                }
                other => panic!(
                    "mode={mode:?}: missing synced_revision must fail closed with RevisionChanged, got {other:?}"
                ),
            }
            assert_eq!(edge.counters.snapshot().full_reads, full_before_absent);
        }
    }

    #[test]
    fn legacy_json_with_synced_revision_never_backfills_bound_revision_and_recovers_on_re_lease() {
        let col = PhotoCollectionRef::Folder {
            device_cid: "cid-1".to_owned(),
            folder_id: "photos-1".to_owned(),
        };
        let make_status = || PhotoCollectionStatus {
            contract_version: 1,
            collection: col.clone(),
            display_name: "Photos".to_owned(),
            state: crate::photo_contract::PhotoCollectionState::On,
            substate: "ready".to_owned(),
            interpretation: Some(FolderInterpretation::PersonalPhotoCollection),
            keep_originals: true,
            selection_revision: Some("srev-1".to_owned()),
            attention: None,
            device_attention: Vec::new(),
            counts: Default::default(),
            history_estimates: BTreeMap::new(),
            upgrade_state: crate::photo_contract::FolderPhotoUpgradeState::SharedPhotoPathActive,
            recognized_export: None,
        };
        let t1 = 1_700_000_000_000i64;
        let t2 = 1_700_000_060_000i64;
        let meta = sample_meta("2026-07-01T10:00:00Z");

        for (label, mtime_ms, bytes, re_lease_token) in [
            (
                "unchanged_same_token",
                t1,
                vec![0x11u8; 1000],
                "wrev-legacy-1",
            ),
            ("edited_fresh_token", t2, vec![0x22u8; 1000], "wrev-fresh-2"),
        ] {
            let edge = MockEdge::new();
            edge.put(
                "shot.jpg",
                PhotoFileStat::Present {
                    inode: Some((1, 42)),
                    size_bytes: 1000,
                    mtime_ms,
                    resident: true,
                    is_placeholder: false,
                },
                Some(meta.clone()),
                bytes.clone(),
            );
            let walked = vec![WalkedPhotoFile {
                rel_path: "shot.jpg".to_owned(),
                inode: Some((1, 42)),
                size_bytes: 1000,
                mtime_ms,
                resident: true,
                is_placeholder: false,
                is_screenshot: false,
                extension: Some("jpg".to_owned()),
            }];
            let mut st = PhotoFolderState::default();
            let reqs = st.plan_metadata_probes(&walked, &walked, false);
            let probes: Vec<_> = reqs
                .into_iter()
                .map(|r| PhotoMetadataProbeResult {
                    outcome: edge.inspect_metadata(
                        Path::new("/root"),
                        &r.rel_path,
                        None,
                        SidecarPairingState::None,
                        false,
                    ),
                    request: r,
                })
                .collect();
            st.apply_walk_and_probes(&walked, &walked, probes, true, &BTreeSet::new(), false);
            st.mark_full_scan_completed(make_status());
            let cid = st.items.keys().next().unwrap().clone();
            let cur_rev = build_revision(1000, mtime_ms, None);

            let legacy_lease = CollectionWantedItem {
                candidate_id: cid.clone(),
                submitter_local_id: Some(cid.clone()),
                cloud_id: None,
                relative_path: Some("shot.jpg".to_owned()),
                wanted_revision: "wrev-legacy-1".to_owned(),
                selection_revision: "srev-1".to_owned(),
                delivery_mode: PhotoDeliveryMode::Original,
                max_edge: None,
                max_bytes: ORIGINAL_MAX_BYTES,
                captured_at: Some("2026-07-01T10:00:00Z".to_owned()),
                reason_kind: "keep".to_owned(),
                can_report_gone: true,
                lease_expires_at: None,
            };
            st.record_wanted_batch(col.clone(), vec![legacy_lease.clone()]);

            // Strip `bound_revision` to simulate flat legacy JSON while keeping non-null `synced_revision`.
            let mut raw: serde_json::Value =
                serde_json::from_slice(&st.to_json_bytes().unwrap()).unwrap();
            raw["pending_wanted"][&cid]
                .as_object_mut()
                .unwrap()
                .remove("bound_revision");
            let bytes_json = serde_json::to_vec(&raw).unwrap();
            let mut reloaded = PhotoFolderState::from_json_bytes(&bytes_json);
            reloaded.hydrate_collection(col.clone());

            // Must NEVER backfill bound_revision from synced_revision on load!
            assert_eq!(
                reloaded.items[&cid].synced_revision.as_deref(),
                Some(cur_rev.as_str()),
                "{label}: synced_revision must load intact"
            );
            assert_eq!(
                reloaded.pending_wanted[&cid].bound_revision, None,
                "{label}: legacy flat lease must stay unbound on load"
            );

            // Prepare fails closed with RevisionChanged, zero full reads, preserving synced_revision.
            match reloaded.prepare_wanted_upload(
                &edge,
                Path::new("/root"),
                &legacy_lease,
                false,
                true,
            ) {
                WantedPreparationOutcome::NonCopy(rep) => {
                    assert_eq!(rep.status, WantedNonCopyStatus::RevisionChanged);
                    assert_eq!(rep.current_revision.as_deref(), Some(cur_rev.as_str()));
                }
                other => {
                    panic!("{label}: expected RevisionChanged for legacy lease, got {other:?}")
                }
            }
            assert_eq!(edge.counters.snapshot().full_reads, 0);
            assert_eq!(
                reloaded.items[&cid].synced_revision.as_deref(),
                Some(cur_rev.as_str())
            );
            assert!(!reloaded.items[&cid].reprobe_required);
            assert!(reloaded.build_pending_changes("photos-1", true).is_empty());

            // Releasing old lease and receiving re-lease (either same deterministic token or fresh)
            // binds cleanly to synced_revision and delivers once without livelock.
            reloaded.release_wanted_after_non_copy(
                &cid,
                "wrev-legacy-1",
                WantedNonCopyStatus::RevisionChanged,
            );
            let mut next_lease = legacy_lease.clone();
            next_lease.wanted_revision = re_lease_token.to_owned();
            reloaded.record_wanted_batch(col.clone(), vec![next_lease.clone()]);
            assert_eq!(
                reloaded.pending_wanted[&cid].bound_revision.as_deref(),
                Some(cur_rev.as_str())
            );
            match reloaded.prepare_wanted_upload(
                &edge,
                Path::new("/root"),
                &next_lease,
                false,
                true,
            ) {
                WantedPreparationOutcome::Upload { meta_photo, .. } => {
                    assert_eq!(meta_photo.wanted_revision, re_lease_token);
                    assert_eq!(
                        meta_photo.sender_original_sha256.as_deref(),
                        Some(crate::files::sha256_hex(&bytes).as_str())
                    );
                }
                other => panic!("{label}: expected Upload after re-lease, got {other:?}"),
            }

            // Also verify corrupted persisted JSON with synced_revision: null + stale bound_revision
            // is sanitized to bound_revision == None on load.
            let mut stale_raw: serde_json::Value =
                serde_json::from_slice(&reloaded.to_json_bytes().unwrap()).unwrap();
            stale_raw["items"][&cid]
                .as_object_mut()
                .unwrap()
                .insert("synced_revision".to_owned(), serde_json::Value::Null);
            let mut sanitized =
                PhotoFolderState::from_json_bytes(&serde_json::to_vec(&stale_raw).unwrap());
            sanitized.hydrate_collection(col.clone());
            assert_eq!(sanitized.pending_wanted[&cid].bound_revision, None);
            let reads_before = edge.counters.snapshot().full_reads;
            assert!(matches!(
                sanitized.prepare_wanted_upload(&edge, Path::new("/root"), &next_lease, false, true),
                WantedPreparationOutcome::NonCopy(ref rep)
                    if rep.status == WantedNonCopyStatus::RevisionChanged
            ));
            assert_eq!(edge.counters.snapshot().full_reads, reads_before);
        }
    }

    #[test]
    fn original_post_read_toctou_and_unmounted_and_sidecar_stat_edge_cases() {
        struct ScriptedStatEdge {
            inner: MockEdge,
            stat_overrides: Mutex<BTreeMap<String, Vec<PhotoFileStat>>>,
        }

        impl ScriptedStatEdge {
            fn new() -> Self {
                Self {
                    inner: MockEdge::new(),
                    stat_overrides: Mutex::new(BTreeMap::new()),
                }
            }

            fn set_stats(&self, rel_path: &str, stats: Vec<PhotoFileStat>) {
                self.stat_overrides
                    .lock()
                    .unwrap()
                    .insert(rel_path.to_owned(), stats);
            }
        }

        impl PhotoEdge for ScriptedStatEdge {
            fn inspect_metadata(
                &self,
                root: &Path,
                rel_path: &str,
                sidecar_path: Option<&str>,
                sidecar_state: SidecarPairingState,
                allow_remote: bool,
            ) -> PhotoEdgeMetadataResult {
                self.inner.inspect_metadata(
                    root,
                    rel_path,
                    sidecar_path,
                    sidecar_state,
                    allow_remote,
                )
            }

            fn stat_photo(&self, root: &Path, rel_path: &str) -> PhotoFileStat {
                let mut overrides = self.stat_overrides.lock().unwrap();
                if let Some(seq) = overrides.get_mut(rel_path)
                    && !seq.is_empty()
                {
                    return seq.remove(0);
                }
                drop(overrides);
                self.inner.stat_photo(root, rel_path)
            }

            fn hash_accessible_original(
                &self,
                root: &Path,
                rel_path: &str,
                max_bytes: u64,
                allow_remote: bool,
            ) -> Result<(String, u64), PhotoPrepareFailure> {
                self.inner
                    .hash_accessible_original(root, rel_path, max_bytes, allow_remote)
            }

            fn prepare_preview_512(
                &self,
                root: &Path,
                rel_path: &str,
                max_edge: u32,
                max_bytes: u64,
                allow_remote: bool,
            ) -> Result<Vec<u8>, PhotoPrepareFailure> {
                self.inner
                    .prepare_preview_512(root, rel_path, max_edge, max_bytes, allow_remote)
            }

            fn read_original_for_upload(
                &self,
                root: &Path,
                rel_path: &str,
                max_bytes: u64,
                allow_remote: bool,
            ) -> Result<PreparedPhotoBytes, PhotoPrepareFailure> {
                self.inner
                    .read_original_for_upload(root, rel_path, max_bytes, allow_remote)
            }
        }

        let col = PhotoCollectionRef::Folder {
            device_cid: "cid-1".to_owned(),
            folder_id: "photos-1".to_owned(),
        };
        let t1 = 1_700_000_000_000i64;
        let t2 = 1_700_000_060_000i64;
        let stat_ok = PhotoFileStat::Present {
            inode: Some((1, 42)),
            size_bytes: 1000,
            mtime_ms: t1,
            resident: true,
            is_placeholder: false,
        };
        let stat_xmp_ok = PhotoFileStat::Present {
            inode: Some((1, 43)),
            size_bytes: 200,
            mtime_ms: t1,
            resident: true,
            is_placeholder: false,
        };
        let make_synced_state = |edge: &ScriptedStatEdge, mode: PhotoDeliveryMode| {
            edge.inner.put(
                "shot.jpg",
                stat_ok,
                Some(sample_meta("2026-07-01T10:00:00Z")),
                vec![0x11u8; 1000],
            );
            edge.inner
                .put("shot.xmp", stat_xmp_ok, None, vec![b'x'; 200]);
            let photo = WalkedPhotoFile {
                rel_path: "shot.jpg".to_owned(),
                inode: Some((1, 42)),
                size_bytes: 1000,
                mtime_ms: t1,
                resident: true,
                is_placeholder: false,
                is_screenshot: false,
                extension: Some("jpg".to_owned()),
            };
            let xmp = WalkedPhotoFile {
                rel_path: "shot.xmp".to_owned(),
                inode: Some((1, 43)),
                size_bytes: 200,
                mtime_ms: t1,
                resident: true,
                is_placeholder: false,
                is_screenshot: false,
                extension: Some("xmp".to_owned()),
            };
            let all = vec![photo.clone(), xmp];
            let photos = vec![photo];
            let mut st = PhotoFolderState::default();
            let reqs = st.plan_metadata_probes(&all, &photos, false);
            let probes: Vec<_> = reqs
                .into_iter()
                .map(|r| PhotoMetadataProbeResult {
                    outcome: edge.inspect_metadata(
                        Path::new("/root"),
                        &r.rel_path,
                        r.sidecar_path.as_deref(),
                        r.sidecar_state,
                        false,
                    ),
                    request: r,
                })
                .collect();
            st.apply_walk_and_probes(&all, &photos, probes, true, &BTreeSet::new(), false);
            st.mark_full_scan_completed(PhotoCollectionStatus {
                contract_version: 1,
                collection: col.clone(),
                display_name: "Photos".to_owned(),
                state: crate::photo_contract::PhotoCollectionState::On,
                substate: "ready".to_owned(),
                interpretation: Some(FolderInterpretation::PersonalPhotoCollection),
                keep_originals: mode == PhotoDeliveryMode::Original,
                selection_revision: Some("srev-1".to_owned()),
                attention: None,
                device_attention: Vec::new(),
                counts: Default::default(),
                history_estimates: BTreeMap::new(),
                upgrade_state:
                    crate::photo_contract::FolderPhotoUpgradeState::SharedPhotoPathActive,
                recognized_export: None,
            });
            let cid = st.items.keys().next().unwrap().clone();
            let lease = CollectionWantedItem {
                candidate_id: cid.clone(),
                submitter_local_id: Some(cid.clone()),
                cloud_id: None,
                relative_path: Some("shot.jpg".to_owned()),
                wanted_revision: "wrev-1".to_owned(),
                selection_revision: "srev-1".to_owned(),
                delivery_mode: mode,
                max_edge: (mode == PhotoDeliveryMode::Preview512).then_some(512),
                max_bytes: if mode == PhotoDeliveryMode::Preview512 {
                    PREVIEW_512_MAX_BYTES
                } else {
                    ORIGINAL_MAX_BYTES
                },
                captured_at: Some("2026-07-01T10:00:00Z".to_owned()),
                reason_kind: "keep".to_owned(),
                can_report_gone: true,
                lease_expires_at: None,
            };
            st.record_wanted_batch(col.clone(), vec![lease.clone()]);
            (st, cid, lease)
        };

        // 1. Original post-read replacement TOCTOU -> RevisionChanged, synced/bound cleared, reprobe_required.
        let edge_toctou = ScriptedStatEdge::new();
        let (mut st, cid, lease) = make_synced_state(&edge_toctou, PhotoDeliveryMode::Original);
        edge_toctou.set_stats(
            "shot.jpg",
            vec![
                stat_ok,
                PhotoFileStat::Present {
                    inode: Some((1, 42)),
                    size_bytes: 1000,
                    mtime_ms: t2,
                    resident: true,
                    is_placeholder: false,
                },
            ],
        );
        match st.prepare_wanted_upload(&edge_toctou, Path::new("/root"), &lease, false, true) {
            WantedPreparationOutcome::NonCopy(rep) => {
                assert_eq!(rep.status, WantedNonCopyStatus::RevisionChanged);
                assert_eq!(rep.current_revision, None);
            }
            other => panic!("Original post-read TOCTOU must return RevisionChanged, got {other:?}"),
        }
        assert_eq!(st.items[&cid].synced_revision, None);
        assert_eq!(st.pending_wanted[&cid].bound_revision, None);
        assert!(st.items[&cid].reprobe_required);
        assert!(st.items[&cid].edited);

        // 2. after_stat == Unmounted on BOTH Original and Preview512 -> HoldOffline without mutating state.
        for mode in [PhotoDeliveryMode::Original, PhotoDeliveryMode::Preview512] {
            let edge_unm = ScriptedStatEdge::new();
            let (mut st, cid, lease) = make_synced_state(&edge_unm, mode);
            let orig_synced = st.items[&cid].synced_revision.clone();
            edge_unm.set_stats("shot.jpg", vec![stat_ok, PhotoFileStat::Unmounted]);
            let out = st.prepare_wanted_upload(&edge_unm, Path::new("/root"), &lease, false, true);
            assert_eq!(out, WantedPreparationOutcome::HoldOffline, "mode={mode:?}");
            assert_eq!(st.items[&cid].synced_revision, orig_synced);
            assert!(!st.items[&cid].edited);
            assert!(!st.items[&cid].reprobe_required);
        }

        // 3. Sidecar stat Unmounted -> HoldOffline; Unavailable -> NonCopy(Unavailable), zero state clobber.
        let edge_sc_unm = ScriptedStatEdge::new();
        let (mut st_u, cid_u, lease_u) =
            make_synced_state(&edge_sc_unm, PhotoDeliveryMode::Original);
        let orig_synced_u = st_u.items[&cid_u].synced_revision.clone();
        edge_sc_unm.set_stats("shot.xmp", vec![PhotoFileStat::Unmounted]);
        assert_eq!(
            st_u.prepare_wanted_upload(&edge_sc_unm, Path::new("/root"), &lease_u, false, true),
            WantedPreparationOutcome::HoldOffline
        );
        assert_eq!(st_u.items[&cid_u].synced_revision, orig_synced_u);
        assert!(!st_u.items[&cid_u].edited);
        assert!(!st_u.items[&cid_u].reprobe_required);

        let edge_sc_unavail = ScriptedStatEdge::new();
        let (mut st_a, cid_a, lease_a) =
            make_synced_state(&edge_sc_unavail, PhotoDeliveryMode::Original);
        let orig_synced_a = st_a.items[&cid_a].synced_revision.clone();
        edge_sc_unavail.set_stats("shot.xmp", vec![PhotoFileStat::Unavailable]);
        match st_a.prepare_wanted_upload(
            &edge_sc_unavail,
            Path::new("/root"),
            &lease_a,
            false,
            true,
        ) {
            WantedPreparationOutcome::NonCopy(rep) => {
                assert_eq!(rep.status, WantedNonCopyStatus::Unavailable);
            }
            other => panic!("sidecar Unavailable must map to NonCopy(Unavailable), got {other:?}"),
        }
        assert_eq!(st_a.items[&cid_a].synced_revision, orig_synced_a);
        assert!(!st_a.items[&cid_a].edited);
        assert!(!st_a.items[&cid_a].reprobe_required);
    }

    #[test]
    fn sidecar_only_edit_preserves_original_rendition_kind_in_both_observation_orders() {
        let col = PhotoCollectionRef::Folder {
            device_cid: "cid-1".to_owned(),
            folder_id: "photos-1".to_owned(),
        };
        let make_status = || PhotoCollectionStatus {
            contract_version: 1,
            collection: col.clone(),
            display_name: "Photos".to_owned(),
            state: crate::photo_contract::PhotoCollectionState::On,
            substate: "ready".to_owned(),
            interpretation: Some(FolderInterpretation::PersonalPhotoCollection),
            keep_originals: true,
            selection_revision: Some("srev-1".to_owned()),
            attention: None,
            device_attention: Vec::new(),
            counts: Default::default(),
            history_estimates: BTreeMap::new(),
            upgrade_state: crate::photo_contract::FolderPhotoUpgradeState::SharedPhotoPathActive,
            recognized_export: None,
        };
        let t1 = 1_700_000_000_000i64;
        let t2 = 1_700_000_060_000i64;

        for prepare_first in [true, false] {
            let edge = MockEdge::new();
            edge.put(
                "shot.jpg",
                PhotoFileStat::Present {
                    inode: Some((1, 42)),
                    size_bytes: 1000,
                    mtime_ms: t1,
                    resident: true,
                    is_placeholder: false,
                },
                Some(sample_meta("2026-07-01T10:00:00Z")),
                vec![0x11u8; 1000],
            );
            edge.put(
                "shot.xmp",
                PhotoFileStat::Present {
                    inode: Some((1, 43)),
                    size_bytes: 200,
                    mtime_ms: t1,
                    resident: true,
                    is_placeholder: false,
                },
                None,
                vec![b'a'; 200],
            );
            let photo = WalkedPhotoFile {
                rel_path: "shot.jpg".to_owned(),
                inode: Some((1, 42)),
                size_bytes: 1000,
                mtime_ms: t1,
                resident: true,
                is_placeholder: false,
                is_screenshot: false,
                extension: Some("jpg".to_owned()),
            };
            let xmp1 = WalkedPhotoFile {
                rel_path: "shot.xmp".to_owned(),
                inode: Some((1, 43)),
                size_bytes: 200,
                mtime_ms: t1,
                resident: true,
                is_placeholder: false,
                is_screenshot: false,
                extension: Some("xmp".to_owned()),
            };
            let mut st = PhotoFolderState::default();
            let all1 = vec![photo.clone(), xmp1];
            let photos = vec![photo.clone()];
            let reqs = st.plan_metadata_probes(&all1, &photos, false);
            let probes: Vec<_> = reqs
                .into_iter()
                .map(|r| PhotoMetadataProbeResult {
                    outcome: edge.inspect_metadata(
                        Path::new("/root"),
                        &r.rel_path,
                        r.sidecar_path.as_deref(),
                        r.sidecar_state,
                        false,
                    ),
                    request: r,
                })
                .collect();
            st.apply_walk_and_probes(&all1, &photos, probes, true, &BTreeSet::new(), false);
            st.mark_full_scan_completed(make_status());
            let cid = st.items.keys().next().unwrap().clone();
            let lease_a = CollectionWantedItem {
                candidate_id: cid.clone(),
                submitter_local_id: Some(cid.clone()),
                cloud_id: None,
                relative_path: Some("shot.jpg".to_owned()),
                wanted_revision: "wrev-a".to_owned(),
                selection_revision: "srev-1".to_owned(),
                delivery_mode: PhotoDeliveryMode::Original,
                max_edge: None,
                max_bytes: ORIGINAL_MAX_BYTES,
                captured_at: Some("2026-07-01T10:00:00Z".to_owned()),
                reason_kind: "keep".to_owned(),
                can_report_gone: true,
                lease_expires_at: None,
            };
            st.record_wanted_batch(col.clone(), vec![lease_a.clone()]);

            // Edit ONLY shot.xmp; image (size_bytes, mtime_ms) stays untouched.
            edge.put(
                "shot.xmp",
                PhotoFileStat::Present {
                    inode: Some((1, 43)),
                    size_bytes: 240,
                    mtime_ms: t2,
                    resident: true,
                    is_placeholder: false,
                },
                None,
                vec![b'b'; 240],
            );
            let xmp2 = WalkedPhotoFile {
                rel_path: "shot.xmp".to_owned(),
                inode: Some((1, 43)),
                size_bytes: 240,
                mtime_ms: t2,
                resident: true,
                is_placeholder: false,
                is_screenshot: false,
                extension: Some("xmp".to_owned()),
            };
            let all2 = vec![photo.clone(), xmp2];

            if prepare_first {
                assert!(matches!(
                    st.prepare_wanted_upload(&edge, Path::new("/root"), &lease_a, false, true),
                    WantedPreparationOutcome::NonCopy(ref rep)
                        if rep.status == WantedNonCopyStatus::RevisionChanged
                ));
                assert!(
                    !st.items[&cid].edited,
                    "prepare-first sidecar edit must not set edited"
                );
                st.release_wanted_after_non_copy(
                    &cid,
                    "wrev-a",
                    WantedNonCopyStatus::RevisionChanged,
                );
            }

            let reqs2 = st.plan_metadata_probes(&all2, &photos, false);
            assert_eq!(reqs2.len(), 1);
            let probes2: Vec<_> = reqs2
                .into_iter()
                .map(|r| PhotoMetadataProbeResult {
                    outcome: edge.inspect_metadata(
                        Path::new("/root"),
                        &r.rel_path,
                        r.sidecar_path.as_deref(),
                        r.sidecar_state,
                        false,
                    ),
                    request: r,
                })
                .collect();
            st.apply_walk_and_probes(&all2, &photos, probes2, true, &BTreeSet::new(), false);
            assert!(
                !st.items[&cid].edited,
                "prepare_first={prepare_first}: sidecar-only edit must keep edited=false"
            );
            let changes = st.build_pending_changes("photos-1", true);
            assert_eq!(changes.len(), 1);
            st.mark_changes_applied(&changes[0], make_status());

            if !prepare_first {
                assert!(matches!(
                    st.prepare_wanted_upload(&edge, Path::new("/root"), &lease_a, false, true),
                    WantedPreparationOutcome::NonCopy(ref rep)
                        if rep.status == WantedNonCopyStatus::RevisionChanged
                ));
                assert!(!st.items[&cid].edited);
                st.release_wanted_after_non_copy(
                    &cid,
                    "wrev-a",
                    WantedNonCopyStatus::RevisionChanged,
                );
            }
            assert_eq!(edge.counters.snapshot().full_reads, 0);

            let mut lease_b = lease_a;
            lease_b.wanted_revision = "wrev-b".to_owned();
            st.record_wanted_batch(col.clone(), vec![lease_b.clone()]);
            match st.prepare_wanted_upload(&edge, Path::new("/root"), &lease_b, false, true) {
                WantedPreparationOutcome::Upload { meta_photo, .. } => {
                    assert_eq!(
                        meta_photo.rendition_kind,
                        RenditionKind::Original,
                        "prepare_first={prepare_first}: sidecar-only edit must deliver RenditionKind::Original"
                    );
                }
                other => panic!("expected Upload on lease B, got {other:?}"),
            }
        }
    }

    #[test]
    fn per_item_reprobe_corrupt_overwrite_and_downed_submount_do_not_stall_siblings() {
        let col = PhotoCollectionRef::Folder {
            device_cid: "cid-1".to_owned(),
            folder_id: "photos-1".to_owned(),
        };
        let make_status = || PhotoCollectionStatus {
            contract_version: 1,
            collection: col.clone(),
            display_name: "Photos".to_owned(),
            state: crate::photo_contract::PhotoCollectionState::On,
            substate: "ready".to_owned(),
            interpretation: Some(FolderInterpretation::PersonalPhotoCollection),
            keep_originals: true,
            selection_revision: Some("srev-1".to_owned()),
            attention: None,
            device_attention: Vec::new(),
            counts: Default::default(),
            history_estimates: BTreeMap::new(),
            upgrade_state: crate::photo_contract::FolderPhotoUpgradeState::SharedPhotoPathActive,
            recognized_export: None,
        };
        let t1 = 1_700_000_000_000i64;
        let t2 = 1_700_000_060_000i64;
        let edge = MockEdge::new();
        for (rel, ino, fill) in [("a.jpg", 10u64, 0x11u8), ("sub/b.jpg", 20u64, 0x22u8)] {
            edge.put(
                rel,
                PhotoFileStat::Present {
                    inode: Some((1, ino)),
                    size_bytes: 1000,
                    mtime_ms: t1,
                    resident: true,
                    is_placeholder: false,
                },
                Some(sample_meta("2026-07-01T10:00:00Z")),
                vec![fill; 1000],
            );
        }
        let walked1 = vec![
            WalkedPhotoFile {
                rel_path: "a.jpg".to_owned(),
                inode: Some((1, 10)),
                size_bytes: 1000,
                mtime_ms: t1,
                resident: true,
                is_placeholder: false,
                is_screenshot: false,
                extension: Some("jpg".to_owned()),
            },
            WalkedPhotoFile {
                rel_path: "sub/b.jpg".to_owned(),
                inode: Some((1, 20)),
                size_bytes: 1000,
                mtime_ms: t1,
                resident: true,
                is_placeholder: false,
                is_screenshot: false,
                extension: Some("jpg".to_owned()),
            },
        ];
        let mut st = PhotoFolderState::default();
        let reqs = st.plan_metadata_probes(&walked1, &walked1, false);
        let probes: Vec<_> = reqs
            .into_iter()
            .map(|r| PhotoMetadataProbeResult {
                outcome: edge.inspect_metadata(
                    Path::new("/root"),
                    &r.rel_path,
                    None,
                    SidecarPairingState::None,
                    false,
                ),
                request: r,
            })
            .collect();
        st.apply_walk_and_probes(&walked1, &walked1, probes, true, &BTreeSet::new(), false);
        st.mark_full_scan_completed(make_status());

        let cid_a = st
            .items
            .values()
            .find(|i| i.rel_path == "a.jpg")
            .unwrap()
            .candidate_id
            .clone();
        let cid_b = st
            .items
            .values()
            .find(|i| i.rel_path == "sub/b.jpg")
            .unwrap()
            .candidate_id
            .clone();

        let make_lease = |cid: &str, rel: &str, wrev: &str| CollectionWantedItem {
            candidate_id: cid.to_owned(),
            submitter_local_id: Some(cid.to_owned()),
            cloud_id: None,
            relative_path: Some(rel.to_owned()),
            wanted_revision: wrev.to_owned(),
            selection_revision: "srev-1".to_owned(),
            delivery_mode: PhotoDeliveryMode::Original,
            max_edge: None,
            max_bytes: ORIGINAL_MAX_BYTES,
            captured_at: Some("2026-07-01T10:00:00Z".to_owned()),
            reason_kind: "keep".to_owned(),
            can_report_gone: true,
            lease_expires_at: None,
        };
        let lease_a = make_lease(&cid_a, "a.jpg", "wrev-a");
        let lease_b = make_lease(&cid_b, "sub/b.jpg", "wrev-b");
        st.record_wanted_batch(col.clone(), vec![lease_a.clone(), lease_b.clone()]);

        // (a) Unwalked edit on a.jpg marks only a.jpg reprobe_required; build_pending_changes omits a.jpg,
        // and healthy sibling sub/b.jpg uploads normally.
        edge.put(
            "a.jpg",
            PhotoFileStat::Present {
                inode: Some((1, 10)),
                size_bytes: 1000,
                mtime_ms: t2,
                resident: true,
                is_placeholder: false,
            },
            None, // Overwritten with corrupt non-still bytes!
            vec![0x00u8; 1000],
        );
        assert!(matches!(
            st.prepare_wanted_upload(&edge, Path::new("/root"), &lease_a, false, true),
            WantedPreparationOutcome::NonCopy(ref rep)
                if rep.status == WantedNonCopyStatus::RevisionChanged
        ));
        assert!(st.items[&cid_a].reprobe_required);
        assert!(st.build_pending_changes("photos-1", true).is_empty());
        assert!(matches!(
            st.prepare_wanted_upload(&edge, Path::new("/root"), &lease_b, false, true),
            WantedPreparationOutcome::Upload { .. }
        ));

        // (b) Next walk probes corrupt a.jpg -> NotSupportedStill removes a.jpg from items & pending_wanted,
        // queues cid_a in pending_removed_ids, records rejected_headers, and never blocks sibling sub/b.jpg.
        let walked_corrupt = vec![
            WalkedPhotoFile {
                rel_path: "a.jpg".to_owned(),
                inode: Some((1, 10)),
                size_bytes: 1000,
                mtime_ms: t2,
                resident: true,
                is_placeholder: false,
                is_screenshot: false,
                extension: Some("jpg".to_owned()),
            },
            walked1[1].clone(),
        ];
        let reqs_c = st.plan_metadata_probes(&walked_corrupt, &walked_corrupt, false);
        assert_eq!(reqs_c.len(), 1);
        assert_eq!(reqs_c[0].rel_path, "a.jpg");
        let probes_c: Vec<_> = reqs_c
            .into_iter()
            .map(|r| PhotoMetadataProbeResult {
                outcome: edge.inspect_metadata(
                    Path::new("/root"),
                    &r.rel_path,
                    None,
                    SidecarPairingState::None,
                    false,
                ),
                request: r,
            })
            .collect();
        st.apply_walk_and_probes(
            &walked_corrupt,
            &walked_corrupt,
            probes_c,
            true,
            &BTreeSet::new(),
            false,
        );
        assert!(!st.items.contains_key(&cid_a));
        assert!(!st.pending_wanted.contains_key(&cid_a));
        assert!(st.pending_removed_ids.contains(&cid_a));
        assert_eq!(st.rejected_headers.get("a.jpg"), Some(&(1000, t2)));
        let chg_remove = st.build_pending_changes("photos-1", true);
        assert_eq!(chg_remove.len(), 1);
        assert_eq!(chg_remove[0].removed_ids, vec![cid_a]);
        assert!(chg_remove[0].added_or_updated.is_empty());
        st.mark_changes_applied(&chg_remove[0], make_status());

        // (c) sub/b.jpg with reprobe_required under a downed submount does not block healthy sibling c.jpg
        // from arriving, syncing via scan/changes, building a full scan, or uploading.
        st.items.get_mut(&cid_b).unwrap().reprobe_required = true;
        st.items.get_mut(&cid_b).unwrap().synced_revision = None;
        edge.put(
            "c.jpg",
            PhotoFileStat::Present {
                inode: Some((1, 30)),
                size_bytes: 1000,
                mtime_ms: t1,
                resident: true,
                is_placeholder: false,
            },
            Some(sample_meta("2026-07-02T10:00:00Z")),
            vec![0x33u8; 1000],
        );
        let walked_submount_down = vec![WalkedPhotoFile {
            rel_path: "c.jpg".to_owned(),
            inode: Some((1, 30)),
            size_bytes: 1000,
            mtime_ms: t1,
            resident: true,
            is_placeholder: false,
            is_screenshot: false,
            extension: Some("jpg".to_owned()),
        }];
        let downed: BTreeSet<String> = ["sub".to_owned()].into_iter().collect();
        let reqs_d = st.plan_metadata_probes(&walked_submount_down, &walked_submount_down, false);
        assert_eq!(reqs_d.len(), 1);
        assert_eq!(reqs_d[0].rel_path, "c.jpg");
        let probes_d: Vec<_> = reqs_d
            .into_iter()
            .map(|r| PhotoMetadataProbeResult {
                outcome: edge.inspect_metadata(
                    Path::new("/root"),
                    &r.rel_path,
                    None,
                    SidecarPairingState::None,
                    false,
                ),
                request: r,
            })
            .collect();
        st.apply_walk_and_probes(
            &walked_submount_down,
            &walked_submount_down,
            probes_d,
            true,
            &downed,
            false,
        );
        // sub/b.jpg preserved under downed submount (still reprobe_required), c.jpg reported cleanly.
        assert!(st.items.contains_key(&cid_b));
        let cid_c = st
            .items
            .values()
            .find(|i| i.rel_path == "c.jpg")
            .unwrap()
            .candidate_id
            .clone();
        let chg_c = st.build_pending_changes("photos-1", true);
        assert_eq!(chg_c.len(), 1);
        assert_eq!(chg_c[0].added_or_updated.len(), 1);
        assert_eq!(chg_c[0].added_or_updated[0].candidate_id, cid_c);
        // Full scan also omits stale reprobe_required sub/b.jpg while including healthy c.jpg.
        let (start, batches, _finish) = st.build_full_scan(
            "photos-1",
            "scan-2".to_owned(),
            "Photos",
            "Workstation",
            "linux",
            FolderInterpretation::PersonalPhotoCollection,
            true,
            None,
        );
        assert_eq!(start.total_items, 1);
        assert_eq!(batches[0].candidates[0].candidate_id, cid_c);
        st.mark_changes_applied(&chg_c[0], make_status());
        let lease_c = make_lease(&cid_c, "c.jpg", "wrev-c");
        st.record_wanted_batch(col, vec![lease_c.clone()]);
        assert!(matches!(
            st.prepare_wanted_upload(&edge, Path::new("/root"), &lease_c, false, true),
            WantedPreparationOutcome::Upload { .. }
        ));
    }

    #[test]
    fn legacy_upgrade_cases_rejected_headers_non_deadlock_and_inflight_configure_safety() {
        let col = PhotoCollectionRef::Folder {
            device_cid: "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
                .to_owned(),
            folder_id: "photos-1".to_owned(),
        };
        let make_status = |chosen_none: bool, chosen_30d: bool| {
            let mut est = BTreeMap::new();
            est.insert(
                "none".to_owned(),
                crate::photo_contract::CollectionRangeEstimate {
                    covered: chosen_none,
                    ..Default::default()
                },
            );
            est.insert(
                "30d".to_owned(),
                crate::photo_contract::CollectionRangeEstimate {
                    covered: chosen_30d,
                    delta_photos: if chosen_30d { 0 } else { 2 },
                    ..Default::default()
                },
            );
            PhotoCollectionStatus {
                contract_version: 1,
                collection: col.clone(),
                display_name: "Photos".to_owned(),
                state: if chosen_none || chosen_30d {
                    PhotoCollectionState::On
                } else {
                    PhotoCollectionState::SettingUp
                },
                substate: if chosen_none || chosen_30d {
                    "steady".to_owned()
                } else {
                    "choose".to_owned()
                },
                interpretation: Some(FolderInterpretation::Mixed),
                keep_originals: false,
                selection_revision: Some("srev-1".to_owned()),
                attention: None,
                device_attention: Vec::new(),
                counts: Default::default(),
                history_estimates: est,
                upgrade_state: if chosen_none || chosen_30d {
                    crate::photo_contract::FolderPhotoUpgradeState::SharedPhotoPathActive
                } else {
                    crate::photo_contract::FolderPhotoUpgradeState::PendingChoice
                },
                recognized_export: None,
            }
        };

        // Case A: already synced legacy state (`scan_completed: true, config_dirty: false, pending_range: null`).
        let case_a_json = serde_json::json!({
            "schema": 1,
            "next_seq": 3,
            "scan_completed": true,
            "needs_full_scan": false,
            "bootstrap_zero_scan_pending": false,
            "config_dirty": false,
            "pending_range": null,
            "pending_widen_range": null
        });
        let st_a = PhotoFolderState::from_json_bytes(&serde_json::to_vec(&case_a_json).unwrap());
        assert!(st_a.pending_initial_range.is_none());
        assert!(!st_a.has_pending_configure());
        assert!(!st_a.needs_walk_before_full_scan);

        // Case B: unsynced legacy pending_widen_range:"all" + needs_full_scan:true + empty items.
        let case_b_json = serde_json::json!({
            "schema": 1,
            "next_seq": 1,
            "scan_completed": true,
            "needs_full_scan": true,
            "bootstrap_zero_scan_pending": false,
            "config_dirty": true,
            "pending_range": null,
            "pending_widen_range": "all"
        });
        let mut st_b =
            PhotoFolderState::from_json_bytes(&serde_json::to_vec(&case_b_json).unwrap());
        assert_eq!(st_b.pending_initial_range, Some(RangeSpec::none()));
        assert!(st_b.needs_walk_before_full_scan);
        assert!(!st_b.interpretation_dirty);
        assert!(!st_b.keep_originals_dirty);
        assert!(!st_b.pause_dirty);
        // Persisted output omits legacy keys completely.
        let reserialized = String::from_utf8(st_b.to_json_bytes().unwrap()).unwrap();
        assert!(!reserialized.contains("pending_range"));
        assert!(!reserialized.contains("pending_widen_range"));
        assert!(!reserialized.contains("config_dirty"));

        // Hydrating a journal status with H-confirmed 30d clears pending_initial_range immediately!
        assert!(st_b.hydrate_status(make_status(false, true)));
        assert!(st_b.pending_initial_range.is_none());

        // Cached rejected_headers file + empty/unchanged folder must clear needs_walk_before_full_scan!
        let mut st_rej = PhotoFolderState::default();
        st_rej.prepare_new_folder_setup();
        st_rej
            .rejected_headers
            .insert("corrupt.jpg".to_owned(), (128, 1_700_000_000_000));
        let walked = vec![WalkedPhotoFile {
            rel_path: "corrupt.jpg".to_owned(),
            inode: Some((1, 55)),
            size_bytes: 128,
            mtime_ms: 1_700_000_000_000,
            resident: true,
            is_placeholder: false,
            is_screenshot: false,
            extension: Some("jpg".to_owned()),
        }];
        let reqs = st_rej.plan_metadata_probes(&walked, &walked, false);
        assert!(reqs.is_empty());
        let changed = st_rej.apply_walk_and_probes(
            &walked,
            &walked,
            Vec::new(),
            true,
            &BTreeSet::new(),
            false,
        );
        assert!(changed);
        assert!(
            !st_rej.needs_walk_before_full_scan,
            "unchanged rejected_headers entry must not deadlock needs_walk_before_full_scan"
        );

        // In-flight configure dirty-flag safety: sending keep_originals=true while local state
        // concurrently flips to false preserves keep_originals_dirty = true!
        let mut st_inf = PhotoFolderState {
            keep_originals_dirty: true,
            interpretation_dirty: true,
            pause_dirty: true,
            pending_initial_range: Some(RangeSpec::none()),
            ..PhotoFolderState::default()
        };
        let sent = FolderPhotoConfigureRequest {
            folder_id: "photos-1".to_owned(),
            interpretation: Some(FolderInterpretation::PersonalPhotoCollection),
            keep_originals: Some(true),
            initial_range: Some(RangeSpec::none()),
            paused: Some(true),
            ..FolderPhotoConfigureRequest::default()
        };
        // Older 15.9.0 peer response (substate=choose, neither none nor 30d covered):
        // pending_initial_range still clears (fail closed), interpretation/pause match -> clear,
        // keep_originals flipped to false locally -> keep_originals_dirty STAYS true!
        st_inf.mark_configure_applied(
            &sent,
            FolderInterpretation::PersonalPhotoCollection,
            false,
            None,
            true,
            make_status(false, false),
        );
        assert!(st_inf.pending_initial_range.is_none());
        assert!(!st_inf.interpretation_dirty);
        assert!(!st_inf.pause_dirty);
        assert!(st_inf.keep_originals_dirty);

        // record_wanted_response flags status_refresh_needed and tracks journal_paused!
        st_inf.status_refresh_needed = false;
        st_inf.record_wanted_response(
            col.clone(),
            Some("srev-2".to_owned()),
            true,
            Some(RangeSpec::days_30()),
            Vec::new(),
        );
        assert!(st_inf.status_refresh_needed);
        assert!(st_inf.journal_paused);
        st_inf.record_wanted_response(
            col.clone(),
            Some("srev-2".to_owned()),
            false,
            Some(RangeSpec::days_30()),
            Vec::new(),
        );
        assert!(!st_inf.journal_paused);

        // Legacy !scan_completed migration + prepare_new_folder_setup + restart_setup MUST NOT
        // infer activate_on_full_scan = true.
        let legacy_incomplete = serde_json::json!({
            "schema": 1,
            "next_seq": 1,
            "scan_completed": false,
            "needs_full_scan": true,
            "bootstrap_zero_scan_pending": false,
            "config_dirty": true,
            "pending_range": "all"
        });
        let st_inc =
            PhotoFolderState::from_json_bytes(&serde_json::to_vec(&legacy_incomplete).unwrap());
        assert!(!st_inc.activate_on_full_scan);
        assert!(!st_rej.activate_on_full_scan);
        let mut st_rst = PhotoFolderState {
            activate_on_full_scan: true,
            ..PhotoFolderState::default()
        };
        st_rst.restart_setup();
        assert!(!st_rst.activate_on_full_scan);

        // Ambiguous legacy `activate_on_full_scan: true` from pre-hardening builds is
        // ignored on load, while the distinct `owner_reactivate_on_full_scan: true` key
        // deserializes as explicit owner reactivation intent.
        let legacy_ambiguous = PhotoFolderState::from_json_bytes(
            br#"{"schema":1,"next_seq":7,"activate_on_full_scan":true,"needs_full_scan":true}"#,
        );
        assert_eq!(legacy_ambiguous.next_seq, 7);
        assert!(
            !legacy_ambiguous.activate_on_full_scan,
            "legacy ambiguous activate_on_full_scan key must be ignored on load"
        );
        let explicit_reactivate = PhotoFolderState::from_json_bytes(
            br#"{"schema":1,"next_seq":7,"owner_reactivate_on_full_scan":true,"needs_full_scan":true}"#,
        );
        assert_eq!(explicit_reactivate.next_seq, 7);
        assert!(
            explicit_reactivate.activate_on_full_scan,
            "distinct owner_reactivate_on_full_scan key must deserialize to true"
        );
        let serialized = String::from_utf8(explicit_reactivate.to_json_bytes().unwrap()).unwrap();
        assert!(
            serialized.contains("\"owner_reactivate_on_full_scan\":true")
                || serialized.contains("\"owner_reactivate_on_full_scan\": true")
        );
        assert!(!serialized.contains("\"activate_on_full_scan\""));

        // Two-pass prior-journal (15.9) safety + pre-send atomic one-shot seed + safe
        // never_set_up reconciliation + fresh default false omission + facet ownership:
        let mut st_default_false = PhotoFolderState {
            scan_completed: false,
            initial_seed_pending: true,
            ..PhotoFolderState::default()
        };
        let (start_f1, _, _) = st_default_false.build_full_scan(
            "photos-1",
            "scan-f1".to_owned(),
            "Photos",
            "Box",
            "linux",
            FolderInterpretation::Mixed,
            false,
            Some("family"),
        );
        assert_eq!(start_f1.interpretation, Some(FolderInterpretation::Mixed));
        assert!(
            start_f1.keep_originals.is_none(),
            "fresh default keep_originals=false must be omitted on scan/start"
        );
        assert_eq!(start_f1.facet.as_deref(), Some("family"));
        // Pre-send atomic spend clears initial_seed_pending and sets needs_initial_seed_reconcile.
        st_default_false.initial_seed_pending = false;
        st_default_false.needs_initial_seed_reconcile = true;
        let mut st_reconcile_never =
            PhotoFolderState::from_json_bytes(&st_default_false.to_json_bytes().unwrap());
        assert!(!st_reconcile_never.initial_seed_pending);
        assert!(st_reconcile_never.needs_initial_seed_reconcile);
        // Subcase A: first scan/start NEVER arrived -> status reports ReadyToSetUp / never_set_up
        // with interpretation=None -> hydrate_status safely re-arms initial_seed_pending!
        let never_status = PhotoCollectionStatus {
            contract_version: 1,
            collection: col.clone(),
            display_name: "Photos".to_owned(),
            state: PhotoCollectionState::ReadyToSetUp,
            substate: "never_set_up".to_owned(),
            interpretation: None,
            keep_originals: false,
            selection_revision: None,
            attention: None,
            device_attention: Vec::new(),
            counts: PhotoCollectionCounts::default(),
            history_estimates: BTreeMap::new(),
            upgrade_state: FolderPhotoUpgradeState::LegacyInlineOnly,
            recognized_export: None,
        };
        assert!(st_reconcile_never.hydrate_status(never_status));
        assert!(!st_reconcile_never.needs_initial_seed_reconcile);
        assert!(
            st_reconcile_never.initial_seed_pending,
            "never_set_up reconciliation must safely re-arm initial_seed_pending"
        );

        // Subcase B: first scan/start DID arrive (e.g. non-default keep_originals=true + facet),
        // reply dropped, and H edited keep_originals=false on 15.9 -> status reports existing
        // collection -> hydrate_status keeps initial_seed_pending=false so retry omits all seeds!
        let mut st_reconcile_existing =
            PhotoFolderState::from_json_bytes(&st_default_false.to_json_bytes().unwrap());
        let existing_status = PhotoCollectionStatus {
            contract_version: 1,
            collection: col.clone(),
            display_name: "Photos".to_owned(),
            state: PhotoCollectionState::SettingUp,
            substate: "scanning".to_owned(),
            interpretation: Some(FolderInterpretation::PersonalPhotoCollection),
            keep_originals: false,
            selection_revision: None,
            attention: None,
            device_attention: Vec::new(),
            counts: PhotoCollectionCounts::default(),
            history_estimates: BTreeMap::new(),
            upgrade_state: FolderPhotoUpgradeState::PendingChoice,
            recognized_export: None,
        };
        assert!(st_reconcile_existing.hydrate_status(existing_status));
        assert!(!st_reconcile_existing.needs_initial_seed_reconcile);
        assert!(!st_reconcile_existing.initial_seed_pending);
        let (start_after_lost, _, _) = st_reconcile_existing.build_full_scan(
            "photos-1",
            "scan-after-lost".to_owned(),
            "Photos",
            "Box",
            "linux",
            FolderInterpretation::PersonalPhotoCollection,
            true,
            Some("work"),
        );
        assert!(start_after_lost.interpretation.is_none());
        assert!(start_after_lost.keep_originals.is_none());
        assert!(start_after_lost.facet.is_none());

        // Pass 2 (initial setup with keep_originals=true + facet): first scan/start sends
        // Some(true) + facet once; after mark_scan_started + reload (interrupted scan/finish
        // with H editing keep_originals=false / facet="travel" on 15.9 and NO device edit),
        // retry scan/start omits interpretation, keep_originals, and facet!
        let mut st_initial = PhotoFolderState {
            scan_completed: false,
            initial_seed_pending: true,
            ..PhotoFolderState::default()
        };
        let (init_start, _, _) = st_initial.build_full_scan(
            "photos-1",
            "scan-init".to_owned(),
            "Photos",
            "Box",
            "linux",
            FolderInterpretation::PersonalPhotoCollection,
            true,
            Some("work"),
        );
        assert_eq!(
            init_start.interpretation,
            Some(FolderInterpretation::PersonalPhotoCollection)
        );
        assert_eq!(init_start.keep_originals, Some(true));
        assert_eq!(init_start.facet.as_deref(), Some("work"));
        st_initial.mark_scan_started(col.clone());
        let st_initial_reloaded =
            PhotoFolderState::from_json_bytes(&st_initial.to_json_bytes().unwrap());
        assert!(!st_initial_reloaded.initial_seed_pending);
        assert!(!st_initial_reloaded.needs_initial_seed_reconcile);
        let (init_retry, _, _) = st_initial_reloaded.build_full_scan(
            "photos-1",
            "scan-init-retry".to_owned(),
            "Photos",
            "Box",
            "linux",
            FolderInterpretation::PersonalPhotoCollection,
            true,
            Some("work"),
        );
        assert!(init_retry.interpretation.is_none());
        assert!(init_retry.keep_originals.is_none());
        assert!(init_retry.facet.is_none());

        // Explicit post-setup dirty edits (e.g. after interrupted scan/finish) are omitted
        // from scan/start keep_originals/facet and NEVER cleared by mark_scan_started so
        // configure delivers them once!
        let mut st_interrupted = PhotoFolderState {
            scan_completed: false,
            initial_seed_pending: true,
            interpretation_dirty: true,
            keep_originals_dirty: true,
            facet_dirty: true,
            ..PhotoFolderState::default()
        };
        let (retry_start, _, _) = st_interrupted.build_full_scan(
            "photos-1",
            "scan-retry".to_owned(),
            "Photos",
            "Box",
            "linux",
            FolderInterpretation::PersonalPhotoCollection,
            true,
            Some("travel"),
        );
        assert!(
            retry_start.keep_originals.is_none(),
            "explicit dirty keep_originals edit must travel once via configure, not scan/start"
        );
        assert!(
            retry_start.facet.is_none(),
            "explicit dirty facet edit must travel once via configure, not scan/start"
        );
        st_interrupted.mark_scan_started(col.clone());
        assert!(
            st_interrupted.interpretation_dirty
                && st_interrupted.keep_originals_dirty
                && st_interrupted.facet_dirty,
            "mark_scan_started must preserve explicit dirty edits for configure"
        );

        // On rescan (scan_completed == true), build_full_scan omits interpretation,
        // keep_originals, and facet, and mark_scan_started leaves dirty flags intact.
        let mut st_rescan = PhotoFolderState {
            scan_completed: true,
            initial_seed_pending: false,
            interpretation_dirty: true,
            keep_originals_dirty: true,
            facet_dirty: true,
            ..PhotoFolderState::default()
        };
        let (rescan_start, _, _) = st_rescan.build_full_scan(
            "photos-1",
            "scan-2".to_owned(),
            "Photos",
            "Box",
            "linux",
            FolderInterpretation::PersonalPhotoCollection,
            true,
            Some("work"),
        );
        assert!(rescan_start.interpretation.is_none());
        assert!(rescan_start.keep_originals.is_none());
        assert!(rescan_start.facet.is_none());
        st_rescan.mark_scan_started(col);
        assert!(st_rescan.interpretation_dirty);
        assert!(st_rescan.keep_originals_dirty);
        assert!(st_rescan.facet_dirty);
    }

    #[test]
    fn shared_pre_send_full_scan_spend_and_rollback_covers_all_flag_combinations() {
        // 1. Neither activate nor initial seed -> None (no durable write needed).
        let mut st_none = PhotoFolderState {
            activate_on_full_scan: false,
            initial_seed_pending: false,
            needs_initial_seed_reconcile: false,
            ..PhotoFolderState::default()
        };
        assert!(st_none.spend_pre_send_full_scan().is_none());
        assert!(!st_none.activate_on_full_scan);
        assert!(!st_none.initial_seed_pending);
        assert!(!st_none.needs_initial_seed_reconcile);

        // 2. Activate-only -> spends activate, leaves needs_initial_seed_reconcile=false; rollback restores.
        let mut st_act = PhotoFolderState {
            activate_on_full_scan: true,
            initial_seed_pending: false,
            needs_initial_seed_reconcile: false,
            ..PhotoFolderState::default()
        };
        let snap_act = st_act.spend_pre_send_full_scan().unwrap();
        assert!(!st_act.activate_on_full_scan);
        assert!(!st_act.initial_seed_pending);
        assert!(!st_act.needs_initial_seed_reconcile);
        st_act.rollback_pre_send_full_scan_spend(snap_act);
        assert!(st_act.activate_on_full_scan);
        assert!(!st_act.initial_seed_pending);
        assert!(!st_act.needs_initial_seed_reconcile);

        // 3. Seed-only -> spends seed and arms needs_initial_seed_reconcile=true; rollback restores.
        let mut st_seed = PhotoFolderState {
            activate_on_full_scan: false,
            initial_seed_pending: true,
            needs_initial_seed_reconcile: false,
            ..PhotoFolderState::default()
        };
        let snap_seed = st_seed.spend_pre_send_full_scan().unwrap();
        assert!(!st_seed.activate_on_full_scan);
        assert!(!st_seed.initial_seed_pending);
        assert!(st_seed.needs_initial_seed_reconcile);
        st_seed.rollback_pre_send_full_scan_spend(snap_seed);
        assert!(!st_seed.activate_on_full_scan);
        assert!(st_seed.initial_seed_pending);
        assert!(!st_seed.needs_initial_seed_reconcile);

        // 4. Both activate + seed -> atomically spends both and arms reconcile; rollback restores both.
        let mut st_both = PhotoFolderState {
            activate_on_full_scan: true,
            initial_seed_pending: true,
            needs_initial_seed_reconcile: false,
            ..PhotoFolderState::default()
        };
        let snap_both = st_both.spend_pre_send_full_scan().unwrap();
        assert!(!st_both.activate_on_full_scan);
        assert!(!st_both.initial_seed_pending);
        assert!(st_both.needs_initial_seed_reconcile);
        st_both.rollback_pre_send_full_scan_spend(snap_both);
        assert!(st_both.activate_on_full_scan);
        assert!(st_both.initial_seed_pending);
        assert!(!st_both.needs_initial_seed_reconcile);
    }

    #[test]
    fn explicit_reactivation_without_initial_seed_includes_write_if_none_interpretation_only() {
        let st = PhotoFolderState {
            activate_on_full_scan: true,
            initial_seed_pending: false,
            needs_full_scan: true,
            ..PhotoFolderState::default()
        };
        let (start, _, _) = st.build_full_scan(
            "fld-reactivate",
            "scan-reactivate".to_owned(),
            "Photos",
            "Desk",
            "linux",
            FolderInterpretation::PersonalPhotoCollection,
            true,
            Some("work"),
        );
        assert!(start.activate);
        assert_eq!(
            start.interpretation,
            Some(FolderInterpretation::PersonalPhotoCollection)
        );
        assert_eq!(start.keep_originals, None);
        assert_eq!(start.facet, None);
    }
}
