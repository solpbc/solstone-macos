// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use super::*;
use solstone_folder_sync::files::is_placeholder;
use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
use windows_sys::Win32::Storage::FileSystem::*;

pub(super) fn identity(file: &File) -> Result<String> {
    let info = winapi_util::file::information(file).map_err(|_| "access")?;
    if info.file_index() == 0 {
        return Err("unsupported");
    }
    Ok(format!(
        "{}:{}",
        info.volume_serial_number(),
        info.file_index()
    ))
}
fn check(m: &std::fs::Metadata, dir: bool) -> Result<()> {
    if is_placeholder(m)
        || m.file_attributes()
            & (FILE_ATTRIBUTE_REPARSE_POINT
                | FILE_ATTRIBUTE_HIDDEN
                | FILE_ATTRIBUTE_SYSTEM
                | FILE_ATTRIBUTE_TEMPORARY)
            != 0
    {
        return Err("cloud");
    }
    if if dir { !m.is_dir() } else { !m.is_file() } {
        return Err("unsupported");
    }
    Ok(())
}
fn open(path: &Path, dir: bool) -> Result<File> {
    let meta = std::fs::symlink_metadata(path).map_err(|e| {
        if e.kind() == std::io::ErrorKind::NotFound {
            "gone"
        } else {
            "access"
        }
    })?;
    check(&meta, dir)?;
    let mut flags = FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_OPEN_NO_RECALL;
    if dir {
        flags |= FILE_FLAG_BACKUP_SEMANTICS
    }
    let file = std::fs::OpenOptions::new()
        .read(true)
        .share_mode(if dir {
            FILE_SHARE_READ | FILE_SHARE_WRITE
        } else {
            FILE_SHARE_READ
        })
        .custom_flags(flags)
        .open(path)
        .map_err(|_| "access")?;
    check(&file.metadata().map_err(|_| "access")?, dir)?;
    Ok(file)
}
pub(super) struct Root {
    path: PathBuf,
    pub(super) parents: Vec<File>,
}
impl Root {
    pub fn open(path: &Path) -> Result<Self> {
        // Only accept the system volume. A mapped drive or UNC path is never probed.
        let drive = std::env::var("SystemDrive").map_err(|_| "access")?;
        let mut components = path.components();
        let Some(std::path::Component::Prefix(prefix)) = components.next() else {
            return Err("cloud");
        };
        if !matches!(prefix.kind(), std::path::Prefix::Disk(_))
            || !prefix
                .as_os_str()
                .eq_ignore_ascii_case(std::ffi::OsStr::new(&drive))
        {
            return Err("cloud");
        }
        let mut parents = Vec::new();
        for parent in path
            .ancestors()
            .collect::<Vec<_>>()
            .into_iter()
            .rev()
            .skip(1)
        {
            parents.push(open(parent, true)?);
        }
        Ok(Self {
            parents,
            path: path.to_owned(),
        })
    }
    pub fn open_chain(path: &Path, chain: &mut Vec<String>) -> Result<Self> {
        let root = Self::open(path)?;
        for f in &root.parents {
            chain.push(identity(f)?);
        }
        Ok(root)
    }
    pub fn id(&self) -> Result<String> {
        identity(self.parents.last().ok_or("access")?)
    }
    pub fn file(&self, name: &str) -> Result<File> {
        open(&self.path.join(name), false)
    }
    pub fn names(&self, cancel: &dyn Fn() -> bool) -> Result<(Vec<String>, bool)> {
        let mut names = Vec::new();
        let mut partial = false;
        for (i, e) in std::fs::read_dir(&self.path)
            .map_err(|_| "access")?
            .enumerate()
        {
            if i >= MAX_VISITS || cancel() {
                partial = true;
                break;
            }
            match e.map_err(|_| "access")?.file_name().into_string() {
                Ok(name) if !name.starts_with('.') => names.push(name),
                Err(_) => partial = true,
                _ => {}
            }
        }
        Ok((names, partial))
    }
}
