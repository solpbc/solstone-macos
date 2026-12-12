// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use super::*;

#[cfg(test)]
thread_local! { static READS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) }; }
#[cfg(test)]
pub(super) fn listing_reads() -> usize {
    READS.get()
}

use crate::{Listing, Source, listing};
use solstone_folder_sync::files::sha256_hex;
use std::time::Duration;

#[derive(Clone, Serialize, PartialEq, Eq)]
pub(super) struct Item {
    pub id: String,
    name: String,
    size: Option<u64>,
    modified: u64,
    pub kind: String,
    mixed: bool,
    pub oversize: bool,
    size_limit: u64,
    pub dismissed: bool,
    can_choose: bool,
    part: Option<u32>,
    gap: bool,
    group_id: Option<String>,
    #[serde(skip)]
    pub key: String,
    #[serde(skip)]
    stamp: String,
    #[serde(skip)]
    series: Option<String>,
    // Keep the checked local part set even if a sibling cannot appear as an
    // ordinary upload row. Never serialize sibling paths or file identities.
    #[serde(skip)]
    photo_parts: Arc<[(String, String)]>,
}

#[derive(Clone)]
pub(super) struct Check {
    pub id: String,
    pub memory: Memory,
    pub needs_refresh: bool,
    pub items: Vec<Item>,
    pub reasons: BTreeSet<&'static str>,
    skipped: u32,
    pub stop: Option<Arc<AtomicBool>>,
    pub cache: BTreeMap<String, Listing>,
}
fn split(name: &str) -> Option<(String, u32)> {
    let name = name.to_ascii_lowercase();
    let (prefix, number) = name.strip_suffix(".zip")?.rsplit_once('-')?;
    if !prefix.starts_with("takeout-")
        || prefix.len() <= 8
        || number.len() != 3
        || !number.bytes().all(|b| b.is_ascii_digit())
    {
        return None;
    }
    let part = number.parse().ok()?;
    (part > 0).then(|| (prefix.to_owned(), part))
}

fn classify(f: Listing, formats: &Formats) -> Result<Option<(&'static str, bool)>> {
    let has = |id: &str| formats.0.contains(id);
    let keep = f.keep && has("keep");
    let blogger = f.blogger && has("blogger");
    let bulk = keep || blogger;
    if f.photos {
        return if has("takeout_photos") {
            Ok(Some((
                "takeout_photos",
                f.keep || f.blogger || f.gemini || f.other,
            )))
        } else {
            Err("unsupported")
        };
    }
    if f.possible_photos {
        return Err("unsupported");
    }
    if [f.keep || f.blogger || f.gemini, f.health, f.journal, f.chat]
        .into_iter()
        .filter(|x| *x)
        .count()
        > 1
    {
        return Err("unsupported");
    }
    if bulk {
        let mixed = f.other || f.gemini || keep != f.keep || blogger != f.blogger;
        return Ok(Some((
            if keep && blogger {
                "keep_blogger"
            } else if keep {
                "keep"
            } else {
                "blogger"
            },
            mixed,
        )));
    }
    if f.gemini && has("gemini") {
        return Ok(Some(("gemini", f.other || f.keep || f.blogger)));
    }
    if f.health && has("health") {
        if f.entries > 10000 || f.directory_bytes > 16 << 20 {
            return Err("limit");
        }
        return Ok(Some(("health", false)));
    }
    if f.journal && has("journal") {
        return Ok(Some(("journal", false)));
    }
    if f.chat && has("chat") {
        return Ok(Some(("chat", false)));
    }
    Ok(None)
}
fn modified(m: &fs::Metadata) -> Result<Duration> {
    m.modified()
        .map_err(|_| "unreadable")?
        .duration_since(UNIX_EPOCH)
        .map_err(|_| "unreadable")
}
fn key(file: &File) -> Result<String> {
    let m = file.metadata().map_err(|_| "access")?;
    Ok(sha256_hex(
        format!(
            "{}:{}:{}",
            identity(file)?,
            m.len(),
            modified(&m)?.as_nanos()
        )
        .as_bytes(),
    ))
}
pub(super) fn stamp(file: &File) -> Result<String> {
    let stable = key(file)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        let m = file.metadata().map_err(|_| "access")?;
        Ok(format!("{}:{}:{}", stable, m.ctime(), m.ctime_nsec()))
    }
    #[cfg(windows)]
    Ok(stable)
}
fn candidate(root: &Root, name: &str) -> Result<File> {
    #[cfg(target_os = "macos")]
    if name == "AppleJournalEntries" {
        return Ok(root.folder(name)?.0);
    }
    root.file(name)
}
#[cfg(target_os = "macos")]
pub(super) fn folder_key(file: &File, cancel: &dyn Fn() -> bool) -> Result<String> {
    Ok(format!("{}:{}", key(file)?, journal_folder(file, cancel)?))
}
#[cfg(target_os = "macos")]
fn journal_folder(file: &File, cancel: &dyn Fn() -> bool) -> Result<String> {
    let root = Root(file.try_clone().map_err(|_| "access")?);
    let entries = root.folder("Entries")?;
    let (mut names, partial) = entries.names(cancel)?;
    if partial {
        return Err("limit");
    }
    names.sort();
    let mut stamps = Vec::new();
    for n in names {
        if cancel() {
            return Err("limit");
        }
        if n.to_ascii_lowercase().ends_with(".html") {
            let f = entries.file(&n)?;
            stamps.push((n, stamp(&f)?));
        }
    }
    if stamps.is_empty() {
        return Err("unsupported");
    }
    match root.file("index.html") {
        Ok(index) => stamps.push(("index/index.html".into(), stamp(&index)?)),
        Err("gone") => {}
        Err(e) => return Err(e),
    }
    match root.folder("Resources") {
        Ok(dir) => {
            stamps.push(("Resources/".into(), stamp(&dir.0)?));
            let (mut resources, partial) = dir.names(cancel)?;
            if partial || resources.len() + stamps.len() > MAX_VISITS {
                return Err("limit");
            }
            resources.sort();
            for resource in resources {
                if cancel() {
                    return Err("limit");
                }
                stamps.push((
                    format!("Resources/{resource}"),
                    stamp(&dir.file(&resource)?)?,
                ));
            }
        }
        Err("gone") => {}
        Err(e) => return Err(e),
    }
    Ok(sha256_hex(
        &serde_json::to_vec(&(entries.id()?, stamps)).map_err(|_| "unreadable")?,
    ))
}
struct Budget<'a> {
    end: Instant,
    stop: &'a AtomicBool,
    bytes: u64,
    files: usize,
}
impl Budget<'_> {
    fn done(&self) -> bool {
        self.stop.load(Ordering::Acquire) || Instant::now() >= self.end
    }
}
impl Check {
    pub fn new(memory: Memory) -> Self {
        Self {
            id: token(),
            memory,
            needs_refresh: true,
            items: vec![],
            reasons: BTreeSet::new(),
            skipped: 0,
            stop: None,
            cache: BTreeMap::new(),
        }
    }
    pub fn running(&self) -> bool {
        self.stop.is_some()
    }
    pub fn cancel(&mut self) {
        if let Some(stop) = self.stop.take() {
            stop.store(true, Ordering::Release)
        }
    }
    pub fn eligible(&self) -> bool {
        !self.running() && !self.memory.paused && self.memory.last_success.is_some()
    }
    pub fn view(&self, repeat: bool) -> Value {
        let phase = if self.running() {
            "checking"
        } else if self.needs_refresh || self.memory.paused || self.memory.last_success.is_none() {
            if repeat { "paused" } else { "unavailable" }
        } else if self.reasons.is_empty() {
            "complete"
        } else {
            "partial"
        };
        json!({"id":self.id,"location":self.memory.location,"phase":phase,"last_success":self.memory.last_success,
            "can_repeat":!repeat && self.eligible(),"skipped":self.skipped,"reasons":self.reasons,"rows":self.items})
    }
    fn assess(
        &self,
        root: &Root,
        name: &str,
        formats: &Formats,
        budget: &mut Budget<'_>,
        cache: &mut BTreeMap<String, Listing>,
    ) -> Result<Option<Item>> {
        let lower = name.to_ascii_lowercase();
        let folder = cfg!(target_os = "macos")
            && name == "AppleJournalEntries"
            && formats.0.contains("journal");
        let enex = lower.ends_with(".enex") && formats.0.contains("enex");
        if (!folder && !enex && !lower.ends_with(".zip"))
            || lower.starts_with('~')
            || lower.starts_with("unconfirmed ")
        {
            return Ok(None);
        }
        if name.contains(['/', '\\']) || name.chars().any(char::is_control) {
            return Err("unsupported");
        }
        if budget.files == 0 {
            return Err("limit");
        }
        budget.files -= 1;
        let file = candidate(root, name)?;
        let m = file.metadata().map_err(|_| "unreadable")?;
        let modified = modified(&m)?.as_secs();
        if now().saturating_sub(modified) < 2 {
            return Err("busy");
        }
        let before = stamp(&file)?;
        let key = key(&file)?;

        let (kind, mixed) = if enex {
            ("enex", false)
        } else if folder {
            #[cfg(target_os = "macos")]
            {
                let _ = journal_folder(&file, &|| budget.done())?;
            }
            ("journal_folder", false)
        } else {
            let facts = if let Some(f) = self.cache.get(&before) {
                *f
            } else {
                if budget.bytes == 0 {
                    return Err("limit");
                }
                #[cfg(test)]
                READS.set(READS.get() + 1);
                let outcome = listing::scan_bounded(
                    &Source {
                        input: &file,
                        len: m.len(),
                        cancel: &|| budget.done(),
                    },
                    budget.bytes,
                );
                match outcome {
                    Ok(f) => {
                        budget.bytes -= f.directory_bytes;
                        f
                    }
                    Err(e) => {
                        budget.bytes = budget.bytes.saturating_sub(m.len().min(32 << 20));
                        return Err(
                            if matches!(e, crate::Error::Limit | crate::Error::Cancelled) {
                                "limit"
                            } else {
                                "unreadable"
                            },
                        );
                    }
                }
            };
            // Keep only bounded in-memory evidence, including negative matches.
            // Never reopen unchanged unrelated ZIP listings on a repeat pass.
            if stamp(&file)? != before {
                return Err("busy");
            }
            cache.insert(before.clone(), facts);
            let Some(pair) = classify(facts, formats)? else {
                return Ok(None);
            };
            pair
        };
        if stamp(&file)? != before {
            return Err("busy");
        }
        #[cfg(target_os = "macos")]
        let key = if folder {
            format!("{}:{}", key, journal_folder(&file, &|| budget.done())?)
        } else {
            key
        };
        let (series, part) = split(name)
            .map(|(a, b)| (Some(a), Some(b)))
            .unwrap_or_default();
        let size_limit = if matches!(kind, "journal" | "enex") {
            2u64 << 30
        } else {
            4u64 << 30
        };
        let oversize = !folder && kind != "takeout_photos" && m.len() > size_limit;
        Ok(Some(Item {
            id: token(),
            name: name.to_owned(),
            size: (!folder).then_some(m.len()),
            modified,
            kind: kind.into(),
            mixed,
            oversize,
            size_limit,
            dismissed: false,
            can_choose: !oversize,
            part,
            series,
            photo_parts: Arc::default(),
            gap: false,
            group_id: None,
            key,
            stamp: before,
        }))
    }

    pub fn scan(&mut self, formats: &Formats, repeat: bool, manual: bool) -> Result<()> {
        let stop = self.stop.clone().unwrap_or_default();
        let mut budget = Budget {
            end: Instant::now() + Duration::from_secs(12),
            stop: &stop,
            bytes: 128 << 20,
            files: 512,
        };
        let root = Root::open(&self.memory.location)?;
        let identity = root.id()?;
        if !self.memory.root.is_empty() && self.memory.root != identity {
            return Err("changed");
        }
        self.memory.root = identity;
        let (mut names, mut partial) = root.names(&|| budget.done())?;
        names.sort();
        let mut blocked = BTreeSet::new();
        let mut seen = BTreeSet::new();
        let mut next = BTreeMap::new();
        let mut groups: BTreeMap<String, (String, BTreeSet<u32>)> = BTreeMap::new();
        let mut cache = BTreeMap::new();
        self.items.clear();
        self.reasons.clear();
        self.skipped = 0;
        for name in names {
            if budget.done() || self.items.len() >= MAX_ROWS || budget.files == 0 {
                partial = true;
                break;
            }
            match self.assess(&root, &name, formats, &mut budget, &mut cache) {
                Ok(Some(item)) => {
                    if let (Some(series), Some(n)) = (&item.series, item.part) {
                        let group = groups
                            .entry(series.clone())
                            .or_insert_with(|| (token(), BTreeSet::new()));
                        if !group.1.insert(n) || item.kind == "takeout_photos" {
                            blocked.insert(series.clone());
                        }
                    }
                    if seen.insert(item.key.clone()) {
                        self.items.push(item)
                    }
                }
                Ok(None) => {}
                Err(reason) => {
                    if let Some((series, _)) = split(&name) {
                        blocked.insert(series);
                    }
                    self.skipped += 1;
                    self.reasons.insert(match reason {
                        "busy" | "cloud" | "limit" | "unsupported" => reason,
                        _ => "unreadable",
                    });
                }
            }
        }
        if partial {
            self.reasons.insert("limit");
        }
        if Root::open(&self.memory.location)?.id()? != self.memory.root {
            return Err("changed");
        }
        if !self.reasons.is_empty() || !blocked.is_empty() {
            next.clone_from(&self.memory.known)
        }
        let mut photos = BTreeMap::new();
        for item in &self.items {
            if item.kind == "takeout_photos"
                && let Some(series) = &item.series
            {
                photos.entry(series.clone()).or_insert_with(|| {
                    let parts: Arc<[(String, String)]> = self
                        .items
                        .iter()
                        .filter(|r| {
                            r.series.as_ref() == Some(series)
                                && matches!(
                                    r.kind.as_str(),
                                    "takeout_photos"
                                        | "keep"
                                        | "blogger"
                                        | "keep_blogger"
                                        | "gemini"
                                )
                        })
                        .map(|r| (r.name.clone(), r.stamp.clone()))
                        .collect();
                    parts
                });
            }
        }
        self.items.retain_mut(|item| {
            if next.len() >= MAX_MEMORY && !next.contains_key(&item.key) {
                self.reasons.insert("limit");
                self.skipped += 1;
                return false;
            }
            if let Some(series) = &item.series {
                if (partial || blocked.contains(series)) && item.kind != "takeout_photos" {
                    self.reasons.insert("unsupported");
                    self.skipped += 1;
                    return false;
                }
                if let Some(members) = photos.get(series) {
                    item.photo_parts = members.clone();
                }
                let (group, parts) = &groups[series];
                item.group_id = Some(group.clone());
                item.gap = parts.last().copied().unwrap_or(0) as usize != parts.len();
            }
            if repeat && !manual && item.oversize {
                return false;
            }
            let status = self
                .memory
                .known
                .get(&item.key)
                .map(String::as_str)
                .unwrap_or(if repeat && !item.oversize {
                    "new"
                } else {
                    "seen"
                });
            next.insert(item.key.clone(), status.to_owned());
            item.dismissed = status == "dismissed";
            status != "accepted"
        });
        self.cache = cache;
        self.memory.known = next;
        self.memory.paused = false;
        self.needs_refresh = false;
        self.memory.last_success = Some(now());
        Ok(())
    }
    pub fn recheck(
        &mut self,
        formats: &Formats,
        item: &Item,
        ticket: &str,
        action: &str,
    ) -> Result<Vec<Choice>> {
        let root = Root::open(&self.memory.location).map_err(|_| "root_lost")?;
        if root.id().as_ref() != Ok(&self.memory.root) {
            return Err("root_lost");
        }
        if self
            .stop
            .as_ref()
            .is_some_and(|s| s.load(Ordering::Acquire))
        {
            return Err("changed");
        }
        let _ = candidate(&root, &item.name)?;
        self.cache.clear();
        self.scan(formats, false, false).map_err(|_| "root_lost")?;
        let fresh = self
            .items
            .iter()
            .find(|r| {
                r.name == item.name
                    && r.key == item.key
                    && r.stamp == item.stamp
                    && r.kind == item.kind
                    && r.mixed == item.mixed
                    && r.gap == item.gap
                    && r.photo_parts == item.photo_parts
            })
            .ok_or("changed")?;
        let single = [(fresh.name.clone(), fresh.stamp.clone())];
        let parts = if action == "prepare_photos" && !fresh.photo_parts.is_empty() {
            fresh.photo_parts.as_ref()
        } else {
            &single
        };
        parts
            .iter()
            .map(|(name, before)| {
                let file = candidate(&root, name)?;
                if stamp(&file)? != *before {
                    return Err("changed");
                }
                let (length, key) = if name == &fresh.name {
                    (fresh.size.unwrap_or(0), fresh.key.clone())
                } else {
                    (file.metadata().map_err(|_| "changed")?.len(), key(&file)?)
                };
                Ok(Choice {
                    file,
                    path: self.memory.location.join(name),
                    length,
                    kind: fresh.kind.clone(),
                    binding: self.memory.binding.clone(),
                    key,
                    ticket: ticket.to_owned(),
                    stamp: before.clone(),
                })
            })
            .collect()
    }
}
