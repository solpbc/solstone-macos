// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use super::*;
use crate::{ChosenZip, tests::sample_zip};
use std::{fs::File, io::Write};

fn picture(red: u8) -> Vec<u8> {
    let pixels = image::RgbImage::from_pixel(32, 16, image::Rgb([red, 20, 30]));
    let mut jpeg = vec![];
    JpegEncoder::new_with_quality(&mut jpeg, 90)
        .encode_image(&pixels)
        .unwrap();
    jpeg
}

fn file(bytes: &[u8]) -> File {
    let mut file = tempfile::tempfile().unwrap();
    file.write_all(bytes).unwrap();
    file
}

fn part<T>(number: usize, source: T) -> Part<T> {
    Part {
        series: "example".into(),
        number,
        total: None,
        source,
    }
}

fn zip(f: &File) -> ChosenZip<'_> {
    ChosenZip::open(f, f.metadata().unwrap().len(), &|| false).unwrap()
}

fn tgz(entries: &[(&str, &[u8])]) -> Vec<u8> {
    let gzip = flate2::write::GzEncoder::new(vec![], flate2::Compression::fast());
    let mut archive = tar::Builder::new(gzip);
    for &(name, data) in entries {
        let mut header = tar::Header::new_gnu();
        header.set_size(data.len() as u64);
        header.set_mode(0o600);
        header.set_cksum();
        archive.append_data(&mut header, name, data).unwrap();
    }
    archive.into_inner().unwrap().finish().unwrap()
}

fn loose(entries: &[(&str, &[u8])]) -> Inventory<usize> {
    scan_files(
        entries
            .iter()
            .enumerate()
            .map(|(i, (name, bytes))| GrantedFile {
                relative: name.to_string(),
                length: bytes.len() as u64,
                locator: i,
            }),
        |i, _| Ok(entries[*i].1.to_vec()),
        &|| false,
    )
    .unwrap()
}

const IMAGE: &str = "Takeout/Google Foto/Album/x(1).jpg";
const JSON: &str = "Takeout/Google Foto/Album/x.jpg.supplemental-metadata(1).json";
const SIDE:&[u8]=br#"{"title":"x.jpg","photoTakenTime":{"timestamp":"1609459200"},"creationTime":{"timestamp":"1700000000"},"favorited":true}"#;

#[test]
fn companion_in_another_part_matches_in_any_order_and_container() {
    let a = picture(210);
    let media = file(&sample_zip(IMAGE, &a));
    let side = file(&sample_zip(JSON, SIDE));
    let keep = file(&sample_zip("Takeout/Keep/attachment.jpg", &picture(64)));
    let blogger = file(&sample_zip("Blogger/Blogs/Sample/feed.atom", b"blog"));
    let set = || {
        vec![
            part(1, zip(&keep)),
            part(2, zip(&blogger)),
            part(3, zip(&side)),
            part(4, zip(&media)),
        ]
    };
    let mut forward = ZipSet::scan(set(), &|| false).unwrap();
    let reverse = ZipSet::scan(set().into_iter().rev().collect(), &|| false).unwrap();
    let entries = [(IMAGE, a.as_slice()), (JSON, SIDE)];
    let tgz = TgzSet::scan(vec![part(1, Cursor::new(tgz(&entries)))], &|| false).unwrap();
    let unpacked = loose(&entries);
    let fp = forward.inventory().fingerprint();
    assert_eq!(fp, reverse.inventory().fingerprint());
    assert_eq!(fp, tgz.inventory().fingerprint());
    assert_eq!(fp, unpacked.fingerprint());
    assert_eq!(unpacked.facts().len(), 1);
    let row = unpacked.facts().next().unwrap();
    assert!(row.favorite);
    assert!(
        matches!(&row.capture_time,CaptureTimeEvidence::ExactInstant {instant,..} if instant=="2021-01-01T00:00:00Z")
    );
    let p = forward.preview(fp, 0, &|| false).unwrap();
    assert_eq!(p.original_sha256, format!("{:x}", Sha256::digest(&a)));
    assert!(
        image::load_from_memory(&p.jpeg)
            .unwrap()
            .to_rgb8()
            .get_pixel(0, 0)[0]
            > 200
    );
}

#[test]
fn gap_mixed_snapshot_and_late_crc_failure_cannot_seal() {
    let mut data = sample_zip(IMAGE, &picture(8));
    data[30 + IMAGE.len() + 8] ^= 1;
    let f = file(&data);
    assert!(matches!(
        ZipSet::scan(vec![part(1, zip(&f)), part(3, zip(&f))], &|| false),
        Err(ScanError::Incomplete)
    ));
    let mut changed = part(2, zip(&f));
    changed.series = "other".into();
    assert!(matches!(
        ZipSet::scan(vec![part(1, zip(&f)), changed], &|| false),
        Err(ScanError::Mixed)
    ));
    assert!(ZipSet::scan(vec![part(1, zip(&f))], &|| false).is_err());
    assert!(ZipSet::scan(vec![part(1, zip(&f))], &|| true).is_err());
    for path in [
        "../x",
        "/Google Photos/x",
        "Takeout/Google Photos/../x.jpg",
        "X:/album/x.jpg",
        "a\\b",
    ] {
        assert_eq!(relative(path), Err(ScanError::UnsafePath));
    }
}

#[test]
fn only_selected_unchanged_stills_can_render() {
    let dark = picture(5);
    let light = picture(210);
    let entries = [
        (IMAGE, dark.as_slice()),
        ("Google Fotos/Album/light.jpg", light.as_slice()),
        ("Google Fotos/Album/x.mp4", b"movie"),
        ("Google Fotos/Album/y.heic", b"other"),
    ];
    let index = loose(&entries);
    assert_eq!(index.counts.unsupported, 1);
    assert_eq!(index.counts.undated, 2);
    let fp = index.fingerprint();
    let ordinal = index.items.iter().position(|i| i.locator == 1).unwrap();
    let copy = index
        .preview(
            fp,
            ordinal,
            |i| {
                assert_eq!(*i, 1);
                Ok(light.clone())
            },
            &|| false,
        )
        .unwrap();
    assert!(
        image::load_from_memory(&copy.jpeg)
            .unwrap()
            .to_rgb8()
            .get_pixel(0, 0)[0]
            > 200
    );
    assert!(!jpeg_has_metadata_segments(&copy.jpeg));
    assert!(matches!(
        index.preview(fp, ordinal, |_| Ok(dark.clone()), &|| false),
        Err(ScanError::Changed)
    ));
    assert!(matches!(
        index.preview(fp, ordinal, |_| panic!(), &|| true),
        Err(ScanError::Cancelled)
    ));
    let changed = loose(&entries[..1]);
    assert!(matches!(
        changed.preview(fp, 0, |_| panic!(), &|| false),
        Err(ScanError::Changed)
    ));
}

#[test]
fn sharing_trash_and_conflicts_survive_duplicate_album_copies() {
    let a = picture(42);
    let mut entries = [
        (IMAGE, a.as_slice()),
        (JSON, SIDE),
        ("Google Photos/Year/y.jpg", &a),
        (
            "Google Photos/Year/y.jpg.json",
            br#"{"googlePhotosOrigin":{"fromPartnerSharing":{}}}"#,
        ),
    ];
    let first = loose(&entries);
    entries.reverse();
    assert_eq!(first.fingerprint(), loose(&entries).fingerprint());
    let row = first.facts().next().unwrap();
    assert!(row.favorite && row.shared);
    assert_eq!(first.counts.duplicates, 1);
    entries[0].1 = br#"{"trashed":true}"#;
    let removed = loose(&entries);
    assert_eq!(removed.counts.trashed, 1);
    assert_eq!(removed.facts().len(), 0);
    entries[0].1 = br#"{"photoTakenTime":{"timestamp":"1500000000"}}"#;
    assert_eq!(loose(&entries).counts.ambiguous, 1);
}

#[test]
fn tgz_keeps_are_staged_together_and_invalid_trailers_fail() {
    let a = picture(18);
    let b = picture(215);
    let data = tgz(&[(IMAGE, &a), ("Google Photos/Album/other.jpg", &b)]);
    let mut set = TgzSet::scan(vec![part(1, Cursor::new(&data))], &|| false).unwrap();
    let fp = set.inventory().fingerprint();
    let mut seen = vec![];
    set.stage(fp, &[0, 1], &|| false, |ordinal, _| {
        seen.push(ordinal);
        Ok(())
    })
    .unwrap();
    seen.sort_unstable();
    assert_eq!(seen, [0, 1]);
    let mut bad = data.clone();
    *bad.last_mut().unwrap() ^= 1;
    assert!(TgzSet::scan(vec![part(1, Cursor::new(bad))], &|| false).is_err());
}

#[test]
fn unicode_collision_needs_unique_title_and_an_edit_only_borrows_time() {
    let prefix = "é".repeat(46);
    let base = format!("Google Photos/Year/{prefix}a.jpg");
    let other = format!("Google Photos/Year/{prefix}b.jpg");
    let side = format!("Google Photos/Year/{prefix}.json");
    let a = picture(11);
    let b = picture(12);
    let conflict = loose(&[
        (&base, &a),
        (&other, &b),
        (&side, br#"{"photoTakenTime":{"timestamp":1}}"#),
    ]);
    assert_eq!(conflict.counts.ambiguous, 2);
    assert_eq!(conflict.facts().len(), 0);
    let title=serde_json::json!({"title":format!("{prefix}a.jpg"),"photoTakenTime":{"timestamp":"1609459200"}}).to_string();
    let named = loose(&[(&base, &a), (&other, &b), (&side, title.as_bytes())]);
    assert_eq!(named.counts.undated, 1);
    assert_eq!(named.counts.ambiguous, 0);
    let edit = loose(&[
        ("Fotky Google/Album/x-modifié.jpg", &a),
        ("Fotky Google/Album/x.jpg.supple.json", SIDE),
        ("Fotky Google/Album/x.mp4", b"movie"),
    ]);
    let edited = edit.facts().next().unwrap();
    assert!(edited.edited && !edited.favorite);
    assert_eq!(edit.counts.undated, 0);
}

#[test]
fn upload_time_and_xmp_creation_do_not_supply_a_camera_date() {
    let a = picture(1);
    let missing = loose(&[
        (IMAGE, &a),
        (JSON, br#"{"creationTime":{"timestamp":"1700000000"}}"#),
    ]);
    assert_eq!(missing.counts.undated, 1);
    let time = |provenance| CaptureTimeEvidence::ExactInstant {
        instant: "2021-02-01T00:01:00Z".into(),
        recorded_offset_seconds: Some(-3600),
        precision: solstone_folder_sync::photo_contract::CaptureTimePrecision::Second,
        provenance,
    };
    assert_eq!(
        camera_time(time(CaptureTimeProvenance::EmbeddedXmp)),
        CaptureTimeEvidence::Missing
    );
    let camera = time(CaptureTimeProvenance::EmbeddedExif);
    assert_eq!(camera_time(camera.clone()), camera);
    let side = Companion::parse(SIDE).unwrap().unwrap();
    assert!(
        matches!(side.time(&camera),CaptureTimeEvidence::ExactInstant {instant,recorded_offset_seconds:Some(-3600),..} if instant=="2021-01-01T00:00:00Z")
    );
}

#[test]
fn render_rotates_and_removes_embedded_camera_metadata() {
    let mut jpeg = picture(110);
    // Little-endian TIFF orientation 6 (quarter turn clockwise).
    let mut body =
        b"Exif\0\0II*\0\x08\0\0\0\x01\0\x12\x01\x03\0\x01\0\0\0\x06\0\0\0\0\0\0\0".to_vec();
    let mut app = vec![0xff, 0xe1];
    app.extend_from_slice(&((body.len() + 2) as u16).to_be_bytes());
    app.append(&mut body);
    jpeg.splice(2..2, app);
    let scan = loose(&[(IMAGE, &jpeg)]);
    let preview = scan
        .preview(scan.fingerprint(), 0, |_| Ok(jpeg.clone()), &|| false)
        .unwrap();
    let upright = image::load_from_memory(&preview.jpeg).unwrap();
    assert_eq!((upright.width(), upright.height()), (16, 32));
    assert!(!jpeg_has_metadata_segments(&preview.jpeg));
}

#[test]
fn limits_refuse_before_read_and_unsupported_stills_never_compete() {
    let mut scan = Scan::<()>::default();
    assert_eq!(
        scan.member(IMAGE, MAX_STILL + 1, (), |_| panic!()),
        Err(ScanError::Limit)
    );
    assert_eq!(
        scan.member(JSON, MAX_JSON + 1, (), |_| panic!()),
        Err(ScanError::Limit)
    );
    assert_eq!(
        scan.member(IMAGE, MAX_TOTAL, (), |_| panic!()),
        Err(ScanError::Limit)
    );
    let bytes = picture(200);
    let mix = loose(&[
        (IMAGE, &bytes),
        ("Google Foto/Album/y.heic", b"unsupported"),
        ("Keep/note.jpg", &bytes),
    ]);
    assert_eq!(mix.facts().len(), 1);
    assert_eq!(mix.counts.unsupported, 1);
    assert_eq!(mix.counts.duplicates, 0);
}

mod operation {
    use super::*;
    use serde_json::{Value, json};
    use std::{
        cell::{Cell, RefCell},
        fs,
    };
    use transport::Error;

    #[derive(Default)]
    struct Fixture<'a> {
        ops: RefCell<Vec<String>>,
        checkpoints: RefCell<Vec<bool>>,
        reviewed: Cell<bool>,
        decline: bool,
        invalid: bool,
        mismatch: bool,
        unsupported: bool,
        downgrade: bool,
        forge: bool,
        changed: Option<&'a dyn Fn()>,
        on_confirm: Option<&'a dyn Fn()>,
    }
    impl Host for Fixture<'_> {
        fn cancelled(&self) -> bool {
            false
        }
        fn request(&self, message: Value) -> Result<Value, Error> {
            let op = message["op"].as_str().unwrap();
            if op != "post" {
                return Ok(match op {
                    "prepare" if self.unsupported || (self.downgrade && self.reviewed.get()) => {
                        json!({"capability":{"version":1,"mode":"in_place"}})
                    }
                    "prepare" => {
                        json!({"capability":{"version":2,"mode":"in_place","review":"dashboard"}})
                    }
                    "progress" => json!({}),
                    "checkpoint" => {
                        assert!(self.reviewed.get());
                        self.checkpoints
                            .borrow_mut()
                            .push(!message["value"].is_null());
                        json!({})
                    }
                    _ => panic!(),
                });
            }
            let action = &message["body"]["action"];
            let op = action["op"].as_str().unwrap();
            self.ops.borrow_mut().push(op.into());
            if op != "copy" {
                assert!(!message.to_string().contains("original_sha256"));
                assert!(!message.to_string().contains("jpeg"));
            }
            assert_eq!(message["body"]["version"], 2);
            if op != "start" {
                assert_eq!(message["body"]["review_id"], "c".repeat(64));
            }
            if op == "status" {
                if let Some(change) = self.changed {
                    change()
                }
                self.reviewed.set(true);
                if self.decline {
                    return Ok(json!({"review":"cancelled"}));
                }
            }
            if op == "claim"
                && let Some(change) = self.on_confirm
            {
                change();
            }
            let complete = op == "finish" || (op == "claim" && self.forge);
            Ok(match op {
                "start" => json!({"review_id":"c".repeat(64),"run":"0".repeat(64)}),
                "batch" => json!({"next":action["rows"].as_array().unwrap().len()}),
                "seal" | "status" | "claim" | "finish" => {
                    let pending = if complete {
                        vec![]
                    } else if self.invalid {
                        vec![999]
                    } else {
                        vec![0]
                    };
                    json!({"review":"approved","selected":1,"days":1,"pending":pending,"received":usize::from(complete),
                        "linked":0,"left_out":0,"suppressed":0,"complete":complete,
                        "import_id":matches!(op,"claim"|"finish").then_some("20260101_000000")})
                }
                "copy" => {
                    assert!(self.reviewed.get());
                    assert_eq!(action["ordinal"], 0);
                    json!({"result":"received","ordinal":usize::from(self.mismatch)})
                }
                "cancel" => json!({"cancelled":true}),
                _ => panic!(),
            })
        }
    }

    #[test]
    fn staging_limit_stops_a_confirmed_tgz_before_any_copy() {
        let input = file(&tgz(&[(IMAGE, &picture(22)), (JSON, SIDE)]));
        let grants = [Grant {
            file: &input,
            length: input.metadata().unwrap().len(),
            relative_name: "export.tgz",
        }];
        let fixture = Fixture::default();
        assert_eq!(
            worker::run_with_budget(&grants, &fixture, 1),
            Err(Error::Limit)
        );
        assert_eq!(
            *fixture.ops.borrow(),
            ["start", "batch", "seal", "status", "claim", "cancel"]
        );
        assert_eq!(*fixture.checkpoints.borrow(), [true, false]);
        let fixture = Fixture::default();
        run(&grants, &fixture).unwrap();
        assert!(fixture.ops.borrow().iter().any(|op| op == "copy"));
    }

    #[test]
    fn expansion_limit_differs_from_damaged_or_cancelled_gzip() {
        let scan = |bytes: Vec<u8>, cancel: bool| {
            TgzSet::scan(vec![part(1, Cursor::new(bytes))], &|| cancel).err()
        };
        let at_limit = tgz(&[(IMAGE, &vec![0; 1024 * 1024 - 1536])]);
        assert_eq!(scan(at_limit.clone(), false), None);
        assert_eq!(scan(at_limit.clone(), true), Some(ScanError::Cancelled));
        let mut corrupt = at_limit;
        corrupt.pop();
        assert_eq!(scan(corrupt, false), Some(ScanError::Unreadable));
        for size in [1024 * 1024 - 1024, 1024 * 1024 + 1024] {
            assert_eq!(
                scan(tgz(&[(IMAGE, &vec![0; size])]), false),
                Some(ScanError::Limit)
            );
        }
    }

    #[test]
    fn only_reviewed_selected_previews_are_sent() {
        let a = file(&sample_zip(IMAGE, &picture(10)));
        let b = file(&sample_zip(JSON, SIDE));
        let grants = [
            Grant {
                file: &a,
                length: a.metadata().unwrap().len(),
                relative_name: "takeout-001.zip",
            },
            Grant {
                file: &b,
                length: b.metadata().unwrap().len(),
                relative_name: "takeout-002.zip",
            },
        ];
        let fixture = Fixture::default();
        run(&grants, &fixture).unwrap();
        assert_eq!(
            *fixture.ops.borrow(),
            [
                "start", "batch", "seal", "status", "claim", "copy", "finish"
            ]
        );
        for fixture in [
            Fixture {
                downgrade: true,
                ..Default::default()
            },
            Fixture {
                decline: true,
                ..Default::default()
            },
            Fixture {
                invalid: true,
                ..Default::default()
            },
            Fixture {
                unsupported: true,
                ..Default::default()
            },
        ] {
            assert!(run(&grants, &fixture).is_err());
            assert!(
                !fixture
                    .ops
                    .borrow()
                    .iter()
                    .any(|op| op == "copy" || op == "claim")
            );
        }
        let forged = Fixture {
            forge: true,
            ..Default::default()
        };
        assert_eq!(run(&grants, &forged), Err(Error::InvalidReply));
        assert!(!forged.ops.borrow().iter().any(|op| op == "copy"));
        let fixture = Fixture {
            mismatch: true,
            ..Default::default()
        };
        assert_eq!(run(&grants, &fixture), Err(Error::InvalidReply));
        assert_eq!(fixture.ops.borrow().last().unwrap(), "cancel");
        for status in [307, 503] {
            assert!(transport::response(status, br#"{"complete":true}"#).is_err());
        }
    }

    fn scratch_directory() -> tempfile::TempDir {
        #[cfg(target_os = "macos")]
        let tmp = tempfile::tempdir_in("/private/tmp");
        #[cfg(not(target_os = "macos"))]
        let tmp = tempfile::tempdir();
        tmp.unwrap()
    }

    #[test]
    fn empty_folder_is_not_an_unsupported_journal() {
        let dir = scratch_directory();
        let root = crate::discovery::DirectoryGrant::open(dir.path()).unwrap();
        assert_eq!(
            run_directory(&root, &Fixture::default()),
            Err(Error::Scan(ScanError::NoPhotos))
        );
    }

    #[cfg(unix)]
    #[test]
    fn pinned_directory_refuses_a_replacement_before_scanning() {
        let dir = scratch_directory();
        let path = dir.path().join("folder");
        fs::create_dir(&path).unwrap();
        let root = crate::discovery::DirectoryGrant::open(&path).unwrap();
        fs::rename(&path, dir.path().join("old")).unwrap();
        fs::create_dir(&path).unwrap();
        let fixture = Fixture::default();
        assert_eq!(run_directory(&root, &fixture), Err(Error::Changed));
        assert!(fixture.ops.borrow().is_empty());
    }

    #[cfg(unix)]
    #[test]
    fn changing_an_album_after_review_stops_the_selected_read() {
        let dir = scratch_directory();
        let album = dir.path().join("Takeout/Google Foto/Album");
        fs::create_dir_all(&album).unwrap();
        fs::write(dir.path().join(JSON), SIDE).unwrap();
        fs::write(dir.path().join(IMAGE), picture(44)).unwrap();
        let root = crate::discovery::DirectoryGrant::open(dir.path()).unwrap();
        let replace = || {
            let parent = album.parent().unwrap();
            let old = dir.path().join("old");
            fs::rename(parent, &old).unwrap();
            fs::create_dir(parent).unwrap();
            fs::rename(old.join("Album"), &album).unwrap();
        };
        let fixture = Fixture {
            on_confirm: Some(&replace),
            ..Default::default()
        };
        assert_eq!(run_directory(&root, &fixture), Err(Error::Changed));
        assert!(!fixture.ops.borrow().iter().any(|op| op == "copy"));
    }

    #[test]
    fn directory_is_bounded_and_rechecked_after_review() {
        let dir = scratch_directory();
        let album = dir.path().join("Takeout/Google Foto/Album");
        fs::create_dir_all(&album).unwrap();
        let side = dir.path().join(JSON);
        fs::write(&side, SIDE).unwrap();
        fs::write(dir.path().join(IMAGE), picture(44)).unwrap();
        fs::write(album.join(".DS_Store"), b"").unwrap();
        for i in 0..256 {
            fs::write(album.join(format!("ignore{i}.txt")), b"").unwrap()
        }
        for root in [
            dir.path(),
            dir.path().join("Takeout").as_path(),
            album.parent().unwrap(),
        ] {
            let grant = crate::discovery::DirectoryGrant::open(root).unwrap();
            run_directory(&grant, &Fixture::default()).unwrap();
        }
        let root = crate::discovery::DirectoryGrant::open(dir.path()).unwrap();
        let change = || fs::write(&side, [SIDE, b" "].concat()).unwrap();
        let fixture = Fixture {
            changed: Some(&change),
            ..Default::default()
        };
        assert_eq!(run_directory(&root, &fixture), Err(Error::Changed));
        assert!(!fixture.ops.borrow().iter().any(|op| op == "copy"));
        #[cfg(unix)]
        {
            std::os::unix::fs::symlink(&side, album.join("link.json")).unwrap();
            assert_eq!(
                run_directory(&root, &Fixture::default()),
                Err(Error::Scan(ScanError::UnsafePath))
            );
        }
    }

    #[test]
    fn checkpoint_has_only_opaque_tokens_and_fingerprint() {
        let dir = tempfile::tempdir().unwrap();
        let store = Checkpoint::new(dir.path());
        let value =
            json!({"review_id":"c".repeat(64),"run":"a".repeat(64),"fingerprint":"b".repeat(64)});
        assert!(store.load().unwrap().is_null());
        store.save(&value).unwrap();
        let mut corrupt = value.clone();
        corrupt["name"] = json!("private");
        assert!(store.save(&corrupt).is_err());
        assert_eq!(store.load().unwrap(), value);
        store.clear().unwrap();
        assert!(store.load().unwrap().is_null());
    }
}

mod controls {
    use super::*;
    use serde_json::{Value, json};
    use std::{
        sync::{
            Arc, Mutex,
            atomic::{AtomicBool, Ordering},
            mpsc,
        },
        time::Duration,
    };
    use transport::Error;
    struct Journal {
        signal: mpsc::Sender<()>,
        calls: Mutex<Vec<String>>,
        current: AtomicBool,
        decision: Mutex<mpsc::Receiver<()>>,
    }
    impl Peer for Journal {
        fn changed(&self) {
            let _ = self.signal.send(());
        }
        fn current(&self) -> bool {
            self.current.load(Ordering::Acquire)
        }
        fn capability(&self) -> Result<Value, Error> {
            Ok(json!({"version":2,"mode":"in_place","review":"dashboard"}))
        }
        fn post(&self, body: &Value) -> Result<Value, Error> {
            let op = body["action"]["op"].as_str().unwrap();
            self.calls.lock().unwrap().push(op.to_string());
            if op == "status" {
                self.changed();
                self.decision
                    .lock()
                    .unwrap()
                    .recv_timeout(Duration::from_secs(5))
                    .unwrap();
            }
            Ok(match op {
                "start" => json!({"review_id":"c".repeat(64),"run":"a".repeat(64)}),
                "batch" => json!({"next":1}),
                "cancel" => json!({"cancelled":true}),
                "copy" => json!({"ordinal":0,"result":"received"}),
                _ => {
                    let done = op == "finish";
                    let pending = if done { vec![] } else { vec![0] };
                    json!({"review":"approved","selected":1,"days":1,"pending":pending,"import_id":matches!(op,"claim"|"finish").then_some("20260101_120000"),"complete":done,"received":usize::from(done),"linked":0,"left_out":0,"suppressed":0})
                }
            })
        }
    }

    fn part(n: usize) -> OwnedGrant {
        let data = picture(19);
        let entries = match n {
            1 => vec![(IMAGE, data.as_slice())],
            2 => vec![(JSON, SIDE)],
            _ => vec![("Takeout/Keep/note.json", b"{}".as_slice())],
        };
        let input = file(&tgz(&entries));
        OwnedGrant {
            length: input.metadata().unwrap().len(),
            file: input,
            relative_name: format!("export-{n:03}.tar.gz"),
        }
    }

    #[test]
    fn manual_picker_rejects_entire_choice_and_retries_complete_batches() {
        #[cfg(target_os = "macos")]
        let dir = tempfile::tempdir_in("/private/tmp").unwrap();
        #[cfg(windows)]
        let dir = tempfile::tempdir_in(std::env::current_dir().unwrap()).unwrap();
        #[cfg(target_os = "linux")]
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        let old =
            json!({"review_id":"c".repeat(64),"run":"a".repeat(64),"fingerprint":"b".repeat(64)});
        Checkpoint::new(root).save(&old).unwrap();
        let (signal, events) = mpsc::channel();
        let (approve, decision) = mpsc::channel();
        let peer = Arc::new(Journal {
            signal,
            calls: Mutex::new(vec![]),
            current: AtomicBool::new(true),
            decision: Mutex::new(decision),
        });
        let paths: Vec<_> = (1..=129)
            .map(|n| {
                let path = root.join(format!("takeout-{n:03}.zip"));
                let data = match n {
                    1 => sample_zip(IMAGE, &picture(19)),
                    129 => sample_zip(JSON, SIDE),
                    _ => sample_zip("Takeout/Keep/note.json", b"{}"),
                };
                std::fs::write(&path, data).unwrap();
                path
            })
            .collect();
        let bad = root.join("wrong.txt");
        std::fs::write(&bad, b"other").unwrap();
        let missing = root.join("missing.zip");
        let folder = root.join("local");
        std::fs::create_dir(&folder).unwrap();
        let ctrl = Controller::new(root, peer.clone());
        for (action, choice, reason) in [
            ("pick_archives", paths.clone(), "picker_limit"),
            ("add_more_parts", paths.clone(), "picker_limit"),
            ("add_more_parts", vec![bad], "unreadable_input"),
            (
                "relocate_export",
                vec![paths[0].clone(), missing.clone()],
                "unreadable_input",
            ),
            ("pick_folder", vec![missing], "unsupported_location"),
            (
                "pick_folder",
                vec![folder.clone(), paths[0].clone()],
                "unsupported_location",
            ),
            (
                "pick_export",
                vec![paths[0].clone(), folder.clone()],
                "unreadable_input",
            ),
        ] {
            ctrl.pick("pick_archives", &paths[..1]).unwrap();
            let prior = ctrl.state();
            assert_eq!(prior["can_start_scan"], true);
            ctrl.pick(action, &[]).unwrap();
            assert_eq!(ctrl.state(), prior);
            ctrl.pick(action, &choice).unwrap();
            let state = ctrl.state();
            assert_eq!(state["blocking_issue"]["kind"], reason);
            assert_eq!(state["items"], json!([]));
            assert_eq!(state["can_start_scan"], false);
            for op in ["start_scan", "rescan_to_resume", "retry_run"] {
                assert_eq!(ctrl.action(op, ""), Err(Error::Conflict));
            }
            ctrl.action("dismiss_run", "").unwrap();
            assert_eq!(Checkpoint::new(root).load().unwrap(), old);
        }
        drop(ctrl);
        let ctrl = Controller::new(root, peer.clone());
        assert_eq!(ctrl.state()["reason"], "app_restarted");
        // Explicitly abandon the old recovery before testing a new scan.
        ctrl.action("dismiss_run", "").unwrap();
        ctrl.pick("pick_folder", &[folder]).unwrap();
        assert_eq!(ctrl.state()["can_start_scan"], true);
        ctrl.pick("pick_archives", &paths[..128]).unwrap();
        ctrl.pick("add_more_parts", &paths[128..]).unwrap();
        let state = ctrl.state();
        assert_eq!(state["items"].as_array().unwrap().len(), 129);
        assert_eq!(state["can_start_scan"], true);
        assert!(peer.calls.lock().unwrap().is_empty());
        ctrl.action("start_scan", "").unwrap();
        while ctrl.state()["kind"] == "scanning" {
            events.recv_timeout(Duration::from_secs(10)).unwrap();
        }
        assert_eq!(ctrl.state()["kind"], "ready_to_review");
        assert_eq!(ctrl.pick("pick_archives", &paths), Err(Error::Conflict));
        approve.send(()).unwrap();
        while matches!(
            ctrl.state()["kind"].as_str(),
            Some("ready_to_review" | "transferring")
        ) {
            events.recv_timeout(Duration::from_secs(10)).unwrap();
        }
        assert_eq!(ctrl.state()["received_count"], 1);
        assert_eq!(
            *peer.calls.lock().unwrap(),
            [
                "start", "batch", "seal", "status", "claim", "copy", "finish"
            ]
        );
    }

    #[test]
    fn limit_on_prepare_or_add_blocks_start_and_preserves_prior_recovery() {
        let dir = tempfile::tempdir().unwrap();
        let old =
            json!({"review_id":"c".repeat(64),"run":"a".repeat(64),"fingerprint":"b".repeat(64)});
        let store = Checkpoint::new(dir.path());
        store.save(&old).unwrap();
        for add in [false, true] {
            let (signal, events) = mpsc::channel();
            let peer = Arc::new(Journal {
                decision: Mutex::new(mpsc::channel().1),
                signal,
                calls: Mutex::new(vec![]),
                current: AtomicBool::new(true),
            });
            let ctrl = Controller::new(dir.path(), peer.clone());
            assert_eq!(ctrl.state()["reason"], "app_restarted");
            if add {
                ctrl.prepare(vec![part(1)], "manual").unwrap();
                events.try_recv().unwrap();
                ctrl.add(vec![part(1025)]).unwrap();
            } else {
                ctrl.prepare(vec![part(1025)], "manual").unwrap();
            }
            events.try_recv().unwrap();
            let state = ctrl.state();
            assert_eq!(state["kind"], "failed");
            assert_eq!(state["reason"], "limit");
            assert_eq!(state["input_kind"], "archives");
            assert_eq!(state["has_tgz"], true);
            assert_eq!(state["can_retry"], false);
            for action in ["start_scan", "retry_run", "rescan_to_resume"] {
                assert_eq!(ctrl.action(action, ""), Err(Error::Conflict));
            }
            assert!(peer.calls.lock().unwrap().is_empty());
            ctrl.action("dismiss_run", "").unwrap();
            assert_eq!(store.load().unwrap(), old);
        }
    }

    #[test]
    fn explicit_scan_and_review_gate_delivery_and_release_the_slot() {
        for cancel in [true, false] {
            let dir = tempfile::tempdir().unwrap();
            let (signal, events) = mpsc::channel();
            let (approve, decision) = mpsc::channel();
            let journal = Arc::new(Journal {
                decision: Mutex::new(decision),
                signal,
                calls: Mutex::new(vec![]),
                current: AtomicBool::new(true),
            });
            let controller = Controller::new(dir.path(), journal.clone());
            let wait = |phase: &str| {
                loop {
                    let state = controller.state();
                    if state["kind"] == phase {
                        return state;
                    }
                    events.recv_timeout(Duration::from_secs(5)).unwrap();
                }
            };
            controller
                .prepare(vec![part(1), part(3)], "manual")
                .unwrap();
            assert_eq!(
                controller.state()["blocking_issue"]["missing_numbers"],
                json!([2])
            );
            assert_eq!(controller.action("start_scan", ""), Err(Error::Conflict));
            controller.add(vec![part(2)]).unwrap();
            assert!(journal.calls.lock().unwrap().is_empty());
            controller.action("start_scan", "").unwrap();
            let offer = wait("ready_to_review");
            assert!(offer.get("run_id").is_none());
            assert_eq!(offer["review_id"], "c".repeat(64));
            while !journal
                .calls
                .lock()
                .unwrap()
                .iter()
                .any(|op| op == "status")
            {
                events.recv_timeout(Duration::from_secs(5)).unwrap();
            }
            assert_eq!(
                controller.action("confirm_import", "stale"),
                Err(Error::Conflict)
            );
            assert_eq!(controller.action("start_scan", ""), Err(Error::Conflict));
            if cancel {
                controller.action("cancel_run", "").unwrap();
                approve.send(()).unwrap();
                wait("cancelled");
                assert_eq!(
                    *journal.calls.lock().unwrap(),
                    ["start", "batch", "seal", "status", "cancel"]
                );
            } else {
                for action in ["confirm_import", "select_range"] {
                    assert_eq!(
                        controller.action(action, offer["review_id"].as_str().unwrap()),
                        Err(Error::Conflict)
                    );
                }
                approve.send(()).unwrap();
                let done = wait("completed");
                assert_eq!(done["received_count"], 1);
                assert_eq!(done["matched_on_receipt"], 0);
                assert!(done.get("available_count").is_none());
                assert_eq!(
                    *journal.calls.lock().unwrap(),
                    [
                        "start", "batch", "seal", "status", "claim", "copy", "finish"
                    ]
                );
            }
            controller.clear().unwrap();
            assert_eq!(controller.state()["kind"], "idle");
            assert!(Checkpoint::new(dir.path()).load().unwrap().is_null());
        }
    }
}

#[test]
fn photos_checked_counts_files_once_without_counting_companions_or_video() {
    let a = picture(9);
    let inventory = loose(&[
        (IMAGE, &a),
        ("Google Photos/duplicate.jpg", &a),
        ("Google Photos/a.heic", b"x"),
        ("Google Photos/b.jpg", b"?"),
        ("Google Photos/c.mov", b"x"),
        ("Google Photos/b.json", b"{"),
    ]);
    let c = &inventory.counts;
    assert_eq!(inventory.items.len(), 1);
    assert_eq!(
        (
            c.undated,
            c.duplicates,
            c.unsupported,
            c.unreadable,
            c.metadata_errors,
            c.videos
        ),
        (1, 1, 1, 1, 1, 1)
    );
    assert_eq!(c.checked(inventory.items.len()), 4);
}
