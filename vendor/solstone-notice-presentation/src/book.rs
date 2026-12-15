// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! Bounded, versioned Sans-I/O notification state book.
//!
//! `NoticeBook` tracks pairing scope, journal generation, feed cursor, and per-id
//! presentation state (`settled`, `outstanding`, `revision`, `os_id`, `seen_read`,
//! `touched_seq`). Every step delegates presentation decisions to [`crate::decide`]
//! and reports an explicit `dirty: bool` so callers skip persistence when nothing
//! changed.
//!
//! Posting is two-phase: when [`NoticeBook::apply_detail`] or
//! [`NoticeBook::apply_sealed`] returns `should_post == true`, the entry is NOT
//! yet marked `settled` or `outstanding` (`dirty == false`). The caller posts the
//! OS notification and then commits via [`NoticeBook::mark_posted`], so a transient
//! OS post failure retries cleanly. OS dismissal is best-effort/idempotent across
//! platforms, so emitting `clear_os_ids` / `clear_os_id` clears `outstanding` and
//! `os_id` immediately.

use std::collections::{BTreeMap, BTreeSet};
use std::fmt;

use serde::{Deserialize, Serialize};

use crate::protocol::{ChangeOp, ChangesBatch, CollectionPage, NoticeDetail, valid_notice_id};
use crate::{Arrival, Decision, Disposition, Effect, Fact, Revision, decide};

/// Persisted schema version for [`NoticeBook`].
pub const BOOK_VERSION: u32 = 1;

/// Maximum number of non-outstanding entries retained in [`NoticeBook::entries`].
pub const MAX_ENTRIES: usize = 256;

/// Persisted state for one 32-hex notification identity in the active scope.
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct BookEntry {
    pub settled: bool,
    pub outstanding: bool,
    pub revision: Option<u64>,
    pub os_id: Option<String>,
    pub seen_read: bool,
    pub touched_seq: u64,
}

impl BookEntry {
    fn blank(touched_seq: u64) -> Self {
        Self {
            settled: false,
            outstanding: false,
            revision: None,
            os_id: None,
            seen_read: false,
            touched_seq,
        }
    }

    fn semantic_eq(&self, other: &Self) -> bool {
        self.settled == other.settled
            && self.outstanding == other.outstanding
            && self.revision == other.revision
            && self.os_id == other.os_id
            && self.seen_read == other.seen_read
    }
}

/// Errors returned when loading or encoding a persisted [`NoticeBook`].
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum BookError {
    InvalidJson,
    UnsupportedVersion(u32),
    InvalidEntryId,
    InvalidOutstandingState,
    EncodeFailed,
}

impl fmt::Display for BookError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidJson => write!(f, "invalid notice book JSON"),
            Self::UnsupportedVersion(v) => write!(f, "unsupported notice book version {v}"),
            Self::InvalidEntryId => write!(f, "notice book contains non-32-hex entry id"),
            Self::InvalidOutstandingState => {
                write!(f, "outstanding flag and non-empty os_id must agree")
            }
            Self::EncodeFailed => write!(f, "failed to encode notice book JSON"),
        }
    }
}

impl std::error::Error for BookError {}

/// Current client permission, preference, and foreground visibility state.
#[derive(Clone, Debug, Default, Eq, PartialEq, Serialize, Deserialize)]
pub struct Lens {
    pub permission: bool,
    pub preference: bool,
    pub foreground_notice_id: Option<String>,
    pub history_visible: bool,
}

impl Lens {
    /// Returns `true` when the owner is actively viewing either the notification
    /// history list or this specific notification detail.
    pub fn is_foreground_for(&self, id: &str) -> bool {
        self.history_visible || self.foreground_notice_id.as_deref() == Some(id)
    }
}

/// Result of [`NoticeBook::apply_pairing_change`].
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub struct PairingStep {
    pub clear_os_ids: Vec<String>,
    pub dirty: bool,
}

/// Result of [`NoticeBook::apply_lens`].
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub struct LensStep {
    pub clear_os_ids: Vec<String>,
    pub dirty: bool,
}

/// Result of [`NoticeBook::apply_snapshot`].
///
/// `advance_cursor` is `Some(rev)` ONLY when `feed_revision` was held back
/// pending `need_detail_ids` (with `more_detail_checks_pending == false`); the
/// caller commits [`NoticeBook::advance_cursor`] after finishing those fetches.
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub struct SnapshotStep {
    pub clear_os_ids: Vec<String>,
    pub need_detail_ids: Vec<String>,
    pub more_detail_checks_pending: bool,
    pub advance_cursor: Option<u64>,
    pub dirty: bool,
}

/// One deduplicated detail fetch needed to finish a changes batch.
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub struct ChangeFetch {
    pub id: String,
    pub revision: u64,
    pub alert: bool,
}

/// Result of [`NoticeBook::apply_changes`].
///
/// `fetch_details` mirrors `fetch_detail_ids` 1-to-1 with each item's final
/// `(revision, alert)` from the batch. `advance_cursor` is `Some(rev)` ONLY
/// when `feed_revision` was held back pending `fetch_detail_ids`.
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub struct ChangesStep {
    pub need_resnapshot: bool,
    pub clear_os_ids: Vec<String>,
    pub fetch_detail_ids: Vec<String>,
    pub fetch_details: Vec<ChangeFetch>,
    pub advance_cursor: Option<u64>,
    pub dirty: bool,
}

/// Result of [`NoticeBook::apply_detail`], [`NoticeBook::apply_missing`], or
/// [`NoticeBook::apply_sealed`].
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub struct ItemStep {
    pub effect: Effect,
    pub clear_os_id: Option<String>,
    pub should_post: bool,
    pub dirty: bool,
}

/// Persisted per-client notification state for one active pairing and generation.
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct NoticeBook {
    pub version: u32,
    pub pairing_scope: String,
    pub generation: String,
    pub feed_revision: u64,
    pub entries: BTreeMap<String, BookEntry>,
}

impl Default for NoticeBook {
    fn default() -> Self {
        Self::new()
    }
}

impl NoticeBook {
    /// Creates an empty version-1 notice book.
    pub fn new() -> Self {
        Self {
            version: BOOK_VERSION,
            pairing_scope: String::new(),
            generation: String::new(),
            feed_revision: 0,
            entries: BTreeMap::new(),
        }
    }

    /// Validates all schema and entry invariants on this book.
    pub fn validate(&self) -> Result<(), BookError> {
        if self.version != BOOK_VERSION {
            return Err(BookError::UnsupportedVersion(self.version));
        }
        for (id, entry) in &self.entries {
            if !valid_notice_id(id) {
                return Err(BookError::InvalidEntryId);
            }
            let valid_os_id = match &entry.os_id {
                Some(os_id) => entry.outstanding && !os_id.is_empty(),
                None => !entry.outstanding,
            };
            if !valid_os_id {
                return Err(BookError::InvalidOutstandingState);
            }
        }
        Ok(())
    }

    /// Serializes this book to strict UTF-8 JSON bytes.
    pub fn to_json_bytes(&self) -> Result<Vec<u8>, BookError> {
        self.validate()?;
        serde_json::to_vec(self).map_err(|_| BookError::EncodeFailed)
    }

    /// Strictly parses and validates a persisted JSON notice book.
    pub fn from_json_bytes(bytes: &[u8]) -> Result<Self, BookError> {
        let book: Self = serde_json::from_slice(bytes).map_err(|_| BookError::InvalidJson)?;
        book.validate()?;
        Ok(book)
    }

    /// Handles pairing switch or unpair (`new_scope == ""`).
    ///
    /// No-op (`dirty == false`) when `new_scope` matches the current scope.
    pub fn apply_pairing_change(&mut self, new_scope: &str) -> PairingStep {
        if self.pairing_scope == new_scope {
            return PairingStep {
                clear_os_ids: Vec::new(),
                dirty: false,
            };
        }
        let clear_os_ids = self.collect_outstanding_os_ids();
        self.entries.clear();
        self.generation.clear();
        self.feed_revision = 0;
        self.pairing_scope = new_scope.to_owned();
        PairingStep {
            clear_os_ids,
            dirty: true,
        }
    }

    /// Pure offline consent-withdrawal step.
    ///
    /// When either `lens.permission` or `lens.preference` is `false`, clears
    /// every outstanding OS alert immediately while preserving `settled`,
    /// `revision`, and `seen_read`.
    pub fn apply_lens(&mut self, lens: &Lens) -> LensStep {
        if lens.permission && lens.preference {
            return LensStep {
                clear_os_ids: Vec::new(),
                dirty: false,
            };
        }
        let ids: Vec<String> = self
            .entries
            .iter()
            .filter(|(_, entry)| entry.outstanding)
            .map(|(id, _)| id.clone())
            .collect();
        let mut clear_os_ids = Vec::new();
        let mut dirty = false;
        for id in ids {
            let Some(existing) = self.entries.get(&id).cloned() else {
                continue;
            };
            let decision = decide(Fact {
                scope_changed: false,
                same_scope: true,
                revision: Revision::Same,
                arrival: Arrival::CatchUp,
                disposition: None,
                alert: false,
                read: false,
                explicit_unread: false,
                settled: existing.settled,
                outstanding: existing.outstanding,
                permission: lens.permission,
                preference: lens.preference,
                foreground: false,
            });
            if decision.effect == Effect::Clear {
                let seq = self.next_touched_seq();
                if let Some(entry) = self.entries.get_mut(&id) {
                    if let Some(os_id) = entry.os_id.take() {
                        clear_os_ids.push(os_id);
                    }
                    entry.outstanding = false;
                    entry.touched_seq = seq;
                    dirty = true;
                }
            }
        }
        if dirty {
            self.enforce_cap();
        }
        LensStep {
            clear_os_ids,
            dirty,
        }
    }

    /// Applies one `GET /api/notifications` snapshot page (`Arrival::CatchUp`).
    ///
    /// Stamps every item with `page.revision`, clears ineligible or closed/read
    /// outstanding banners, and returns off-page outstanding IDs that still
    /// need `GET /api/notifications/{id}` verification (bounded by
    /// `max_detail_checks`). Holds `feed_revision` back whenever unchecked
    /// off-page outstanding entries remain.
    pub fn apply_snapshot(
        &mut self,
        page: &CollectionPage,
        lens: &Lens,
        max_detail_checks: usize,
    ) -> SnapshotStep {
        if page.generation.is_empty() {
            return SnapshotStep {
                clear_os_ids: Vec::new(),
                need_detail_ids: Vec::new(),
                more_detail_checks_pending: false,
                advance_cursor: None,
                dirty: false,
            };
        }

        let mut clear_os_ids = Vec::new();
        let mut dirty = false;

        if self.generation.is_empty() {
            self.generation = page.generation.clone();
            dirty = true;
        } else if self.generation != page.generation {
            clear_os_ids.extend(self.collect_outstanding_os_ids());
            self.entries.clear();
            self.feed_revision = 0;
            self.generation = page.generation.clone();
            dirty = true;
        }

        let mut page_ids = BTreeSet::new();
        for item in &page.items {
            if !valid_notice_id(&item.id) {
                continue;
            }
            page_ids.insert(item.id.as_str());
            let existing = self.entries.get(&item.id).cloned();
            let revision = compare_revision(
                existing.as_ref().and_then(|e| e.revision),
                Some(page.revision),
            );
            let explicit_unread = existing.as_ref().is_some_and(|e| e.seen_read)
                && !item.read
                && !is_closed(item.state);
            let decision = decide(Fact {
                scope_changed: false,
                same_scope: true,
                revision,
                arrival: Arrival::CatchUp,
                disposition: Some(item.state),
                alert: item.alert,
                read: item.read,
                explicit_unread,
                settled: existing.as_ref().is_some_and(|e| e.settled),
                outstanding: existing.as_ref().is_some_and(|e| e.outstanding),
                permission: lens.permission,
                preference: lens.preference,
                foreground: lens.is_foreground_for(&item.id),
            });
            let (cleared, mutated) =
                self.commit_non_post(&item.id, decision, Some(page.revision), item.read);
            if let Some(os_id) = cleared {
                clear_os_ids.push(os_id);
            }
            dirty |= mutated;
        }

        let (need_detail_ids, more_detail_checks_pending) = if !lens.permission || !lens.preference
        {
            let lens_step = self.apply_lens(lens);
            clear_os_ids.extend(lens_step.clear_os_ids);
            dirty |= lens_step.dirty;
            (Vec::new(), false)
        } else {
            let mut candidates: Vec<(u64, String)> = self
                .entries
                .iter()
                .filter(|(id, entry)| {
                    entry.outstanding
                        && !page_ids.contains(id.as_str())
                        && entry.revision.is_none_or(|r| r < page.revision)
                })
                .map(|(id, entry)| (entry.revision.unwrap_or(0), id.clone()))
                .collect();
            candidates.sort();
            let total_candidates = candidates.len();
            let need: Vec<String> = candidates
                .into_iter()
                .take(max_detail_checks)
                .map(|(_, id)| id)
                .collect();
            let more = total_candidates > need.len();
            (need, more)
        };

        let advance_cursor = if need_detail_ids.is_empty() && !more_detail_checks_pending {
            if page.revision > self.feed_revision {
                self.feed_revision = page.revision;
                dirty = true;
            }
            None
        } else if !more_detail_checks_pending && page.revision > self.feed_revision {
            Some(page.revision)
        } else {
            None
        };

        if dirty {
            self.enforce_cap();
        }

        SnapshotStep {
            clear_os_ids,
            need_detail_ids,
            more_detail_checks_pending,
            advance_cursor,
            dirty,
        }
    }

    /// Applies one `GET /api/notifications/changes` batch.
    ///
    /// Applies `Cancel` rows immediately, collects deduplicated `Upsert` rows
    /// needing `GET /api/notifications/{id}`, and holds `feed_revision` back
    /// whenever `fetch_detail_ids` is non-empty.
    pub fn apply_changes(&mut self, batch: &ChangesBatch, lens: &Lens) -> ChangesStep {
        if batch.generation.is_empty() {
            return ChangesStep {
                need_resnapshot: false,
                clear_os_ids: Vec::new(),
                fetch_detail_ids: Vec::new(),
                fetch_details: Vec::new(),
                advance_cursor: None,
                dirty: false,
            };
        }

        if self.generation.is_empty() {
            return ChangesStep {
                need_resnapshot: true,
                clear_os_ids: Vec::new(),
                fetch_detail_ids: Vec::new(),
                fetch_details: Vec::new(),
                advance_cursor: None,
                dirty: false,
            };
        }

        if self.generation != batch.generation {
            let clear_os_ids = self.collect_outstanding_os_ids();
            self.entries.clear();
            self.generation.clear();
            self.feed_revision = 0;
            return ChangesStep {
                need_resnapshot: true,
                clear_os_ids,
                fetch_detail_ids: Vec::new(),
                fetch_details: Vec::new(),
                advance_cursor: None,
                dirty: true,
            };
        }

        if batch.reset {
            let mut dirty = false;
            if batch.revision < self.feed_revision {
                self.feed_revision = 0;
                dirty = true;
            }
            for entry in self.entries.values_mut() {
                if entry.revision.is_some_and(|r| r > batch.revision) {
                    entry.revision = None;
                    dirty = true;
                }
            }
            return ChangesStep {
                need_resnapshot: true,
                clear_os_ids: Vec::new(),
                fetch_detail_ids: Vec::new(),
                fetch_details: Vec::new(),
                advance_cursor: None,
                dirty,
            };
        }

        let mut clear_os_ids = Vec::new();
        let mut dirty = false;

        if !lens.permission || !lens.preference {
            let lens_step = self.apply_lens(lens);
            clear_os_ids.extend(lens_step.clear_os_ids);
            dirty |= lens_step.dirty;
        }

        let mut fetch_details: Vec<ChangeFetch> = Vec::new();
        for item in &batch.items {
            if !valid_notice_id(&item.id) {
                continue;
            }
            match item.op {
                ChangeOp::Cancel => {
                    fetch_details.retain(|pending| pending.id != item.id);
                    let existing = self.entries.get(&item.id).cloned();
                    let revision = compare_revision(
                        existing.as_ref().and_then(|e| e.revision),
                        Some(item.revision),
                    );
                    let decision = decide(Fact {
                        scope_changed: false,
                        same_scope: true,
                        revision,
                        arrival: Arrival::Live,
                        disposition: Some(Disposition::Withdrawn),
                        alert: false,
                        read: existing.as_ref().is_some_and(|e| e.seen_read),
                        explicit_unread: false,
                        settled: existing.as_ref().is_some_and(|e| e.settled),
                        outstanding: existing.as_ref().is_some_and(|e| e.outstanding),
                        permission: lens.permission,
                        preference: lens.preference,
                        foreground: false,
                    });
                    let (cleared, mutated) =
                        self.commit_non_post(&item.id, decision, Some(item.revision), false);
                    if let Some(os_id) = cleared {
                        clear_os_ids.push(os_id);
                    }
                    dirty |= mutated;
                }
                ChangeOp::Upsert => {
                    let existing = self.entries.get(&item.id);
                    let revision =
                        compare_revision(existing.and_then(|e| e.revision), Some(item.revision));
                    if revision == Revision::Older {
                        continue;
                    }
                    if revision == Revision::Same
                        && existing.is_some_and(|e| e.settled && !e.outstanding)
                    {
                        continue;
                    }
                    fetch_details.retain(|pending| pending.id != item.id);
                    fetch_details.push(ChangeFetch {
                        id: item.id.clone(),
                        revision: item.revision,
                        alert: item.alert,
                    });
                }
            }
        }

        let fetch_detail_ids: Vec<String> = fetch_details.iter().map(|f| f.id.clone()).collect();
        let advance_cursor = if fetch_detail_ids.is_empty() {
            if batch.revision > self.feed_revision {
                self.feed_revision = batch.revision;
                dirty = true;
            }
            None
        } else if batch.revision > self.feed_revision {
            Some(batch.revision)
        } else {
            None
        };

        if dirty {
            self.enforce_cap();
        }

        ChangesStep {
            need_resnapshot: false,
            clear_os_ids,
            fetch_detail_ids,
            fetch_details,
            advance_cursor,
            dirty,
        }
    }

    /// Applies one fetched `GET /api/notifications/{id}` detail document.
    ///
    /// When `should_post == true` (`Effect::Local` or `Effect::Sealed`), book
    /// state is NOT yet mutated (`dirty == false`) until
    /// [`NoticeBook::mark_posted`] confirms OS notification delivery.
    pub fn apply_detail(
        &mut self,
        detail: &NoticeDetail,
        arrival: Arrival,
        change_alert: bool,
        change_revision: u64,
        lens: &Lens,
    ) -> ItemStep {
        if !valid_notice_id(&detail.id) {
            return ItemStep::ignored();
        }
        let same_scope = !self.generation.is_empty() && detail.generation == self.generation;
        let existing = self.entries.get(&detail.id).cloned();
        let revision = if arrival == Arrival::Sealed {
            Revision::Absent
        } else {
            compare_revision(
                existing.as_ref().and_then(|e| e.revision),
                Some(change_revision),
            )
        };
        let explicit_unread = existing.as_ref().is_some_and(|e| e.seen_read)
            && !detail.read
            && !is_closed(detail.state);
        let alert = change_alert && detail.alert.unwrap_or(true);
        let decision = decide(Fact {
            scope_changed: false,
            same_scope,
            revision,
            arrival,
            disposition: Some(detail.state),
            alert,
            read: detail.read,
            explicit_unread,
            settled: existing.as_ref().is_some_and(|e| e.settled),
            outstanding: existing.as_ref().is_some_and(|e| e.outstanding),
            permission: lens.permission,
            preference: lens.preference,
            foreground: lens.is_foreground_for(&detail.id),
        });

        let empty_text = detail.title.trim().is_empty() && detail.body.trim().is_empty();
        if matches!(
            decision.effect,
            Effect::Local | Effect::Inline | Effect::Sealed
        ) && empty_text
        {
            let suppressed = Decision {
                effect: Effect::Ignore,
                accept: decision.accept,
                remember: false,
            };
            let (_, dirty) =
                self.commit_non_post(&detail.id, suppressed, Some(change_revision), detail.read);
            if dirty {
                self.enforce_cap();
            }
            return ItemStep {
                effect: Effect::Ignore,
                clear_os_id: None,
                should_post: false,
                dirty,
            };
        }

        if matches!(decision.effect, Effect::Local | Effect::Sealed) {
            return ItemStep {
                effect: decision.effect,
                clear_os_id: None,
                should_post: true,
                dirty: false,
            };
        }

        let (clear_os_id, dirty) =
            self.commit_non_post(&detail.id, decision, Some(change_revision), detail.read);
        if dirty {
            self.enforce_cap();
        }
        ItemStep {
            effect: decision.effect,
            clear_os_id,
            should_post: false,
            dirty,
        }
    }

    /// Applies a confirmed HTTP `404` on `GET /api/notifications/{id}` within
    /// `expected_generation`, clearing any outstanding alert and settling the id.
    pub fn apply_missing(
        &mut self,
        id: &str,
        expected_generation: &str,
        revision: u64,
        lens: &Lens,
    ) -> ItemStep {
        if !valid_notice_id(id)
            || self.generation.is_empty()
            || self.generation != expected_generation
        {
            return ItemStep::ignored();
        }
        let existing = self.entries.get(id).cloned();
        let effective_rev = existing
            .as_ref()
            .and_then(|e| e.revision)
            .map_or(revision, |stored| revision.max(stored));
        let rev_cmp = compare_revision(
            existing.as_ref().and_then(|e| e.revision),
            Some(effective_rev),
        );
        let decision = decide(Fact {
            scope_changed: false,
            same_scope: true,
            revision: rev_cmp,
            arrival: Arrival::CatchUp,
            disposition: Some(Disposition::Withdrawn),
            alert: false,
            read: false,
            explicit_unread: false,
            settled: existing.as_ref().is_some_and(|e| e.settled),
            outstanding: existing.as_ref().is_some_and(|e| e.outstanding),
            permission: lens.permission,
            preference: lens.preference,
            foreground: false,
        });
        let (clear_os_id, dirty) = self.commit_non_post(id, decision, Some(effective_rev), false);
        if dirty {
            self.enforce_cap();
        }
        ItemStep {
            effect: decision.effect,
            clear_os_id,
            should_post: false,
            dirty,
        }
    }

    /// Applies one disconnected sealed push fallback (`Arrival::Sealed`,
    /// `Revision::Absent`).
    ///
    /// Works even before the first snapshot names `generation`. When
    /// `should_post == true` (`Effect::Sealed`), book state is deferred until
    /// [`NoticeBook::mark_posted`] confirms OS delivery.
    pub fn apply_sealed(&mut self, id: &str, lens: &Lens) -> ItemStep {
        if !valid_notice_id(id) {
            return ItemStep::ignored();
        }
        let existing = self.entries.get(id).cloned();
        let decision = decide(Fact {
            scope_changed: false,
            same_scope: true,
            revision: Revision::Absent,
            arrival: Arrival::Sealed,
            disposition: None,
            alert: false,
            read: existing.as_ref().is_some_and(|e| e.seen_read),
            explicit_unread: false,
            settled: existing.as_ref().is_some_and(|e| e.settled),
            outstanding: existing.as_ref().is_some_and(|e| e.outstanding),
            permission: lens.permission,
            preference: lens.preference,
            foreground: lens.is_foreground_for(id),
        });
        if decision.effect == Effect::Sealed {
            return ItemStep {
                effect: Effect::Sealed,
                clear_os_id: None,
                should_post: true,
                dirty: false,
            };
        }
        let (clear_os_id, dirty) = self.commit_non_post(id, decision, None, false);
        if dirty {
            self.enforce_cap();
        }
        ItemStep {
            effect: decision.effect,
            clear_os_id,
            should_post: false,
            dirty,
        }
    }

    /// Records a successfully posted OS notification for `id`.
    ///
    /// Pass `Some(change_revision)` after `Effect::Local` or `None` after
    /// `Effect::Sealed` / local test alerts. Returns `false` when already
    /// identical.
    pub fn mark_posted(&mut self, id: &str, os_id: &str, revision: Option<u64>) -> bool {
        if !valid_notice_id(id) || os_id.is_empty() {
            return false;
        }
        let seq = self.next_touched_seq();
        let before = self.entries.get(id).cloned();
        let mut next = before.clone().unwrap_or_else(|| BookEntry::blank(seq));
        next.settled = true;
        next.outstanding = true;
        next.os_id = Some(os_id.to_owned());
        if let Some(rev) = revision {
            next.revision = Some(next.revision.map_or(rev, |old| old.max(rev)));
        }
        if before.as_ref().is_some_and(|prev| prev.semantic_eq(&next)) {
            return false;
        }
        next.touched_seq = seq;
        self.entries.insert(id.to_owned(), next);
        self.enforce_cap();
        true
    }

    /// Reconciles stored `outstanding` handles against the OS's currently
    /// delivered notification identifiers.
    ///
    /// Any outstanding entry whose `os_id` is absent from `active_os_ids` has
    /// `outstanding` and `os_id` cleared while keeping `settled`, `revision`,
    /// and `seen_read` intact.
    pub fn reconcile_active_os_ids(&mut self, active_os_ids: &[String]) -> bool {
        let active: BTreeSet<&str> = active_os_ids.iter().map(String::as_str).collect();
        let dismissed: Vec<String> = self
            .entries
            .iter()
            .filter(|(_, entry)| {
                entry.outstanding
                    && entry
                        .os_id
                        .as_deref()
                        .is_none_or(|os_id| !active.contains(os_id))
            })
            .map(|(id, _)| id.clone())
            .collect();
        if dismissed.is_empty() {
            return false;
        }
        for id in dismissed {
            let seq = self.next_touched_seq();
            if let Some(entry) = self.entries.get_mut(&id) {
                entry.outstanding = false;
                entry.os_id = None;
                entry.touched_seq = seq;
            }
        }
        self.enforce_cap();
        true
    }

    /// Monotonically advances `feed_revision` after pending detail fetches
    /// complete. Returns `true` when `feed_revision` increased.
    pub fn advance_cursor(&mut self, revision: u64) -> bool {
        if revision > self.feed_revision {
            self.feed_revision = revision;
            true
        } else {
            false
        }
    }

    fn next_touched_seq(&self) -> u64 {
        self.entries
            .values()
            .map(|entry| entry.touched_seq)
            .max()
            .unwrap_or(0)
            .saturating_add(1)
    }

    fn collect_outstanding_os_ids(&self) -> Vec<String> {
        self.entries
            .values()
            .filter(|entry| entry.outstanding)
            .filter_map(|entry| entry.os_id.clone())
            .collect()
    }

    fn commit_non_post(
        &mut self,
        id: &str,
        decision: Decision,
        incoming_revision: Option<u64>,
        item_read: bool,
    ) -> (Option<String>, bool) {
        if decision.effect == Effect::Reset {
            return (None, false);
        }
        if decision.effect == Effect::Ignore && !decision.accept && !decision.remember {
            return (None, false);
        }
        let seq = self.next_touched_seq();
        let before = self.entries.get(id).cloned();
        let mut next = before.clone().unwrap_or_else(|| BookEntry::blank(seq));
        let mut cleared_os_id = None;

        if decision.effect == Effect::Clear {
            cleared_os_id = next.os_id.take();
            next.outstanding = false;
        }
        if decision.accept
            && let Some(rev) = incoming_revision
        {
            next.revision = Some(rev);
        }
        if decision.remember {
            next.settled = true;
        }
        if item_read && (decision.accept || decision.remember) {
            next.seen_read = true;
        }

        if before.as_ref().is_some_and(|prev| prev.semantic_eq(&next)) {
            return (cleared_os_id, false);
        }
        next.touched_seq = seq;
        self.entries.insert(id.to_owned(), next);
        (cleared_os_id, true)
    }

    fn enforce_cap(&mut self) {
        while self.entries.len() > MAX_ENTRIES {
            let victim = self
                .entries
                .iter()
                .filter(|(_, entry)| entry.settled && !entry.outstanding)
                .min_by(|(id_a, a), (id_b, b)| {
                    (a.touched_seq, id_a.as_str()).cmp(&(b.touched_seq, id_b.as_str()))
                })
                .or_else(|| {
                    self.entries
                        .iter()
                        .filter(|(_, entry)| !entry.outstanding)
                        .min_by(|(id_a, a), (id_b, b)| {
                            (a.touched_seq, id_a.as_str()).cmp(&(b.touched_seq, id_b.as_str()))
                        })
                })
                .map(|(id, _)| id.clone());
            let Some(victim) = victim else {
                break;
            };
            self.entries.remove(&victim);
        }
    }
}

impl ItemStep {
    fn ignored() -> Self {
        Self {
            effect: Effect::Ignore,
            clear_os_id: None,
            should_post: false,
            dirty: false,
        }
    }
}

fn is_closed(state: Disposition) -> bool {
    matches!(state, Disposition::Resolved | Disposition::Withdrawn)
}

fn compare_revision(stored: Option<u64>, incoming: Option<u64>) -> Revision {
    let Some(incoming) = incoming else {
        return Revision::Absent;
    };
    match stored {
        None => Revision::Newer,
        Some(stored) if incoming > stored => Revision::Newer,
        Some(stored) if incoming == stored => Revision::Same,
        Some(_) => Revision::Older,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::{ChangeItem, CollectionItem};

    fn hex_id(n: usize) -> String {
        format!("{n:032x}")
    }

    fn active_lens() -> Lens {
        Lens {
            permission: true,
            preference: true,
            foreground_notice_id: None,
            history_visible: false,
        }
    }

    fn sample_detail(id: &str, generation: &str, state: Disposition, read: bool) -> NoticeDetail {
        NoticeDetail {
            generation: generation.to_owned(),
            collection_revision: Some(10),
            unread_total: Some(1),
            id: id.to_owned(),
            kind: "access".to_owned(),
            title: "Title".to_owned(),
            body: "Body".to_owned(),
            created_at: "2026-12-14T10:00:00Z".to_owned(),
            target: None,
            state,
            read,
            viewed_at: None,
            alert: None,
            content_revision: Some(1),
            attention_revision: Some(0),
        }
    }

    fn empty_page(generation: &str, revision: u64) -> CollectionPage {
        CollectionPage {
            generation: generation.to_owned(),
            revision,
            unread_total: 0,
            cursor: None,
            items: Vec::new(),
        }
    }

    #[test]
    fn strict_codec_and_bounded_eviction_across_reload() {
        let mut book = NoticeBook::new();
        assert_eq!(book.version, BOOK_VERSION);
        book.apply_pairing_change("scope-a");
        for i in 1..=MAX_ENTRIES {
            let id = hex_id(i);
            assert!(book.mark_posted(&id, &format!("os-{i}"), Some(i as u64)));
        }
        assert!(book.reconcile_active_os_ids(&[]));
        let bytes = book.to_json_bytes().expect("encode");
        let mut reloaded = NoticeBook::from_json_bytes(&bytes).expect("decode");
        assert_eq!(reloaded.entries.len(), MAX_ENTRIES);

        // Next insert after reload must derive touched_seq > 256 and evict oldest (id 1).
        let newest = hex_id(MAX_ENTRIES + 1);
        assert!(reloaded.mark_posted(&newest, "os-new", Some(999)));
        assert_eq!(reloaded.entries.len(), MAX_ENTRIES);
        assert!(!reloaded.entries.contains_key(&hex_id(1)));
        assert!(
            reloaded.entries[&newest].touched_seq
                > reloaded.entries[&hex_id(MAX_ENTRIES)].touched_seq
        );

        // 257 all-outstanding entries must terminate without evicting any outstanding row.
        let mut all_out = NoticeBook::new();
        for i in 1..=(MAX_ENTRIES + 1) {
            assert!(all_out.mark_posted(&hex_id(i), &format!("live-{i}"), Some(1)));
        }
        assert_eq!(all_out.entries.len(), MAX_ENTRIES + 1);
        assert!(all_out.reconcile_active_os_ids(&[]));
        assert_eq!(all_out.entries.len(), MAX_ENTRIES);

        // Corrupt JSON rejections.
        assert!(NoticeBook::from_json_bytes(br#"{"version":2,"pairing_scope":"","generation":"","feed_revision":0,"entries":{}}"#).is_err());
        assert!(NoticeBook::from_json_bytes(br#"{"version":1,"pairing_scope":"","generation":"","feed_revision":0,"extra":1,"entries":{}}"#).is_err());
        assert!(NoticeBook::from_json_bytes(br#"{"version":1,"pairing_scope":"","generation":"","feed_revision":0,"entries":{"not-hex":{"settled":true,"outstanding":false,"revision":null,"os_id":null,"seen_read":false,"touched_seq":1}}}"#).is_err());
        assert!(NoticeBook::from_json_bytes(format!(r#"{{"version":1,"pairing_scope":"","generation":"","feed_revision":0,"entries":{{"{}":{{"settled":true,"outstanding":true,"revision":null,"os_id":"","seen_read":false,"touched_seq":1}}}}}}"#, hex_id(1)).as_bytes()).is_err());
        assert!(NoticeBook::from_json_bytes(format!(r#"{{"version":1,"pairing_scope":"","generation":"","feed_revision":0,"entries":{{"{}":{{"settled":true,"outstanding":true,"revision":null,"os_id":null,"seen_read":false,"touched_seq":1}}}}}}"#, hex_id(1)).as_bytes()).is_err());
    }

    #[test]
    fn pairing_unpair_offline_lens_and_noop_dirty_flags() {
        let mut book = NoticeBook::new();
        assert!(!book.apply_pairing_change("").dirty);
        assert!(book.apply_pairing_change("pair-1").dirty);
        assert!(!book.apply_pairing_change("pair-1").dirty);

        // Initial empty-journal generation adoption at rev 0 must mark dirty once.
        let snap = book.apply_snapshot(&empty_page("gen-1", 0), &active_lens(), 8);
        assert!(snap.dirty);
        assert!(
            !book
                .apply_snapshot(&empty_page("gen-1", 0), &active_lens(), 8)
                .dirty
        );

        assert!(book.mark_posted(&hex_id(1), "os-1", Some(1)));
        assert!(!book.mark_posted(&hex_id(1), "os-1", Some(1)));

        // Offline consent withdrawal clears outstanding banners while keeping settled.
        let off = Lens {
            preference: false,
            ..active_lens()
        };
        let lens_step = book.apply_lens(&off);
        assert!(lens_step.dirty);
        assert_eq!(lens_step.clear_os_ids, vec!["os-1"]);
        assert!(book.entries[&hex_id(1)].settled);
        assert!(!book.entries[&hex_id(1)].outstanding);
        assert!(!book.apply_lens(&off).dirty);

        // Unpair clears remaining scope and outstanding banners.
        assert!(book.mark_posted(&hex_id(2), "os-2", Some(2)));
        let unpair = book.apply_pairing_change("");
        assert!(unpair.dirty);
        assert_eq!(unpair.clear_os_ids, vec!["os-2"]);
        assert!(book.entries.is_empty() && book.generation.is_empty());
    }

    #[test]
    fn multipass_offpage_snapshot_converges_and_ahead_cursor_resets() {
        let mut book = NoticeBook::new();
        book.apply_snapshot(&empty_page("gen-1", 10), &active_lens(), 4);
        for i in 1..=5 {
            assert!(book.mark_posted(&hex_id(i), &format!("os-{i}"), Some(10)));
        }

        // max_detail_checks == 0 holds cursor without returning IDs.
        let zero = book.apply_snapshot(&empty_page("gen-1", 100), &active_lens(), 0);
        assert!(zero.need_detail_ids.is_empty() && zero.more_detail_checks_pending);
        assert_eq!(zero.advance_cursor, None);
        assert_eq!(book.feed_revision, 10);

        // Passes 1..3 check disjoint batches of 2, 2, 1 unread entries without livelock.
        let p1 = book.apply_snapshot(&empty_page("gen-1", 100), &active_lens(), 2);
        assert_eq!(p1.need_detail_ids, vec![hex_id(1), hex_id(2)]);
        assert!(p1.more_detail_checks_pending && p1.advance_cursor.is_none());
        assert_eq!(book.feed_revision, 10);
        for id in &p1.need_detail_ids {
            let d = sample_detail(id, "gen-1", Disposition::Event, false);
            assert!(
                book.apply_detail(&d, Arrival::CatchUp, false, 100, &active_lens())
                    .dirty
            );
        }

        let p2 = book.apply_snapshot(&empty_page("gen-1", 100), &active_lens(), 2);
        assert_eq!(p2.need_detail_ids, vec![hex_id(3), hex_id(4)]);
        assert!(p2.more_detail_checks_pending && p2.advance_cursor.is_none());
        for id in &p2.need_detail_ids {
            let d = sample_detail(id, "gen-1", Disposition::Event, false);
            book.apply_detail(&d, Arrival::CatchUp, false, 100, &active_lens());
        }

        let p3 = book.apply_snapshot(&empty_page("gen-1", 100), &active_lens(), 2);
        assert_eq!(p3.need_detail_ids, vec![hex_id(5)]);
        assert!(!p3.more_detail_checks_pending);
        assert_eq!(p3.advance_cursor, Some(100));
        assert_eq!(book.feed_revision, 10);
        book.apply_detail(
            &sample_detail(&hex_id(5), "gen-1", Disposition::Event, false),
            Arrival::CatchUp,
            false,
            100,
            &active_lens(),
        );

        let p4 = book.apply_snapshot(&empty_page("gen-1", 100), &active_lens(), 2);
        assert!(p4.need_detail_ids.is_empty() && !p4.more_detail_checks_pending);
        assert_eq!(book.feed_revision, 100);

        // Same-generation ahead-cursor reset (100 -> 20) keeps outstanding entries and converges to 20.
        let reset = book.apply_changes(
            &ChangesBatch {
                generation: "gen-1".into(),
                revision: 20,
                unread_total: 5,
                reset: true,
                sealed_notice_links: false,
                items: Vec::new(),
            },
            &active_lens(),
        );
        assert!(reset.need_resnapshot && reset.dirty && reset.clear_os_ids.is_empty());
        assert_eq!(book.feed_revision, 0);
        let page20 = CollectionPage {
            generation: "gen-1".into(),
            revision: 20,
            unread_total: 4,
            cursor: None,
            items: (1..=5)
                .map(|i| CollectionItem {
                    id: hex_id(i),
                    kind: String::new(),
                    title: String::new(),
                    body: String::new(),
                    created_at: String::new(),
                    target: None,
                    state: Disposition::Event,
                    read: i == 1,
                    viewed_at: None,
                    alert: false,
                    feed_revision: 20,
                    content_revision: Some(1),
                    attention_revision: Some(0),
                })
                .collect(),
        };
        let post_reset = book.apply_snapshot(&page20, &active_lens(), 5);
        assert!(post_reset.need_detail_ids.is_empty());
        assert_eq!(post_reset.clear_os_ids, vec!["os-1"]);
        assert_eq!(book.feed_revision, 20);
        for i in 1..=5 {
            assert_eq!(book.entries[&hex_id(i)].revision, Some(20));
        }

        // Gap reset when an entry's revision exceeds batch.revision even though feed_revision <= batch.revision.
        let held_id = hex_id(2);
        book.feed_revision = 10;
        book.entries.get_mut(&held_id).unwrap().revision = Some(50);
        let gap_reset = book.apply_changes(
            &ChangesBatch {
                generation: "gen-1".into(),
                revision: 20,
                unread_total: 4,
                reset: true,
                sealed_notice_links: false,
                items: Vec::new(),
            },
            &active_lens(),
        );
        assert!(gap_reset.need_resnapshot && gap_reset.dirty);
        assert_eq!(book.feed_revision, 10);
        assert_eq!(book.entries[&held_id].revision, None);

        // Generation change drops previous scope and clears all remaining outstanding banners.
        let gen_change = book.apply_changes(
            &ChangesBatch {
                generation: "gen-2".into(),
                revision: 1,
                unread_total: 0,
                reset: true,
                sealed_notice_links: false,
                items: Vec::new(),
            },
            &active_lens(),
        );
        assert!(gen_change.need_resnapshot && gen_change.dirty);
        assert_eq!(gen_change.clear_os_ids.len(), 4);
        assert!(book.entries.is_empty());
    }

    #[test]
    fn changes_detail_retry_empty_text_explicit_unread_missing_and_sealed() {
        let mut book = NoticeBook::new();
        let a = hex_id(1);
        let b = hex_id(2);
        let c = hex_id(3);

        // Pre-snapshot sealed fallback defers commit until mark_posted; invalid id is ignored.
        assert!(!book.apply_sealed("bad-id", &active_lens()).dirty);
        assert!(
            !book
                .apply_sealed(
                    "bad-id",
                    &Lens {
                        history_visible: true,
                        ..active_lens()
                    }
                )
                .dirty
        );
        let s1 = book.apply_sealed(&c, &active_lens());
        assert_eq!(s1.effect, Effect::Sealed);
        assert!(s1.should_post && !s1.dirty);
        // Transient OS post failure: retry still asks to post.
        assert!(book.apply_sealed(&c, &active_lens()).should_post);
        assert!(book.mark_posted(&c, "os-c", None));
        assert_eq!(book.apply_sealed(&c, &active_lens()).effect, Effect::Ignore);

        // First snapshot adopts generation while keeping pre-snapshot sealed entry.
        let snap = book.apply_snapshot(&empty_page("gen-1", 5), &active_lens(), 4);
        assert_eq!(snap.need_detail_ids, vec![c.clone()]);
        // Wrong generation 404 is ignored; matching generation 404 clears & settles (both None and rev < stored).
        assert!(!book.apply_missing(&c, "other-gen", 5, &active_lens()).dirty);
        assert!(!book.apply_missing("bad", "gen-1", 5, &active_lens()).dirty);
        let miss = book.apply_missing(&c, "gen-1", 5, &active_lens());
        assert_eq!(miss.effect, Effect::Clear);
        assert_eq!(miss.clear_os_id.as_deref(), Some("os-c"));
        assert!(miss.dirty && book.entries[&c].settled);
        let older_missing_id = hex_id(4);
        assert!(book.mark_posted(&older_missing_id, "os-older", Some(10)));
        let miss_older = book.apply_missing(&older_missing_id, "gen-1", 5, &active_lens());
        assert_eq!(miss_older.effect, Effect::Clear);
        assert_eq!(miss_older.clear_os_id.as_deref(), Some("os-older"));
        assert!(miss_older.dirty && book.entries[&older_missing_id].settled);
        assert_eq!(book.entries[&older_missing_id].revision, Some(10));
        assert!(book.advance_cursor(5));

        // apply_detail with Arrival::Sealed defers post until mark_posted and suppresses empty text.
        let sealed_id = hex_id(5);
        let mut empty_sealed = sample_detail(&sealed_id, "gen-1", Disposition::Event, false);
        empty_sealed.title = " ".into();
        empty_sealed.body = String::new();
        let es = book.apply_detail(&empty_sealed, Arrival::Sealed, false, 6, &active_lens());
        assert_eq!(es.effect, Effect::Ignore);
        assert!(!es.should_post && !es.dirty);
        let sealed_detail = sample_detail(&sealed_id, "gen-1", Disposition::Event, false);
        let sd = book.apply_detail(&sealed_detail, Arrival::Sealed, false, 6, &active_lens());
        assert_eq!(sd.effect, Effect::Sealed);
        assert!(sd.should_post && !sd.dirty);
        assert!(
            book.apply_detail(&sealed_detail, Arrival::Sealed, false, 6, &active_lens())
                .should_post
        );
        assert!(book.mark_posted(&sealed_id, "os-sealed", None));
        assert_eq!(
            book.apply_detail(&sealed_detail, Arrival::Sealed, false, 6, &active_lens())
                .effect,
            Effect::Ignore
        );
        assert!(book.reconcile_active_os_ids(&[]));

        // [Upsert(A), Cancel(A)] prunes A; [Cancel(B), Upsert(B)] queues B; idle poll is not dirty.
        assert!(
            !book
                .apply_changes(
                    &ChangesBatch {
                        generation: "gen-1".into(),
                        revision: 5,
                        unread_total: 0,
                        reset: false,
                        sealed_notice_links: false,
                        items: vec![]
                    },
                    &active_lens()
                )
                .dirty
        );
        let d = hex_id(13);
        let batch = ChangesBatch {
            generation: "gen-1".into(),
            revision: 8,
            unread_total: 1,
            reset: false,
            sealed_notice_links: false,
            items: vec![
                ChangeItem {
                    id: "bad".into(),
                    revision: 6,
                    op: ChangeOp::Upsert,
                    alert: true,
                },
                ChangeItem {
                    id: a.clone(),
                    revision: 6,
                    op: ChangeOp::Upsert,
                    alert: true,
                },
                ChangeItem {
                    id: a.clone(),
                    revision: 7,
                    op: ChangeOp::Cancel,
                    alert: false,
                },
                ChangeItem {
                    id: b.clone(),
                    revision: 7,
                    op: ChangeOp::Cancel,
                    alert: false,
                },
                ChangeItem {
                    id: b.clone(),
                    revision: 8,
                    op: ChangeOp::Upsert,
                    alert: true,
                },
                ChangeItem {
                    id: d.clone(),
                    revision: 8,
                    op: ChangeOp::Upsert,
                    alert: true,
                },
            ],
        };
        let step = book.apply_changes(&batch, &active_lens());
        assert_eq!(step.fetch_detail_ids, vec![b.clone(), d.clone()]);
        assert_eq!(
            step.fetch_details,
            vec![
                ChangeFetch {
                    id: b.clone(),
                    revision: 8,
                    alert: true,
                },
                ChangeFetch {
                    id: d.clone(),
                    revision: 8,
                    alert: true,
                },
            ]
        );
        assert_eq!(step.advance_cursor, Some(8));
        assert_eq!(book.feed_revision, 5);
        // `b` was settled by Cancel@7, so Upsert@8 detail updates rev without alerting.
        let d_b = sample_detail(&b, "gen-1", Disposition::Event, false);
        let settled_b = book.apply_detail(&d_b, Arrival::Live, true, 8, &active_lens());
        assert_eq!(settled_b.effect, Effect::Ignore);
        assert!(!settled_b.should_post && settled_b.dirty);

        // Fresh live detail with empty title+body accepts rev without settling; replay ignores, newer text alerts.
        let mut empty_d = sample_detail(&d, "gen-1", Disposition::Event, false);
        empty_d.title = "   ".into();
        empty_d.body = String::new();
        let e1 = book.apply_detail(&empty_d, Arrival::Live, true, 8, &active_lens());
        assert_eq!(e1.effect, Effect::Ignore);
        assert!(!e1.should_post && e1.dirty);
        assert!(
            !book
                .apply_detail(&empty_d, Arrival::Live, true, 8, &active_lens())
                .dirty
        );
        // Live non-empty detail at newer rev 9 defers commit until mark_posted.
        let detail_d = sample_detail(&d, "gen-1", Disposition::Event, false);
        let live = book.apply_detail(&detail_d, Arrival::Live, true, 9, &active_lens());
        assert_eq!(live.effect, Effect::Local);
        assert!(live.should_post && !live.dirty);
        assert!(
            book.apply_detail(&detail_d, Arrival::Live, true, 9, &active_lens())
                .should_post
        );
        assert!(book.mark_posted(&d, "os-d", Some(9)));
        assert_eq!(
            book.apply_detail(&detail_d, Arrival::Live, true, 9, &active_lens())
                .effect,
            Effect::Ignore
        );

        // Wrong-generation & Revision::Older detail with read: true must not corrupt seen_read or insert.
        let stale = sample_detail(&d, "gen-1", Disposition::Event, true);
        assert!(
            !book
                .apply_detail(&stale, Arrival::Live, false, 8, &active_lens())
                .dirty
        );
        assert!(!book.entries[&d].seen_read);
        let wrong_gen = sample_detail(&hex_id(99), "other", Disposition::Event, true);
        assert!(
            !book
                .apply_detail(&wrong_gen, Arrival::Live, false, 10, &active_lens())
                .dirty
        );
        assert!(!book.entries.contains_key(&hex_id(99)));

        // Explicit unread preserves outstanding banner without re-alerting.
        book.entries.get_mut(&d).unwrap().seen_read = true;
        let unread_step = book.apply_detail(&detail_d, Arrival::Live, true, 10, &active_lens());
        assert_eq!(unread_step.effect, Effect::Ignore);
        assert!(book.entries[&d].outstanding);

        // apply_changes with permission/preference off clears outstanding banners.
        let off_step = book.apply_changes(
            &ChangesBatch {
                generation: "gen-1".into(),
                revision: 11,
                unread_total: 1,
                reset: false,
                sealed_notice_links: false,
                items: vec![],
            },
            &Lens {
                permission: false,
                ..active_lens()
            },
        );
        assert_eq!(off_step.clear_os_ids, vec!["os-d"]);
        assert_eq!(book.feed_revision, 11);
        assert!(NoticeBook::from_json_bytes(&book.to_json_bytes().unwrap()).is_ok());
    }
}
