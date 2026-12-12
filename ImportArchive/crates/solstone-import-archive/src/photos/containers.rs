// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use super::*;
use crate::{ChosenZip, Locator};
use std::collections::BTreeSet;
use std::io::{Read, Seek};

/// One explicitly granted part, numbered from one. A missing total does not
/// establish that the last part is present.
pub struct Part<T> {
    pub series: String,
    pub number: usize,
    pub total: Option<usize>,
    pub source: T,
}

fn validate<T>(parts: &[Part<T>]) -> Result<(), ScanError> {
    let first = parts.first().ok_or(ScanError::Incomplete)?;
    let mut seen = BTreeSet::new();
    for part in parts {
        if part.series != first.series
            || (parts.len() > 1 && part.series.is_empty())
            || !seen.insert(part.number)
        {
            return Err(ScanError::Mixed);
        }
        if part.number == 0
            || part.number > parts.len()
            || part.total.is_some_and(|n| n != parts.len())
        {
            return Err(ScanError::Incomplete);
        }
    }
    Ok(())
}

impl From<crate::Error> for ScanError {
    fn from(error: crate::Error) -> Self {
        match error {
            crate::Error::Cancelled => Self::Cancelled,
            crate::Error::Changed => Self::Changed,
            crate::Error::Limit => Self::Limit,
            _ => Self::Unreadable,
        }
    }
}

pub struct ZipSet<'a> {
    parts: Vec<Part<ChosenZip<'a>>>,
    inventory: Inventory<(usize, Locator)>,
}

impl<'a> ZipSet<'a> {
    pub fn scan(
        mut parts: Vec<Part<ChosenZip<'a>>>,
        cancel: &dyn Fn() -> bool,
    ) -> Result<Self, ScanError> {
        validate(&parts)?;
        let mut scan = Scan::default();
        for (i, part) in parts.iter_mut().enumerate() {
            let zip = &mut part.source;
            for n in 0..zip.members().len() {
                if cancel() {
                    return Err(ScanError::Cancelled);
                }
                let m = &zip.members()[n];
                let (name, size, loc) = (m.path.clone(), m.size, m.locator);
                scan.member(&name, size, (i, loc), |limit| {
                    let mut bytes = Vec::new();
                    zip.read(loc, limit, &mut bytes, cancel)?;
                    Ok(bytes)
                })?;
            }
        }
        Ok(Self {
            parts,
            inventory: scan.seal(cancel)?,
        })
    }

    pub fn inventory(&self) -> &Inventory<(usize, Locator)> {
        &self.inventory
    }

    pub fn preview(
        &mut self,
        fingerprint: [u8; 32],
        ordinal: usize,
        cancel: &dyn Fn() -> bool,
    ) -> Result<Preview, ScanError> {
        self.inventory.preview(
            fingerprint,
            ordinal,
            |&(part, loc)| {
                let mut bytes = Vec::new();
                self.parts[part]
                    .source
                    .read(loc, MAX_STILL, &mut bytes, cancel)?;
                Ok(bytes)
            },
            cancel,
        )
    }
}

/// The platform retains a checked, no-follow grant for each regular member.
pub struct GrantedFile<L> {
    pub relative: String,
    pub length: u64,
    pub locator: L,
}

pub fn scan_files<L>(
    files: impl IntoIterator<Item = GrantedFile<L>>,
    mut read: impl FnMut(&L, u64) -> Result<Vec<u8>, ScanError>,
    cancel: &dyn Fn() -> bool,
) -> Result<Inventory<L>, ScanError>
where
    L: Clone,
{
    let mut scan = Scan::default();
    for file in files {
        if cancel() {
            return Err(ScanError::Cancelled);
        }
        scan.member(&file.relative, file.length, file.locator.clone(), |limit| {
            read(&file.locator, limit)
        })?;
    }
    scan.seal(cancel)
}

pub struct TgzSet<R> {
    parts: Vec<Part<R>>,
    inventory: Inventory<(usize, usize)>,
}

struct Bounded<'a, R> {
    reader: R,
    remaining: u64,
    exhausted: &'a std::cell::Cell<bool>,
    cancel: &'a dyn Fn() -> bool,
}

impl<R: Read> Read for Bounded<'_, R> {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        if (self.cancel)() {
            return Err(std::io::Error::other("read stopped"));
        }
        if self.remaining == 0 && !buf.is_empty() {
            if self.reader.read(&mut buf[..1])? == 0 {
                return Ok(0);
            }
            self.exhausted.set(true);
            return Err(std::io::Error::other("expanded size limit"));
        }
        let size = (buf.len().min(65536) as u64).min(self.remaining);
        let n = self.reader.read(&mut buf[..size as usize])?;
        self.remaining -= n as u64;
        Ok(n)
    }
}

fn walk<R: Read + Seek>(
    reader: &mut R,
    cancel: &dyn Fn() -> bool,
    mut member: impl FnMut(usize, &str, u64, &mut dyn Read) -> Result<(), ScanError>,
) -> Result<(), ScanError> {
    let exhausted = std::cell::Cell::new(false);
    let result = (|| {
        let error = |_: std::io::Error| ScanError::Unreadable;
        let length = reader.seek(std::io::SeekFrom::End(0)).map_err(error)?;
        reader.rewind().map_err(error)?;
        let decoder = flate2::read::MultiGzDecoder::new(reader);
        let mut tar = tar::Archive::new(Bounded {
            reader: decoder,
            exhausted: &exhausted,
            remaining: length.saturating_mul(128).clamp(1024 * 1024, MAX_TOTAL),
            cancel,
        });
        for (i, entry) in tar.entries().map_err(error)?.raw(true).enumerate() {
            if i >= MAX_ENTRIES {
                return Err(ScanError::Limit);
            }
            let mut entry = entry.map_err(error)?;
            let kind = entry.header().entry_type();
            let path = entry.path_bytes();
            let name = std::str::from_utf8(&path)
                .map_err(|_| ScanError::UnsafePath)?
                .to_owned();
            if kind.is_dir() {
                relative(name.trim_end_matches('/'))?;
                continue;
            }
            if !kind.is_file() {
                return Err(ScanError::UnsafePath);
            }
            relative(&name)?;
            member(i, &name, entry.size(), &mut entry)?;
        }
        // Verify gzip CRC and reject hidden data after the tar end marker.
        let mut tail = tar.into_inner();
        let mut buf = [0; 8192];
        loop {
            let n = tail.read(&mut buf).map_err(error)?;
            if n == 0 {
                break;
            }
            if buf[..n].iter().any(|b| *b != 0) {
                return Err(ScanError::Unreadable);
            }
        }
        Ok(())
    })();
    if cancel() {
        Err(ScanError::Cancelled)
    } else if exhausted.get() {
        Err(ScanError::Limit)
    } else {
        result
    }
}

fn read_member(input: &mut dyn Read, size: u64, limit: u64) -> Result<Vec<u8>, ScanError> {
    if size > limit {
        return Err(ScanError::Limit);
    }
    let mut bytes = Vec::new();
    input
        .take(size)
        .read_to_end(&mut bytes)
        .map_err(|_| ScanError::Unreadable)?;
    if bytes.len() as u64 != size {
        return Err(ScanError::Unreadable);
    }
    Ok(bytes)
}

impl<R: Read + Seek> TgzSet<R> {
    pub fn scan(mut parts: Vec<Part<R>>, cancel: &dyn Fn() -> bool) -> Result<Self, ScanError> {
        validate(&parts)?;
        let mut scan = Scan::default();
        for (i, part) in parts.iter_mut().enumerate() {
            walk(&mut part.source, cancel, |n, path, size, entry| {
                scan.member(path, size, (i, n), |limit| read_member(entry, size, limit))
            })?;
        }
        Ok(Self {
            parts,
            inventory: scan.seal(cancel)?,
        })
    }

    pub fn inventory(&self) -> &Inventory<(usize, usize)> {
        &self.inventory
    }

    /// Stage only selected previews in a private transaction. Commit the
    /// transaction only on success after the last gzip trailer has passed.
    pub fn stage(
        &mut self,
        fingerprint: [u8; 32],
        ordinals: &[usize],
        cancel: &dyn Fn() -> bool,
        mut stage: impl FnMut(usize, Preview) -> Result<(), ScanError>,
    ) -> Result<(), ScanError> {
        if self.inventory.fingerprint != fingerprint {
            return Err(ScanError::Changed);
        }
        let mut pending = BTreeMap::new();
        for &ordinal in ordinals {
            let item = self
                .inventory
                .items
                .get(ordinal)
                .ok_or(ScanError::InvalidSelection)?;
            if pending.insert(item.locator, (ordinal, item)).is_some() {
                return Err(ScanError::InvalidSelection);
            }
        }
        for (i, part) in self.parts.iter_mut().enumerate() {
            if pending.range((i, 0)..=(i, usize::MAX)).next().is_none() {
                continue;
            }
            walk(&mut part.source, cancel, |n, _, size, entry| {
                if let Some((ordinal, item)) = pending.remove(&(i, n)) {
                    let bytes = read_member(entry, size, MAX_STILL)?;
                    stage(ordinal, render(item, &bytes, cancel)?)?;
                }
                Ok(())
            })?;
        }
        if cancel() {
            return Err(ScanError::Cancelled);
        }
        if pending.is_empty() {
            Ok(())
        } else {
            Err(ScanError::Changed)
        }
    }
}
