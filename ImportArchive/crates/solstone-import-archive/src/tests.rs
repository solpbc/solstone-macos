// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use super::*;
use flate2::{Compression, write::DeflateEncoder};
use std::{
    cell::{Cell, RefCell},
    io::Write,
};

#[derive(Default)]
struct Sample {
    base: u64,
    bytes: Vec<u8>,
    reads: RefCell<Vec<(u64, usize)>>,
    start: usize,
    limit: usize,
}

impl Input for Sample {
    fn length(&self) -> Result<u64> {
        Ok(self.base + self.bytes.len() as u64)
    }
    fn at(&self, offset: u64, dst: &mut [u8]) -> Result<usize> {
        let count = if self.limit > 0 {
            dst.len().min(self.limit)
        } else {
            dst.len()
        };
        self.reads.borrow_mut().push((offset, count));
        if offset < self.base {
            dst.fill(0xaa);
            return Ok(count);
        }
        let index = (offset - self.base) as usize;
        dst[..count].copy_from_slice(&self.bytes[index..index + count]);
        Ok(count)
    }
}

fn put<T: AsRef<[u8]>>(buf: &mut [u8], i: usize, bytes: T) {
    let b = bytes.as_ref();
    buf[i..i + b.len()].copy_from_slice(b);
}
fn w(b: &mut [u8], i: usize, x: u16) {
    put(b, i, x.to_le_bytes());
}
fn d(b: &mut [u8], i: usize, x: u32) {
    put(b, i, x.to_le_bytes());
}
fn q(b: &mut [u8], i: usize, x: u64) {
    put(b, i, x.to_le_bytes());
}

fn build(names: &[&str], data: &[u8], deflate: bool, descriptor: bool, base: u64) -> Sample {
    let mut bytes = vec![];
    let mut directory = vec![];
    let crc = crc32fast::hash(data);
    let packed = if deflate {
        let mut encoder = DeflateEncoder::new(vec![], Compression::fast());
        encoder.write_all(data).unwrap();
        encoder.finish().unwrap()
    } else {
        data.to_vec()
    };
    for name in names {
        let off = base + bytes.len() as u64;
        let mut h = [0; 30];
        d(&mut h, 0, 0x04034b50);
        w(&mut h, 4, 20);
        w(&mut h, 6, if descriptor { 8 } else { 0 });
        w(&mut h, 8, if deflate { 8 } else { 0 });
        d(&mut h, 14, crc);
        d(&mut h, 18, packed.len() as u32);
        d(&mut h, 22, data.len() as u32);
        w(&mut h, 26, name.len() as u16);
        let mut c = [0; 46];
        d(&mut c, 0, 0x02014b50);
        put(&mut c, 6, &h[4..28]);
        if base > 0 {
            w(&mut c, 30, 12);
        }
        d(&mut c, 42, u32::try_from(off).unwrap_or(u32::MAX));
        directory.extend_from_slice(&c);
        directory.extend_from_slice(name.as_bytes());
        if base > 0 {
            let mut extra = [0; 12];
            w(&mut extra, 0, 1);
            w(&mut extra, 2, 8);
            q(&mut extra, 4, off);
            directory.extend_from_slice(&extra);
        }
        if descriptor {
            h[14..26].fill(0);
        }
        bytes.extend_from_slice(&h);
        bytes.extend_from_slice(name.as_bytes());
        bytes.extend_from_slice(&packed);
        if descriptor {
            bytes.extend_from_slice(&0x08074b50_u32.to_le_bytes());
            bytes.extend_from_slice(&c[16..28]);
        }
    }
    let start = bytes.len();
    bytes.extend_from_slice(&directory);
    if base > 0 {
        let mut z = [0; 76];
        d(&mut z, 0, 0x06064b50);
        q(&mut z, 4, 44);
        q(&mut z, 24, names.len() as u64);
        q(&mut z, 32, names.len() as u64);
        q(&mut z, 40, directory.len() as u64);
        q(&mut z, 48, base + start as u64);
        d(&mut z, 56, 0x07064b50);
        q(&mut z, 64, base + bytes.len() as u64);
        d(&mut z, 72, 1);
        bytes.extend_from_slice(&z);
    }
    let mut end = [0; 22];
    d(&mut end, 0, 0x06054b50);
    w(&mut end, 8, names.len() as u16);
    w(&mut end, 10, names.len() as u16);
    d(&mut end, 12, directory.len() as u32);
    d(&mut end, 16, if base > 0 { u32::MAX } else { start as u32 });
    bytes.extend_from_slice(&end);
    Sample {
        base,
        bytes,
        start,
        ..Default::default()
    }
}

impl Sample {
    fn scan(&self) -> Result<Listing> {
        self.scan_until(&|| false)
    }
    fn scan_until(&self, cancel: &dyn Fn() -> bool) -> Result<Listing> {
        listing::scan(&Source {
            input: self,
            len: self.length()?,
            cancel,
        })
    }
    fn chosen(&self) -> ChosenZip<'_> {
        ChosenZip::from_input(self, self.length().unwrap(), &|| false).unwrap()
    }
}
const K: &str = "Takeout/Keep/note.json";
const B: &str = "Blogger/Blogs/One/feed.atom";

#[test]
fn directory_only_until_choice() {
    for base in [0, (1u64 << 32) + 73] {
        for deflated in [false, true] {
            for descriptor in [false, true] {
                let data = vec![42; 81000];
                let z = build(&[K], &data, deflated, descriptor, base);
                let len = z.length().unwrap();
                assert!(z.scan().unwrap().keep);
                let mut expected = vec![(len - 22, 22)];
                if base > 0 {
                    expected.extend([(len - 42, 20), (len - 98, 56)]);
                }
                expected.push((
                    base + z.start as u64,
                    46 + K.len() + if base > 0 { 12 } else { 0 },
                ));
                assert_eq!(*z.reads.borrow(), expected);
                let mut zip = z.chosen();
                let loc = zip.members()[0].locator;
                let mut out = Vec::new();
                zip.read(loc, 90000, &mut out, &|| false).unwrap();
                assert_eq!(out, data);
            }
        }
    }
}

#[test]
fn claims_are_tentative_and_independent_of_order() {
    let mut names = [
        K,
        B,
        "Google\u{a0}Photos/Album/x.jpg",
        "Takeout/My Activity/Bard/MyActivity.json",
        "wrapper/apple_health_export/export.xml",
        "AppleJournalEntries/Entries/a.html",
        "conversations.json",
    ];
    let first = build(&names, b"abc", false, false, 0).scan().unwrap();
    names.reverse();
    assert_eq!(
        build(&names, b"abc", false, false, 0).scan().unwrap(),
        first
    );
    assert!(
        first.keep
            && first.blogger
            && first.photos
            && first.gemini
            && first.health
            && first.journal
            && first.chat
    );
    assert_eq!(first.keep_bytes + first.blogger_bytes, 6);
    let negative = build(
        &[
            "Keep/a/p.json",
            "Blogger/Blogs/a/b/feed.atom",
            "AppleJournalEntries/a.html",
            "chat/conversations.json",
            "conversations-001.json",
            "export.xml",
            "Keep/x.jpg",
        ],
        b"",
        false,
        false,
        0,
    )
    .scan()
    .unwrap();
    assert_eq!(
        negative,
        Listing {
            archive_bytes: negative.archive_bytes,
            entries: negative.entries,
            directory_bytes: negative.directory_bytes,
            other: true,
            ..Default::default()
        }
    );
    for name in [
        "Google Fotos/Album/a.jpg.supple.json",
        "Takeout/Fotky Google/Album/x.jpg",
        "Google Foto/Album/a.jpg.json",
        "Google Фото/x",
        "Google Снимки/y",
    ] {
        assert!(build(&[name], b"", false, false, 0).scan().unwrap().photos);
    }
    for name in [
        "Takeout/Unknown/Album/x.jpg(1).json",
        "Unknown/Album/x.jpg.supple.json",
        "Unknown/Album/x.heic",
        "Unknown/Album/x.mp4",
    ] {
        assert!(
            build(&[name], b"", false, false, 0)
                .scan()
                .unwrap()
                .possible_photos
        );
    }
}

#[test]
fn no_end_search_or_partial_claims() {
    let mut z = build(&[K], &[9; 100], false, false, 0);
    z.bytes.truncate(z.start - 10);
    assert_eq!(z.scan(), Err(Error::Invalid));
    assert_eq!(*z.reads.borrow(), [(z.bytes.len() as u64 - 22, 22)]);
    for name in ["a/../x", "/etc/file", "a\\b", "a//b", "C:foo", K] {
        assert!(build(&[K, name], b"", false, false, 0).scan().is_err());
    }
    for offset in [0, 1, 31] {
        let mut z = build(&[K, B], b"x", false, false, 0);
        d(&mut z.bytes, z.start + 46 + K.len() + 42, offset);
        assert_eq!(z.scan(), Err(Error::Invalid));
        assert!(z.reads.borrow().iter().all(|(p, _)| *p >= z.start as u64));
    }
    let mut z = build(&["a", "b"], b"x", false, false, 0);
    z.bytes[z.start..z.start + 94].rotate_left(47);
    assert!(z.scan().unwrap().other);
    for (field, value) in [(8, 1), (38, 0xa0000000), (20, u32::MAX)] {
        let mut z = build(&[K], "hi".as_bytes(), false, false, 0);
        d(&mut z.bytes, z.start + field, value);
        assert!(z.scan().is_err());
    }
    assert_eq!(
        build(&[&"a".repeat(4097)], b"", false, false, 0).scan(),
        Err(Error::Limit)
    );
}

#[test]
fn short_reads_and_cancel() {
    let mut z = build(&[K], b"ok", false, false, 0);
    z.limit = 3;
    assert!(z.scan().unwrap().keep);
    z.reads.borrow_mut().clear();
    assert_eq!(
        z.scan_until(&|| z.reads.borrow().len() >= 2),
        Err(Error::Cancelled)
    );
    assert_eq!(z.reads.borrow().len(), 2);
    let mut file = tempfile::tempfile().unwrap();
    file.write_all(&z.bytes).unwrap();
    let len = z.length().unwrap();
    assert_eq!(inspect(&file, len, &|| false), z.scan());
    assert_eq!(inspect(&file, len + 1, &|| false), Err(Error::Changed));
    let mut a = ChosenZip::open(&file, len, &|| false).unwrap();
    let wrong = z.chosen().members()[0].locator;
    assert_eq!(
        a.read(wrong, 20, &mut Vec::new(), &|| false),
        Err(Error::Invalid)
    );
}

#[test]
fn never_publish_failed_bytes() {
    let committed = Cell::new(0);
    let mut z = build(&[K], &[4; 100000], false, false, 0);
    for bad in [false, true] {
        if bad {
            z.bytes[z.start - 1] ^= 1;
        }
        let mut zip = z.chosen();
        let loc = zip.members()[0].locator;
        let mut provisional = Vec::new();
        assert_eq!(
            zip.read(loc, 10, &mut provisional, &|| false),
            Err(Error::Limit)
        );
        assert!(provisional.is_empty());
        let result = zip.read(loc, 100000, &mut provisional, &|| false);
        assert_eq!(provisional.len(), 100000);
        if result.is_ok() {
            committed.set(committed.get() + 1);
        } else {
            assert_eq!(result, Err(Error::Invalid));
        }
        assert_eq!(committed.get(), 1);
        for _ in 1..16 {
            let _ = zip.read(loc, 100000, &mut std::io::sink(), &|| false);
        }
        assert_eq!(
            zip.read(loc, 100000, &mut std::io::sink(), &|| false),
            Err(Error::Limit)
        );
    }
    let mut zip = z.chosen();
    let mut provisional = Vec::new();
    let loc = zip.members()[0].locator;
    assert_eq!(
        zip.read(loc, 100000, &mut provisional, &|| !z
            .reads
            .borrow()
            .is_empty()
            && z.reads.borrow().last().unwrap().1 == 32768),
        Err(Error::Cancelled)
    );
    assert!(provisional.is_empty());
}

#[test]
fn local_contradictions_and_excess_expansion() {
    let mut z = build(&[K], &[8; 100000], true, false, 0);
    let mut zip = z.chosen();
    let mut out = Vec::new();
    zip.read(zip.members()[0].locator, 100000, &mut out, &|| false)
        .unwrap();
    assert_eq!(out.len(), 100000);
    z.bytes[30] ^= 1;
    assert!(matches!(
        ChosenZip::from_input(&z, z.length().unwrap(), &|| false),
        Err(Error::Invalid)
    ));
    z.bytes[30] ^= 1;
    d(&mut z.bytes, 22, 5);
    d(&mut z.bytes, z.start + 24, 5);
    let mut zip = z.chosen();
    let mut out = Vec::new();
    assert_eq!(
        zip.read(zip.members()[0].locator, 5, &mut out, &|| false),
        Err(Error::Invalid)
    );
    assert!(out.is_empty());
}

#[test]
fn check_all_headers_after_choice_and_reject_ambiguous_names() {
    let mut z = build(&[K, B], b"x", false, false, 0);
    w(&mut z.bytes, 28, 7);
    assert!(z.scan().unwrap().keep);
    assert!(matches!(
        ChosenZip::from_input(&z, z.length().unwrap(), &|| false),
        Err(Error::Invalid)
    ));
    for names in [[K, "Keep/note.json"], ["Keep/note.json", K]] {
        assert_eq!(
            build(&names, b"x", false, false, 0).scan(),
            Err(Error::Invalid)
        );
    }
    let mut z = build(&[K, "Keep/other.json"], b"x", false, false, 0);
    assert!(z.scan().unwrap().keep);
    w(&mut z.bytes, z.start + 46 + K.len() + 32, 1);
    let end = z.bytes.len() - 22;
    z.bytes.insert(end, b'x');
    d(&mut z.bytes, end + 1 + 12, (end + 1 - z.start) as u32);
    assert_eq!(z.scan(), Err(Error::Unsupported));
}

#[test]
fn budgets_checked_before_directory_access() {
    let base = (1u64 << 32) + 1;
    for (n, size) in [(100001, 8 << 20), (10000, (32 << 20) + 1)] {
        let mut z = build(&[K], b"", false, false, base);
        let at = z.bytes.len() - 98;
        q(&mut z.bytes, at + 24, n);
        q(&mut z.bytes, at + 32, n);
        q(&mut z.bytes, at + 40, size);
        q(&mut z.bytes, at + 48, base + at as u64 - size);
        d(&mut z.bytes, at + 76 + 8, u32::MAX);
        d(&mut z.bytes, at + 76 + 12, u32::MAX);
        assert_eq!(z.scan(), Err(Error::Limit));
        assert_eq!(z.reads.borrow().len(), 3);
    }
}

#[test]
fn classic_count_boundary_and_zip64_above_it() {
    let names: Vec<_> = (0..65536).map(|i| format!("Keep/{i}.json")).collect();
    let names: Vec<_> = names.iter().map(String::as_str).collect();
    let z = build(&names[..65535], b"", false, false, 0);
    assert!(z.scan().unwrap().keep);
    let mut high = build(&names, b"", false, false, 1 << 33);
    let end = high.bytes.len() - 22;
    d(&mut high.bytes, end + 8, u32::MAX);
    assert!(high.scan().unwrap().keep);
}

#[test]
fn zip64_member_sizes_and_descriptor() {
    let mut z = build(&[K], b"yes", false, true, 0);
    let mut extra = [0; 20];
    w(&mut extra, 0, 1);
    w(&mut extra, 2, 16);
    q(&mut extra, 4, 3);
    q(&mut extra, 12, 3);
    d(&mut z.bytes, 18, u32::MAX);
    d(&mut z.bytes, 22, u32::MAX);
    w(&mut z.bytes, 28, 20);
    let header_end = 30 + K.len();
    z.bytes.splice(header_end..header_end, extra);
    let descriptor = z.start + 20 - 8;
    z.bytes
        .splice(descriptor..descriptor + 8, extra[4..].iter().copied());
    z.start += 28;
    d(&mut z.bytes, z.start + 20, u32::MAX);
    d(&mut z.bytes, z.start + 24, u32::MAX);
    w(&mut z.bytes, z.start + 30, 20);
    let end = z.bytes.len() - 22;
    z.bytes.splice(end..end, extra);
    d(&mut z.bytes, end + 20 + 12, (end + 20 - z.start) as u32);
    d(&mut z.bytes, end + 20 + 16, z.start as u32);
    assert_eq!(z.scan().unwrap().keep_bytes, 3);
    let mut zip = z.chosen();
    let mut out = Vec::new();
    zip.read(zip.members()[0].locator, 3, &mut out, &|| false)
        .unwrap();
    assert_eq!(out, b"yes");
}

pub(crate) fn sample_zip(name: &str, data: &[u8]) -> Vec<u8> {
    build(&[name], data, false, false, 0).bytes
}

#[test]
fn impossible_end_stops_at_first_probe_and_files_cannot_be_parents() {
    let mut z = Sample {
        bytes: sample_zip(K, b"x"),
        ..Default::default()
    };
    let end = z.bytes.len() - 22;
    d(&mut z.bytes, end + 8, u32::MAX);
    d(&mut z.bytes, end + 16, 4);
    assert_eq!(z.scan(), Err(Error::Invalid));
    assert_eq!(*z.reads.borrow(), [(end as u64, 22)]);
    for names in [
        ["Keep", "Keep/note.json"],
        ["Keep/note.json", "Keep"],
        ["Takeout/Keep", K],
    ] {
        assert_eq!(
            build(&names, b"", false, false, 0).scan(),
            Err(Error::Invalid)
        );
    }
    assert!(
        build(&["Keep/", "Keep/note.json"], b"", false, false, 0)
            .scan()
            .unwrap()
            .keep
    );
}

#[test]
fn unmatched_sibling_product_is_never_counted() {
    let sample = build(
        &["Takeout/Keep/a.json", "Takeout/Blogger/Blogs/x/not.atom"],
        b"abcd",
        false,
        false,
        0,
    );
    let evidence = crate::listing::scan(&Source {
        input: &sample,
        len: sample.bytes.len() as u64,
        cancel: &|| false,
    })
    .unwrap();
    assert!(evidence.keep && evidence.other && !evidence.blogger);
    assert_eq!((evidence.keep_bytes, evidence.blogger_bytes), (4, 0));
}

#[test]
fn apple_resources_and_unmatched_blogger_are_not_takeout_evidence() {
    let cases = [
        (
            [
                "AppleJournalEntries/Entries/a.html",
                "AppleJournalEntries/Resources/photo.jpg",
            ],
            true,
        ),
        (["Takeout/Keep/a.json", "Takeout/Blogger/notes.txt"], false),
    ];
    for (names, journal) in cases {
        let archive = build(&names, b"content", false, false, 0);
        let mut file = tempfile::tempfile().unwrap();
        std::io::Write::write_all(&mut file, &archive.bytes).unwrap();
        let info = crate::inspect(&file, archive.bytes.len() as u64, &|| false).unwrap();
        assert_eq!(info.journal, journal);
        assert!(!info.possible_photos);
        assert_eq!(info.blogger_bytes, 0);
        assert_eq!(info.keep, !journal);
    }
}

pub(crate) fn mixed_photos_zip() -> Vec<u8> {
    build(
        &[K, "Takeout/Google Photos/Album/still.jpg"],
        b"x",
        false,
        false,
        0,
    )
    .bytes
}

pub(crate) fn zip_entries(entries: &[(&str, &[u8])]) -> Vec<u8> {
    let mut bytes = vec![];
    let mut directory = vec![];
    for &(name, data) in entries {
        let off = bytes.len() as u64;
        let crc = crc32fast::hash(data);
        let mut h = [0; 30];
        d(&mut h, 0, 0x04034b50);
        w(&mut h, 4, 20);
        d(&mut h, 14, crc);
        d(&mut h, 18, data.len() as u32);
        d(&mut h, 22, data.len() as u32);
        w(&mut h, 26, name.len() as u16);
        let mut c = [0; 46];
        d(&mut c, 0, 0x02014b50);
        put(&mut c, 6, &h[4..28]);
        d(&mut c, 42, off as u32);
        directory.extend_from_slice(&c);
        directory.extend_from_slice(name.as_bytes());
        bytes.extend_from_slice(&h);
        bytes.extend_from_slice(name.as_bytes());
        bytes.extend_from_slice(data);
    }
    let start = bytes.len();
    bytes.extend_from_slice(&directory);
    let mut end = [0; 22];
    d(&mut end, 0, 0x06054b50);
    w(&mut end, 8, entries.len() as u16);
    w(&mut end, 10, entries.len() as u16);
    d(&mut end, 12, directory.len() as u32);
    d(&mut end, 16, start as u32);
    bytes.extend_from_slice(&end);
    bytes
}

pub(crate) fn write_sparse_stored_zip(path: &std::path::Path, entries: &[(&str, u64)]) -> u64 {
    use std::io::{Seek, SeekFrom};
    let mut file = std::fs::File::create(path).unwrap();
    let mut offset = 0u64;
    let mut directory = vec![];
    for &(name, len) in entries {
        let mut h = [0; 30];
        d(&mut h, 0, 0x04034b50);
        w(&mut h, 4, 20);
        d(&mut h, 18, u32::try_from(len).unwrap());
        d(&mut h, 22, u32::try_from(len).unwrap());
        w(&mut h, 26, name.len() as u16);
        let mut c = [0; 46];
        d(&mut c, 0, 0x02014b50);
        put(&mut c, 6, &h[4..28]);
        d(&mut c, 42, u32::try_from(offset).unwrap());
        directory.extend_from_slice(&c);
        directory.extend_from_slice(name.as_bytes());
        file.seek(SeekFrom::Start(offset)).unwrap();
        file.write_all(&h).unwrap();
        file.write_all(name.as_bytes()).unwrap();
        offset += 30 + name.len() as u64 + len;
    }
    let start = offset;
    file.seek(SeekFrom::Start(start)).unwrap();
    file.write_all(&directory).unwrap();
    let mut end = [0; 22];
    d(&mut end, 0, 0x06054b50);
    w(&mut end, 8, entries.len() as u16);
    w(&mut end, 10, entries.len() as u16);
    d(&mut end, 12, directory.len() as u32);
    d(&mut end, 16, u32::try_from(start).unwrap());
    file.write_all(&end).unwrap();
    let total = start + directory.len() as u64 + 22;
    assert_eq!(file.metadata().unwrap().len(), total);
    total
}
