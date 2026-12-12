// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use super::transport::{Error, digest};
use serde_json::Value;
use std::{
    fs::File,
    io::{ErrorKind, Read, Write},
    path::{Path, PathBuf},
};

/// Stored under the app's private directory for one paired identity. Join
/// the single worker before clearing this directory on a pairing change.
pub struct Checkpoint(PathBuf, Option<local::Directory>);

fn validate(v: &Value) -> Result<(), Error> {
    if v.as_object().is_none_or(|m| m.len() != 3) {
        return Err(Error::InvalidReply);
    }
    digest(&v["run"])?;
    digest(&v["review_id"])?;
    digest(&v["fingerprint"])?;
    Ok(())
}

const NAME: &str = "takeout-photos.json";
const TMP: &str = "takeout-photos.tmp";

#[cfg(unix)]
mod local {
    use super::*;
    use rustix::fs::{AtFlags, Mode, OFlags, open, openat, renameat, unlinkat};
    use std::io::Result;

    pub(super) struct Directory(File);
    impl Directory {
        pub fn pin(path: &Path) -> Result<Self> {
            use std::path::Component;
            #[cfg(target_os = "macos")]
            let normalized = ["/var", "/tmp"].iter().find_map(|prefix| {
                path.strip_prefix(prefix)
                    .ok()
                    .map(|rest| Path::new("/private").join(&prefix[1..]).join(rest))
            });
            #[cfg(target_os = "macos")]
            let path = normalized.as_deref().unwrap_or(path);
            if !path.is_absolute() {
                return Err(ErrorKind::InvalidInput.into());
            }
            let flags = OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC | OFlags::RDONLY;
            let mut file = open("/", flags, Mode::empty())?;
            for component in path.components().skip(1) {
                let Component::Normal(name) = component else {
                    return Err(ErrorKind::InvalidInput.into());
                };
                file = openat(&file, name, flags, Mode::empty())?;
            }
            Ok(Self(file.into()))
        }
        pub fn current(&self, path: &Path) -> Result<bool> {
            use std::os::unix::fs::MetadataExt;
            let a = self.0.metadata()?;
            let b = Self::pin(path)?.0.metadata()?;
            Ok((a.dev(), a.ino()) == (b.dev(), b.ino()))
        }
        pub fn reader(&self) -> Result<File> {
            Ok(openat(
                &self.0,
                NAME,
                OFlags::NOFOLLOW | OFlags::CLOEXEC | OFlags::NONBLOCK | OFlags::RDONLY,
                Mode::empty(),
            )?
            .into())
        }
        pub fn create(&self) -> Result<File> {
            Ok(openat(
                &self.0,
                TMP,
                OFlags::NOFOLLOW | OFlags::CLOEXEC | OFlags::CREATE | OFlags::EXCL | OFlags::WRONLY,
                Mode::RUSR | Mode::WUSR,
            )?
            .into())
        }
        pub fn commit(&self) -> Result<()> {
            renameat(&self.0, TMP, &self.0, NAME)?;
            self.0.sync_all()
        }
        pub fn remove(&self, name: &str) -> Result<()> {
            Ok(unlinkat(&self.0, name, AtFlags::empty())?)
        }
    }
}

#[cfg(windows)]
mod local {
    use super::*;
    use std::{
        fs::{self, OpenOptions},
        io::Result,
        os::windows::fs::{MetadataExt, OpenOptionsExt},
    };
    use windows_sys::Win32::Storage::FileSystem::*;
    pub(super) struct Directory(PathBuf, Vec<File>);
    fn checked(path: &Path, dir: bool) -> Result<File> {
        let mut flags = FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_OPEN_NO_RECALL;
        if dir {
            flags |= FILE_FLAG_BACKUP_SEMANTICS;
        }
        let file = OpenOptions::new()
            .read(true)
            .share_mode(FILE_SHARE_READ | FILE_SHARE_WRITE)
            .custom_flags(flags)
            .open(path)?;
        let meta = file.metadata()?;
        if meta.is_dir() != dir
            || meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
            || solstone_folder_sync::files::is_placeholder(&meta)
        {
            return Err(ErrorKind::InvalidData.into());
        }
        Ok(file)
    }
    impl Directory {
        pub fn pin(path: &Path) -> Result<Self> {
            if !path.is_absolute()
                || path
                    .components()
                    .any(|c| matches!(c, std::path::Component::ParentDir))
            {
                return Err(ErrorKind::InvalidInput.into());
            }
            let mut parents = Vec::new();
            for ancestor in path.ancestors().collect::<Vec<_>>().into_iter().rev() {
                parents.push(checked(ancestor, true)?);
            }
            Ok(Self(path.to_owned(), parents))
        }
        pub fn current(&self, path: &Path) -> Result<bool> {
            let current = Self::pin(path)?;
            if self.1.len() != current.1.len() {
                return Ok(false);
            }
            for (old, new) in self.1.iter().zip(&current.1) {
                let a = winapi_util::file::information(old)?;
                let b = winapi_util::file::information(new)?;
                if a.file_index() == 0
                    || a.file_index() != b.file_index()
                    || a.volume_serial_number() != b.volume_serial_number()
                {
                    return Ok(false);
                }
            }
            Ok(true)
        }
        pub fn reader(&self) -> Result<File> {
            checked(&self.0.join(NAME), false)
        }
        pub fn create(&self) -> Result<File> {
            OpenOptions::new()
                .create_new(true)
                .write(true)
                .open(self.0.join(TMP))
        }
        pub fn commit(&self) -> Result<()> {
            fs::rename(self.0.join(TMP), self.0.join(NAME))
        }
        pub fn remove(&self, name: &str) -> Result<()> {
            fs::remove_file(self.0.join(name))
        }
    }
}

fn remove(dir: &local::Directory, name: &str) -> Result<(), Error> {
    match dir.remove(name) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == ErrorKind::NotFound => Ok(()),
        Err(_) => Err(Error::Unavailable),
    }
}

impl Checkpoint {
    pub fn new(dir: &Path) -> Self {
        Self(dir.to_owned(), local::Directory::pin(dir).ok())
    }
    fn directory(&self) -> Result<&local::Directory, Error> {
        self.1
            .as_ref()
            .filter(|dir| dir.current(&self.0).unwrap_or(false))
            .ok_or(Error::Unavailable)
    }
    pub(super) fn available(&self) -> bool {
        self.directory().is_ok()
    }
    pub fn load(&self) -> Result<Value, Error> {
        let dir = self.directory()?;
        let reader = match dir.reader() {
            Ok(r) => r,
            Err(e) if e.kind() == ErrorKind::NotFound => return Ok(Value::Null),
            Err(_) => return Err(Error::Unavailable),
        };
        let meta = reader.metadata().map_err(|_| Error::Unavailable)?;
        if !meta.is_file() || meta.len() > 512 {
            return Err(Error::InvalidReply);
        }
        let value = serde_json::from_reader(reader.take(513)).map_err(|_| Error::InvalidReply)?;
        validate(&value)?;
        Ok(value)
    }
    pub fn save(&self, value: &Value) -> Result<(), Error> {
        if value.is_null() {
            return self.clear();
        }
        validate(value)?;
        let dir = self.directory()?;
        remove(dir, TMP)?;
        let write = || -> std::io::Result<()> {
            let mut file = dir.create()?;
            file.write_all(value.to_string().as_bytes())?;
            file.sync_all()?;
            drop(file);
            dir.commit()
        };
        write().map_err(|_| {
            let _ = remove(dir, TMP);
            Error::Unavailable
        })
    }

    pub fn clear(&self) -> Result<(), Error> {
        let dir = self.directory()?;
        let one = remove(dir, NAME);
        one.and(remove(dir, TMP))
    }
}

#[cfg(test)]
#[test]
fn replaced_pairing_directory_is_never_followed() {
    let root = tempfile::tempdir().unwrap();
    let path = root.path().join("pair");
    let moved = root.path().join("moved");
    std::fs::create_dir(&path).unwrap();
    let store = Checkpoint::new(&path);
    let value = serde_json::json!({"run":"a".repeat(64),"review_id":"b".repeat(64),"fingerprint":"c".repeat(64)});
    store.save(&value).unwrap();
    match std::fs::rename(&path, &moved) {
        Ok(()) => (),
        #[cfg(windows)]
        Err(e) if e.kind() == ErrorKind::PermissionDenied || e.raw_os_error() == Some(32) => return,
        Err(e) => panic!("{e}"),
    }
    let blocked = || {
        assert!(store.load().is_err());
        assert!(store.clear().is_err());
        assert!(store.save(&value).is_err());
        assert_eq!(Checkpoint::new(&moved).load().unwrap(), value);
    };
    std::fs::write(&path, []).unwrap();
    blocked();
    std::fs::remove_file(&path).unwrap();
    #[cfg(unix)]
    std::os::unix::fs::symlink(&moved, &path).unwrap();
    #[cfg(windows)]
    if std::os::windows::fs::symlink_dir(&moved, &path).is_err() {
        return;
    }
    blocked();
}

#[cfg(test)]
#[test]
fn substituted_ancestor_cannot_redirect_a_checkpoint() {
    let root = tempfile::tempdir().unwrap();
    let parent = root.path().join("local-import");
    let target = root.path().join("elsewhere");
    let leaf = parent.join("pair");
    std::fs::create_dir_all(&leaf).unwrap();
    std::fs::create_dir_all(target.join("pair")).unwrap();
    let sentinel = target.join("pair").join(NAME);
    std::fs::write(&sentinel, b"untouched").unwrap();
    let original = Checkpoint::new(&leaf);
    assert!(original.load().unwrap().is_null());
    match std::fs::rename(&parent, root.path().join("old")) {
        Ok(()) => (),
        #[cfg(windows)]
        Err(e) if e.kind() == ErrorKind::PermissionDenied || e.raw_os_error() == Some(32) => return,
        Err(e) => panic!("{e}"),
    }
    #[cfg(unix)]
    std::os::unix::fs::symlink(&target, &parent).unwrap();
    #[cfg(windows)]
    if std::os::windows::fs::symlink_dir(&target, &parent).is_err() {
        return;
    }
    let value = serde_json::json!({"run":"a".repeat(64),"review_id":"b".repeat(64),"fingerprint":"c".repeat(64)});
    for store in [original, Checkpoint::new(&leaf)] {
        assert!(store.load().is_err());
        assert!(store.clear().is_err());
        assert!(store.save(&value).is_err());
        assert_eq!(std::fs::read(&sentinel).unwrap(), b"untouched");
    }
}
