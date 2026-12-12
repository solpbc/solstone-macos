// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#![forbid(unsafe_code)]

mod chosen;
mod directory;
pub mod discovery;
mod listing;
pub mod photos;

pub use chosen::{ChosenZip, Locator, Member};
pub use listing::{Listing, inspect};

use std::fs::File;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Error {
    Unreadable,
    Changed,
    Invalid,
    Unsupported,
    Limit,
    Cancelled,
    Output,
}
type Result<T> = std::result::Result<T, Error>;

fn check(cancel: &dyn Fn() -> bool) -> Result<()> {
    if cancel() {
        Err(Error::Cancelled)
    } else {
        Ok(())
    }
}

trait Input {
    fn length(&self) -> Result<u64>;
    fn at(&self, offset: u64, dst: &mut [u8]) -> Result<usize>;
}

impl Input for File {
    fn length(&self) -> Result<u64> {
        let meta = self.metadata().map_err(|_| Error::Unreadable)?;
        if !meta.is_file() {
            return Err(Error::Unsupported);
        }
        Ok(meta.len())
    }

    fn at(&self, offset: u64, dst: &mut [u8]) -> Result<usize> {
        #[cfg(unix)]
        let read = std::os::unix::fs::FileExt::read_at(self, dst, offset);
        #[cfg(windows)]
        let read = std::os::windows::fs::FileExt::seek_read(self, dst, offset);
        read.map_err(|_| Error::Unreadable)
    }
}

struct Source<'a> {
    input: &'a dyn Input,
    len: u64,
    cancel: &'a dyn Fn() -> bool,
}

impl Source<'_> {
    fn verify(&self) -> Result<()> {
        check(self.cancel)?;
        if self.input.length()? != self.len {
            return Err(Error::Changed);
        }
        Ok(())
    }

    fn fill(&self, mut pos: u64, mut buf: &mut [u8]) -> Result<()> {
        if buf.len() as u64 > self.len.saturating_sub(pos) {
            return Err(Error::Invalid);
        }
        while !buf.is_empty() {
            check(self.cancel)?;
            let size = buf.len().min(65536);
            let n = self.input.at(pos, &mut buf[..size])?;
            if n == 0 {
                return Err(Error::Changed);
            }
            pos += n as u64;
            buf = &mut buf[n..];
        }
        Ok(())
    }
    fn block<const N: usize>(&self, offset: u64) -> Result<[u8; N]> {
        let mut b = [0; N];
        self.fill(offset, &mut b)?;
        Ok(b)
    }
}

#[cfg(test)]
mod tests;
