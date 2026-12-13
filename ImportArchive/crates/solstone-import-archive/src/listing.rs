// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use crate::{Result, Source, check, directory::listing};
use std::fs::File;

#[derive(Default, Debug, PartialEq, Eq, Clone, Copy)]
pub struct Listing {
    pub entries: u64,
    pub directory_bytes: u64,
    pub keep: bool,
    pub blogger: bool,
    pub gemini: bool,
    pub journal: bool,
    pub health: bool,
    pub chat: bool,
    pub photos: bool,
    pub possible_photos: bool,
    pub other: bool,
    pub keep_bytes: u64,
    pub blogger_bytes: u64,
    pub gemini_bytes: u64,
    pub archive_bytes: u64,
}

/// An error means incomplete coverage. This operation never opens an entry.
pub fn inspect(file: &File, len: u64, cancel: &dyn Fn() -> bool) -> Result<Listing> {
    scan(&Source {
        input: file,
        len,
        cancel,
    })
}

pub(crate) fn is_photos_root(name: &str) -> bool {
    matches!(
        name.replace('\u{a0}', " ").as_str(),
        "Google Photos"
            | "Google Foto"
            | "Google Fotos"
            | "Fotky Google"
            | "Google Фото"
            | "Google Снимки"
    )
}

fn possible_media(path: &str) -> bool {
    let lower = path.to_ascii_lowercase();
    let Some((_, name)) = lower.rsplit_once('/') else {
        return false;
    };
    let stem = name.strip_suffix(".json").unwrap_or(name);
    let stem = stem
        .strip_suffix(')')
        .and_then(|s| s.rsplit_once('('))
        .filter(|(_, suffix)| !suffix.is_empty() && suffix.bytes().all(|c| c.is_ascii_digit()))
        .map_or(stem, |(prefix, _)| prefix);
    name.contains(".supp")
        || stem.rsplit_once('.').is_some_and(|(_, ext)| {
            matches!(
                ext,
                "jpeg"
                    | "jpg"
                    | "heic"
                    | "heif"
                    | "png"
                    | "webp"
                    | "mov"
                    | "mp4"
                    | "gif"
                    | "avi"
                    | "dng"
                    | "mkv"
                    | "avif"
                    | "m4v"
                    | "tiff"
                    | "bmp"
                    | "webm"
            )
        })
}

pub(super) fn scan(src: &Source<'_>) -> Result<Listing> {
    scan_bounded(src, u64::MAX)
}

pub(super) fn scan_bounded(src: &Source<'_>, budget: u64) -> Result<Listing> {
    let (records, directory_bytes) = listing(src, false, budget)?;
    let mut facts = Listing {
        directory_bytes,
        entries: records.len() as u64,
        archive_bytes: src.len,
        ..Default::default()
    };
    for r in records {
        check(src.cancel)?;
        let path = r.name.as_str();
        let clean = path.strip_prefix("Takeout/").unwrap_or(path);
        let (root, relative) = clean.split_once('/').unwrap_or((clean, ""));
        if is_photos_root(root) && clean.contains('/') {
            facts.photos = true;
        }
        if path.ends_with('/') {
            continue;
        }
        match root {
            "Keep" if !relative.is_empty() => {
                facts.keep_bytes = facts
                    .keep_bytes
                    .checked_add(r.packed)
                    .ok_or(crate::Error::Invalid)?;
                facts.keep |=
                    !relative.contains('/') && relative.to_ascii_lowercase().ends_with(".json");
            }
            "Blogger" if !relative.is_empty() => {
                facts.blogger_bytes = facts
                    .blogger_bytes
                    .checked_add(r.packed)
                    .ok_or(crate::Error::Invalid)?;
                facts.blogger |= relative
                    .strip_prefix("Blogs/")
                    .and_then(|p| p.strip_suffix("/feed.atom"))
                    .is_some_and(|name| !name.is_empty() && !name.contains('/'));
            }
            "My Activity"
                if matches!(
                    relative,
                    "Gemini Apps/MyActivity.json" | "Bard/MyActivity.json"
                ) =>
            {
                facts.gemini = true;
                facts.gemini_bytes = facts
                    .gemini_bytes
                    .checked_add(r.packed)
                    .ok_or(crate::Error::Invalid)?;
            }
            _ if path == "conversations.json" => facts.chat = true,
            _ if path == "apple_health_export/export.xml"
                || path.ends_with("/apple_health_export/export.xml") =>
            {
                facts.health = true
            }
            _ if path
                .strip_prefix("AppleJournalEntries/Entries/")
                .is_some_and(|p| !p.contains('/') && p.to_ascii_lowercase().ends_with(".html")) =>
            {
                facts.journal = true
            }
            _ if path.starts_with("AppleJournalEntries/Resources/") => {}
            _ if is_photos_root(root) => {}
            _ => {
                facts.other = true;
                facts.possible_photos |= possible_media(relative);
            }
        }
    }
    if !facts.keep {
        facts.other |= facts.keep_bytes != 0;
        facts.keep_bytes = 0;
    }
    if !facts.blogger {
        facts.other |= facts.blogger_bytes != 0;
        facts.blogger_bytes = 0;
    }
    src.verify()?;
    Ok(facts)
}
