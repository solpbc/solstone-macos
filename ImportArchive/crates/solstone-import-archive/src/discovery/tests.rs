// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use super::*;
use crate::tests::sample_zip;
use tempfile::TempDir;

fn catalog() -> Value {
    json!({"version":1,"import_discovery":{"version":1,"formats":["keep","blogger","gemini","health","journal","enex","chat"]}})
}
fn service(dir: &TempDir) -> Discovery {
    #[cfg(unix)]
    let home = dir.path().canonicalize().unwrap();
    #[cfg(windows)]
    let home = dir.path().to_owned();
    let root = home.join("Descargas");
    fs::create_dir_all(&root).unwrap();
    let d = Discovery::new(&home, home.clone(), Some(root));
    d.update("pair", "a b", Some(&catalog()), false);
    d
}
fn add(path: &Path, data: &[u8]) {
    fs::write(path, data).unwrap();
    File::options()
        .write(true)
        .open(path)
        .unwrap()
        .set_modified(SystemTime::now() - std::time::Duration::from_secs(10))
        .unwrap();
}
fn act(d: &Discovery, op: &str, id: &str) -> Effect {
    d.action("pair", op, id).unwrap()
}
fn id(v: &Value) -> &str {
    v["id"].as_str().unwrap()
}

#[test]
fn baseline_arrival_rename_stop_and_relaunch() {
    let dir = temp();
    let d = service(&dir);
    let root = d.downloads.as_ref().unwrap();
    add(&root.join("one.enex"), b"not opened");
    act(&d, "check_downloads", "");
    let v = d.state();
    assert_eq!(v["one_time"]["phase"], "complete", "{v}");
    act(&d, "enable_repeat", id(&v["one_time"]));
    assert_eq!(d.state()["unseen"], 0);
    let initial = d.state();
    add(&root.join("two.enex"), b"two");
    act(&d, "check_now", "");
    act(&d, "seen", id(&initial["repeat_check"]));
    let v = d.state();
    assert_eq!(v["unseen"], 1);
    act(&d, "dismiss", id(&v["repeat_check"]["rows"][1]));
    fs::rename(root.join("two.enex"), root.join("three.enex")).unwrap();
    let d = service(&dir);
    act(&d, "tick", "");
    let v = d.state();
    assert_eq!(v["repeat_check"]["rows"][1]["dismissed"], true);
    assert_eq!(v["unseen"], 0);
    act(&d, "recover", id(&v["repeat_check"]["rows"][1]));
    act(
        &d,
        "check_folder",
        dir.path().join("missing").to_str().unwrap(),
    );
    assert_eq!(d.state()["one_time"]["phase"], "unavailable");
    assert!(d.state()["repeat_check"].is_object());
    d.update("pair", "a b", None, true);
    assert_eq!(
        d.state(),
        json!({"unseen":0,"capability_issue":"offline","locked":true})
    );
    d.update("pair", "a b", None, false);
    fs::rename(root, dir.path().join("moved")).unwrap();
    fs::create_dir(root).unwrap();
    act(&d, "check_now", "");
    assert_eq!(d.state()["repeat_check"]["phase"], "paused");
    assert_eq!(d.state()["repeat_check"]["rows"], json!([]));
    act(&d, "stop", id(&d.state()["repeat_check"]));
    assert!(!service(&dir).subscribed());
}
#[test]
fn one_shot_rechecks_and_hands_off_only_the_checked_object() {
    let dir = temp();
    let d = service(&dir);
    let path = d.downloads.as_ref().unwrap().join("test.zip");
    let keep = sample_zip("Takeout/Keep/test.json", b"x");
    add(&path, &keep);
    act(&d, "check_downloads", "");
    act(&d, "choose", id(&d.state()["one_time"]["rows"][0]));
    let confirm = d.state()["confirmation"].clone();
    fs::rename(&path, dir.path().join("old")).unwrap();
    add(&path, &keep);
    assert!(d.action("pair", "confirm", id(&confirm)).is_err());
    act(&d, "check_downloads", "");
    act(&d, "choose", id(&d.state()["one_time"]["rows"][0]));
    let c = d.state()["confirmation"].clone();
    let Effect::Import(mut choice) = act(&d, "confirm", id(&c)) else {
        panic!()
    };
    assert!(d.current(&choice));
    let mut data = vec![];
    choice.file.read_to_end(&mut data).unwrap();
    assert_eq!(data, keep);
    d.finish(&choice, true).unwrap();
    assert_eq!(d.state()["one_time"]["rows"], json!([]));
    assert!(d.action("pair", "confirm", id(&c)).is_err());
}
#[test]
fn fresh_part_evidence_invalidates_an_ordinary_confirmation() {
    let dir = temp();
    let d = service(&dir);
    let root = d.downloads.as_ref().unwrap();
    for name in ["takeout-20261211-001.zip", "takeout-20261211-003.zip"] {
        add(&root.join(name), &sample_zip("Takeout/Keep/n.json", b"n"));
    }
    act(&d, "check_downloads", "");
    let v = d.state();
    assert_eq!(v["one_time"]["rows"][0]["gap"], true);
    act(&d, "choose", id(&v["one_time"]["rows"][0]));
    let c = d.state()["confirmation"].clone();
    add(
        &root.join("takeout-20261211-005.zip"),
        &sample_zip("Takeout/Google Photos/photo.jpg", b"x"),
    );
    assert!(d.action("pair", "confirm", id(&c)).is_err());
    act(&d, "check_downloads", "");
    assert_eq!(d.state()["one_time"]["rows"], json!([]));
}
#[test]
fn no_grant_broadening_or_capability_inference() {
    let dir = temp();
    let d = service(&dir);
    assert!(
        d.action("pair", "check_folder", dir.path().to_str().unwrap())
            .is_err()
    );
    let root = d.downloads.as_ref().unwrap();
    #[cfg(unix)]
    std::os::unix::fs::symlink(dir.path().join("private"), root.join("linked.zip")).unwrap();
    add(&root.join("wrong.zip"), b"bad");
    add(&root.join(".hidden.enex"), b"x");
    act(&d, "check_downloads", "");
    let v = d.state();
    assert_eq!(v["one_time"]["phase"], "partial");
    assert_eq!(v["one_time"]["rows"], json!([]));
    for invalid in [
        json!({}),
        json!({"version":1,"import_discovery":{"version":2,"formats":["keep"]}}),
        json!({"version":1,"import_discovery":{"version":1,"formats":["keep",false]}}),
    ] {
        d.update("pair", "a b", Some(&invalid), false);
        assert_eq!(d.state()["capability_issue"], "unsupported");
        assert!(d.action("pair", "check_downloads", "").is_err());
    }
}

fn temp() -> TempDir {
    #[cfg(target_os = "macos")]
    let dir = TempDir::new_in("/private/tmp");
    #[cfg(windows)]
    let dir = TempDir::new_in(std::env::current_dir().unwrap());
    #[cfg(target_os = "linux")]
    let dir = TempDir::new();
    dir.unwrap()
}

#[test]
fn uncertain_sibling_or_unreadable_part_prevents_ordinary_transfer() {
    let dir = temp();
    let d = service(&dir);
    let root = d.downloads.as_ref().unwrap();
    add(
        &root.join("takeout-date-001.zip"),
        &sample_zip("Keep/a.json", b"a"),
    );
    let sibling = root.join("takeout-date-002.zip");
    for bytes in [
        sample_zip("Takeout/Unknown/Album/file.jpg", b"b"),
        b"incomplete".to_vec(),
    ] {
        add(&sibling, &bytes);
        act(&d, "check_downloads", "");
        let state = d.state();
        assert_eq!(state["one_time"]["phase"], "partial");
        assert_eq!(state["one_time"]["rows"], json!([]));
    }
    let mut enabled = catalog();
    enabled["takeout_photos"] = json!({"version":2,"mode":"in_place","review":"dashboard"});
    d.update_local("pair", "a b", Some(&enabled), false, true);
    add(
        &sibling,
        &sample_zip("Takeout/Google Photos/Album/file.jpg", b"b"),
    );
    act(&d, "check_downloads", "");
    let state = d.state();
    assert_eq!(state["one_time"]["rows"], json!([]));
    let d = d.with_photos_slot();
    for invalid in [
        json!({"version":1,"mode":"in_place"}),
        json!({"version":2,"mode":"in_place"}),
        json!({"version":2,"mode":"in_place","review":"desktop"}),
    ] {
        let mut old = catalog();
        old["takeout_photos"] = invalid;
        d.update_local("pair", "a b", Some(&old), false, true);
        act(&d, "check_downloads", "");
        assert_eq!(d.state()["one_time"]["rows"], json!([]));
        assert!(d.state()["capability_issue"].is_null());
    }
    d.update_local("pair", "a b", Some(&enabled), false, true);
    act(&d, "check_downloads", "");
    let state = d.state();
    let rows = state["one_time"]["rows"].as_array().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0]["kind"], "takeout_photos");
    assert!(d.action("pair", "choose", id(&rows[0])).is_err());
    let prepare = |row: &Value| {
        use crate::photos::{Controller, OwnedGrant, Peer, transport::Error};
        struct Offline;
        impl Peer for Offline {
            fn current(&self) -> bool {
                true
            }
            fn capability(&self) -> std::result::Result<Value, Error> {
                panic!("no scan before explicit start")
            }
            fn post(&self, _: &Value) -> std::result::Result<Value, Error> {
                panic!("no transfer before explicit start")
            }
            fn changed(&self) {}
        }
        let Effect::Photos(files) = act(&d, "prepare_photos", id(row)) else {
            panic!()
        };
        let controller = Controller::new(dir.path(), Arc::new(Offline));
        controller
            .prepare(
                files
                    .into_iter()
                    .map(|c| OwnedGrant {
                        relative_name: c.path.file_name().unwrap().to_str().unwrap().into(),
                        file: c.file,
                        length: c.length,
                    })
                    .collect(),
                "discovery",
            )
            .unwrap();
        controller.state()
    };
    let prep = prepare(&rows[0]);
    assert_eq!(prep["kind"], "preparing");
    assert_eq!(prep["items"].as_array().unwrap().len(), 2);
    assert_eq!(prep["can_start_scan"], true);
    let first = sibling.with_file_name("takeout-date-001.zip");
    add(&first, &sample_zip("Keep/replaced.json", b"new"));
    assert!(d.action("pair", "prepare_photos", id(&rows[0])).is_err());
    fs::remove_file(first).unwrap();
    act(&d, "check_downloads", "");
    let state = d.state();
    let prep = prepare(&state["one_time"]["rows"][0]);
    assert_eq!(prep["can_start_scan"], false);
    assert_eq!(prep["blocking_issue"]["missing_numbers"], json!([1]));
    d.update_local("pair", "a b", Some(&enabled), false, false);
    act(&d, "check_downloads", "");
    assert_eq!(d.state()["one_time"]["rows"], json!([]));
}

#[test]
fn small_mixed_export_requires_both_storage_and_current_dashboard_capability() {
    let dir = temp();
    let d = service(&dir).with_photos_slot();
    let root = d.downloads.as_ref().unwrap();
    add(&root.join("a.zip"), &crate::tests::mixed_photos_zip());
    add(&root.join("b.zip"), &sample_zip("Keep/note.json", b"x"));
    let mut enabled = catalog();
    enabled["takeout_photos"] = json!({"version":2,"mode":"in_place","review":"dashboard"});
    d.update_local("pair", "a b", Some(&enabled), false, true);
    act(&d, "check_downloads", "");
    let state = d.state();
    let row = &state["one_time"]["rows"][0];
    assert_eq!(row["kind"], "takeout_photos");
    assert_eq!(row["mixed"], true);
    assert!(d.action("pair", "choose", id(row)).is_err());
    assert!(matches!(
        act(&d, "prepare_photos", id(row)),
        Effect::Photos(_)
    ));
    d.update_local("pair", "a b", Some(&catalog()), false, true);
    assert!(d.action("pair", "prepare_photos", id(row)).is_err());
    act(&d, "check_downloads", "");
    let state = d.state();
    let rows = state["one_time"]["rows"].as_array().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0]["kind"], "keep");
    act(&d, "choose", id(&rows[0]));
    assert!(d.state()["confirmation"].is_object());
}

#[test]
fn pairing_lock_and_partial_rescan_preserve_only_eligible_state() {
    let dir = temp();
    let d = service(&dir);
    let root = d.downloads.as_ref().unwrap();
    add(&root.join("one.enex"), b"content");
    act(&d, "check_downloads", "");
    act(&d, "enable_repeat", id(&d.state()["one_time"]));
    act(&d, "dismiss", id(&d.state()["repeat_check"]["rows"][0]));
    add(&root.join("broken.zip"), b"broken");
    act(&d, "check_now", "");
    let state = d.state();
    assert_eq!(state["repeat_check"]["phase"], "partial");
    assert_eq!(state["repeat_check"]["rows"][0]["dismissed"], true);
    assert!(!d.state_for("other")["repeat_check"].is_object());
    act(&d, "recover", id(&state["repeat_check"]["rows"][0]));
    act(&d, "choose", id(&state["repeat_check"]["rows"][0]));
    let Effect::Import(choice) = act(&d, "confirm", id(&d.state()["confirmation"])) else {
        panic!()
    };
    d.update("pair", "a b", None, true);
    assert!(!d.current(&choice));
    d.update("other", "other mark", Some(&catalog()), false);
    assert!(d.finish(&choice, true).is_err());
    assert!(!d.subscribed());
    assert!(!d.path.exists());
}

#[test]
fn loss_of_repeat_root_hides_stale_rows_even_on_reveal() {
    let dir = temp();
    let d = service(&dir);
    let root = d.downloads.as_ref().unwrap();
    add(&root.join("a.enex"), b"x");
    act(&d, "check_downloads", "");
    act(&d, "enable_repeat", id(&d.state()["one_time"]));
    let state = d.state();
    fs::rename(root, dir.path().join("moved")).unwrap();
    assert!(
        d.action("pair", "reveal", id(&state["repeat_check"]["rows"][0]))
            .is_err()
    );
    let state = d.state();
    assert_eq!(state["repeat_check"]["phase"], "paused");
    assert_eq!(state["repeat_check"]["rows"], json!([]));
    assert_eq!(state["unseen"], 0);
    act(&d, "wake", "");
    assert_eq!(d.state(), state);
}

#[test]
fn replacement_and_stop_invalidate_confirmation_before_publication() {
    let dir = temp();
    let d = service(&dir);
    let root = d.downloads.as_ref().unwrap();
    add(&root.join("a.enex"), b"x");
    d.authority("pair", (1, 1));
    act(&d, "check_downloads", "");
    act(&d, "choose", id(&d.state()["one_time"]["rows"][0]));
    let state = d.state();
    d.authority("pair", (3, 1));
    assert!(
        d.action("pair", "confirm", id(&state["confirmation"]))
            .is_err()
    );
    act(&d, "check_downloads", "");
    act(&d, "enable_repeat", id(&d.state()["one_time"]));
    act(&d, "choose", id(&d.state()["repeat_check"]["rows"][0]));
    let Effect::Import(choice) = act(&d, "confirm", id(&d.state()["confirmation"])) else {
        panic!()
    };
    assert!(d.action("pair", "stop", "stale").is_err());
    assert!(d.current(&choice));
    act(&d, "stop", id(&d.state()["repeat_check"]));
    assert!(!d.current(&choice));
    assert!(d.publish(&choice, || panic!("invalidated grant")).is_err());
}

#[test]
fn late_suppression_failure_is_visible_after_acceptance() {
    let dir = temp();
    let d = service(&dir);
    add(&d.downloads.as_ref().unwrap().join("a.enex"), b"x");
    act(&d, "check_downloads", "");
    act(&d, "enable_repeat", id(&d.state()["one_time"]));
    act(&d, "choose", id(&d.state()["repeat_check"]["rows"][0]));
    let Effect::Import(choice) = act(&d, "confirm", id(&d.state()["confirmation"])) else {
        panic!()
    };
    fs::remove_file(&d.path).unwrap();
    fs::create_dir(&d.path).unwrap();
    assert!(d.finish(&choice, true).is_err());
    assert_eq!(d.state()["issue"], "failed");
    assert_eq!(d.state()["repeat_check"]["rows"], json!([]));
}

#[test]
fn journal_catalog_and_limits_agree_with_desktop() {
    let vectors: Value = serde_json::from_str(include_str!("catalog-v1.json")).unwrap();
    assert_eq!(vectors["desktop"], catalog()["import_discovery"]);
    let dir = temp();
    let d = service(&dir);
    let root = d.downloads.as_ref().unwrap();
    add(
        &root.join("chat.zip"),
        &sample_zip("conversations.json", b"[]"),
    );
    for projection in vectors["projections"].as_array().unwrap() {
        let formats = &projection["formats"];
        let c = json!({"version":1,"import_discovery":{"version":1,"formats":formats}});
        d.update("pair", "a b", Some(&c), false);
        let result = d.action("pair", "check_downloads", "");
        let ids = formats.as_array().unwrap();
        assert_eq!(result.is_err(), ids.is_empty());
        assert_eq!(
            d.state()["one_time"]["rows"][0]["kind"] == "chat",
            ids.iter().any(|v| v == "chat")
        );
    }
    let limits = &vectors["local_limits"];
    d.update("pair", "a b", Some(&catalog()), false);
    let file = root.join("large.enex");
    File::create(&file)
        .unwrap()
        .set_len(limits["enex_bytes"].as_u64().unwrap() + 1)
        .unwrap();
    File::options()
        .write(true)
        .open(&file)
        .unwrap()
        .set_modified(SystemTime::now() - std::time::Duration::from_secs(10))
        .unwrap();
    act(&d, "check_downloads", "");
    let rows = d.state()["one_time"]["rows"].clone();
    assert_eq!(rows[1]["oversize"], true);
    assert_eq!(rows[1]["size_limit"], limits["enex_bytes"]);
    assert_eq!(rows[0]["size_limit"], limits["regular_file_bytes"]);
    assert!(d.action("pair", "choose", id(&rows[1])).is_err());
}
#[cfg(unix)]
#[test]
fn restored_directory_under_another_parent_is_not_the_same_grant() {
    let dir = temp();
    let d = service(&dir);
    let root = d.downloads.as_ref().unwrap();
    let path = root.join("chosen");
    fs::create_dir(&path).unwrap();
    let grant = DirectoryGrant::open(&path).unwrap();
    assert!(grant.current());
    let old = dir.path().join("old");
    fs::rename(root, &old).unwrap();
    fs::create_dir(root).unwrap();
    fs::rename(old.join("chosen"), &path).unwrap();
    assert!(!grant.current());
}

#[cfg(target_os = "macos")]
#[test]
fn apple_folder_snapshot_rejects_replaced_resources_and_lost_access() {
    let dir = temp();
    let d = service(&dir);
    let folder = d.downloads.as_ref().unwrap().join("AppleJournalEntries");
    fs::create_dir_all(folder.join("Entries")).unwrap();
    fs::create_dir_all(folder.join("Resources")).unwrap();
    add(&folder.join("Entries/note.html"), b"note");
    let media = folder.join("Resources/photo.jpg");
    add(&media, b"original");
    File::open(&folder)
        .unwrap()
        .set_modified(SystemTime::now() - std::time::Duration::from_secs(10))
        .unwrap();
    act(&d, "check_downloads", "");
    let initial = d.state();
    act(&d, "choose", id(&initial["one_time"]["rows"][0]));
    assert_eq!(d.state()["confirmation"]["scope"], "journal_package");
    let Effect::Import(choice) = act(&d, "confirm", id(&d.state()["confirmation"])) else {
        panic!()
    };
    let target = dir.path().join("checked");
    choice
        .snapshot_journal(&target, &|| d.pending(&choice))
        .unwrap();
    assert_eq!(
        fs::read(target.join("Resources/photo.jpg")).unwrap(),
        b"original"
    );
    fs::rename(&media, dir.path().join("old")).unwrap();
    add(&media, b"replacement");
    assert!(!d.current(&choice));
    assert!(
        choice
            .snapshot_journal(&dir.path().join("changed"), &|| true)
            .is_err()
    );
    d.finish(&choice, false).unwrap();
    act(&d, "enable_repeat", id(&initial["one_time"]));
    act(&d, "missing_grant", id(&d.state()["repeat_check"]));
    assert_eq!(d.state()["repeat_check"]["phase"], "paused");
    assert_eq!(d.state()["repeat_check"]["rows"], json!([]));
}

#[test]
fn committed_choice_is_suppressed_even_if_lock_precedes_completion() {
    let dir = temp();
    let d = service(&dir);
    add(&d.downloads.as_ref().unwrap().join("a.enex"), b"x");
    act(&d, "check_downloads", "");
    act(&d, "enable_repeat", id(&d.state()["one_time"]));
    act(&d, "choose", id(&d.state()["repeat_check"]["rows"][0]));
    let Effect::Import(choice) = act(&d, "confirm", id(&d.state()["confirmation"])) else {
        panic!()
    };
    d.publish(&choice, || fs::write(dir.path().join("queue"), b"x"))
        .unwrap();
    d.suspend();
    d.finish(&choice, true).unwrap();
    let restored = service(&dir);
    act(&restored, "tick", "");
    assert_eq!(restored.state()["repeat_check"]["rows"], json!([]));
    assert_eq!(fs::read(dir.path().join("queue")).unwrap(), b"x");
}
#[test]
fn suspend_during_restore_preserves_subscription_until_real_unpair() {
    let dir = temp();
    let d = service(&dir);
    act(&d, "check_downloads", "");
    act(&d, "enable_repeat", id(&d.state()["one_time"]));
    let home = d.home.clone();
    let cold = Discovery::new(&home, home.clone(), d.downloads.clone());
    cold.suspend();
    cold.update("pair", "", None, true);
    cold.suspend();
    cold.update("pair", "a b", Some(&catalog()), false);
    assert!(cold.subscribed());
    cold.update("", "", None, true);
    assert!(!service(&dir).subscribed());
}

#[test]
fn failed_queue_directory_sync_does_not_persist_acceptance() {
    let dir = temp();
    let d = service(&dir);
    add(&d.downloads.as_ref().unwrap().join("a.enex"), b"x");
    act(&d, "check_downloads", "");
    act(&d, "enable_repeat", id(&d.state()["one_time"]));
    act(&d, "choose", id(&d.state()["repeat_check"]["rows"][0]));
    let Effect::Import(choice) = act(&d, "confirm", id(&d.state()["confirmation"])) else {
        panic!()
    };
    d.publish_checked(&choice, || {
        fs::write(dir.path().join("queue"), b"x").map(|_| false)
    })
    .unwrap();
    assert_eq!(d.state()["issue"], "failed");
    assert_eq!(d.state()["repeat_check"]["rows"], json!([]));
    d.suspend();
    d.finish(&choice, true).unwrap();
    let restored = service(&dir);
    act(&restored, "tick", "");
    assert_eq!(restored.state()["repeat_check"]["rows"][0]["kind"], "enex");
    assert_eq!(fs::read(dir.path().join("queue")).unwrap(), b"x");
}

#[test]
fn busy_folder_is_partial_and_a_settled_export_can_be_rechecked_offline() {
    let dir = temp();
    let d = service(&dir);
    let root = d.downloads.as_ref().unwrap();
    for n in 0..=MAX_ROWS {
        add(&root.join(format!("{n:03}.enex")), b"example");
    }
    act(&d, "check_downloads", "");
    let view = d.state();
    assert_eq!(view["one_time"]["rows"].as_array().unwrap().len(), MAX_ROWS);
    assert_eq!(view["one_time"]["phase"], "partial");
    assert_eq!(view["one_time"]["reasons"], json!(["limit"]));
    act(&d, "enable_repeat", id(&view["one_time"]));
    assert_eq!(d.state()["unseen"], 0);

    let other = d.home.join("chosen");
    fs::create_dir(&other).unwrap();
    let path = other.join("arriving.enex");
    fs::write(&path, b"partial").unwrap();
    File::options()
        .write(true)
        .open(&path)
        .unwrap()
        .set_modified(SystemTime::now() + std::time::Duration::from_secs(60))
        .unwrap();
    add(&other.join("never.zip.part"), b"partial");
    act(&d, "check_folder", other.to_str().unwrap());
    assert_eq!(d.state()["one_time"]["reasons"], json!(["busy"]));
    assert_eq!(d.state()["one_time"]["rows"], json!([]));
    add(&path, b"whole");
    d.update("pair", "a b", None, false);
    act(&d, "retry", id(&d.state()["one_time"]));
    let view = d.state();
    assert_eq!(view["one_time"]["rows"][0]["name"], "arriving.enex");
    assert_eq!(view["repeat_check"]["location"], json!(root));
    let private = fs::read_to_string(&d.path).unwrap();
    assert!(!private.contains(".enex"));
    assert!(!private.contains("arriving"));
    act(&d, "enable_repeat", id(&view["one_time"]));
    assert_eq!(d.state()["repeat_check"]["location"], json!(other));
    assert_eq!(d.state()["unseen"], 0);
}

#[cfg(unix)]
#[test]
fn revoked_permissions_pause_until_explicit_check() {
    use std::os::unix::fs::PermissionsExt;
    let dir = temp();
    let d = service(&dir);
    let root = d.downloads.as_ref().unwrap();
    add(&root.join("one.enex"), b"example");
    act(&d, "check_downloads", "");
    act(&d, "enable_repeat", id(&d.state()["one_time"]));
    let permissions = fs::metadata(root).unwrap().permissions();
    fs::set_permissions(root, fs::Permissions::from_mode(0o000)).unwrap();
    // Privileged test containers can still enumerate mode 000.
    let denied = fs::read_dir(root).is_err();
    act(&d, "check_now", "");
    fs::set_permissions(root, permissions).unwrap();
    if !denied {
        eprintln!("mode 000 readable, withdrawing the test directory instead");
        let hidden = dir.path().join("offline");
        fs::rename(root, &hidden).unwrap();
        act(&d, "check_now", "");
        fs::rename(&hidden, root).unwrap();
    }
    assert_eq!(d.state()["repeat_check"]["phase"], "paused");
    assert_eq!(d.state()["repeat_check"]["rows"], json!([]));
    let restored = service(&dir);
    for op in ["tick", "wake", "enter"] {
        act(&restored, op, "");
        assert_eq!(restored.state()["repeat_check"]["phase"], "paused");
        assert_eq!(restored.state()["repeat_check"]["rows"], json!([]));
    }
    act(&restored, "check_now", "");
    assert_eq!(
        restored.state()["repeat_check"]["rows"][0]["name"],
        "one.enex"
    );
}

#[cfg(target_os = "macos")]
#[test]
fn provider_roots_are_rejected_before_lookup() {
    for name in ["CloudStorage", "Mobile Documents"] {
        let p = PathBuf::from(format!("/Users/absent/Library/{name}/Descargas"));
        assert!(matches!(Root::open(&p), Err("cloud")));
    }
}

#[test]
fn unrelated_listing_is_cached_only_in_memory_and_replacement_is_rechecked() {
    let dir = temp();
    let d = service(&dir);
    let path = d.downloads.as_ref().unwrap().join("unrelated.zip");
    add(&path, &sample_zip("other/note.txt", b"example"));
    act(&d, "check_downloads", "");
    act(&d, "enable_repeat", id(&d.state()["one_time"]));
    let reads = scan::listing_reads();
    act(&d, "check_now", "");
    assert_eq!(scan::listing_reads(), reads);
    assert_eq!(d.guard().repeat.as_ref().unwrap().cache.len(), 1);
    assert!(d.guard().repeat.as_ref().unwrap().memory.known.is_empty());
    fs::remove_file(&path).unwrap();
    add(&path, &sample_zip("Takeout/Keep/entry.json", b"data"));
    act(&d, "check_now", "");
    assert_eq!(d.state()["unseen"], 1);
}

#[test]
fn dashboard_link_requires_the_live_lowercase_review_id() {
    let id = "ab01".repeat(16);
    let phase = json!({"kind":"ready_to_review","review_id":id});
    assert_eq!(
        photos_review_path(&phase, &id),
        Some(format!("/app/import/#takeout-photos/{id}"))
    );
    assert!(photos_review_path(&phase, &"a".repeat(64)).is_none());
    assert!(photos_review_path(&json!({"kind":"idle","review_id":id}), &id).is_none());
    for invalid in [
        String::new(),
        id.to_uppercase(),
        id[..63].into(),
        "../.".repeat(16),
    ] {
        assert!(
            photos_review_path(
                &json!({"kind":"ready_to_review","review_id":invalid}),
                &invalid
            )
            .is_none()
        );
    }
}

#[test]
fn offline_stop_requires_a_real_grant_and_successful_removal() {
    let dir = temp();
    let d = service(&dir);
    act(&d, "check_downloads", "");
    act(&d, "enable_repeat", id(&d.state()["one_time"]));
    let cold = Discovery::new(&d.home, d.home.clone(), d.downloads.clone());
    cold.update("pair", "a b", None, false);
    let view = cold.state();
    let grant = id(&view["repeat_check"]);
    assert_eq!(view["capability_issue"], "offline");
    fs::remove_file(&cold.path).unwrap();
    fs::create_dir(&cold.path).unwrap();
    assert!(cold.action("pair", "stop", grant).is_err());
    assert!(cold.subscribed());
    fs::remove_dir(&cold.path).unwrap();
    act(&cold, "stop", grant);
    assert_eq!(cold.state().get("repeat_check"), Some(&Value::Null));
    assert!(!cold.subscribed());
    cold.suspend();
    assert!(cold.state().get("repeat_check").is_none());
}

fn photos_catalog() -> Value {
    let mut c = catalog();
    c["takeout_photos"] = json!({"version":2,"mode":"in_place","review":"dashboard"});
    c
}

fn small_mixed_service(dir: &TempDir, with_photos: bool) -> Discovery {
    let d = service(dir)
        .with_photos_slot()
        .with_small_mixed_notes_slot();
    let c = if with_photos {
        photos_catalog()
    } else {
        catalog()
    };
    d.update_local("pair", "a b", Some(&c), false, with_photos);
    d
}

fn keep_photos_zip(keep_len: usize, photo_len: usize) -> Vec<u8> {
    crate::tests::zip_entries(&[
        ("Takeout/Keep/note.json", &vec![b'k'; keep_len]),
        (
            "Takeout/Google Photos/Album/still.jpg",
            &vec![b'p'; photo_len],
        ),
    ])
}

#[test]
fn small_mixed_notes_slot_defaults_off_and_hides_photos_whole_zip_send() {
    let dir = temp();
    let d = service(&dir).with_photos_slot();
    let root = d.downloads.as_ref().unwrap();
    add(
        &root.join("takeout-20261212T000000Z-001.zip"),
        &keep_photos_zip(9000, 500),
    );
    d.update_local("pair", "a b", Some(&photos_catalog()), false, true);
    act(&d, "check_downloads", "");
    let row = &d.state()["one_time"]["rows"][0];
    assert_eq!(row["kind"], "takeout_photos");
    assert_eq!(row["includes_photos"], true);
    assert!(row["whole_zip_notes_kind"].is_null());
    assert_eq!(
        d.action("pair", "choose", id(row)).err(),
        Some("unavailable")
    );
    assert!(d.state()["confirmation"].is_null());

    // Without takeout_photos, default-off must not expose an undisclosed Keep row.
    d.update_local("pair", "a b", Some(&catalog()), false, false);
    act(&d, "check_downloads", "");
    assert_eq!(d.state()["one_time"]["rows"], json!([]));
}

#[test]
fn small_mixed_takeout_with_photos_offers_keep_blogger_and_combined_actions() {
    let dir = temp();
    let d = small_mixed_service(&dir, true);
    let root = d.downloads.as_ref().unwrap();

    // 1. Keep + Photos (single -001.zip)
    let keep_path = root.join("takeout-20261212T000000Z-001.zip");
    add(&keep_path, &keep_photos_zip(9000, 500));
    // 2. Blogger + Photos (short-prefix takeout-001.zip)
    let blogger_path = root.join("takeout-001.zip");
    add(
        &blogger_path,
        &crate::tests::zip_entries(&[
            ("Takeout/Blogger/Blogs/Diary/feed.atom", &[b'b'; 9000]),
            ("Takeout/Google Photos/Album/still.jpg", &[b'p'; 500]),
        ]),
    );
    // 3. Combined Keep (50%) + Blogger (35%) + Photos (~10%) (renamed .zip)
    let both_path = root.join("my-export.zip");
    add(
        &both_path,
        &crate::tests::zip_entries(&[
            ("Takeout/Keep/note.json", &[b'k'; 5000]),
            ("Takeout/Blogger/Blogs/Diary/feed.atom", &[b'b'; 3500]),
            ("Takeout/Google Photos/Album/still.jpg", &[b'p'; 1000]),
        ]),
    );

    act(&d, "check_downloads", "");
    let rows = d.state()["one_time"]["rows"].as_array().unwrap().clone();
    assert_eq!(rows.len(), 3, "{rows:?}");
    let by_name = |name: &str| rows.iter().find(|r| r["name"] == name).unwrap().clone();
    for (name, expected_notes) in [
        ("takeout-20261212T000000Z-001.zip", "keep"),
        ("takeout-001.zip", "blogger"),
        ("my-export.zip", "keep_blogger"),
    ] {
        let row = by_name(name);
        assert_eq!(row["kind"], "takeout_photos", "{name}");
        assert_eq!(row["mixed"], true, "{name}");
        assert_eq!(row["includes_photos"], true, "{name}");
        assert_eq!(row["whole_zip_notes_kind"], expected_notes, "{name}");

        act(&d, "choose", id(&row));
        let confirm = d.state()["confirmation"].clone();
        assert_eq!(confirm["scope"], "whole_file_with_photos", "{name}");
        // prepare_photos still works and clears open confirmation.
        let Effect::Photos(photos) = act(&d, "prepare_photos", id(&row)) else {
            panic!("expected Effect::Photos for {name}")
        };
        assert_eq!(photos.len(), 1);
        assert!(d.state()["confirmation"].is_null());
        assert_eq!(
            d.action("pair", "confirm", id(&confirm)).err(),
            Some("changed")
        );

        // Fresh choose -> confirm hands off notes kind (never takeout_photos).
        act(&d, "choose", id(&row));
        let confirm = d.state()["confirmation"].clone();
        assert_eq!(confirm["scope"], "whole_file_with_photos");
        let Effect::Import(choice) = act(&d, "confirm", id(&confirm)) else {
            panic!("expected Effect::Import for {name}")
        };
        assert_eq!(choice.kind, expected_notes, "{name}");
        assert!(choice.includes_photos);
        d.finish(&choice, false).unwrap();
    }

    // Combined 50% Keep + 35% Blogger fails to qualify if catalog omits blogger.
    let mut keep_only_cat = photos_catalog();
    keep_only_cat["import_discovery"]["formats"] = json!(["keep"]);
    d.update_local("pair", "a b", Some(&keep_only_cat), false, true);
    act(&d, "check_downloads", "");
    let rows = d.state()["one_time"]["rows"].as_array().unwrap().clone();
    let combined = rows.iter().find(|r| r["name"] == "my-export.zip").unwrap();
    assert!(combined["whole_zip_notes_kind"].is_null());
    assert_eq!(
        d.action("pair", "choose", id(combined)).err(),
        Some("unavailable")
    );

    // Without takeout_photos capability (older journal or unavailable storage), qualifying
    // files surface directly as their notes kind with includes_photos = true.
    d.update_local("pair", "a b", Some(&catalog()), false, false);
    act(&d, "check_downloads", "");
    let rows = d.state()["one_time"]["rows"].as_array().unwrap().clone();
    assert_eq!(rows.len(), 3, "{rows:?}");
    for (name, expected_kind) in [
        ("takeout-20261212T000000Z-001.zip", "keep"),
        ("takeout-001.zip", "blogger"),
        ("my-export.zip", "keep_blogger"),
    ] {
        let row = rows.iter().find(|r| r["name"] == name).unwrap();
        assert_eq!(row["kind"], expected_kind);
        assert_eq!(row["mixed"], true);
        assert_eq!(row["includes_photos"], true);
        assert!(row["whole_zip_notes_kind"].is_null());
        assert_eq!(
            d.action("pair", "prepare_photos", id(row)).err(),
            Some("unavailable")
        );
        act(&d, "choose", id(row));
        let confirm = d.state()["confirmation"].clone();
        assert_eq!(confirm["scope"], "whole_file_with_photos");
        let Effect::Import(choice) = act(&d, "confirm", id(&confirm)) else {
            panic!()
        };
        assert_eq!(choice.kind, expected_kind);
        d.finish(&choice, false).unwrap();
    }
}

#[test]
fn small_mixed_takeout_exact_size_and_ratio_cutoffs() {
    let dir = temp();
    let d = small_mixed_service(&dir, true);
    let root = d.downloads.as_ref().unwrap();

    // Overhead for these two exact names in a Stored ZIP is 284 bytes.
    let k = "Takeout/Keep/note.json";
    let p = "Takeout/Google Photos/Album/a.jpg";
    let overhead = (30 + k.len()) + (30 + p.len()) + (46 + k.len()) + (46 + p.len()) + 22;
    assert_eq!(overhead, 284);

    // 1. Exact 100 MiB passes; exact 100 MiB + 1 (still >85% Keep) fails.
    let keep_big = 90_000_000u64;
    let exact_100 = root.join("exact-100mib.zip");
    let total_ok = crate::tests::write_sparse_stored_zip(
        &exact_100,
        &[(k, keep_big), (p, (100 << 20) - overhead as u64 - keep_big)],
    );
    assert_eq!(total_ok, 100 << 20);
    File::options()
        .write(true)
        .open(&exact_100)
        .unwrap()
        .set_modified(SystemTime::now() - std::time::Duration::from_secs(10))
        .unwrap();

    let over_100 = root.join("over-100mib.zip");
    let total_over = crate::tests::write_sparse_stored_zip(
        &over_100,
        &[
            (k, keep_big),
            (p, (100 << 20) + 1 - overhead as u64 - keep_big),
        ],
    );
    assert_eq!(total_over, (100 << 20) + 1);
    assert!(u128::from(keep_big) * 5 >= u128::from(total_over) * 4);
    File::options()
        .write(true)
        .open(&over_100)
        .unwrap()
        .set_modified(SystemTime::now() - std::time::Duration::from_secs(10))
        .unwrap();

    // 2. Exact 80% (4000 / 5000) passes; 1 byte under 80% (3999 / 5000) fails.
    let exact_80_bytes = crate::tests::zip_entries(&[(k, &[b'k'; 4000]), (p, &[b'p'; 716])]);
    assert_eq!(exact_80_bytes.len(), 5000);
    add(&root.join("exact-80pct.zip"), &exact_80_bytes);

    let under_80_bytes = crate::tests::zip_entries(&[(k, &[b'k'; 3999]), (p, &[b'p'; 717])]);
    assert_eq!(under_80_bytes.len(), 5000);
    add(&root.join("under-80pct.zip"), &under_80_bytes);

    act(&d, "check_downloads", "");
    let rows = d.state()["one_time"]["rows"].as_array().unwrap().clone();
    let find = |name: &str| rows.iter().find(|r| r["name"] == name).unwrap().clone();

    assert_eq!(find("exact-100mib.zip")["whole_zip_notes_kind"], "keep");
    assert!(find("over-100mib.zip")["whole_zip_notes_kind"].is_null());
    assert_eq!(
        d.action("pair", "choose", id(&find("over-100mib.zip")))
            .err(),
        Some("unavailable")
    );

    assert_eq!(find("exact-80pct.zip")["whole_zip_notes_kind"], "keep");
    assert!(find("under-80pct.zip")["whole_zip_notes_kind"].is_null());
    assert_eq!(
        d.action("pair", "choose", id(&find("under-80pct.zip")))
            .err(),
        Some("unavailable")
    );
}

#[test]
fn small_mixed_takeout_negative_controls_for_incomplete_unmatched_and_uncertain() {
    // 1. Incomplete listings: truncated, trailing byte after EOCD, non-empty ZIP comment.
    let valid = keep_photos_zip(9000, 500);
    let mut truncated = valid.clone();
    truncated.truncate(valid.len() - 10);
    let mut trailing = valid.clone();
    trailing.push(0);
    let mut commented = valid.clone();
    let eocd_comment_len = commented.len() - 2;
    commented[eocd_comment_len] = 1;
    commented.push(b'x');

    for (label, bytes) in [
        ("truncated.zip", truncated),
        ("trailing.zip", trailing),
        ("commented.zip", commented),
    ] {
        let dir = temp();
        let d = small_mixed_service(&dir, true);
        add(&d.downloads.as_ref().unwrap().join(label), &bytes);
        act(&d, "check_downloads", "");
        let check = d.state()["one_time"].clone();
        assert_eq!(check["rows"], json!([]), "{label}: {check}");
        assert_eq!(check["phase"], "partial", "{label}: {check}");
        assert!(check["skipped"].as_u64().unwrap() >= 1, "{label}: {check}");
    }

    // 2. Unmatched product trees, Gemini, possible_photos, cross-format conflicts.
    let dir = temp();
    let d = small_mixed_service(&dir, true);
    let root = d.downloads.as_ref().unwrap();
    let cases: &[(&str, Vec<u8>)] = &[
        (
            "unmatched-blogger.zip",
            crate::tests::zip_entries(&[
                ("Takeout/Keep/note.json", b"{}"),
                ("Takeout/Blogger/Blogs/x/notes.txt", &[b'x'; 9000]),
                ("Takeout/Google Photos/Album/a.jpg", &[b'p'; 500]),
            ]),
        ),
        (
            "unmatched-keep.zip",
            crate::tests::zip_entries(&[
                ("Takeout/Keep/readme.txt", &[b'x'; 9000]),
                ("Takeout/Blogger/Blogs/x/feed.atom", b"<feed/>"),
                ("Takeout/Google Photos/Album/a.jpg", &[b'p'; 500]),
            ]),
        ),
        (
            "gemini-not-counted.zip",
            crate::tests::zip_entries(&[
                ("Takeout/Keep/note.json", &[b'k'; 3500]),
                (
                    "Takeout/My Activity/Gemini Apps/MyActivity.json",
                    &[b'g'; 5000],
                ),
                ("Takeout/Google Photos/Album/a.jpg", &[b'p'; 500]),
            ]),
        ),
        (
            "possible-photos.zip",
            crate::tests::zip_entries(&[
                ("Takeout/Keep/note.json", &[b'k'; 9000]),
                ("Takeout/Google Photos/Album/a.jpg", &[b'p'; 200]),
                ("Takeout/OtherRoot/Album/pic.jpg", &[b'u'; 200]),
            ]),
        ),
        (
            "cross-health.zip",
            crate::tests::zip_entries(&[
                ("Takeout/Keep/note.json", &[b'k'; 9000]),
                ("Takeout/Google Photos/Album/a.jpg", &[b'p'; 200]),
                ("apple_health_export/export.xml", b"<HealthData/>"),
            ]),
        ),
        (
            "cross-chat.zip",
            crate::tests::zip_entries(&[
                ("Takeout/Keep/note.json", &[b'k'; 9000]),
                ("Takeout/Google Photos/Album/a.jpg", &[b'p'; 200]),
                ("conversations.json", b"[]"),
            ]),
        ),
    ];
    for (name, bytes) in cases {
        add(&root.join(name), bytes);
    }
    act(&d, "check_downloads", "");
    let rows = d.state()["one_time"]["rows"].as_array().unwrap().clone();
    assert_eq!(rows.len(), cases.len(), "{rows:?}");
    for row in &rows {
        assert_eq!(row["kind"], "takeout_photos", "{row}");
        assert!(row["whole_zip_notes_kind"].is_null(), "{row}");
        assert_eq!(
            d.action("pair", "choose", id(row)).err(),
            Some("unavailable"),
            "{row}"
        );
    }
}

#[test]
fn small_mixed_takeout_rejects_multipart_malformed_and_partial_scans() {
    let qualifying = keep_photos_zip(9000, 500);

    // 1. Multi-part siblings (normal, Keep-only, corrupt, .crdownload, .tgz, browser duplicate).
    for (sibling_name, sibling_bytes) in [
        (
            "takeout-20261212T000000Z-002.zip",
            sample_zip("Takeout/Google Photos/Album/b.jpg", b"b"),
        ),
        (
            "takeout-20261212T000000Z-002.zip",
            sample_zip("Takeout/Keep/other.json", b"{}"),
        ),
        ("takeout-20261212T000000Z-002.zip", b"corrupt".to_vec()),
        (
            "takeout-20261212T000000Z-002.zip.crdownload",
            b"downloading".to_vec(),
        ),
        ("takeout-20261212T000000Z-002.tgz", b"tar".to_vec()),
        ("takeout-20261212T000000Z-002 (1).zip", qualifying.clone()),
        (
            "takeout-20261212T000000Z-002 (1).zip.crdownload",
            b"downloading".to_vec(),
        ),
        ("takeout-20261212T000000Z-000.zip", qualifying.clone()),
        (
            "takeout-20261212T000000Z-99999999999999.zip",
            qualifying.clone(),
        ),
    ] {
        let dir = temp();
        let d = small_mixed_service(&dir, true);
        let root = d.downloads.as_ref().unwrap();
        add(&root.join("takeout-20261212T000000Z-001.zip"), &qualifying);
        add(&root.join(sibling_name), &sibling_bytes);
        act(&d, "check_downloads", "");
        let rows = d.state()["one_time"]["rows"].as_array().unwrap().clone();
        assert!(!rows.is_empty(), "{sibling_name}");
        for row in &rows {
            assert!(
                row["whole_zip_notes_kind"].is_null(),
                "sibling {sibling_name} leaked whole_zip_notes_kind: {row}"
            );
            assert_eq!(
                d.action("pair", "choose", id(row)).err(),
                Some("unavailable"),
                "{sibling_name}"
            );
        }
    }

    // 2. Multi-part with !has("takeout_photos") suppresses BOTH -001.zip and Keep-only -002.zip.
    {
        let dir = temp();
        let d = small_mixed_service(&dir, false);
        let root = d.downloads.as_ref().unwrap();
        add(&root.join("takeout-20261212T000000Z-001.zip"), &qualifying);
        add(
            &root.join("takeout-20261212T000000Z-002.zip"),
            &sample_zip("Takeout/Keep/only.json", b"{}"),
        );
        act(&d, "check_downloads", "");
        let check = d.state()["one_time"].clone();
        assert_eq!(check["rows"], json!([]), "{check}");
        assert!(
            check["reasons"]
                .as_array()
                .unwrap()
                .iter()
                .any(|r| r == "unsupported"),
            "{check}"
        );
    }

    // 3. Standalone malformed / non-part-1 / browser-duplicate / short-prefix pair.
    for solo_name in [
        "takeout-20261212T000000Z-000.zip",
        "takeout-20261212T000000Z-99999999999999.zip",
        "takeout--001.zip",
        "takeout-20261212T000000Z-002.zip",
        "takeout-20261212T000000Z-002 (1).zip",
    ] {
        let dir = temp();
        let d = small_mixed_service(&dir, true);
        add(&d.downloads.as_ref().unwrap().join(solo_name), &qualifying);
        act(&d, "check_downloads", "");
        let row = &d.state()["one_time"]["rows"][0];
        assert!(row["whole_zip_notes_kind"].is_null(), "{solo_name}: {row}");
        assert_eq!(
            d.action("pair", "choose", id(row)).err(),
            Some("unavailable"),
            "{solo_name}"
        );
    }
    {
        let dir = temp();
        let d = small_mixed_service(&dir, true);
        let root = d.downloads.as_ref().unwrap();
        add(&root.join("takeout-001.zip"), &qualifying);
        add(&root.join("takeout-002.zip"), &qualifying);
        act(&d, "check_downloads", "");
        let rows = d.state()["one_time"]["rows"].as_array().unwrap().clone();
        assert_eq!(rows.len(), 2, "{rows:?}");
        for row in &rows {
            assert!(row["whole_zip_notes_kind"].is_null(), "{row}");
        }
    }

    // 4. Partial directory scan (3-digit and 4-digit part 1) with filler sorting AFTER takeout-*.
    for takeout_name in [
        "takeout-20261212T000000Z-001.zip",
        "takeout-20261212T000000Z-0001.zip",
    ] {
        let dir = temp();
        let d = small_mixed_service(&dir, true);
        let root = d.downloads.as_ref().unwrap();
        add(&root.join(takeout_name), &qualifying);
        for n in 0..=MAX_ROWS {
            add(&root.join(format!("zzz-{n:03}.enex")), b"filler");
        }
        act(&d, "check_downloads", "");
        let check = d.state()["one_time"].clone();
        assert_eq!(check["phase"], "partial", "{takeout_name}");
        let row = check["rows"]
            .as_array()
            .unwrap()
            .iter()
            .find(|r| r["name"] == takeout_name)
            .expect("Takeout row must be present before MAX_ROWS cutoff");
        assert_eq!(row["kind"], "takeout_photos");
        assert!(
            row["whole_zip_notes_kind"].is_null(),
            "{takeout_name}: {row}"
        );

        // Same partial scan with !has("takeout_photos") drops the Takeout row with "unsupported".
        d.update_local("pair", "a b", Some(&catalog()), false, false);
        act(&d, "check_downloads", "");
        let check = d.state()["one_time"].clone();
        assert!(
            !check["rows"]
                .as_array()
                .unwrap()
                .iter()
                .any(|r| r["name"] == takeout_name),
            "{takeout_name} must be dropped on partial scan"
        );
        assert!(
            check["reasons"]
                .as_array()
                .unwrap()
                .iter()
                .any(|r| r == "unsupported"),
            "{takeout_name}: {check}"
        );
    }
}

#[test]
fn small_mixed_takeout_accepted_notes_lifecycle_and_recheck_guards() {
    let dir = temp();
    let d = small_mixed_service(&dir, true);
    let root = d.downloads.as_ref().unwrap();

    // Localized Photos root with non-breaking space.
    let localized = crate::tests::zip_entries(&[
        ("Takeout/Keep/note.json", &[b'k'; 9000]),
        ("Takeout/Google\u{a0}Fotos/Album/pic.jpg", &[b'p'; 500]),
    ]);
    let zip_path = root.join("takeout-20261212T000000Z-001.zip");
    add(&zip_path, &localized);

    act(&d, "check_downloads", "");
    act(&d, "enable_repeat", id(&d.state()["one_time"]));
    let row = d.state()["repeat_check"]["rows"][0].clone();
    assert_eq!(row["kind"], "takeout_photos");
    assert_eq!(row["includes_photos"], true);
    assert_eq!(row["whole_zip_notes_kind"], "keep");

    // 1. Direct scope-mismatch guard falsification.
    act(&d, "choose", id(&row));
    let confirm = d.state()["confirmation"].clone();
    assert_eq!(confirm["scope"], "whole_file_with_photos");
    d.guard().confirm.as_mut().unwrap()["scope"] = json!("whole_file");
    assert_eq!(
        d.action("pair", "confirm", id(&confirm)).err(),
        Some("changed")
    );

    // 2. Adding a -002.zip sibling between choose and confirm fails closed.
    act(&d, "choose", id(&row));
    let confirm = d.state()["confirmation"].clone();
    let sibling = root.join("takeout-20261212T000000Z-002.zip");
    add(&sibling, &sample_zip("Takeout/Keep/part2.json", b"{}"));
    assert_eq!(
        d.action("pair", "confirm", id(&confirm)).err(),
        Some("changed")
    );
    // Also fails on choose before confirmation even opens.
    assert_eq!(d.action("pair", "choose", id(&row)).err(), Some("changed"));
    fs::remove_file(&sibling).unwrap();

    // 3. Capability toggle (dropping takeout_photos or keep) between choose and confirm fails closed.
    act(&d, "check_now", "");
    let row = d.state()["repeat_check"]["rows"][0].clone();
    act(&d, "choose", id(&row));
    let confirm = d.state()["confirmation"].clone();
    d.update_local("pair", "a b", Some(&catalog()), false, false);
    assert_eq!(
        d.action("pair", "confirm", id(&confirm)).err(),
        Some("changed")
    );
    d.update_local("pair", "a b", Some(&photos_catalog()), false, true);
    act(&d, "check_now", "");

    // 4. !durable in publish_checked removes live row cleanly with issue = "failed"; fresh check restores offer.
    let row = d.state()["repeat_check"]["rows"][0].clone();
    act(&d, "choose", id(&row));
    let Effect::Import(choice) = act(&d, "confirm", id(&d.state()["confirmation"])) else {
        panic!()
    };
    d.publish_checked(&choice, || Ok(false)).unwrap();
    assert_eq!(d.state()["issue"], "failed");
    assert_eq!(d.state()["repeat_check"]["rows"], json!([]));
    d.finish(&choice, true).unwrap();
    act(&d, "check_now", "");
    let row = d.state()["repeat_check"]["rows"][0].clone();
    assert_eq!(row["whole_zip_notes_kind"], "keep");

    // 5. Durable acceptance records "accepted_notes": row stays visible for Photos,
    // whole_zip_notes_kind retires, reveal + prepare_photos still work, unseen stays 0.
    act(&d, "choose", id(&row));
    let Effect::Import(choice) = act(&d, "confirm", id(&d.state()["confirmation"])) else {
        panic!()
    };
    d.finish(&choice, true).unwrap();
    assert_eq!(d.state()["unseen"], 0);
    let after = d.state()["repeat_check"]["rows"][0].clone();
    assert_eq!(after["kind"], "takeout_photos");
    assert!(after["whole_zip_notes_kind"].is_null());
    assert_eq!(after["dismissed"], false);
    assert_eq!(
        d.action("pair", "choose", id(&after)).err(),
        Some("unavailable")
    );
    assert!(matches!(
        act(&d, "reveal", id(&after)),
        Effect::Reveal(ref p) if p == &zip_path
    ));
    assert!(matches!(
        act(&d, "prepare_photos", id(&after)),
        Effect::Photos(_)
    ));

    // 6. dismiss -> recover preserves "accepted_notes", never wedges prepare_photos, never resurrects notes.
    act(&d, "dismiss", id(&after));
    let dismissed = d.state()["repeat_check"]["rows"][0].clone();
    assert_eq!(dismissed["dismissed"], true);
    assert!(dismissed["whole_zip_notes_kind"].is_null());

    // Dropping takeout_photos while accepted_notes_dismissed suppresses the row completely.
    d.update_local("pair", "a b", Some(&catalog()), false, false);
    act(&d, "check_now", "");
    assert_eq!(d.state()["repeat_check"]["rows"], json!([]));

    // Restoring takeout_photos brings back dismissed Photos row with whole_zip_notes_kind == null.
    d.update_local("pair", "a b", Some(&photos_catalog()), false, true);
    act(&d, "check_now", "");
    let dismissed_again = d.state()["repeat_check"]["rows"][0].clone();
    assert_eq!(dismissed_again["dismissed"], true);
    assert!(dismissed_again["whole_zip_notes_kind"].is_null());

    act(&d, "recover", id(&dismissed_again));
    let recovered = d.state()["repeat_check"]["rows"][0].clone();
    assert_eq!(recovered["dismissed"], false);
    assert!(recovered["whole_zip_notes_kind"].is_null());
    assert!(matches!(
        act(&d, "prepare_photos", id(&recovered)),
        Effect::Photos(_)
    ));
    act(&d, "check_now", "");
    assert!(d.state()["repeat_check"]["rows"][0]["whole_zip_notes_kind"].is_null());

    // 7. Non-qualifying takeout_photos row still allows reveal.
    let small_only = root.join("mostly-photos.zip");
    add(&small_only, &keep_photos_zip(10, 5000));
    act(&d, "check_now", "");
    let mostly = d.state()["repeat_check"]["rows"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["name"] == "mostly-photos.zip")
        .unwrap()
        .clone();
    assert!(mostly["whole_zip_notes_kind"].is_null());
    assert!(matches!(
        act(&d, "reveal", id(&mostly)),
        Effect::Reveal(ref p) if p == &small_only
    ));

    // 8. Case B (!has("takeout_photos")) accept -> suppressed -> reappears once takeout_photos arrives.
    let dir2 = temp();
    let d2 = small_mixed_service(&dir2, false);
    let root2 = d2.downloads.as_ref().unwrap();
    let path2 = root2.join("takeout-20261212T000000Z-001.zip");
    add(&path2, &localized);
    act(&d2, "check_downloads", "");
    act(&d2, "enable_repeat", id(&d2.state()["one_time"]));
    let row2 = d2.state()["repeat_check"]["rows"][0].clone();
    assert_eq!(row2["kind"], "keep");
    assert_eq!(row2["includes_photos"], true);
    act(&d2, "choose", id(&row2));
    let Effect::Import(c2) = act(&d2, "confirm", id(&d2.state()["confirmation"])) else {
        panic!()
    };
    d2.finish(&c2, true).unwrap();
    assert_eq!(d2.state()["repeat_check"]["rows"], json!([]));
    d2.update_local("pair", "a b", Some(&photos_catalog()), false, true);
    act(&d2, "check_now", "");
    let reappeared = d2.state()["repeat_check"]["rows"][0].clone();
    assert_eq!(reappeared["kind"], "takeout_photos");
    assert!(reappeared["whole_zip_notes_kind"].is_null());
    assert!(matches!(
        act(&d2, "prepare_photos", id(&reappeared)),
        Effect::Photos(_)
    ));

    // 9. Swapping Keep-only (whole_file) to Keep+Photos (whole_file_with_photos) between choose and confirm fails closed.
    let dir3 = temp();
    let d3 = small_mixed_service(&dir3, false);
    let root3 = d3.downloads.as_ref().unwrap();
    let swap_path = root3.join("swap.zip");
    add(&swap_path, &sample_zip("Takeout/Keep/note.json", b"{}"));
    act(&d3, "check_downloads", "");
    act(&d3, "choose", id(&d3.state()["one_time"]["rows"][0]));
    let confirm3 = d3.state()["confirmation"].clone();
    assert_eq!(confirm3["scope"], "whole_file");
    add(&swap_path, &localized);
    assert_eq!(
        d3.action("pair", "confirm", id(&confirm3)).err(),
        Some("changed")
    );
}
