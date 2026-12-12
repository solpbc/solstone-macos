// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! Synchronous paired exchange on the caller's blocking import worker.
use super::{Counts, Host, Inventory, Preview, ScanError};
use base64::{Engine, engine::general_purpose::STANDARD};
use serde::Deserialize;
use serde_json::{Value, json};
use std::collections::BTreeSet;

pub const PATH: &str = "/app/devices/takeout-photos";
pub const MAX_REPLY: usize = 2 * 1024 * 1024;
pub const MAX_REQUEST: usize = 4 * 1024 * 1024;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Error {
    Cancelled,
    Unsupported,
    InvalidReply,
    Unavailable,
    Changed,
    Limit,
    Conflict,
    Expired,
    Scan(ScanError),
}

impl From<ScanError> for Error {
    fn from(e: ScanError) -> Self {
        match e {
            ScanError::Cancelled => Self::Cancelled,
            ScanError::Changed => Self::Changed,
            ScanError::Limit => Self::Limit,
            _ => Self::Scan(e),
        }
    }
}

pub fn response(status: u16, bytes: &[u8]) -> Result<Value, Error> {
    match status {
        200 if bytes.len() <= MAX_REPLY => {
            serde_json::from_slice(bytes).map_err(|_| Error::InvalidReply)
        }
        200 | 413 => Err(Error::Limit),
        404 => Err(Error::Unsupported),
        409 => Err(Error::Conflict),
        410 => Err(Error::Expired),
        _ => Err(Error::Unavailable),
    }
}

pub(super) fn digest(value: &Value) -> Result<&str, Error> {
    value
        .as_str()
        .filter(|s| {
            s.len() == 64
                && s.bytes()
                    .all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase())
        })
        .ok_or(Error::InvalidReply)
}

#[derive(Deserialize, Clone, Debug, Default, PartialEq, Eq)]
struct Summary {
    selected: usize,
    days: usize,
    pending: Vec<usize>,
    import_id: Option<String>,
    complete: bool,
    received: usize,
    linked: usize,
    left_out: usize,
    suppressed: usize,
}

impl Summary {
    fn parse(value: Value, total: usize) -> Result<Self, Error> {
        let s: Self = serde_json::from_value(value).map_err(|_| Error::InvalidReply)?;
        let delivered = [
            s.received,
            s.linked,
            s.left_out,
            s.suppressed,
            s.pending.len(),
        ]
        .into_iter()
        .try_fold(0usize, usize::checked_add);
        if s.selected > total
            || delivered != Some(s.selected)
            || s.days > s.selected
            || (s.selected > 0 && s.days == 0)
            || s.pending.iter().any(|i| *i >= total)
            || !s.pending.windows(2).all(|w| w[0] < w[1])
            || (s.complete && !s.pending.is_empty())
        {
            return Err(Error::InvalidReply);
        }
        Ok(s)
    }
    fn progress(&self, phase: &str, remaining: usize) -> Value {
        json!({"kind":phase,"import_id":self.import_id,"selected_count":self.selected,"days_count":self.days,
            "pending_to_deliver":remaining, "received":self.received, "linked":self.linked,
            "left_out":self.left_out,"suppressed_at_receipt":self.suppressed})
    }
}

// A checkpoint without matching durable history cannot be resumed.
fn history_error(error: Error) -> Error {
    if error == Error::Expired {
        Error::InvalidReply
    } else {
        error
    }
}

fn post(
    host: &dyn Host,
    run: Option<&str>,
    review_id: Option<&str>,
    action: Value,
) -> Result<Value, Error> {
    let body = json!({"version":2,"run":run,"review_id":review_id,"action":action});
    host.request(json!({"op":"post","body":body}))
}

pub(super) fn progress(host: &dyn Host, state: Value) -> Result<(), Error> {
    host.request(json!({"op":"progress","state":state}))
        .map(|_| ())
}

pub(super) fn ready(host: &dyn Host) -> Result<Value, Error> {
    if host.cancelled() {
        return Err(Error::Cancelled);
    }
    let prepared = host.request(json!({"op":"prepare"}))?;
    let cap = &prepared["capability"];
    if !crate::discovery::dashboard_photos(cap) {
        return Err(Error::Unsupported);
    }
    Ok(prepared["resume"].clone())
}

pub(super) struct Transfer<'a> {
    host: &'a dyn Host,
    run: String,
    review_id: String,
    total: usize,
    summary: Summary,
    stopped: bool,
}

impl Drop for Transfer<'_> {
    fn drop(&mut self) {
        if !self.stopped {
            let _ = post(
                self.host,
                Some(&self.run),
                Some(&self.review_id),
                json!({"op":"cancel"}),
            );
        }
    }
}

impl<'a> Transfer<'a> {
    fn call(&self, body: Value) -> Result<Value, Error> {
        if self.host.cancelled() {
            return Err(Error::Cancelled);
        }
        post(self.host, Some(&self.run), Some(&self.review_id), body)
    }

    pub(super) fn start<L>(
        host: &'a dyn Host,
        inventory: &Inventory<L>,
        resume: &Value,
        fingerprint: &str,
        archive: Option<bool>,
    ) -> Result<Self, Error> {
        let total = inventory.items.len();
        if total > 150_000 {
            return Err(Error::Limit);
        }
        if host.cancelled() {
            return Err(Error::Cancelled);
        }
        let previous = if resume.is_null() {
            None
        } else {
            if digest(&resume["fingerprint"])? != fingerprint {
                return Err(Error::Changed);
            }
            let token = digest(&resume["run"])?;
            match post(
                host,
                Some(token),
                Some(digest(&resume["review_id"])?),
                json!({"op":"cancel"}),
            ) {
                Err(Error::Expired) => (),
                Ok(v) if v["cancelled"] == true => (),
                Err(e) => return Err(e),
                _ => return Err(Error::InvalidReply),
            }
            Some(token)
        };
        let c = &inventory.counts;
        let local = json!({"duplicates":c.duplicates,"unsupported":c.unsupported,"unreadable":c.unreadable,
            "metadata_errors":c.metadata_errors,"trashed":c.trashed,"ambiguous":c.ambiguous,
            "input_kind":if archive.is_some(){"archives"}else{"folder"},"has_tgz":archive.unwrap_or(false)});
        let start = post(
            host,
            previous,
            None,
            json!({"op":"start","total":total,"fingerprint":fingerprint,"local":local}),
        )
        .map_err(history_error)?;
        let run = digest(&start["run"])?;
        let review_id = digest(&start["review_id"])?;
        if review_id == run
            || resume["review_id"] == review_id
            || previous.is_some_and(|token| token != run)
        {
            return Err(Error::InvalidReply);
        }
        let mut tx = Self {
            host,
            run: run.into(),
            review_id: review_id.into(),
            total,
            summary: Summary::default(),
            stopped: false,
        };
        if previous.is_some() {
            // Rotate the cleanup handle so another restart invalidates this review.
            tx.checkpoint(fingerprint)?;
        }
        for (n, chunk) in inventory.items.chunks(1024).enumerate() {
            let offset = n * 1024;
            let rows = chunk.iter().map(|i| &i.facts).collect::<Vec<_>>();
            let ack = tx.call(json!({"op":"batch","offset":offset,"rows":rows}))?;
            if ack["next"] != offset + chunk.len() {
                return Err(Error::InvalidReply);
            }
        }
        let offer = Summary::parse(tx.call(json!({"op":"seal"})).map_err(history_error)?, total)?;
        if previous.is_some() {
            if offer.selected == 0 || offer.import_id.as_ref().is_none_or(|id| id.len() != 15) {
                return Err(Error::InvalidReply);
            }
        } else if offer.pending.len() != offer.selected
            || offer.import_id.is_some()
            || offer.complete != (offer.selected == 0)
        {
            return Err(Error::InvalidReply);
        }
        tx.stopped = offer.selected == 0;
        tx.summary = offer;
        Ok(tx)
    }

    fn checkpoint(&self, fingerprint: &str) -> Result<(), Error> {
        self.host
            .request(json!({"op":"checkpoint","value":{"run":self.run,
            "review_id":self.review_id,"fingerprint":fingerprint}}))
            .map(|_| ())
    }

    pub(super) fn review(&mut self, counts: &Counts) -> Result<(), Error> {
        let mut state = self.summary.progress(
            if self.stopped {
                "completed"
            } else {
                "ready_to_review"
            },
            self.summary.pending.len(),
        );
        state["scanned_total"] = json!(self.total);
        state["local"] = json!(counts);
        state["review_id"] = json!(self.review_id);
        progress(self.host, state)?;
        if self.stopped {
            return Ok(());
        }
        let began = std::time::Instant::now();
        loop {
            let response = self.call(json!({"op":"status"}))?;
            match response["review"].as_str() {
                Some("waiting") if began.elapsed().as_secs() < 1800 => continue,
                Some("waiting") => return Err(Error::Expired),
                Some("cancelled") => return Err(Error::Cancelled),
                Some("approved") => (),
                _ => return Err(Error::InvalidReply),
            }
            let approved = Summary::parse(response, self.total)?;
            if self.summary.import_id.is_some() {
                if approved != self.summary {
                    return Err(Error::InvalidReply);
                }
            } else if approved.selected == 0
                || approved.pending.len() != approved.selected
                || approved.import_id.is_some()
                || approved.days > self.summary.days
                || approved
                    .pending
                    .iter()
                    .any(|i| self.summary.pending.binary_search(i).is_err())
            {
                return Err(Error::InvalidReply);
            }
            self.summary = approved;
            return Ok(());
        }
    }

    pub(super) fn claim(&mut self, fingerprint: &str) -> Result<Vec<usize>, Error> {
        if self.stopped {
            return Ok(vec![]);
        }
        ready(self.host)?;
        self.checkpoint(fingerprint)?;
        let confirmed = Summary::parse(
            self.call(json!({"op":"claim"})).map_err(history_error)?,
            self.total,
        )?;
        if self.summary.import_id.is_none() {
            self.summary.import_id = confirmed.import_id.clone();
        }
        if confirmed.import_id.as_ref().is_none_or(|s| s.len() != 15) || confirmed != self.summary {
            return Err(Error::InvalidReply);
        }
        let pending = std::mem::take(&mut self.summary.pending);
        progress(self.host, self.summary.progress("sending", pending.len()))?;
        Ok(pending)
    }

    pub(super) fn deliver(
        &mut self,
        ordinals: Vec<usize>,
        mut read: impl FnMut(usize) -> Result<Preview, Error>,
    ) -> Result<(), Error> {
        if self.stopped {
            return Ok(());
        }
        let pending: BTreeSet<_> = ordinals.into_iter().collect();
        for (index, &ordinal) in pending.iter().enumerate() {
            if self.host.cancelled() {
                return Err(Error::Cancelled);
            }
            let preview = read(ordinal)?;
            let ack=self.call(json!({"op":"copy","ordinal":ordinal,"original_sha256":preview.original_sha256,"jpeg":STANDARD.encode(preview.jpeg)}))?;
            if ack["ordinal"] != ordinal {
                return Err(Error::InvalidReply);
            }
            match ack["result"].as_str() {
                Some("received") => self.summary.received += 1,
                Some("linked") => self.summary.linked += 1,
                Some("left_out") => self.summary.left_out += 1,
                Some("suppressed") => self.summary.suppressed += 1,
                _ => return Err(Error::InvalidReply),
            }
            progress(
                self.host,
                self.summary.progress("sending", pending.len() - index - 1),
            )?;
        }
        self.summary.complete = true;
        let done = Summary::parse(self.call(json!({"op":"finish"}))?, self.total)?;
        if done != self.summary {
            return Err(Error::InvalidReply);
        }
        self.stopped = true;
        self.host.request(json!({"op":"checkpoint","value":null}))?;
        progress(self.host, done.progress("completed", 0))
    }
}
