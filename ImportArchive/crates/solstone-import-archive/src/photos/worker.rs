// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use super::*;
use crate::ChosenZip;
use serde_json::{Value, json};
use std::fs::{File, Metadata};
use std::io::BufReader;
use transport::{Error, Transfer, progress, ready};

pub trait Host {
    fn cancelled(&self) -> bool;
    /// Only progress state can be forwarded to a view.
    fn request(&self, message: Value) -> Result<Value, Error>;
}

pub struct Grant<'a> {
    pub file: &'a File,
    pub length: u64,
    pub relative_name: &'a str,
}

pub(super) fn stamp(meta: &Metadata) -> Result<Vec<u8>, Error> {
    if !meta.is_file() || solstone_folder_sync::files::is_placeholder(meta) {
        return Err(Error::Changed);
    }
    let mut id = meta.len().to_be_bytes().to_vec();
    id.extend(
        meta.modified()
            .map_err(|_| Error::Changed)?
            .duration_since(std::time::UNIX_EPOCH)
            .map_err(|_| Error::Changed)?
            .as_nanos()
            .to_be_bytes(),
    );
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        id.extend(meta.dev().to_be_bytes());
        id.extend(meta.ino().to_be_bytes());
        id.extend(meta.ctime().to_be_bytes());
        id.extend(meta.ctime_nsec().to_be_bytes());
    }
    #[cfg(target_os = "macos")]
    {
        use std::os::macos::fs::MetadataExt;
        if meta.st_flags() & 0x4000_0000 != 0 {
            return Err(Error::Changed);
        }
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        id.extend(meta.creation_time().to_be_bytes());
    }
    Ok(id)
}

fn snapshot(files: &[Grant<'_>]) -> Result<[u8; 32], Error> {
    let mut hash = Sha256::new();
    let mut inputs = BTreeMap::new();
    for grant in files {
        let meta = grant.file.metadata().map_err(|_| Error::Changed)?;
        if meta.len() != grant.length || inputs.insert(grant.relative_name, stamp(&meta)?).is_some()
        {
            return Err(Error::Changed);
        }
    }
    for (key, id) in inputs {
        hash.update(key.as_bytes());
        hash.update([0]);
        hash.update(id)
    }
    Ok(hash.finalize().into())
}

pub(super) fn review<'a, L>(
    inventory: &Inventory<L>,
    identity: [u8; 32],
    host: &'a dyn Host,
    resume: &Value,
    archive: Option<bool>,
    verify: impl Fn() -> Result<(), Error>,
) -> Result<(Transfer<'a>, Vec<usize>), Error> {
    verify()?;
    progress(
        host,
        json!({"kind":"scanning","stage":"selecting_in_journal","photos_found":inventory.items.len(),"local":inventory.counts}),
    )?;
    let mut hash = Sha256::new();
    hash.update(identity);
    hash.update(inventory.fingerprint());
    let fingerprint = format!("{:x}", hash.finalize());
    let mut tx = Transfer::start(host, inventory, resume, &fingerprint, archive)?;
    tx.review(&inventory.counts)?;
    verify()?;
    let selected = tx.claim(&fingerprint)?;
    Ok((tx, selected))
}

pub(super) fn is_tgz(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    lower.ends_with(".tgz") || lower.ends_with(".tar.gz")
}
pub(super) fn part<T>(name: &str, source: T) -> Result<Part<T>, Error> {
    if name.contains(['/', ':', '\\', '\0']) || name.len() > 4096 {
        return Err(Error::Scan(ScanError::UnsafePath));
    }
    let lower = name.to_ascii_lowercase();
    let stem = if lower.ends_with(".tar.gz") {
        &name[..name.len() - 7]
    } else if lower.ends_with(".zip") || lower.ends_with(".tgz") {
        &name[..name.len() - 4]
    } else {
        return Err(Error::Unsupported);
    };
    let (series, number) = match stem.rsplit_once('-') {
        Some((series, n)) if n.len() >= 3 && n.bytes().all(|b| b.is_ascii_digit()) => {
            (series, n.parse().map_err(|_| Error::Limit)?)
        }
        _ => ("", 1),
    };
    Ok(Part {
        series: series.into(),
        number,
        total: None,
        source,
    })
}

pub fn run(files: &[Grant<'_>], host: &dyn Host) -> Result<(), Error> {
    run_with_budget(files, host, 128 * 1024 * 1024)
}

pub(super) fn run_with_budget(
    files: &[Grant<'_>],
    host: &dyn Host,
    mut budget: usize,
) -> Result<(), Error> {
    if files.is_empty() {
        return Err(Error::Scan(ScanError::Incomplete));
    }
    if files.len() > 1024 {
        return Err(Error::Limit);
    }
    let resume = ready(host)?;
    let cancel = || host.cancelled();
    let identity = snapshot(files)?;
    let verify = || {
        if identity == snapshot(files)? {
            Ok(())
        } else {
            Err(Error::Changed)
        }
    };
    let tgz = is_tgz(files[0].relative_name);
    if files.iter().any(|g| is_tgz(g.relative_name) != tgz) {
        return Err(Error::Scan(ScanError::Mixed));
    }
    progress(
        host,
        json!({"kind":"scanning","stage":"reading_local","parts_total":files.len(),"has_tgz":tgz}),
    )?;
    if tgz {
        let parts = files
            .iter()
            .map(|g| part(g.relative_name, BufReader::new(g.file)))
            .collect::<Result<_, _>>()?;
        let mut set = TgzSet::scan(parts, &cancel)?;
        let (mut tx, pending) =
            review(set.inventory(), identity, host, &resume, Some(tgz), verify)?;
        let mut staged = BTreeMap::new();
        let result = set.stage(set.inventory().fingerprint(), &pending, &cancel, |i, p| {
            budget = budget
                .checked_sub(p.jpeg.len() + 256)
                .ok_or(ScanError::Limit)?;
            staged.insert(i, p);
            Ok(())
        });
        if result == Err(ScanError::Limit) {
            // This confirmed selection cannot be staged. Leave uncertain
            // network acknowledgements and unrelated checkpoints alone.
            host.request(json!({"op":"checkpoint","value":null}))?;
        }
        result?;
        verify()?;
        tx.deliver(pending, |i| staged.remove(&i).ok_or(Error::Changed))
    } else {
        let parts = files
            .iter()
            .map(|g| {
                part(
                    g.relative_name,
                    ChosenZip::open(g.file, g.length, &cancel).map_err(ScanError::from)?,
                )
            })
            .collect::<Result<_, _>>()?;
        let mut set = ZipSet::scan(parts, &cancel)?;
        let (mut tx, pending) =
            review(set.inventory(), identity, host, &resume, Some(tgz), verify)?;
        let fingerprint = set.inventory().fingerprint();
        tx.deliver(pending, |i| {
            let preview = set.preview(fingerprint, i, &cancel)?;
            verify()?;
            Ok(preview)
        })
    }
}
