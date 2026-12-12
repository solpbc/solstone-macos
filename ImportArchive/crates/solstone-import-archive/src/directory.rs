// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use crate::{Error, Result, Source, check};

pub(super) struct Record {
    pub name: String,
    pub flags: u16,
    pub method: u16,
    pub crc: u32,
    pub packed: u64,
    pub size: u64,
    pub offset: u64,
    pub end: u64,
    pub wide: bool,
}

pub(super) fn word(b: &[u8], i: usize) -> u16 {
    u16::from_le_bytes([b[i], b[i + 1]])
}
pub(super) fn dword(b: &[u8], i: usize) -> u32 {
    u32::from(word(b, i)) | u32::from(word(b, i + 2)) << 16
}
pub(super) fn wide(b: &[u8], i: usize) -> u64 {
    u64::from(dword(b, i)) | u64::from(dword(b, i + 4)) << 32
}

fn take<'a>(data: &mut &'a [u8], n: usize) -> Result<&'a [u8]> {
    let (a, b) = data.split_at_checked(n).ok_or(Error::Invalid)?;
    *data = b;
    Ok(a)
}

const MAX32: u64 = u32::MAX as u64;
const MAX16: u64 = u16::MAX as u64;

fn bounds(src: &Source<'_>) -> Result<(u64, u64, u64)> {
    // No backwards search. Comments and trailing data make the listing incomplete.
    let end = src.len.checked_sub(22).ok_or(Error::Invalid)?;
    let b = src.block::<22>(end)?;
    if dword(&b, 0) != 0x06054b50
        || dword(&b, 4) != 0
        || word(&b, 20) != 0
        || word(&b, 8) != word(&b, 10)
    {
        return Err(Error::Invalid);
    }
    let count = u64::from(word(&b, 10));
    let size = u64::from(dword(&b, 12));
    let start = u64::from(dword(&b, 16));
    if size != MAX32 && start != MAX32 && start.checked_add(size) == Some(end) {
        return Ok((start, size, count));
    }
    if size != MAX32 && start != MAX32 && start.checked_add(size) != end.checked_sub(76) {
        return Err(Error::Invalid);
    }
    let locator = end.checked_sub(20).ok_or(Error::Invalid)?;
    let loc = src.block::<20>(locator)?;
    let zpos = locator.checked_sub(56).ok_or(Error::Invalid)?;
    if dword(&loc, 0) != 0x07064b50
        || dword(&loc, 4) != 0
        || wide(&loc, 8) != zpos
        || dword(&loc, 16) != 1
    {
        return Err(Error::Invalid);
    }
    let z = src.block::<56>(zpos)?;
    let (n, s, p) = (wide(&z, 32), wide(&z, 40), wide(&z, 48));
    if dword(&z, 0) != 0x06064b50
        || wide(&z, 4) != 44
        || wide(&z, 16) != 0
        || wide(&z, 24) != n
        || p.checked_add(s) != Some(zpos)
        || (count != MAX16 && n != count)
        || (size != MAX32 && size != s)
        || (start != MAX32 && start != p)
    {
        return Err(Error::Invalid);
    }
    Ok((p, s, n))
}

// ZIP64 values occur only for fields whose narrow value is the sentinel.
pub(super) fn expand(mut extra: &[u8], fields: &mut [u64]) -> Result<()> {
    let mut found = false;
    while !extra.is_empty() {
        let h = take(&mut extra, 4)?;
        let mut body = take(&mut extra, usize::from(word(h, 2)))?;
        match word(h, 0) {
            1 if !found => {
                found = true;
                for field in fields.iter_mut() {
                    if *field == MAX32 {
                        *field = wide(take(&mut body, 8)?, 0);
                    }
                }
                if !body.is_empty() {
                    return Err(Error::Invalid);
                }
            }
            1 | 0x7075 | 0x9901 => return Err(Error::Unsupported),
            _ => {}
        }
    }
    if !found && fields.contains(&MAX32) {
        return Err(Error::Invalid);
    }
    Ok(())
}

fn record(data: &mut &[u8]) -> Result<Record> {
    let h = take(data, 46)?;
    if dword(h, 0) != 0x02014b50 || word(h, 34) != 0 {
        return Err(Error::Invalid);
    }
    let (flags, method) = (word(h, 8), word(h, 10));
    if flags & !0x080e != 0
        || !matches!(method, 0 | 8)
        || (method == 0 && flags & 6 != 0)
        || !matches!((dword(h, 38) >> 16) & 0xf000, 0 | 0x4000 | 0x8000)
    {
        return Err(Error::Unsupported);
    }
    let n = usize::from(word(h, 28));
    if n > 4096 {
        return Err(Error::Limit);
    }
    let name = std::str::from_utf8(take(data, n)?).map_err(|_| Error::Unsupported)?;
    let path = name.strip_suffix('/').unwrap_or(name);
    if path.contains(['\\', ':'])
        || path.chars().any(char::is_control)
        || path.split('/').any(|p| matches!(p, "" | "." | ".."))
    {
        return Err(Error::Invalid);
    }
    let mut sizes = [
        u64::from(dword(h, 24)),
        u64::from(dword(h, 20)),
        u64::from(dword(h, 42)),
    ];
    let wide = sizes[..2].contains(&MAX32);
    expand(take(data, usize::from(word(h, 30)))?, &mut sizes)?;
    if word(h, 32) != 0 {
        return Err(Error::Unsupported);
    }
    let [size, packed, offset] = sizes;
    if (method == 0 && packed != size) || (name.ends_with('/') && size != 0) {
        return Err(Error::Invalid);
    }
    Ok(Record {
        name: name.to_owned(),
        flags,
        method,
        crc: dword(h, 16),
        packed,
        size,
        offset,
        end: 0,
        wide,
    })
}

pub(super) fn directory(src: &Source<'_>, chosen: bool) -> Result<Vec<Record>> {
    listing(src, chosen, u64::MAX).map(|(items, _)| items)
}

pub(super) fn listing(src: &Source<'_>, chosen: bool, budget: u64) -> Result<(Vec<Record>, u64)> {
    src.verify()?;
    let (start, size, count) = bounds(src)?;
    if size > budget {
        return Err(Error::Limit);
    }
    let (max_entries, max_bytes) = if chosen {
        (1_000_000, 128 << 20)
    } else {
        (100_000, 32 << 20)
    };
    if count > max_entries || size > max_bytes {
        return Err(Error::Limit);
    }
    if count * 46 > size {
        return Err(Error::Invalid);
    }
    let mut bytes = vec![0; size as usize];
    src.fill(start, &mut bytes)?;
    let mut data = &bytes[..];
    let mut records = Vec::with_capacity(count as usize);
    for _ in 0..count {
        check(src.cancel)?;
        records.push(record(&mut data)?);
    }
    if !data.is_empty() {
        return Err(Error::Invalid);
    }
    drop(bytes);
    // Sorting by component keeps every descendant adjacent to its parent.
    // Check both the physical namespace and Takeout's product-relative names.
    for normalize in [false, true] {
        let mut names = Vec::with_capacity(records.len());
        for item in &records {
            check(src.cancel)?;
            let raw = item.name.trim_end_matches('/');
            let key = if normalize {
                raw.strip_prefix("Takeout/").unwrap_or(raw)
            } else {
                raw
            };
            names.push((key, item.name.ends_with('/')));
        }
        names.sort_unstable_by(|a, b| a.0.split('/').cmp(b.0.split('/')));
        for pair in names.windows(2) {
            check(src.cancel)?;
            let (parent, is_dir) = pair[0];
            let child = pair[1].0;
            if child == parent
                || (!is_dir
                    && child
                        .strip_prefix(parent)
                        .is_some_and(|s| s.starts_with('/')))
            {
                return Err(Error::Invalid);
            }
        }
    }
    records.sort_unstable_by_key(|r| r.offset);
    let mut end = start;
    for r in records.iter_mut().rev() {
        check(src.cancel)?;
        let trailer = if r.flags & 8 == 0 {
            0
        } else if r.wide {
            20
        } else {
            12
        };
        let min = 30 + r.name.len() as u64 + trailer;
        if end
            .checked_sub(r.offset)
            .and_then(|v| v.checked_sub(min))
            .is_none_or(|room| room < r.packed)
        {
            return Err(Error::Invalid);
        }
        r.end = end;
        end = r.offset;
    }
    src.verify()?;
    Ok((records, size))
}
