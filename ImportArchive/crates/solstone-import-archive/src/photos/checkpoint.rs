// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use super::transport::{Error, digest};
use serde_json::Value;
use std::{
    fs::{self, OpenOptions},
    io::{ErrorKind, Read, Write},
    path::{Path, PathBuf},
};

/// Stored under the app's private directory for one paired identity. Join
/// the single worker before clearing this directory on a pairing change.
pub struct Checkpoint(PathBuf);

fn validate(v: &Value) -> Result<(), Error> {
    if v.as_object().is_none_or(|m| m.len() != 2) {
        return Err(Error::InvalidReply);
    }
    digest(&v["run"])?;
    digest(&v["fingerprint"])?;
    Ok(())
}

fn remove(path: &Path) -> Result<(), Error> {
    match fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == ErrorKind::NotFound => Ok(()),
        Err(_) => Err(Error::Unavailable),
    }
}

impl Checkpoint {
    pub fn new(dir: &Path) -> Self {
        Self(dir.join("takeout-photos.json"))
    }
    pub fn load(&self) -> Result<Value, Error> {
        let meta = match fs::symlink_metadata(&self.0) {
            Ok(m) => m,
            Err(e) if e.kind() == ErrorKind::NotFound => return Ok(Value::Null),
            Err(_) => return Err(Error::Unavailable),
        };
        if !meta.is_file() || meta.len() > 512 {
            return Err(Error::InvalidReply);
        }
        let reader = fs::File::open(&self.0).map_err(|_| Error::Unavailable)?;
        let value = serde_json::from_reader(reader.take(513)).map_err(|_| Error::InvalidReply)?;
        validate(&value)?;
        Ok(value)
    }
    pub fn save(&self, value: &Value) -> Result<(), Error> {
        if value.is_null() {
            return self.clear();
        }
        validate(value)?;
        let tmp = self.0.with_extension("tmp");
        remove(&tmp)?;
        let mut open = OpenOptions::new();
        open.create_new(true).write(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            open.mode(0o600);
        }
        let write = || -> std::io::Result<()> {
            let mut file = open.open(&tmp)?;
            file.write_all(value.to_string().as_bytes())?;
            file.sync_all()?;
            drop(file);
            fs::rename(&tmp, &self.0)?;
            #[cfg(unix)]
            fs::File::open(self.0.parent().unwrap())?.sync_all()?;
            Ok(())
        };
        write().map_err(|_| {
            let _ = remove(&tmp);
            Error::Unavailable
        })
    }

    pub fn clear(&self) -> Result<(), Error> {
        let one = remove(&self.0);
        let two = remove(&self.0.with_extension("tmp"));
        one.and(two)
    }
}
