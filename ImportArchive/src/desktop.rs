// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use serde_json::{Value, json};
use solstone_import_archive::{
    discovery::{self, Choice, Discovery, Effect},
    photos::{Controller, OwnedGrant, Peer, transport::Error},
};
use std::{
    ffi::{CStr, CString, c_char},
    fs,
    os::fd::IntoRawFd,
    path::{Path, PathBuf},
    sync::{Arc, Mutex, OnceLock},
};
type Exchange = extern "C" fn(*const c_char, u64, *const u8, usize, *mut u8, usize) -> i32;

struct Client {
    binding: String,
    exchange: Exchange,
    generation: u64,
}
impl Client {
    fn call(&self, body: Option<&Value>) -> Result<Value, Error> {
        if !self.current() {
            return Err(Error::Unavailable);
        }
        let request = body.map(Value::to_string).unwrap_or_default();
        if request.len() > 4 << 20 {
            return Err(Error::Limit);
        }
        let binding = CString::new(self.binding.as_bytes()).map_err(|_| Error::Unavailable)?;
        let mut reply = vec![0u8; 2 << 20];
        let size = (self.exchange)(
            binding.as_ptr(),
            self.generation,
            request.as_ptr(),
            request.len(),
            reply.as_mut_ptr(),
            reply.len(),
        );
        if !self.current() || size == 0 {
            return Err(Error::Unavailable);
        }
        let (code, len) = if size < 0 {
            ((-size) as u16, 0)
        } else {
            (200, size as usize)
        };
        solstone_import_archive::photos::transport::response(
            code,
            reply.get(..len).ok_or(Error::Limit)?,
        )
    }
}
impl Peer for Client {
    fn current(&self) -> bool {
        {
            let active = ACTIVE.lock().unwrap();
            active.0 == self.binding && active.1 == self.generation
        }
    }
    fn capability(&self) -> Result<Value, Error> {
        Ok(self.call(None)?["takeout_photos"].take())
    }
    fn post(&self, body: &Value) -> Result<Value, Error> {
        self.call(Some(body))
    }
    fn changed(&self) {}
}

static ENGINE: OnceLock<Discovery> = OnceLock::new();
static ACTIVE: Mutex<(String, u64)> = Mutex::new((String::new(), 0));
static PHOTOS: Mutex<Option<Arc<Controller>>> = Mutex::new(None);
static CHOICE: Mutex<Option<(String, Arc<Choice>)>> = Mutex::new(None);

fn prepare(c: &Controller, action: &str, paths: &Value) -> Option<()> {
    let paths: Vec<PathBuf> = serde_json::from_value(paths.clone()).ok()?;
    if paths.is_empty() || paths.len() > 128 {
        return None;
    }
    if action == "pick_folder" {
        let root = paths.first()?;
        if std::env::home_dir()?.starts_with(root) {
            return None;
        }
        let grant = discovery::DirectoryGrant::open(root).ok()?;
        return c.prepare_directory(grant, "manual").ok();
    }
    let mut files = vec![];
    for path in paths {
        let file = discovery::open_archive(&path).ok()?;
        files.push(OwnedGrant {
            length: file.metadata().ok()?.len(),
            file,
            relative_name: path.file_name()?.to_str()?.into(),
        });
    }
    if action == "add_more_parts" {
        c.add(files).ok()
    } else {
        c.prepare(files, "manual").ok()
    }
}

fn handle(v: &Value, exchange: Exchange) -> Option<Value> {
    let op = v["op"].as_str()?;
    if op == "setup" {
        ENGINE.get_or_init(|| {
            Discovery::new(
                Path::new(v["private"].as_str().unwrap()),
                PathBuf::from(v["home"].as_str().unwrap()),
                v["downloads"].as_str().map(PathBuf::from),
            )
        });
    }
    let engine = ENGINE.get()?;
    let binding = v["binding"].as_str().unwrap_or("");
    let id = v["id"].as_str().unwrap_or("");
    let generation = v["generation"].as_u64().unwrap_or_default();
    let controller = || -> Option<Arc<Controller>> {
        let active = ACTIVE.lock().ok()?;
        if active.0 != binding || active.1 != generation {
            return None;
        }
        PHOTOS.lock().ok()?.clone()
    };
    let mut result = json!({});
    let mut stopped = false;
    match op {
        "setup" | "state" => {}
        "suspend" => {
            engine.suspend();
            CHOICE.lock().ok()?.take();
            return Some(json!({}));
        }
        "update" => {
            result["dashboard"] =
                json!(discovery::dashboard_photos(&v["catalog"]["takeout_photos"]));
            let mut active = ACTIVE.lock().ok()?;
            let replaced = active.0 != binding;
            let stale = if replaced || active.1 != generation {
                *active = (binding.into(), generation);
                PHOTOS.lock().ok()?.take()
            } else {
                None
            };
            engine.update(
                binding,
                v["mark"].as_str().unwrap_or(""),
                v.get("catalog"),
                v["locked"] == true,
            );
            engine.authority(binding, (generation, 0));
            drop(active);
            if let Some(c) = stale {
                // The worker may be awaiting the main actor for a paired exchange.
                std::thread::spawn(move || {
                    if replaced {
                        let _ = c.clear();
                    }
                });
            }
            let mut choice = CHOICE.lock().ok()?;
            if choice.as_ref().is_some_and(|(_, c)| !engine.pending(c)) {
                choice.take();
            }
            drop(choice);
            if !binding.is_empty()
                && binding.len() == 64
                && binding.bytes().all(|b| b.is_ascii_hexdigit())
                && discovery::dashboard_photos(&v["catalog"]["takeout_photos"])
            {
                let dir = Path::new(v["private"].as_str()?).join(binding);
                if !fs::symlink_metadata(dir.parent()?).is_ok_and(|m| m.is_dir())
                    || fs::create_dir_all(&dir).is_err()
                    || !fs::symlink_metadata(&dir).is_ok_and(|m| m.is_dir())
                {
                    result["dashboard"] = json!(false);
                    result["state"] = engine.state_for(binding);
                    return Some(result);
                }
                let active = ACTIVE.lock().ok()?;
                if active.0 == binding && active.1 == generation {
                    PHOTOS.lock().ok()?.get_or_insert_with(|| {
                        Arc::new(Controller::new(
                            &dir,
                            Arc::new(Client {
                                binding: binding.into(),
                                exchange,
                                generation,
                            }),
                        ))
                    });
                }
            }
        }
        "due" => return Some(json!({"due":engine.due()})),
        "bookmark" => return Some(json!({"bookmark":engine.bookmark(binding)})),
        "descriptor" | "commit" | "current" => {
            let (key, choice) = CHOICE.lock().ok()?.clone()?;
            if key != id {
                return None;
            }
            if op == "descriptor" && engine.pending(&choice) {
                return Some(json!({"fd":choice.file.try_clone().ok()?.into_raw_fd()}));
            }
            if op == "commit" {
                let from = v["from"].as_str()?;
                let to = v["to"].as_str()?;
                return Some(
                    json!({"valid":engine.publish_rename(&choice,Path::new(from),Path::new(to)).is_ok()}),
                );
            }
            return Some(json!({"valid":engine.pending(&choice)}));
        }
        "finish" => {
            let mut slot = CHOICE.lock().ok()?;
            // An intervening update may have retired this choice after commit.
            // Return the current state without disturbing any newer choice.
            if slot.as_ref().is_some_and(|(current, _)| current == id) {
                let (_, choice) = slot.take()?;
                drop(slot);
                let _ = engine.finish(&choice, v["accepted"] == true);
            }
        }
        "review" => {
            let path = discovery::photos_review_path(&controller()?.state(), id)?;
            return Some(json!({"fragment":path.strip_prefix("/app/import/#")?}));
        }
        "photos" => {
            let c = controller()?;
            let action = v["action"].as_str()?;
            if matches!(action, "confirm_import" | "select_range") {
                return None;
            }
            if v["paths"].is_array() {
                prepare(&c, action, &v["paths"])?;
            } else {
                c.action(action, id).ok()?;
            }
        }
        "action" => {
            let action = v["action"].as_str()?;
            if action == "enable_repeat"
                && engine
                    .set_bookmark(binding, id, v["bookmark"].as_str().unwrap_or(""))
                    .is_err()
            {
                let _ = engine.action(binding, "offline", "");
                return Some(json!({"state":engine.state_for(binding)}));
            }
            let effect = engine.action(binding, action, id);
            stopped = action == "stop" && effect.is_ok();
            match effect.unwrap_or(Effect::None) {
                Effect::None => {}
                Effect::Reveal(path) => result["reveal"] = json!(path),
                Effect::Photos(files) => {
                    let c = controller()?;
                    c.prepare(
                        files
                            .into_iter()
                            .map(|f| OwnedGrant {
                                file: f.file,
                                length: f.length,
                                relative_name: f
                                    .path
                                    .file_name()
                                    .unwrap()
                                    .to_string_lossy()
                                    .into_owned(),
                            })
                            .collect(),
                        "discovery",
                    )
                    .ok()?;
                }
                Effect::Import(choice) => {
                    let target = Path::new(v["stage"].as_str()?).join(choice.path.file_name()?);
                    let outcome = choice.kind != "journal_folder"
                        || choice
                            .snapshot_journal(&target, &|| engine.pending(&choice))
                            .is_ok();
                    result["kind"] = json!(choice.kind);
                    result["length"] = json!(choice.length);
                    if outcome && engine.current(&choice) {
                        let mut slot = CHOICE.lock().ok()?;
                        if engine.pending(&choice) {
                            result["source"] = json!(target);
                            *slot = Some((id.to_owned(), Arc::new(choice)));
                        }
                    } else {
                        let _ = engine.finish(&choice, false);
                    }
                }
            }
        }
        _ => return None,
    }
    result["state"] = engine.state_for(binding);
    if stopped && result["state"].get("repeat_check") == Some(&Value::Null) {
        result["state"]["stopped"] = json!(true);
    }
    if let Some(c) = controller() {
        result["photos"] = c.state();
    }
    Some(result)
}

/// # Safety
/// Input is a live terminated Swift C string for this synchronous call.
/// Exchange is a static function, with no borrowed Swift object.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sol_discovery(input: *const c_char, exchange: Exchange) -> *mut c_char {
    std::panic::catch_unwind(|| {
        // SAFETY: Swift calls inside withCString and supplies a non-null string.
        let bytes = unsafe { CStr::from_ptr(input) }.to_bytes();
        if bytes.len() > 4 << 20 {
            return None;
        }
        let v: Value = serde_json::from_slice(bytes).ok()?;
        let result = handle(&v, exchange)?;
        Some(CString::new(result.to_string()).ok()?.into_raw())
    })
    .ok()
    .flatten()
    .unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// Swift must return each successful response exactly once, without modification.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sol_discovery_release(result: *mut c_char) {
    // SAFETY: this pointer came from CString::into_raw in sol_discovery.
    drop(unsafe { CString::from_raw(result) });
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{Duration, SystemTime};

    extern "C" fn no_exchange(
        _: *const c_char,
        _: u64,
        _: *const u8,
        _: usize,
        _: *mut u8,
        _: usize,
    ) -> i32 {
        -403
    }
    #[test]
    fn discovery_bridge_rechecks_generation_and_serializes_the_queue_record() {
        let dir = PathBuf::from(format!(
            "/private/tmp/solstone-import-test-{}",
            std::process::id()
        ));
        fs::create_dir(&dir).unwrap();
        let root = dir.join("local");
        fs::create_dir(&root).unwrap();
        let file = root.join("test.enex");
        fs::write(&file, b"test").unwrap();
        fs::File::options()
            .write(true)
            .open(&file)
            .unwrap()
            .set_modified(SystemTime::now() - Duration::from_secs(30))
            .unwrap();
        let call = |op: &str, mut value: Value| {
            value["binding"] = json!("pair");
            value["op"] = json!(op);
            value["stage"] = json!(dir);
            let bytes = CString::new(value.to_string()).unwrap();
            // SAFETY: the request remains live until return, and this test releases the result exactly once.
            unsafe {
                let response = sol_discovery(bytes.as_ptr(), no_exchange);
                if response.is_null() {
                    return Value::Null;
                }
                let result = serde_json::from_slice(CStr::from_ptr(response).to_bytes());
                sol_discovery_release(response);
                result.unwrap()
            }
        };
        let update = |generation: u64| {
            call(
                "update",
                json!({"generation":generation,"mark":"a b","catalog":{"version":1,"import_discovery":{"version":1,"formats":["enex"]}}}),
            )
        };
        let choose = || {
            let check = call("action", json!({"action":"check_downloads"}));
            let row = &check["state"]["one_time"]["rows"][0];
            assert_eq!(row["kind"], "enex", "{check}");
            let selected = call("action", json!({"action":"choose","id":row["id"]}));
            selected["state"]["confirmation"]["id"].clone()
        };
        // Simulate relaunch before the first successful capability fetch.
        let seed = Discovery::new(&dir, dir.clone(), Some(root.clone()));
        seed.update(
            "pair",
            "a b",
            Some(&json!({"version":1,"import_discovery":{"version":1,"formats":["enex"]}})),
            false,
        );
        seed.action("pair", "check_downloads", "").unwrap();
        let first = seed.state_for("pair");
        let check = first["one_time"]["id"].as_str().unwrap();
        seed.set_bookmark("pair", check, "c2VlZA==").unwrap();
        seed.action("pair", "enable_repeat", check).unwrap();
        drop(seed);
        call("setup", json!({"private":dir,"home":dir,"downloads":root}));
        let offline = || call("update", json!({"generation":1,"mark":"a b"}));
        let view = offline();
        let id = view["state"]["repeat_check"]["id"].as_str().unwrap();
        let stop = |id: &str| call("action", json!({"action":"stop","id":id}));
        assert!(stop("stale")["state"]["stopped"].is_null());
        call("suspend", json!({}));
        assert!(stop(id)["state"]["stopped"].is_null());
        offline();
        let grant = dir.join("import-discovery.json");
        fs::remove_file(&grant).unwrap();
        fs::create_dir(&grant).unwrap();
        assert!(stop(id)["state"]["stopped"].is_null());
        fs::remove_dir(&grant).unwrap();
        let stopped = stop(id);
        assert_eq!(stopped["state"]["capability_issue"], "offline");
        assert_eq!(stopped["state"]["stopped"], true);
        update(1);
        let stale = choose();
        update(3);
        assert!(call("action", json!({"action":"confirm","id":stale}))["source"].is_null());
        let record = dir.join("custody.json");
        let staging = dir.join("record.tmp");
        fs::write(&staging, b"record").unwrap();
        for cancel in [true, false] {
            let id = choose();
            let response = call("action", json!({"action":"confirm","id":id}));
            assert_eq!(response["length"], 4);
            if cancel {
                call("suspend", json!({}));
            }
            let result = call("commit", json!({"id":id,"from":staging,"to":record}));
            assert_eq!(record.exists(), !cancel);
            if !cancel {
                assert_eq!(result["valid"], true);
                update(3);
                let finished = call("finish", json!({"id":id,"accepted":true}));
                assert!(finished["state"].is_object());
                assert!(finished["state"]["issue"].is_null());
            }
            update(3);
        }
        fs::remove_dir_all(dir).unwrap();
    }
}
