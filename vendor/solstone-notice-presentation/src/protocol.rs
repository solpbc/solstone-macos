// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! Protocol v1 notification wire parsing, open-path classification, and HTTP probe classifiers.
//!
//! Wire parsers validate required fields and scalar types strictly while ignoring
//! additive unknown JSON fields for forward compatibility across journal versions.

use std::fmt;

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use crate::Disposition;

const LOCKED_REASON_CODES: &[&str] = &[
    "locked",
    "dashboard_locked",
    "journal_locked",
    "mark_locked",
];

/// Returns `true` when `id` is exactly 32 lowercase ASCII hexadecimal characters.
pub fn valid_notice_id(id: &str) -> bool {
    id.len() == 32
        && id
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

/// Classification of a notification open path from a sealed push envelope or click.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum OpenPath {
    /// Exact notification detail route `/app/notifications/<32-hex>`.
    Notice(String),
    /// Notification history list `/app/notifications` or `/app/notifications/`.
    HistoryList,
    /// Strict safe `/app/...` route outside `/app/notifications/*`.
    Legacy(String),
    /// Unsafe, malformed, or non-hex `/app/notifications/*` path.
    Rejected,
}

fn is_safe_app_path(path: &str) -> bool {
    if !path.starts_with("/app/")
        || path.contains("//")
        || path.contains("://")
        || path.contains("..")
    {
        return false;
    }
    if path.split('/').any(|segment| segment == ".") {
        return false;
    }
    path.bytes().all(|byte| {
        byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'_' | b'~' | b'/' | b'-')
    })
}

/// Classifies a notification open path strictly.
///
/// Rejects path traversal, protocol schemes, queries/fragments, backslashes,
/// and any non-32-hex subpath under `/app/notifications/` (such as
/// `/app/notifications/ready.json`).
pub fn parse_open_path(path: &str) -> OpenPath {
    if !is_safe_app_path(path) {
        return OpenPath::Rejected;
    }
    if path == "/app/notifications" || path == "/app/notifications/" {
        return OpenPath::HistoryList;
    }
    if let Some(rest) = path.strip_prefix("/app/notifications/") {
        if valid_notice_id(rest) {
            return OpenPath::Notice(rest.to_owned());
        }
        return OpenPath::Rejected;
    }
    OpenPath::Legacy(path.to_owned())
}

/// Metadata extracted from a supported `/api/notifications?limit=1` probe response.
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub struct ListMeta {
    pub generation: String,
    pub revision: u64,
    pub unread_total: u64,
}

/// Outcome of probing `GET /api/notifications?limit=1`.
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum ListProbeResult {
    /// The API answered protocol v1; the caller should probe `/app/notifications/ready.json`.
    NeedsReady {
        generation: String,
        revision: u64,
        unread_total: u64,
    },
    /// Older journal without notification history v1 (short-circuits in 1 probe).
    Older,
    /// Journal is locked (`423` or locked `reason_code`).
    Locked,
    /// Access denied (`401`/`403` without locked reason code, or other non-retryable 4xx).
    Denied,
    /// Transport failure, 5xx, timeout/rate-limit, truncated 200 body, or malformed v1 body.
    Retry,
}

impl ListProbeResult {
    /// Extracts `ListMeta` when the list probe succeeded and needs the ready check.
    pub fn list_meta(&self) -> Option<ListMeta> {
        match self {
            Self::NeedsReady {
                generation,
                revision,
                unread_total,
            } => Some(ListMeta {
                generation: generation.clone(),
                revision: *revision,
                unread_total: *unread_total,
            }),
            _ => None,
        }
    }
}

/// Outcome of the second probe step (`GET /app/notifications/ready.json`).
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum ProbeResult {
    /// Both the notifications API and the notifications UI page are protocol v1.
    Ready {
        generation: String,
        revision: u64,
        unread_total: u64,
    },
    /// The notifications API is v1, but the UI ready document is absent or not v1.
    ApiOnly,
    /// Journal is locked.
    Locked,
    /// Access denied.
    Denied,
    /// Transient transport/server failure or truncated 200 body.
    Retry,
}

fn is_locked_reason_code(code: &str) -> bool {
    LOCKED_REASON_CODES.contains(&code)
}

fn parse_json_object(body: Option<&[u8]>) -> Option<Map<String, Value>> {
    let bytes = body?;
    if bytes.is_empty() {
        return None;
    }
    match serde_json::from_slice::<Value>(bytes).ok()? {
        Value::Object(map) => Some(map),
        _ => None,
    }
}

fn extract_reason_code(obj: &Map<String, Value>) -> Option<&str> {
    obj.get("reason_code")
        .and_then(Value::as_str)
        .filter(|code| !code.is_empty())
}

fn strict_u64(value: &Value) -> Option<u64> {
    match value {
        Value::Number(number) if number.is_u64() => number.as_u64(),
        _ => None,
    }
}

fn strict_protocol_version(obj: &Map<String, Value>) -> Option<u64> {
    strict_u64(obj.get("protocol_version")?)
}

/// Classifies step 1 of the support probe (`GET /api/notifications?limit=1`).
pub fn classify_list_probe(
    status: Option<u16>,
    body: Option<&[u8]>,
    body_truncated: bool,
) -> ListProbeResult {
    let Some(status) = status else {
        return ListProbeResult::Retry;
    };
    if status == 404 || status == 501 {
        return ListProbeResult::Older;
    }
    if status == 423 {
        return ListProbeResult::Locked;
    }
    if status == 401 || status == 403 {
        if let Some(obj) = parse_json_object(body)
            && extract_reason_code(&obj).is_some_and(is_locked_reason_code)
        {
            return ListProbeResult::Locked;
        }
        return ListProbeResult::Denied;
    }
    if (500..=599).contains(&status) || status == 408 || status == 429 {
        return ListProbeResult::Retry;
    }
    if status == 200 {
        if body_truncated {
            return ListProbeResult::Retry;
        }
        let Some(obj) = parse_json_object(body) else {
            return ListProbeResult::Older;
        };
        if let Some(code) = extract_reason_code(&obj)
            && is_locked_reason_code(code)
        {
            return ListProbeResult::Locked;
        }
        if strict_protocol_version(&obj) == Some(1) {
            let Some(generation) = obj
                .get("generation")
                .and_then(Value::as_str)
                .filter(|g| !g.is_empty())
            else {
                return ListProbeResult::Retry;
            };
            let Some(revision) = obj.get("revision").and_then(strict_u64) else {
                return ListProbeResult::Retry;
            };
            let unread_total = match obj.get("unread_total") {
                None => 0,
                Some(val) => match strict_u64(val) {
                    Some(n) => n,
                    None => return ListProbeResult::Retry,
                },
            };
            return ListProbeResult::NeedsReady {
                generation: generation.to_owned(),
                revision,
                unread_total,
            };
        }
        if extract_reason_code(&obj).is_some() {
            return ListProbeResult::Retry;
        }
        return ListProbeResult::Older;
    }
    if (400..=499).contains(&status) {
        return ListProbeResult::Denied;
    }
    ListProbeResult::Retry
}

/// Classifies step 2 of the support probe (`GET /app/notifications/ready.json`).
pub fn classify_ready_probe(
    list_meta: ListMeta,
    ready_status: Option<u16>,
    ready_body: Option<&[u8]>,
    ready_truncated: bool,
) -> ProbeResult {
    let Some(status) = ready_status else {
        return ProbeResult::Retry;
    };
    if status == 404 || status == 501 {
        return ProbeResult::ApiOnly;
    }
    if status == 423 {
        return ProbeResult::Locked;
    }
    if status == 401 || status == 403 {
        if let Some(obj) = parse_json_object(ready_body)
            && extract_reason_code(&obj).is_some_and(is_locked_reason_code)
        {
            return ProbeResult::Locked;
        }
        return ProbeResult::Denied;
    }
    if (500..=599).contains(&status) || status == 408 || status == 429 {
        return ProbeResult::Retry;
    }
    if status == 200 {
        if ready_truncated {
            return ProbeResult::Retry;
        }
        let Some(obj) = parse_json_object(ready_body) else {
            return ProbeResult::ApiOnly;
        };
        if let Some(code) = extract_reason_code(&obj)
            && is_locked_reason_code(code)
        {
            return ProbeResult::Locked;
        }
        if strict_protocol_version(&obj) == Some(1) {
            return ProbeResult::Ready {
                generation: list_meta.generation,
                revision: list_meta.revision,
                unread_total: list_meta.unread_total,
            };
        }
        if extract_reason_code(&obj).is_some() {
            return ProbeResult::Retry;
        }
        return ProbeResult::ApiOnly;
    }
    if (400..=499).contains(&status) {
        return ProbeResult::Denied;
    }
    ProbeResult::Retry
}

/// Wire parsing failure for v1 notification JSON payloads.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum ParseError {
    InvalidJson,
    UnsupportedProtocolVersion,
    MissingField(&'static str),
    InvalidField(&'static str),
    InvalidId,
    IdMismatch,
}

impl fmt::Display for ParseError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidJson => write!(f, "invalid JSON payload"),
            Self::UnsupportedProtocolVersion => write!(f, "expected protocol_version 1"),
            Self::MissingField(field) => write!(f, "missing required field `{field}`"),
            Self::InvalidField(field) => write!(f, "invalid field `{field}`"),
            Self::InvalidId => write!(f, "invalid 32-hex notification id"),
            Self::IdMismatch => write!(f, "detail item id does not match expected id"),
        }
    }
}

impl std::error::Error for ParseError {}

/// One notification item parsed from `GET /api/notifications`.
///
/// `feed_revision` is always stamped with the enclosing `CollectionPage.revision`
/// (feed namespace), never with the item's per-item `content_revision`.
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub struct CollectionItem {
    pub id: String,
    pub kind: String,
    pub title: String,
    pub body: String,
    pub created_at: String,
    pub target: Option<String>,
    pub state: Disposition,
    pub read: bool,
    pub viewed_at: Option<String>,
    pub alert: bool,
    pub feed_revision: u64,
    pub content_revision: Option<u64>,
    pub attention_revision: Option<u64>,
}

/// Parsed response from `GET /api/notifications`.
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub struct CollectionPage {
    pub generation: String,
    pub revision: u64,
    pub unread_total: u64,
    pub cursor: Option<String>,
    pub items: Vec<CollectionItem>,
}

/// Change operation inside `GET /api/notifications/changes`.
#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ChangeOp {
    Upsert,
    Cancel,
}

/// One change entry inside `GET /api/notifications/changes`.
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub struct ChangeItem {
    pub id: String,
    pub revision: u64,
    pub op: ChangeOp,
    pub alert: bool,
}

/// Parsed response from `GET /api/notifications/changes`.
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub struct ChangesBatch {
    pub generation: String,
    pub revision: u64,
    pub unread_total: u64,
    pub reset: bool,
    pub sealed_notice_links: bool,
    pub items: Vec<ChangeItem>,
}

/// Parsed response from `GET /api/notifications/{id}`.
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub struct NoticeDetail {
    pub generation: String,
    pub collection_revision: Option<u64>,
    pub unread_total: Option<u64>,
    pub id: String,
    pub kind: String,
    pub title: String,
    pub body: String,
    pub created_at: String,
    pub target: Option<String>,
    pub state: Disposition,
    pub read: bool,
    pub viewed_at: Option<String>,
    pub alert: Option<bool>,
    pub content_revision: Option<u64>,
    pub attention_revision: Option<u64>,
}

fn parse_root_v1(bytes: &[u8]) -> Result<Map<String, Value>, ParseError> {
    let value: Value = serde_json::from_slice(bytes).map_err(|_| ParseError::InvalidJson)?;
    let Value::Object(obj) = value else {
        return Err(ParseError::InvalidJson);
    };
    if strict_protocol_version(&obj) != Some(1) {
        return Err(ParseError::UnsupportedProtocolVersion);
    }
    Ok(obj)
}

fn require_non_empty_str(
    obj: &Map<String, Value>,
    key: &'static str,
) -> Result<String, ParseError> {
    let val = obj.get(key).ok_or(ParseError::MissingField(key))?;
    let s = val.as_str().ok_or(ParseError::InvalidField(key))?;
    if s.is_empty() {
        return Err(ParseError::InvalidField(key));
    }
    Ok(s.to_owned())
}

fn require_str(obj: &Map<String, Value>, key: &'static str) -> Result<String, ParseError> {
    let val = obj.get(key).ok_or(ParseError::MissingField(key))?;
    val.as_str()
        .map(str::to_owned)
        .ok_or(ParseError::InvalidField(key))
}

fn optional_str_default(obj: &Map<String, Value>, key: &'static str) -> Result<String, ParseError> {
    match obj.get(key) {
        None => Ok(String::new()),
        Some(val) => val
            .as_str()
            .map(str::to_owned)
            .ok_or(ParseError::InvalidField(key)),
    }
}

fn optional_nullable_str(
    obj: &Map<String, Value>,
    key: &'static str,
) -> Result<Option<String>, ParseError> {
    match obj.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(val) => val
            .as_str()
            .map(|s| Some(s.to_owned()))
            .ok_or(ParseError::InvalidField(key)),
    }
}

fn require_u64(obj: &Map<String, Value>, key: &'static str) -> Result<u64, ParseError> {
    let val = obj.get(key).ok_or(ParseError::MissingField(key))?;
    strict_u64(val).ok_or(ParseError::InvalidField(key))
}

fn optional_u64(obj: &Map<String, Value>, key: &'static str) -> Result<Option<u64>, ParseError> {
    match obj.get(key) {
        None => Ok(None),
        Some(val) => strict_u64(val)
            .map(Some)
            .ok_or(ParseError::InvalidField(key)),
    }
}

fn optional_u64_default(obj: &Map<String, Value>, key: &'static str) -> Result<u64, ParseError> {
    Ok(optional_u64(obj, key)?.unwrap_or(0))
}

fn require_bool(obj: &Map<String, Value>, key: &'static str) -> Result<bool, ParseError> {
    let val = obj.get(key).ok_or(ParseError::MissingField(key))?;
    val.as_bool().ok_or(ParseError::InvalidField(key))
}

fn optional_bool(obj: &Map<String, Value>, key: &'static str) -> Result<Option<bool>, ParseError> {
    match obj.get(key) {
        None => Ok(None),
        Some(val) => val.as_bool().map(Some).ok_or(ParseError::InvalidField(key)),
    }
}

fn optional_bool_default(obj: &Map<String, Value>, key: &'static str) -> Result<bool, ParseError> {
    Ok(optional_bool(obj, key)?.unwrap_or(false))
}

fn parse_disposition_field(
    obj: &Map<String, Value>,
    key: &'static str,
) -> Result<Disposition, ParseError> {
    let raw = obj
        .get(key)
        .ok_or(ParseError::MissingField(key))?
        .as_str()
        .ok_or(ParseError::InvalidField(key))?;
    match raw {
        "event" => Ok(Disposition::Event),
        "active" => Ok(Disposition::Active),
        "resolved" => Ok(Disposition::Resolved),
        "withdrawn" => Ok(Disposition::Withdrawn),
        _ => Err(ParseError::InvalidField(key)),
    }
}

fn require_valid_id(obj: &Map<String, Value>) -> Result<String, ParseError> {
    let id = obj
        .get("id")
        .ok_or(ParseError::MissingField("id"))?
        .as_str()
        .ok_or(ParseError::InvalidId)?;
    if !valid_notice_id(id) {
        return Err(ParseError::InvalidId);
    }
    Ok(id.to_owned())
}

/// Parses a `GET /api/notifications` v1 collection page.
///
/// Enforces `protocol_version == 1`, valid 32-hex IDs, and stamps every item's
/// `feed_revision` with top-level `CollectionPage.revision`.
pub fn parse_collection(bytes: &[u8]) -> Result<CollectionPage, ParseError> {
    let obj = parse_root_v1(bytes)?;
    let generation = require_non_empty_str(&obj, "generation")?;
    let revision = require_u64(&obj, "revision")?;
    let unread_total = optional_u64_default(&obj, "unread_total")?;
    let cursor = optional_nullable_str(&obj, "cursor")?;
    let raw_items = obj
        .get("items")
        .ok_or(ParseError::MissingField("items"))?
        .as_array()
        .ok_or(ParseError::InvalidField("items"))?;

    let mut items = Vec::with_capacity(raw_items.len());
    for entry in raw_items {
        let item = entry.as_object().ok_or(ParseError::InvalidField("items"))?;
        items.push(CollectionItem {
            id: require_valid_id(item)?,
            kind: optional_str_default(item, "kind")?,
            title: optional_str_default(item, "title")?,
            body: optional_str_default(item, "body")?,
            created_at: optional_str_default(item, "created_at")?,
            target: optional_nullable_str(item, "target")?,
            state: parse_disposition_field(item, "state")?,
            read: require_bool(item, "read")?,
            viewed_at: optional_nullable_str(item, "viewed_at")?,
            alert: optional_bool_default(item, "alert")?,
            feed_revision: revision,
            content_revision: optional_u64(item, "revision")?,
            attention_revision: optional_u64(item, "attention_revision")?,
        });
    }

    Ok(CollectionPage {
        generation,
        revision,
        unread_total,
        cursor,
        items,
    })
}

/// Parses a `GET /api/notifications/changes` v1 batch.
pub fn parse_changes(bytes: &[u8]) -> Result<ChangesBatch, ParseError> {
    let obj = parse_root_v1(bytes)?;
    let generation = require_non_empty_str(&obj, "generation")?;
    let revision = require_u64(&obj, "revision")?;
    let unread_total = optional_u64_default(&obj, "unread_total")?;
    let reset = optional_bool_default(&obj, "reset")?;
    let sealed_notice_links = optional_bool_default(&obj, "sealed_notice_links")?;
    let raw_items = obj
        .get("items")
        .ok_or(ParseError::MissingField("items"))?
        .as_array()
        .ok_or(ParseError::InvalidField("items"))?;

    let mut items = Vec::with_capacity(raw_items.len());
    for entry in raw_items {
        let item = entry.as_object().ok_or(ParseError::InvalidField("items"))?;
        let op = match item
            .get("op")
            .ok_or(ParseError::MissingField("op"))?
            .as_str()
            .ok_or(ParseError::InvalidField("op"))?
        {
            "upsert" => ChangeOp::Upsert,
            "cancel" => ChangeOp::Cancel,
            _ => return Err(ParseError::InvalidField("op")),
        };
        items.push(ChangeItem {
            id: require_valid_id(item)?,
            revision: require_u64(item, "revision")?,
            op,
            alert: optional_bool_default(item, "alert")?,
        });
    }

    Ok(ChangesBatch {
        generation,
        revision,
        unread_total,
        reset,
        sealed_notice_links,
        items,
    })
}

/// Parses a `GET /api/notifications/{id}` v1 detail document.
///
/// Enforces `protocol_version == 1`, top-level `generation`, nested `"item"`
/// object (rejecting bare top-level item fields), and `item.id == expected_id`.
pub fn parse_detail(bytes: &[u8], expected_id: &str) -> Result<NoticeDetail, ParseError> {
    if !valid_notice_id(expected_id) {
        return Err(ParseError::InvalidId);
    }
    let obj = parse_root_v1(bytes)?;
    let generation = require_non_empty_str(&obj, "generation")?;
    let collection_revision = optional_u64(&obj, "revision")?;
    let unread_total = optional_u64(&obj, "unread_total")?;
    let item = obj
        .get("item")
        .ok_or(ParseError::MissingField("item"))?
        .as_object()
        .ok_or(ParseError::InvalidField("item"))?;
    let id = require_valid_id(item)?;
    if id != expected_id {
        return Err(ParseError::IdMismatch);
    }

    Ok(NoticeDetail {
        generation,
        collection_revision,
        unread_total,
        id,
        kind: optional_str_default(item, "kind")?,
        title: require_str(item, "title")?,
        body: require_str(item, "body")?,
        created_at: optional_str_default(item, "created_at")?,
        target: optional_nullable_str(item, "target")?,
        state: parse_disposition_field(item, "state")?,
        read: require_bool(item, "read")?,
        viewed_at: optional_nullable_str(item, "viewed_at")?,
        alert: optional_bool(item, "alert")?,
        content_revision: optional_u64(item, "revision")?,
        attention_revision: optional_u64(item, "attention_revision")?,
    })
}

/// Disposition of a `POST /api/notifications/device` response.
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum DevicePostOutcome {
    /// Journal accepted the event and returned its 32-hex notification id.
    Synced { id: String },
    /// Journal retired or deleted the event (`410`).
    Deleted,
    /// Older journal without `POST /api/notifications/device` (`404`/`405`).
    OlderJournal,
    /// Permanent client/conflict rejection (`400`, `403`, `409`, other non-retryable 4xx).
    PermanentDrop,
    /// Transient transport/server/lock/read-only failure; retry with backoff.
    Retry,
}

/// Classifies a `POST /api/notifications/device` HTTP response.
pub fn classify_device_post(status: Option<u16>, body: Option<&[u8]>) -> DevicePostOutcome {
    let Some(status) = status else {
        return DevicePostOutcome::Retry;
    };
    match status {
        200 => match parse_json_object(body)
            .and_then(|obj| obj.get("id")?.as_str().map(str::to_owned))
            .filter(|id| valid_notice_id(id))
        {
            Some(id) => DevicePostOutcome::Synced { id },
            None => DevicePostOutcome::Retry,
        },
        410 => DevicePostOutcome::Deleted,
        404 => DevicePostOutcome::OlderJournal,
        405 => {
            if let Some(obj) = parse_json_object(body)
                && extract_reason_code(&obj)
                    .is_some_and(|code| code == "read_only" || is_locked_reason_code(code))
            {
                return DevicePostOutcome::Retry;
            }
            DevicePostOutcome::OlderJournal
        }
        401 | 423 | 408 | 429 => DevicePostOutcome::Retry,
        403 => {
            if let Some(obj) = parse_json_object(body)
                && extract_reason_code(&obj).is_some_and(is_locked_reason_code)
            {
                return DevicePostOutcome::Retry;
            }
            DevicePostOutcome::PermanentDrop
        }
        400..=499 => DevicePostOutcome::PermanentDrop,
        _ => DevicePostOutcome::Retry,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const ID_A: &str = "0123456789abcdef0123456789abcdef";
    const ID_B: &str = "fedcba9876543210fedcba9876543210";

    #[test]
    fn valid_notice_id_and_open_path_classification() {
        assert!(valid_notice_id(ID_A));
        assert!(!valid_notice_id("0123456789ABCDEF0123456789ABCDEF"));
        assert!(!valid_notice_id("0123456789abcdef"));
        assert!(!valid_notice_id("0123456789abcdef0123456789abcdeg"));

        assert_eq!(
            parse_open_path(&format!("/app/notifications/{ID_A}")),
            OpenPath::Notice(ID_A.to_owned())
        );
        assert_eq!(parse_open_path("/app/notifications"), OpenPath::HistoryList);
        assert_eq!(
            parse_open_path("/app/notifications/"),
            OpenPath::HistoryList
        );
        assert_eq!(
            parse_open_path("/app/health"),
            OpenPath::Legacy("/app/health".to_owned())
        );
        assert_eq!(
            parse_open_path("/app/"),
            OpenPath::Legacy("/app/".to_owned())
        );
        for bad in [
            "",
            "/app",
            "/app/notifications/ready.json",
            "/app/notifications/0123456789ABCDEF0123456789ABCDEF",
            &format!("/app/notifications/{ID_A}/"),
            &format!("/app/notifications/{ID_A}/extra"),
            "/app/../evil",
            "/app/a..b",
            "/app/./x",
            "/app//x",
            "https://evil.com/app/x",
            "/app/x?a=1",
            "/app/x#frag",
            "/app/x%20y",
            "/app/x\\y",
        ] {
            assert_eq!(parse_open_path(bad), OpenPath::Rejected, "{bad}");
        }
    }

    #[test]
    fn two_step_probe_classification_covers_all_statuses_and_truncation() {
        assert_eq!(
            classify_list_probe(None, None, false),
            ListProbeResult::Retry
        );
        assert_eq!(
            classify_list_probe(Some(404), None, true),
            ListProbeResult::Older
        );
        assert_eq!(
            classify_list_probe(Some(501), None, true),
            ListProbeResult::Older
        );
        assert_eq!(
            classify_list_probe(Some(423), None, true),
            ListProbeResult::Locked
        );
        assert_eq!(
            classify_list_probe(Some(401), None, true),
            ListProbeResult::Denied
        );
        assert_eq!(
            classify_list_probe(Some(403), Some(br#"{"reason_code":"forbidden"}"#), false),
            ListProbeResult::Denied
        );
        assert_eq!(
            classify_list_probe(Some(418), None, false),
            ListProbeResult::Denied
        );
        assert_eq!(
            classify_list_probe(Some(503), None, false),
            ListProbeResult::Retry
        );
        assert_eq!(
            classify_list_probe(Some(200), None, true),
            ListProbeResult::Retry
        );
        assert_eq!(
            classify_list_probe(Some(200), Some(b"<html>"), false),
            ListProbeResult::Older
        );
        assert_eq!(
            classify_list_probe(
                Some(200),
                Some(br#"{"protocol_version":"1","generation":"g","revision":1}"#),
                false
            ),
            ListProbeResult::Older
        );
        assert_eq!(
            classify_list_probe(
                Some(200),
                Some(br#"{"protocol_version":1.0,"generation":"g","revision":1}"#),
                false
            ),
            ListProbeResult::Older
        );
        assert_eq!(
            classify_list_probe(
                Some(200),
                Some(br#"{"protocol_version":2,"generation":"g","revision":1}"#),
                false
            ),
            ListProbeResult::Older
        );
        assert_eq!(
            classify_list_probe(
                Some(200),
                Some(br#"{"reason_code":"feature_unavailable"}"#),
                false
            ),
            ListProbeResult::Retry
        );
        assert_eq!(
            classify_list_probe(Some(200), Some(br#"{"reason_code":null}"#), false),
            ListProbeResult::Older
        );
        assert_eq!(
            classify_list_probe(Some(200), Some(br#"{"reason_code":""}"#), false),
            ListProbeResult::Older
        );
        assert_eq!(
            classify_list_probe(
                Some(200),
                Some(br#"{"protocol_version":1,"generation":"","revision":1}"#),
                false
            ),
            ListProbeResult::Retry
        );
        assert_eq!(
            classify_list_probe(
                Some(200),
                Some(
                    br#"{"protocol_version":1,"generation":"g","revision":1,"unread_total":null}"#
                ),
                false
            ),
            ListProbeResult::Retry
        );

        for code in LOCKED_REASON_CODES {
            let body = format!(r#"{{"reason_code":"{code}"}}"#);
            assert_eq!(
                classify_list_probe(Some(401), Some(body.as_bytes()), false),
                ListProbeResult::Locked,
                "{code}"
            );
            assert_eq!(
                classify_list_probe(Some(403), Some(body.as_bytes()), false),
                ListProbeResult::Locked,
                "{code}"
            );
            assert_eq!(
                classify_list_probe(Some(200), Some(body.as_bytes()), false),
                ListProbeResult::Locked,
                "{code}"
            );
        }

        let list = classify_list_probe(
            Some(200),
            Some(br#"{"protocol_version":1,"generation":"gen1","revision":12,"extra":true}"#),
            false,
        );
        let meta = list.list_meta().expect("needs ready");
        assert_eq!(
            meta,
            ListMeta {
                generation: "gen1".into(),
                revision: 12,
                unread_total: 0
            }
        );
        assert_eq!(
            classify_ready_probe(
                meta.clone(),
                Some(200),
                Some(br#"{"protocol_version":1}"#),
                false
            ),
            ProbeResult::Ready {
                generation: "gen1".into(),
                revision: 12,
                unread_total: 0
            }
        );
        assert_eq!(
            classify_ready_probe(meta.clone(), Some(200), Some(b"<html>"), false),
            ProbeResult::ApiOnly
        );
        assert_eq!(
            classify_ready_probe(meta.clone(), Some(404), None, true),
            ProbeResult::ApiOnly
        );
        assert_eq!(
            classify_ready_probe(
                meta.clone(),
                Some(200),
                Some(br#"{"protocol_version":2}"#),
                false
            ),
            ProbeResult::ApiOnly
        );
        assert_eq!(
            classify_ready_probe(meta.clone(), Some(200), None, true),
            ProbeResult::Retry
        );
        assert_eq!(
            classify_ready_probe(meta.clone(), Some(423), None, false),
            ProbeResult::Locked
        );
        assert_eq!(
            classify_ready_probe(meta, Some(403), None, false),
            ProbeResult::Denied
        );
    }

    #[test]
    fn wire_parsers_enforce_v1_stamping_nesting_and_forward_compat() {
        let collection_json = format!(
            r#"{{
                "protocol_version": 1,
                "generation": "gen1",
                "revision": 50,
                "total": 1,
                "unread_total": 1,
                "cursor": null,
                "future_field": "ok",
                "items": [{{
                    "id": "{ID_A}",
                    "kind": "access",
                    "title": "Device asked",
                    "body": "Review it",
                    "created_at": "2026-12-14T10:00:00Z",
                    "target": "/app/network?highlight={ID_B}",
                    "state": "event",
                    "read": false,
                    "viewed_at": null,
                    "revision": 1,
                    "attention_revision": 0,
                    "extra_item_field": 42
                }}]
            }}"#
        );
        let page = parse_collection(collection_json.as_bytes()).expect("collection");
        assert_eq!(page.revision, 50);
        assert_eq!(page.items[0].feed_revision, 50);
        assert_eq!(page.items[0].content_revision, Some(1));
        assert_eq!(
            page.items[0].target.as_deref(),
            Some(format!("/app/network?highlight={ID_B}").as_str())
        );

        let changes_json = format!(
            r#"{{
                "protocol_version": 1,
                "generation": "gen1",
                "revision": 51,
                "unread_total": 1,
                "reset": false,
                "items": [
                    {{"id": "{ID_A}", "revision": 51, "op": "upsert", "alert": true}},
                    {{"id": "{ID_B}", "revision": 50, "op": "cancel"}}
                ]
            }}"#
        );
        let batch = parse_changes(changes_json.as_bytes()).expect("changes");
        assert!(!batch.sealed_notice_links);
        assert_eq!(batch.items[0].op, ChangeOp::Upsert);
        assert!(batch.items[0].alert);
        assert_eq!(batch.items[1].op, ChangeOp::Cancel);

        let detail_json = format!(
            r#"{{
                "protocol_version": 1,
                "generation": "gen1",
                "revision": 51,
                "unread_total": 1,
                "item": {{
                    "id": "{ID_A}",
                    "kind": "disk",
                    "title": "Disk low",
                    "body": "Free space",
                    "created_at": "2026-12-14T10:00:00Z",
                    "target": "/app/settings#storage",
                    "state": "active",
                    "read": false,
                    "viewed_at": null,
                    "revision": 2,
                    "attention_revision": 0
                }}
            }}"#
        );
        let detail = parse_detail(detail_json.as_bytes(), ID_A).expect("detail");
        assert_eq!(detail.alert, None);
        assert_eq!(detail.target.as_deref(), Some("/app/settings#storage"));
        assert_eq!(detail.collection_revision, Some(51));

        // Reject bare unnested detail, ID mismatch, invalid expected_id, non-integer versions/revisions, wrong optional types.
        let bare_detail = format!(
            r#"{{"protocol_version":1,"generation":"gen1","id":"{ID_A}","title":"t","body":"b","state":"event","read":false}}"#
        );
        assert_eq!(
            parse_detail(bare_detail.as_bytes(), ID_A),
            Err(ParseError::MissingField("item"))
        );
        assert_eq!(
            parse_detail(detail_json.as_bytes(), ID_B),
            Err(ParseError::IdMismatch)
        );
        let bad_id_detail = r#"{"protocol_version":1,"generation":"gen1","item":{"id":"bad","title":"t","body":"b","state":"event","read":false}}"#;
        assert_eq!(
            parse_detail(bad_id_detail.as_bytes(), "bad"),
            Err(ParseError::InvalidId)
        );

        for bad in [
            r#"{"protocol_version":1.0,"generation":"g","revision":1,"items":[]}"#,
            r#"{"protocol_version":"1","generation":"g","revision":1,"items":[]}"#,
            r#"{"protocol_version":true,"generation":"g","revision":1,"items":[]}"#,
            r#"{"protocol_version":1,"generation":"g","revision":1.0,"items":[]}"#,
            r#"{"protocol_version":1,"generation":"g","revision":1,"unread_total":"2","items":[]}"#,
            r#"{"protocol_version":1,"generation":"g","revision":1,"unread_total":null,"items":[]}"#,
        ] {
            assert!(
                parse_collection(bad.as_bytes()).is_err(),
                "collection: {bad}"
            );
            assert!(parse_changes(bad.as_bytes()).is_err(), "changes: {bad}");
        }
        assert!(parse_collection(format!(r#"{{"protocol_version":1,"generation":"g","revision":1,"items":[{{"id":"{ID_A}","title":123,"state":"event","read":false}}]}}"#).as_bytes()).is_err());
        assert!(parse_changes(format!(r#"{{"protocol_version":1,"generation":"g","revision":1,"items":[{{"id":"{ID_A}","revision":1,"op":"upsert","alert":"true"}}]}}"#).as_bytes()).is_err());
        assert!(parse_changes(format!(r#"{{"protocol_version":1,"generation":"g","revision":1,"items":[{{"id":"{ID_A}","revision":1,"op":"unknown"}}]}}"#).as_bytes()).is_err());
        assert!(parse_detail(format!(r#"{{"protocol_version":1.0,"generation":"g","item":{{"id":"{ID_A}","title":"t","body":"b","state":"event","read":false}}}}"#).as_bytes(), ID_A).is_err());
    }

    #[test]
    fn device_post_classification_covers_permanent_older_readonly_and_retry() {
        assert_eq!(
            classify_device_post(Some(200), Some(format!(r#"{{"id":"{ID_A}"}}"#).as_bytes())),
            DevicePostOutcome::Synced {
                id: ID_A.to_owned()
            }
        );
        assert_eq!(
            classify_device_post(Some(200), Some(br#"{"id":"bad"}"#)),
            DevicePostOutcome::Retry
        );
        assert_eq!(
            classify_device_post(Some(410), None),
            DevicePostOutcome::Deleted
        );
        assert_eq!(
            classify_device_post(Some(404), None),
            DevicePostOutcome::OlderJournal
        );
        assert_eq!(
            classify_device_post(Some(405), None),
            DevicePostOutcome::OlderJournal
        );
        assert_eq!(
            classify_device_post(Some(405), Some(br#"{"reason_code":"read_only"}"#)),
            DevicePostOutcome::Retry
        );
        assert_eq!(
            classify_device_post(Some(400), None),
            DevicePostOutcome::PermanentDrop
        );
        assert_eq!(
            classify_device_post(
                Some(403),
                Some(br#"{"reason_code":"linked_device_required"}"#)
            ),
            DevicePostOutcome::PermanentDrop
        );
        assert_eq!(
            classify_device_post(Some(403), Some(br#"{"reason_code":"dashboard_locked"}"#)),
            DevicePostOutcome::Retry
        );
        assert_eq!(
            classify_device_post(Some(409), None),
            DevicePostOutcome::PermanentDrop
        );
        assert_eq!(
            classify_device_post(Some(401), None),
            DevicePostOutcome::Retry
        );
        assert_eq!(
            classify_device_post(Some(423), None),
            DevicePostOutcome::Retry
        );
        assert_eq!(
            classify_device_post(Some(503), None),
            DevicePostOutcome::Retry
        );
        assert_eq!(classify_device_post(None, None), DevicePostOutcome::Retry);
    }
}
