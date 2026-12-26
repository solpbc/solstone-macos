// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#![forbid(unsafe_code)]
mod reader;
#[cfg(test)]
mod tests;

use jiff::Timestamp;
use reader::Turn;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, HashSet},
    fs::{self, File},
    io::{self, BufReader, Read, Write},
    path::{Path, PathBuf},
    time::{Instant, SystemTime},
};

pub const CAPABILITY: &str = "agent_sessions_v1";
/// The journal takes a session's last reply sent alone.
pub const FINALS_CAPABILITY: &str = "agent_sessions_v2";
/// A session's last reply goes once its log has been still this long.
const QUIET_MS: i64 = 30 * 60 * 1000;
#[derive(Copy, Clone, PartialEq, Eq)]
enum Agent {
    ClaudeCode,
    Codex,
}
use Agent::*;
const AGENTS: [Agent; 2] = [ClaudeCode, Codex];
impl Agent {
    fn name(self) -> &'static str {
        match self {
            ClaudeCode => "claude_code",
            Codex => "codex",
        }
    }
    fn home(self) -> io::Result<PathBuf> {
        let (env, dir) = match self {
            ClaudeCode => ("CLAUDE_CONFIG_DIR", ".claude"),
            Codex => ("CODEX_HOME", ".codex"),
        };
        if let Some(path) = std::env::var_os(env)
            .map(PathBuf::from)
            .filter(|p| p.is_absolute())
        {
            return Ok(path);
        }
        std::env::home_dir()
            .map(|p| p.join(dir))
            .ok_or(io::ErrorKind::NotFound.into())
    }
}
fn digest(s: &str) -> String {
    format!("{:x}", Sha256::digest(s.as_bytes()))
}
#[cfg(unix)]
fn terminal() -> bool {
    use std::os::unix::fs::{FileTypeExt, MetadataExt};
    let uid = rustix::process::getuid().as_raw();
    let dir = std::env::var_os("TMUX_TMPDIR")
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .unwrap_or_else(|| PathBuf::from("/tmp"))
        .join(format!("tmux-{uid}"));
    fs::symlink_metadata(&dir).is_ok_and(|m| m.is_dir() && m.uid() == uid)
        && fs::read_dir(dir).is_ok_and(|mut files| {
            files.any(|f| {
                f.and_then(|f| f.metadata())
                    .is_ok_and(|m| m.file_type().is_socket() && m.uid() == uid)
            })
        })
}
#[cfg(not(unix))]
fn terminal() -> bool {
    false
}

#[derive(Serialize, Deserialize, Default)]
struct State {
    #[serde(default)]
    more: bool,
    resume_at: Option<String>,
    pairing: Option<String>,
    selected_home: Option<PathBuf>,
    enabled: bool,
    once: Option<String>,
    #[serde(default)]
    snapshot: BTreeMap<String, (u64, bool)>,
    #[serde(default)]
    through: i64,
    // Logs still active at the snapshot cutoff. None on older imports.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    recent: Option<HashSet<String>>,
    files: BTreeMap<String, (u64, SystemTime)>,
    seen: HashSet<String>,
    covered: HashSet<String>,
    history_day: i64,
    // Count repeated historical text within a thread when its transcript
    // becomes available later. History has neither UUID nor exact turn time.
    fallback: BTreeMap<String, usize>,
    error: bool,
    // When a group's last reply becomes quiet enough to send.
    #[serde(default)]
    due: BTreeMap<String, i64>,
    // Last replies found in a pass, sent when the pass ends, so that a
    // prompt read later in the same pass can still claim its reply.
    #[serde(default)]
    held: BTreeMap<String, Turn>,
}
#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Delivery {
    pub source: String,
    pub day: String,
    pub segment: String,
    pub path: PathBuf,
    pub token: String,
}
fn load(path: &Path) -> io::Result<State> {
    match File::open(path) {
        Ok(f) => Ok(serde_json::from_reader(BufReader::new(f))?),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(State::default()),
        Err(e) => Err(e),
    }
}
fn save(path: &Path, data: &[u8]) -> io::Result<()> {
    let root = path.parent().ok_or(io::ErrorKind::InvalidInput)?;
    let mut tmp = tempfile::NamedTempFile::new_in(root)?;
    tmp.write_all(data)?;
    tmp.as_file().sync_all()?;
    tmp.persist(path)?;
    #[cfg(unix)]
    File::open(root)?.sync_all()?;
    Ok(())
}
fn folder(path: &Path) -> io::Result<()> {
    let mut builder = fs::DirBuilder::new();
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        builder.mode(0o700);
    }
    builder.recursive(true).create(path)
}

fn maybe(path: &Path) -> io::Result<Option<fs::Metadata>> {
    match fs::symlink_metadata(path) {
        Ok(m) => Ok(Some(m)),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e),
    }
}

fn uuid(s: &str) -> bool {
    s.len() == 36
        && s.bytes().enumerate().all(|(i, b)| {
            if matches!(i, 8 | 13 | 18 | 23) {
                b == b'-'
            } else {
                b.is_ascii_hexdigit()
            }
        })
}
fn rollout(name: &str) -> Option<&str> {
    let stem = name
        .strip_suffix(".zst")
        .unwrap_or(name)
        .strip_suffix(".jsonl")?
        .strip_prefix("rollout-")?;
    let tail = stem.get(20..)?;
    let (id, valid) = tail
        .split_once('_')
        .map_or((tail, true), |(id, segment)| (id, uuid(segment)));
    (valid && uuid(id)).then_some(id)
}
fn discover(root: &Path, agent: Agent, first: bool) -> io::Result<Vec<PathBuf>> {
    let mut found = Vec::new();
    if !maybe(root)?.is_some_and(|m| m.is_dir()) {
        return Ok(found);
    }
    let dirs: &[&str] = match agent {
        ClaudeCode => &["projects"],
        Codex => &["sessions", "archived_sessions"],
    };
    let mut walk = Vec::new();
    for d in dirs {
        let path = root.join(d);
        if maybe(&path)?.is_some_and(|m| m.is_dir()) {
            walk.push((path, 0))
        }
    }
    while let Some((dir, depth)) = walk.pop() {
        for entry in fs::read_dir(dir)? {
            let entry = entry?;
            let kind = entry.file_type()?;
            if kind.is_dir() && depth < if agent == ClaudeCode { 1 } else { 8 } {
                walk.push((entry.path(), depth + 1));
                continue;
            }
            if !kind.is_file() {
                continue;
            }
            let name = entry.file_name();
            let Some(name) = name.to_str() else { continue };
            let ok = match agent {
                ClaudeCode => depth == 1 && name.strip_suffix(".jsonl").is_some_and(uuid),
                Codex => rollout(name).is_some(),
            };
            if ok && entry.metadata()?.len() > 0 {
                found.push(entry.path());
                if first {
                    return Ok(found);
                }
            }
        }
    }
    if agent == ClaudeCode
        && maybe(&root.join("history.jsonl"))?.is_some_and(|m| m.is_file() && m.len() > 0)
    {
        found.push(root.join("history.jsonl"))
    }
    Ok(found)
}

fn snapshot_key(path: &Path) -> String {
    let name = path.file_name().unwrap_or_default().to_string_lossy();
    let plain = name.strip_suffix(".zst").unwrap_or(&name);
    digest(plain)
}
fn compressed(path: &Path) -> bool {
    path.extension().is_some_and(|e| e == "zst")
}

fn quiet_at(modified: SystemTime) -> i64 {
    modified
        .duration_since(SystemTime::UNIX_EPOCH)
        .map_or(i64::MAX, |d| d.as_millis() as i64)
        .saturating_add(QUIET_MS)
}

fn scan(
    dir: &Path,
    root: &Path,
    agent: Agent,
    state: &mut State,
    now: i64,
    finals: bool,
) -> io::Result<bool> {
    scan_with_budget(dir, root, agent, state, now, finals, 1500)
}
fn scan_with_budget(
    dir: &Path,
    root: &Path,
    agent: Agent,
    state: &mut State,
    now: i64,
    finals: bool,
    millis: u128,
) -> io::Result<bool> {
    let paths = discover(root, agent, false)?;
    type Candidate = (PathBuf, String, (u64, SystemTime));
    let mut groups: BTreeMap<String, Vec<Candidate>> = BTreeMap::new();
    let mut missing = state.snapshot.keys().collect::<HashSet<_>>();
    for path in paths {
        let key = digest(&path.to_string_lossy());
        let meta = fs::symlink_metadata(&path)?;
        if !meta.is_file() {
            continue;
        }
        let length = if state.once.is_some() {
            let logical = snapshot_key(&path);
            let Some((limit, encoded)) = state.snapshot.get(&logical) else {
                continue;
            };
            missing.remove(&logical);
            if *encoded == compressed(&path) {
                meta.len().min(*limit)
            } else {
                meta.len()
            }
        } else {
            meta.len()
        };
        let file = path
            .file_name()
            .and_then(|n| n.to_str())
            .ok_or(io::ErrorKind::InvalidData)?;
        let group = if file == "history.jsonl" {
            "~history"
        } else {
            rollout(file).unwrap_or(file)
        };
        groups
            .entry(group.to_owned())
            .or_default()
            .push((path, key, (length, meta.modified()?)));
    }
    let mut batches: BTreeMap<(String, String), Vec<Turn>> = BTreeMap::new();
    let mut lasts: BTreeMap<(String, String), Vec<Turn>> = BTreeMap::new();
    let mut changed = state.once.is_some() || state.error || state.more;
    state.more = false;
    let started = Instant::now();
    let mut processed = 0usize;
    let resume = state.resume_at.take();
    let mut failed = !missing.is_empty() || (resume.is_some() && state.error);
    let zone = jiff::tz::TimeZone::system();
    let mut buffered = 0usize;
    for (group, mut files) in groups {
        if resume.as_ref().is_some_and(|start| &group < start) {
            continue;
        }
        let is_history = group == "~history";
        if is_history && failed {
            continue;
        }
        let due = state.due.get(&group).is_some_and(|at| *at <= now);
        if (!is_history || state.history_day == now / 86400000)
            && !due
            && files
                .iter()
                .all(|(_, key, stamp)| state.files.get(key) == Some(stamp))
        {
            continue;
        }
        // Yield between files so turning a source off cannot be blocked by
        // an entire archive. Changed files are discovered again next pass.
        if processed > 0
            && (buffered >= 32 * 1024 * 1024 || started.elapsed().as_millis() >= millis)
        {
            // A slow malformed group must not starve the rest of the archive.
            state.resume_at = Some(group);
            state.more = true;
            break;
        }
        changed = true;
        processed += 1;
        files.sort_by(|a, b| a.0.file_name().cmp(&b.0.file_name()));
        let mut codex = reader::Codex::default();
        let mut trailing = None;
        let mut quiet = i64::MIN;
        let mut whole = true;
        for (path, key, stamp) in files {
            let history = is_history.then_some((&state.covered, now - 30 * 86_400_000));
            // A re-encoded rollout has no usable byte boundary. Exclude
            // later events before they can consume the snapshot's answer.
            let through = state.once.as_ref().and_then(|_| {
                let (_, encoded) = state.snapshot.get(&snapshot_key(&path))?;
                (*encoded != compressed(&path)).then_some(state.through)
            });
            let file = File::open(&path)?.take(stamp.0);
            let rows = if path.extension().is_some_and(|e| e == "zst") {
                zstd::Decoder::new(file).and_then(|z| {
                    reader::read_part_until(BufReader::new(z), agent, history, &mut codex, through)
                })
            } else {
                reader::read_part_until(BufReader::new(file), agent, history, &mut codex, through)
            };
            let Ok((rows, last)) = rows else {
                failed = true;
                whole = false;
                break;
            };
            trailing = last;
            // Appending while the journal is offline must not change
            // whether the original snapshot was quiet.
            if let Some(recent) = &state.recent {
                if recent.contains(&snapshot_key(&path)) {
                    quiet = i64::MAX;
                }
            } else {
                quiet = quiet.max(quiet_at(stamp.1));
            }
            if agent == ClaudeCode
                && !is_history
                && let Some(id) = path.file_stem().and_then(|s| s.to_str())
            {
                state.covered.insert(digest(id));
            }
            if is_history {
                state.history_day = now / 86400000;
            }
            for mut row in rows {
                if state.once.is_some() && row.ms > state.through {
                    continue;
                }
                // A reply already sent alone is not sent again with the
                // prompt that later answers it.
                if row.context.as_ref().is_some_and(|c| state.seen.contains(c)) {
                    row.reply = None;
                }
                // A reply that rides with its prompt is not sent again
                // alone, from this session or from a copy of it. Turning
                // last replies on rereads every session, so this need only
                // be kept while they are on.
                let carried = (finals && row.reply.is_some())
                    .then(|| row.context.clone())
                    .flatten();
                let known = row
                    .alias
                    .as_ref()
                    .is_some_and(|alias| alias != &row.id && !state.seen.insert(alias.clone()));
                if !state.seen.insert(row.id.clone()) || known {
                    // Sent before last replies were kept, with its reply.
                    if let Some(c) = carried {
                        state.seen.insert(c);
                    }
                    continue;
                }
                if agent == ClaudeCode {
                    let k = digest(&format!("{}:{}", row.thread, row.input));
                    if is_history {
                        *state.fallback.entry(k).or_default() += 1;
                    } else if let Some(count) = state.fallback.get_mut(&k)
                        && *count > 0
                    {
                        *count -= 1;
                        continue;
                    }
                }
                if let Some(c) = carried {
                    state.seen.insert(c);
                }
                let (day, segment) = window(&zone, row.ms)?;
                buffered += row.input.len() + row.reply.as_ref().map_or(0, String::len) + 256;
                batches.entry((day, segment)).or_default().push(row);
            }
            state.files.insert(key, stamp);
        }
        state.due.remove(&group);
        if let Some(last) = trailing
            .filter(|_| whole && finals && !is_history)
            .filter(|last| !state.seen.contains(&last.id))
        {
            // A one-time import judges quiet at its own moment and returns
            // to nothing later.
            let at = if state.once.is_some() {
                state.through
            } else {
                now
            };
            if at < quiet {
                if state.once.is_none() {
                    state.due.insert(group, quiet);
                }
            } else if state.once.is_none() || last.ms <= state.through {
                buffered += last.reply.as_ref().map_or(0, String::len) + 256;
                state.held.entry(last.id.clone()).or_insert(last);
            }
        }
    }
    if !state.more {
        for (id, last) in std::mem::take(&mut state.held) {
            if finals && state.seen.insert(id) {
                let (day, segment) = window(&zone, last.ms)?;
                lasts.entry((day, segment)).or_default().push(last);
            }
        }
    }
    stage(dir, agent, state.once.as_deref(), batches)?;
    stage(&dir.join("final"), agent, state.once.as_deref(), lasts)?;
    state.error = failed;
    if !state.more {
        state.snapshot.clear();
        state.recent = None;
        if state.once.take().is_some() {
            // A resumed rollout can have a different encoding and already
            // include post-snapshot turns. Revisit it on the next opt-in.
            state.files.clear();
        }
    }
    Ok(changed)
}

fn window(zone: &jiff::tz::TimeZone, ms: i64) -> io::Result<(String, String)> {
    let stamp = Timestamp::from_millisecond(ms).map_err(|_| io::ErrorKind::InvalidData)?;
    let dt = zone.to_offset(stamp).to_datetime(stamp);
    Ok((
        dt.strftime("%Y%m%d").to_string(),
        format!("{}{:02}00_300", dt.strftime("%H"), dt.minute() / 5 * 5),
    ))
}

fn stage(
    dir: &Path,
    agent: Agent,
    once: Option<&str>,
    batches: BTreeMap<(String, String), Vec<Turn>>,
) -> io::Result<()> {
    if !batches.is_empty() {
        folder(dir)?;
    }
    for ((day, segment), mut rows) in batches {
        rows.sort_by(|a, b| (a.ms, &a.id).cmp(&(b.ms, &b.id)));
        // Long pasted prompts can fill a batch before the count limit.
        let mut remaining = rows.as_slice();
        while !remaining.is_empty() {
            let mut size = 256;
            let count = remaining
                .iter()
                .take(100)
                .take_while(|turn| {
                    size += serde_json::to_vec(turn).map_or(usize::MAX / 2, |v| v.len() + 1);
                    size <= 64 * 1024 * 1024
                })
                .count();
            if count == 0 {
                return Err(io::ErrorKind::InvalidData.into());
            }
            let chunk = &remaining[..count];
            remaining = &remaining[count..];
            let bytes = serde_json::to_vec(
                &json!({"v":1,"source":agent.name(),"import":once,"turns":chunk}),
            )?;
            if bytes.len() > 64 * 1024 * 1024 {
                return Err(io::ErrorKind::InvalidData.into());
            }
            let token = format!("{day}-{segment}-{:x}", Sha256::digest(&bytes));
            save(&dir.join(format!("agent_{token}.json")), &bytes)?;
        }
    }
    Ok(())
}

// `next` reads no state; the agent's state file names its pairing.
fn finals_for(dir: &Path, named: Option<&str>) -> bool {
    named.is_some_and(|n| {
        load(&dir.join("state.json")).is_ok_and(|s| s.pairing.as_deref() == Some(n))
    })
}
fn pending(dir: &Path, agent: Agent, first: bool, finals: bool) -> io::Result<Vec<Delivery>> {
    let mut entries = pending_in(dir, agent, first)?;
    let last = dir.join("final");
    // Last replies wait for a journal that takes them.
    if finals && !(first && !entries.is_empty()) && last.try_exists()? {
        entries.extend(pending_in(&last, agent, first)?);
    }
    Ok(entries)
}
fn pending_in(dir: &Path, agent: Agent, first: bool) -> io::Result<Vec<Delivery>> {
    let mut entries = Vec::new();
    for e in fs::read_dir(dir)? {
        let e = e?;
        let name = e.file_name();
        let Some(token) = name
            .to_str()
            .and_then(|s| s.strip_prefix("agent_"))
            .and_then(|s| s.strip_suffix(".json"))
        else {
            continue;
        };
        let mut parts = token.split('-');
        let day = parts.next().unwrap_or_default();
        let segment = parts.next().unwrap_or_default();
        if !e.file_type()?.is_file()
            || day.len() != 8
            || segment.len() != 10
            || parts.next().is_none_or(|s| s.len() != 64)
        {
            return Err(io::ErrorKind::InvalidData.into());
        }
        entries.push(Delivery {
            source: agent.name().to_owned(),
            day: day.to_owned(),
            segment: segment.to_owned(),
            path: e.path(),
            token: token.to_owned(),
        });
        if first {
            break;
        }
    }
    entries.sort_by(|a, b| a.token.cmp(&b.token));
    Ok(entries)
}

/// Read the latest worker observation without blocking the host health
/// loop on a scan, enumeration or pairing. A one-time job never declares.
static WAITING: std::sync::Mutex<[usize; 2]> = std::sync::Mutex::new([0; 2]);
pub fn waiting() -> [(&'static str, u64); 2] {
    let counts = *WAITING.lock().unwrap_or_else(|e| e.into_inner());
    [
        ("claude_code", counts[0] as u64),
        ("codex", counts[1] as u64),
    ]
}
static DECLARATIONS: std::sync::Mutex<[Option<bool>; 2]> = std::sync::Mutex::new([None; 2]);
pub fn declarations(paused: bool) -> Vec<(&'static str, &'static str)> {
    let snapshot = *DECLARATIONS.lock().unwrap_or_else(|e| e.into_inner());
    AGENTS
        .into_iter()
        .zip(snapshot)
        .filter_map(|(agent, state)| {
            Some((
                agent.name(),
                if state? {
                    "needs_attention"
                } else if paused {
                    "paused"
                } else {
                    "on"
                },
            ))
        })
        .collect()
}

/// A saved import may be waiting on a read error, with busy false.
pub fn needs_scan_answer(status: &Value, pairing_changed: bool) -> bool {
    status["once"] == true
        || ((pairing_changed || status["finals"] != true)
            && AGENTS.iter().any(|a| status[a.name()]["enabled"] == true))
}

/// The mode for this scan only. An unanswered lookup authorizes no one-time read.
pub fn scan_mode(listed: Option<&[String]>) -> &'static str {
    match listed {
        None => "",
        Some(list) if list.iter().any(|c| c == FINALS_CAPABILITY) => FINALS_CAPABILITY,
        Some(_) => CAPABILITY,
    }
}

/// Native hosts serialize commands on a background worker. A delivery stays
/// private until the paired journal advertises support and confirms its mark.
pub fn dispatch(base: &Path, op: &str, source: &str, token: &str) -> io::Result<Value> {
    dispatch_at(base, op, source, token, Agent::home)
}

fn dispatch_at(
    base: &Path,
    op: &str,
    source: &str,
    token: &str,
    home_for: impl Fn(Agent) -> io::Result<PathBuf>,
) -> io::Result<Value> {
    if !match op {
        "scan" => {
            source.is_empty()
                || (!token.is_empty() && matches!(source, CAPABILITY | FINALS_CAPABILITY))
        }
        "repair" | "next" | "status" | "finals" => source.is_empty(),
        "ack" | "trouble" | "ready" | "once" | "on" | "off" => {
            AGENTS.iter().any(|a| a.name() == source)
        }
        _ => false,
    } {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let root = base.join("agent-sessions");
    folder(&root)?;
    let lock = File::options()
        .create(true)
        .truncate(false)
        .write(true)
        .open(root.join("lock"))?;
    lock.lock()?;
    // Apply a fresh answer under the same lock as the read it authorizes.
    // The marker alone only enables continuous intake and queued deliveries.
    let marker = root.join("finals");
    let mut named = match fs::read_to_string(&marker) {
        Ok(value) => Some(value),
        Err(e) if e.kind() == io::ErrorKind::NotFound => None,
        Err(e) if op == "finals" || (op == "scan" && !source.is_empty()) => return Err(e),
        Err(_) => None,
    };
    let answer = match op {
        "scan" if !source.is_empty() => Some(source == FINALS_CAPABILITY),
        "finals" => Some(!token.is_empty()),
        _ => None,
    };
    if let Some(takes) = answer {
        let target = takes.then(|| digest(token));
        if target != named {
            if let Some(value) = &target {
                // Persist both invalidations before the marker. A failed
                // scan reloads state from disk, and the next pass sees
                // the marker already set. Keep receipts for sent turns.
                for agent in AGENTS {
                    let path = root.join(agent.name()).join("state.json");
                    let mut state = load(&path)?;
                    if !state.files.is_empty() || state.resume_at.is_some() {
                        state.files.clear();
                        state.resume_at = None;
                        save(&path, &serde_json::to_vec(&state)?)?;
                    }
                }
                save(&marker, value.as_bytes())?;
            } else {
                fs::remove_file(&marker)?;
            }
            named = target;
        }
    }
    let mut snapshot = [None; 2];
    let mut finals_on = false;
    let mut result = json!({"terminal_available":terminal(), "once":false});
    for (idx, agent) in AGENTS.into_iter().enumerate() {
        let name = agent.name();
        if !source.is_empty() && source != name && matches!(op, "ready" | "ack" | "trouble") {
            continue;
        }
        let dir = root.join(name);
        folder(&dir)?;
        let blocked = dir.join("trouble");
        let skip = dir.join("retry");
        if op == "trouble" {
            save(&blocked, b"")?;
            save(&skip, b"")?;
            return Ok(Value::Null);
        }
        if op == "scan" && skip.try_exists()? {
            fs::remove_file(&skip)?;
        }
        if (op == "ack" || (source == name && matches!(op, "off" | "on" | "once")))
            && blocked.try_exists()?
        {
            fs::remove_file(&blocked)?;
        }
        if op == "ready" {
            return Ok(Value::Bool(
                !dir.join("held").try_exists()? && !skip.try_exists()?,
            ));
        }
        if op == "ack" {
            if token.len() != 84
                || !token
                    .bytes()
                    .all(|b| b.is_ascii_hexdigit() || b == b'-' || b == b'_')
            {
                return Err(io::ErrorKind::InvalidInput.into());
            }
            let name = format!("agent_{token}.json");
            match fs::remove_file(dir.join(&name)) {
                Err(e) if e.kind() == io::ErrorKind::NotFound => {
                    fs::remove_file(dir.join("final").join(&name))?
                }
                other => other?,
            }
            let mut waiting = WAITING.lock().unwrap_or_else(|e| e.into_inner());
            waiting[idx] = waiting[idx].saturating_sub(1);
            return Ok(Value::Null);
        }
        let held = dir.join("held");
        if op == "next" {
            if !held.try_exists()?
                && !skip.try_exists()?
                && let Some(d) =
                    pending(&dir, agent, true, finals_for(&dir, named.as_deref()))?.first()
            {
                return Ok(serde_json::to_value(d)?);
            }
            continue;
        }
        let path = dir.join("state.json");
        let mut state = load(&path)?;
        let home = state
            .selected_home
            .clone()
            .map_or_else(|| home_for(agent), Ok)?;
        let now = Timestamp::now().as_millisecond();
        let mut dirty = false;
        if source == name {
            state.resume_at = None;
            match op {
                "once" if !state.enabled && (state.once.is_none() || state.error) => {
                    state.selected_home = Some(home.clone());
                    state.through = now;
                    let mut recent = HashSet::new();
                    state.snapshot = discover(&home, agent, false)?
                        .into_iter()
                        .map(|p| {
                            let key = snapshot_key(&p);
                            let meta = fs::symlink_metadata(&p)?;
                            if quiet_at(meta.modified()?) > now {
                                recent.insert(key.clone());
                            }
                            Ok((key, (meta.len(), compressed(&p))))
                        })
                        .collect::<io::Result<_>>()?;
                    state.recent = Some(recent);
                    state.once = Some(digest(&format!("{name}-{now}")));
                    dirty = true
                }
                "on" => {
                    state.selected_home = Some(home.clone());
                    state.enabled = true;
                    state.snapshot.clear();
                    state.recent = None;
                    state.once = None;
                    dirty = true
                }
                "off" => {
                    save(&held, b"")?;
                    state.selected_home = None;
                    state.enabled = false;
                    state.snapshot.clear();
                    state.recent = None;
                    state.once = None;
                    state.more = false;
                    state.error = false;
                    state.due.clear();
                    state.held.clear();
                    dirty = true
                }
                _ => return Err(io::ErrorKind::InvalidInput.into()),
            }
        }
        let changed_pair = op == "scan"
            && !token.is_empty()
            && state.pairing.as_ref().is_some_and(|s| s != &digest(token));
        if op == "scan" && !token.is_empty() && state.pairing.as_ref() != Some(&digest(token)) {
            state.pairing = Some(digest(token));
            dirty = true;
        }
        if op == "repair" || changed_pair {
            state.resume_at = None;
            state.due.clear();
            state.held.clear();
            state.files.clear();
            state.seen.clear();
            state.covered.clear();
            state.fallback.clear();
            state.history_day = 0;
            dirty = true
        }
        let finals = named.is_some() && state.pairing == named;
        finals_on |= finals;
        if op == "scan" && (state.enabled || (state.once.is_some() && answer.is_some())) {
            dirty |= match scan(&dir, &home, agent, &mut state, now, finals) {
                Ok(changed) => changed,
                Err(_) => {
                    state = load(&path)?;
                    state.error = true;
                    true
                }
            };
        }
        if !state.enabled && state.once.is_none() {
            state.selected_home = None;
        }
        if dirty {
            save(&path, &serde_json::to_vec(&state)?)?
        }
        if source == name && matches!(op, "once" | "on") && held.try_exists()? {
            fs::remove_file(&held)?;
        }
        let queue = if held.try_exists()? {
            Vec::new()
        } else {
            pending(&dir, agent, false, finals)?
        };
        WAITING.lock().unwrap_or_else(|e| e.into_inner())[idx] = queue.len();
        let detected = discover(&home, agent, true);
        let error = state.error || detected.is_err() || blocked.try_exists()?;
        snapshot[idx] = state.enabled.then_some(error);
        if state.once.is_some() {
            result["once"] = json!(true);
        }
        result[name] = json!({"detected":detected.as_ref().is_ok_and(|v|!v.is_empty()),"enabled":state.enabled,
            "pending":queue.len(),"busy":state.once.is_some() && !error,"error":error});
    }
    if op == "next" {
        return Ok(Value::Null);
    }
    *DECLARATIONS.lock().unwrap_or_else(|e| e.into_inner()) = snapshot;
    result["finals"] = json!(finals_on);
    Ok(result)
}
