// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! Owner-initiated Google Photos import. Only facts and selected, reduced
//! copies cross the client boundary. Locators belong to the open input set.

mod checkpoint;
mod companion;
mod controller;
pub use controller::{Controller, OwnedGrant, Peer};
mod directory;
pub use checkpoint::Checkpoint;
pub use directory::run_directory;
pub mod transport;
mod worker;
pub use worker::{Grant, Host, run};

use std::collections::BTreeMap;
use std::io::Cursor;

use companion::{Companion, Directory, unedited};
use image::{
    DynamicImage, ImageFormat, ImageReader, codecs::jpeg::JpegEncoder, metadata::Orientation,
};
use serde::Serialize;
use sha2::{Digest, Sha256};
use solstone_folder_sync::photo_contract::{
    CandidateLocation, CaptureTimeEvidence, CaptureTimeProvenance, PREVIEW_512_MAX_BYTES,
    PREVIEW_512_MAX_EDGE,
};
use solstone_folder_sync::photo_metadata::{
    StillFormat, inspect_still_header, jpeg_has_metadata_segments,
};

const MAX_STILL: u64 = 64 * 1024 * 1024;
const MAX_JSON: u64 = 256 * 1024;
const MAX_AREA: u64 = 100_000_000;
const MAX_INDEX: usize = 256 * 1024 * 1024;
const MAX_TOTAL: u64 = 2 * 1024 * 1024 * 1024 * 1024;
const MAX_ENTRIES: usize = 1_000_000;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ScanError {
    NoPhotos,
    Limit,
    UnsafePath,
    Changed,
    Cancelled,
    InvalidImage,
    Unreadable,
    Incomplete,
    Mixed,
    InvalidSelection,
}

#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct Facts {
    pub capture_time: CaptureTimeEvidence,
    pub location: Option<CandidateLocation>,
    pub favorite: bool,
    pub shared: bool,
    pub edited: bool,
    pub screenshot: bool,
}

#[derive(serde::Deserialize, Serialize, Clone, Default, Debug, PartialEq, Eq)]
pub struct Counts {
    pub unsupported: usize,
    pub videos: usize,
    pub metadata_errors: usize,
    pub undated: usize,
    pub duplicates: usize,
    pub trashed: usize,
    pub ambiguous: usize,
    pub unreadable: usize,
}

impl Counts {
    // Each recognized still contributes once. An undated candidate is
    // already in the inventory and a malformed sidecar is a separate warning.
    fn checked(&self, candidates: usize) -> usize {
        candidates
            + self.duplicates
            + self.trashed
            + self.ambiguous
            + self.unreadable
            + self.unsupported
    }
}

struct Source<L> {
    locator: L,
    directory: String,
    name: String,
    digest: [u8; 32],
    facts: Facts,
}

struct Item<L> {
    locator: L,
    digest: [u8; 32],
    facts: Facts,
    has_sidecar_time: bool,
    conflict: bool,
    trashed: bool,
}

pub struct Inventory<L> {
    items: Vec<Item<L>>,
    fingerprint: [u8; 32],
    pub counts: Counts,
}

pub struct Preview {
    pub original_sha256: String,
    pub jpeg: Vec<u8>,
}

impl<L> Inventory<L> {
    pub fn facts(&self) -> impl ExactSizeIterator<Item = &Facts> {
        self.items.iter().map(|s| &s.facts)
    }

    /// Local resume guard. Never send original hashes for unselected photos.
    pub fn fingerprint(&self) -> [u8; 32] {
        self.fingerprint
    }

    pub fn preview(
        &self,
        fingerprint: [u8; 32],
        ordinal: usize,
        read: impl FnOnce(&L) -> Result<Vec<u8>, ScanError>,
        cancel: &dyn Fn() -> bool,
    ) -> Result<Preview, ScanError> {
        if cancel() {
            return Err(ScanError::Cancelled);
        }
        if self.fingerprint != fingerprint {
            return Err(ScanError::Changed);
        }
        let item = self.items.get(ordinal).ok_or(ScanError::InvalidSelection)?;
        let bytes = read(&item.locator)?;
        render(item, &bytes, cancel)
    }
}

fn decode(bytes: &[u8]) -> Result<DynamicImage, ScanError> {
    let mut reader = ImageReader::new(Cursor::new(bytes))
        .with_guessed_format()
        .map_err(|_| ScanError::InvalidImage)?;
    if !matches!(reader.format(), Some(ImageFormat::Png | ImageFormat::Jpeg)) {
        return Err(ScanError::InvalidImage);
    }
    let mut limits = image::Limits::default();
    limits.max_alloc = Some(MAX_AREA * 4);
    limits.max_image_width = Some(65535);
    limits.max_image_height = Some(65535);
    reader.limits(limits);
    reader.decode().map_err(|_| ScanError::InvalidImage)
}

fn render<L>(
    item: &Item<L>,
    bytes: &[u8],
    cancel: &dyn Fn() -> bool,
) -> Result<Preview, ScanError> {
    if cancel() {
        return Err(ScanError::Cancelled);
    }
    if bytes.len() as u64 > MAX_STILL || Sha256::digest(bytes).as_slice() != item.digest {
        return Err(ScanError::Changed);
    }
    let header = inspect_still_header(Cursor::new(bytes))
        .map_err(|_| ScanError::InvalidImage)?
        .ok_or(ScanError::InvalidImage)?;
    let mut image = decode(bytes)?;
    if let Some(orientation) = header
        .orientation
        .and_then(|v| u8::try_from(v).ok())
        .and_then(Orientation::from_exif)
    {
        image.apply_orientation(orientation);
    }
    if cancel() {
        return Err(ScanError::Cancelled);
    }
    let edge = PREVIEW_512_MAX_EDGE;
    let scaled = if image.width().max(image.height()) > edge {
        image.resize(edge, edge, image::imageops::FilterType::Triangle)
    } else {
        image
    };
    let mut jpeg = Vec::new();
    JpegEncoder::new_with_quality(&mut jpeg, 85)
        .encode_image(&scaled.to_rgb8())
        .map_err(|_| ScanError::InvalidImage)?;
    if jpeg.len() as u64 > PREVIEW_512_MAX_BYTES || jpeg_has_metadata_segments(&jpeg) {
        return Err(ScanError::InvalidImage);
    }
    if cancel() {
        return Err(ScanError::Cancelled);
    }
    Ok(Preview {
        original_sha256: format!("{:x}", Sha256::digest(bytes)),
        jpeg,
    })
}

pub struct Scan<L> {
    directories: BTreeMap<String, Directory>,
    sources: Vec<Source<L>>,
    counts: Counts,
    expanded: u64,
    entries: usize,
    budget: usize,
}

impl<L> Default for Scan<L> {
    fn default() -> Self {
        Self {
            directories: BTreeMap::new(),
            sources: vec![],
            counts: Counts::default(),
            expanded: 0,
            entries: 0,
            budget: MAX_INDEX,
        }
    }
}

fn relative(path: &str) -> Result<Option<(&str, &str)>, ScanError> {
    if path.len() > 4096
        || path.contains(['\\', '\0', ':'])
        || path.split('/').count() > 64
        || path.split('/').any(|c| matches!(c, "" | "." | ".."))
    {
        return Err(ScanError::UnsafePath);
    }
    let path = path.strip_prefix("Takeout/").unwrap_or(path);
    let Some((product, _)) = path.split_once('/') else {
        return Ok(None);
    };
    if !crate::listing::is_photos_root(product) {
        return Ok(None);
    }
    Ok(path.rsplit_once('/'))
}

fn camera_time(time: CaptureTimeEvidence) -> CaptureTimeEvidence {
    match time {
        CaptureTimeEvidence::ExactInstant {
            provenance: CaptureTimeProvenance::EmbeddedExif,
            ..
        }
        | CaptureTimeEvidence::LocalWallTime {
            provenance: CaptureTimeProvenance::EmbeddedExif,
            ..
        } => time,
        _ => CaptureTimeEvidence::Missing,
    }
}

impl<L> Scan<L> {
    fn member(
        &mut self,
        path: &str,
        size: u64,
        locator: L,
        read: impl FnOnce(u64) -> Result<Vec<u8>, ScanError>,
    ) -> Result<(), ScanError> {
        self.entries += 1;
        self.expanded = self.expanded.checked_add(size).ok_or(ScanError::Limit)?;
        if self.entries > MAX_ENTRIES || self.expanded > MAX_TOTAL {
            return Err(ScanError::Limit);
        }
        let Some((directory, name)) = relative(path)? else {
            return Ok(());
        };
        let Some((stem, ext)) = name.rsplit_once('.') else {
            return Ok(());
        };
        let json = match ext.to_ascii_lowercase().as_str() {
            "json" => true,
            "jpg" | "jpeg" | "png" => false,
            "mp4" | "mov" | "m4v" | "avi" | "webm" | "3gp" | "mkv" => {
                self.counts.videos += 1;
                return Ok(());
            }
            "heic" | "heif" | "webp" | "tif" | "tiff" | "bmp" | "gif" | "avif" | "dng" => {
                self.counts.unsupported += 1;
                return Ok(());
            }
            _ => return Ok(()),
        };
        let limit = if json { MAX_JSON } else { MAX_STILL };
        if size > limit {
            return Err(ScanError::Limit);
        }
        self.budget = self
            .budget
            .checked_sub(1024 + path.len() * 4 + std::mem::size_of::<L>())
            .ok_or(ScanError::Limit)?;
        let bytes = read(limit)?;
        if bytes.len() as u64 != size {
            return Err(ScanError::Changed);
        }
        let group = self.directories.entry(directory.to_owned()).or_default();
        if json {
            match Companion::parse(&bytes) {
                Ok(Some(sidecar)) => group
                    .companions
                    .entry(stem.to_owned())
                    .or_default()
                    .push(sidecar),
                Ok(None) => (),
                Err(()) => self.counts.metadata_errors += 1,
            }
            return Ok(());
        }
        let Some(meta) = inspect_still_header(Cursor::new(&bytes)).ok().flatten() else {
            self.counts.unreadable += 1;
            return Ok(());
        };
        if !matches!(meta.format, Some(StillFormat::Jpeg | StillFormat::Png))
            || !matches!((meta.width,meta.height),(Some(w),Some(h)) if w>0 && h>0 && u64::from(w)*u64::from(h)<=MAX_AREA)
        {
            self.counts.unsupported += 1;
            return Ok(());
        }
        // An export may contain the edit and the base companion alone.
        let base = unedited(name);
        if let Some(base_name) = &base {
            group.media.insert(base_name.clone());
        }
        group.media.insert(name.to_owned());
        self.sources.push(Source {
            locator,
            directory: directory.to_owned(),
            name: name.to_owned(),
            digest: Sha256::digest(&bytes).into(),
            facts: Facts {
                capture_time: camera_time(meta.capture_time),
                location: meta.location,
                favorite: false,
                shared: false,
                edited: base.is_some(),
                screenshot: meta.has_screenshot_mark,
            },
        });
        Ok(())
    }

    fn seal(self, cancel: &dyn Fn() -> bool) -> Result<Inventory<L>, ScanError> {
        let mut counts = self.counts;
        let mut paired = BTreeMap::new();
        for (directory, group) in self.directories {
            if cancel() {
                return Err(ScanError::Cancelled);
            }
            paired.insert(directory, group.resolve());
        }
        let mut unique: BTreeMap<[u8; 32], Item<L>> = BTreeMap::new();
        for Source {
            locator,
            directory,
            name,
            digest,
            mut facts,
        } in self.sources
        {
            if cancel() {
                return Err(ScanError::Cancelled);
            }
            let matches = &paired[&directory];
            let mut conflict = matches.ambiguous.contains(&name);
            let direct = matches.paired.get(&name);
            let base = unedited(&name);
            if direct.is_none() && base.as_ref().is_some_and(|n| matches.ambiguous.contains(n)) {
                conflict = true;
            }
            let time = direct.or_else(|| {
                base.as_ref()
                    .filter(|n| !matches.ambiguous.contains(*n))
                    .and_then(|n| matches.paired.get(n))
            });
            if let Some(c) = direct {
                facts.favorite = c.favorite;
                facts.shared = c.shared;
                facts.location = facts.location.or_else(|| c.location.clone());
            }
            if let Some(c) = time {
                facts.capture_time = c.time(&facts.capture_time);
                facts.shared |= c.shared;
            }
            let trashed = time.is_some_and(|s| s.trashed);
            let has_sidecar_time = time.is_some_and(|c| c.instant.is_some());
            if let Some(old) = unique.get_mut(&digest) {
                counts.duplicates += 1;
                old.facts.favorite |= facts.favorite;
                old.facts.shared |= facts.shared;
                old.facts.edited |= facts.edited;
                old.trashed |= trashed;
                if has_sidecar_time {
                    if old.has_sidecar_time && old.facts.capture_time != facts.capture_time {
                        conflict = true;
                    }
                    old.facts.capture_time = facts.capture_time;
                    old.has_sidecar_time = true;
                }
                if old.facts.location.is_some()
                    && facts.location.is_some()
                    && old.facts.location != facts.location
                {
                    conflict = true;
                }
                old.facts.location = old.facts.location.take().or(facts.location);
                old.conflict |= conflict;
            } else {
                unique.insert(
                    digest,
                    Item {
                        locator,
                        digest,
                        facts,
                        has_sidecar_time,
                        conflict,
                        trashed,
                    },
                );
            }
        }
        let mut items = vec![];
        let mut hash = Sha256::new();
        hash.update(b"takeout-selection-v1");
        for item in unique.into_values() {
            if item.trashed {
                counts.trashed += 1;
                continue;
            }
            if item.conflict {
                counts.ambiguous += 1;
                continue;
            }
            if item.facts.capture_time == CaptureTimeEvidence::Missing {
                counts.undated += 1;
            }
            hash.update(item.digest);
            hash.update(serde_json::to_vec(&item.facts).map_err(|_| ScanError::Unreadable)?);
            items.push(item);
        }
        Ok(Inventory {
            items,
            fingerprint: hash.finalize().into(),
            counts,
        })
    }
}

mod containers;
pub use containers::{GrantedFile, Part, TgzSet, ZipSet, scan_files};

#[cfg(test)]
mod tests;
