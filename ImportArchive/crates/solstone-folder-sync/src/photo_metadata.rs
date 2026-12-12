// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! Pure-Rust, bounded header, EXIF, XMP, and sidecar metadata extraction for
//! watched photo folders.
//!
//! Designed so unselected photos incur only small bounded header reads (never
//! reading full pixel payloads or hashing original bytes) and both Linux and
//! Windows desktop senders share identical parsing, date truthfulness, sidecar
//! pairing, package exclusion, and JPEG metadata stripping rules.

use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::io::{self, Read, Seek, SeekFrom};

use crate::photo_contract::{
    CandidateLocation, CaptureTimeEvidence, CaptureTimePrecision, CaptureTimeProvenance,
    MetadataProvenance, RatedValue, RecognizedExportHint, SidecarPairingState,
    TextFieldWithProvenance,
};

/// Maximum total bytes read from a single image while inspecting its header and
/// embedded metadata (EXIF/XMP). Pixel payloads (`SOS`, `IDAT`, `mdat`) are
/// skipped via `Seek` rather than read.
pub const MAX_HEADER_READ_BYTES: u64 = 256 * 1024;

/// Maximum bytes read from an external `.xmp` sidecar file.
pub const MAX_SIDECAR_BYTES: u64 = 256 * 1024;

const MAX_EXIF_ENTRIES: usize = 1_000;
const MAX_EXIF_DEPTH: u8 = 3;
const MAX_IFD_VALUE_BYTES: usize = 64 * 1024;
const MAX_CHUNKS_OR_BOXES: usize = 4_096;

/// Supported still image formats verified by file header magic bytes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum StillFormat {
    Jpeg,
    Png,
    Webp,
    Tiff,
    Heif,
    Gif,
    Bmp,
}

impl StillFormat {
    /// Canonical lowercase extension name for the detected container format.
    #[must_use]
    pub const fn canonical_extension(self) -> &'static str {
        match self {
            Self::Jpeg => "jpg",
            Self::Png => "png",
            Self::Webp => "webp",
            Self::Tiff => "tiff",
            Self::Heif => "heic",
            Self::Gif => "gif",
            Self::Bmp => "bmp",
        }
    }
}

/// Supported still extensions (lowercase, without leading dot).
pub const SUPPORTED_STILL_EXTENSIONS: &[&str] = &[
    "jpg", "jpeg", "png", "webp", "tif", "tiff", "heic", "heif", "gif", "bmp",
];

/// RAW camera extensions considered when detecting ambiguous stem-based `.xmp`
/// sidecars (e.g., `IMG_001.xmp` beside both `IMG_001.JPG` and `IMG_001.CR2`).
pub const RAW_SIDECAR_COMPANION_EXTENSIONS: &[&str] = &[
    "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "pef", "srw", "rwl", "iiq", "3fr",
];

/// Directory package suffixes excluded from folder walks and photo scans.
const PHOTO_LIBRARY_PACKAGE_SUFFIXES: &[&str] = &[
    ".photoslibrary",
    ".photolibrary",
    ".aplibrary",
    ".lrdata",
    ".lrcat-data",
];

/// Whether a single directory name is a photo-library package bundle that must
/// stay out of watched-folder walks and photo scans.
#[must_use]
pub fn is_photo_library_package_dir(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    PHOTO_LIBRARY_PACKAGE_SUFFIXES
        .iter()
        .any(|suffix| lower.ends_with(suffix))
}

/// Whether any path component of `rel_path` sits inside a photo-library package.
#[must_use]
pub fn is_photo_library_package_path(rel_path: &str) -> bool {
    rel_path
        .split(['/', '\\'])
        .any(is_photo_library_package_dir)
}

/// Result of pairing external `.xmp` sidecars against siblings in the same directory.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SidecarMatch {
    None,
    Unique(String),
    Ambiguous,
}

impl SidecarMatch {
    #[must_use]
    pub const fn state(&self) -> SidecarPairingState {
        match self {
            Self::None => SidecarPairingState::None,
            Self::Unique(_) => SidecarPairingState::Unique,
            Self::Ambiguous => SidecarPairingState::Ambiguous,
        }
    }

    #[must_use]
    pub fn unique_path(&self) -> Option<&str> {
        match self {
            Self::Unique(path) => Some(path.as_str()),
            Self::None | Self::Ambiguous => None,
        }
    }
}

fn split_dir_and_name(rel_path: &str) -> (&str, &str) {
    match rel_path.rsplit_once('/') {
        Some((dir, name)) => (dir, name),
        None => ("", rel_path),
    }
}

fn split_stem_and_ext(file_name: &str) -> Option<(&str, String)> {
    let (stem, ext) = file_name.rsplit_once('.')?;
    if stem.is_empty() || ext.is_empty() {
        return None;
    }
    Some((stem, ext.to_ascii_lowercase()))
}

fn is_still_or_raw_extension(ext: &str) -> bool {
    SUPPORTED_STILL_EXTENSIONS.contains(&ext) || RAW_SIDECAR_COMPANION_EXTENSIONS.contains(&ext)
}

/// Pair `.xmp` sidecar files in each directory against supported still targets.
///
/// Rules:
/// - Exact full-filename convention (`IMG_001.JPG.xmp`) uniquely pairs with `IMG_001.JPG`.
/// - Stem-based convention (`IMG_001.xmp`) pairs uniquely ONLY when exactly one
///   still or RAW sibling in the same directory shares stem `IMG_001` (case-insensitive).
///   When two or more siblings share the stem (e.g. `IMG_001.JPG` + `IMG_001.CR2`),
///   both receive [`SidecarMatch::Ambiguous`] unless an exact `<filename>.xmp`
///   disambiguates that specific file.
#[must_use]
pub fn pair_xmp_sidecars<S: AsRef<str>>(rel_paths: &[S]) -> BTreeMap<String, SidecarMatch> {
    struct DirBucket {
        /// lower(filename) -> rel_path for `.xmp` files
        xmp_by_lower_name: BTreeMap<String, String>,
        /// lower(stem) -> count of all still + RAW siblings
        stem_counts: BTreeMap<String, usize>,
        /// Supported still targets: (rel_path, lower_name, lower_stem)
        stills: Vec<(String, String, String)>,
    }

    let mut dirs: BTreeMap<String, DirBucket> = BTreeMap::new();

    for path_ref in rel_paths {
        let rel = path_ref.as_ref();
        if is_photo_library_package_path(rel) {
            continue;
        }
        let (dir, name) = split_dir_and_name(rel);
        let Some((stem, ext)) = split_stem_and_ext(name) else {
            continue;
        };
        let bucket = dirs.entry(dir.to_owned()).or_insert_with(|| DirBucket {
            xmp_by_lower_name: BTreeMap::new(),
            stem_counts: BTreeMap::new(),
            stills: Vec::new(),
        });
        if ext == "xmp" {
            bucket
                .xmp_by_lower_name
                .insert(name.to_ascii_lowercase(), rel.to_owned());
        } else if is_still_or_raw_extension(&ext) {
            let lower_stem = stem.to_ascii_lowercase();
            *bucket.stem_counts.entry(lower_stem.clone()).or_insert(0) += 1;
            if SUPPORTED_STILL_EXTENSIONS.contains(&ext.as_str()) {
                bucket
                    .stills
                    .push((rel.to_owned(), name.to_ascii_lowercase(), lower_stem));
            }
        }
    }

    let mut out = BTreeMap::new();
    for bucket in dirs.values() {
        for (rel, lower_name, lower_stem) in &bucket.stills {
            let exact_xmp = format!("{lower_name}.xmp");
            let stem_xmp = format!("{lower_stem}.xmp");
            let matched = if let Some(exact_path) = bucket.xmp_by_lower_name.get(&exact_xmp) {
                SidecarMatch::Unique(exact_path.clone())
            } else if let Some(stem_path) = bucket.xmp_by_lower_name.get(&stem_xmp) {
                if bucket.stem_counts.get(lower_stem).copied().unwrap_or(0) == 1 {
                    SidecarMatch::Unique(stem_path.clone())
                } else {
                    SidecarMatch::Ambiguous
                }
            } else {
                SidecarMatch::None
            };
            out.insert(rel.clone(), matched);
        }
    }
    out
}

/// Detect an unpacked Google Takeout Photos export structure without mistaking
/// arbitrary `.json` files in ordinary folders for Takeout.
#[must_use]
pub fn detect_recognized_export<S: AsRef<str>>(rel_paths: &[S]) -> Option<RecognizedExportHint> {
    let mut has_archive_browser = false;
    let mut has_takeout_google_photos = false;
    let mut has_google_photos_dir = false;
    let mut has_takeout_json_marker = false;
    let mut has_photo_under_google_photos = false;

    for path_ref in rel_paths {
        let rel = path_ref.as_ref();
        let lower = rel.to_ascii_lowercase();
        if lower == "archive_browser.html" || lower.ends_with("/archive_browser.html") {
            has_archive_browser = true;
        }
        let in_takeout_gp = lower.starts_with("takeout/google photos/")
            || lower.contains("/takeout/google photos/");
        let in_gp = in_takeout_gp
            || lower.starts_with("google photos/")
            || lower.contains("/google photos/");
        if in_takeout_gp {
            has_takeout_google_photos = true;
        }
        if in_gp {
            has_google_photos_dir = true;
            if lower.ends_with("/metadata.json")
                || lower.ends_with(".supplemental-metadata.json")
                || lower.ends_with(".supplemental-metadat.json")
                || lower.ends_with(".suppl.json")
            {
                has_takeout_json_marker = true;
            }
            if let Some((_, ext)) = split_stem_and_ext(split_dir_and_name(&lower).1)
                && SUPPORTED_STILL_EXTENSIONS.contains(&ext.as_str())
            {
                has_photo_under_google_photos = true;
            }
        }
    }

    if has_archive_browser && has_takeout_google_photos {
        return Some(RecognizedExportHint {
            kind: "google_takeout".to_owned(),
            marker: "Takeout/archive_browser.html + Takeout/Google Photos/".to_owned(),
            note: "This folder contains a Google Takeout Photos export; folder sync keeps ordinary file activity and image metadata without Google JSON sidecar enrichment.".to_owned(),
        });
    }
    if has_google_photos_dir && has_takeout_json_marker && has_photo_under_google_photos {
        return Some(RecognizedExportHint {
            kind: "google_takeout".to_owned(),
            marker: "Google Photos/ with Takeout metadata JSON".to_owned(),
            note: "This folder contains a Google Takeout Photos export; folder sync keeps ordinary file activity and image metadata without Google JSON sidecar enrichment.".to_owned(),
        });
    }
    None
}

/// Extracted metadata from one image header (and optional merged sidecar).
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ExtractedPhotoMetadata {
    pub format: Option<StillFormat>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub orientation: Option<u16>,
    pub capture_time: CaptureTimeEvidence,
    pub location: Option<CandidateLocation>,
    pub camera_make: Option<String>,
    pub camera_model: Option<String>,
    pub rating: Option<RatedValue>,
    pub caption: Option<TextFieldWithProvenance>,
    pub keywords: Vec<TextFieldWithProvenance>,
    pub label: Option<TextFieldWithProvenance>,
    pub has_screenshot_mark: bool,
    pub header_bytes_read: u64,
}

/// Parsed fields from an embedded or sidecar XMP packet.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ParsedXmp {
    pub rating: Option<f64>,
    pub label: Option<String>,
    pub caption: Option<String>,
    pub keywords: Vec<String>,
    pub capture_time: CaptureTimeEvidence,
    pub user_comment_screenshot: bool,
}

/// Reader wrapper that enforces a hard total read-byte cap while allowing `Seek`
/// over pixel payloads (`IDAT`, `mdat`, image strips).
pub struct BoundedReader<R> {
    inner: R,
    limit: u64,
    bytes_read: u64,
}

impl<R: Read + Seek> BoundedReader<R> {
    pub fn new(inner: R, limit: u64) -> Self {
        Self {
            inner,
            limit,
            bytes_read: 0,
        }
    }

    #[must_use]
    pub const fn bytes_read(&self) -> u64 {
        self.bytes_read
    }

    fn read_exact_bounded(&mut self, buf: &mut [u8]) -> io::Result<bool> {
        let need = buf.len() as u64;
        if self.bytes_read.saturating_add(need) > self.limit {
            return Ok(false);
        }
        let mut filled = 0usize;
        while filled < buf.len() {
            match self.inner.read(&mut buf[filled..])? {
                0 => return Ok(false),
                n => {
                    filled += n;
                    self.bytes_read = self.bytes_read.saturating_add(n as u64);
                }
            }
        }
        Ok(true)
    }

    fn read_vec_bounded(&mut self, len: usize) -> io::Result<Option<Vec<u8>>> {
        if self.bytes_read.saturating_add(len as u64) > self.limit {
            return Ok(None);
        }
        let mut buf = vec![0u8; len];
        if self.read_exact_bounded(&mut buf)? {
            Ok(Some(buf))
        } else {
            Ok(None)
        }
    }

    fn read_at_bounded(&mut self, offset: u64, len: usize) -> io::Result<Option<Vec<u8>>> {
        if self.bytes_read.saturating_add(len as u64) > self.limit {
            return Ok(None);
        }
        self.inner.seek(SeekFrom::Start(offset))?;
        self.read_vec_bounded(len)
    }

    fn stream_len(&mut self) -> io::Result<u64> {
        let cur = self.inner.stream_position()?;
        let end = self.inner.seek(SeekFrom::End(0))?;
        self.inner.seek(SeekFrom::Start(cur))?;
        Ok(end)
    }
}

/// Inspect a still image header and embedded EXIF/XMP metadata without reading
/// full pixel payloads. Returns `Ok(None)` when the bytes do not represent a
/// supported still image or have a corrupt/malformed container header.
pub fn inspect_still_header<R: Read + Seek>(
    reader: R,
) -> io::Result<Option<ExtractedPhotoMetadata>> {
    let mut r = BoundedReader::new(reader, MAX_HEADER_READ_BYTES);
    let file_len = r.stream_len()?;
    if file_len < 12 {
        return Ok(None);
    }
    let mut magic = [0u8; 12];
    if !r.read_exact_bounded(&mut magic)? {
        return Ok(None);
    }
    r.inner.seek(SeekFrom::Start(0))?;

    let mut meta = if magic.starts_with(&[0xff, 0xd8]) {
        match parse_jpeg(&mut r, file_len)? {
            Some(m) => m,
            None => return Ok(None),
        }
    } else if magic.starts_with(&[0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a]) {
        match parse_png(&mut r, file_len)? {
            Some(m) => m,
            None => return Ok(None),
        }
    } else if &magic[0..4] == b"RIFF" && &magic[8..12] == b"WEBP" {
        match parse_webp(&mut r, file_len)? {
            Some(m) => m,
            None => return Ok(None),
        }
    } else if magic.starts_with(b"II*\0") || magic.starts_with(b"MM\0*") {
        match parse_tiff_stream(&mut r, file_len)? {
            Some(m) => m,
            None => return Ok(None),
        }
    } else if &magic[4..8] == b"ftyp" {
        match parse_heif(&mut r, file_len)? {
            Some(m) => m,
            None => return Ok(None),
        }
    } else if magic.starts_with(b"GIF87a") || magic.starts_with(b"GIF89a") {
        match parse_gif(&mut r)? {
            Some(m) => m,
            None => return Ok(None),
        }
    } else if magic.starts_with(b"BM") {
        match parse_bmp(&mut r)? {
            Some(m) => m,
            None => return Ok(None),
        }
    } else {
        return Ok(None);
    };

    meta.header_bytes_read = r.bytes_read();
    Ok(Some(meta))
}

/// Merge an external `.xmp` sidecar into embedded image metadata according to
/// the directory's [`SidecarPairingState`].
///
/// - [`SidecarPairingState::Ambiguous`]: suppresses ALL sidecar fields (both
///   positive and negative ratings, caption, keywords, label, and capture time)
///   while preserving embedded EXIF/XMP untouched.
/// - [`SidecarPairingState::Unique`]: sidecar XMP `rating`, `label`, `caption`,
///   and `keywords` override embedded XMP (carrying `MetadataProvenance::SidecarXmp`);
///   sidecar `capture_time` fills in only when embedded capture time is `Missing`
///   (carrying `CaptureTimeProvenance::Sidecar`).
pub fn merge_sidecar_xmp(
    meta: &mut ExtractedPhotoMetadata,
    sidecar_state: SidecarPairingState,
    sidecar_bytes: Option<&[u8]>,
) {
    if sidecar_state != SidecarPairingState::Unique {
        return;
    }
    let Some(bytes) = sidecar_bytes else {
        return;
    };
    let parsed = parse_xmp_bytes(bytes, CaptureTimeProvenance::Sidecar);
    if let Some(rating) = parsed.rating
        && rating.is_finite()
    {
        meta.rating = Some(RatedValue {
            value: rating,
            provenance: MetadataProvenance::SidecarXmp,
        });
    }
    if let Some(label) = parsed.label {
        meta.label = Some(TextFieldWithProvenance {
            value: label,
            provenance: MetadataProvenance::SidecarXmp,
        });
    }
    if let Some(caption) = parsed.caption {
        meta.caption = Some(TextFieldWithProvenance {
            value: caption,
            provenance: MetadataProvenance::SidecarXmp,
        });
    }
    if !parsed.keywords.is_empty() {
        meta.keywords = parsed
            .keywords
            .into_iter()
            .map(|value| TextFieldWithProvenance {
                value,
                provenance: MetadataProvenance::SidecarXmp,
            })
            .collect();
    }
    if matches!(meta.capture_time, CaptureTimeEvidence::Missing)
        && !matches!(parsed.capture_time, CaptureTimeEvidence::Missing)
    {
        meta.capture_time = parsed.capture_time;
    }
}

fn apply_embedded_xmp(meta: &mut ExtractedPhotoMetadata, xmp_bytes: &[u8]) {
    let parsed = parse_xmp_bytes(xmp_bytes, CaptureTimeProvenance::EmbeddedXmp);
    if let Some(rating) = parsed.rating
        && rating.is_finite()
    {
        meta.rating = Some(RatedValue {
            value: rating,
            provenance: MetadataProvenance::EmbeddedXmp,
        });
    }
    if let Some(label) = parsed.label {
        meta.label = Some(TextFieldWithProvenance {
            value: label,
            provenance: MetadataProvenance::EmbeddedXmp,
        });
    }
    if let Some(caption) = parsed.caption {
        meta.caption = Some(TextFieldWithProvenance {
            value: caption,
            provenance: MetadataProvenance::EmbeddedXmp,
        });
    }
    if !parsed.keywords.is_empty() {
        meta.keywords = parsed
            .keywords
            .into_iter()
            .map(|value| TextFieldWithProvenance {
                value,
                provenance: MetadataProvenance::EmbeddedXmp,
            })
            .collect();
    }
    if matches!(meta.capture_time, CaptureTimeEvidence::Missing)
        && !matches!(parsed.capture_time, CaptureTimeEvidence::Missing)
    {
        meta.capture_time = parsed.capture_time;
    }
    if parsed.user_comment_screenshot && meta.camera_make.is_none() && meta.camera_model.is_none() {
        meta.has_screenshot_mark = true;
    }
}

fn orient_dimensions(width: u32, height: u32, orientation: Option<u16>) -> (u32, u32) {
    match orientation {
        Some(5..=8) => (height, width),
        _ => (width, height),
    }
}

// ── JPEG ─────────────────────────────────────────────────────────────────────

fn parse_jpeg<R: Read + Seek>(
    r: &mut BoundedReader<R>,
    file_len: u64,
) -> io::Result<Option<ExtractedPhotoMetadata>> {
    r.inner.seek(SeekFrom::Start(2))?;
    let mut pos = 2u64;
    let mut meta = ExtractedPhotoMetadata {
        format: Some(StillFormat::Jpeg),
        ..ExtractedPhotoMetadata::default()
    };
    let mut raw_dims: Option<(u32, u32)> = None;
    let mut exif_bytes: Option<Vec<u8>> = None;
    let mut xmp_bytes: Option<Vec<u8>> = None;

    for _ in 0..MAX_CHUNKS_OR_BOXES {
        if pos + 2 > file_len {
            break;
        }
        let mut pair = [0u8; 2];
        if !r.read_exact_bounded(&mut pair)? {
            break;
        }
        pos += 2;
        if pair[0] != 0xff {
            return Ok(None);
        }
        let mut marker = pair[1];
        while marker == 0xff {
            if pos >= file_len {
                break;
            }
            let mut b = [0u8; 1];
            if !r.read_exact_bounded(&mut b)? {
                break;
            }
            pos += 1;
            marker = b[0];
        }
        // Start of Scan (pixel data) or End of Image: stop immediately.
        if marker == 0xda || marker == 0xd9 {
            break;
        }
        if (0xd0..=0xd7).contains(&marker) || marker == 0x01 || marker == 0x00 {
            continue;
        }
        let mut len_buf = [0u8; 2];
        if !r.read_exact_bounded(&mut len_buf)? {
            break;
        }
        pos += 2;
        let seg_len = u16::from_be_bytes(len_buf) as u64;
        if seg_len < 2 || pos + (seg_len - 2) > file_len {
            return Ok(None);
        }
        let payload_len = (seg_len - 2) as usize;
        let next_pos = pos + (seg_len - 2);

        if matches!(
            marker,
            0xc0 | 0xc1
                | 0xc2
                | 0xc3
                | 0xc5
                | 0xc6
                | 0xc7
                | 0xc9
                | 0xca
                | 0xcb
                | 0xcd
                | 0xce
                | 0xcf
        ) && payload_len >= 5
            && raw_dims.is_none()
        {
            let mut sof = [0u8; 5];
            if r.read_exact_bounded(&mut sof)? {
                let h = u32::from(u16::from_be_bytes([sof[1], sof[2]]));
                let w = u32::from(u16::from_be_bytes([sof[3], sof[4]]));
                if w > 0 && h > 0 {
                    raw_dims = Some((w, h));
                }
            }
        } else if marker == 0xe1 && (6..=128 * 1024).contains(&payload_len) {
            let prefix_len = payload_len.min(29);
            if let Some(prefix) = r.read_vec_bounded(prefix_len)? {
                if prefix.starts_with(b"Exif\0\0") && exif_bytes.is_none() {
                    let rest_len = payload_len - prefix_len;
                    if let Some(rest) = r.read_vec_bounded(rest_len)? {
                        let mut full = Vec::with_capacity(payload_len - 6);
                        full.extend_from_slice(&prefix[6..]);
                        full.extend_from_slice(&rest);
                        exif_bytes = Some(full);
                    }
                } else if prefix.starts_with(b"http://ns.adobe.com/xap/1.0/\0")
                    && xmp_bytes.is_none()
                {
                    let rest_len = payload_len - prefix_len;
                    if let Some(rest) = r.read_vec_bounded(rest_len)? {
                        xmp_bytes = Some(rest);
                    }
                }
            }
        }

        pos = next_pos;
        r.inner.seek(SeekFrom::Start(pos))?;
    }

    let Some((raw_w, raw_h)) = raw_dims else {
        return Ok(None);
    };
    if let Some(ref exif) = exif_bytes {
        apply_tiff_exif_blob(&mut meta, exif);
    }
    if let Some(ref xmp) = xmp_bytes {
        apply_embedded_xmp(&mut meta, xmp);
    }
    let (w, h) = orient_dimensions(raw_w, raw_h, meta.orientation);
    meta.width = Some(w);
    meta.height = Some(h);
    Ok(Some(meta))
}

// ── PNG ──────────────────────────────────────────────────────────────────────

fn parse_png<R: Read + Seek>(
    r: &mut BoundedReader<R>,
    file_len: u64,
) -> io::Result<Option<ExtractedPhotoMetadata>> {
    r.inner.seek(SeekFrom::Start(8))?;
    let mut pos = 8u64;
    let mut meta = ExtractedPhotoMetadata {
        format: Some(StillFormat::Png),
        ..ExtractedPhotoMetadata::default()
    };
    let mut saw_ihdr = false;
    let mut raw_dims: Option<(u32, u32)> = None;
    let mut exif_bytes: Option<Vec<u8>> = None;
    let mut xmp_bytes: Option<Vec<u8>> = None;

    for _ in 0..MAX_CHUNKS_OR_BOXES {
        if pos + 12 > file_len {
            break;
        }
        let mut hdr = [0u8; 8];
        if !r.read_exact_bounded(&mut hdr)? {
            break;
        }
        let chunk_len = u32::from_be_bytes([hdr[0], hdr[1], hdr[2], hdr[3]]) as u64;
        let kind = &hdr[4..8];
        let data_pos = pos + 8;
        let Some(next_pos) = data_pos
            .checked_add(chunk_len)
            .and_then(|v| v.checked_add(4))
        else {
            return Ok(None);
        };
        if next_pos > file_len {
            return Ok(None);
        }

        if !saw_ihdr {
            if kind != b"IHDR" || chunk_len != 13 {
                return Ok(None);
            }
            let Some(ihdr) = r.read_vec_bounded(13)? else {
                return Ok(None);
            };
            let w = u32::from_be_bytes([ihdr[0], ihdr[1], ihdr[2], ihdr[3]]);
            let h = u32::from_be_bytes([ihdr[4], ihdr[5], ihdr[6], ihdr[7]]);
            if w == 0 || h == 0 {
                return Ok(None);
            }
            raw_dims = Some((w, h));
            saw_ihdr = true;
        } else if kind == b"IEND" {
            break;
        } else if kind == b"eXIf" && chunk_len <= 128 * 1024 && exif_bytes.is_none() {
            exif_bytes = r.read_vec_bounded(chunk_len as usize)?;
        } else if kind == b"iTXt" && chunk_len <= 128 * 1024 && xmp_bytes.is_none() {
            if let Some(chunk) = r.read_vec_bounded(chunk_len as usize)?
                && let Some(xmp) = extract_png_itxt_xmp(&chunk)
            {
                xmp_bytes = Some(xmp.to_vec());
            }
        } else if kind == b"tEXt"
            && chunk_len <= 4096
            && let Some(chunk) = r.read_vec_bounded(chunk_len as usize)?
            && chunk == b"Software\0gnome-screenshot"
        {
            meta.has_screenshot_mark = true;
        }
        // IDAT and other pixel chunks are skipped purely via Seek without reading.
        pos = next_pos;
        r.inner.seek(SeekFrom::Start(pos))?;
    }

    let Some((raw_w, raw_h)) = raw_dims else {
        return Ok(None);
    };
    if let Some(ref exif) = exif_bytes {
        apply_tiff_exif_blob(&mut meta, exif);
    }
    if let Some(ref xmp) = xmp_bytes {
        apply_embedded_xmp(&mut meta, xmp);
    }
    let (w, h) = orient_dimensions(raw_w, raw_h, meta.orientation);
    meta.width = Some(w);
    meta.height = Some(h);
    Ok(Some(meta))
}

fn extract_png_itxt_xmp(chunk: &[u8]) -> Option<&[u8]> {
    let prefix = b"XML:com.adobe.xmp\0";
    let rest = chunk.strip_prefix(prefix)?;
    // compression flag (1), compression method (1), language tag\0, translated keyword\0
    if rest.len() < 4 || rest[0] != 0 {
        return None;
    }
    let after_flags = &rest[2..];
    let lang_end = after_flags.iter().position(|b| *b == 0)?;
    let after_lang = &after_flags[lang_end + 1..];
    let trans_end = after_lang.iter().position(|b| *b == 0)?;
    Some(&after_lang[trans_end + 1..])
}

// ── WebP ─────────────────────────────────────────────────────────────────────

fn parse_webp<R: Read + Seek>(
    r: &mut BoundedReader<R>,
    file_len: u64,
) -> io::Result<Option<ExtractedPhotoMetadata>> {
    r.inner.seek(SeekFrom::Start(12))?;
    let mut pos = 12u64;
    let mut meta = ExtractedPhotoMetadata {
        format: Some(StillFormat::Webp),
        ..ExtractedPhotoMetadata::default()
    };
    let mut raw_dims: Option<(u32, u32)> = None;
    let mut exif_bytes: Option<Vec<u8>> = None;
    let mut xmp_bytes: Option<Vec<u8>> = None;

    for _ in 0..MAX_CHUNKS_OR_BOXES {
        if pos + 8 > file_len {
            break;
        }
        let mut hdr = [0u8; 8];
        if !r.read_exact_bounded(&mut hdr)? {
            break;
        }
        let fourcc = &hdr[0..4];
        let chunk_len = u32::from_le_bytes([hdr[4], hdr[5], hdr[6], hdr[7]]) as u64;
        let padded = chunk_len + (chunk_len & 1);
        let Some(next_pos) = pos.checked_add(8).and_then(|v| v.checked_add(padded)) else {
            return Ok(None);
        };
        if pos + 8 + chunk_len > file_len {
            return Ok(None);
        }

        if fourcc == b"VP8X" && chunk_len >= 10 && raw_dims.is_none() {
            if let Some(b) = r.read_vec_bounded(10)? {
                let w = 1 + (u32::from(b[4]) | (u32::from(b[5]) << 8) | (u32::from(b[6]) << 16));
                let h = 1 + (u32::from(b[7]) | (u32::from(b[8]) << 8) | (u32::from(b[9]) << 16));
                if w > 0 && h > 0 {
                    raw_dims = Some((w, h));
                }
            }
        } else if fourcc == b"VP8 " && chunk_len >= 10 && raw_dims.is_none() {
            if let Some(b) = r.read_vec_bounded(10)?
                && b[3] == 0x9d
                && b[4] == 0x01
                && b[5] == 0x2a
            {
                let w = u32::from(u16::from_le_bytes([b[6], b[7]]) & 0x3fff);
                let h = u32::from(u16::from_le_bytes([b[8], b[9]]) & 0x3fff);
                if w > 0 && h > 0 {
                    raw_dims = Some((w, h));
                }
            }
        } else if fourcc == b"VP8L" && chunk_len >= 5 && raw_dims.is_none() {
            if let Some(b) = r.read_vec_bounded(5)?
                && b[0] == 0x2f
            {
                let bits = u32::from_le_bytes([b[1], b[2], b[3], b[4]]);
                let w = (bits & 0x3fff) + 1;
                let h = ((bits >> 14) & 0x3fff) + 1;
                if w > 0 && h > 0 {
                    raw_dims = Some((w, h));
                }
            }
        } else if fourcc == b"EXIF" && chunk_len <= 128 * 1024 && exif_bytes.is_none() {
            if let Some(b) = r.read_vec_bounded(chunk_len as usize)? {
                let trimmed = b.strip_prefix(b"Exif\0\0").unwrap_or(&b);
                exif_bytes = Some(trimmed.to_vec());
            }
        } else if fourcc == b"XMP " && chunk_len <= 128 * 1024 && xmp_bytes.is_none() {
            xmp_bytes = r.read_vec_bounded(chunk_len as usize)?;
        }

        pos = next_pos;
        r.inner.seek(SeekFrom::Start(pos))?;
    }

    let Some((raw_w, raw_h)) = raw_dims else {
        return Ok(None);
    };
    if let Some(ref exif) = exif_bytes {
        apply_tiff_exif_blob(&mut meta, exif);
    }
    if let Some(ref xmp) = xmp_bytes {
        apply_embedded_xmp(&mut meta, xmp);
    }
    let (w, h) = orient_dimensions(raw_w, raw_h, meta.orientation);
    meta.width = Some(w);
    meta.height = Some(h);
    Ok(Some(meta))
}

// ── TIFF (stream-based, never reads pixel strips) ────────────────────────────

fn parse_tiff_stream<R: Read + Seek>(
    r: &mut BoundedReader<R>,
    file_len: u64,
) -> io::Result<Option<ExtractedPhotoMetadata>> {
    let mut hdr = [0u8; 8];
    if !r.read_exact_bounded(&mut hdr)? {
        return Ok(None);
    }
    let little = match &hdr[0..4] {
        b"II*\0" => true,
        b"MM\0*" => false,
        _ => return Ok(None),
    };
    let ifd0_off = read_u32_endian(&hdr[4..8], little) as u64;
    if ifd0_off < 8 || ifd0_off >= file_len {
        return Ok(None);
    }

    let mut meta = ExtractedPhotoMetadata {
        format: Some(StillFormat::Tiff),
        ..ExtractedPhotoMetadata::default()
    };
    let mut visited = HashSet::new();
    let Some(ifd0) = read_stream_ifd(r, file_len, ifd0_off, little, &mut visited)? else {
        return Ok(None);
    };

    let mut raw_w: Option<u32> = None;
    let mut raw_h: Option<u32> = None;
    let mut exif_ifd_off: Option<u64> = None;
    let mut gps_ifd_off: Option<u64> = None;
    let mut xmp_blob: Option<Vec<u8>> = None;

    for entry in &ifd0 {
        match entry.tag {
            256 => raw_w = entry.as_u32(little),
            257 => raw_h = entry.as_u32(little),
            271 => meta.camera_make = entry.as_trimmed_string(),
            272 => meta.camera_model = entry.as_trimmed_string(),
            274 => meta.orientation = entry.as_u16(little),
            700 => xmp_blob = Some(entry.value.clone()),
            34_665 => exif_ifd_off = entry.as_u32(little).map(u64::from),
            34_853 => gps_ifd_off = entry.as_u32(little).map(u64::from),
            _ => {}
        }
    }

    if let Some(off) = exif_ifd_off
        && let Some(exif_ifd) = read_stream_ifd(r, file_len, off, little, &mut visited)?
    {
        apply_exif_ifd_entries(&mut meta, &exif_ifd, little);
    }
    if let Some(off) = gps_ifd_off
        && let Some(gps_ifd) = read_stream_ifd(r, file_len, off, little, &mut visited)?
    {
        apply_gps_ifd_entries(&mut meta, &gps_ifd, little);
    }
    if let Some(ref xmp) = xmp_blob {
        apply_embedded_xmp(&mut meta, xmp);
    }

    let (Some(w), Some(h)) = (raw_w, raw_h) else {
        return Ok(None);
    };
    if w == 0 || h == 0 {
        return Ok(None);
    }
    let (ow, oh) = orient_dimensions(w, h, meta.orientation);
    meta.width = Some(ow);
    meta.height = Some(oh);
    Ok(Some(meta))
}

fn read_stream_ifd<R: Read + Seek>(
    r: &mut BoundedReader<R>,
    file_len: u64,
    offset: u64,
    little: bool,
    visited: &mut HashSet<u64>,
) -> io::Result<Option<Vec<TiffEntry>>> {
    if offset >= file_len || !visited.insert(offset) {
        return Ok(None);
    }
    let Some(count_bytes) = r.read_at_bounded(offset, 2)? else {
        return Ok(None);
    };
    let count = usize::from(read_u16_endian(&count_bytes, little));
    if count == 0 || count > MAX_EXIF_ENTRIES {
        return Ok(None);
    }
    let table_len = count.saturating_mul(12);
    if offset + 2 + table_len as u64 > file_len {
        return Ok(None);
    }
    let Some(table) = r.read_at_bounded(offset + 2, table_len)? else {
        return Ok(None);
    };

    let mut entries = Vec::with_capacity(count);
    for idx in 0..count {
        let base = idx * 12;
        let tag = read_u16_endian(&table[base..base + 2], little);
        let kind = read_u16_endian(&table[base + 2..base + 4], little);
        let cnt = read_u32_endian(&table[base + 4..base + 8], little);
        let Some(unit) = tiff_type_size(kind) else {
            continue;
        };
        let Some(byte_len) = (cnt as usize).checked_mul(unit) else {
            continue;
        };
        let max_len = if tag == 700 {
            MAX_SIDECAR_BYTES as usize
        } else {
            MAX_IFD_VALUE_BYTES
        };
        if byte_len > max_len {
            continue;
        }
        // Only read out-of-line payloads for tags we actually interpret.
        let value = if byte_len <= 4 {
            table[base + 8..base + 8 + byte_len].to_vec()
        } else if is_needed_tiff_tag(tag) {
            let val_off = read_u32_endian(&table[base + 8..base + 12], little) as u64;
            if val_off
                .checked_add(byte_len as u64)
                .is_none_or(|e| e > file_len)
            {
                continue;
            }
            let Some(data) = r.read_at_bounded(val_off, byte_len)? else {
                continue;
            };
            data
        } else {
            continue;
        };
        entries.push(TiffEntry {
            tag,
            kind,
            count: cnt,
            value,
        });
    }
    Ok(Some(entries))
}

fn is_needed_tiff_tag(tag: u16) -> bool {
    matches!(
        tag,
        1 | 2
            | 3
            | 4
            | 5
            | 6
            | 31
            | 256
            | 257
            | 271
            | 272
            | 274
            | 700
            | 34_665
            | 34_853
            | 36_867
            | 36_868
            | 36_881
            | 36_882
            | 37_510
    )
}

// ── HEIF / HEIC (ISO-BMFF, seeks over mdat so trailing meta works) ──────────

fn parse_heif<R: Read + Seek>(
    r: &mut BoundedReader<R>,
    file_len: u64,
) -> io::Result<Option<ExtractedPhotoMetadata>> {
    let mut pos = 0u64;
    let mut valid_brand = false;
    let mut meta_box_range: Option<(u64, u64)> = None;

    for _ in 0..MAX_CHUNKS_OR_BOXES {
        if pos + 8 > file_len {
            break;
        }
        let Some((box_type, payload_start, box_end)) = read_bmff_box_header(r, pos, file_len)?
        else {
            return Ok(None);
        };
        if &box_type == b"ftyp" {
            let brand_len = (box_end - payload_start).min(256) as usize;
            if let Some(ftyp) = r.read_at_bounded(payload_start, brand_len)? {
                valid_brand = has_heif_brand(&ftyp);
            }
            if !valid_brand {
                return Ok(None);
            }
        } else if &box_type == b"meta" && meta_box_range.is_none() {
            meta_box_range = Some((payload_start, box_end));
        }
        pos = box_end;
        if valid_brand && meta_box_range.is_some() {
            break;
        }
    }

    if !valid_brand {
        return Ok(None);
    }

    let mut meta = ExtractedPhotoMetadata {
        format: Some(StillFormat::Heif),
        ..ExtractedPhotoMetadata::default()
    };

    if let Some((meta_start, meta_end)) = meta_box_range {
        // FullBox `meta` has a 4-byte version+flags header before child boxes.
        let children_start = meta_start.saturating_add(4);
        if children_start <= meta_end {
            parse_heif_meta_children(r, file_len, children_start, meta_end, &mut meta)?;
        }
    }

    if meta.width.is_none() || meta.height.is_none() {
        return Ok(None);
    }
    Ok(Some(meta))
}

fn has_heif_brand(ftyp: &[u8]) -> bool {
    const BRANDS: &[&[u8; 4]] = &[
        b"heic", b"heix", b"hevc", b"hevx", b"mif1", b"msf1", b"heim", b"heis", b"avif",
    ];
    if ftyp.len() < 8 {
        return false;
    }
    if BRANDS.iter().any(|b| &ftyp[0..4] == b.as_slice()) {
        return true;
    }
    let mut at = 8usize;
    while at + 4 <= ftyp.len() {
        if BRANDS.iter().any(|b| &ftyp[at..at + 4] == b.as_slice()) {
            return true;
        }
        at += 4;
    }
    false
}

fn read_bmff_box_header<R: Read + Seek>(
    r: &mut BoundedReader<R>,
    pos: u64,
    container_end: u64,
) -> io::Result<Option<([u8; 4], u64, u64)>> {
    if pos + 8 > container_end {
        return Ok(None);
    }
    let Some(hdr) = r.read_at_bounded(pos, 8)? else {
        return Ok(None);
    };
    let size32 = u32::from_be_bytes([hdr[0], hdr[1], hdr[2], hdr[3]]) as u64;
    let box_type = [hdr[4], hdr[5], hdr[6], hdr[7]];
    let (header_len, total_size) = if size32 == 1 {
        if pos + 16 > container_end {
            return Ok(None);
        }
        let Some(ext) = r.read_at_bounded(pos + 8, 8)? else {
            return Ok(None);
        };
        let size64 = u64::from_be_bytes([
            ext[0], ext[1], ext[2], ext[3], ext[4], ext[5], ext[6], ext[7],
        ]);
        if size64 < 16 {
            return Ok(None);
        }
        (16u64, size64)
    } else if size32 == 0 {
        // Box extends to end of enclosing container. Must still make forward progress.
        let remaining = container_end.saturating_sub(pos);
        if remaining < 8 {
            return Ok(None);
        }
        (8u64, remaining)
    } else if size32 < 8 {
        return Ok(None);
    } else {
        (8u64, size32)
    };
    let Some(end) = pos.checked_add(total_size) else {
        return Ok(None);
    };
    if end > container_end || end <= pos {
        return Ok(None);
    }
    Ok(Some((box_type, pos + header_len, end)))
}

struct IlocExtent {
    construction_method: u8,
    offset: u64,
    length: u64,
}

fn parse_heif_meta_children<R: Read + Seek>(
    r: &mut BoundedReader<R>,
    file_len: u64,
    start: u64,
    end: u64,
    meta: &mut ExtractedPhotoMetadata,
) -> io::Result<()> {
    let mut exif_item_id: Option<u32> = None;
    let mut xmp_item_id: Option<u32> = None;
    let mut iloc_bytes: Option<Vec<u8>> = None;
    let mut idat_range: Option<(u64, u64)> = None;
    let mut raw_dims: Option<(u32, u32)> = None;
    let mut irot_angle: Option<u8> = None;

    let mut pos = start;
    for _ in 0..MAX_CHUNKS_OR_BOXES {
        if pos + 8 > end {
            break;
        }
        let Some((box_type, payload_start, box_end)) = read_bmff_box_header(r, pos, end)? else {
            break;
        };
        let payload_len = (box_end - payload_start) as usize;
        match &box_type {
            b"iinf" if payload_len <= 64 * 1024 => {
                if let Some(buf) = r.read_at_bounded(payload_start, payload_len)? {
                    let (exif, xmp) = parse_heif_iinf(&buf);
                    if exif_item_id.is_none() {
                        exif_item_id = exif;
                    }
                    if xmp_item_id.is_none() {
                        xmp_item_id = xmp;
                    }
                }
            }
            b"iloc" if payload_len <= 64 * 1024 => {
                iloc_bytes = r.read_at_bounded(payload_start, payload_len)?;
            }
            b"idat" => {
                idat_range = Some((payload_start, box_end));
            }
            b"iprp" => {
                parse_heif_iprp(r, payload_start, box_end, &mut raw_dims, &mut irot_angle)?;
            }
            _ => {}
        }
        pos = box_end;
    }

    if let Some(ref iloc) = iloc_bytes {
        let items = parse_heif_iloc(iloc);
        if let Some(id) = exif_item_id
            && let Some(ext) = items.get(&id)
            && let Some(raw_exif) = read_heif_item(r, file_len, ext, idat_range, 128 * 1024)?
            && raw_exif.len() >= 10
        {
            let skip =
                u32::from_be_bytes([raw_exif[0], raw_exif[1], raw_exif[2], raw_exif[3]]) as usize;
            let body_start = 4usize.saturating_add(skip);
            if let Some(slice) = raw_exif.get(body_start..) {
                let tiff_slice = slice.strip_prefix(b"Exif\0\0").unwrap_or(slice);
                apply_tiff_exif_blob(meta, tiff_slice);
            }
        }
        if let Some(id) = xmp_item_id
            && let Some(ext) = items.get(&id)
            && let Some(raw_xmp) =
                read_heif_item(r, file_len, ext, idat_range, MAX_SIDECAR_BYTES as usize)?
        {
            apply_embedded_xmp(meta, &raw_xmp);
        }
    }

    if let Some((w, h)) = raw_dims {
        let (ow, oh) = if matches!(irot_angle, Some(1 | 3)) {
            (h, w)
        } else {
            orient_dimensions(w, h, meta.orientation)
        };
        meta.width = Some(ow);
        meta.height = Some(oh);
    }
    Ok(())
}

fn parse_heif_iprp<R: Read + Seek>(
    r: &mut BoundedReader<R>,
    start: u64,
    end: u64,
    raw_dims: &mut Option<(u32, u32)>,
    irot_angle: &mut Option<u8>,
) -> io::Result<()> {
    let mut pos = start;
    for _ in 0..64 {
        if pos + 8 > end {
            break;
        }
        let Some((box_type, payload_start, box_end)) = read_bmff_box_header(r, pos, end)? else {
            break;
        };
        if &box_type == b"ipco" {
            let mut sub = payload_start;
            for _ in 0..256 {
                if sub + 8 > box_end {
                    break;
                }
                let Some((prop_type, prop_start, prop_end)) =
                    read_bmff_box_header(r, sub, box_end)?
                else {
                    break;
                };
                let prop_len = (prop_end - prop_start) as usize;
                if &prop_type == b"ispe" && prop_len >= 12 {
                    if let Some(b) = r.read_at_bounded(prop_start, 12)? {
                        let w = u32::from_be_bytes([b[4], b[5], b[6], b[7]]);
                        let h = u32::from_be_bytes([b[8], b[9], b[10], b[11]]);
                        if w > 0 && h > 0 {
                            // Keep largest ispe (primary image vs thumbnail).
                            let keep = raw_dims.is_none_or(|(pw, ph)| {
                                u64::from(w) * u64::from(h) > u64::from(pw) * u64::from(ph)
                            });
                            if keep {
                                *raw_dims = Some((w, h));
                            }
                        }
                    }
                } else if &prop_type == b"irot"
                    && prop_len >= 1
                    && let Some(b) = r.read_at_bounded(prop_start, 1)?
                {
                    *irot_angle = Some(b[0] & 0x03);
                }
                sub = prop_end;
            }
        }
        pos = box_end;
    }
    Ok(())
}

fn parse_heif_iinf(bytes: &[u8]) -> (Option<u32>, Option<u32>) {
    if bytes.len() < 6 {
        return (None, None);
    }
    let version = bytes[0];
    let mut pos = if version == 0 { 6usize } else { 8usize };
    if pos > bytes.len() {
        return (None, None);
    }
    let mut exif_id = None;
    let mut xmp_id = None;
    for _ in 0..1024 {
        if pos + 8 > bytes.len() {
            break;
        }
        let size = u32::from_be_bytes([bytes[pos], bytes[pos + 1], bytes[pos + 2], bytes[pos + 3]])
            as usize;
        if size < 8 || pos.checked_add(size).is_none_or(|end| end > bytes.len()) {
            break;
        }
        if &bytes[pos + 4..pos + 8] == b"infe" && size >= 20 {
            let body = &bytes[pos + 8..pos + size];
            let infe_ver = body[0];
            let (id, item_type, rest) = if infe_ver == 2 && body.len() >= 12 {
                let id = u32::from(u16::from_be_bytes([body[4], body[5]]));
                (id, &body[8..12], &body[12..])
            } else if infe_ver >= 3 && body.len() >= 14 {
                let id = u32::from_be_bytes([body[4], body[5], body[6], body[7]]);
                (id, &body[10..14], &body[14..])
            } else {
                pos += size;
                continue;
            };
            if item_type == b"Exif" && exif_id.is_none() {
                exif_id = Some(id);
            } else if item_type == b"mime" && xmp_id.is_none() && contains_bytes(rest, b"rdf+xml") {
                xmp_id = Some(id);
            }
        }
        pos += size;
    }
    (exif_id, xmp_id)
}

fn parse_heif_iloc(bytes: &[u8]) -> BTreeMap<u32, IlocExtent> {
    let mut out = BTreeMap::new();
    if bytes.len() < 8 {
        return out;
    }
    let version = bytes[0];
    let offset_size = usize::from(bytes[4] >> 4);
    let length_size = usize::from(bytes[4] & 0x0f);
    let base_offset_size = usize::from(bytes[5] >> 4);
    let index_size = if version == 1 || version == 2 {
        usize::from(bytes[5] & 0x0f)
    } else {
        0
    };
    if ![0, 4, 8].contains(&offset_size)
        || ![0, 4, 8].contains(&length_size)
        || ![0, 4, 8].contains(&base_offset_size)
        || ![0, 4, 8].contains(&index_size)
    {
        return out;
    }
    let (item_count, mut pos) = if version < 2 {
        (u32::from(u16::from_be_bytes([bytes[6], bytes[7]])), 8usize)
    } else if bytes.len() >= 10 {
        (
            u32::from_be_bytes([bytes[6], bytes[7], bytes[8], bytes[9]]),
            10usize,
        )
    } else {
        return out;
    };

    for _ in 0..item_count.min(1024) {
        let item_id = if version < 2 {
            if pos + 2 > bytes.len() {
                break;
            }
            let v = u32::from(u16::from_be_bytes([bytes[pos], bytes[pos + 1]]));
            pos += 2;
            v
        } else {
            if pos + 4 > bytes.len() {
                break;
            }
            let v =
                u32::from_be_bytes([bytes[pos], bytes[pos + 1], bytes[pos + 2], bytes[pos + 3]]);
            pos += 4;
            v
        };
        let construction_method = if version == 1 || version == 2 {
            if pos + 2 > bytes.len() {
                break;
            }
            let cm = bytes[pos + 1] & 0x0f;
            pos += 2;
            cm
        } else {
            0
        };
        // data_reference_index (2 bytes)
        if pos + 2 > bytes.len() {
            break;
        }
        pos += 2;
        let Some(base_offset) = read_be_var(bytes, &mut pos, base_offset_size) else {
            break;
        };
        if pos + 2 > bytes.len() {
            break;
        }
        let extent_count = usize::from(u16::from_be_bytes([bytes[pos], bytes[pos + 1]]));
        pos += 2;
        if extent_count > 64 {
            break;
        }
        for ext_idx in 0..extent_count {
            if index_size > 0 && read_be_var(bytes, &mut pos, index_size).is_none() {
                return out;
            }
            let Some(ext_off) = read_be_var(bytes, &mut pos, offset_size) else {
                return out;
            };
            let Some(ext_len) = read_be_var(bytes, &mut pos, length_size) else {
                return out;
            };
            if ext_idx == 0
                && ext_len > 0
                && let Some(total_off) = base_offset.checked_add(ext_off)
            {
                out.insert(
                    item_id,
                    IlocExtent {
                        construction_method,
                        offset: total_off,
                        length: ext_len,
                    },
                );
            }
        }
    }
    out
}

fn read_be_var(bytes: &[u8], pos: &mut usize, width: usize) -> Option<u64> {
    if width == 0 {
        return Some(0);
    }
    let slice = bytes.get(*pos..*pos + width)?;
    *pos += width;
    let mut v = 0u64;
    for b in slice {
        v = (v << 8) | u64::from(*b);
    }
    Some(v)
}

fn read_heif_item<R: Read + Seek>(
    r: &mut BoundedReader<R>,
    file_len: u64,
    ext: &IlocExtent,
    idat_range: Option<(u64, u64)>,
    max_len: usize,
) -> io::Result<Option<Vec<u8>>> {
    if ext.length == 0 || ext.length > max_len as u64 {
        return Ok(None);
    }
    let abs_offset = match ext.construction_method {
        0 => ext.offset,
        1 => {
            let Some((idat_start, idat_end)) = idat_range else {
                return Ok(None);
            };
            let Some(off) = idat_start.checked_add(ext.offset) else {
                return Ok(None);
            };
            if off.checked_add(ext.length).is_none_or(|e| e > idat_end) {
                return Ok(None);
            }
            off
        }
        _ => return Ok(None),
    };
    if abs_offset
        .checked_add(ext.length)
        .is_none_or(|e| e > file_len)
    {
        return Ok(None);
    }
    r.read_at_bounded(abs_offset, ext.length as usize)
}

// ── GIF & BMP ────────────────────────────────────────────────────────────────

fn parse_gif<R: Read + Seek>(
    r: &mut BoundedReader<R>,
) -> io::Result<Option<ExtractedPhotoMetadata>> {
    let Some(hdr) = r.read_at_bounded(0, 10)? else {
        return Ok(None);
    };
    let w = u32::from(u16::from_le_bytes([hdr[6], hdr[7]]));
    let h = u32::from(u16::from_le_bytes([hdr[8], hdr[9]]));
    if w == 0 || h == 0 {
        return Ok(None);
    }
    Ok(Some(ExtractedPhotoMetadata {
        format: Some(StillFormat::Gif),
        width: Some(w),
        height: Some(h),
        ..ExtractedPhotoMetadata::default()
    }))
}

fn parse_bmp<R: Read + Seek>(
    r: &mut BoundedReader<R>,
) -> io::Result<Option<ExtractedPhotoMetadata>> {
    let Some(hdr) = r.read_at_bounded(0, 26)? else {
        return Ok(None);
    };
    let dib_size = u32::from_le_bytes([hdr[14], hdr[15], hdr[16], hdr[17]]);
    let (w, h) = if dib_size == 12 {
        (
            u32::from(u16::from_le_bytes([hdr[18], hdr[19]])),
            u32::from(u16::from_le_bytes([hdr[20], hdr[21]])),
        )
    } else if dib_size >= 40 {
        let w = i32::from_le_bytes([hdr[18], hdr[19], hdr[20], hdr[21]]);
        let h = i32::from_le_bytes([hdr[22], hdr[23], hdr[24], hdr[25]]);
        if w <= 0 || h == 0 {
            return Ok(None);
        }
        (w as u32, h.unsigned_abs())
    } else {
        return Ok(None);
    };
    if w == 0 || h == 0 {
        return Ok(None);
    }
    Ok(Some(ExtractedPhotoMetadata {
        format: Some(StillFormat::Bmp),
        width: Some(w),
        height: Some(h),
        ..ExtractedPhotoMetadata::default()
    }))
}

// ── In-memory TIFF/EXIF IFD parser (bounded & cycle-safe) ────────────────────

struct TiffEntry {
    tag: u16,
    kind: u16,
    count: u32,
    value: Vec<u8>,
}

impl TiffEntry {
    fn as_u16(&self, little: bool) -> Option<u16> {
        if self.value.len() < 2 {
            return None;
        }
        Some(read_u16_endian(&self.value[0..2], little))
    }

    fn as_u32(&self, little: bool) -> Option<u32> {
        match self.kind {
            3 => self.as_u16(little).map(u32::from),
            4 if self.value.len() >= 4 => Some(read_u32_endian(&self.value[0..4], little)),
            _ => None,
        }
    }

    fn as_trimmed_string(&self) -> Option<String> {
        let raw = self.value.split(|b| *b == 0).next()?;
        let s = std::str::from_utf8(raw).ok()?.trim();
        if s.is_empty() {
            None
        } else {
            Some(s.to_owned())
        }
    }

    fn as_rationals(&self, little: bool) -> Vec<f64> {
        let mut out = Vec::new();
        let n = (self.count as usize).min(self.value.len() / 8);
        for i in 0..n {
            let base = i * 8;
            if self.kind == 5 {
                let num = read_u32_endian(&self.value[base..base + 4], little);
                let den = read_u32_endian(&self.value[base + 4..base + 8], little);
                if den != 0 {
                    out.push(f64::from(num) / f64::from(den));
                }
            } else if self.kind == 10 {
                let num = read_u32_endian(&self.value[base..base + 4], little) as i32;
                let den = read_u32_endian(&self.value[base + 4..base + 8], little) as i32;
                if den != 0 {
                    out.push(f64::from(num) / f64::from(den));
                }
            }
        }
        out
    }

    fn as_user_comment_text(&self) -> Option<String> {
        if self.value.len() >= 8 && self.value.starts_with(b"ASCII\0\0\0") {
            let s = std::str::from_utf8(&self.value[8..])
                .ok()?
                .trim_matches('\0')
                .trim();
            return (!s.is_empty()).then(|| s.to_owned());
        }
        self.as_trimmed_string()
    }
}

fn read_u16_endian(b: &[u8], little: bool) -> u16 {
    if little {
        u16::from_le_bytes([b[0], b[1]])
    } else {
        u16::from_be_bytes([b[0], b[1]])
    }
}

fn read_u32_endian(b: &[u8], little: bool) -> u32 {
    if little {
        u32::from_le_bytes([b[0], b[1], b[2], b[3]])
    } else {
        u32::from_be_bytes([b[0], b[1], b[2], b[3]])
    }
}

fn tiff_type_size(kind: u16) -> Option<usize> {
    match kind {
        1 | 2 | 6 | 7 => Some(1),
        3 | 8 => Some(2),
        4 | 9 | 11 | 13 => Some(4),
        5 | 10 | 12 => Some(8),
        _ => None,
    }
}

fn parse_blob_ifd(
    blob: &[u8],
    offset: usize,
    little: bool,
    depth: u8,
    visited: &mut HashSet<usize>,
) -> Option<Vec<TiffEntry>> {
    if depth >= MAX_EXIF_DEPTH || offset + 2 > blob.len() || !visited.insert(offset) {
        return None;
    }
    let count = usize::from(read_u16_endian(&blob[offset..offset + 2], little));
    if count == 0 || count > MAX_EXIF_ENTRIES {
        return None;
    }
    let end = offset.checked_add(2)?.checked_add(count.checked_mul(12)?)?;
    if end > blob.len() {
        return None;
    }
    let mut entries = Vec::with_capacity(count);
    for idx in 0..count {
        let base = offset + 2 + idx * 12;
        let tag = read_u16_endian(&blob[base..base + 2], little);
        let kind = read_u16_endian(&blob[base + 2..base + 4], little);
        let cnt = read_u32_endian(&blob[base + 4..base + 8], little);
        let Some(unit) = tiff_type_size(kind) else {
            continue;
        };
        let Some(byte_len) = (cnt as usize).checked_mul(unit) else {
            continue;
        };
        if byte_len > MAX_IFD_VALUE_BYTES {
            continue;
        }
        let value = if byte_len <= 4 {
            blob[base + 8..base + 8 + byte_len].to_vec()
        } else {
            let val_off = read_u32_endian(&blob[base + 8..base + 12], little) as usize;
            let Some(slice) = blob.get(val_off..val_off.checked_add(byte_len)?) else {
                continue;
            };
            slice.to_vec()
        };
        entries.push(TiffEntry {
            tag,
            kind,
            count: cnt,
            value,
        });
    }
    Some(entries)
}

fn apply_tiff_exif_blob(meta: &mut ExtractedPhotoMetadata, blob: &[u8]) {
    if blob.len() < 8 {
        return;
    }
    let little = match &blob[0..4] {
        b"II*\0" => true,
        b"MM\0*" => false,
        _ => return,
    };
    let ifd0_off = read_u32_endian(&blob[4..8], little) as usize;
    let mut visited = HashSet::new();
    let Some(ifd0) = parse_blob_ifd(blob, ifd0_off, little, 0, &mut visited) else {
        return;
    };
    let mut exif_ifd_off = None;
    let mut gps_ifd_off = None;
    for entry in &ifd0 {
        match entry.tag {
            271 => meta.camera_make = entry.as_trimmed_string(),
            272 => meta.camera_model = entry.as_trimmed_string(),
            274 => meta.orientation = entry.as_u16(little),
            34_665 => exif_ifd_off = entry.as_u32(little).map(|v| v as usize),
            34_853 => gps_ifd_off = entry.as_u32(little).map(|v| v as usize),
            _ => {}
        }
    }
    if let Some(off) = exif_ifd_off
        && let Some(exif_ifd) = parse_blob_ifd(blob, off, little, 1, &mut visited)
    {
        apply_exif_ifd_entries(meta, &exif_ifd, little);
    }
    if let Some(off) = gps_ifd_off
        && let Some(gps_ifd) = parse_blob_ifd(blob, off, little, 1, &mut visited)
    {
        apply_gps_ifd_entries(meta, &gps_ifd, little);
    }
}

fn apply_exif_ifd_entries(meta: &mut ExtractedPhotoMetadata, entries: &[TiffEntry], _little: bool) {
    let mut dt_original: Option<String> = None;
    let mut dt_digitized: Option<String> = None;
    let mut off_original: Option<String> = None;
    let mut off_digitized: Option<String> = None;
    let mut user_comment: Option<String> = None;

    for entry in entries {
        match entry.tag {
            36_867 => dt_original = entry.as_trimmed_string(),
            36_868 => dt_digitized = entry.as_trimmed_string(),
            36_881 => off_original = entry.as_trimmed_string(),
            36_882 => off_digitized = entry.as_trimmed_string(),
            37_510 => user_comment = entry.as_user_comment_text(),
            _ => {}
        }
    }

    // Precedence per CIPA DC-010: DateTimeOriginal > DateTimeDigitized (never IFD0 DateTime).
    let chosen = dt_original
        .as_deref()
        .map(|dt| parse_exif_capture_time(dt, off_original.as_deref()))
        .filter(|e| !matches!(e, CaptureTimeEvidence::Missing))
        .or_else(|| {
            dt_digitized
                .as_deref()
                .map(|dt| parse_exif_capture_time(dt, off_digitized.as_deref()))
                .filter(|e| !matches!(e, CaptureTimeEvidence::Missing))
        });
    if let Some(evidence) = chosen {
        meta.capture_time = evidence;
    }

    if user_comment.as_deref() == Some("Screenshot")
        && meta.camera_make.is_none()
        && meta.camera_model.is_none()
    {
        meta.has_screenshot_mark = true;
    }
}

fn apply_gps_ifd_entries(meta: &mut ExtractedPhotoMetadata, entries: &[TiffEntry], little: bool) {
    let mut lat_ref: Option<String> = None;
    let mut lat_dms: Option<Vec<f64>> = None;
    let mut lon_ref: Option<String> = None;
    let mut lon_dms: Option<Vec<f64>> = None;
    let mut alt_ref: Option<u8> = None;
    let mut alt_val: Option<f64> = None;
    let mut h_acc: Option<f64> = None;

    for entry in entries {
        match entry.tag {
            1 => lat_ref = entry.as_trimmed_string(),
            2 => lat_dms = Some(entry.as_rationals(little)),
            3 => lon_ref = entry.as_trimmed_string(),
            4 => lon_dms = Some(entry.as_rationals(little)),
            5 => alt_ref = entry.value.first().copied(),
            6 => alt_val = entry.as_rationals(little).into_iter().next(),
            31 => h_acc = entry.as_rationals(little).into_iter().next(),
            _ => {}
        }
    }

    let (Some(lat_parts), Some(lon_parts)) = (lat_dms, lon_dms) else {
        return;
    };
    if lat_parts.len() < 3 || lon_parts.len() < 3 {
        return;
    }
    let mut lat = lat_parts[0] + lat_parts[1] / 60.0 + lat_parts[2] / 3600.0;
    let mut lon = lon_parts[0] + lon_parts[1] / 60.0 + lon_parts[2] / 3600.0;
    if lat_ref
        .as_deref()
        .is_some_and(|r| r.eq_ignore_ascii_case("S"))
    {
        lat = -lat;
    }
    if lon_ref
        .as_deref()
        .is_some_and(|r| r.eq_ignore_ascii_case("W"))
    {
        lon = -lon;
    }
    if !lat.is_finite()
        || !lon.is_finite()
        || !(-90.0..=90.0).contains(&lat)
        || !(-180.0..=180.0).contains(&lon)
    {
        return;
    }
    let altitude = alt_val
        .filter(|a| a.is_finite())
        .map(|a| if alt_ref == Some(1) { -a.abs() } else { a });
    let horizontal_accuracy_m = h_acc.filter(|a| a.is_finite() && *a >= 0.0);
    meta.location = Some(CandidateLocation {
        latitude: lat,
        longitude: lon,
        altitude,
        horizontal_accuracy_m,
    });
}

// ── Pure-Rust bounded XMP parser ─────────────────────────────────────────────

/// Parse an embedded or sidecar XMP packet into rating, label, caption,
/// keywords, capture time, and screenshot marker without external XML crates.
#[must_use]
pub fn parse_xmp_bytes(bytes: &[u8], time_provenance: CaptureTimeProvenance) -> ParsedXmp {
    let mut out = ParsedXmp::default();
    let bounded = &bytes[..bytes.len().min(MAX_SIDECAR_BYTES as usize)];
    let Ok(text) = std::str::from_utf8(bounded) else {
        return out;
    };

    if let Some(raw_rating) =
        xmp_attr(text, "xmp:Rating").or_else(|| xmp_simple_elem(text, "xmp:Rating"))
        && let Ok(val) = raw_rating.trim().parse::<f64>()
        && val.is_finite()
    {
        out.rating = Some(val);
    }

    if let Some(raw_label) =
        xmp_attr(text, "xmp:Label").or_else(|| xmp_simple_elem(text, "xmp:Label"))
    {
        let unescaped = xml_unescape(raw_label.trim());
        if !unescaped.is_empty() {
            out.label = Some(unescaped);
        }
    }

    if let Some(cap) = xmp_list_items(text, "dc:description")
        .into_iter()
        .next()
        .or_else(|| xmp_attr(text, "dc:description"))
        .or_else(|| xmp_simple_elem(text, "dc:description"))
    {
        let unescaped = xml_unescape(cap.trim());
        if !unescaped.is_empty() {
            out.caption = Some(unescaped);
        }
    }

    let mut seen_kw = BTreeSet::new();
    for item in xmp_list_items(text, "dc:subject") {
        let unescaped = xml_unescape(item.trim());
        if !unescaped.is_empty() && seen_kw.insert(unescaped.clone()) {
            out.keywords.push(unescaped);
        }
    }

    for tag in [
        "exif:DateTimeOriginal",
        "photoshop:DateCreated",
        "xmp:CreateDate",
    ] {
        if let Some(raw_dt) = xmp_attr(text, tag).or_else(|| xmp_simple_elem(text, tag)) {
            let unescaped = xml_unescape(raw_dt.trim());
            let parsed = parse_xmp_capture_time(&unescaped, time_provenance);
            if !matches!(parsed, CaptureTimeEvidence::Missing) {
                out.capture_time = parsed;
                break;
            }
        }
    }

    let user_comment = xmp_list_items(text, "exif:UserComment")
        .into_iter()
        .next()
        .or_else(|| xmp_attr(text, "exif:UserComment"))
        .or_else(|| xmp_simple_elem(text, "exif:UserComment"));
    if let Some(uc) = user_comment
        && xml_unescape(uc.trim()) == "Screenshot"
    {
        out.user_comment_screenshot = true;
    }

    out
}

fn xmp_attr(xml: &str, name: &str) -> Option<String> {
    let mut search = 0usize;
    while let Some(rel) = xml[search..].find(name) {
        let pos = search + rel;
        search = pos + name.len();
        if pos > 0 {
            let prev = xml.as_bytes()[pos - 1];
            if !prev.is_ascii_whitespace() {
                continue;
            }
        }
        let after = xml[search..].trim_start();
        let Some(after_eq) = after.strip_prefix('=') else {
            continue;
        };
        let after_eq = after_eq.trim_start();
        let quote = after_eq.as_bytes().first().copied()?;
        if quote != b'"' && quote != b'\'' {
            continue;
        }
        let rest = &after_eq[1..];
        let end = rest.find(quote as char)?;
        return Some(rest[..end].to_owned());
    }
    None
}

fn xmp_simple_elem(xml: &str, tag: &str) -> Option<String> {
    let open = format!("<{tag}");
    let close = format!("</{tag}>");
    let start = xml.find(&open)?;
    let after_open = &xml[start + open.len()..];
    let gt = after_open.find('>')?;
    if gt > 0 && after_open.as_bytes()[gt - 1] == b'/' {
        return None;
    }
    let inner = &after_open[gt + 1..];
    let end = inner.find(&close)?;
    let body = &inner[..end];
    if body.contains('<') {
        return None;
    }
    Some(body.to_owned())
}

fn xmp_list_items(xml: &str, container_tag: &str) -> Vec<String> {
    let open = format!("<{container_tag}");
    let close = format!("</{container_tag}>");
    let Some(start) = xml.find(&open) else {
        return Vec::new();
    };
    let after_open = &xml[start + open.len()..];
    let Some(gt) = after_open.find('>') else {
        return Vec::new();
    };
    if gt > 0 && after_open.as_bytes()[gt - 1] == b'/' {
        return Vec::new();
    }
    let body = &after_open[gt + 1..];
    let Some(end) = body.find(&close) else {
        return Vec::new();
    };
    let section = &body[..end];
    let mut items = Vec::new();
    let mut cursor = 0usize;
    while let Some(li_rel) = section[cursor..].find("<rdf:li") {
        let li_pos = cursor + li_rel + "<rdf:li".len();
        let Some(li_gt) = section[li_pos..].find('>') else {
            break;
        };
        let content_start = li_pos + li_gt + 1;
        let Some(li_end_rel) = section[content_start..].find("</rdf:li>") else {
            break;
        };
        let text = &section[content_start..content_start + li_end_rel];
        if !text.contains('<') {
            items.push(text.to_owned());
        }
        cursor = content_start + li_end_rel + "</rdf:li>".len();
        if items.len() >= 256 {
            break;
        }
    }
    items
}

fn xml_unescape(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut chars = input;
    while let Some(amp) = chars.find('&') {
        out.push_str(&chars[..amp]);
        let rest = &chars[amp + 1..];
        let Some(semi) = rest.find(';') else {
            out.push_str(&chars[amp..]);
            return out;
        };
        let entity = &rest[..semi];
        match entity {
            "amp" => out.push('&'),
            "lt" => out.push('<'),
            "gt" => out.push('>'),
            "quot" => out.push('"'),
            "apos" => out.push('\''),
            num if num.starts_with("#x") || num.starts_with("#X") => {
                if let Ok(cp) = u32::from_str_radix(&num[2..], 16)
                    && let Some(ch) = char::from_u32(cp)
                {
                    out.push(ch);
                }
            }
            num if num.starts_with('#') => {
                if let Ok(cp) = num[1..].parse::<u32>()
                    && let Some(ch) = char::from_u32(cp)
                {
                    out.push(ch);
                }
            }
            _ => {
                out.push('&');
                out.push_str(entity);
                out.push(';');
            }
        }
        chars = &rest[semi + 1..];
    }
    out.push_str(chars);
    out
}

// ── Strict Gregorian capture-time parsing (no host TZ guessing, no mtime) ───

fn is_leap_year(year: i32) -> bool {
    (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
}

fn days_in_month(year: i32, month: u32) -> u32 {
    match month {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        2 => {
            if is_leap_year(year) {
                29
            } else {
                28
            }
        }
        _ => 0,
    }
}

fn valid_ymd(year: i32, month: u32, day: u32) -> bool {
    (1..=9999).contains(&year)
        && (1..=12).contains(&month)
        && (1..=days_in_month(year, month)).contains(&day)
}

fn days_from_civil(year: i32, month: u32, day: u32) -> i64 {
    let y = i64::from(year) - i64::from(month <= 2);
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = (y - era * 400) as u64;
    let m = u64::from(month);
    let d = u64::from(day);
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe as i64 - 719_468
}

fn civil_from_days(z: i64) -> (i32, u32, u32) {
    let z = z + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
    let y = yoe as i64 + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = (y + i64::from(m <= 2)) as i32;
    (year, m as u32, d as u32)
}

fn format_utc_rfc3339(
    year: i32,
    month: u32,
    day: u32,
    hour: u32,
    min: u32,
    sec: u32,
    offset_seconds: i32,
) -> Option<String> {
    let days = days_from_civil(year, month, day);
    let local_secs = days
        .checked_mul(86_400)?
        .checked_add(i64::from(hour * 3600 + min * 60 + sec))?;
    let utc_secs = local_secs.checked_sub(i64::from(offset_seconds))?;
    let utc_days = utc_secs.div_euclid(86_400);
    let rem = utc_secs.rem_euclid(86_400) as u32;
    let (uy, um, ud) = civil_from_days(utc_days);
    if uy <= 0 || uy > 9999 {
        return None;
    }
    let uh = rem / 3600;
    let umin = (rem % 3600) / 60;
    let usec = rem % 60;
    Some(format!(
        "{uy:04}-{um:02}-{ud:02}T{uh:02}:{umin:02}:{usec:02}Z"
    ))
}

/// Format an epoch millisecond timestamp as UTC RFC 3339 (for diagnostic
/// `file_modified_at` only — never for `capture_time`).
#[must_use]
pub fn format_epoch_ms_rfc3339(epoch_ms: i64) -> String {
    let secs = epoch_ms.div_euclid(1_000);
    let days = secs.div_euclid(86_400);
    let rem = secs.rem_euclid(86_400) as u32;
    let (y, m, d) = civil_from_days(days);
    let h = rem / 3600;
    let min = (rem % 3600) / 60;
    let s = rem % 60;
    format!("{y:04}-{m:02}-{d:02}T{h:02}:{min:02}:{s:02}Z")
}

fn parse_offset_seconds(raw: &str) -> Option<i32> {
    let s = raw.trim();
    if !s.is_ascii() {
        return None;
    }
    if s.eq_ignore_ascii_case("z") {
        return Some(0);
    }
    let (sign, rest) = if let Some(r) = s.strip_prefix('+') {
        (1i32, r)
    } else {
        let r = s.strip_prefix('-')?;
        (-1i32, r)
    };
    let (hh_s, mm_s) = if let Some((h, m)) = rest.split_once(':') {
        (h, m)
    } else if rest.len() == 4 {
        (&rest[..2], &rest[2..])
    } else {
        return None;
    };
    if hh_s.len() != 2 || mm_s.len() != 2 {
        return None;
    }
    let hh: i32 = hh_s.parse().ok()?;
    let mm: i32 = mm_s.parse().ok()?;
    if hh > 18 || mm > 59 || (hh == 18 && mm > 0) {
        return None;
    }
    Some(sign * (hh * 3600 + mm * 60))
}

/// Parse an EXIF `DateTimeOriginal` / `DateTimeDigitized` string (`YYYY:MM:DD HH:MM:SS`)
/// with an optional `OffsetTimeOriginal` / `OffsetTimeDigitized` string.
#[must_use]
pub fn parse_exif_capture_time(raw: &str, offset: Option<&str>) -> CaptureTimeEvidence {
    let s = raw.trim();
    if s.len() < 19 || !s.is_ascii() {
        return CaptureTimeEvidence::Missing;
    }
    let b = s.as_bytes();
    if !matches!(b[4], b':' | b'-')
        || !matches!(b[7], b':' | b'-')
        || !matches!(b[10], b' ' | b'T')
        || b[13] != b':'
        || b[16] != b':'
    {
        return CaptureTimeEvidence::Missing;
    }
    let (Ok(year), Ok(month), Ok(day), Ok(hour), Ok(min), Ok(sec)) = (
        s[0..4].parse::<i32>(),
        s[5..7].parse::<u32>(),
        s[8..10].parse::<u32>(),
        s[11..13].parse::<u32>(),
        s[14..16].parse::<u32>(),
        s[17..19].parse::<u32>(),
    ) else {
        return CaptureTimeEvidence::Missing;
    };
    if !valid_ymd(year, month, day) || hour > 23 || min > 59 || sec > 59 {
        return CaptureTimeEvidence::Missing;
    }
    if let Some(off_raw) = offset
        && let Some(off_s) = parse_offset_seconds(off_raw)
        && let Some(instant) = format_utc_rfc3339(year, month, day, hour, min, sec, off_s)
    {
        return CaptureTimeEvidence::ExactInstant {
            instant,
            recorded_offset_seconds: Some(off_s),
            precision: CaptureTimePrecision::Second,
            provenance: CaptureTimeProvenance::EmbeddedExif,
        };
    }
    CaptureTimeEvidence::LocalWallTime {
        local: format!("{year:04}-{month:02}-{day:02}T{hour:02}:{min:02}:{sec:02}"),
        precision: CaptureTimePrecision::Second,
        provenance: CaptureTimeProvenance::EmbeddedExif,
    }
}

/// Parse an ISO-8601 XMP timestamp (`YYYY-MM-DD`, `YYYY-MM-DDTHH:MM[offset]`,
/// `YYYY-MM-DDTHH:MM:SS[.frac][offset]`), preserving recorded precision and
/// timezone certainty.
#[must_use]
pub fn parse_xmp_capture_time(raw: &str, provenance: CaptureTimeProvenance) -> CaptureTimeEvidence {
    let s = raw.trim();
    if s.len() < 10 || !s.is_ascii() {
        return CaptureTimeEvidence::Missing;
    }
    let b = s.as_bytes();
    if !matches!(b[4], b'-' | b':') || !matches!(b[7], b'-' | b':') {
        return CaptureTimeEvidence::Missing;
    }
    let (Ok(year), Ok(month), Ok(day)) = (
        s[0..4].parse::<i32>(),
        s[5..7].parse::<u32>(),
        s[8..10].parse::<u32>(),
    ) else {
        return CaptureTimeEvidence::Missing;
    };
    if !valid_ymd(year, month, day) {
        return CaptureTimeEvidence::Missing;
    }
    if s.len() == 10 {
        return CaptureTimeEvidence::LocalWallTime {
            local: format!("{year:04}-{month:02}-{day:02}"),
            precision: CaptureTimePrecision::Day,
            provenance,
        };
    }
    if !matches!(b[10], b'T' | b't' | b' ') || s.len() < 16 || b[13] != b':' {
        return CaptureTimeEvidence::Missing;
    }
    let (Ok(hour), Ok(min)) = (s[11..13].parse::<u32>(), s[14..16].parse::<u32>()) else {
        return CaptureTimeEvidence::Missing;
    };
    if hour > 23 || min > 59 {
        return CaptureTimeEvidence::Missing;
    }
    let mut rest = &s[16..];
    let (sec, precision) = if let Some(after_colon) = rest.strip_prefix(':') {
        if after_colon.len() < 2 {
            return CaptureTimeEvidence::Missing;
        }
        let Ok(sec) = after_colon[0..2].parse::<u32>() else {
            return CaptureTimeEvidence::Missing;
        };
        if sec > 59 {
            return CaptureTimeEvidence::Missing;
        }
        rest = &after_colon[2..];
        // Skip optional fractional seconds `.123456`.
        if let Some(after_dot) = rest.strip_prefix('.') {
            let digits = after_dot.bytes().take_while(u8::is_ascii_digit).count();
            if digits == 0 {
                return CaptureTimeEvidence::Missing;
            }
            rest = &after_dot[digits..];
        }
        (sec, CaptureTimePrecision::Second)
    } else {
        (0u32, CaptureTimePrecision::Minute)
    };

    if rest.is_empty() {
        let local = match precision {
            CaptureTimePrecision::Minute => {
                format!("{year:04}-{month:02}-{day:02}T{hour:02}:{min:02}")
            }
            _ => format!("{year:04}-{month:02}-{day:02}T{hour:02}:{min:02}:{sec:02}"),
        };
        return CaptureTimeEvidence::LocalWallTime {
            local,
            precision,
            provenance,
        };
    }

    let Some(off_s) = parse_offset_seconds(rest) else {
        return CaptureTimeEvidence::Missing;
    };
    let Some(instant) = format_utc_rfc3339(year, month, day, hour, min, sec, off_s) else {
        return CaptureTimeEvidence::Missing;
    };
    CaptureTimeEvidence::ExactInstant {
        instant,
        recorded_offset_seconds: Some(off_s),
        precision,
        provenance,
    }
}

// ── JPEG metadata-stripping utility (shared by Linux & Windows previewers) ───

/// Whether a JPEG byte slice contains any EXIF/XMP (APP1), ICC (APP2), IPTC
/// (APP13), or comment (COM) metadata segments before SOS.
#[must_use]
pub fn jpeg_has_metadata_segments(jpeg: &[u8]) -> bool {
    if !jpeg.starts_with(&[0xff, 0xd8]) {
        return false;
    }
    let mut at = 2usize;
    while at + 1 < jpeg.len() {
        if jpeg[at] != 0xff {
            return false;
        }
        while at < jpeg.len() && jpeg[at] == 0xff {
            at += 1;
        }
        if at >= jpeg.len() {
            return false;
        }
        let marker = jpeg[at];
        at += 1;
        if marker == 0xda || marker == 0xd9 {
            return false;
        }
        if (0xd0..=0xd7).contains(&marker) || marker == 0x01 {
            continue;
        }
        let Some(len_b) = jpeg.get(at..at + 2) else {
            return false;
        };
        let seg_len = usize::from(u16::from_be_bytes([len_b[0], len_b[1]]));
        if seg_len < 2 || at + seg_len > jpeg.len() {
            return false;
        }
        if matches!(marker, 0xe1..=0xef | 0xfe) {
            return true;
        }
        at += seg_len;
    }
    false
}

/// Remove all APP1..APP15 (EXIF, XMP, ICC, IPTC, etc.) and COM comment segments
/// from a JPEG byte stream, retaining SOI, APP0 (JFIF), quantization/Huffman
/// tables, frame headers, and compressed scan data verbatim.
#[must_use]
pub fn strip_jpeg_metadata(jpeg: &[u8]) -> Option<Vec<u8>> {
    if !jpeg.starts_with(&[0xff, 0xd8]) {
        return None;
    }
    let mut out = Vec::with_capacity(jpeg.len());
    out.extend_from_slice(&[0xff, 0xd8]);
    let mut at = 2usize;
    while at + 1 < jpeg.len() {
        if jpeg[at] != 0xff {
            return None;
        }
        while at < jpeg.len() && jpeg[at] == 0xff {
            at += 1;
        }
        if at >= jpeg.len() {
            return None;
        }
        let marker = jpeg[at];
        at += 1;
        if marker == 0xda {
            out.push(0xff);
            out.push(marker);
            out.extend_from_slice(&jpeg[at..]);
            return Some(out);
        }
        if marker == 0xd9 {
            out.push(0xff);
            out.push(0xd9);
            return Some(out);
        }
        if (0xd0..=0xd7).contains(&marker) || marker == 0x01 {
            out.push(0xff);
            out.push(marker);
            continue;
        }
        let len_b = jpeg.get(at..at + 2)?;
        let seg_len = usize::from(u16::from_be_bytes([len_b[0], len_b[1]]));
        if seg_len < 2 || at + seg_len > jpeg.len() {
            return None;
        }
        if !matches!(marker, 0xe1..=0xef | 0xfe) {
            out.push(0xff);
            out.push(marker);
            out.extend_from_slice(&jpeg[at..at + seg_len]);
        }
        at += seg_len;
    }
    None
}

fn contains_bytes(haystack: &[u8], needle: &[u8]) -> bool {
    !needle.is_empty() && haystack.windows(needle.len()).any(|w| w == needle)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    fn build_minimal_exif(
        make: Option<&str>,
        model: Option<&str>,
        orientation: Option<u16>,
        dt_orig: Option<&str>,
        off_orig: Option<&str>,
        gps: Option<(f64, f64)>,
        ifd0_dt_only: Option<&str>,
    ) -> Vec<u8> {
        let mut buf = Vec::new();
        buf.extend_from_slice(b"MM\0*");
        buf.extend_from_slice(&8u32.to_be_bytes());

        // Build IFD0 entries.
        let mut ifd0_entries: Vec<(u16, u16, u32, Vec<u8>)> = Vec::new();
        let add_ascii = |list: &mut Vec<(u16, u16, u32, Vec<u8>)>, tag: u16, s: &str| {
            let mut bytes = s.as_bytes().to_vec();
            bytes.push(0);
            list.push((tag, 2, bytes.len() as u32, bytes));
        };
        if let Some(m) = make {
            add_ascii(&mut ifd0_entries, 271, m);
        }
        if let Some(m) = model {
            add_ascii(&mut ifd0_entries, 272, m);
        }
        if let Some(o) = orientation {
            ifd0_entries.push((274, 3, 1, o.to_be_bytes().to_vec()));
        }
        if let Some(dt) = ifd0_dt_only {
            add_ascii(&mut ifd0_entries, 306, dt);
        }

        let mut exif_entries: Vec<(u16, u16, u32, Vec<u8>)> = Vec::new();
        if let Some(dt) = dt_orig {
            add_ascii(&mut exif_entries, 36_867, dt);
        }
        if let Some(off) = off_orig {
            add_ascii(&mut exif_entries, 36_881, off);
        }

        let mut gps_entries: Vec<(u16, u16, u32, Vec<u8>)> = Vec::new();
        if let Some((lat, lon)) = gps {
            let lat_ref = if lat < 0.0 { "S" } else { "N" };
            let lon_ref = if lon < 0.0 { "W" } else { "E" };
            add_ascii(&mut gps_entries, 1, lat_ref);
            let encode_dms = |deg_f: f64| -> Vec<u8> {
                let a = deg_f.abs();
                let d = a.floor() as u32;
                let m_rem = (a - f64::from(d)) * 60.0;
                let m = m_rem.floor() as u32;
                let s_100 = ((m_rem - f64::from(m)) * 60.0 * 100.0).round() as u32;
                let mut v = Vec::new();
                v.extend_from_slice(&d.to_be_bytes());
                v.extend_from_slice(&1u32.to_be_bytes());
                v.extend_from_slice(&m.to_be_bytes());
                v.extend_from_slice(&1u32.to_be_bytes());
                v.extend_from_slice(&s_100.to_be_bytes());
                v.extend_from_slice(&100u32.to_be_bytes());
                v
            };
            gps_entries.push((2, 5, 3, encode_dms(lat)));
            add_ascii(&mut gps_entries, 3, lon_ref);
            gps_entries.push((4, 5, 3, encode_dms(lon)));
        }

        let has_exif = !exif_entries.is_empty();
        let has_gps = !gps_entries.is_empty();
        let ifd0_count = ifd0_entries.len() + usize::from(has_exif) + usize::from(has_gps);
        let ifd0_size = 2 + ifd0_count * 12 + 4;
        let mut data_cursor = 8 + ifd0_size;

        let mut extra = Vec::new();
        let write_ifd = |entries: &[(u16, u16, u32, Vec<u8>)],
                         table_start: usize,
                         extra_start: usize|
         -> (Vec<u8>, Vec<u8>) {
            let mut tbl = Vec::new();
            let mut dat = Vec::new();
            tbl.extend_from_slice(&(entries.len() as u16).to_be_bytes());
            for (tag, kind, count, val) in entries {
                tbl.extend_from_slice(&tag.to_be_bytes());
                tbl.extend_from_slice(&kind.to_be_bytes());
                tbl.extend_from_slice(&count.to_be_bytes());
                if val.len() <= 4 {
                    tbl.extend_from_slice(val);
                    tbl.resize(tbl.len() + (4 - val.len()), 0);
                } else {
                    let off = (extra_start + dat.len()) as u32;
                    tbl.extend_from_slice(&off.to_be_bytes());
                    dat.extend_from_slice(val);
                }
            }
            tbl.extend_from_slice(&0u32.to_be_bytes());
            let _ = table_start;
            (tbl, dat)
        };

        // Reserve space for IFD0 extra values first.
        let mut ifd0_extra_len = 0usize;
        for (_, _, _, v) in &ifd0_entries {
            if v.len() > 4 {
                ifd0_extra_len += v.len();
            }
        }
        let exif_ifd_off = data_cursor + ifd0_extra_len;
        let (exif_tbl, exif_dat) = if has_exif {
            let tbl_size = 2 + exif_entries.len() * 12 + 4;
            write_ifd(&exif_entries, exif_ifd_off, exif_ifd_off + tbl_size)
        } else {
            (Vec::new(), Vec::new())
        };
        let gps_ifd_off = exif_ifd_off + exif_tbl.len() + exif_dat.len();
        let (gps_tbl, gps_dat) = if has_gps {
            let tbl_size = 2 + gps_entries.len() * 12 + 4;
            write_ifd(&gps_entries, gps_ifd_off, gps_ifd_off + tbl_size)
        } else {
            (Vec::new(), Vec::new())
        };

        if has_exif {
            ifd0_entries.push((34_665, 4, 1, (exif_ifd_off as u32).to_be_bytes().to_vec()));
        }
        if has_gps {
            ifd0_entries.push((34_853, 4, 1, (gps_ifd_off as u32).to_be_bytes().to_vec()));
        }
        let (ifd0_tbl, ifd0_dat) = write_ifd(&ifd0_entries, 8, data_cursor);
        data_cursor += ifd0_dat.len();
        assert_eq!(data_cursor, exif_ifd_off);
        extra.extend_from_slice(&ifd0_dat);
        extra.extend_from_slice(&exif_tbl);
        extra.extend_from_slice(&exif_dat);
        extra.extend_from_slice(&gps_tbl);
        extra.extend_from_slice(&gps_dat);
        buf.extend_from_slice(&ifd0_tbl);
        buf.extend_from_slice(&extra);
        buf
    }

    fn build_synthetic_jpeg(
        w: u16,
        h: u16,
        exif: Option<&[u8]>,
        xmp: Option<&[u8]>,
        padding_bytes: usize,
    ) -> Vec<u8> {
        let mut out = vec![0xff, 0xd8];
        if let Some(e) = exif {
            let seg_len = (2 + 6 + e.len()) as u16;
            out.extend_from_slice(&[0xff, 0xe1]);
            out.extend_from_slice(&seg_len.to_be_bytes());
            out.extend_from_slice(b"Exif\0\0");
            out.extend_from_slice(e);
        }
        if let Some(x) = xmp {
            let prefix = b"http://ns.adobe.com/xap/1.0/\0";
            let seg_len = (2 + prefix.len() + x.len()) as u16;
            out.extend_from_slice(&[0xff, 0xe1]);
            out.extend_from_slice(&seg_len.to_be_bytes());
            out.extend_from_slice(prefix);
            out.extend_from_slice(x);
        }
        // SOF0
        out.extend_from_slice(&[0xff, 0xc0, 0x00, 0x0b, 0x08]);
        out.extend_from_slice(&h.to_be_bytes());
        out.extend_from_slice(&w.to_be_bytes());
        out.extend_from_slice(&[0x01, 0x01, 0x11, 0x00]);
        // SOS + fake pixel payload + EOI
        out.extend_from_slice(&[0xff, 0xda, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3f, 0x00]);
        out.resize(out.len() + padding_bytes, 0x42);
        out.extend_from_slice(&[0xff, 0xd9]);
        out
    }

    fn png_chunk(kind: &[u8; 4], data: &[u8]) -> Vec<u8> {
        let mut out = Vec::with_capacity(data.len() + 12);
        out.extend_from_slice(&(data.len() as u32).to_be_bytes());
        out.extend_from_slice(kind);
        out.extend_from_slice(data);
        out.extend_from_slice(&0u32.to_be_bytes());
        out
    }

    #[test]
    fn jpeg_exif_xmp_orientation_and_bounded_read_skip_pixel_payload() {
        let exif = build_minimal_exif(
            Some("Fujifilm"),
            Some("X-T5"),
            Some(6),
            Some("2026:07:14 09:30:15"),
            Some("-06:00"),
            Some((39.7392, -104.9903)),
            None,
        );
        let xmp = br#"<x:xmpmeta><rdf:RDF><rdf:Description xmp:Rating="4" xmp:Label="Green"><dc:description><rdf:Alt><rdf:li>Mountain &amp; Lake</rdf:li></rdf:Alt></dc:description><dc:subject><rdf:Bag><rdf:li>hiking</rdf:li><rdf:li>colorado</rdf:li></rdf:Bag></dc:subject></rdf:Description></rdf:RDF></x:xmpmeta>"#;
        let jpeg = build_synthetic_jpeg(4000, 3000, Some(&exif), Some(xmp), 4 * 1024 * 1024);

        let meta = inspect_still_header(Cursor::new(&jpeg))
            .unwrap()
            .expect("valid jpeg");
        assert_eq!(meta.format, Some(StillFormat::Jpeg));
        // Orientation 6 swaps 4000x3000 -> upright 3000x4000.
        assert_eq!(meta.width, Some(3000));
        assert_eq!(meta.height, Some(4000));
        assert_eq!(meta.camera_make.as_deref(), Some("Fujifilm"));
        assert_eq!(meta.camera_model.as_deref(), Some("X-T5"));
        assert_eq!(
            meta.capture_time,
            CaptureTimeEvidence::ExactInstant {
                instant: "2026-07-14T15:30:15Z".to_owned(),
                recorded_offset_seconds: Some(-21_600),
                precision: CaptureTimePrecision::Second,
                provenance: CaptureTimeProvenance::EmbeddedExif,
            }
        );
        let loc = meta.location.as_ref().expect("gps parsed");
        assert!((loc.latitude - 39.7392).abs() < 0.001);
        assert!((loc.longitude - (-104.9903)).abs() < 0.001);
        assert_eq!(
            meta.rating,
            Some(RatedValue {
                value: 4.0,
                provenance: MetadataProvenance::EmbeddedXmp
            })
        );
        assert_eq!(
            meta.caption,
            Some(TextFieldWithProvenance {
                value: "Mountain & Lake".to_owned(),
                provenance: MetadataProvenance::EmbeddedXmp
            })
        );
        assert_eq!(meta.keywords.len(), 2);
        // Must have skipped the 4 MiB pixel payload cleanly.
        assert!(meta.header_bytes_read < 4096);

        // Verify metadata stripping removes APP1 segments cleanly.
        assert!(jpeg_has_metadata_segments(&jpeg));
        let stripped = strip_jpeg_metadata(&jpeg).expect("stripped jpeg");
        assert!(!jpeg_has_metadata_segments(&stripped));
        let after = inspect_still_header(Cursor::new(&stripped))
            .unwrap()
            .expect("stripped jpeg still valid");
        assert_eq!(after.capture_time, CaptureTimeEvidence::Missing);
        assert!(after.location.is_none());
        assert!(after.rating.is_none());
    }

    #[test]
    fn malformed_exif_and_ifd0_datetime_degrade_to_missing_and_bare_local_stays_qualified() {
        // IFD0 DateTime (306) is file-save time, never capture time.
        let exif_ifd0_only = build_minimal_exif(
            None,
            None,
            None,
            None,
            None,
            None,
            Some("2026:07:14 09:30:15"),
        );
        let jpeg = build_synthetic_jpeg(800, 600, Some(&exif_ifd0_only), None, 64);
        let meta = inspect_still_header(Cursor::new(&jpeg)).unwrap().unwrap();
        assert_eq!(meta.capture_time, CaptureTimeEvidence::Missing);

        // Malformed EXIF dates degrade to Missing.
        for bad in [
            "0000:00:00 00:00:00",
            "2026:02:30 12:00:00",
            "2026:13:01 00:00:00",
        ] {
            assert_eq!(
                parse_exif_capture_time(bad, Some("+00:00")),
                CaptureTimeEvidence::Missing
            );
        }

        // Local EXIF time without offset stays LocalWallTime.
        assert_eq!(
            parse_exif_capture_time("2026:07:14 09:30:15", None),
            CaptureTimeEvidence::LocalWallTime {
                local: "2026-07-14T09:30:15".to_owned(),
                precision: CaptureTimePrecision::Second,
                provenance: CaptureTimeProvenance::EmbeddedExif,
            }
        );

        // Day and minute precision XMP timestamps preserved.
        assert_eq!(
            parse_xmp_capture_time("2026-07-14", CaptureTimeProvenance::Sidecar),
            CaptureTimeEvidence::LocalWallTime {
                local: "2026-07-14".to_owned(),
                precision: CaptureTimePrecision::Day,
                provenance: CaptureTimeProvenance::Sidecar,
            }
        );
        assert_eq!(
            parse_xmp_capture_time("2026-07-14T09:30", CaptureTimeProvenance::EmbeddedXmp),
            CaptureTimeEvidence::LocalWallTime {
                local: "2026-07-14T09:30".to_owned(),
                precision: CaptureTimePrecision::Minute,
                provenance: CaptureTimeProvenance::EmbeddedXmp,
            }
        );
    }

    #[test]
    fn png_and_heif_trailing_metadata_after_multi_mib_pixels_are_read_via_seek() {
        // Multi-MiB PNG with eXIf + iTXt placed AFTER a 3 MiB IDAT chunk.
        let mut png = vec![0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a];
        let mut ihdr = Vec::new();
        ihdr.extend_from_slice(&1200u32.to_be_bytes());
        ihdr.extend_from_slice(&800u32.to_be_bytes());
        ihdr.extend_from_slice(&[8, 2, 0, 0, 0]);
        png.extend_from_slice(&png_chunk(b"IHDR", &ihdr));
        png.extend_from_slice(&png_chunk(b"IDAT", &vec![0x55u8; 3 * 1024 * 1024]));
        let exif = build_minimal_exif(
            Some("Sony"),
            Some("A7IV"),
            None,
            Some("2026:05:01 10:00:00"),
            Some("+02:00"),
            None,
            None,
        );
        png.extend_from_slice(&png_chunk(b"eXIf", &exif));
        let mut itxt = b"XML:com.adobe.xmp\0\0\0\0\0".to_vec();
        itxt.extend_from_slice(br#"<x:xmpmeta><rdf:Description xmp:Rating="5"/></x:xmpmeta>"#);
        png.extend_from_slice(&png_chunk(b"iTXt", &itxt));
        png.extend_from_slice(&png_chunk(b"IEND", &[]));

        let meta = inspect_still_header(Cursor::new(&png))
            .unwrap()
            .expect("valid png");
        assert_eq!(meta.format, Some(StillFormat::Png));
        assert_eq!(meta.width, Some(1200));
        assert_eq!(meta.height, Some(800));
        assert_eq!(meta.camera_make.as_deref(), Some("Sony"));
        assert_eq!(meta.rating.as_ref().map(|r| r.value), Some(5.0));
        assert!(meta.header_bytes_read <= MAX_HEADER_READ_BYTES);
        assert!(meta.header_bytes_read < 4096);

        // Multi-MiB HEIF with `meta` box placed AFTER a 3 MiB `mdat` box.
        let box_bytes = |kind: &[u8; 4], payload: &[u8]| -> Vec<u8> {
            let mut b = Vec::with_capacity(8 + payload.len());
            b.extend_from_slice(&((8 + payload.len()) as u32).to_be_bytes());
            b.extend_from_slice(kind);
            b.extend_from_slice(payload);
            b
        };
        let mut heif = Vec::new();
        heif.extend_from_slice(&box_bytes(b"ftyp", b"heic\0\0\0\0mif1heic"));
        // Place an EXIF item right at the start of mdat payload, followed by 3 MiB of pixels.
        let exif_item_offset = (heif.len() + 8) as u32;
        let mut exif_item = Vec::new();
        exif_item.extend_from_slice(&0u32.to_be_bytes());
        exif_item.extend_from_slice(&exif);
        let exif_item_len = exif_item.len() as u32;
        let mut mdat_payload = exif_item;
        mdat_payload.resize(mdat_payload.len() + 3 * 1024 * 1024, 0xaa);
        heif.extend_from_slice(&box_bytes(b"mdat", &mdat_payload));

        // Build trailing meta -> iinf + iloc + iprp(ipco(ispe)).
        let mut infe_body = vec![2, 0, 0, 0];
        infe_body.extend_from_slice(&1u16.to_be_bytes());
        infe_body.extend_from_slice(&0u16.to_be_bytes());
        infe_body.extend_from_slice(b"Exif\0");
        let infe = box_bytes(b"infe", &infe_body);
        let mut iinf_body = vec![0, 0, 0, 0, 0, 1];
        iinf_body.extend_from_slice(&infe);
        let iinf = box_bytes(b"iinf", &iinf_body);

        let mut iloc_body = vec![0, 0, 0, 0, 0x44, 0x00, 0, 1];
        iloc_body.extend_from_slice(&1u16.to_be_bytes());
        iloc_body.extend_from_slice(&0u16.to_be_bytes());
        iloc_body.extend_from_slice(&1u16.to_be_bytes());
        iloc_body.extend_from_slice(&exif_item_offset.to_be_bytes());
        iloc_body.extend_from_slice(&exif_item_len.to_be_bytes());
        let iloc = box_bytes(b"iloc", &iloc_body);

        let mut ispe_body = vec![0, 0, 0, 0];
        ispe_body.extend_from_slice(&4032u32.to_be_bytes());
        ispe_body.extend_from_slice(&3024u32.to_be_bytes());
        let ipco = box_bytes(b"ipco", &box_bytes(b"ispe", &ispe_body));
        let iprp = box_bytes(b"iprp", &ipco);

        let mut meta_body = vec![0, 0, 0, 0];
        meta_body.extend_from_slice(&iinf);
        meta_body.extend_from_slice(&iloc);
        meta_body.extend_from_slice(&iprp);
        heif.extend_from_slice(&box_bytes(b"meta", &meta_body));

        let heif_meta = inspect_still_header(Cursor::new(&heif))
            .unwrap()
            .expect("valid heif");
        assert_eq!(heif_meta.format, Some(StillFormat::Heif));
        assert_eq!(heif_meta.width, Some(4032));
        assert_eq!(heif_meta.height, Some(3024));
        assert_eq!(heif_meta.camera_make.as_deref(), Some("Sony"));
        assert!(heif_meta.header_bytes_read < 4096);
    }

    #[test]
    fn adversarial_cyclic_tiff_zero_box_heif_and_corrupt_files_terminate_cleanly() {
        // Cyclic TIFF: IFD0 points its ExifIFD offset back to IFD0 (offset 8).
        let mut cyclic = Vec::new();
        cyclic.extend_from_slice(b"MM\0*");
        cyclic.extend_from_slice(&8u32.to_be_bytes());
        cyclic.extend_from_slice(&1u16.to_be_bytes());
        cyclic.extend_from_slice(&34_665u16.to_be_bytes());
        cyclic.extend_from_slice(&4u16.to_be_bytes());
        cyclic.extend_from_slice(&1u32.to_be_bytes());
        cyclic.extend_from_slice(&8u32.to_be_bytes());
        cyclic.extend_from_slice(&0u32.to_be_bytes());
        assert!(
            inspect_still_header(Cursor::new(&cyclic))
                .unwrap()
                .is_none()
        );

        // Zero-length malformed box inside HEIF.
        let bad_heif = b"\x00\x00\x00\x10ftypheic\0\0\0\0\x00\x00\x00\x04meta";
        assert!(
            inspect_still_header(Cursor::new(bad_heif))
                .unwrap()
                .is_none()
        );

        // Random garbage claiming .jpg.
        assert!(
            inspect_still_header(Cursor::new(b"not a real jpeg file at all"))
                .unwrap()
                .is_none()
        );
    }

    #[test]
    fn sidecar_pairing_distinguishes_unique_and_ambiguous_and_preserves_embedded() {
        let paths = [
            "solo/IMG_001.jpg",
            "solo/IMG_001.xmp",
            "pair/IMG_002.JPG",
            "pair/IMG_002.CR2",
            "pair/IMG_002.xmp",
            "explicit/IMG_003.JPG",
            "explicit/IMG_003.CR2",
            "explicit/IMG_003.JPG.xmp",
            "Library.photoslibrary/originals/A.jpg",
        ];
        let paired = pair_xmp_sidecars(&paths);
        assert_eq!(
            paired.get("solo/IMG_001.jpg"),
            Some(&SidecarMatch::Unique("solo/IMG_001.xmp".to_owned()))
        );
        assert_eq!(
            paired.get("pair/IMG_002.JPG"),
            Some(&SidecarMatch::Ambiguous)
        );
        assert_eq!(
            paired.get("explicit/IMG_003.JPG"),
            Some(&SidecarMatch::Unique("explicit/IMG_003.JPG.xmp".to_owned()))
        );
        assert!(!paired.contains_key("Library.photoslibrary/originals/A.jpg"));

        // Unique sidecar overrides embedded XMP rating with SidecarXmp provenance.
        let mut meta = ExtractedPhotoMetadata {
            rating: Some(RatedValue {
                value: 2.0,
                provenance: MetadataProvenance::EmbeddedXmp,
            }),
            ..ExtractedPhotoMetadata::default()
        };
        let neg_sidecar =
            br#"<x:xmpmeta><rdf:Description xmp:Rating="-1" xmp:Label="Red"/></x:xmpmeta>"#;
        // Ambiguous sidecar drops negative rating and keeps embedded metadata intact.
        merge_sidecar_xmp(&mut meta, SidecarPairingState::Ambiguous, Some(neg_sidecar));
        assert_eq!(
            meta.rating,
            Some(RatedValue {
                value: 2.0,
                provenance: MetadataProvenance::EmbeddedXmp,
            })
        );
        assert!(meta.label.is_none());

        // Unique sidecar applies cleanly.
        merge_sidecar_xmp(&mut meta, SidecarPairingState::Unique, Some(neg_sidecar));
        assert_eq!(
            meta.rating,
            Some(RatedValue {
                value: -1.0,
                provenance: MetadataProvenance::SidecarXmp,
            })
        );
    }

    #[test]
    fn takeout_detection_requires_real_export_structure() {
        assert!(detect_recognized_export(&["notes.json", "vacation/IMG_1.jpg"]).is_none());
        let hint = detect_recognized_export(&[
            "Takeout/archive_browser.html",
            "Takeout/Google Photos/Photos from 2025/IMG_1.jpg",
        ])
        .expect("takeout detected");
        assert_eq!(hint.kind, "google_takeout");
    }

    #[test]
    fn multibyte_utf8_timestamps_and_offsets_degrade_to_missing_without_panic() {
        assert_eq!(
            parse_exif_capture_time("2026éé:07:15 10:00:00", Some("+0é:00")),
            CaptureTimeEvidence::Missing
        );
        assert_eq!(
            parse_xmp_capture_time("2026é-07-15T10:00:00Z", CaptureTimeProvenance::EmbeddedXmp),
            CaptureTimeEvidence::Missing
        );
        assert_eq!(
            parse_xmp_capture_time("2026-07-15T10:00:éZ", CaptureTimeProvenance::EmbeddedXmp),
            CaptureTimeEvidence::Missing
        );
        assert_eq!(
            parse_exif_capture_time("2026:07:15 10:00:00", Some("+0é00")),
            CaptureTimeEvidence::LocalWallTime {
                local: "2026-07-15T10:00:00".to_owned(),
                precision: CaptureTimePrecision::Second,
                provenance: CaptureTimeProvenance::EmbeddedExif,
            }
        );
    }
}
