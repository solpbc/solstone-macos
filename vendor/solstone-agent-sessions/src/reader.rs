// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use super::{Agent, digest};
use jiff::Timestamp;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{
    collections::{HashMap, HashSet},
    io::{self, BufRead, Read},
};

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub(crate) struct Turn {
    pub id: String,
    #[serde(skip)]
    pub alias: Option<String>,
    pub thread: String,
    pub ms: i64,
    pub input: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reply: Option<String>,
    /// The id the attached reply has, or would have, when it is a session's
    /// last reply sent alone.
    #[serde(skip)]
    pub context: Option<String>,
}

fn text_blocks(value: &Value, kind: &str) -> Option<String> {
    if let Some(s) = value.as_str() {
        return Some(s.to_owned());
    }
    let texts: Vec<_> = value
        .as_array()?
        .iter()
        .filter(|p| p["type"] == kind)
        .filter_map(|p| p["text"].as_str())
        .collect();
    (!texts.is_empty()).then(|| texts.join("\n"))
}
fn instant(row: &Value) -> Option<i64> {
    Some(
        row["timestamp"]
            .as_str()?
            .parse::<Timestamp>()
            .ok()?
            .as_millisecond(),
    )
}
fn turn(thread: &str, id: &str, ms: i64, input: String, reply: Option<String>) -> Option<Turn> {
    if thread.is_empty() || id.is_empty() || input.trim().is_empty() {
        return None;
    }
    Some(Turn {
        id: digest(id),
        alias: None,
        thread: digest(thread),
        ms,
        input,
        reply,
        context: None,
    })
}
// A session's last reply, which no typed prompt follows. Its id is the
// context of a prompt that later answers it, so it is never stored twice.
fn last(thread: &str, id: &str, ms: i64, reply: &str) -> Option<Turn> {
    if thread.is_empty() || reply.trim().is_empty() {
        return None;
    }
    Some(Turn {
        id: digest(id),
        alias: None,
        thread: digest(thread),
        ms,
        input: String::new(),
        reply: Some(reply.to_owned()),
        context: Some(digest(id)),
    })
}

// A branch inherits the nearest visible answer until an owner turn consumes it.
// Keep a link for tool and attachment rows without retaining their contents.
#[derive(Default)]
struct Claude {
    interactive: Option<bool>,
    parents: HashMap<String, (String, Option<String>, bool)>,
    messages: HashMap<String, String>,
    times: HashMap<String, i64>,
    last: Option<String>,
    session: Option<String>,
    // Rows that became an owner's typed turn, and rows where the owner
    // interrupted the agent.
    owned: HashSet<String>,
    breaks: HashSet<String>,
    // The turn is waiting on a tool, so it has not ended.
    open: bool,
    retained: usize,
}
impl Claude {
    fn push(&mut self, r: &Value) -> Option<Turn> {
        let entry = r["entrypoint"].as_str();
        if let Some(e) = entry {
            self.interactive
                .get_or_insert(matches!(e, "cli" | "claude-vscode" | "claude-desktop"));
        }
        if self.interactive == Some(false) || r["isSidechain"] == true || r.get("agentId").is_some()
        {
            return None;
        }
        let uuid = r["uuid"].as_str()?;
        let parent = r["parentUuid"]
            .as_str()
            .or_else(|| r["logicalParentUuid"].as_str())
            .unwrap_or("");
        if entry.is_some_and(|s| s.starts_with("sdk"))
            || matches!(r["turnOrigin"].as_str(), Some("sdk" | "scheduled"))
            || r["promptSource"] == "sdk"
        {
            self.parents
                .insert(uuid.to_owned(), (String::new(), None, true));
            self.last = Some(uuid.to_owned());
            return None;
        }
        let m = &r["message"];
        let human = r["type"] == "user"
            && r["origin"]["kind"] == "human"
            && r["isCompactSummary"] != true
            && r["isMeta"] != true;
        let mut answer = None;
        // An error or limit notice is not the agent's reply.
        let synthetic = r["isApiErrorMessage"] == true || m["model"] == "<synthetic>";
        if r["type"] == "user"
            && text_blocks(&m["content"], "text")
                .is_some_and(|s| s.starts_with("[Request interrupted by user"))
        {
            self.breaks.insert(uuid.to_owned());
        }
        let has = |kind: &str| {
            m["content"]
                .as_array()
                .is_some_and(|a| a.iter().any(|x| x["type"] == kind))
        };
        if (r["type"] == "assistant" && !synthetic && has("tool_use"))
            || (r["type"] == "user" && has("tool_result"))
        {
            self.open = true;
        } else if r["type"] == "assistant" && !synthetic && has("text") {
            self.open = false;
        }
        // A turn that ends on an error notice did not finish.
        if r["type"] == "assistant" && r["isApiErrorMessage"] == true {
            self.breaks.insert(uuid.to_owned());
        }
        if r["type"] == "assistant"
            && !synthetic
            && let Some(s) = text_blocks(&m["content"], "text")
        {
            self.retained += s.len();
            let key = m["id"].as_str().unwrap_or(uuid).to_owned();
            let buf = self.messages.entry(key.clone()).or_default();
            if !buf.is_empty() {
                buf.push('\n')
            }
            buf.push_str(&s);
            if let Some(ms) = instant(r) {
                self.times.insert(key.clone(), ms);
            }
            answer = Some(key)
        }
        self.parents
            .insert(uuid.to_owned(), (parent.to_owned(), answer, human));
        self.last = Some(uuid.to_owned());
        if let Some(s) = r["sessionId"].as_str() {
            self.session = Some(s.to_owned());
        }
        if !human
            || self.interactive != Some(true)
            || entry.is_some_and(|x| x.starts_with("sdk"))
            || r["isMeta"] == true
            || r["isCompactSummary"] == true
            || r.get("toolUseResult").is_some()
            || matches!(r["turnOrigin"].as_str(), Some("sdk" | "scheduled"))
            || !matches!(r["promptSource"].as_str(), None | Some("typed" | "queued"))
            || m["content"]
                .as_array()
                .is_some_and(|a| a.iter().any(|x| x["type"] == "tool_result"))
        {
            return None;
        }
        let mut input = text_blocks(&m["content"], "text")?;
        if input.starts_with("<command-message>") {
            let field = |key: &str| {
                input
                    .split_once(&format!("<{key}>"))
                    .and_then(|(_, s)| s.split_once(&format!("</{key}>")))
                    .map(|(s, _)| s)
            };
            let cmd = field("command-name")?;
            input = match field("command-args") {
                Some(args) if !args.is_empty() => format!("{cmd} {args}"),
                _ => cmd.to_owned(),
            };
        }
        let thread = r["sessionId"].as_str()?;
        let found = self.answer(parent);
        let reply = found.and_then(|key| self.messages.get(key).cloned());
        let context = found.map(|key| digest(&format!("final/{key}")));
        let mut item = turn(thread, uuid, instant(r)?, input, reply)?;
        item.context = context;
        self.owned.insert(uuid.to_owned());
        Some(item)
    }
    // The nearest answer at or above a row, before any owner turn.
    fn answer<'a>(&'a self, mut prior: &'a str) -> Option<&'a String> {
        for _ in 0..self.parents.len() {
            let (next, key, stop) = self.parents.get(prior)?;
            if *stop {
                return None;
            }
            if key.is_some() {
                return key.as_ref();
            }
            prior = next;
        }
        None
    }
    // The last reply answers the owner's typed prompt when nothing else
    // started its turn and the owner did not interrupt it.
    fn trailing(&self) -> Option<Turn> {
        if self.interactive != Some(true) || self.open {
            return None;
        }
        let mut prior = self.last.as_deref()?;
        let mut found = None;
        for _ in 0..self.parents.len() {
            let (next, key, stop) = self.parents.get(prior)?;
            if *stop {
                if !self.owned.contains(prior) {
                    return None;
                }
                let key = found?;
                return last(
                    self.session.as_deref()?,
                    &format!("final/{key}"),
                    *self.times.get(key)?,
                    self.messages.get(key)?,
                );
            }
            if found.is_none() {
                if self.breaks.contains(prior) {
                    return None;
                }
                found = key.as_ref();
            }
            prior = next;
        }
        None
    }
}

#[derive(Default)]
pub(crate) struct Codex {
    thread: Option<String>,
    final_text: Option<(String, Option<i64>)>,
    latest: Option<(String, Option<i64>)>,
    ordinal: usize,
    counterpart: Option<(bool, String, i64, Option<String>)>,
    turn: Option<String>,
    replace: bool,
    // The owner stopped the last turn.
    aborted: bool,
    // The turn is waiting on a tool, so it has not ended.
    open: bool,
}
impl Codex {
    fn push(&mut self, r: &Value) -> Option<Turn> {
        let p = &r["payload"];
        if r["type"] == "session_meta" {
            if self.thread.as_deref() != p["id"].as_str() || !p["forked_from_id"].is_null() {
                *self = Self::default();
            }
            if matches!(p["source"].as_str(), Some("cli" | "vscode"))
                && (p["thread_source"].is_null() || p["thread_source"] == "user")
                && p["originator"] != "codex_exec"
                && p["parent_thread_id"].is_null()
            {
                self.thread = p["id"].as_str().map(str::to_owned);
            } else {
                *self = Self::default();
            }
            return None;
        }
        self.replace = false;
        let thread = self.thread.as_deref()?;
        if r["type"] == "turn_context" || p["type"] == "task_started" {
            self.turn = p["turn_id"].as_str().map(str::to_owned);
        }
        if r["type"] == "event_msg" && p["type"] == "turn_aborted" {
            self.aborted = true;
            return None;
        }
        if r["metadata"]["inherited_user_message"] == true
            || p["metadata"]["inherited_user_message"] == true
        {
            return None;
        }
        if r["type"] == "response_item"
            && p["type"]
                .as_str()
                .is_some_and(|t| t.ends_with("_call") || t.ends_with("_call_output"))
        {
            self.open = true;
        }
        if r["type"] == "response_item" && p["type"] == "message" && p["role"] == "assistant" {
            self.counterpart = None;
            self.open = false;
            let s = text_blocks(&p["content"], "output_text")?;
            self.aborted = false;
            if p["phase"] == "final_answer" {
                self.final_text = Some((s.clone(), instant(r)))
            }
            self.latest = Some((s, instant(r)));
            return None;
        }
        if r["type"] == "event_msg" && p["type"] == "agent_message" {
            self.counterpart = None;
            self.open = false;
            self.aborted = false;
            self.latest = p["message"].as_str().map(|s| (s.to_owned(), instant(r)));
            return None;
        }
        let event = r["type"] == "event_msg";
        let input = if r["type"] == "response_item" && p["type"] == "message" && p["role"] == "user"
        {
            let kinds =
                p["internal_chat_message_metadata_passthrough"]["content_item_kinds"].as_array()?;
            let parts = p["content"].as_array()?;
            if parts.len() != kinds.len() {
                return None;
            }
            parts
                .iter()
                .zip(kinds)
                .filter(|(a, k)| **k == "user.text" && a["type"] == "input_text")
                .filter_map(|(a, _)| a["text"].as_str())
                .collect::<Vec<_>>()
                .join("\n")
        } else if r["type"] == "event_msg" && p["type"] == "user_message" {
            p["message"].as_str()?.to_owned()
        } else if event && p["type"] == "item_completed" && p["item"]["type"] == "UserMessage" {
            p["item"]["content"]
                .as_array()?
                .iter()
                .filter(|x| x["type"] == "text")
                .filter_map(|x| x["text"].as_str())
                .collect::<Vec<_>>()
                .join("\n")
        } else {
            return None;
        };
        if input.trim().is_empty() {
            return None;
        }
        let ms = instant(r)?;
        let turn_key = p["turn_id"]
            .as_str()
            .or_else(|| r["turn_id"].as_str())
            .or(self.turn.as_deref())
            .map(str::to_owned);
        // Events may precede their typed item. The latter owns the receipt,
        // regardless of order. Distinct turns can repeat the very same text.
        let twin = self.counterpart.take().is_some_and(|(ev, text, at, key)| {
            ev != event
                && text == input
                && match (&key, &turn_key) {
                    (Some(a), Some(b)) => a == b,
                    _ => ms.abs_diff(at) <= 1000,
                }
        });
        if twin && event {
            return None;
        }
        self.replace = twin;
        if !twin {
            self.counterpart = Some((event, input.clone(), ms, turn_key));
            self.ordinal += 1;
        }
        let identity = p["id"]
            .as_str()
            .or_else(|| p["item"]["id"].as_str())
            .or_else(|| p["client_id"].as_str());
        let id = match identity {
            Some(id) => format!("{thread}/{id}"),
            None => format!("{thread}/{ms}/{}/{}", self.ordinal, digest(&input)),
        };
        let found = self.final_text.take().or(self.latest.take());
        let context = found.as_ref().map(|answer| digest(&Self::key(answer)));
        let mut item = turn(thread, &id, ms, input, found.map(|(text, _)| text))?;
        item.context = context;
        Some(item)
    }
    // No thread: a forked rollout copies the answers it started from.
    fn key((text, ms): &(String, Option<i64>)) -> String {
        format!("final/{}/{}", ms.unwrap_or(-1), digest(text))
    }
    pub(crate) fn trailing(&self) -> Option<Turn> {
        if self.aborted || self.open {
            return None;
        }
        let thread = self.thread.as_deref()?;
        let answer = self.final_text.as_ref().or(self.latest.as_ref())?;
        last(thread, &Self::key(answer), answer.1?, &answer.0)
    }
}

#[cfg(test)]
pub(crate) fn read<R: BufRead>(
    reader: R,
    agent: Agent,
    history: Option<(&HashSet<String>, i64)>,
) -> io::Result<Vec<Turn>> {
    read_part(reader, agent, history, &mut Codex::default()).map(|(rows, _)| rows)
}

#[cfg(test)]
pub(crate) fn read_part<R: BufRead>(
    reader: R,
    agent: Agent,
    history: Option<(&HashSet<String>, i64)>,
    codex: &mut Codex,
) -> io::Result<(Vec<Turn>, Option<Turn>)> {
    read_part_until(reader, agent, history, codex, None)
}

pub(crate) fn read_part_until<R: BufRead>(
    mut reader: R,
    agent: Agent,
    history: Option<(&HashSet<String>, i64)>,
    codex: &mut Codex,
    through: Option<i64>,
) -> io::Result<(Vec<Turn>, Option<Turn>)> {
    let mut claude = Claude::default();
    let mut retained = 0usize;
    let mut rows: Vec<Turn> = Vec::new();
    let mut line = Vec::new();
    loop {
        line.clear();
        if reader
            .by_ref()
            .take(16 * 1024 * 1024 + 1)
            .read_until(b'\n', &mut line)?
            == 0
        {
            break;
        }
        if line.len() > 16 * 1024 * 1024 {
            return Err(io::ErrorKind::InvalidData.into());
        }
        if line.last() != Some(&b'\n') {
            break;
        }
        if line.iter().all(u8::is_ascii_whitespace) {
            continue;
        }
        let r: Value = serde_json::from_slice(&line).map_err(|_| io::ErrorKind::InvalidData)?;
        if through.is_some_and(|limit| instant(&r).is_some_and(|ms| ms > limit)) {
            continue;
        }
        let item = if let Some((covered, before)) = history {
            let Some(ms) = r["timestamp"].as_i64() else {
                continue;
            };
            if r["entrypoint"]
                .as_str()
                .is_some_and(|s| s.starts_with("sdk"))
                || r["turnOrigin"] == "sdk"
                || r["promptSource"] == "sdk"
            {
                continue;
            }
            let session = r["sessionId"].as_str().unwrap_or("history");
            if ms >= before || covered.contains(&digest(session)) {
                continue;
            }
            let Some(display) = r["display"].as_str() else {
                continue;
            };
            let mut input = display.to_owned();
            if let Some(parts) = r["pastedContents"].as_object() {
                for (n, value) in parts {
                    if value["type"] == "text"
                        && let Some(s) = value["content"].as_str()
                    {
                        let marker = format!("[Pasted text #{n}");
                        if let Some((first, rest)) = input.split_once(&marker)
                            && let Some((_, last)) = rest.split_once(']')
                        {
                            input = format!("{first}{s}{last}")
                        }
                    }
                }
            }
            turn(
                session,
                &format!("{session}/{ms}/{}", digest(&input)),
                ms,
                input,
                None,
            )
        } else {
            match agent {
                Agent::ClaudeCode => claude.push(&r),
                Agent::Codex => codex.push(&r),
            }
        };
        if claude.retained > 64 * 1024 * 1024 || claude.parents.len() > 250_000 {
            return Err(io::ErrorKind::InvalidData.into());
        }
        if claude.interactive == Some(false)
            || (agent == Agent::Codex && r["type"] == "session_meta" && codex.thread.is_none())
        {
            break;
        }
        if let Some(mut item) = item {
            if codex.replace {
                // A twin in the preceding segment is already queued under
                // its event identity. It needs no second delivery.
                let Some(event) = rows.pop() else { continue };
                item.alias = Some(event.id);
                item.reply = event.reply;
                item.context = event.context;
            }
            retained += item.input.len() + item.reply.as_ref().map_or(0, String::len) + 256;
            if retained > 64 * 1024 * 1024 {
                return Err(io::ErrorKind::InvalidData.into());
            }
            rows.push(item)
        }
    }
    let trailing = match (history, agent) {
        (Some(_), _) => None,
        (None, Agent::ClaudeCode) => claude.trailing(),
        (None, Agent::Codex) => codex.trailing(),
    };
    Ok((rows, trailing))
}
