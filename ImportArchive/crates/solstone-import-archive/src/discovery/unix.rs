// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use super::*;
use rustix::fs::{AtFlags, Dir, FileType, Mode, OFlags, open, statat};
use std::os::unix::fs::MetadataExt;

fn err(e: rustix::io::Errno) -> &'static str {
    if e == rustix::io::Errno::NOENT {
        "gone"
    } else {
        "access"
    }
}
pub(super) fn identity(file: &File) -> Result<String> {
    let m = file.metadata().map_err(|_| "access")?;
    Ok(format!("{}:{}", m.dev(), m.ino()))
}

#[cfg(target_os = "linux")]
fn local_root(path: &Path) -> Result<BTreeSet<u64>> {
    let mut allowed = BTreeSet::new();
    // Reject remote and automounted ancestors before looking up the path.
    let mounts = std::fs::read_to_string("/proc/self/mountinfo").map_err(|_| "access")?;
    for line in mounts.lines() {
        let (fields, system) = line.split_once(" - ").ok_or("cloud")?;
        let mount = fields
            .split_whitespace()
            .nth(4)
            .ok_or("cloud")?
            .replace("\\040", " ")
            .replace("\\011", "\t")
            .replace("\\012", "\n")
            .replace("\\134", "\\");
        if !path.starts_with(mount) {
            continue;
        }
        allowed.insert(
            fields
                .split_whitespace()
                .next()
                .and_then(|v| v.parse().ok())
                .ok_or("cloud")?,
        );
        if !matches!(
            system.split_whitespace().next(),
            Some(
                "ext4"
                    | "ext3"
                    | "ext2"
                    | "btrfs"
                    | "xfs"
                    | "zfs"
                    | "tmpfs"
                    | "f2fs"
                    | "vfat"
                    | "exfat"
                    | "ntfs3"
            )
        ) {
            return Err("cloud");
        }
    }
    Ok(allowed)
}

pub(super) fn at(parent: &File, name: &str, directory: bool, system_root: bool) -> Result<File> {
    #[cfg(target_os = "linux")]
    let stat_flags = AtFlags::SYMLINK_NOFOLLOW | AtFlags::NO_AUTOMOUNT;
    #[cfg(target_os = "macos")]
    let stat_flags = AtFlags::SYMLINK_NOFOLLOW;
    #[cfg(target_os = "linux")]
    {
        use rustix::fs::{ResolveFlags, openat2};
        let _ = system_root;
        let _pin = openat2(
            parent,
            name,
            OFlags::PATH | OFlags::CLOEXEC,
            Mode::empty(),
            ResolveFlags::NO_SYMLINKS | ResolveFlags::NO_XDEV | ResolveFlags::BENEATH,
        )
        .map_err(|_| "cloud")?;
    }
    let st = statat(parent, name, stat_flags).map_err(err)?;
    #[cfg(target_os = "macos")]
    // macOS marks the system ancestor of /private/tmp hidden. It is never a candidate.
    let denied = if system_root && name == "private" {
        0x4000_0000
    } else {
        0x4000_8000
    };
    #[cfg(target_os = "macos")]
    if st.st_flags & denied != 0
        || (!system_root && parent.metadata().map_err(|_| "access")?.dev() != st.st_dev as u64)
    {
        return Err("cloud");
    }
    if FileType::from_raw_mode(st.st_mode)
        != if directory {
            FileType::Directory
        } else {
            FileType::RegularFile
        }
    {
        return Err("unsupported");
    }
    let mut flags = OFlags::NOFOLLOW | OFlags::CLOEXEC | OFlags::RDONLY | OFlags::NONBLOCK;
    if directory {
        flags |= OFlags::DIRECTORY
    }
    #[cfg(target_os = "linux")]
    let fd = {
        use rustix::fs::{ResolveFlags, openat2};
        let resolve = ResolveFlags::NO_SYMLINKS | ResolveFlags::BENEATH | ResolveFlags::NO_XDEV;
        openat2(parent, name, flags, Mode::empty(), resolve).map_err(err)?
    };
    #[cfg(target_os = "macos")]
    let fd = rustix::fs::openat(parent, name, flags, Mode::empty()).map_err(err)?;
    let f = File::from(fd);
    let m = f.metadata().map_err(|_| "access")?;
    #[cfg(target_os = "macos")]
    {
        use std::os::macos::fs::MetadataExt as MacMetadata;
        if MacMetadata::st_flags(&m) & denied != 0
            || rustix::fs::fstatfs(&f).map_err(err)?.f_flags & 0x1000 == 0
        {
            return Err("cloud");
        }
    }
    if m.ino() != st.st_ino as u64 || m.dev() != st.st_dev as u64 {
        return Err("changed");
    }
    Ok(f)
}

pub(super) struct Root(pub File);
impl Root {
    pub fn open(path: &Path) -> Result<Self> {
        Self::open_chain(path, &mut Vec::new())
    }
    pub fn open_chain(path: &Path, chain: &mut Vec<String>) -> Result<Self> {
        #[cfg(target_os = "linux")]
        let allowed = local_root(path)?;
        #[cfg(target_os = "macos")]
        if !(path.starts_with("/Users") || path.starts_with("/private/tmp"))
            || path
                .to_string_lossy()
                .to_lowercase()
                .contains("/library/cloudstorage")
            || path
                .to_string_lossy()
                .to_lowercase()
                .contains("/library/mobile documents")
        {
            return Err("cloud");
        }
        let mut file = File::from(
            open(
                "/",
                OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC,
                Mode::empty(),
            )
            .map_err(err)?,
        );
        for (depth, component) in path.components().enumerate().skip(1) {
            #[cfg(target_os = "linux")]
            let _ = depth;
            let std::path::Component::Normal(s) = component else {
                return Err("access");
            };
            #[cfg(target_os = "linux")]
            {
                use rustix::fs::{ResolveFlags, StatxFlags, openat2, statx};
                let pin = openat2(
                    &file,
                    s,
                    OFlags::PATH | OFlags::DIRECTORY | OFlags::CLOEXEC,
                    Mode::empty(),
                    ResolveFlags::NO_SYMLINKS | ResolveFlags::BENEATH,
                )
                .map_err(err)?;
                let m = statx(
                    &pin,
                    "",
                    AtFlags::EMPTY_PATH | AtFlags::NO_AUTOMOUNT,
                    StatxFlags::MNT_ID,
                )
                .map_err(err)?;
                if !allowed.contains(&m.stx_mnt_id) {
                    return Err("cloud");
                }
                file = File::from(
                    openat2(
                        &pin,
                        ".",
                        OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC,
                        Mode::empty(),
                        ResolveFlags::NO_SYMLINKS | ResolveFlags::NO_XDEV | ResolveFlags::BENEATH,
                    )
                    .map_err(err)?,
                );
            }
            #[cfg(target_os = "macos")]
            {
                file = at(&file, s.to_str().ok_or("access")?, true, depth == 1)?;
            }
            chain.push(identity(&file)?);
        }
        Ok(Self(file))
    }
    pub fn id(&self) -> Result<String> {
        identity(&self.0)
    }
    pub fn names(&self, cancel: &dyn Fn() -> bool) -> Result<(Vec<String>, bool)> {
        let mut names = Vec::new();
        let mut partial = false;
        for (i, entry) in Dir::read_from(&self.0).map_err(err)?.enumerate() {
            if i >= MAX_VISITS || cancel() {
                partial = true;
                break;
            }
            let entry = entry.map_err(err)?;
            match entry.file_name().to_str() {
                Ok(name) if !name.starts_with('.') => names.push(name.to_owned()),
                Err(_) => partial = true,
                _ => {}
            }
        }
        Ok((names, partial))
    }
    pub fn file(&self, name: &str) -> Result<File> {
        at(&self.0, name, false, false)
    }
    #[cfg(target_os = "macos")]
    pub fn folder(&self, name: &str) -> Result<Self> {
        at(&self.0, name, true, false).map(Self)
    }
}

#[cfg(target_os = "macos")]
impl super::Choice {
    /// Freeze an explicitly chosen export for the existing Swift packager.
    /// Only copy the supported layout, through the original directory handle.
    pub fn snapshot_journal(&self, target: &Path, current: &dyn Fn() -> bool) -> Result<()> {
        if self.kind != "journal_folder" || !self.unchanged() {
            return Err("changed");
        }
        let root = Root(self.file.try_clone().map_err(|_| "access")?);
        let mut left = 2u64 << 30;
        let mut copy = |dir: &Root, name: &str, to: &Path| -> Result<()> {
            if !current() {
                return Err("changed");
            }
            let f = dir.file(name)?;
            let before = scan::stamp(&f)?;
            let mut out = std::fs::OpenOptions::new()
                .create_new(true)
                .write(true)
                .open(to)
                .map_err(|_| "failed")?;
            let mut n = 0;
            let mut input = (&f).take(left + 1);
            loop {
                if !current() {
                    return Err("changed");
                }
                let space = rustix::fs::fstatvfs(&out).map_err(err)?;
                if space.f_bavail.saturating_mul(space.f_frsize) < (260 << 20) {
                    return Err("failed");
                }
                let copied = std::io::copy(&mut input.by_ref().take(4 << 20), &mut out)
                    .map_err(|_| "failed")?;
                n += copied;
                if copied < 4 << 20 {
                    break;
                }
            }
            left = left.checked_sub(n).ok_or("limit")?;
            if scan::stamp(&f)? != before || n != f.metadata().map_err(|_| "access")?.len() {
                return Err("changed");
            }
            Ok(())
        };
        fs::create_dir(target).map_err(|_| "failed")?;
        if let Err(e) = copy(&root, "index.html", &target.join("index.html"))
            && e != "gone"
        {
            return Err(e);
        }
        for folder in ["Entries", "Resources"] {
            let dir = match root.folder(folder) {
                Err("gone") if folder == "Resources" => continue,
                other => other?,
            };
            let stamp = scan::stamp(&dir.0)?;
            let (to, (names, partial)) = (target.join(folder), dir.names(&|| !current())?);
            if partial {
                return Err("limit");
            }
            fs::create_dir(&to).map_err(|_| "failed")?;
            for name in names {
                if folder == "Entries" && !name.to_ascii_lowercase().ends_with(".html") {
                    continue;
                }
                copy(&dir, &name, &to.join(&name))?;
            }
            if scan::stamp(&dir.0)? != stamp {
                return Err("changed");
            }
        }
        if !self.unchanged() {
            return Err("changed");
        }
        Ok(())
    }
}
