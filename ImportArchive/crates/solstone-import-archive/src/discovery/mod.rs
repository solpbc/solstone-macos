// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! Local Import results. Nothing here has a journal client or a queue.
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, BTreeSet},
    fs::{self, File},
    io::{Read, Write},
    path::{Path, PathBuf},
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    time::{Instant, SystemTime, UNIX_EPOCH},
};

#[cfg(unix)]
mod unix;
#[cfg(unix)]
use unix::{Root, identity};
#[cfg(windows)]
mod windows;
#[cfg(windows)]
use windows::{Root, identity};
mod scan;
use scan::{Check, Item};

const MAX_VISITS: usize = 10000;
const MAX_ROWS: usize = 128;
const MAX_MEMORY: usize = 512;
pub type Result<T> = std::result::Result<T, &'static str>;
fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}
fn token() -> String {
    format!(
        "{:016x}{:016x}",
        getrandom::u64().expect("system random"),
        getrandom::u64().expect("system random")
    )
}

/// Only a journal with dashboard confirmation can authorize the Photos workflow.
pub fn dashboard_photos(value: &Value) -> bool {
    value == &json!({"version":2,"mode":"in_place","review":"dashboard"})
}

/// Build only the current review destination, never an arbitrary path from the UI.
pub fn photos_review_path(phase: &Value, id: &str) -> Option<String> {
    (phase["kind"] == "ready_to_review"
        && id.len() == 64
        && id
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
        && phase["review_id"].as_str() == Some(id))
    .then(|| format!("/app/import/#takeout-photos/{id}"))
}

#[derive(Default, Clone, PartialEq, Eq)]
struct Formats {
    ids: BTreeSet<String>,
    small_mixed_notes: bool,
}
impl Formats {
    fn from_catalog(catalog: &Value) -> Self {
        let d = &catalog["import_discovery"];
        if catalog["version"].as_u64() != Some(1) || d["version"].as_u64() != Some(1) {
            return Self::default();
        }
        let Ok(mut ids) = serde_json::from_value::<BTreeSet<String>>(d["formats"].clone()) else {
            return Self::default();
        };
        ids.retain(|s| {
            matches!(
                s.as_str(),
                "keep" | "blogger" | "gemini" | "chat" | "enex" | "journal" | "health"
            )
        });
        if dashboard_photos(&catalog["takeout_photos"]) {
            ids.insert("takeout_photos".into());
        }
        Self {
            ids,
            small_mixed_notes: false,
        }
    }
    fn has(&self, id: &str) -> bool {
        self.ids.contains(id)
    }
    fn is_empty(&self) -> bool {
        self.ids.is_empty()
    }
}

fn confirmation_scope(item: &Item) -> &'static str {
    if item.includes_photos {
        "whole_file_with_photos"
    } else if cfg!(target_os = "macos")
        && matches!(item.kind.as_str(), "journal" | "journal_folder")
    {
        "journal_package"
    } else {
        "whole_file"
    }
}

#[derive(Clone, Default, Serialize, Deserialize)]
struct Memory {
    binding: String,
    location: PathBuf,
    root: String,
    last_success: Option<u64>,
    paused: bool,
    #[cfg(target_os = "macos")]
    #[serde(default)]
    bookmark: Option<String>,
    known: BTreeMap<String, String>,
}

impl Memory {
    fn save(&self, path: &Path) -> Result<()> {
        let tmp = path.with_extension(token());
        let mut options = fs::OpenOptions::new();
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut write = || -> std::io::Result<()> {
            let mut file = options.create_new(true).write(true).open(&tmp)?;
            file.write_all(&serde_json::to_vec(self)?)?;
            file.sync_all()?;
            drop(file);
            fs::rename(&tmp, path)?;
            #[cfg(unix)]
            File::open(path.parent().unwrap())?.sync_all()?;
            Ok(())
        };
        write().map_err(|_| {
            let _ = fs::remove_file(tmp);
            "failed"
        })
    }
    fn load(path: &Path) -> Option<Self> {
        let m = fs::symlink_metadata(path).ok()?;
        if !m.is_file() || m.len() > 131072 {
            return None;
        }
        let v: Self = serde_json::from_reader(File::open(path).ok()?.take(131073)).ok()?;
        (v.known.len() <= MAX_MEMORY && !v.root.is_empty()).then_some(v)
    }
}

#[derive(Default)]
struct State {
    authority: Option<(u64, u64)>,
    binding: String,
    mark: String,
    formats: Formats,
    capability_issue: Option<&'static str>,
    locked: bool,
    once: Option<Check>,
    repeat: Option<Check>,
    issue: Option<&'static str>,
    confirm: Option<Value>,
    pending: Option<String>,
    published: Option<String>,
    inspecting: Option<Arc<AtomicBool>>,
    last_run: Option<Instant>,
}
impl State {
    fn interrupt(&mut self) {
        if let Some(cancel) = self.inspecting.take() {
            cancel.store(true, Ordering::Release);
        }
        self.pending = None;
    }
    fn cancel(&mut self) {
        for c in self.once.iter_mut().chain(&mut self.repeat) {
            c.cancel()
        }
        self.confirm = None;
        self.interrupt();
        self.pending = None;
    }
    fn find(&self, id: &str) -> Result<(&Check, &Item)> {
        self.once
            .iter()
            .chain(&self.repeat)
            .filter(|c| !c.running() && !c.memory.paused)
            .find_map(|c| c.items.iter().find(|r| r.id == id).map(|r| (c, r)))
            .ok_or("changed")
    }
}

/// Per-app instance. Execute actions on blocking workers, never on the UI thread.
pub struct Discovery {
    photos_slot: bool,
    small_mixed_notes_slot: bool,
    state: Mutex<State>,
    path: PathBuf,
    home: PathBuf,
    downloads: Option<PathBuf>,
}
pub enum Effect {
    None,
    Reveal(PathBuf),
    Import(Choice),
    Photos(Vec<Choice>),
}
pub struct Choice {
    pub file: File,
    pub path: PathBuf,
    pub length: u64,
    pub kind: String,
    includes_photos: bool,
    binding: String,
    key: String,
    ticket: String,
    stamp: String,
}
impl Choice {
    pub fn unchanged(&self) -> bool {
        #[cfg(target_os = "macos")]
        if self.kind == "journal_folder"
            && scan::folder_key(&self.file, &|| false).as_ref() != Ok(&self.key)
        {
            return false;
        }
        scan::stamp(&self.file).is_ok_and(|s| s == self.stamp)
    }
}
impl Discovery {
    pub fn new(private: &Path, home: PathBuf, downloads: Option<PathBuf>) -> Self {
        Self {
            photos_slot: false,
            small_mixed_notes_slot: false,
            path: private.join("import-discovery.json"),
            home,
            downloads,
            state: Mutex::default(),
        }
    }
    /// Only the app that has attached the local Photos review controls may offer this action.
    #[must_use]
    pub fn with_photos_slot(mut self) -> Self {
        self.photos_slot = true;
        self
    }
    /// Only an app that renders the Photos-inclusive whole-file disclosure may offer this action.
    #[must_use]
    pub fn with_small_mixed_notes_slot(mut self) -> Self {
        self.small_mixed_notes_slot = true;
        self
    }
    fn guard(&self) -> std::sync::MutexGuard<'_, State> {
        self.state.lock().expect("discovery state")
    }
    fn location(&self, path: &Path) -> Result<()> {
        if !path.is_absolute()
            || path.parent().is_none()
            || self.home.as_os_str().is_empty()
            || self.home.starts_with(path)
            || path.components().count() > 128
            || path
                .components()
                .any(|c| matches!(c, std::path::Component::ParentDir))
        {
            return Err("home");
        }
        #[cfg(any(windows, target_os = "macos"))]
        if self
            .home
            .to_string_lossy()
            .eq_ignore_ascii_case(&path.to_string_lossy())
        {
            return Err("home");
        }
        Ok(())
    }
    fn erase(&self) -> Result<()> {
        match fs::remove_file(&self.path) {
            Ok(()) => {
                #[cfg(unix)]
                File::open(self.path.parent().unwrap())
                    .and_then(|d| d.sync_all())
                    .map_err(|_| "failed")?;
                Ok(())
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
            _ => Err("failed"),
        }
    }
    /// An empty binding invalidates all prior state. A missing catalog means offline.
    pub fn update(&self, binding: &str, mark: &str, catalog: Option<&Value>, locked: bool) {
        self.update_local(binding, mark, catalog, locked, false);
    }

    /// The installed view and usable private workspace are independent of the
    /// paired journal's capabilities. Neither alone makes a Photos row usable.
    pub fn update_local(
        &self,
        binding: &str,
        mark: &str,
        catalog: Option<&Value>,
        locked: bool,
        photos_ready: bool,
    ) {
        let mut s = self.guard();
        if s.binding != binding || binding.is_empty() {
            s.cancel();
            *s = State {
                binding: binding.to_owned(),
                capability_issue: Some("offline"),
                ..Default::default()
            };
            if let Some(m) = Memory::load(&self.path) {
                if !binding.is_empty() && m.binding == binding && self.location(&m.location).is_ok()
                {
                    s.repeat = Some(Check::new(m));
                } else if self.erase().is_err() {
                    s.issue = Some("failed")
                }
            }
        }
        s.locked = locked || mark.is_empty() || binding.is_empty();
        if s.locked || mark != s.mark {
            s.cancel()
        }
        s.mark = mark.to_owned();
        if let Some(v) = catalog {
            let mut formats = Formats::from_catalog(v);
            if !self.photos_slot || !photos_ready {
                formats.ids.remove("takeout_photos");
            }
            formats.small_mixed_notes = self.small_mixed_notes_slot;
            if formats != s.formats {
                s.cancel();
                s.once = None;
                if let Some(c) = s.repeat.as_mut() {
                    c.needs_refresh = true;
                    c.items.clear();
                    c.cache.clear()
                }
                s.last_run = None;
            }
            s.capability_issue = formats.is_empty().then_some("unsupported");
            s.formats = formats;
        }
    }
    #[cfg(target_os = "macos")]
    pub fn bookmark(&self, binding: &str) -> Option<String> {
        let s = self.guard();
        if s.locked || s.binding != binding {
            return None;
        }
        s.repeat.as_ref()?.memory.bookmark.clone()
    }
    #[cfg(target_os = "macos")]
    pub fn set_bookmark(&self, binding: &str, id: &str, data: &str) -> Result<()> {
        let mut s = self.guard();
        if s.locked || binding != s.binding || data.is_empty() || data.len() > 32768 {
            return Err("access");
        }
        let c = s
            .once
            .as_mut()
            .filter(|c| c.id == id && c.eligible())
            .ok_or("changed")?;
        c.memory.bookmark = Some(data.to_owned());
        Ok(())
    }
    /// A client generation lives only for this process. Do not tie durable repeat settings to a connection.
    pub fn authority(&self, binding: &str, epoch: (u64, u64)) {
        let mut s = self.guard();
        if s.binding == binding
            && s.authority
                .replace(epoch)
                .is_some_and(|prior| prior != epoch)
        {
            s.cancel();
            s.once = None;
            if let Some(c) = s.repeat.as_mut() {
                c.items.clear();
                c.cache.clear();
                c.needs_refresh = true;
            }
            s.last_run = None;
        }
    }
    /// Suspend even while pairing restoration is incomplete. Never erase the saved grant.
    pub fn suspend(&self) {
        let mut s = self.guard();
        s.locked = true;
        s.cancel();
    }
    pub fn due(&self) -> bool {
        let s = self.guard();
        !s.locked
            && s.repeat
                .as_ref()
                .is_some_and(|c| !c.running() && !c.memory.paused)
            && s.last_run.is_none_or(|t| t.elapsed().as_secs() >= 900)
    }
    pub fn subscribed(&self) -> bool {
        self.guard().repeat.is_some()
    }
    #[cfg(test)]
    fn state(&self) -> Value {
        self.state_for("pair")
    }
    pub fn state_for(&self, binding: &str) -> Value {
        let s = self.guard();
        if s.locked || s.binding.is_empty() || s.binding != binding {
            return json!({"unseen":0,"capability_issue":"offline","locked":true});
        }
        let default = self
            .downloads
            .as_deref()
            .ok_or("unavailable")
            .and_then(|p| self.location(p).map(|_| p));
        let unseen = s.repeat.as_ref().map_or(0, |c| {
            c.items
                .iter()
                .filter(|r| c.memory.known.get(&r.key).is_some_and(|a| a == "new"))
                .count()
        });
        json!({"unseen":unseen,"one_time":s.once.as_ref().map(|c|c.view(false)),
            "repeat_check":s.repeat.as_ref().map(|c|c.view(true)),
            "issue":s.issue,"confirmation":s.confirm,"capability_issue":s.capability_issue,
            "default_location":default.ok(),"default_unavailable_reason":default.err()})
    }
    fn begin(&self, s: &mut State, action: &str, id: &str) -> Result<Option<(Check, bool)>> {
        let repeat = matches!(action, "check_now" | "tick" | "enter" | "wake");
        if repeat {
            if s.repeat
                .as_ref()
                .is_none_or(|c| c.running() || (c.memory.paused && action != "check_now"))
                || s.confirm.is_some()
                || s.pending.is_some()
            {
                return Ok(None);
            }
            if s.last_run.is_some_and(|t| {
                t.elapsed().as_secs()
                    < match action {
                        "tick" => 900,
                        "enter" | "wake" => 5,
                        _ => 0,
                    }
            }) {
                return Ok(None);
            }
        }
        if s.formats.is_empty() {
            return Err("unavailable");
        }
        if !repeat && action != "retry" {
            let location = if action == "check_downloads" {
                self.downloads.clone().ok_or("access")?
            } else {
                PathBuf::from(id)
            };
            self.location(&location).map_err(|_| "access")?;
            if let Some(old) = s.once.as_mut() {
                old.cancel()
            }
            s.once = Some(Check::new(Memory {
                location,
                binding: s.binding.clone(),
                ..Default::default()
            }));
            s.confirm = None;
        }
        if repeat {
            s.last_run = Some(Instant::now())
        }
        let check = if repeat { &mut s.repeat } else { &mut s.once }
            .as_mut()
            .ok_or("changed")?;
        if action == "retry" && id != check.id {
            return Err("changed");
        }
        if check.running() {
            return Ok(None);
        }
        check.id = token();
        check.stop = Some(Arc::new(AtomicBool::new(false)));
        Ok(Some((check.clone(), repeat)))
    }
    pub fn action(&self, binding: &str, action: &str, id: &str) -> Result<Effect> {
        let result = self.run(binding, action, id);
        if let Err(issue) = result.as_ref() {
            let mut s = self.guard();
            if s.binding == binding && !s.locked && *issue != "stale_stop" {
                s.issue = Some(match *issue {
                    "gone" | "access" | "unavailable" | "failed" => *issue,
                    _ => "changed",
                });
                s.confirm = None
            }
        }
        result
    }
    fn run(&self, binding: &str, action: &str, id: &str) -> Result<Effect> {
        let mut s = self.guard();
        if s.locked || s.binding != binding || binding.is_empty() {
            return Err("unavailable");
        }
        if action == "stop" && s.repeat.as_ref().is_none_or(|c| c.id != id) {
            return Err("stale_stop");
        }
        if !matches!(action, "tick" | "wake" | "enter" | "seen") {
            s.issue = None
        }
        if matches!(
            action,
            "close"
                | "cancel"
                | "stop"
                | "leave"
                | "check_folder"
                | "check_downloads"
                | "enable_repeat"
                | "dismiss"
                | "recover"
                | "retry"
        ) {
            s.interrupt()
        }
        let formats = s.formats.clone();
        let same_location = s.repeat.as_ref().is_some_and(|c| {
            !c.memory.paused
                && match action {
                    "check_downloads" => self.downloads.as_ref() == Some(&c.memory.location),
                    "check_folder" => Path::new(id) == c.memory.location,
                    _ => false,
                }
        });
        let action = if same_location { "check_now" } else { action };
        match action {
            "check_folder" | "check_downloads" | "check_now" | "enter" | "wake" | "tick"
            | "retry" => {
                let Some((mut result, repeat)) = self.begin(&mut s, action, id)? else {
                    return Ok(Effect::None);
                };
                drop(s);
                let outcome = result.scan(&formats, repeat, action == "check_now");
                let mut s = self.guard();
                let target = if repeat { &mut s.repeat } else { &mut s.once };
                let Some(old) = target.as_ref().filter(|c| c.id == result.id && c.running()) else {
                    return Ok(Effect::None);
                };
                result.stop = None;
                if let Err(reason) = outcome {
                    result.items.clear();
                    result.memory = old.memory.clone();
                    result.memory.paused = true;
                    result.reasons =
                        BTreeSet::from([if reason == "cloud" { "cloud" } else { "access" }]);
                }
                *target = Some(result);
                if repeat {
                    s.repeat.as_ref().unwrap().memory.save(&self.path)?
                }
            }
            "enable_repeat" => {
                let mut next = s
                    .once
                    .as_ref()
                    .filter(|c| c.id == id && c.eligible())
                    .ok_or("changed")?
                    .clone();
                next.items.retain(|r| !r.oversize);
                next.id = token();
                next.memory.save(&self.path)?;
                if let Some(old) = s.repeat.as_mut() {
                    old.cancel()
                }
                s.repeat = Some(next);
                s.once = None;
                s.confirm = None;
                s.last_run = Some(Instant::now());
            }
            "close" | "cancel" => {
                if s.once.as_ref().is_some_and(|c| c.id == id) {
                    s.once.as_mut().unwrap().cancel();
                    s.once = None;
                } else if action == "cancel" {
                    s.repeat
                        .as_mut()
                        .filter(|c| c.id == id)
                        .ok_or("changed")?
                        .cancel();
                }
                s.confirm = None;
            }
            "stop" => {
                if let Some(c) = s.repeat.as_mut() {
                    c.cancel()
                }
                s.confirm = None;
                self.erase()?;
                s.repeat = None;
            }
            "seen" => {
                if let Some(c) = s.repeat.as_mut().filter(|c| c.id == id && !c.running()) {
                    for r in &c.items {
                        if let Some(v) = c.memory.known.get_mut(&r.key)
                            && v == "new"
                        {
                            *v = "seen".into()
                        }
                    }
                    c.memory.save(&self.path)?;
                }
            }
            #[cfg(target_os = "macos")]
            "missing_grant" => {
                if let Some(c) = s.repeat.as_mut().filter(|c| c.id == id) {
                    c.cancel();
                    c.items.clear();
                    c.reasons = BTreeSet::from(["access"]);
                    c.memory.paused = true;
                    c.memory.save(&self.path)?;
                }
            }
            "offline" => return Err("unavailable"),
            "leave" => s.confirm = None,
            "dismiss" | "recover" => {
                let key = s.find(id)?.1.key.clone();
                let notes_accepted = s.once.iter().chain(&s.repeat).any(|c| {
                    matches!(
                        c.memory.known.get(&key).map(String::as_str),
                        Some("accepted_notes" | "accepted_notes_dismissed")
                    )
                });
                let next_status = match (action, notes_accepted) {
                    ("dismiss", true) => "accepted_notes_dismissed",
                    ("dismiss", false) => "dismissed",
                    (_, true) => "accepted_notes",
                    (_, false) => "seen",
                };
                s.confirm = None;
                Self::remember(&mut s, &key, next_status, &self.path)?;
            }
            "choose" | "confirm" | "reveal" | "prepare_photos" => {
                if s.pending.is_some() {
                    return Err("changed");
                }
                let mut row = id.to_owned();
                let mut confirm_scope = None;
                if action == "confirm" {
                    let confirm = s
                        .confirm
                        .take()
                        .filter(|c| c["id"] == id && c["destination"] == s.mark)
                        .ok_or("changed")?;
                    row = confirm["row_id"].as_str().ok_or("changed")?.to_owned();
                    confirm_scope = Some(confirm["scope"].as_str().ok_or("changed")?.to_owned());
                }
                let (c, item) = s.find(&row)?;
                if action != "reveal" {
                    if item.oversize || item.dismissed {
                        return Err("unavailable");
                    }
                    if action == "prepare_photos" {
                        if item.kind != "takeout_photos" {
                            return Err("unavailable");
                        }
                    } else if item.kind == "takeout_photos" && item.whole_zip_notes_kind.is_none() {
                        return Err("unavailable");
                    }
                }
                if action == "confirm" && confirm_scope.as_deref() != Some(confirmation_scope(item))
                {
                    return Err("changed");
                }
                let item = item.clone();
                let mut checked = c.clone();
                if matches!(action, "choose" | "prepare_photos") {
                    s.confirm = None;
                }
                let ticket = token();
                let mark = s.mark.clone();
                checked.stop = Some(Arc::new(AtomicBool::new(false)));
                s.inspecting = checked.stop.clone();
                s.pending = Some(ticket.clone());
                drop(s);
                let fresh = checked.recheck(&formats, &item, &ticket, action);
                let mut s = self.guard();
                if s.pending.as_ref() != Some(&ticket) {
                    return Err("changed");
                }
                s.inspecting = None;
                s.pending = None;
                if fresh.as_ref().is_err_and(|e| *e == "root_lost") {
                    let repeat = s.repeat.as_ref().is_some_and(|c| c.id == checked.id);
                    let target = if repeat { &mut s.repeat } else { &mut s.once };
                    if let Some(c) = target.as_mut().filter(|c| c.id == checked.id) {
                        c.cancel();
                        c.items.clear();
                        c.cache.clear();
                        c.memory.paused = true;
                        c.reasons = BTreeSet::from(["access"]);
                        if repeat {
                            c.memory.save(&self.path)?;
                        }
                    }
                    return Err("access");
                }
                let mut choices = fresh?;
                if s.mark != mark || s.binding != binding || s.locked || s.find(&row)?.1 != &item {
                    return Err("changed");
                }
                match action {
                    "reveal" => return Ok(Effect::Reveal(choices.remove(0).path)),
                    "prepare_photos" => return Ok(Effect::Photos(choices)),
                    "confirm" => {
                        s.pending = Some(ticket);
                        return Ok(Effect::Import(choices.remove(0)));
                    }
                    _ => {
                        let scope = confirmation_scope(&item);
                        s.confirm = Some(
                            json!({"id":ticket,"row_id":row,"destination":mark,"scope":scope}),
                        );
                    }
                }
            }
            _ => return Err("unavailable"),
        }
        Ok(Effect::None)
    }
    fn remember(s: &mut State, key: &str, value: &str, path: &Path) -> Result<()> {
        for c in s.once.iter_mut().chain(&mut s.repeat) {
            if c.memory.known.contains_key(key) {
                c.cancel();
                c.memory.known.insert(key.into(), value.into());
                if value == "accepted" {
                    c.items.retain(|r| r.key != key)
                } else if matches!(value, "accepted_notes" | "accepted_notes_dismissed") {
                    c.items.retain_mut(|r| {
                        if r.key != key {
                            return true;
                        }
                        if r.kind == "takeout_photos" {
                            r.whole_zip_notes_kind = None;
                            r.dismissed = value == "accepted_notes_dismissed";
                            true
                        } else {
                            false
                        }
                    });
                } else {
                    for r in &mut c.items {
                        if r.key == key {
                            r.dismissed = value == "dismissed"
                        }
                    }
                }
            }
        }
        if let Some(c) = s.repeat.as_ref() {
            c.memory.save(path)?
        }
        Ok(())
    }
    pub fn current(&self, choice: &Choice) -> bool {
        self.pending(choice) && choice.unchanged() && self.pending(choice)
    }
    pub fn publish(
        &self,
        choice: &Choice,
        publish: impl FnOnce() -> std::io::Result<()>,
    ) -> std::io::Result<()> {
        self.publish_checked(choice, || publish().map(|_| true))
    }

    /// Publish a Unix queue entry and flush its directory before persisting suppression.
    #[cfg(unix)]
    pub fn publish_rename(&self, choice: &Choice, from: &Path, to: &Path) -> std::io::Result<()> {
        let dir = File::open(to.parent().ok_or_else(|| std::io::Error::other("queue"))?)?;
        self.publish_checked(choice, || {
            std::fs::rename(from, to)?;
            Ok(dir.sync_all().is_ok())
        })
    }

    fn publish_checked(
        &self,
        choice: &Choice,
        publish: impl FnOnce() -> std::io::Result<bool>,
    ) -> std::io::Result<()> {
        if !choice.unchanged() {
            return Err(std::io::Error::other("changed"));
        }
        let mut s = self.guard();
        if s.locked || s.pending.as_ref() != Some(&choice.ticket) || s.binding != choice.binding {
            return Err(std::io::Error::other("changed"));
        }
        let durable = publish()?;
        // The queue owns the bytes from here. A late lock or dismissal must
        // not revoke acceptance while the adapter is updating its own view.
        s.pending = None;
        s.published = Some(choice.ticket.clone());
        if !durable {
            // Custody transferred, but the entry may not survive a crash. Retire the
            // live rows only. Even a later save must leave the repeat key eligible.
            let state = &mut *s;
            for check in state.once.iter_mut().chain(&mut state.repeat) {
                check.cancel();
                check.items.retain(|r| r.key != choice.key);
            }
            s.issue = Some("failed");
        } else if Self::remember(
            &mut s,
            &choice.key,
            if choice.includes_photos {
                "accepted_notes"
            } else {
                "accepted"
            },
            &self.path,
        )
        .is_err()
        {
            s.issue = Some("failed");
        }
        Ok(())
    }
    pub fn pending(&self, choice: &Choice) -> bool {
        let s = self.guard();
        !s.locked && s.pending.as_ref() == Some(&choice.ticket) && choice.binding == s.binding
    }
    pub fn finish(&self, choice: &Choice, accepted: bool) -> Result<()> {
        let mut s = self.guard();
        if s.published.as_ref() == Some(&choice.ticket) {
            s.published = None;
            return Ok(());
        }
        if s.pending.as_ref() != Some(&choice.ticket) {
            return Err("changed");
        }
        s.pending = None;
        if accepted {
            Self::remember(
                &mut s,
                &choice.key,
                if choice.includes_photos {
                    "accepted_notes"
                } else {
                    "accepted"
                },
                &self.path,
            )
            .inspect_err(|_| s.issue = Some("failed"))
        } else {
            s.issue = Some("failed");
            Ok(())
        }
    }
}

/// For a separate owner-picked local archive. Do not enumerate siblings.
pub fn open_archive(path: &Path) -> Result<File> {
    if !path.is_absolute() {
        return Err("access");
    }
    let name = path.file_name().and_then(|s| s.to_str()).ok_or("access")?;
    Root::open(path.parent().ok_or("access")?)?.file(name)
}
/// Holds the selected root and, on Windows, non-deletable ancestor handles.
pub struct DirectoryGrant {
    root: Root,
    path: PathBuf,
    chain: Vec<String>,
}
impl DirectoryGrant {
    pub fn open(path: &Path) -> Result<Self> {
        if !path.is_absolute()
            || path.parent().is_none()
            || path.components().count() > 128
            || path
                .components()
                .any(|c| matches!(c, std::path::Component::ParentDir))
        {
            return Err("access");
        }
        let mut chain = Vec::new();
        let root = Root::open_chain(path, &mut chain)?;
        Ok(Self {
            root,
            path: path.to_owned(),
            chain,
        })
    }
    pub fn current(&self) -> bool {
        Self::open(&self.path).is_ok_and(|r| r.chain == self.chain)
    }
    pub fn path(&self) -> &Path {
        &self.path
    }
    pub fn file(&self) -> &File {
        #[cfg(unix)]
        {
            &self.root.0
        }
        #[cfg(windows)]
        {
            self.root.parents.last().expect("non-root path")
        }
    }
}
#[cfg(unix)]
pub fn open_child(parent: &File, name: &str, directory: bool) -> Result<File> {
    if name.is_empty() || name.starts_with('.') || name.contains('/') {
        return Err("access");
    }
    unix::at(parent, name, directory, false)
}

#[cfg(test)]
mod tests;
