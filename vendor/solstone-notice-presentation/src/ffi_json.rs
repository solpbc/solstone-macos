// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! Tagged JSON dispatcher for non-Rust clients (macOS, iOS, Android).
//!
//! [`dispatch_json`] is pure safe Rust (`#![forbid(unsafe_code)]`), never
//! panics, and always returns valid UTF-8 JSON wrapped in one of two envelopes:
//!
//! - Success: `{"ok": true, "result": <value>}`
//! - Error: `{"ok": false, "error": "<message>"}`
//!
//! All enum variants in JSON responses use flat `"kind": "<snake_case>"` tags
//! (and `snake_case` scalar enum strings matching `vectors/presentation.tsv`),
//! so Swift `Decodable` and Kotlin JSON decoders read every variant uniformly.
//! Request and `book_step` command envelopes reject unknown fields
//! (`deny_unknown_fields`) so misspelled or wrong-cased keys fail fast instead
//! of silently falling back to defaults.
//!
//! # HTTP Body Encoding
//!
//! Operations that inspect HTTP response bodies (`list_probe`, `ready_probe`,
//! `device_post`, `parse_collection`, `parse_changes`, `parse_detail`) accept
//! UTF-8 JSON/HTML strings (`body: string | null`). If a client caps a response
//! read (for example at 64 KiB) and truncates mid-UTF-8 sequence so UTF-8
//! decoding fails, pass `"body": null, "body_truncated": true`: status-line
//! outcomes (`404`/`501`/`423`/`401`/`403`) still classify from `status`, and
//! truncated `200` responses classify as `{"kind": "retry"}`.
//!
//! # Operations (`"op"`)
//!
//! 1. **`"decide"`**
//!    - Request: `{"op": "decide", "fact": { ...Fact... }}`
//!    - Result: `{"effect": "ignore"|"reset"|"clear"|"inline"|"local"|"sealed", "accept": bool, "remember": bool}`
//!
//! 2. **`"list_probe"`**
//!    - Request: `{"op": "list_probe", "status": u16|null, "body": string|null, "body_truncated": bool?}`
//!    - Result: `{"kind": "needs_ready", "generation": string, "revision": u64, "unread_total": u64}`
//!      | `{"kind": "older"|"locked"|"denied"|"retry"}`
//!
//! 3. **`"ready_probe"`**
//!    - Request: `{"op": "ready_probe", "list_meta": {"generation": string, "revision": u64, "unread_total": u64}, "status": u16|null, "body": string|null, "body_truncated": bool?}`
//!      (Note: `list_meta` accepts the raw `needs_ready` result object from `list_probe` directly.)
//!    - Result: `{"kind": "ready", "generation": string, "revision": u64, "unread_total": u64}`
//!      | `{"kind": "api_only"|"locked"|"denied"|"retry"}`
//!
//! 4. **`"parse_collection"`**
//!    - Request: `{"op": "parse_collection", "body": string}`
//!    - Result: `CollectionPage` (`{generation, revision, unread_total, cursor, items}`)
//!
//! 5. **`"parse_changes"`**
//!    - Request: `{"op": "parse_changes", "body": string}`
//!    - Result: `ChangesBatch` (`{generation, revision, unread_total, reset, sealed_notice_links, items}`)
//!
//! 6. **`"parse_detail"`**
//!    - Request: `{"op": "parse_detail", "body": string, "expected_id": "<32-hex>"}`
//!    - Result: `NoticeDetail` (`{generation, collection_revision, unread_total, id, kind, title, body, created_at, target, state, read, viewed_at, alert, content_revision, attention_revision}`)
//!
//! 7. **`"device_post"`**
//!    - Request: `{"op": "device_post", "status": u16|null, "body": string|null}`
//!    - Result: `{"kind": "synced", "id": "<32-hex>"}` | `{"kind": "deleted"|"older_journal"|"permanent_drop"|"retry"}`
//!
//! 8. **`"parse_open_path"`**
//!    - Request: `{"op": "parse_open_path", "path": string}`
//!    - Result: `{"kind": "notice", "id": "<32-hex>"}` | `{"kind": "history_list"}`
//!      | `{"kind": "legacy", "path": string}` | `{"kind": "rejected"}`
//!
//! 9. **`"backoff"`**
//!    - Request: `{"op": "backoff", "consecutive_errors": u32, "min_ms": u64, "max_ms": u64, "seed": u64?, "jitter_pct": u8?}`
//!    - Result: `{"delay_ms": u64}`
//!
//! 10. **`"book_step"`**
//!     - Request: `{"op": "book_step", "book": NoticeBook|null, "command": <BookCommand>}`
//!       (`book: null` or omitted starts from `NoticeBook::default()`; any non-null `book`
//!       must pass `NoticeBook::validate()`).
//!     - Result: `{"book": NoticeBook, "effect": <BookEffect>, "dirty": bool}`
//!     - `<BookCommand>` (`"cmd"`):
//!       - `{"cmd": "apply_pairing_change", "new_scope": string}`
//!         -> `effect`: `{"kind": "pairing", "clear_os_ids": [string]}`
//!       - `{"cmd": "apply_lens", "lens": Lens}`
//!         -> `effect`: `{"kind": "lens", "clear_os_ids": [string]}`
//!       - `{"cmd": "apply_snapshot", "page": CollectionPage, "lens": Lens, "max_detail_checks": usize}`
//!         -> `effect`: `{"kind": "snapshot", "clear_os_ids": [string], "need_detail_ids": [string], "more_detail_checks_pending": bool, "advance_cursor": u64|null}`
//!       - `{"cmd": "apply_changes", "batch": ChangesBatch, "lens": Lens}`
//!         -> `effect`: `{"kind": "changes", "need_resnapshot": bool, "clear_os_ids": [string], "fetch_detail_ids": [string], "fetch_details": [{"id": string, "revision": u64, "alert": bool}], "advance_cursor": u64|null}`
//!       - `{"cmd": "apply_detail", "detail": NoticeDetail, "arrival": Arrival, "change_alert": bool, "change_revision": u64, "lens": Lens}`
//!         -> `effect`: `{"kind": "item", "effect": Effect, "clear_os_id": string|null, "should_post": bool}`
//!       - `{"cmd": "apply_missing", "id": string, "expected_generation": string, "revision": u64, "lens": Lens}`
//!         -> `effect`: `{"kind": "item", "effect": Effect, "clear_os_id": string|null, "should_post": bool}`
//!       - `{"cmd": "apply_sealed", "id": string, "lens": Lens}`
//!         -> `effect`: `{"kind": "item", "effect": Effect, "clear_os_id": string|null, "should_post": bool}`
//!       - `{"cmd": "mark_posted", "id": string, "os_id": string, "revision": u64|null}`
//!         -> `effect`: `{"kind": "mark_posted"}`
//!       - `{"cmd": "reconcile_active_os_ids", "active_os_ids": [string]}`
//!         -> `effect`: `{"kind": "reconcile_active_os_ids"}`
//!       - `{"cmd": "advance_cursor", "revision": u64}`
//!         -> `effect`: `{"kind": "advance_cursor"}`

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::backoff::{backoff_ms, backoff_with_jitter_ms};
use crate::book::{ChangeFetch, Lens, NoticeBook};
use crate::protocol::{
    ChangesBatch, CollectionPage, ListMeta, NoticeDetail, OpenPath, classify_device_post,
    classify_list_probe, classify_ready_probe, parse_changes, parse_collection, parse_detail,
    parse_open_path,
};
use crate::{Arrival, Effect, Fact, decide};

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
enum Request {
    Decide {
        fact: Fact,
    },
    ListProbe {
        status: Option<u16>,
        body: Option<String>,
        #[serde(default)]
        body_truncated: bool,
    },
    ReadyProbe {
        list_meta: ListMeta,
        status: Option<u16>,
        body: Option<String>,
        #[serde(default)]
        body_truncated: bool,
    },
    ParseCollection {
        body: String,
    },
    ParseChanges {
        body: String,
    },
    ParseDetail {
        body: String,
        expected_id: String,
    },
    DevicePost {
        status: Option<u16>,
        body: Option<String>,
    },
    ParseOpenPath {
        path: String,
    },
    Backoff {
        consecutive_errors: u32,
        min_ms: u64,
        max_ms: u64,
        #[serde(default)]
        seed: Option<u64>,
        #[serde(default)]
        jitter_pct: Option<u8>,
    },
    BookStep {
        #[serde(default)]
        book: Option<Box<NoticeBook>>,
        command: Box<BookCommand>,
    },
}

#[derive(Deserialize)]
#[serde(tag = "cmd", rename_all = "snake_case", deny_unknown_fields)]
enum BookCommand {
    ApplyPairingChange {
        new_scope: String,
    },
    ApplyLens {
        lens: Lens,
    },
    ApplySnapshot {
        page: CollectionPage,
        lens: Lens,
        max_detail_checks: usize,
    },
    ApplyChanges {
        batch: ChangesBatch,
        lens: Lens,
    },
    ApplyDetail {
        detail: NoticeDetail,
        arrival: Arrival,
        change_alert: bool,
        change_revision: u64,
        lens: Lens,
    },
    ApplyMissing {
        id: String,
        expected_generation: String,
        revision: u64,
        lens: Lens,
    },
    ApplySealed {
        id: String,
        lens: Lens,
    },
    MarkPosted {
        id: String,
        os_id: String,
        #[serde(default)]
        revision: Option<u64>,
    },
    ReconcileActiveOsIds {
        active_os_ids: Vec<String>,
    },
    AdvanceCursor {
        revision: u64,
    },
}

#[derive(Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
enum OpenPathDto {
    Notice { id: String },
    HistoryList,
    Legacy { path: String },
    Rejected,
}

impl From<OpenPath> for OpenPathDto {
    fn from(path: OpenPath) -> Self {
        match path {
            OpenPath::Notice(id) => Self::Notice { id },
            OpenPath::HistoryList => Self::HistoryList,
            OpenPath::Legacy(path) => Self::Legacy { path },
            OpenPath::Rejected => Self::Rejected,
        }
    }
}

#[derive(Serialize)]
struct BackoffResult {
    delay_ms: u64,
}

#[derive(Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
enum BookEffect {
    Pairing {
        clear_os_ids: Vec<String>,
    },
    Lens {
        clear_os_ids: Vec<String>,
    },
    Snapshot {
        clear_os_ids: Vec<String>,
        need_detail_ids: Vec<String>,
        more_detail_checks_pending: bool,
        advance_cursor: Option<u64>,
    },
    Changes {
        need_resnapshot: bool,
        clear_os_ids: Vec<String>,
        fetch_detail_ids: Vec<String>,
        fetch_details: Vec<ChangeFetch>,
        advance_cursor: Option<u64>,
    },
    Item {
        effect: Effect,
        clear_os_id: Option<String>,
        should_post: bool,
    },
    MarkPosted,
    ReconcileActiveOsIds,
    AdvanceCursor,
}

#[derive(Serialize)]
struct BookStepResult {
    book: NoticeBook,
    effect: BookEffect,
    dirty: bool,
}

#[derive(Serialize)]
struct OkEnvelope<T: Serialize> {
    ok: bool,
    result: T,
}

#[derive(Serialize)]
struct ErrEnvelope {
    ok: bool,
    error: String,
}

/// Dispatches one tagged JSON command and returns UTF-8 JSON bytes.
///
/// Never panics on malformed UTF-8, invalid JSON, unknown operations, or
/// invalid payloads.
pub fn dispatch_json(input: &[u8]) -> Vec<u8> {
    match handle(input) {
        Ok(value) => serde_json::to_vec(&OkEnvelope {
            ok: true,
            result: value,
        })
        .unwrap_or_else(|_| br#"{"ok":false,"error":"encode error"}"#.to_vec()),
        Err(message) => serde_json::to_vec(&ErrEnvelope {
            ok: false,
            error: message,
        })
        .unwrap_or_else(|_| br#"{"ok":false,"error":"encode error"}"#.to_vec()),
    }
}

fn to_value<T: Serialize>(value: T) -> Result<Value, String> {
    serde_json::to_value(value).map_err(|err| err.to_string())
}

fn handle(input: &[u8]) -> Result<Value, String> {
    let text = std::str::from_utf8(input).map_err(|_| "input is not valid UTF-8".to_owned())?;
    let request: Request = serde_json::from_str(text).map_err(|err| err.to_string())?;
    match request {
        Request::Decide { fact } => to_value(decide(fact)),
        Request::ListProbe {
            status,
            body,
            body_truncated,
        } => to_value(classify_list_probe(
            status,
            body.as_deref().map(str::as_bytes),
            body_truncated,
        )),
        Request::ReadyProbe {
            list_meta,
            status,
            body,
            body_truncated,
        } => to_value(classify_ready_probe(
            list_meta,
            status,
            body.as_deref().map(str::as_bytes),
            body_truncated,
        )),
        Request::ParseCollection { body } => {
            let page = parse_collection(body.as_bytes()).map_err(|err| err.to_string())?;
            to_value(page)
        }
        Request::ParseChanges { body } => {
            let batch = parse_changes(body.as_bytes()).map_err(|err| err.to_string())?;
            to_value(batch)
        }
        Request::ParseDetail { body, expected_id } => {
            let detail =
                parse_detail(body.as_bytes(), &expected_id).map_err(|err| err.to_string())?;
            to_value(detail)
        }
        Request::DevicePost { status, body } => to_value(classify_device_post(
            status,
            body.as_deref().map(str::as_bytes),
        )),
        Request::ParseOpenPath { path } => to_value(OpenPathDto::from(parse_open_path(&path))),
        Request::Backoff {
            consecutive_errors,
            min_ms,
            max_ms,
            seed,
            jitter_pct,
        } => {
            let delay_ms = match jitter_pct {
                Some(pct) if pct > 0 => backoff_with_jitter_ms(
                    consecutive_errors,
                    min_ms,
                    max_ms,
                    seed.unwrap_or(0),
                    pct,
                ),
                _ => backoff_ms(consecutive_errors, min_ms, max_ms),
            };
            to_value(BackoffResult { delay_ms })
        }
        Request::BookStep { book, command } => {
            let mut book = match book {
                Some(existing) => {
                    existing.validate().map_err(|err| err.to_string())?;
                    *existing
                }
                None => NoticeBook::default(),
            };
            let (effect, dirty) = match *command {
                BookCommand::ApplyPairingChange { new_scope } => {
                    let step = book.apply_pairing_change(&new_scope);
                    (
                        BookEffect::Pairing {
                            clear_os_ids: step.clear_os_ids,
                        },
                        step.dirty,
                    )
                }
                BookCommand::ApplyLens { lens } => {
                    let step = book.apply_lens(&lens);
                    (
                        BookEffect::Lens {
                            clear_os_ids: step.clear_os_ids,
                        },
                        step.dirty,
                    )
                }
                BookCommand::ApplySnapshot {
                    page,
                    lens,
                    max_detail_checks,
                } => {
                    let step = book.apply_snapshot(&page, &lens, max_detail_checks);
                    (
                        BookEffect::Snapshot {
                            clear_os_ids: step.clear_os_ids,
                            need_detail_ids: step.need_detail_ids,
                            more_detail_checks_pending: step.more_detail_checks_pending,
                            advance_cursor: step.advance_cursor,
                        },
                        step.dirty,
                    )
                }
                BookCommand::ApplyChanges { batch, lens } => {
                    let step = book.apply_changes(&batch, &lens);
                    (
                        BookEffect::Changes {
                            need_resnapshot: step.need_resnapshot,
                            clear_os_ids: step.clear_os_ids,
                            fetch_detail_ids: step.fetch_detail_ids,
                            fetch_details: step.fetch_details,
                            advance_cursor: step.advance_cursor,
                        },
                        step.dirty,
                    )
                }
                BookCommand::ApplyDetail {
                    detail,
                    arrival,
                    change_alert,
                    change_revision,
                    lens,
                } => {
                    let step =
                        book.apply_detail(&detail, arrival, change_alert, change_revision, &lens);
                    (
                        BookEffect::Item {
                            effect: step.effect,
                            clear_os_id: step.clear_os_id,
                            should_post: step.should_post,
                        },
                        step.dirty,
                    )
                }
                BookCommand::ApplyMissing {
                    id,
                    expected_generation,
                    revision,
                    lens,
                } => {
                    let step = book.apply_missing(&id, &expected_generation, revision, &lens);
                    (
                        BookEffect::Item {
                            effect: step.effect,
                            clear_os_id: step.clear_os_id,
                            should_post: step.should_post,
                        },
                        step.dirty,
                    )
                }
                BookCommand::ApplySealed { id, lens } => {
                    let step = book.apply_sealed(&id, &lens);
                    (
                        BookEffect::Item {
                            effect: step.effect,
                            clear_os_id: step.clear_os_id,
                            should_post: step.should_post,
                        },
                        step.dirty,
                    )
                }
                BookCommand::MarkPosted {
                    id,
                    os_id,
                    revision,
                } => (
                    BookEffect::MarkPosted,
                    book.mark_posted(&id, &os_id, revision),
                ),
                BookCommand::ReconcileActiveOsIds { active_os_ids } => (
                    BookEffect::ReconcileActiveOsIds,
                    book.reconcile_active_os_ids(&active_os_ids),
                ),
                BookCommand::AdvanceCursor { revision } => {
                    (BookEffect::AdvanceCursor, book.advance_cursor(revision))
                }
            };
            to_value(BookStepResult {
                book,
                effect,
                dirty,
            })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::book::MAX_ENTRIES;
    use serde_json::json;

    const ID_A: &str = "0123456789abcdef0123456789abcdef";

    fn call(payload: Value) -> Value {
        let out = dispatch_json(payload.to_string().as_bytes());
        serde_json::from_slice(&out).expect("valid utf-8 json response")
    }

    #[test]
    fn dispatch_covers_all_ops_with_flat_kind_tags_and_chaining() {
        let dec = call(json!({
            "op": "decide",
            "fact": {
                "scope_changed": false, "same_scope": true, "revision": "newer",
                "arrival": "live", "disposition": "event", "alert": true,
                "read": false, "explicit_unread": false, "settled": false,
                "outstanding": false, "permission": true, "preference": true, "foreground": false
            }
        }));
        assert_eq!(dec["ok"], true);
        assert_eq!(dec["result"]["effect"], "local");
        assert_eq!(dec["result"]["accept"], true);

        let open =
            call(json!({"op": "parse_open_path", "path": format!("/app/notifications/{ID_A}")}));
        assert_eq!(open["result"], json!({"kind": "notice", "id": ID_A}));
        assert_eq!(
            call(json!({"op": "parse_open_path", "path": "/app/health"}))["result"],
            json!({"kind": "legacy", "path": "/app/health"})
        );
        assert_eq!(
            call(json!({"op": "parse_open_path", "path": "/app/notifications/ready.json"}))["result"],
            json!({"kind": "rejected"})
        );

        let list_probe = call(json!({
            "op": "list_probe", "status": 200,
            "body": r#"{"protocol_version":1,"generation":"g1","revision":5,"unread_total":2}"#
        }));
        assert_eq!(list_probe["result"]["kind"], "needs_ready");
        // Feed list_probe result directly into ready_probe.list_meta.
        let ready = call(json!({
            "op": "ready_probe",
            "list_meta": list_probe["result"],
            "status": 200,
            "body": r#"{"protocol_version":1}"#
        }));
        assert_eq!(
            ready["result"],
            json!({"kind": "ready", "generation": "g1", "revision": 5, "unread_total": 2})
        );

        assert_eq!(
            call(
                json!({"op": "device_post", "status": 200, "body": format!(r#"{{"id":"{ID_A}"}}"#)})
            )["result"],
            json!({"kind": "synced", "id": ID_A})
        );
        assert_eq!(
            call(
                json!({"op": "backoff", "consecutive_errors": 3, "min_ms": 1000, "max_ms": 60000})
            )["result"],
            json!({"delay_ms": 4000})
        );
        let jittered = call(json!({
            "op": "backoff", "consecutive_errors": 3, "min_ms": 1000, "max_ms": 60000,
            "seed": 42, "jitter_pct": 25
        }));
        assert_eq!(jittered["ok"], true);
        let jitter_ms = jittered["result"]["delay_ms"].as_u64().unwrap();
        assert!((3000..=5000).contains(&jitter_ms));

        // End-to-end parse_* -> book_step lifecycle starting from book: null.
        let lens = json!({"permission": true, "preference": true, "foreground_notice_id": null, "history_visible": false});
        let s0 = call(json!({
            "op": "book_step", "book": null,
            "command": {"cmd": "apply_pairing_change", "new_scope": "scope-a"}
        }));
        assert_eq!(s0["result"]["book"]["pairing_scope"], "scope-a");
        assert_eq!(
            s0["result"]["effect"],
            json!({"kind": "pairing", "clear_os_ids": []})
        );

        let sealed = call(json!({
            "op": "book_step", "book": s0["result"]["book"],
            "command": {"cmd": "apply_sealed", "id": ID_A, "lens": lens}
        }));
        assert_eq!(
            sealed["result"]["effect"],
            json!({"kind": "item", "effect": "sealed", "clear_os_id": null, "should_post": true})
        );
        assert_eq!(sealed["result"]["dirty"], false);
        let sealed_posted = call(json!({
            "op": "book_step", "book": sealed["result"]["book"],
            "command": {"cmd": "mark_posted", "id": ID_A, "os_id": "os-sealed"}
        }));
        assert_eq!(sealed_posted["result"]["dirty"], true);
        let reconciled = call(json!({
            "op": "book_step", "book": sealed_posted["result"]["book"],
            "command": {"cmd": "reconcile_active_os_ids", "active_os_ids": []}
        }));
        assert_eq!(
            reconciled["result"]["effect"],
            json!({"kind": "reconcile_active_os_ids"})
        );
        assert_eq!(reconciled["result"]["dirty"], true);

        let page = call(json!({"op": "parse_collection", "body": r#"{"protocol_version":1,"generation":"g1","revision":5,"items":[]}"#}))["result"].clone();
        let s1 = call(
            json!({"op": "book_step", "book": s0["result"]["book"], "command": {"cmd": "apply_snapshot", "page": page, "lens": lens, "max_detail_checks": 8}}),
        );
        assert_eq!(s1["ok"], true);
        assert_eq!(s1["result"]["dirty"], true);
        assert_eq!(s1["result"]["effect"]["kind"], "snapshot");

        let batch = call(json!({"op": "parse_changes", "body": format!(r#"{{"protocol_version":1,"generation":"g1","revision":6,"items":[{{"id":"{ID_A}","revision":6,"op":"upsert","alert":true}}]}}"#)}))["result"].clone();
        let s2 = call(
            json!({"op": "book_step", "book": s1["result"]["book"], "command": {"cmd": "apply_changes", "batch": batch, "lens": lens}}),
        );
        assert_eq!(s2["result"]["effect"]["fetch_detail_ids"], json!([ID_A]));
        assert_eq!(s2["result"]["effect"]["advance_cursor"], json!(6));

        let detail = call(json!({"op": "parse_detail", "expected_id": ID_A, "body": format!(r#"{{"protocol_version":1,"generation":"g1","item":{{"id":"{ID_A}","title":"Hi","body":"There","state":"event","read":false}}}}"#)}))["result"].clone();
        let s3 = call(
            json!({"op": "book_step", "book": s2["result"]["book"], "command": {"cmd": "apply_detail", "detail": detail, "arrival": "live", "change_alert": true, "change_revision": 6, "lens": lens}}),
        );
        assert_eq!(
            s3["result"]["effect"],
            json!({"kind": "item", "effect": "local", "clear_os_id": null, "should_post": true})
        );
        assert_eq!(s3["result"]["dirty"], false);

        let s4 = call(
            json!({"op": "book_step", "book": s3["result"]["book"], "command": {"cmd": "mark_posted", "id": ID_A, "os_id": "os-1", "revision": 6}}),
        );
        assert_eq!(s4["result"]["dirty"], true);
        let s5 = call(
            json!({"op": "book_step", "book": s4["result"]["book"], "command": {"cmd": "advance_cursor", "revision": 6}}),
        );
        assert_eq!(s5["result"]["book"]["feed_revision"], 6);
        let s_miss = call(json!({
            "op": "book_step", "book": s5["result"]["book"],
            "command": {"cmd": "apply_missing", "id": ID_A, "expected_generation": "g1", "revision": 5, "lens": lens}
        }));
        assert_eq!(
            s_miss["result"]["effect"],
            json!({"kind": "item", "effect": "clear", "clear_os_id": "os-1", "should_post": false})
        );
        let s6 = call(
            json!({"op": "book_step", "book": s5["result"]["book"], "command": {"cmd": "apply_lens", "lens": {"permission": true, "preference": false, "foreground_notice_id": null, "history_visible": false}}}),
        );
        assert_eq!(
            s6["result"]["effect"],
            json!({"kind": "lens", "clear_os_ids": ["os-1"]})
        );
    }

    #[test]
    fn dispatch_validates_books_handles_errors_without_panicking_and_preserves_lru() {
        // Malformed UTF-8, invalid JSON, unknown op/fields, and semantically corrupt books.
        for raw in [
            &[0xff, 0xfe][..],
            b"{bad json",
            br#"{"op":"unknown"}"#,
            br#"{"op":"list_probe","status":200,"body":null,"bodyTruncated":true}"#,
            br#"{"op":"backoff","consecutive_errors":1,"min_ms":1000,"max_ms":60000,"jitterPct":25}"#,
            br#"{"op":"book_step","books":null,"command":{"cmd":"advance_cursor","revision":1}}"#,
            br#"{"op":"book_step","book":null,"command":{"cmd":"advance_cursor","revision":1,"extra":true}}"#,
            br#"{"op":"book_step","book":{"version":2,"pairing_scope":"","generation":"","feed_revision":0,"entries":{}},"command":{"cmd":"advance_cursor","revision":1}}"#,
            br#"{"op":"book_step","book":{"version":1,"pairing_scope":"","generation":"","feed_revision":0,"entries":{"bad":{"settled":true,"outstanding":false,"revision":null,"os_id":null,"seen_read":false,"touched_seq":1}}},"command":{"cmd":"advance_cursor","revision":1}}"#,
            format!(r#"{{"op":"book_step","book":{{"version":1,"pairing_scope":"","generation":"","feed_revision":0,"entries":{{"{ID_A}":{{"settled":true,"outstanding":true,"revision":null,"os_id":"","seen_read":false,"touched_seq":1}}}}}},"command":{{"cmd":"advance_cursor","revision":1}}}}"#).as_bytes(),
            format!(r#"{{"op":"book_step","book":{{"version":1,"pairing_scope":"","generation":"","feed_revision":0,"entries":{{"{ID_A}":{{"settled":true,"outstanding":true,"revision":null,"os_id":null,"seen_read":false,"touched_seq":1}}}}}},"command":{{"cmd":"advance_cursor","revision":1}}}}"#).as_bytes(),
            format!(r#"{{"op":"book_step","book":{{"version":1,"pairing_scope":"","generation":"","feed_revision":0,"entries":{{"{ID_A}":{{"settled":true,"outstanding":false,"revision":null,"os_id":"os-1","seen_read":false,"touched_seq":1}}}}}},"command":{{"cmd":"advance_cursor","revision":1}}}}"#).as_bytes(),
        ] {
            let resp: Value = serde_json::from_slice(&dispatch_json(raw)).expect("valid json error");
            assert_eq!(resp["ok"], false, "{resp}");
            assert!(resp["error"].as_str().is_some_and(|e| !e.is_empty()));
        }

        // Stateless book_step preserves monotonic touched_seq across 256 -> 257 eviction.
        let mut book = NoticeBook::new();
        for i in 1..=MAX_ENTRIES {
            book.mark_posted(&format!("{i:032x}"), &format!("os-{i}"), Some(1));
        }
        book.reconcile_active_os_ids(&[]);
        let last_id = format!("{MAX_ENTRIES:032x}");
        let new_id = format!("{:032x}", MAX_ENTRIES + 1);
        let res = call(json!({
            "op": "book_step",
            "book": book,
            "command": {"cmd": "mark_posted", "id": new_id, "os_id": "os-new", "revision": 2}
        }));
        assert_eq!(res["ok"], true);
        let entries = res["result"]["book"]["entries"].as_object().unwrap();
        assert_eq!(entries.len(), MAX_ENTRIES);
        assert!(!entries.contains_key(&format!("{:032x}", 1)));
        assert!(entries.contains_key(&new_id));
        assert!(
            entries[&new_id]["touched_seq"].as_u64().unwrap()
                > entries[&last_id]["touched_seq"].as_u64().unwrap()
        );
    }
}
