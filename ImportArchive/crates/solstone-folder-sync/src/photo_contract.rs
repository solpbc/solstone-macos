// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! Wire-contract types for shared photo collections (libraries and watched
//! folders) and watched-folder photo device routes.
//!
//! These structures match the journal's `solstone.photo-collections-contract.v1`
//! schema and fixture bundle so Linux and Windows desktop folder senders share
//! one canonical Rust implementation.

use std::collections::BTreeMap;
use std::fmt;

use serde::de::{self, Deserializer};
use serde::{Deserialize, Serialize};

/// Version of the shared photo-collection contract schema family.
pub const PHOTO_COLLECTION_CONTRACT_VERSION: u32 = 1;

/// Default collection identifier for the primary Apple photo library.
pub const DEFAULT_APPLE_LIBRARY_COLLECTION_ID: &str = "photos_library";

/// Provider identifier for Apple PhotoKit libraries.
pub const APPLE_PHOTOKIT_PROVIDER: &str = "apple_photokit";

/// Legacy capability advertised in `/api/system/status` by explicit-test
/// pre-16.0.0 journals when watched-folder photo selection is enabled.
pub const FOLDER_PHOTOS_CAPABILITY: &str = "folder_photos";

/// Capability advertised in `/api/system/status` by 16.0.0+ journals when
/// watched-folder photo selection and copy delivery endpoints are enabled.
pub const FOLDER_PHOTOS_CAPABILITY_V2: &str = "folder_photos_v2";

/// Protocol-version header sent on the eight scoped
/// `/app/devices/ingest/folder/photos/*` routes so upgraded 16.0.0+ journals
/// distinguish fixed clients from legacy builds that cached `Supported`.
pub const FOLDER_PHOTOS_HEADER_NAME: &str = "X-Solstone-Folder-Photos";

/// Value for [`FOLDER_PHOTOS_HEADER_NAME`].
pub const FOLDER_PHOTOS_HEADER_VALUE: &str = "2";

/// Shared capability predicate for desktop clients: accept either the new
/// `folder_photos_v2` marker or the legacy `folder_photos` marker.
#[must_use]
pub fn journal_lists_folder_photos_capability(capabilities: &[String]) -> bool {
    capabilities
        .iter()
        .any(|cap| cap == FOLDER_PHOTOS_CAPABILITY_V2 || cap == FOLDER_PHOTOS_CAPABILITY)
}

/// Source identifier used on `POST /app/devices/ingest` for selected photo
/// pixel deliveries.
pub const PHOTOS_INGEST_SOURCE: &str = "photos";

/// Default maximum long edge (in pixels) for `preview_512` copy delivery.
pub const PREVIEW_512_MAX_EDGE: u32 = 512;

/// Maximum byte size (2 MiB) for a `preview_512` delivery upload.
pub const PREVIEW_512_MAX_BYTES: u64 = 2 * 1024 * 1024;

/// Maximum byte size (64 MiB) for an `original` delivery upload.
pub const ORIGINAL_MAX_BYTES: u64 = 64 * 1024 * 1024;

/// Submitted filename for a `preview_512` upload under `source = "photos"`.
pub const PREVIEW_SUBMITTED_FILENAME: &str = "library_photo.jpg";

/// Lowercase extensions natively supported by the journal for
/// `delivery_mode = "original"` uploads (`photo_original.<ext>`, <= 64 MiB).
pub const ORIGINAL_ACCEPTED_EXTENSIONS: &[&str] = &["jpg", "jpeg", "png", "webp", "gif"];

/// Maximum candidates permitted per `POST /app/devices/ingest/folder/photos/scan/batch`.
pub const MAX_SCAN_BATCH_ITEMS: usize = 5_000;

/// Conservative chunk size used when sending `scan/changes` delta updates.
pub const DEFAULT_CHANGES_CHUNK_ITEMS: usize = 1_000;

/// Maximum length in bytes of a collection, provider, or folder identifier slug.
pub const MAX_COLLECTION_SLUG_BYTES: usize = 64;

/// Maximum length in bytes of a journal folder-detail deep-link path.
pub const MAX_JOURNAL_FOLDER_DETAIL_PATH_BYTES: usize = 512;

/// Maximum length in bytes of a decoded device CID carried in a journal deep link.
pub const MAX_JOURNAL_DEVICE_CID_BYTES: usize = 256;

/// Expected literal value of [`MetadataAck::ack_kind`].
pub const METADATA_ACK_KIND: &str = "metadata_activity";

/// Expected literal value of [`PixelReceiptAck::ack_kind`].
pub const PIXEL_RECEIPT_ACK_KIND: &str = "pixel_receipt";

/// Current `meta.photo.v` protocol version.
pub const META_PHOTO_VERSION: u32 = 1;

/// Validation error returned by contract `.validate()` helpers.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PhotoContractError(pub String);

impl fmt::Display for PhotoContractError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for PhotoContractError {}

/// Whether `value` is 64 lowercase hexadecimal characters (SHA-256).
#[must_use]
pub fn is_sha256_hex(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// Whether `slug` is a valid non-empty lowercase identifier (`[a-z0-9][a-z0-9_-]{0,63}`).
#[must_use]
pub fn is_valid_collection_slug(slug: &str) -> bool {
    let bytes = slug.as_bytes();
    !bytes.is_empty()
        && bytes.len() <= MAX_COLLECTION_SLUG_BYTES
        && (bytes[0].is_ascii_lowercase() || bytes[0].is_ascii_digit())
        && bytes
            .iter()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || *b == b'-' || *b == b'_')
}

/// Whether `folder_id` is a valid watched-folder slug (`[a-z0-9][a-z0-9_-]{0,63}`).
#[must_use]
pub fn is_valid_folder_id(folder_id: &str) -> bool {
    is_valid_collection_slug(folder_id)
}

fn is_valid_journal_device_cid(cid: &str) -> bool {
    !cid.is_empty()
        && cid.len() <= MAX_JOURNAL_DEVICE_CID_BYTES
        && !cid.contains("..")
        && cid
            .bytes()
            .all(|b| b > 0x20 && b < 0x7f && !matches!(b, b'#' | b'/' | b'\\'))
}

fn is_rfc3986_unreserved(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~')
}

fn percent_encode_query_component(text: &str) -> String {
    use std::fmt::Write as _;
    let mut encoded = String::with_capacity(text.len() * 3);
    for byte in text.bytes() {
        if is_rfc3986_unreserved(byte) {
            encoded.push(char::from(byte));
        } else {
            let _ = write!(encoded, "%{byte:02X}");
        }
    }
    encoded
}

fn strict_percent_decode_unreserved_query(encoded: &str) -> Option<String> {
    if encoded.is_empty() || encoded.len() > MAX_JOURNAL_FOLDER_DETAIL_PATH_BYTES {
        return None;
    }
    let hex = |b: u8| match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    };
    let mut bytes = Vec::with_capacity(encoded.len());
    let mut rest = encoded.as_bytes();
    while let Some((&byte, tail)) = rest.split_first() {
        rest = tail;
        if byte == b'%' {
            let high = hex(*rest.first()?)?;
            let low = hex(*rest.get(1)?)?;
            bytes.push((high << 4) | low);
            rest = &rest[2..];
        } else if is_rfc3986_unreserved(byte) {
            bytes.push(byte);
        } else {
            return None;
        }
    }
    String::from_utf8(bytes).ok()
}

/// Build the canonical journal path for a folder's photo review/details screen:
/// `/app/sources/folders/<folder_id>?device_cid=<encoded_cid>[&action=history]`.
///
/// Falls back to `"/app/sources/"` whenever `folder_id` or `device_cid` is absent or invalid.
#[must_use]
pub fn journal_folder_detail_path(
    folder_id: &str,
    device_cid: Option<&str>,
    open_history: bool,
) -> String {
    if !is_valid_folder_id(folder_id) {
        return "/app/sources/".to_owned();
    }
    let Some(cid) = device_cid
        .map(str::trim)
        .filter(|c| is_valid_journal_device_cid(c))
    else {
        return "/app/sources/".to_owned();
    };
    let encoded_cid = percent_encode_query_component(cid);
    let path = if open_history {
        format!("/app/sources/folders/{folder_id}?device_cid={encoded_cid}&action=history")
    } else {
        format!("/app/sources/folders/{folder_id}?device_cid={encoded_cid}")
    };
    if is_valid_journal_folder_detail_path(&path) {
        path
    } else {
        "/app/sources/".to_owned()
    }
}

/// Strictly validate a journal folder-detail path carrying a percent-encoded `device_cid`
/// (`/app/sources/folders/<folder_id>?device_cid=<encoded_cid>[&action=history]`).
#[must_use]
pub fn is_valid_journal_folder_detail_path(path: &str) -> bool {
    if path.len() > MAX_JOURNAL_FOLDER_DETAIL_PATH_BYTES || path.contains('#') {
        return false;
    }
    let Some(rest) = path.strip_prefix("/app/sources/folders/") else {
        return false;
    };
    let Some((folder_id, query)) = rest.split_once('?') else {
        return false;
    };
    if !is_valid_folder_id(folder_id) {
        return false;
    }
    let Some(after_key) = query.strip_prefix("device_cid=") else {
        return false;
    };
    let encoded_cid = match after_key.split_once('&') {
        Some((cid_part, tail)) => {
            if tail != "action=history" {
                return false;
            }
            cid_part
        }
        None => after_key,
    };
    strict_percent_decode_unreserved_query(encoded_cid)
        .is_some_and(|decoded| is_valid_journal_device_cid(&decoded))
}

/// Build the submitted multipart filename (`photo_original.<ext>`) for a
/// requested original upload. Returns `None` when `ext` is outside the
/// journal's natively decodable original formats (`jpg|jpeg|png|webp|gif`),
/// signaling that the sender must report `WantedNonCopyStatus::UnsupportedOriginal`.
#[must_use]
pub fn original_submitted_filename(ext: &str) -> Option<String> {
    let norm = ext.trim().trim_start_matches('.').to_ascii_lowercase();
    if ORIGINAL_ACCEPTED_EXTENSIONS.contains(&norm.as_str()) {
        Some(format!("photo_original.{norm}"))
    } else {
        None
    }
}

fn require_non_empty(value: &str, field: &str) -> Result<(), PhotoContractError> {
    if value.trim().is_empty() {
        Err(PhotoContractError(format!("{field} must not be empty")))
    } else {
        Ok(())
    }
}

fn require_sha256(value: &str, field: &str) -> Result<(), PhotoContractError> {
    if is_sha256_hex(value) {
        Ok(())
    } else {
        Err(PhotoContractError(format!(
            "{field} must be 64 lowercase hexadecimal characters"
        )))
    }
}

/// Top-level kind of photo collection.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum PhotoCollectionKind {
    Library,
    Folder,
}

/// Stable identifier of one photo collection in the journal.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum PhotoCollectionRef {
    Library {
        collection_id: String,
        provider: String,
    },
    Folder {
        device_cid: String,
        folder_id: String,
    },
}

impl PhotoCollectionRef {
    /// Return the default primary Apple PhotoKit library reference.
    #[must_use]
    pub fn default_apple_library() -> Self {
        Self::Library {
            collection_id: DEFAULT_APPLE_LIBRARY_COLLECTION_ID.to_owned(),
            provider: APPLE_PHOTOKIT_PROVIDER.to_owned(),
        }
    }

    /// Collection kind tag.
    #[must_use]
    pub const fn kind(&self) -> PhotoCollectionKind {
        match self {
            Self::Library { .. } => PhotoCollectionKind::Library,
            Self::Folder { .. } => PhotoCollectionKind::Folder,
        }
    }

    /// Validate identifier fields.
    pub fn validate(&self) -> Result<(), PhotoContractError> {
        match self {
            Self::Library {
                collection_id,
                provider,
            } => {
                if !is_valid_collection_slug(collection_id) {
                    return Err(PhotoContractError(format!(
                        "invalid library collection_id: {collection_id}"
                    )));
                }
                if !is_valid_collection_slug(provider) {
                    return Err(PhotoContractError(format!(
                        "invalid library provider: {provider}"
                    )));
                }
                Ok(())
            }
            Self::Folder {
                device_cid,
                folder_id,
            } => {
                require_non_empty(device_cid, "device_cid")?;
                if !is_valid_folder_id(folder_id) {
                    return Err(PhotoContractError(format!(
                        "invalid folder_id: {folder_id}"
                    )));
                }
                Ok(())
            }
        }
    }
}

/// How scan inventories are isolated between submitters of a collection.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum InventoryIsolation {
    PerDeviceScanSharedCollection,
    DeviceFolderScoped,
}

/// Binding of a scan inventory to its collection and mTLS-authenticated
/// submitter device.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct InventoryOwner {
    pub collection: PhotoCollectionRef,
    pub submitter_cid: String,
    pub isolation: InventoryIsolation,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub display_name: Option<String>,
}

impl InventoryOwner {
    /// Validate that collection identity, submitter binding, and isolation mode match.
    pub fn validate(&self) -> Result<(), PhotoContractError> {
        self.collection.validate()?;
        require_non_empty(&self.submitter_cid, "submitter_cid")?;
        match &self.collection {
            PhotoCollectionRef::Library { .. } => {
                if self.isolation != InventoryIsolation::PerDeviceScanSharedCollection {
                    return Err(PhotoContractError(
                        "library inventory must use per_device_scan_shared_collection isolation"
                            .to_owned(),
                    ));
                }
            }
            PhotoCollectionRef::Folder { device_cid, .. } => {
                if self.isolation != InventoryIsolation::DeviceFolderScoped {
                    return Err(PhotoContractError(
                        "folder inventory must use device_folder_scoped isolation".to_owned(),
                    ));
                }
                if self.submitter_cid != *device_cid {
                    return Err(PhotoContractError(
                        "folder inventory submitter_cid must equal collection device_cid"
                            .to_owned(),
                    ));
                }
            }
        }
        Ok(())
    }
}

/// Source-side alias identifying an asset within its owning scope.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum SourceAlias {
    LibraryAsset {
        collection_id: String,
        submitter_cid: String,
        local_id: String,
    },
    AppleCloud {
        cloud_id: String,
    },
    FolderItem {
        device_cid: String,
        folder_id: String,
        item_id: String,
    },
    ImportRecord {
        import_id: String,
        member_path: String,
    },
}

impl SourceAlias {
    /// Validate non-empty scoped alias fields.
    pub fn validate(&self) -> Result<(), PhotoContractError> {
        match self {
            Self::LibraryAsset {
                collection_id,
                submitter_cid,
                local_id,
            } => {
                if !is_valid_collection_slug(collection_id) {
                    return Err(PhotoContractError(format!(
                        "invalid library collection_id: {collection_id}"
                    )));
                }
                require_non_empty(submitter_cid, "submitter_cid")?;
                require_non_empty(local_id, "local_id")
            }
            Self::AppleCloud { cloud_id } => require_non_empty(cloud_id, "cloud_id"),
            Self::FolderItem {
                device_cid,
                folder_id,
                item_id,
            } => {
                require_non_empty(device_cid, "device_cid")?;
                if !is_valid_folder_id(folder_id) {
                    return Err(PhotoContractError(format!(
                        "invalid folder_id: {folder_id}"
                    )));
                }
                require_non_empty(item_id, "item_id")
            }
            Self::ImportRecord {
                import_id,
                member_path,
            } => {
                require_non_empty(import_id, "import_id")?;
                require_non_empty(member_path, "member_path")
            }
        }
    }
}

/// Kind of image bytes carried or described by a photo rendition.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum RenditionKind {
    Original,
    Edited,
    ProviderTransformed,
    Preview,
}

/// Identity of a delivered or described photo rendition.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Hash, Serialize)]
pub struct RenditionIdentity {
    pub rendition_kind: RenditionKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub revision: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub edit_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub parent_original_sha256: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub transform_reason: Option<String>,
}

impl RenditionIdentity {
    /// Validate optional digest and reason fields.
    pub fn validate(&self) -> Result<(), PhotoContractError> {
        if let Some(parent) = self.parent_original_sha256.as_deref() {
            require_sha256(parent, "parent_original_sha256")?;
        }
        if let Some(reason) = self.transform_reason.as_deref() {
            require_non_empty(reason, "transform_reason")?;
        }
        Ok(())
    }
}

/// Provenance and verification strength of a SHA-256 digest.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum DigestTrust {
    JournalVerifiedOriginal,
    SenderReportedOriginal,
    JournalVerifiedRendition,
    JournalVerifiedTransformedPayload,
    JournalVerifiedPreview,
}

impl DigestTrust {
    /// Whether a match on this digest trust level may extend owner trash
    /// suppression across distinct sources or collections.
    #[must_use]
    pub const fn may_extend_cross_source_suppression(self) -> bool {
        matches!(self, Self::JournalVerifiedOriginal)
    }
}

/// Restricted trust levels valid for [`OriginalDigest`].
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum OriginalDigestTrust {
    JournalVerifiedOriginal,
    SenderReportedOriginal,
}

impl OriginalDigestTrust {
    /// Convert to the general [`DigestTrust`] enum.
    #[must_use]
    pub const fn to_digest_trust(self) -> DigestTrust {
        match self {
            Self::JournalVerifiedOriginal => DigestTrust::JournalVerifiedOriginal,
            Self::SenderReportedOriginal => DigestTrust::SenderReportedOriginal,
        }
    }

    /// Whether this original digest may extend cross-source trash suppression.
    #[must_use]
    pub const fn may_extend_cross_source_suppression(self) -> bool {
        matches!(self, Self::JournalVerifiedOriginal)
    }
}

/// Digest of a source original file with explicit verification trust.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Hash, Serialize)]
pub struct OriginalDigest {
    pub sha256: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bytes: Option<u64>,
    pub trust: OriginalDigestTrust,
}

impl OriginalDigest {
    /// Validate SHA-256 encoding.
    pub fn validate(&self) -> Result<(), PhotoContractError> {
        require_sha256(&self.sha256, "original.sha256")
    }
}

/// Digest of a delivered rendition, transformed payload, or preview copy.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Hash, Serialize)]
pub struct TypedDigest {
    pub sha256: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bytes: Option<u64>,
    pub trust: DigestTrust,
}

impl TypedDigest {
    /// Validate SHA-256 encoding.
    pub fn validate(&self, field: &str) -> Result<(), PhotoContractError> {
        require_sha256(&self.sha256, field)
    }
}

/// Resolution state of cross-source asset identity for a received photo copy.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum IdentityResolutionState {
    ResolvedByOriginal,
    ResolvedBySourceAlias,
    UnresolvedPreviewOnly,
    UnresolvedTransformedPayload,
}

/// Combined digest evidence attached to a photo receipt or acknowledgment.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Hash, Serialize)]
pub struct DigestEvidence {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub original: Option<OriginalDigest>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rendition: Option<TypedDigest>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub preview: Option<TypedDigest>,
    pub resolution_state: IdentityResolutionState,
}

impl DigestEvidence {
    /// Validate SHA-256 syntax, per-slot trust restrictions, and resolution-state
    /// truthfulness.
    pub fn validate(&self) -> Result<(), PhotoContractError> {
        if let Some(orig) = &self.original {
            orig.validate()?;
        }
        if let Some(rend) = &self.rendition {
            rend.validate("rendition.sha256")?;
            if !matches!(
                rend.trust,
                DigestTrust::JournalVerifiedRendition
                    | DigestTrust::JournalVerifiedTransformedPayload
            ) {
                return Err(PhotoContractError(
                    "rendition digest trust must be journal_verified_rendition or journal_verified_transformed_payload"
                        .to_owned(),
                ));
            }
        }
        if let Some(prev) = &self.preview {
            prev.validate("preview.sha256")?;
            if prev.trust != DigestTrust::JournalVerifiedPreview {
                return Err(PhotoContractError(
                    "preview digest trust must be journal_verified_preview".to_owned(),
                ));
            }
        }
        let has_verified_original = self
            .original
            .as_ref()
            .is_some_and(|o| o.trust == OriginalDigestTrust::JournalVerifiedOriginal);
        match self.resolution_state {
            IdentityResolutionState::ResolvedByOriginal => {
                if !has_verified_original {
                    return Err(PhotoContractError(
                        "resolved_by_original requires a journal_verified_original digest"
                            .to_owned(),
                    ));
                }
            }
            IdentityResolutionState::ResolvedBySourceAlias => {}
            IdentityResolutionState::UnresolvedPreviewOnly => {
                if self.preview.is_none() {
                    return Err(PhotoContractError(
                        "unresolved_preview_only requires a preview digest".to_owned(),
                    ));
                }
                if has_verified_original {
                    return Err(PhotoContractError(
                        "unresolved_preview_only cannot carry a journal_verified_original digest"
                            .to_owned(),
                    ));
                }
            }
            IdentityResolutionState::UnresolvedTransformedPayload => {
                let has_transformed = self
                    .rendition
                    .as_ref()
                    .is_some_and(|r| r.trust == DigestTrust::JournalVerifiedTransformedPayload);
                if !has_transformed {
                    return Err(PhotoContractError(
                        "unresolved_transformed_payload requires a journal_verified_transformed_payload rendition digest"
                            .to_owned(),
                    ));
                }
                if has_verified_original {
                    return Err(PhotoContractError(
                        "unresolved_transformed_payload cannot carry a journal_verified_original digest"
                            .to_owned(),
                    ));
                }
            }
        }
        Ok(())
    }

    /// Return the original SHA-256 only when journal-verified.
    #[must_use]
    pub fn verified_original_sha256(&self) -> Option<&str> {
        self.original
            .as_ref()
            .filter(|o| {
                o.trust == OriginalDigestTrust::JournalVerifiedOriginal && is_sha256_hex(&o.sha256)
            })
            .map(|o| o.sha256.as_str())
    }
}

/// Owner-chosen interpretation of a watched folder's photos.
#[derive(Clone, Copy, Debug, Default, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum FolderInterpretation {
    PersonalPhotoCollection,
    #[default]
    Mixed,
}

/// Optional trusted folder-origin signal independent of camera EXIF strings.
#[derive(Clone, Copy, Debug, Default, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum FolderOriginSignal {
    #[default]
    None,
    TrustedCameraFolder,
}

/// Precision of a recorded capture timestamp.
#[derive(Clone, Copy, Debug, Default, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum CaptureTimePrecision {
    #[default]
    Second,
    Minute,
    Day,
}

/// Where a candidate's capture timestamp came from.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum CaptureTimeProvenance {
    EmbeddedExif,
    EmbeddedXmp,
    Sidecar,
    ContainerMetadata,
    LibraryCatalog,
}

/// Capture-time evidence submitted for a folder photo candidate.
/// Filesystem modification time is never substituted for a missing capture date.
#[derive(Clone, Debug, Default, Deserialize, PartialEq, Eq, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum CaptureTimeEvidence {
    ExactInstant {
        instant: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        recorded_offset_seconds: Option<i32>,
        #[serde(default)]
        precision: CaptureTimePrecision,
        provenance: CaptureTimeProvenance,
    },
    LocalWallTime {
        local: String,
        #[serde(default)]
        precision: CaptureTimePrecision,
        provenance: CaptureTimeProvenance,
    },
    #[default]
    Missing,
}

/// Provenance of an individual metadata field (rating, caption, keyword, label).
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum MetadataProvenance {
    EmbeddedExif,
    EmbeddedXmp,
    SidecarXmp,
    FilesystemMetadata,
    LibraryCatalog,
}

/// Text metadata item carrying explicit provenance.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct TextFieldWithProvenance {
    pub value: String,
    pub provenance: MetadataProvenance,
}

/// Numeric XMP/library rating carrying explicit provenance.
#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
pub struct RatedValue {
    pub value: f64,
    pub provenance: MetadataProvenance,
}

/// Semantic interpretation of an XMP rating value.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum XmpRatingClass {
    Positive,
    Unrated,
    Rejected,
    Invalid,
}

/// Classify an optional XMP rating strictly without treating `NaN`/`±inf` as valid.
#[must_use]
pub fn classify_xmp_rating(value: Option<f64>) -> XmpRatingClass {
    match value {
        None => XmpRatingClass::Unrated,
        Some(v) if !v.is_finite() => XmpRatingClass::Invalid,
        Some(v) if v > 0.0 => XmpRatingClass::Positive,
        Some(v) if v < 0.0 => XmpRatingClass::Rejected,
        Some(_) => XmpRatingClass::Unrated,
    }
}

/// Whether sidecar XMP pairing for a folder photo was unambiguous.
#[derive(Clone, Copy, Debug, Default, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum SidecarPairingState {
    #[default]
    None,
    Unique,
    Ambiguous,
}

/// Local pixel availability of a folder or library candidate at scan time.
#[derive(Clone, Copy, Debug, Default, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum CloudAvailability {
    #[default]
    LocalAvailable,
    CloudOnly,
    OfflineReferenced,
    Unavailable,
}

/// Optional GPS coordinates carried on a photo candidate.
#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
pub struct CandidateLocation {
    pub latitude: f64,
    pub longitude: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub altitude: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub horizontal_accuracy_m: Option<f64>,
}

fn default_media_type_photo() -> String {
    "photo".to_owned()
}

/// Metadata-only photo candidate scanned from a watched folder (zero pixel bytes).
#[derive(Clone, Debug, Default, Deserialize, PartialEq, Serialize)]
pub struct FolderPhotoCandidate {
    pub candidate_id: String,
    pub item_id: String,
    pub relative_path: String,
    #[serde(default = "default_media_type_photo")]
    pub media_type: String,
    #[serde(default)]
    pub origin_signal: FolderOriginSignal,
    #[serde(default)]
    pub hidden: bool,
    #[serde(default)]
    pub screenshot: bool,
    #[serde(default)]
    pub edited: bool,
    #[serde(default)]
    pub favorite: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub burst_identifier: Option<String>,
    #[serde(default)]
    pub represents_burst: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub burst_selection: Option<u64>,
    #[serde(default)]
    pub capture_time: CaptureTimeEvidence,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub file_modified_at: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub location: Option<CandidateLocation>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rating: Option<RatedValue>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub caption: Option<TextFieldWithProvenance>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub keywords: Vec<TextFieldWithProvenance>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label: Option<TextFieldWithProvenance>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub camera_make: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub camera_model: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub album_ids: Vec<String>,
    #[serde(default)]
    pub sidecar: SidecarPairingState,
    #[serde(default)]
    pub availability: CloudAvailability,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub file_bytes: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub width: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub height: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub revision: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sender_original_sha256: Option<String>,
}

impl FolderPhotoCandidate {
    /// Validate identifier fields, optional digest syntax, and finite numbers.
    pub fn validate(&self) -> Result<(), PhotoContractError> {
        require_non_empty(&self.candidate_id, "candidate_id")?;
        require_non_empty(&self.item_id, "item_id")?;
        require_non_empty(&self.relative_path, "relative_path")?;
        require_non_empty(&self.media_type, "media_type")?;
        if let Some(r) = &self.rating
            && !r.value.is_finite()
        {
            return Err(PhotoContractError("rating.value must be finite".to_owned()));
        }
        if let Some(loc) = &self.location
            && (!loc.latitude.is_finite()
                || !loc.longitude.is_finite()
                || !(-90.0..=90.0).contains(&loc.latitude)
                || !(-180.0..=180.0).contains(&loc.longitude))
        {
            return Err(PhotoContractError(
                "location coordinates must be finite and within WGS84 bounds".to_owned(),
            ));
        }
        if let Some(sha) = self.sender_original_sha256.as_deref() {
            require_sha256(sha, "sender_original_sha256")?;
        }
        Ok(())
    }
}

/// Requested pixel delivery mode on a leased wanted item.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum PhotoDeliveryMode {
    #[serde(rename = "preview_512")]
    Preview512,
    Original,
}

/// Wanted photo item leased to a specific submitter device.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct CollectionWantedItem {
    pub candidate_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub submitter_local_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cloud_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub relative_path: Option<String>,
    /// Opaque server lease revision token (echoed verbatim on upload and non-copy reports).
    pub wanted_revision: String,
    pub selection_revision: String,
    pub delivery_mode: PhotoDeliveryMode,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub max_edge: Option<u32>,
    pub max_bytes: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub captured_at: Option<String>,
    pub reason_kind: String,
    #[serde(default)]
    pub can_report_gone: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub lease_expires_at: Option<String>,
}

impl CollectionWantedItem {
    /// Validate revision tokens, reason kind, and delivery limits.
    pub fn validate(&self) -> Result<(), PhotoContractError> {
        require_non_empty(&self.candidate_id, "candidate_id")?;
        require_non_empty(&self.wanted_revision, "wanted_revision")?;
        require_non_empty(&self.selection_revision, "selection_revision")?;
        if !matches!(self.reason_kind.as_str(), "keep" | "others_face_check") {
            return Err(PhotoContractError(format!(
                "invalid reason_kind: {}",
                self.reason_kind
            )));
        }
        match self.delivery_mode {
            PhotoDeliveryMode::Preview512 => {
                if self.max_bytes == 0 || self.max_bytes > PREVIEW_512_MAX_BYTES {
                    return Err(PhotoContractError(
                        "preview_512 max_bytes exceeds 2 MiB limit".to_owned(),
                    ));
                }
            }
            PhotoDeliveryMode::Original => {
                if self.max_bytes == 0 || self.max_bytes > ORIGINAL_MAX_BYTES {
                    return Err(PhotoContractError(
                        "original max_bytes exceeds 64 MiB limit".to_owned(),
                    ));
                }
            }
        }
        Ok(())
    }
}

/// Non-copy outcome reported by a device that could not upload pixels for a
/// leased wanted item.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum WantedNonCopyStatus {
    Gone,
    NotPresent,
    CloudWaiting,
    /// Legacy Apple PhotoKit wire alias of [`Self::CloudWaiting`].
    IcloudWaiting,
    RevisionChanged,
    Unavailable,
    UnsupportedOriginal,
}

impl WantedNonCopyStatus {
    /// Canonical status normalizing legacy `icloud_waiting` to `cloud_waiting`.
    #[must_use]
    pub const fn canonical(self) -> Self {
        match self {
            Self::IcloudWaiting => Self::CloudWaiting,
            other => other,
        }
    }
}

/// Request payload when a device reports a non-copy status for a leased item.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct WantedNonCopyReport {
    pub collection: PhotoCollectionRef,
    pub candidate_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub submitter_local_id: Option<String>,
    pub wanted_revision: String,
    pub status: WantedNonCopyStatus,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub current_revision: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
}

impl WantedNonCopyReport {
    /// Validate identifiers and revision tokens.
    pub fn validate(&self) -> Result<(), PhotoContractError> {
        self.collection.validate()?;
        require_non_empty(&self.candidate_id, "candidate_id")?;
        require_non_empty(&self.wanted_revision, "wanted_revision")
    }
}

/// Chronicle coordinate identifying one segment on disk.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize)]
pub struct PhotoSegmentCoordinate {
    pub day: String,
    pub stream: String,
    pub segment: String,
}

impl PhotoSegmentCoordinate {
    /// Validate coordinate components (`day` must be `YYYYMMDD`).
    pub fn validate(&self) -> Result<(), PhotoContractError> {
        if self.day.len() != 8 || !self.day.bytes().all(|b| b.is_ascii_digit()) {
            return Err(PhotoContractError("day must be YYYYMMDD".to_owned()));
        }
        require_non_empty(&self.stream, "stream")?;
        require_non_empty(&self.segment, "segment")
    }
}

/// Acknowledgment for a metadata-only activity upload.
/// Strictly enforces `ack_kind == "metadata_activity"` and
/// `releases_pending_pixels == false` during deserialization.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct MetadataAck {
    pub ack_kind: String,
    pub releases_pending_pixels: bool,
    pub collection: PhotoCollectionRef,
    pub segment: PhotoSegmentCoordinate,
    pub events_accepted: u64,
    pub pending_pixels_remaining: u64,
}

impl MetadataAck {
    /// Construct a valid metadata acknowledgment (`releases_pending_pixels = false`).
    #[must_use]
    pub fn new(
        collection: PhotoCollectionRef,
        segment: PhotoSegmentCoordinate,
        events_accepted: u64,
        pending_pixels_remaining: u64,
    ) -> Self {
        Self {
            ack_kind: METADATA_ACK_KIND.to_owned(),
            releases_pending_pixels: false,
            collection,
            segment,
            events_accepted,
            pending_pixels_remaining,
        }
    }

    /// Validate all fields including `releases_pending_pixels == false`.
    pub fn validate(&self) -> Result<(), PhotoContractError> {
        if self.ack_kind != METADATA_ACK_KIND {
            return Err(PhotoContractError(format!(
                "metadata ack_kind must be {METADATA_ACK_KIND}, got {}",
                self.ack_kind
            )));
        }
        if self.releases_pending_pixels {
            return Err(PhotoContractError(
                "metadata acknowledgment must never set releases_pending_pixels = true".to_owned(),
            ));
        }
        self.collection.validate()?;
        self.segment.validate()
    }
}

impl<'de> Deserialize<'de> for MetadataAck {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        #[derive(Deserialize)]
        struct RawMetadataAck {
            ack_kind: String,
            releases_pending_pixels: bool,
            collection: PhotoCollectionRef,
            segment: PhotoSegmentCoordinate,
            events_accepted: u64,
            pending_pixels_remaining: u64,
        }
        let raw = RawMetadataAck::deserialize(deserializer)?;
        if raw.ack_kind != METADATA_ACK_KIND {
            return Err(de::Error::custom(format!(
                "metadata ack_kind must be '{METADATA_ACK_KIND}', got '{}'",
                raw.ack_kind
            )));
        }
        if raw.releases_pending_pixels {
            return Err(de::Error::custom(
                "metadata acknowledgment cannot set releases_pending_pixels = true",
            ));
        }
        Ok(Self {
            ack_kind: raw.ack_kind,
            releases_pending_pixels: false,
            collection: raw.collection,
            segment: raw.segment,
            events_accepted: raw.events_accepted,
            pending_pixels_remaining: raw.pending_pixels_remaining,
        })
    }
}

/// Client disposition class for a pixel upload receipt.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum PixelReceiptClientClass {
    Delivered,
    NotWanted,
    Hold,
    Attention,
}

/// Acknowledgment for a pixel copy upload, strictly distinct from [`MetadataAck`].
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct PixelReceiptAck {
    pub ack_kind: String,
    pub collection: PhotoCollectionRef,
    pub candidate_id: String,
    pub wanted_revision: String,
    pub rendition: RenditionIdentity,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub receipt_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub coordinate: Option<PhotoSegmentCoordinate>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub digests: Option<DigestEvidence>,
    pub client_class: PixelReceiptClientClass,
}

impl PixelReceiptAck {
    /// Whether the sender may remove the pending pixel copy from its local queue.
    #[must_use]
    pub const fn releases_pending_pixels(&self) -> bool {
        matches!(
            self.client_class,
            PixelReceiptClientClass::Delivered | PixelReceiptClientClass::NotWanted
        )
    }

    /// Whether this pixel receipt acknowledgment matches the submitted upload's
    /// collection, candidate (`asset_id`), and lease (`wanted_revision`).
    ///
    /// Does not require `self.rendition` to equal `submitted.rendition`, because
    /// duplicate receipts return the journal's canonical stored rendition metadata.
    #[must_use]
    pub fn matches_upload(&self, submitted: &MetaPhotoUpload) -> bool {
        self.collection == submitted.collection
            && self.candidate_id == submitted.asset_id
            && self.wanted_revision == submitted.wanted_revision
    }

    /// Validate fields and embedded digest/rendition metadata.
    pub fn validate(&self) -> Result<(), PhotoContractError> {
        if self.ack_kind != PIXEL_RECEIPT_ACK_KIND {
            return Err(PhotoContractError(format!(
                "pixel receipt ack_kind must be {PIXEL_RECEIPT_ACK_KIND}, got {}",
                self.ack_kind
            )));
        }
        self.collection.validate()?;
        require_non_empty(&self.candidate_id, "candidate_id")?;
        require_non_empty(&self.wanted_revision, "wanted_revision")?;
        self.rendition.validate()?;
        if let Some(coord) = &self.coordinate {
            coord.validate()?;
        }
        if let Some(digests) = &self.digests {
            digests.validate()?;
        }
        Ok(())
    }
}

impl<'de> Deserialize<'de> for PixelReceiptAck {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        #[derive(Deserialize)]
        struct RawPixelReceiptAck {
            ack_kind: String,
            collection: PhotoCollectionRef,
            candidate_id: String,
            wanted_revision: String,
            rendition: RenditionIdentity,
            #[serde(default)]
            receipt_id: Option<String>,
            #[serde(default)]
            coordinate: Option<PhotoSegmentCoordinate>,
            #[serde(default)]
            digests: Option<DigestEvidence>,
            client_class: PixelReceiptClientClass,
        }
        let raw = RawPixelReceiptAck::deserialize(deserializer)?;
        if raw.ack_kind != PIXEL_RECEIPT_ACK_KIND {
            return Err(de::Error::custom(format!(
                "pixel receipt ack_kind must be '{PIXEL_RECEIPT_ACK_KIND}', got '{}'",
                raw.ack_kind
            )));
        }
        Ok(Self {
            ack_kind: raw.ack_kind,
            collection: raw.collection,
            candidate_id: raw.candidate_id,
            wanted_revision: raw.wanted_revision,
            rendition: raw.rendition,
            receipt_id: raw.receipt_id,
            coordinate: raw.coordinate,
            digests: raw.digests,
            client_class: raw.client_class,
        })
    }
}

/// Locked seven-word top-level UI state vocabulary shared across sources.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum PhotoCollectionState {
    On,
    SettingUp,
    NeedsAttention,
    Off,
    Paused,
    Unavailable,
    ReadyToSetUp,
}

/// Progress and breakdown counts for one photo collection snapshot.
#[derive(Clone, Debug, Default, Deserialize, PartialEq, Eq, Serialize)]
pub struct PhotoCollectionCounts {
    pub scanned_total: u64,
    pub selected: u64,
    pub received: u64,
    pub pending_analysis: u64,
    pub in_journal: u64,
    pub waiting_on_device: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub waiting_on_phone: Option<u64>,
    pub available: u64,
    pub left_out: u64,
    #[serde(default)]
    pub left_out_reasons: BTreeMap<String, u64>,
    pub undated: u64,
    pub unavailable: u64,
    pub selected_originals: u64,
    pub moved_to_trash_by_owner: u64,
}

/// Per-range history estimate expressed strictly in counts (zero money fields).
#[derive(Clone, Debug, Default, Deserialize, PartialEq, Eq, Serialize)]
pub struct CollectionRangeEstimate {
    pub photos: u64,
    pub days: u64,
    pub segments: u64,
    pub thoughts: u64,
    pub delta_photos: u64,
    pub delta_days: u64,
    pub delta_segments: u64,
    pub delta_thoughts: u64,
    pub covered: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub earliest_date: Option<String>,
    pub left_out: u64,
    #[serde(default)]
    pub left_out_reasons: BTreeMap<String, u64>,
}

/// Top-level collection attention indicator.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct CollectionAttention {
    pub code: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
}

/// Per-submitter connection, permission, and attention summary inside a collection.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct PerDeviceAttention {
    pub cid: String,
    pub name: String,
    pub device_kind: String,
    pub connected: bool,
    pub access_state: String,
    pub waiting_on_device: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub attention_code: Option<String>,
}

/// Upgrade transition state for existing watched folders adopting shared photo selection.
#[derive(Clone, Copy, Debug, Default, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum FolderPhotoUpgradeState {
    #[default]
    NotApplicable,
    LegacyInlineOnly,
    PendingChoice,
    SharedPhotoPathActive,
}

/// Non-authoritative hint when a watched folder resembles a known photo archive export.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct RecognizedExportHint {
    pub kind: String,
    pub marker: String,
    pub note: String,
}

/// Status snapshot rendered by dashboard surfaces and compact client status views.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct PhotoCollectionStatus {
    pub contract_version: u32,
    pub collection: PhotoCollectionRef,
    pub display_name: String,
    pub state: PhotoCollectionState,
    pub substate: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub interpretation: Option<FolderInterpretation>,
    pub keep_originals: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub selection_revision: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub attention: Option<CollectionAttention>,
    #[serde(default)]
    pub device_attention: Vec<PerDeviceAttention>,
    pub counts: PhotoCollectionCounts,
    #[serde(default)]
    pub history_estimates: BTreeMap<String, CollectionRangeEstimate>,
    #[serde(default)]
    pub upgrade_state: FolderPhotoUpgradeState,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub recognized_export: Option<RecognizedExportHint>,
}

impl PhotoCollectionStatus {
    /// Validate contract version, collection ref, and non-empty display fields.
    pub fn validate(&self) -> Result<(), PhotoContractError> {
        if self.contract_version != PHOTO_COLLECTION_CONTRACT_VERSION {
            return Err(PhotoContractError(format!(
                "unsupported contract_version: {}",
                self.contract_version
            )));
        }
        self.collection.validate()?;
        require_non_empty(&self.display_name, "display_name")?;
        require_non_empty(&self.substate, "substate")
    }

    /// Trimmed non-empty `device_cid` when this status describes a watched folder collection.
    #[must_use]
    pub fn collection_device_cid(&self) -> Option<&str> {
        match &self.collection {
            PhotoCollectionRef::Folder { device_cid, .. } => {
                let trimmed = device_cid.trim();
                (!trimmed.is_empty()).then_some(trimmed)
            }
            PhotoCollectionRef::Library { .. } => None,
        }
    }

    /// Whether the journal already has a saved range choice (`"none"`, a preset,
    /// or a custom date range).
    #[must_use]
    pub fn has_chosen_range(&self) -> bool {
        self.history_estimates.values().any(|e| e.covered)
            || (self.upgrade_state == FolderPhotoUpgradeState::SharedPhotoPathActive
                && self.history_estimates.contains_key("none"))
    }

    /// Whether the owner has explicitly confirmed a historical photo range in the journal
    /// (strictly distinct from future-only `"none"` — including after 30+ days have elapsed
    /// since `range_start_at`, when `history_estimates["30d"].covered` also becomes `true`).
    #[must_use]
    pub fn is_photo_history_opted_in(&self) -> bool {
        if self
            .history_estimates
            .get("none")
            .is_some_and(|e| e.covered)
        {
            return false;
        }
        ["30d", "6m", "1y", "all"].iter().any(|preset| {
            self.history_estimates
                .get(*preset)
                .is_some_and(|e| e.covered)
        }) || (self.upgrade_state == FolderPhotoUpgradeState::SharedPhotoPathActive
            && self
                .history_estimates
                .get("none")
                .is_some_and(|e| !e.covered))
    }

    /// Whether any historical preset still has uncovered scanned photos available to widen into.
    #[must_use]
    pub fn has_uncovered_photo_history(&self) -> bool {
        ["30d", "6m", "1y", "all"].iter().any(|preset| {
            self.history_estimates
                .get(*preset)
                .is_some_and(|e| !e.covered && e.delta_photos > 0)
        })
    }
}

/// One row of the cross-version client/journal compatibility matrix.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct CompatibilityMatrixRow {
    pub id: String,
    pub client_version: String,
    pub journal_version: String,
    pub collection_kind: PhotoCollectionKind,
    #[serde(default)]
    pub advertised_capabilities: Vec<String>,
    pub expected_behavior: String,
    pub degrades_safely: bool,
}

/// Selection history range specification accepted by `POST .../configure`.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
#[serde(untagged)]
pub enum RangeSpec {
    Preset(String),
    Custom {
        since: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        until: Option<String>,
    },
}

impl RangeSpec {
    #[must_use]
    pub fn none() -> Self {
        Self::Preset("none".to_owned())
    }

    #[must_use]
    pub fn days_30() -> Self {
        Self::Preset("30d".to_owned())
    }

    #[must_use]
    pub fn months_6() -> Self {
        Self::Preset("6m".to_owned())
    }

    #[must_use]
    pub fn year_1() -> Self {
        Self::Preset("1y".to_owned())
    }

    #[must_use]
    pub fn all() -> Self {
        Self::Preset("all".to_owned())
    }

    #[must_use]
    pub fn since_day(yyyy_mm_dd: impl Into<String>) -> Self {
        Self::Custom {
            since: yyyy_mm_dd.into(),
            until: None,
        }
    }
}

// ── Folder photo device route envelopes (/app/devices/ingest/folder/photos/*) ──

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct FolderPhotoScanStartRequest {
    pub folder_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub scan_id: Option<String>,
    #[serde(default = "default_true")]
    pub activate: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub display_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device_kind: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub access_state: Option<String>,
    #[serde(default)]
    pub total_items: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub interpretation: Option<FolderInterpretation>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub keep_originals: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub facet: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub recognized_export: Option<RecognizedExportHint>,
}

fn default_true() -> bool {
    true
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct FolderPhotoScanStartResponse {
    pub ok: bool,
    pub collection: PhotoCollectionRef,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
pub struct FolderPhotoScanBatchRequest {
    pub folder_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub scan_id: Option<String>,
    pub batch_index: u32,
    pub candidates: Vec<FolderPhotoCandidate>,
    pub items_checked: u64,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct FolderPhotoScanBatchResponse {
    pub ok: bool,
    pub accepted: u64,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct FolderPhotoScanFinishRequest {
    pub folder_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub scan_id: Option<String>,
    pub items_checked: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub earliest_item_at: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub access_state: Option<String>,
    #[serde(default)]
    pub waiting_count: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub recognized_export: Option<RecognizedExportHint>,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct FolderPhotoScanFinishResponse {
    pub ok: bool,
    pub selection_revision: String,
    pub status: PhotoCollectionStatus,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
pub struct FolderPhotoScanChangesRequest {
    pub folder_id: String,
    #[serde(default)]
    pub added_or_updated: Vec<FolderPhotoCandidate>,
    #[serde(default)]
    pub removed_ids: Vec<String>,
    pub complete_listing: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub access_state: Option<String>,
    #[serde(default)]
    pub waiting_count: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub recognized_export: Option<RecognizedExportHint>,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct FolderPhotoScanChangesResponse {
    pub ok: bool,
    pub selection_revision: String,
    pub status: PhotoCollectionStatus,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct FolderPhotoStatusRequest {
    pub folder_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub display_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device_kind: Option<String>,
    pub access_state: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub attention_code: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub attention_detail: Option<String>,
    #[serde(default)]
    pub waiting_count: u64,
    #[serde(default)]
    pub scan_paused: bool,
    #[serde(default = "default_true")]
    pub source_enabled: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub recognized_export: Option<RecognizedExportHint>,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct FolderPhotoStatusResponse {
    pub ok: bool,
    pub status: PhotoCollectionStatus,
}

#[derive(Clone, Debug, Default, Deserialize, PartialEq, Eq, Serialize)]
pub struct FolderPhotoConfigureRequest {
    pub folder_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub display_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub interpretation: Option<FolderInterpretation>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub keep_originals: Option<bool>,
    /// Tri-state facet patch:
    /// - `None` — omit `"facet"` from JSON (preserve existing journal facet).
    /// - `Some(None)` — encode `"facet": null` (deliberate named → none clear).
    /// - `Some(Some(name))` — encode `"facet": "<name>"` (set/change non-empty facet).
    #[serde(
        default,
        skip_serializing_if = "Option::is_none",
        deserialize_with = "deserialize_double_option"
    )]
    pub facet: Option<Option<String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub range: Option<RangeSpec>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub widen_range: Option<RangeSpec>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub initial_range: Option<RangeSpec>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub paused: Option<bool>,
    #[serde(default, skip_serializing_if = "is_false")]
    pub turn_off: bool,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub keep_candidate_ids: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub drop_candidate_ids: Vec<String>,
}

fn is_false(value: &bool) -> bool {
    !*value
}

fn deserialize_double_option<'de, D>(deserializer: D) -> Result<Option<Option<String>>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    Option::<String>::deserialize(deserializer).map(Some)
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct FolderPhotoWantedResponse {
    pub collection: PhotoCollectionRef,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub selection_revision: Option<String>,
    #[serde(default)]
    pub backpressured: bool,
    #[serde(default)]
    pub paused: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub range: Option<RangeSpec>,
    #[serde(default)]
    pub remaining: u64,
    #[serde(default)]
    pub wanted: Vec<CollectionWantedItem>,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct FolderPhotoNonCopyResponse {
    pub ok: bool,
    pub status: String,
    pub candidate_id: String,
    pub wanted_revision: String,
}

/// `meta.photo` payload sent on `POST /app/devices/ingest` (`source = "photos"`)
/// for scoped folder and library pixel deliveries.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct MetaPhotoUpload {
    pub v: u32,
    pub asset_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cloud_id: Option<String>,
    pub collection: PhotoCollectionRef,
    pub wanted_revision: String,
    pub delivery_mode: PhotoDeliveryMode,
    pub rendition_kind: RenditionKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sender_original_sha256: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub submitter_local_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rendition: Option<RenditionIdentity>,
}

impl MetaPhotoUpload {
    /// Validate required identifiers, collection reference, and optional original digest.
    pub fn validate(&self) -> Result<(), PhotoContractError> {
        if self.v != META_PHOTO_VERSION {
            return Err(PhotoContractError(format!(
                "meta.photo.v must be {META_PHOTO_VERSION}, got {}",
                self.v
            )));
        }
        require_non_empty(&self.asset_id, "asset_id")?;
        self.collection.validate()?;
        require_non_empty(&self.wanted_revision, "wanted_revision")?;
        if let Some(sha) = self.sender_original_sha256.as_deref() {
            require_sha256(sha, "sender_original_sha256")?;
        }
        if let Some(rendition) = &self.rendition {
            rendition.validate()?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const FIXTURES_JSON: &str = include_str!("../testdata/photo-collections.json");
    const HEX_A: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    const HEX_B: &str = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";

    #[test]
    fn photo_collections_fixture_round_trips_every_contract_section() {
        let root: serde_json::Value =
            serde_json::from_str(FIXTURES_JSON).expect("fixture JSON parses");
        assert_eq!(
            root["contract_version"].as_u64(),
            Some(u64::from(PHOTO_COLLECTION_CONTRACT_VERSION))
        );

        let collections: Vec<PhotoCollectionRef> =
            serde_json::from_value(root["collections"].clone()).expect("collections");
        assert_eq!(collections.len(), 5);
        for c in &collections {
            c.validate().expect("valid collection");
            let back: PhotoCollectionRef =
                serde_json::from_value(serde_json::to_value(c).unwrap()).unwrap();
            assert_eq!(&back, c);
        }

        let inventories: Vec<InventoryOwner> =
            serde_json::from_value(root["inventories"].clone()).expect("inventories");
        assert_eq!(inventories.len(), 6);
        for inv in &inventories {
            inv.validate().expect("valid inventory");
            let back: InventoryOwner =
                serde_json::from_value(serde_json::to_value(inv).unwrap()).unwrap();
            assert_eq!(&back, inv);
        }

        let aliases: BTreeMap<String, SourceAlias> =
            serde_json::from_value(root["source_aliases"].clone()).expect("source_aliases");
        assert_eq!(aliases.len(), 12);
        for alias in aliases.values() {
            alias.validate().expect("valid source alias");
            let back: SourceAlias =
                serde_json::from_value(serde_json::to_value(alias).unwrap()).unwrap();
            assert_eq!(&back, alias);
        }

        #[derive(Deserialize)]
        struct RenditionFixture {
            rendition: RenditionIdentity,
        }
        let renditions: Vec<RenditionFixture> =
            serde_json::from_value(root["renditions"].clone()).expect("renditions");
        assert_eq!(renditions.len(), 5);
        for r in &renditions {
            r.rendition.validate().expect("valid rendition");
            let back: RenditionIdentity =
                serde_json::from_value(serde_json::to_value(&r.rendition).unwrap()).unwrap();
            assert_eq!(back, r.rendition);
        }

        #[derive(Deserialize)]
        struct DigestFixture {
            evidence: DigestEvidence,
        }
        let digests: Vec<DigestFixture> =
            serde_json::from_value(root["digest_evidence_cases"].clone())
                .expect("digest_evidence_cases");
        assert_eq!(digests.len(), 6);
        for d in &digests {
            d.evidence.validate().expect("valid digest evidence");
            let back: DigestEvidence =
                serde_json::from_value(serde_json::to_value(&d.evidence).unwrap()).unwrap();
            assert_eq!(back, d.evidence);
        }

        #[derive(Deserialize)]
        struct FolderFixture {
            interpretation: FolderInterpretation,
            candidates: Vec<FolderPhotoCandidate>,
        }
        let folder_fixtures: BTreeMap<String, FolderFixture> =
            serde_json::from_value(root["folder_selection_fixtures"].clone())
                .expect("folder_selection_fixtures");
        assert_eq!(folder_fixtures.len(), 2);
        for fixture in folder_fixtures.values() {
            let _ = fixture.interpretation;
            assert!(!fixture.candidates.is_empty());
            for cand in &fixture.candidates {
                cand.validate().expect("valid candidate");
                let back: FolderPhotoCandidate =
                    serde_json::from_value(serde_json::to_value(cand).unwrap()).unwrap();
                assert_eq!(&back, cand);
            }
        }

        let wanted: Vec<CollectionWantedItem> =
            serde_json::from_value(root["wanted_items"].clone()).expect("wanted_items");
        assert_eq!(wanted.len(), 3);
        for w in &wanted {
            w.validate().expect("valid wanted item");
            let back: CollectionWantedItem =
                serde_json::from_value(serde_json::to_value(w).unwrap()).unwrap();
            assert_eq!(&back, w);
        }

        let non_copies: Vec<WantedNonCopyReport> =
            serde_json::from_value(root["non_copy_reports"].clone()).expect("non_copy_reports");
        assert_eq!(non_copies.len(), 7);
        let mut saw_icloud_waiting = false;
        for report in &non_copies {
            report.validate().expect("valid non-copy report");
            let value = serde_json::to_value(report).unwrap();
            if report.status == WantedNonCopyStatus::IcloudWaiting {
                saw_icloud_waiting = true;
                assert_eq!(value["status"].as_str(), Some("icloud_waiting"));
                assert_eq!(report.status.canonical(), WantedNonCopyStatus::CloudWaiting);
            }
            let back: WantedNonCopyReport = serde_json::from_value(value).unwrap();
            assert_eq!(&back, report);
        }
        assert!(
            saw_icloud_waiting,
            "fixture must exercise verbatim icloud_waiting round-trip"
        );

        let meta_acks: Vec<MetadataAck> =
            serde_json::from_value(root["metadata_acks"].clone()).expect("metadata_acks");
        assert_eq!(meta_acks.len(), 1);
        for ack in &meta_acks {
            ack.validate().expect("valid metadata ack");
            assert!(!ack.releases_pending_pixels);
            let back: MetadataAck =
                serde_json::from_value(serde_json::to_value(ack).unwrap()).unwrap();
            assert_eq!(&back, ack);
        }

        let pixel_acks: Vec<PixelReceiptAck> =
            serde_json::from_value(root["pixel_receipt_acks"].clone()).expect("pixel_receipt_acks");
        assert_eq!(pixel_acks.len(), 5);
        for ack in &pixel_acks {
            ack.validate().expect("valid pixel receipt ack");
            let back: PixelReceiptAck =
                serde_json::from_value(serde_json::to_value(ack).unwrap()).unwrap();
            assert_eq!(&back, ack);
        }

        let statuses: Vec<PhotoCollectionStatus> =
            serde_json::from_value(root["status_snapshots"].clone()).expect("status_snapshots");
        assert_eq!(statuses.len(), 3);
        for st in &statuses {
            st.validate().expect("valid status snapshot");
            let back: PhotoCollectionStatus =
                serde_json::from_value(serde_json::to_value(st).unwrap()).unwrap();
            assert_eq!(&back, st);
        }

        let matrix: Vec<CompatibilityMatrixRow> =
            serde_json::from_value(root["compatibility_matrix"].clone())
                .expect("compatibility_matrix");
        assert_eq!(matrix.len(), 6);
        for row in &matrix {
            let back: CompatibilityMatrixRow =
                serde_json::from_value(serde_json::to_value(row).unwrap()).unwrap();
            assert_eq!(&back, row);
        }
    }

    #[test]
    fn falsification_rejects_bad_acks_digests_and_candidate_hashes() {
        let releasing_meta = serde_json::json!({
            "ack_kind": "metadata_activity",
            "releases_pending_pixels": true,
            "collection": {"kind": "folder", "device_cid": "cid-a", "folder_id": "photos-1"},
            "segment": {"day": "20261207", "stream": "folder_photos", "segment": "120000_01"},
            "events_accepted": 2,
            "pending_pixels_remaining": 1
        });
        assert!(serde_json::from_value::<MetadataAck>(releasing_meta).is_err());

        let wrong_meta_kind = serde_json::json!({
            "ack_kind": "pixel_receipt",
            "releases_pending_pixels": false,
            "collection": {"kind": "folder", "device_cid": "cid-a", "folder_id": "photos-1"},
            "segment": {"day": "20261207", "stream": "folder_photos", "segment": "120000_01"},
            "events_accepted": 2,
            "pending_pixels_remaining": 1
        });
        assert!(serde_json::from_value::<MetadataAck>(wrong_meta_kind).is_err());

        let wrong_pixel_kind = serde_json::json!({
            "ack_kind": "metadata_activity",
            "collection": {"kind": "folder", "device_cid": "cid-a", "folder_id": "photos-1"},
            "candidate_id": "fp-1",
            "wanted_revision": "wrev-1",
            "rendition": {"rendition_kind": "preview"},
            "client_class": "delivered"
        });
        assert!(serde_json::from_value::<PixelReceiptAck>(wrong_pixel_kind).is_err());

        let sender_claiming_resolved = DigestEvidence {
            original: Some(OriginalDigest {
                sha256: HEX_A.to_owned(),
                bytes: Some(1024),
                trust: OriginalDigestTrust::SenderReportedOriginal,
            }),
            rendition: None,
            preview: Some(TypedDigest {
                sha256: HEX_B.to_owned(),
                bytes: Some(256),
                trust: DigestTrust::JournalVerifiedPreview,
            }),
            resolution_state: IdentityResolutionState::ResolvedByOriginal,
        };
        assert!(sender_claiming_resolved.validate().is_err());

        let preview_in_original = serde_json::json!({
            "original": {"sha256": HEX_A, "bytes": 1024, "trust": "journal_verified_preview"},
            "resolution_state": "resolved_by_original"
        });
        assert!(serde_json::from_value::<DigestEvidence>(preview_in_original).is_err());

        let bad_cand = FolderPhotoCandidate {
            candidate_id: "fp-1".to_owned(),
            item_id: "fp-1".to_owned(),
            relative_path: "a.jpg".to_owned(),
            media_type: "photo".to_owned(),
            sender_original_sha256: Some("NOT-HEX".to_owned()),
            ..FolderPhotoCandidate::default()
        };
        assert!(bad_cand.validate().is_err());
    }

    #[test]
    fn original_submitted_filename_restricts_to_journal_supported_formats() {
        for (ext, expected) in [
            ("jpg", Some("photo_original.jpg")),
            (".JPEG", Some("photo_original.jpeg")),
            ("png", Some("photo_original.png")),
            ("webp", Some("photo_original.webp")),
            ("GIF", Some("photo_original.gif")),
            ("heic", None),
            ("heif", None),
            ("tif", None),
            ("tiff", None),
            ("bmp", None),
            ("cr2", None),
        ] {
            assert_eq!(
                original_submitted_filename(ext).as_deref(),
                expected,
                "ext={ext}"
            );
        }
    }

    #[test]
    fn device_route_envelopes_and_range_spec_round_trip() {
        let start_req = FolderPhotoScanStartRequest {
            folder_id: "photos-1".to_owned(),
            scan_id: Some("scan-1".to_owned()),
            activate: true,
            display_name: Some("Photos".to_owned()),
            device_name: Some("Workstation".to_owned()),
            device_kind: Some("linux".to_owned()),
            access_state: Some("authorized".to_owned()),
            total_items: 0,
            interpretation: Some(FolderInterpretation::PersonalPhotoCollection),
            keep_originals: Some(false),
            facet: None,
            recognized_export: None,
        };
        let back: FolderPhotoScanStartRequest =
            serde_json::from_value(serde_json::to_value(&start_req).unwrap()).unwrap();
        assert_eq!(back, start_req);

        let cfg = FolderPhotoConfigureRequest {
            folder_id: "photos-1".to_owned(),
            display_name: Some("Photos".to_owned()),
            interpretation: Some(FolderInterpretation::Mixed),
            keep_originals: Some(true),
            facet: Some(Some("trips".to_owned())),
            range: Some(RangeSpec::since_day("2026-12-07")),
            widen_range: None,
            initial_range: None,
            paused: None,
            turn_off: false,
            keep_candidate_ids: Vec::new(),
            drop_candidate_ids: Vec::new(),
        };
        let cfg_val = serde_json::to_value(&cfg).unwrap();
        assert_eq!(cfg_val["range"], serde_json::json!({"since": "2026-12-07"}));
        assert_eq!(cfg_val["facet"], serde_json::json!("trips"));
        let cfg_back: FolderPhotoConfigureRequest = serde_json::from_value(cfg_val).unwrap();
        assert_eq!(cfg_back, cfg);

        // Tri-state facet wire encoding: omission (`None`) vs explicit clear (`Some(None)` -> `facet: null`).
        let cfg_omit = FolderPhotoConfigureRequest {
            folder_id: "photos-1".to_owned(),
            facet: None,
            ..FolderPhotoConfigureRequest::default()
        };
        let omit_val = serde_json::to_value(&cfg_omit).unwrap();
        assert!(
            omit_val.as_object().unwrap().get("facet").is_none(),
            "facet: None must omit the JSON facet property"
        );
        assert_eq!(
            serde_json::from_value::<FolderPhotoConfigureRequest>(omit_val).unwrap(),
            cfg_omit
        );
        let cfg_clear = FolderPhotoConfigureRequest {
            folder_id: "photos-1".to_owned(),
            facet: Some(None),
            ..FolderPhotoConfigureRequest::default()
        };
        let clear_val = serde_json::to_value(&cfg_clear).unwrap();
        assert_eq!(
            clear_val.as_object().unwrap().get("facet"),
            Some(&serde_json::Value::Null),
            "facet: Some(None) must encode explicit JSON facet: null"
        );
        assert_eq!(
            serde_json::from_value::<FolderPhotoConfigureRequest>(clear_val).unwrap(),
            cfg_clear
        );

        assert_eq!(
            serde_json::to_value(RangeSpec::none()).unwrap(),
            serde_json::json!("none")
        );
        assert_eq!(
            serde_json::to_value(RangeSpec::year_1()).unwrap(),
            serde_json::json!("1y")
        );

        // Configure response is an unwrapped PhotoCollectionStatus.
        let root: serde_json::Value = serde_json::from_str(FIXTURES_JSON).unwrap();
        let status: PhotoCollectionStatus =
            serde_json::from_value(root["status_snapshots"][1].clone()).unwrap();
        let finish_resp = FolderPhotoScanFinishResponse {
            ok: true,
            selection_revision: "srev-1".to_owned(),
            status: status.clone(),
        };
        let finish_val = serde_json::to_value(&finish_resp).unwrap();
        assert_eq!(finish_val["ok"], serde_json::json!(true));
        assert!(finish_val["status"].is_object());
        let unwrapped_val = serde_json::to_value(&status).unwrap();
        assert!(unwrapped_val.get("ok").is_none());
        let parsed_status: PhotoCollectionStatus = serde_json::from_value(unwrapped_val).unwrap();
        assert_eq!(parsed_status, status);

        let meta_photo = MetaPhotoUpload {
            v: META_PHOTO_VERSION,
            asset_id: "fp-1".to_owned(),
            cloud_id: None,
            collection: PhotoCollectionRef::Folder {
                device_cid: "sha256:aaa".to_owned(),
                folder_id: "photos-1".to_owned(),
            },
            wanted_revision: "wrev-9".to_owned(),
            delivery_mode: PhotoDeliveryMode::Preview512,
            rendition_kind: RenditionKind::Preview,
            sender_original_sha256: Some(HEX_A.to_owned()),
            submitter_local_id: Some("fp-1".to_owned()),
            rendition: None,
        };
        meta_photo.validate().expect("valid meta.photo");
        let meta_back: MetaPhotoUpload =
            serde_json::from_value(serde_json::to_value(&meta_photo).unwrap()).unwrap();
        assert_eq!(meta_back, meta_photo);
    }

    #[test]
    fn status_helpers_handle_day_31_none_custom_ranges_and_deep_links() {
        let cid = format!("sha256:{HEX_A}");
        let make_est = |covered: bool, delta_photos: u64| CollectionRangeEstimate {
            covered,
            delta_photos,
            ..CollectionRangeEstimate::default()
        };
        let mut status = PhotoCollectionStatus {
            contract_version: PHOTO_COLLECTION_CONTRACT_VERSION,
            collection: PhotoCollectionRef::Folder {
                device_cid: cid.clone(),
                folder_id: "photos-1".to_owned(),
            },
            display_name: "Photos".to_owned(),
            state: PhotoCollectionState::SettingUp,
            substate: "choose".to_owned(),
            interpretation: Some(FolderInterpretation::Mixed),
            keep_originals: false,
            selection_revision: Some("srev-1".to_owned()),
            attention: None,
            device_attention: Vec::new(),
            counts: PhotoCollectionCounts::default(),
            history_estimates: BTreeMap::from([
                ("none".to_owned(), make_est(false, 0)),
                ("30d".to_owned(), make_est(false, 4)),
                ("6m".to_owned(), make_est(false, 10)),
                ("1y".to_owned(), make_est(false, 12)),
                ("all".to_owned(), make_est(false, 15)),
            ]),
            upgrade_state: FolderPhotoUpgradeState::PendingChoice,
            recognized_export: None,
        };
        assert_eq!(status.collection_device_cid(), Some(cid.as_str()));
        assert!(!status.has_chosen_range());
        assert!(!status.is_photo_history_opted_in());
        assert!(status.has_uncovered_photo_history());

        // Day-31 under chosen_range == "none": both "none" and "30d" report covered == true,
        // yet photo history MUST remain NOT opted in!
        status.state = PhotoCollectionState::On;
        status.substate = "steady".to_owned();
        status.upgrade_state = FolderPhotoUpgradeState::SharedPhotoPathActive;
        status
            .history_estimates
            .insert("none".to_owned(), make_est(true, 0));
        status
            .history_estimates
            .insert("30d".to_owned(), make_est(true, 0));
        assert!(status.has_chosen_range());
        assert!(!status.is_photo_history_opted_in());
        assert!(status.has_uncovered_photo_history());

        // Explicit 30d confirmation: "none" is covered=false, "30d" is covered=true.
        status
            .history_estimates
            .insert("none".to_owned(), make_est(false, 0));
        status
            .history_estimates
            .insert("30d".to_owned(), make_est(true, 0));
        assert!(status.has_chosen_range());
        assert!(status.is_photo_history_opted_in());
        assert!(status.has_uncovered_photo_history());

        // Custom range narrower than 30d (e.g. 7 days): none.covered=false, all presets covered=false,
        // upgrade_state=SharedPhotoPathActive -> still has_chosen_range && is_photo_history_opted_in!
        status
            .history_estimates
            .insert("30d".to_owned(), make_est(false, 2));
        assert!(status.has_chosen_range());
        assert!(status.is_photo_history_opted_in());

        // Deep-link round-trip with real sha256:<64 hex> CID.
        let detail = journal_folder_detail_path("photos-1", Some(&cid), false);
        let history = journal_folder_detail_path("photos-1", Some(&cid), true);
        assert_eq!(
            detail,
            format!("/app/sources/folders/photos-1?device_cid=sha256%3A{HEX_A}")
        );
        assert_eq!(
            history,
            format!("/app/sources/folders/photos-1?device_cid=sha256%3A{HEX_A}&action=history")
        );
        assert!(is_valid_journal_folder_detail_path(&detail));
        assert!(is_valid_journal_folder_detail_path(&history));

        // Invalid fallback -> /app/sources/
        assert_eq!(
            journal_folder_detail_path("../bad", Some(&cid), true),
            "/app/sources/"
        );
        assert_eq!(
            journal_folder_detail_path("photos-1", None, true),
            "/app/sources/"
        );
        assert_eq!(
            journal_folder_detail_path("photos-1", Some("bad/cid"), true),
            "/app/sources/"
        );

        // Strict negative vectors.
        for bad in [
            format!("/app/sources/folders/photos-1?device_cid=sha256:{HEX_A}"),
            "/app/sources/folders/photos-1".to_owned(),
            "/app/sources/folders/photos-1?device_cid=".to_owned(),
            "/app/sources/folders/photos-1?device_cid=dev-1&action=other".to_owned(),
            "/app/sources/folders/photos-1?device_cid=dev-1&action=history&x=1".to_owned(),
            "/app/sources/folders/photos-1?device_cid=dev-1#frag".to_owned(),
            "/app/sources/folders/photos-1?device_cid=..%2Fbad".to_owned(),
            "/app/sources/folders/photos-1?device_cid=dev%201".to_owned(),
            "/app/sources/folders/photos-1?device_cid=dev%0A1".to_owned(),
            "/app/sources/folders/photos-1?device_cid=%ZZ".to_owned(),
            "/app/sources/folders/../x?device_cid=dev-1".to_owned(),
        ] {
            assert!(
                !is_valid_journal_folder_detail_path(&bad),
                "expected rejected: {bad}"
            );
        }
    }

    #[test]
    fn capability_predicate_accepts_v2_only_legacy_only_both_and_rejects_neither() {
        assert!(journal_lists_folder_photos_capability(&[
            "folder".to_owned(),
            "folder_photos".to_owned(),
        ]));
        assert!(journal_lists_folder_photos_capability(&[
            "folder".to_owned(),
            "folder_photos_v2".to_owned(),
        ]));
        assert!(journal_lists_folder_photos_capability(&[
            "folder_photos".to_owned(),
            "folder_photos_v2".to_owned(),
        ]));
        assert!(!journal_lists_folder_photos_capability(&[
            "folder".to_owned(),
            "folder_photos_v3".to_owned(),
        ]));
        assert!(!journal_lists_folder_photos_capability(&[]));
        assert_eq!(FOLDER_PHOTOS_HEADER_NAME, "X-Solstone-Folder-Photos");
        assert_eq!(FOLDER_PHOTOS_HEADER_VALUE, "2");
    }
}
