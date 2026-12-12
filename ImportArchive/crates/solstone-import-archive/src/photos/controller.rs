// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use super::*;
use serde_json::{Value, json};
use std::{
    collections::BTreeSet,
    fs::File,
    path::{Path, PathBuf},
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    thread::{self, JoinHandle},
};
use transport::Error;

pub trait Peer: Send + Sync {
    fn current(&self) -> bool;
    fn capability(&self) -> Result<Value, Error>;
    fn post(&self, body: &Value) -> Result<Value, Error>;
    fn changed(&self);
}

pub struct OwnedGrant {
    pub file: File,
    pub length: u64,
    pub relative_name: String,
}

enum Input {
    Files(Vec<OwnedGrant>),
    Folder(crate::discovery::DirectoryGrant),
}

fn key() -> String {
    static NEXT: AtomicU64 = AtomicU64::new(1);
    NEXT.fetch_add(1, Ordering::Relaxed).to_string()
}

impl Input {
    fn kind(&self) -> &'static str {
        if matches!(self, Self::Folder(_)) {
            "folder"
        } else {
            "archives"
        }
    }
    fn tgz(&self) -> bool {
        matches!(self,Self::Files(files) if files.iter().any(|g|worker::is_tgz(&g.relative_name)))
    }
    fn capacity_failure(&self) -> Value {
        json!({"kind":"failed","reason":"limit","can_retry":false,"input_kind":self.kind(),
        "has_tgz":self.tgz(),"received_count":0,"matched_on_receipt":0,"suppressed_at_receipt":0,"left_out_at_receipt":0})
    }
    fn prepare(&self, source: &str) -> Result<Value, Error> {
        match self.preparation(source) {
            Err(Error::Limit) => Ok(self.capacity_failure()),
            other => other,
        }
    }
    fn preparation(&self, source: &str) -> Result<Value, Error> {
        let mut issue = Value::Null;
        let mut items = vec![];
        let mut size = 0u64;
        let mut numbers = BTreeSet::new();
        let mut series = None;
        match self {
            Self::Files(files) => {
                if files.is_empty() {
                    return Err(Error::Scan(ScanError::Incomplete));
                }
                if files.len() > 1024 {
                    return Err(Error::Limit);
                }
                for file in files {
                    let part = worker::part(&file.relative_name, ())?;
                    let tgz = worker::is_tgz(&file.relative_name);
                    if part.number > 1024 {
                        return Err(Error::Limit);
                    }
                    if !numbers.insert(part.number)
                        || part.number == 0
                        || (files.len() > 1 && part.series.is_empty())
                        || series
                            .replace((&file.relative_name, tgz))
                            .is_some_and(|(old, t)| {
                                t != tgz
                                    || worker::part(old, ()).is_ok_and(|p| p.series != part.series)
                            })
                    {
                        issue = json!({"kind":"mixed_series"});
                    }
                    size = size.checked_add(file.length).ok_or(Error::Limit)?;
                    items.push(json!({"id":key(),"display_name":file.relative_name,"size_bytes":file.length,"part_number":part.number,"is_tgz":tgz}));
                }
                if issue.is_null() {
                    let gaps = (1..=*numbers.last().unwrap())
                        .filter(|n| !numbers.contains(n))
                        .collect::<Vec<_>>();
                    if !gaps.is_empty() {
                        issue = json!({"kind":"missing_parts","missing_numbers":gaps})
                    }
                }
            }
            Self::Folder(path) => {
                let name = path
                    .path()
                    .file_name()
                    .and_then(|s| s.to_str())
                    .ok_or(Error::Unsupported)?;
                items.push(json!({"id":key(),"display_name":name,"size_bytes":null,"part_number":null,"is_tgz":false}));
            }
        }
        Ok(
            json!({"kind":"preparing","source":source,"input_kind":self.kind(),"items":items,"total_bytes":matches!(self,Self::Files(_)).then_some(size),"has_tgz":self.tgz(),"unknown_total_parts":matches!(self,Self::Files(_)),"blocking_issue":issue,"can_start_scan":issue.is_null()}),
        )
    }
    fn process(&self, host: &dyn Host) -> Result<(), Error> {
        match self {
            Self::Folder(path) => run_directory(path, host),
            Self::Files(files) => {
                let grants = files
                    .iter()
                    .map(|g| Grant {
                        file: &g.file,
                        length: g.length,
                        relative_name: &g.relative_name,
                    })
                    .collect::<Vec<_>>();
                run(&grants, host)
            }
        }
    }
}

#[derive(Default)]
struct View {
    phase: Value,
    completion: Option<Value>,
    candidates: usize,
    counts: Counts,
}

struct Shared {
    peer: Arc<dyn Peer>,
    store: Checkpoint,
    view: Mutex<View>,
    stop: AtomicBool,
    closed: AtomicBool,
}

pub struct Controller {
    shared: Arc<Shared>,
    current: Mutex<Current>,
}
#[derive(Default)]
struct Current {
    input: Option<Arc<Input>>,
    worker: Option<JoinHandle<()>>,
}

impl Controller {
    pub fn new(dir: &Path, peer: Arc<dyn Peer>) -> Self {
        let store = Checkpoint::new(dir);
        let phase = match store.load() {
            Ok(Value::Null) => json!({"kind":"idle"}),
            Ok(_) => {
                json!({"kind":"interrupted","stage_before_interrupt":"transferring","reason":"app_restarted","auto_resumes_when_online":false,"can_resume_in_place":false,"can_relocate":true})
            }
            Err(_) => {
                json!({"kind":"failed","reason":"other","can_retry":false,"received_count":null})
            }
        };
        let shared = Shared {
            peer,
            store,
            view: Mutex::new(View {
                phase,
                ..View::default()
            }),
            stop: AtomicBool::new(false),
            closed: AtomicBool::new(false),
        };
        Self {
            shared: Arc::new(shared),
            current: Mutex::new(Current::default()),
        }
    }
    pub fn storage_ready(&self) -> bool {
        self.shared.store.available()
    }
    pub fn state(&self) -> Value {
        self.shared.view.lock().unwrap().phase.clone()
    }
    fn update(
        &self,
        change: impl FnOnce(&mut Current, &mut View) -> Result<(), Error>,
    ) -> Result<(), Error> {
        if self.shared.closed.load(Ordering::Acquire) {
            return Err(Error::Unavailable);
        }
        let mut current = self.current.try_lock().map_err(|_| Error::Conflict)?;
        if self.shared.closed.load(Ordering::Acquire) {
            return Err(Error::Unavailable);
        }
        let mut view = self.shared.view.lock().unwrap();
        change(&mut current, &mut view)?;
        drop(view);
        drop(current);
        self.shared.peer.changed();
        Ok(())
    }
    fn replace(&self, input: Input, source: &str) -> Result<(), Error> {
        if !matches!(source, "manual" | "drop" | "discovery") {
            return Err(Error::InvalidReply);
        }
        let phase = input.prepare(source)?;
        self.update(|c, v| {
            c.idle()?;
            c.input = (phase["kind"] == "preparing").then(|| Arc::new(input));
            *v = View {
                phase,
                ..View::default()
            };
            Ok(())
        })
    }
    /// A refused choice invalidates the entire unconfirmed set, including
    /// parts from an earlier successful picker. A cancelled dialog never calls this.
    pub fn reject_pick(&self, action: &str, over_limit: bool) -> Result<(), Error> {
        let (kind, issue) = match action {
            "pick_folder" => ("folder", "unsupported_location"),
            "pick_archives" | "pick_export" | "add_more_parts" | "relocate_export" => (
                "archives",
                if over_limit {
                    "picker_limit"
                } else {
                    "unreadable_input"
                },
            ),
            _ => return Err(Error::InvalidReply),
        };
        self.update(|c, v| {
            c.idle()?;
            c.input = None;
            *v = View {
                phase: json!({"kind":"preparing","source":"manual","input_kind":kind,
                    "items":[],"total_bytes":null,"has_tgz":false,"unknown_total_parts":false,
                    "blocking_issue":{"kind":issue},"can_start_scan":false}),
                ..View::default()
            };
            Ok(())
        })
    }

    /// Prepare exactly one native picker result without starting a scan.
    pub fn pick(&self, action: &str, paths: &[PathBuf]) -> Result<(), Error> {
        if paths.is_empty() {
            return Ok(());
        }
        if paths.len() > 128 {
            return self.reject_pick(action, true);
        }
        if action == "pick_folder" {
            let [path] = paths else {
                return self.reject_pick(action, false);
            };
            if std::env::home_dir().is_none_or(|home| home.starts_with(path)) {
                return self.reject_pick(action, false);
            }
            let Ok(grant) = crate::discovery::DirectoryGrant::open(path) else {
                return self.reject_pick(action, false);
            };
            return match self.prepare_directory(grant, "manual") {
                Err(Error::Changed | Error::Unsupported) => self.reject_pick(action, false),
                result => result,
            };
        }
        if !matches!(
            action,
            "pick_archives" | "pick_export" | "add_more_parts" | "relocate_export"
        ) {
            return Err(Error::InvalidReply);
        }
        let mut files = Vec::with_capacity(paths.len());
        for path in paths {
            let Some(name) = path.file_name().and_then(|n| n.to_str()) else {
                return self.reject_pick(action, false);
            };
            let Ok(file) = crate::discovery::open_archive(path) else {
                return self.reject_pick(action, false);
            };
            let Ok(meta) = file.metadata() else {
                return self.reject_pick(action, false);
            };
            files.push(OwnedGrant {
                file,
                length: meta.len(),
                relative_name: name.into(),
            });
        }
        let result = if action == "add_more_parts" {
            self.add(files)
        } else {
            self.prepare(files, "manual")
        };
        match result {
            Err(Error::Unsupported | Error::Scan(_)) => self.reject_pick(action, false),
            other => other,
        }
    }
    pub fn prepare(&self, files: Vec<OwnedGrant>, source: &str) -> Result<(), Error> {
        self.replace(Input::Files(files), source)
    }
    pub fn prepare_directory(
        &self,
        root: crate::discovery::DirectoryGrant,
        source: &str,
    ) -> Result<(), Error> {
        if !root.current() {
            return Err(Error::Changed);
        }
        self.replace(Input::Folder(root), source)
    }
    pub fn add(&self, files: Vec<OwnedGrant>) -> Result<(), Error> {
        self.update(|c, v| {
            let source = v.phase["source"].as_str().ok_or(Error::Conflict)?;
            let input = c.files()?;
            let Input::Files(existing) = input else {
                return Err(Error::Conflict);
            };
            let previous = existing.len();
            existing.extend(files);
            match input.prepare(source) {
                Ok(phase) => {
                    if phase["kind"] == "failed" {
                        c.input = None;
                    }
                    v.phase = phase
                }
                Err(e) => {
                    if let Input::Files(f) = input {
                        f.truncate(previous)
                    }
                    return Err(e);
                }
            }
            Ok(())
        })
    }
    pub fn action(&self, action: &str, id: &str) -> Result<(), Error> {
        self.update(|c, v| {
            let phase = v.phase["kind"].as_str().unwrap_or("");
            match action {
                "remove_input_item" if phase == "preparing" => {
                    let i = v.phase["items"]
                        .as_array()
                        .and_then(|a| a.iter().position(|item| item["id"] == id))
                        .ok_or(Error::Conflict)?;
                    let input = c.files()?;
                    if let Input::Files(files) = input
                        && files.len() > 1
                    {
                        files.remove(i);
                        v.phase =
                            input.prepare(v.phase["source"].as_str().ok_or(Error::Conflict)?)?;
                    } else {
                        c.input = None;
                        v.phase = json!({"kind":"idle"});
                    }
                }
                "cancel_run"
                    if matches!(phase, "scanning" | "ready_to_review" | "transferring") =>
                {
                    self.shared.stop.store(true, Ordering::Release);
                }
                "dismiss_run"
                    if matches!(
                        phase,
                        "completed" | "cancelled" | "failed" | "interrupted" | "preparing"
                    ) =>
                {
                    c.idle()?;
                    // A preparation/scan failure may concern a different export.
                    if v.phase["reason"] != "limit" && !(phase == "preparing" && c.input.is_none())
                    {
                        self.shared.store.clear()?;
                    }
                    c.input = None;
                    *v = View {
                        phase: json!({"kind":"idle"}),
                        ..View::default()
                    };
                }
                "start_scan" if phase == "preparing" && v.phase["can_start_scan"] == true => {
                    self.start(c, v)?
                }
                "rescan_to_resume" if matches!(phase, "interrupted" | "cancelled") => {
                    self.start(c, v)?
                }
                "retry_run" if phase == "failed" && v.phase["can_retry"] == true => {
                    self.start(c, v)?
                }
                _ => return Err(Error::Conflict),
            }
            Ok(())
        })
    }

    fn start(&self, c: &mut Current, v: &mut View) -> Result<(), Error> {
        c.idle()?;
        let input = c.input.clone().ok_or(Error::Conflict)?;
        let shared = self.shared.clone();
        shared.stop.store(false, Ordering::Release);
        let start = json!({"kind":"scanning","stage":"reading_local","input_kind":input.kind(),"has_tgz":input.tgz(),"parts_done":0,"parts_total":v.phase["items"].as_array().map_or(0,Vec::len),"items_checked":0,"photos_found":0,"can_cancel":true});
        let worker = thread::Builder::new()
            .name("photo-import".into())
            .spawn(move || {
                let worker = Worker {
                    state: &shared,
                    input: &input,
                    id: key(),
                };
                let result = input.process(&worker);
                worker.finish(result);
            })
            .map_err(|_| Error::Unavailable)?;
        c.worker = Some(worker);
        *v = View {
            phase: start,
            ..View::default()
        };
        Ok(())
    }

    fn stop(&self) -> Result<(), Error> {
        self.shared.closed.store(true, Ordering::Release);
        let mut c = self.current.lock().unwrap();
        self.shared.stop.store(true, Ordering::Release);
        let worker = c.worker.take();
        c.input = None;
        drop(c);
        if let Some(worker) = worker {
            worker.join().map_err(|_| Error::Unavailable)?;
        }
        self.shared.view.lock().unwrap().phase = json!({"kind":"idle"});
        Ok(())
    }
    pub fn clear(&self) -> Result<(), Error> {
        let result = self.stop();
        result.and(self.shared.store.clear())
    }
}

impl Drop for Controller {
    fn drop(&mut self) {
        let _ = self.stop();
    }
}

impl Current {
    fn idle(&mut self) -> Result<(), Error> {
        if self.worker.as_ref().is_some_and(|w| !w.is_finished()) {
            return Err(Error::Conflict);
        }
        if let Some(w) = self.worker.take() {
            w.join().map_err(|_| Error::Unavailable)?
        }
        Ok(())
    }
    fn files(&mut self) -> Result<&mut Input, Error> {
        self.idle()?;
        self.input
            .as_mut()
            .and_then(Arc::get_mut)
            .ok_or(Error::Conflict)
    }
}

struct Worker<'a> {
    state: &'a Shared,
    input: &'a Input,
    id: String,
}

impl Worker<'_> {
    fn present(&self, msg: &Value) -> Result<Value, Error> {
        let s = &msg["state"];
        let mut v = self.state.view.lock().unwrap();
        if let Some(local) = s.get("local") {
            v.counts = serde_json::from_value(local.clone()).map_err(|_| Error::InvalidReply)?;
        }
        if let Some(n) = s["scanned_total"].as_u64() {
            v.candidates = n as usize
        }
        let phase = match s["kind"].as_str() {
            Some("scanning") => {
                let mut scan = v.phase.clone();
                scan["stage"] = s["stage"].clone();
                if let Some(n) = s.get("parts_total") {
                    scan["parts_total"] = n.clone();
                }
                if let Some(n) = s.get("photos_found") {
                    scan["items_checked"] = json!(
                        v.counts
                            .checked(n.as_u64().ok_or(Error::InvalidReply)? as usize)
                    );
                    scan["photos_found"] = n.clone();
                    scan["parts_done"] = scan["parts_total"].clone();
                }
                scan["unsupported_format_skipped"] = json!(v.counts.unsupported);
                scan["unreadable_skipped"] = json!(v.counts.unreadable);
                scan
            }
            Some("ready_to_review") => json!({
                "kind":"ready_to_review","review_id":s["review_id"],"input_kind":self.input.kind(),
                "has_tgz":self.input.tgz(),"can_cancel":true,"import_id":s["import_id"],
                "received_count":s["received"],"matched_on_receipt":s["linked"],"suppressed_at_receipt":s["suppressed_at_receipt"],
                "left_out_at_receipt":s["left_out"]
            }),
            Some(kind @ ("sending" | "completed")) => json!({
                "kind":if kind=="sending"{"transferring"}else{"completed"},
                "run_id":self.id,"has_tgz":self.input.tgz(),"chosen_total":s["selected_count"],
                "received_count":s["received"],"matched_on_receipt":s["linked"],"suppressed_at_receipt":s["suppressed_at_receipt"],
                "pending_to_deliver":s["pending_to_deliver"],"left_out_at_receipt":s["left_out"],"can_cancel":kind=="sending",
                "skipped_unreadable":v.counts.unreadable,"skipped_unsupported_format":v.counts.unsupported,
                "locally_collapsed_copies":v.counts.duplicates,"scanned_total":v.counts.checked(v.candidates),
                "left_out_total":v.candidates.saturating_sub(s["selected_count"].as_u64().unwrap_or_default() as usize),
                "import_id":s["import_id"]
            }),
            _ => return Err(Error::InvalidReply),
        };
        if phase["kind"] == "completed" {
            v.completion = Some(phase);
            return Ok(Value::Null);
        }
        v.phase = phase;
        drop(v);
        self.state.peer.changed();
        Ok(Value::Null)
    }

    fn finish(&self, result: Result<(), Error>) {
        let mut v = self.state.view.lock().unwrap();
        let last = &v.phase;
        let stage = match last["kind"].as_str() {
            Some("ready_to_review") => "selection",
            Some("transferring") => "transferring",
            _ => "scanning",
        };
        let mut phase = match result {
            Ok(()) => v
                .completion
                .take()
                .unwrap_or_else(|| json!({"kind":"failed","reason":"other","can_retry":false})),
            Err(Error::Cancelled) => json!({"kind":"cancelled","stage_before_cancel":stage}),
            Err(Error::Limit) => self.input.capacity_failure(),
            Err(e)
                if (stage == "transferring" && !matches!(e, Error::Scan(_)))
                    || matches!(
                        e,
                        Error::Expired | Error::Unavailable | Error::Changed | Error::Conflict
                    ) =>
            {
                let reason = match e {
                    Error::Changed => "source_changed",
                    Error::Unavailable => "journal_offline",
                    _ => "journal_error",
                };
                json!({
                    "kind":"interrupted", "reason":reason,
                    "stage_before_interrupt":if stage=="transferring"{stage}else{"scanning"},
                    "chosen_total":last["chosen_total"], "remaining_count":last["pending_to_deliver"],
                    "auto_resumes_when_online":false, "can_resume_in_place":e!=Error::Changed, "can_relocate":true
                })
            }
            Err(e) => {
                let reason = match e {
                    Error::Unsupported => "journal_unsupported",
                    Error::Scan(ScanError::NoPhotos) => "no_photos",
                    Error::Scan(_) => "unreadable_archive",
                    Error::InvalidReply => "selection_failed",
                    _ => "other",
                };
                json!({"kind":"failed","reason":reason,"can_retry":false})
            }
        };
        if phase["kind"] == "failed" {
            phase["input_kind"] = json!(self.input.kind());
        }
        if result.is_err() {
            for key in [
                "received_count",
                "matched_on_receipt",
                "suppressed_at_receipt",
                "left_out_at_receipt",
            ] {
                phase[key] = v.phase.get(key).cloned().unwrap_or_else(|| {
                    if matches!(self.state.store.load(), Ok(Value::Null)) {
                        json!(0)
                    } else {
                        Value::Null
                    }
                });
            }
            phase["import_id"] = v.phase["import_id"].clone();
        }
        v.phase = phase;
        drop(v);
        if !self.state.closed.load(Ordering::Acquire) {
            self.state.peer.changed()
        }
    }
}

impl Host for Worker<'_> {
    fn cancelled(&self) -> bool {
        self.state.stop.load(Ordering::Acquire) || !self.state.peer.current()
    }
    fn request(&self, msg: Value) -> Result<Value, Error> {
        let peer = &self.state.peer;
        if !peer.current() {
            return Err(Error::Unavailable);
        }
        match msg["op"].as_str() {
            Some("prepare") => {
                let capability = peer.capability()?;
                if self.cancelled() {
                    return Err(Error::Cancelled);
                }
                Ok(json!({"capability":capability,"resume":self.state.store.load()?}))
            }
            Some("post") => {
                let body = &msg["body"];
                if body["action"]["op"] != "cancel" && self.cancelled() {
                    return Err(Error::Cancelled);
                }
                let reply = peer.post(body)?;
                if !peer.current() {
                    return Err(Error::Unavailable);
                }
                Ok(reply)
            }
            Some("checkpoint") => {
                if self.cancelled() && !msg["value"].is_null() {
                    return Err(Error::Cancelled);
                }
                self.state.store.save(&msg["value"])?;
                Ok(Value::Null)
            }
            Some("progress") => self.present(&msg),
            _ => Err(Error::InvalidReply),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    struct Stub;
    impl Peer for Stub {
        fn current(&self) -> bool {
            true
        }
        fn capability(&self) -> Result<Value, Error> {
            unreachable!()
        }
        fn post(&self, _: &Value) -> Result<Value, Error> {
            unreachable!()
        }
        fn changed(&self) {}
    }
    #[test]
    fn partial_run_preserves_all_acknowledged_dispositions() {
        let dir = tempfile::tempdir().unwrap();
        let controller = Controller::new(dir.path(), Arc::new(Stub));
        let input = Input::Files(vec![]);
        let worker = Worker {
            state: &controller.shared,
            input: &input,
            id: key(),
        };
        for error in [Error::Cancelled, Error::Unavailable, Error::Limit] {
            worker.present(&json!({"state":{"kind":"sending","selected_count":12,"received":1,"linked":2,"suppressed_at_receipt":3,"left_out":4,"pending_to_deliver":2}})).unwrap();
            worker.finish(Err(error));
            let state = controller.state();
            if error == Error::Limit {
                assert_eq!(state["reason"], "limit");
                assert_eq!(state["can_retry"], false);
            } else if error == Error::Unavailable {
                assert_eq!(state["reason"], "journal_offline");
                assert_eq!(state["can_resume_in_place"], true);
            }
            assert_eq!(state["received_count"], 1);
            assert_eq!(state["matched_on_receipt"], 2);
            assert_eq!(state["suppressed_at_receipt"], 3);
            assert_eq!(state["left_out_at_receipt"], 4);
        }
    }
}
