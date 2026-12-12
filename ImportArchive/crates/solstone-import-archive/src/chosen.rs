// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use crate::directory::{Record, directory, dword, expand, wide, word};
use crate::{Error, Input, Result, Source, check};
use flate2::{Decompress, FlushDecompress, Status};
use std::{
    fs::File,
    io::Write,
    sync::atomic::{AtomicU64, Ordering},
};

#[derive(Clone, Copy)]
pub struct Locator {
    archive: u64,
    index: usize,
}
pub struct Member {
    pub path: String,
    pub size: u64,
    pub locator: Locator,
}

pub struct ChosenZip<'a> {
    file: &'a dyn Input,
    len: u64,
    id: u64,
    records: Vec<Record>,
    members: Vec<Member>,
    remaining: u64,
}

impl<'a> ChosenZip<'a> {
    pub fn open(file: &'a File, len: u64, cancel: &dyn Fn() -> bool) -> Result<Self> {
        Self::from_input(file, len, cancel)
    }
    pub(super) fn from_input(
        file: &'a dyn Input,
        len: u64,
        cancel: &dyn Fn() -> bool,
    ) -> Result<Self> {
        static NEXT: AtomicU64 = AtomicU64::new(1);
        let id = NEXT.fetch_add(1, Ordering::Relaxed);
        let src = Source {
            input: file,
            len,
            cancel,
        };
        let mut records = directory(&src, true)?;
        let mut members = Vec::new();
        for (index, r) in records.iter_mut().enumerate() {
            check(cancel)?;
            // All local spans must be disjoint before the caller gets any locator.
            validate(&src, r, &r.name)?;
            if !r.name.ends_with('/') {
                members.push(Member {
                    path: std::mem::take(&mut r.name),
                    size: r.size,
                    locator: Locator { archive: id, index },
                });
            }
        }
        src.verify()?;
        Ok(Self {
            file,
            len,
            id,
            records,
            members,
            remaining: len.saturating_mul(16).clamp(1 << 20, 1 << 40),
        })
    }
    pub fn members(&self) -> &[Member] {
        &self.members
    }

    /// Use a private sink. Discard everything on any error, including a late CRC failure.
    pub fn read(
        &mut self,
        loc: Locator,
        max_bytes: u64,
        out: &mut dyn Write,
        cancel: &dyn Fn() -> bool,
    ) -> Result<()> {
        if loc.archive != self.id {
            return Err(Error::Invalid);
        }
        let src = Source {
            input: self.file,
            len: self.len,
            cancel,
        };
        src.verify()?;
        let r = &self.records[loc.index];
        if r.size > max_bytes.min(self.remaining) {
            return Err(Error::Limit);
        }
        let idx = self
            .members
            .binary_search_by_key(&loc.index, |m| m.locator.index)
            .map_err(|_| Error::Invalid)?;
        let path = &self.members[idx].path;
        let start = validate(&src, r, path)?;
        let mut target = Sink {
            out,
            crc: crc32fast::Hasher::new(),
            expected: r.size,
            budget: &mut self.remaining,
            cancel,
        };
        stream(&src, r, start, &mut target)?;
        if target.expected != 0 || target.crc.finalize() != r.crc {
            return Err(Error::Invalid);
        }
        src.verify()
    }
}

fn validate(src: &Source<'_>, r: &Record, name: &str) -> Result<u64> {
    let h = src.block::<30>(r.offset)?;
    let n = usize::from(word(&h, 26));
    let e = usize::from(word(&h, 28));
    if dword(&h, 0) != 0x04034b50
        || word(&h, 6) != r.flags
        || word(&h, 8) != r.method
        || n != name.len()
    {
        return Err(Error::Invalid);
    }
    let start = r
        .offset
        .checked_add(30 + (n + e) as u64)
        .ok_or(Error::Invalid)?;
    let end = start.checked_add(r.packed).ok_or(Error::Invalid)?;
    if end > r.end {
        return Err(Error::Invalid);
    }
    let mut bytes = vec![0; n + e];
    src.fill(r.offset + 30, &mut bytes)?;
    if &bytes[..n] != name.as_bytes() {
        return Err(Error::Invalid);
    }
    let mut sizes = [u64::from(dword(&h, 22)), u64::from(dword(&h, 18))];
    let descriptor64 = r.wide || sizes.contains(&u64::from(u32::MAX));
    expand(&bytes[n..], &mut sizes)?;
    let crc = dword(&h, 14);
    if r.flags & 8 == 0 {
        if crc != r.crc || sizes != [r.size, r.packed] {
            return Err(Error::Invalid);
        }
    } else {
        if (crc != 0 && crc != r.crc)
            || (sizes[0] != 0 && sizes[0] != r.size)
            || (sizes[1] != 0 && sizes[1] != r.packed)
        {
            return Err(Error::Invalid);
        }
        let dlen = if descriptor64 { 20 } else { 12 };
        if r.end - end < dlen {
            return Err(Error::Invalid);
        }
        let sig = src.block::<4>(end)?;
        let skip = if dword(&sig, 0) == 0x08074b50 { 4 } else { 0 };
        if r.end - end < dlen + skip {
            return Err(Error::Invalid);
        }
        let mut desc = [0; 20];
        src.fill(end + skip, &mut desc[..dlen as usize])?;
        let values = if descriptor64 {
            [wide(&desc, 4), wide(&desc, 12)]
        } else {
            [u64::from(dword(&desc, 4)), u64::from(dword(&desc, 8))]
        };
        if dword(&desc, 0) != r.crc || values != [r.packed, r.size] {
            return Err(Error::Invalid);
        }
    }
    Ok(start)
}

struct Sink<'a> {
    out: &'a mut dyn Write,
    crc: crc32fast::Hasher,
    expected: u64,
    budget: &'a mut u64,
    cancel: &'a dyn Fn() -> bool,
}

impl Sink<'_> {
    fn push(&mut self, bytes: &[u8]) -> Result<()> {
        let n = bytes.len() as u64;
        *self.budget = self.budget.saturating_sub(n);
        self.expected = self.expected.checked_sub(n).ok_or(Error::Invalid)?;
        check(self.cancel)?;
        self.crc.update(bytes);
        self.out.write_all(bytes).map_err(|_| Error::Output)
    }
}

fn stream(src: &Source<'_>, r: &Record, mut pos: u64, sink: &mut Sink<'_>) -> Result<()> {
    let mut input = [0u8; 32768];
    let end = pos + r.packed;
    if r.method == 0 {
        while pos < end {
            let n = (end - pos).min(input.len() as u64) as usize;
            src.fill(pos, &mut input[..n])?;
            sink.push(&input[..n])?;
            pos += n as u64;
        }
        return Ok(());
    }
    let mut output = [0u8; 32768];
    let mut decoder = Decompress::new(false);
    let mut pending = &[][..];
    loop {
        check(src.cancel)?;
        if pending.is_empty() && pos < end {
            let n = (end - pos).min(input.len() as u64) as usize;
            src.fill(pos, &mut input[..n])?;
            pos += n as u64;
            pending = &input[..n];
        }
        let (before_in, before_out) = (decoder.total_in(), decoder.total_out());
        let room = sink.expected.saturating_add(1).min(output.len() as u64) as usize;
        let status = decoder.decompress(pending, &mut output[..room], FlushDecompress::None);
        let used = (decoder.total_in() - before_in) as usize;
        let n = (decoder.total_out() - before_out) as usize;
        sink.push(&output[..n])?;
        pending = &pending[used..];
        if status.map_err(|_| Error::Invalid)? == Status::StreamEnd {
            return if decoder.total_in() == r.packed {
                Ok(())
            } else {
                Err(Error::Invalid)
            };
        }
        if used + n == 0 {
            return Err(Error::Invalid);
        }
    }
}
