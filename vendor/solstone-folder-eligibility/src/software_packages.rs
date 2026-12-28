// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! Deterministic detection of software packages, dependency trees, build
//! outputs, virtual environments, toolchains, and SDKs inside a watched folder.
//!
//! Operates strictly on directory names, file names, extensions, and tree
//! structure — never reading file contents — so cloud placeholders are never
//! hydrated and mobile walks stay fast. The watched root (`""`) is never
//! excluded.

use std::collections::{BTreeMap, BTreeSet};

/// Result of checking a single non-root directory at walk time before
/// descending into its subdirectories.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ImmediateDirClass {
    /// Keep walking this directory normally.
    Keep,
    /// Compiled bytecode cache (such as `__pycache__`): skip and retire
    /// silently without showing in the setup preview.
    SilentCache,
    /// Unambiguous software package directory containing at least one
    /// non-junk direct entry: prune without descending, retire silently, and
    /// list in the setup preview.
    ExcludePackage,
    /// Unambiguous software package directory with zero non-junk direct
    /// entries (such as a `node_modules` holding only `.cache`): prune and
    /// retire silently without showing in the setup preview.
    ExcludeEmptyPackage,
}

/// One detected software-package root returned by [`detect_tree_packages`].
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PackageHit {
    /// Forward-slash relative path from the watched folder root (never empty).
    pub rel_path: String,
    /// True for silent bytecode caches (`__pycache__`) that are omitted from
    /// owner-visible left-out lists.
    pub silent: bool,
    /// True when the directory contains zero non-junk files (omitted from
    /// owner-visible left-out lists).
    pub empty: bool,
}

const SILENT_CACHE_DIRS: &[&str] = &["__pycache__"];

const UNAMBIGUOUS_DIR_NAMES: &[&str] = &[
    "node_modules",
    "bower_components",
    "jspm_packages",
    "site-packages",
    "dist-packages",
    "elm-stuff",
    "vcpkg_installed",
    "opam-switch",
    "_opam",
    "zig-cache",
    "zig-out",
    "texmf-dist",
];

const UNAMBIGUOUS_FILE_MARKERS: &[&str] = &[
    "cachedir.tag",
    "pyvenv.cfg",
    "install_receipt.json",
    "sdksettings.json",
    "sdksettings.plist",
];

const BUNDLE_DIR_SUFFIXES: &[&str] = &[".framework", ".xcframework", ".kext", ".dsym"];

const HEADER_EXTS: &[&str] = &[
    "h",
    "hpp",
    "hxx",
    "hh",
    "h++",
    "tcc",
    "ipp",
    "inl",
    "inc",
    "def",
    "pyi",
    "pxd",
    "mod",
    "swiftinterface",
    "swiftmodule",
];

const COMPILED_EXTS: &[&str] = &[
    "o", "obj", "a", "lib", "so", "dylib", "dll", "rlib", "rmeta", "pyc", "pyo", "pyd", "class",
    "dex", "jar", "aar", "jmod", "bc", "pch", "gch", "pdb", "d", "specs", "ld", "ri", "nupkg",
    "whl", "beam", "cmi", "cmo", "cmx", "hi", "elc", "zwc", "exp", "ilk", "idb", "tlog",
];

const IMPL_SRC_EXTS: &[&str] = &[
    "c", "cpp", "cc", "cxx", "c++", "m", "mm", "rs", "swift", "kt", "kts", "java", "go", "py",
    "js", "mjs", "cjs", "ts", "mts", "cts", "tsx", "jsx", "rb", "php", "cs", "fs", "vb", "scala",
    "clj", "ex", "exs", "erl", "hs", "ml", "zig", "nim", "dart", "lua", "r", "jl", "ino", "pde",
    "mc", "sh", "bash", "zsh", "ps1", "bat",
];

const HEADER_CONTAINER_NAMES: &[&str] = &["include", "inc", "headers", "header"];

const PREFIX_MIN_FILES: usize = 30;
const COMPILED_MIN_FILES: usize = 100;
const HEADER_SDK_MIN_FILES: usize = 250;

fn contains_any(set: &BTreeSet<String>, candidates: &[&str]) -> bool {
    candidates.iter().any(|c| set.contains(*c))
}

fn contains_all(set: &BTreeSet<String>, required: &[&str]) -> bool {
    required.iter().all(|c| set.contains(*c))
}

fn to_lower_set<'a, I>(items: I) -> BTreeSet<String>
where
    I: IntoIterator<Item = &'a str>,
{
    items
        .into_iter()
        .filter(|s| !s.is_empty())
        .map(str::to_ascii_lowercase)
        .collect()
}

fn ext_lower(filename: &str) -> Option<String> {
    let (_, ext) = filename.rsplit_once('.')?;
    if ext.is_empty() {
        None
    } else {
        Some(ext.to_ascii_lowercase())
    }
}

/// Tier-1 immediate rule evaluated on one directory using only its name,
/// direct non-junk children, and direct non-junk siblings.
fn match_tier1(
    dir_name_lower: &str,
    child_dirs: &BTreeSet<String>,
    child_files: &BTreeSet<String>,
    sibling_dirs: &BTreeSet<String>,
    sibling_files: &BTreeSet<String>,
) -> Option<bool> {
    // Returns Some(true) for SilentCache, Some(false) for software package, None for Keep.
    if SILENT_CACHE_DIRS.contains(&dir_name_lower) {
        return Some(true);
    }

    if UNAMBIGUOUS_DIR_NAMES.contains(&dir_name_lower) {
        return Some(false);
    }

    if BUNDLE_DIR_SUFFIXES
        .iter()
        .any(|sfx| dir_name_lower.ends_with(sfx))
    {
        return Some(false);
    }
    if dir_name_lower.ends_with(".app") && child_dirs.contains("contents") {
        return Some(false);
    }

    if contains_any(child_files, UNAMBIGUOUS_FILE_MARKERS) {
        return Some(false);
    }

    if child_files.contains("cmakecache.txt") && child_dirs.contains("cmakefiles") {
        return Some(false);
    }

    if child_dirs.contains("conda-meta")
        && contains_any(child_dirs, &["bin", "lib", "scripts", "dlls", "library"])
    {
        return Some(false);
    }

    if child_files.contains("boards.txt") && child_files.contains("platform.txt") {
        return Some(false);
    }

    if child_files.contains("source.properties")
        && (contains_any(
            child_dirs,
            &[
                "toolchains",
                "prebuilt",
                "platforms",
                "build-tools",
                "platform-tools",
                "lib",
                "sources",
            ],
        ) || contains_any(child_files, &["android.jar", "ndk-build", "adb", "aapt"]))
    {
        return Some(false);
    }

    if child_dirs.contains("platforms")
        && contains_any(
            child_dirs,
            &["build-tools", "platform-tools", "ndk", "system-images"],
        )
    {
        return Some(false);
    }

    match dir_name_lower {
        "pods" => {
            if child_files.contains("manifest.lock")
                || contains_any(
                    child_dirs,
                    &[
                        "pods.xcodeproj",
                        "target support files",
                        "headers",
                        "local podspecs",
                    ],
                )
                || contains_any(sibling_files, &["podfile", "podfile.lock"])
            {
                return Some(false);
            }
        }
        "carthage" => {
            if contains_any(child_dirs, &["build", "checkouts"])
                || contains_any(sibling_files, &["cartfile", "cartfile.resolved"])
            {
                return Some(false);
            }
        }
        "deriveddata" => {
            if contains_any(
                child_dirs,
                &[
                    "modulecache.noindex",
                    "modulecache",
                    "build",
                    "logs",
                    "index.noindex",
                ],
            ) {
                return Some(false);
            }
        }
        "target" => {
            let cargo = sibling_files.contains("cargo.toml")
                && contains_any(child_dirs, &["debug", "release", "doc", "package"]);
            let maven = sibling_files.contains("pom.xml")
                && contains_any(
                    child_dirs,
                    &[
                        "classes",
                        "test-classes",
                        "maven-status",
                        "generated-sources",
                    ],
                );
            if cargo || maven {
                return Some(false);
            }
        }
        "build" => {
            let gradle = contains_any(sibling_files, &["build.gradle", "build.gradle.kts"])
                && contains_any(
                    child_dirs,
                    &[
                        "intermediates",
                        "generated",
                        "outputs",
                        "classes",
                        "tmp",
                        "kotlin",
                    ],
                );
            let python = contains_any(sibling_files, &["setup.py", "pyproject.toml"])
                && child_dirs.iter().any(|d| {
                    d == "lib"
                        || d.starts_with("lib.")
                        || d.starts_with("bdist.")
                        || d.starts_with("temp.")
                });
            if gradle || python {
                return Some(false);
            }
        }
        "vendor" => {
            if child_files.contains("modules.txt")
                || child_files.contains("autoload.php")
                || (child_dirs.contains("bundle") && sibling_files.contains("gemfile"))
                || (contains_any(sibling_files, &["go.mod", "composer.json", "gemfile"])
                    && !child_dirs.is_empty())
            {
                return Some(false);
            }
        }
        "obj" => {
            if sibling_files
                .iter()
                .any(|f| f.ends_with(".csproj") || f.ends_with(".fsproj") || f.ends_with(".vbproj"))
            {
                return Some(false);
            }
        }
        "_build" | "deps" => {
            if contains_any(sibling_files, &["mix.exs", "dune-project"]) {
                return Some(false);
            }
        }
        "library" => {
            if sibling_dirs.contains("assets") && sibling_dirs.contains("projectsettings") {
                return Some(false);
            }
        }
        "intermediate" | "deriveddatacache" => {
            if sibling_files.iter().any(|f| f.ends_with(".uproject")) {
                return Some(false);
            }
        }
        "packages" => {
            let arduino = child_files
                .iter()
                .any(|f| f.starts_with("package_") && f.ends_with(".json"))
                || (child_dirs.contains("hardware") && child_dirs.contains("tools"));
            let nuget = child_files.iter().any(|f| f.ends_with(".nupkg"))
                || sibling_files.contains("packages.config");
            if arduino || nuget {
                return Some(false);
            }
        }
        _ => {}
    }

    None
}

/// Fast walk-time classifier for one non-root directory.
///
/// Pass the directory's own basename, its direct non-junk child directory and
/// file basenames, and its parent's direct non-junk child directory and file
/// basenames.
#[must_use]
pub fn classify_immediate_dir(
    dir_name: &str,
    child_dirs: &[&str],
    child_files: &[&str],
    sibling_dirs: &[&str],
    sibling_files: &[&str],
) -> ImmediateDirClass {
    if dir_name.is_empty() {
        return ImmediateDirClass::Keep;
    }
    let dir_lower = dir_name.to_ascii_lowercase();
    let cd = to_lower_set(child_dirs.iter().copied());
    let cf = to_lower_set(child_files.iter().copied());
    let sd = to_lower_set(sibling_dirs.iter().copied());
    let sf = to_lower_set(sibling_files.iter().copied());

    match match_tier1(&dir_lower, &cd, &cf, &sd, &sf) {
        None => ImmediateDirClass::Keep,
        Some(true) => ImmediateDirClass::SilentCache,
        Some(false) => {
            if cd.is_empty() && cf.is_empty() {
                ImmediateDirClass::ExcludeEmptyPackage
            } else {
                ImmediateDirClass::ExcludePackage
            }
        }
    }
}

/// Fast pre-listing check for compiled bytecode cache directory names
/// (such as `__pycache__`) so walkers can skip without reading directory contents.
#[must_use]
pub fn is_silent_cache_dir_name(dir_name: &str) -> bool {
    SILENT_CACHE_DIRS
        .iter()
        .any(|name| dir_name.eq_ignore_ascii_case(name))
}

struct WireReader<'a> {
    bytes: &'a [u8],
    pos: usize,
}

impl<'a> WireReader<'a> {
    fn new(bytes: &'a [u8]) -> Self {
        Self { bytes, pos: 0 }
    }

    fn read_u8(&mut self) -> Option<u8> {
        let &b = self.bytes.get(self.pos)?;
        self.pos += 1;
        Some(b)
    }

    fn read_u32(&mut self) -> Option<u32> {
        let end = self.pos.checked_add(4)?;
        let slice = self.bytes.get(self.pos..end)?;
        self.pos = end;
        Some(u32::from_le_bytes([slice[0], slice[1], slice[2], slice[3]]))
    }

    fn read_str(&mut self) -> Option<&'a str> {
        let len = usize::try_from(self.read_u32()?).ok()?;
        let end = self.pos.checked_add(len)?;
        let slice = self.bytes.get(self.pos..end)?;
        self.pos = end;
        std::str::from_utf8(slice).ok()
    }

    fn read_str_list(&mut self) -> Option<Vec<&'a str>> {
        let count = usize::try_from(self.read_u32()?).ok()?;
        let remaining = self.bytes.len().saturating_sub(self.pos);
        // Each encoded string needs at least its 4-byte length prefix.
        if count > remaining / 4 {
            return None;
        }
        let mut out = Vec::with_capacity(count);
        for _ in 0..count {
            out.push(self.read_str()?);
        }
        Some(out)
    }

    fn is_eof(&self) -> bool {
        self.pos == self.bytes.len()
    }
}

/// Binary-safe length-prefixed decoder for FFI callers.
///
/// Wire layout (all integers little-endian `u32`):
/// `dir_name` (str), `child_dirs` (str list), `child_files` (str list),
/// `sibling_dirs` (str list), `sibling_files` (str list).
/// Returns `None` on malformed, truncated, or non-UTF-8 input.
#[must_use]
pub fn classify_immediate_dir_binary(bytes: &[u8]) -> Option<ImmediateDirClass> {
    let mut r = WireReader::new(bytes);
    let dir_name = r.read_str()?;
    let cdirs = r.read_str_list()?;
    let cfiles = r.read_str_list()?;
    let sdirs = r.read_str_list()?;
    let sfiles = r.read_str_list()?;
    if !r.is_eof() {
        return None;
    }
    Some(classify_immediate_dir(
        dir_name, &cdirs, &cfiles, &sdirs, &sfiles,
    ))
}

#[derive(Default)]
struct DirNode {
    rel_path: String,
    name: String,
    direct_files: Vec<String>,
    direct_dirs: BTreeMap<String, DirNode>,
}

#[derive(Clone, Copy, Default)]
struct SubtreeStats {
    total: usize,
    headers: usize,
    compiled: usize,
    impl_src: usize,
}

impl DirNode {
    fn insert_entry(&mut self, raw: &str) {
        let is_dir_only = raw.ends_with('/');
        self.insert_path(raw.trim_matches('/'), is_dir_only);
    }

    fn insert_path(&mut self, trimmed: &str, is_dir_only: bool) {
        if trimmed.is_empty() {
            return;
        }
        let segments: Vec<&str> = trimmed.split('/').filter(|s| !s.is_empty()).collect();
        if segments.is_empty() {
            return;
        }
        let dir_count = if is_dir_only {
            segments.len()
        } else {
            segments.len() - 1
        };
        let mut cur = self;
        for &seg in &segments[..dir_count] {
            let child_rel = if cur.rel_path.is_empty() {
                seg.to_owned()
            } else {
                format!("{}/{seg}", cur.rel_path)
            };
            cur = cur
                .direct_dirs
                .entry(seg.to_owned())
                .or_insert_with(|| DirNode {
                    rel_path: child_rel,
                    name: seg.to_owned(),
                    direct_files: Vec::new(),
                    direct_dirs: BTreeMap::new(),
                });
        }
        if !is_dir_only {
            cur.direct_files
                .push(segments[segments.len() - 1].to_owned());
        }
    }

    fn child_dir_ci(&self, target_lower: &str) -> Option<&DirNode> {
        self.direct_dirs
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case(target_lower))
            .map(|(_, v)| v)
    }

    fn compute_stats(
        &self,
        excluded: Option<&BTreeSet<String>>,
        out: &mut BTreeMap<String, SubtreeStats>,
    ) -> SubtreeStats {
        if let Some(ex) = excluded
            && !self.rel_path.is_empty()
            && ex.contains(&self.rel_path)
        {
            out.insert(self.rel_path.clone(), SubtreeStats::default());
            return SubtreeStats::default();
        }
        let mut s = SubtreeStats::default();
        for f in &self.direct_files {
            s.total += 1;
            if let Some(ext) = ext_lower(f) {
                let ext = ext.as_str();
                if HEADER_EXTS.contains(&ext) {
                    s.headers += 1;
                } else if COMPILED_EXTS.contains(&ext) {
                    s.compiled += 1;
                } else if IMPL_SRC_EXTS.contains(&ext) {
                    s.impl_src += 1;
                }
            }
        }
        for ch in self.direct_dirs.values() {
            let cs = ch.compute_stats(excluded, out);
            s.total += cs.total;
            s.headers += cs.headers;
            s.compiled += cs.compiled;
            s.impl_src += cs.impl_src;
        }
        out.insert(self.rel_path.clone(), s);
        s
    }
}

fn match_tier1_or_tier2_node(
    node: &DirNode,
    sibling_dirs: &BTreeSet<String>,
    sibling_files: &BTreeSet<String>,
    total_files: usize,
) -> Option<bool> {
    let dir_lower = node.name.to_ascii_lowercase();
    let child_dirs = to_lower_set(node.direct_dirs.keys().map(String::as_str));
    let child_files = to_lower_set(node.direct_files.iter().map(String::as_str));

    if let Some(silent) = match_tier1(
        &dir_lower,
        &child_dirs,
        &child_files,
        sibling_dirs,
        sibling_files,
    ) {
        return Some(silent);
    }

    // Cargo vendor: >= 10 vendored crate subdirs each containing Cargo.toml beside sibling Cargo.toml.
    if dir_lower == "vendor" && sibling_files.contains("cargo.toml") {
        let crate_children = node
            .direct_dirs
            .values()
            .filter(|ch| {
                ch.direct_files
                    .iter()
                    .any(|f| f.eq_ignore_ascii_case("cargo.toml"))
            })
            .count();
        if crate_children >= 10 {
            return Some(false);
        }
    }

    if total_files < PREFIX_MIN_FILES {
        return None;
    }

    // Tier 2: installed software prefixes, runtimes, toolchains, and SDK layouts.
    if contains_all(&child_dirs, &["bin", "lib"])
        && contains_any(
            &child_dirs,
            &[
                "include", "share", "libexec", "etc", "jmods", "conf", "mkspecs",
            ],
        )
    {
        return Some(false);
    }

    if contains_all(&child_dirs, &["include", "lib", "share"]) {
        return Some(false);
    }

    if child_dirs.contains("include") {
        let lib_has_meta = node.child_dir_ci("lib").is_some_and(|d| {
            d.direct_dirs
                .keys()
                .any(|k| k.eq_ignore_ascii_case("pkgconfig") || k.eq_ignore_ascii_case("cmake"))
        });
        let share_has_meta = node.child_dir_ci("share").is_some_and(|d| {
            d.direct_dirs
                .keys()
                .any(|k| k.eq_ignore_ascii_case("pkgconfig") || k.eq_ignore_ascii_case("cmake"))
        });
        if lib_has_meta || share_has_meta {
            return Some(false);
        }
    }

    if contains_all(&child_dirs, &["bin", "share"]) {
        let share_has_docs = node.child_dir_ci("share").is_some_and(|d| {
            d.direct_dirs.keys().any(|k| {
                k.eq_ignore_ascii_case("man")
                    || k.eq_ignore_ascii_case("info")
                    || k.eq_ignore_ascii_case("aclocal")
            })
        });
        if contains_any(&child_dirs, &["etc", "libexec"]) || share_has_docs {
            return Some(false);
        }
    }

    if contains_all(&child_dirs, &["scripts", "lib", "dlls"]) {
        return Some(false);
    }

    if contains_all(&child_dirs, &["cores", "variants"]) {
        return Some(false);
    }

    if contains_all(&child_dirs, &["bin", "pkg", "src"]) && child_files.contains("version") {
        return Some(false);
    }

    if contains_all(&child_dirs, &["bin", "packages"])
        && contains_any(&child_dirs, &["engine", "dev"])
        && child_files.contains("version")
    {
        return Some(false);
    }

    if contains_all(&child_dirs, &["boost", "libs"])
        && contains_any(&child_files, &["jamroot", "boost-build.jam"])
    {
        return Some(false);
    }

    if contains_all(&child_dirs, &["bin", "share"])
        && contains_any(&child_dirs, &["doc", "docs", "samples", "resources"])
        && dir_lower.contains("sdk")
    {
        return Some(false);
    }

    None
}

fn pass_tier1_tier2(
    node: &DirNode,
    all_stats: &BTreeMap<String, SubtreeStats>,
    excluded: &mut BTreeSet<String>,
    out: &mut Vec<PackageHit>,
) {
    let sibling_dirs = to_lower_set(node.direct_dirs.keys().map(String::as_str));
    let sibling_files = to_lower_set(node.direct_files.iter().map(String::as_str));

    for ch in node.direct_dirs.values() {
        let total = all_stats.get(&ch.rel_path).map_or(0, |s| s.total);
        if let Some(silent) = match_tier1_or_tier2_node(ch, &sibling_dirs, &sibling_files, total) {
            excluded.insert(ch.rel_path.clone());
            out.push(PackageHit {
                rel_path: ch.rel_path.clone(),
                silent,
                empty: total == 0,
            });
        } else {
            pass_tier1_tier2(ch, all_stats, excluded, out);
        }
    }
}

fn looks_compiled_tree(s: SubtreeStats) -> bool {
    s.total >= COMPILED_MIN_FILES
        && s.compiled * 100 >= s.total * 50
        && s.compiled >= 2 * s.impl_src
}

fn looks_header_sdk(
    node: &DirNode,
    s: SubtreeStats,
    parent_rem: SubtreeStats,
    inside_header_dir: bool,
    ancestor_has_heavy_impl: bool,
) -> bool {
    if s.total < HEADER_SDK_MIN_FILES {
        return false;
    }
    let pkg_like = s.headers + s.compiled;
    if pkg_like * 100 < s.total * 75 {
        return false;
    }
    if pkg_like < 8 * s.impl_src {
        return false;
    }
    if inside_header_dir {
        return false;
    }
    let sibling_impl = parent_rem.impl_src.saturating_sub(s.impl_src);
    let low = node.name.to_ascii_lowercase();
    if HEADER_CONTAINER_NAMES.contains(&low.as_str()) && sibling_impl >= 10 {
        return false;
    }
    if ancestor_has_heavy_impl && s.compiled * 100 < s.total * 10 {
        return false;
    }
    true
}

fn is_heavy_impl(s: SubtreeStats) -> bool {
    s.impl_src >= 200 && s.impl_src * 3 >= s.headers
}

struct Tier3Ctx<'a> {
    all_stats: &'a BTreeMap<String, SubtreeStats>,
    rem_stats: &'a BTreeMap<String, SubtreeStats>,
    excluded: &'a mut BTreeSet<String>,
    out: &'a mut Vec<PackageHit>,
}

fn pass_tier3(
    node: &DirNode,
    parent_rem: SubtreeStats,
    inside_header_dir: bool,
    ancestor_has_heavy_impl: bool,
    ctx: &mut Tier3Ctx<'_>,
) {
    if ctx.excluded.contains(&node.rel_path) {
        return;
    }
    let s = ctx
        .rem_stats
        .get(&node.rel_path)
        .copied()
        .unwrap_or_default();
    let low = node.name.to_ascii_lowercase();
    let is_hdr_name = HEADER_CONTAINER_NAMES.contains(&low.as_str());
    let is_comp = looks_compiled_tree(s);
    let is_hdr = looks_header_sdk(
        node,
        s,
        parent_rem,
        inside_header_dir,
        ancestor_has_heavy_impl,
    );

    if is_comp || is_hdr {
        let biggest = node
            .direct_dirs
            .values()
            .filter(|ch| {
                !ctx.excluded.contains(&ch.rel_path)
                    && ctx
                        .rem_stats
                        .get(&ch.rel_path)
                        .is_some_and(|cs| cs.total > 0)
            })
            .max_by_key(|ch| ctx.rem_stats.get(&ch.rel_path).map_or(0, |cs| cs.total));

        if let Some(biggest) = biggest {
            let bs = ctx
                .rem_stats
                .get(&biggest.rel_path)
                .copied()
                .unwrap_or_default();
            if bs.total * 100 >= s.total * 85 {
                let outside_total = s.total.saturating_sub(bs.total);
                let outside_pkg = (s.headers + s.compiled).saturating_sub(bs.headers + bs.compiled);
                let big_low = biggest.name.to_ascii_lowercase();
                let node_stem = low.split(['-', '_']).next().unwrap_or("");
                let biggest_is_internal = HEADER_CONTAINER_NAMES.contains(&big_low.as_str())
                    || matches!(big_low.as_str(), "src" | "source" | "lib" | "libs")
                    || (!node_stem.is_empty() && big_low == node_stem);

                if outside_total == 0 {
                    if !biggest_is_internal {
                        pass_tier3(
                            biggest,
                            s,
                            inside_header_dir || is_hdr_name,
                            ancestor_has_heavy_impl,
                            ctx,
                        );
                        return;
                    }
                } else if outside_total > 5 && outside_pkg * 100 < outside_total * 50 {
                    let next_in_hdr = inside_header_dir || is_hdr_name;
                    let next_heavy = ancestor_has_heavy_impl || is_heavy_impl(s);
                    for ch in node.direct_dirs.values() {
                        pass_tier3(ch, s, next_in_hdr, next_heavy, ctx);
                    }
                    return;
                }
            }
        }

        let total = ctx.all_stats.get(&node.rel_path).map_or(0, |st| st.total);
        ctx.excluded.insert(node.rel_path.clone());
        ctx.out.push(PackageHit {
            rel_path: node.rel_path.clone(),
            silent: false,
            empty: total == 0,
        });
        return;
    }

    let next_in_hdr = inside_header_dir || is_hdr_name;
    let next_heavy = ancestor_has_heavy_impl || is_heavy_impl(s);
    for ch in node.direct_dirs.values() {
        pass_tier3(ch, s, next_in_hdr, next_heavy, ctx);
    }
}

fn detect_from_root(root: &DirNode) -> Vec<PackageHit> {
    let mut all_stats = BTreeMap::new();
    root.compute_stats(None, &mut all_stats);

    let mut excluded = BTreeSet::new();
    let mut out = Vec::new();
    pass_tier1_tier2(root, &all_stats, &mut excluded, &mut out);

    let mut rem_stats = BTreeMap::new();
    root.compute_stats(Some(&excluded), &mut rem_stats);

    let root_rem = rem_stats.get("").copied().unwrap_or_default();
    let root_heavy = is_heavy_impl(root_rem);
    let mut ctx = Tier3Ctx {
        all_stats: &all_stats,
        rem_stats: &rem_stats,
        excluded: &mut excluded,
        out: &mut out,
    };
    for ch in root.direct_dirs.values() {
        pass_tier3(ch, root_rem, false, root_heavy, &mut ctx);
    }

    out.sort_by(|a, b| a.rel_path.cmp(&b.rel_path));
    out
}

/// Detect software packages across a folder's walked non-dot relative paths.
///
/// Regular files are passed as `"dir/file.ext"`; empty subdirectories may be
/// passed with a trailing slash `"dir/empty/"` so layout markers work even
/// when a marker directory holds zero files.
#[must_use]
pub fn detect_tree_packages<'a, I>(entries: I) -> Vec<PackageHit>
where
    I: IntoIterator<Item = &'a str>,
{
    let mut root = DirNode::default();
    for entry in entries {
        root.insert_entry(entry);
    }
    detect_from_root(&root)
}

/// Binary-safe length-prefixed decoder and encoder for FFI callers.
///
/// Input layout (all `u32` little-endian):
/// `count: u32`, followed by `count` entries of `(flags: u8, path_len: u32, path_utf8)`
/// where `flags == 0` is a regular file and `flags == 1` is an empty directory.
///
/// Output layout:
/// `count: u32`, followed by `count` hits of `(kind: u8, path_len: u32, path_utf8)`
/// where `kind` is `1` (SilentCache), `2` (ExcludePackage), or `3` (ExcludeEmptyPackage).
///
/// Returns `None` on malformed, truncated, or non-UTF-8 input.
#[must_use]
pub fn detect_tree_packages_binary(bytes: &[u8]) -> Option<Vec<u8>> {
    let mut r = WireReader::new(bytes);
    let count = usize::try_from(r.read_u32()?).ok()?;
    let remaining = bytes.len().saturating_sub(r.pos);
    // Each encoded entry requires at least 1 flag byte + 4 length bytes.
    if count > remaining / 5 {
        return None;
    }
    let mut root = DirNode::default();
    for _ in 0..count {
        let flags = r.read_u8()?;
        let is_empty_dir = match flags {
            0 => false,
            1 => true,
            _ => return None,
        };
        let path = r.read_str()?;
        root.insert_path(path.trim_matches('/'), is_empty_dir);
    }
    if !r.is_eof() {
        return None;
    }

    let hits = detect_from_root(&root);
    let hit_count = u32::try_from(hits.len()).ok()?;
    let mut out = Vec::new();
    out.extend_from_slice(&hit_count.to_le_bytes());
    for hit in &hits {
        let kind: u8 = if hit.silent {
            1
        } else if hit.empty {
            3
        } else {
            2
        };
        let path_bytes = hit.rel_path.as_bytes();
        let path_len = u32::try_from(path_bytes.len()).ok()?;
        out.push(kind);
        out.extend_from_slice(&path_len.to_le_bytes());
        out.extend_from_slice(path_bytes);
    }
    Some(out)
}

/// Merge and deduplicate package prefixes, dropping any path nested beneath a
/// shorter excluded ancestor prefix.
#[must_use]
pub fn merge_package_prefixes(mut prefixes: Vec<String>) -> Vec<String> {
    prefixes.retain(|p| !p.is_empty());
    prefixes.sort();
    prefixes.dedup();
    let mut out: Vec<String> = Vec::with_capacity(prefixes.len());
    for candidate in prefixes {
        if out
            .iter()
            .any(|ancestor| path_in_prefix(&candidate, ancestor))
        {
            continue;
        }
        out.push(candidate);
    }
    out
}

/// Whether `rel_path` equals or lies inside `prefix` (forward-slash separated).
#[must_use]
pub fn path_in_prefix(rel_path: &str, prefix: &str) -> bool {
    if prefix.is_empty() {
        return false;
    }
    rel_path == prefix
        || (rel_path.len() > prefix.len()
            && rel_path.starts_with(prefix)
            && rel_path.as_bytes()[prefix.len()] == b'/')
}

/// Whether `rel_path` equals or lies inside any prefix in `prefixes`.
#[must_use]
pub fn path_under_prefixes(rel_path: &str, prefixes: &[String]) -> bool {
    prefixes.iter().any(|p| path_in_prefix(rel_path, p))
}

/// Case-insensitive twin of [`path_in_prefix`] for platforms with case-insensitive
/// filesystems (Windows NTFS, macOS APFS).
#[must_use]
pub fn path_in_prefix_ci(rel_path: &str, prefix: &str) -> bool {
    if prefix.is_empty() {
        return false;
    }
    let rel_lower = rel_path.to_ascii_lowercase();
    let pref_lower = prefix.to_ascii_lowercase();
    path_in_prefix(&rel_lower, &pref_lower)
}

/// Case-insensitive twin of [`path_under_prefixes`].
#[must_use]
pub fn path_under_prefixes_ci(rel_path: &str, prefixes: &[String]) -> bool {
    prefixes.iter().any(|p| path_in_prefix_ci(rel_path, p))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn shown_paths(entries: &[String]) -> Vec<String> {
        detect_tree_packages(entries.iter().map(String::as_str))
            .into_iter()
            .filter(|h| !h.silent && !h.empty)
            .map(|h| h.rel_path)
            .collect()
    }

    #[test]
    fn small_node_modules_with_mostly_docs_is_excluded_and_parent_kept() {
        let entries: Vec<String> = [
            "my-site/package.json",
            "my-site/README.md",
            "my-site/src/index.ts",
            "my-site/node_modules/pkg/index.js",
            "my-site/node_modules/pkg/package.json",
            "my-site/node_modules/pkg/README.md",
            "my-site/node_modules/pkg/docs/guide.mdx",
            "my-site/node_modules/pkg/docs/api.mdx",
            "my-site/node_modules/pkg/LICENSE",
        ]
        .into_iter()
        .map(String::from)
        .collect();
        assert_eq!(shown_paths(&entries), vec!["my-site/node_modules"]);
        assert_eq!(
            classify_immediate_dir("node_modules", &["pkg"], &[], &["src"], &["package.json"]),
            ImmediateDirClass::ExcludePackage
        );
        assert_eq!(
            classify_immediate_dir("node_modules", &[], &[], &["src"], &["package.json"]),
            ImmediateDirClass::ExcludeEmptyPackage
        );
    }

    #[test]
    fn tricky_personal_folders_stay_in() {
        let entries: Vec<String> = [
            "Target/receipt-2026.pdf",
            "Vendor/acme-invoice.pdf",
            "Pods/episode-01.mp3",
            "Pods/episode-01-notes.md",
            "Build/kitchen-plans.pdf",
            "Packages/tracking.pdf",
            "Library/book.epub",
            "Hardware/receipt.pdf",
            "Tools/manual.pdf",
            "env/epa-report.pdf",
            "bin/backup.sh",
            "lib/common.sh",
            "solstone.app/index.html",
        ]
        .into_iter()
        .map(String::from)
        .collect();
        assert!(shown_paths(&entries).is_empty());
    }

    #[test]
    fn board_core_is_excluded_while_sibling_sketches_stay_in() {
        for include_txt in [true, false] {
            let mut entries: Vec<String> = [
                "tax-return.pdf",
                "Arduino/MyBlink/MyBlink.ino",
                "Arduino/TempSensor/TempSensor.ino",
                "Arduino/TempSensor/sensor.h",
                "Arduino/TempSensor/sensor.cpp",
            ]
            .into_iter()
            .map(String::from)
            .collect();
            let base = "Arduino/hardware/vendor-x/board-y";
            if include_txt {
                entries.push(format!("{base}/boards.txt"));
                entries.push(format!("{base}/platform.txt"));
            }
            for i in 0..40 {
                entries.push(format!("{base}/cores/main/c{i}.h"));
                entries.push(format!("{base}/variants/b{i}/pins.h"));
            }
            for i in 0..300 {
                entries.push(format!("{base}/tools/sdk/include/h{i}.h"));
            }
            entries.push(format!("{base}/tools/tc/bin/gcc"));
            entries.push(format!("{base}/tools/tc/lib/libgcc.a"));
            entries.push(format!("{base}/tools/tc/share/info.txt"));
            assert_eq!(shown_paths(&entries), vec![base]);
        }
    }

    #[test]
    fn owner_large_cpp_project_keeps_include_while_standalone_sdks_are_excluded() {
        let mut entries: Vec<String> = vec![
            "big-cpp/CMakeLists.txt".into(),
            "big-cpp/README.md".into(),
            "big-cpp/build/CMakeCache.txt".into(),
            "big-cpp/build/CMakeFiles/a.o".into(),
            "MyOldStuff/doc1.pdf".into(),
            "MyOldStuff/doc2.pdf".into(),
            "MyOldStuff/doc3.pdf".into(),
            "MyOldStuff/doc4.pdf".into(),
            "MyOldStuff/doc5.pdf".into(),
            "MyOldStuff/doc6.pdf".into(),
            "MyOldStuff/custom-sdk/README.md".into(),
            "eigen-3.4/CMakeLists.txt".into(),
            "eigen-3.4/README.md".into(),
        ];
        for i in 0..300 {
            entries.push(format!("big-cpp/include/m{i}.h"));
            entries.push(format!("big-cpp/src/m{i}.cpp"));
            entries.push(format!("MyOldStuff/custom-sdk/include/h{i}.h"));
            entries.push(format!("eigen-3.4/Eigen/src/Core/h{i}.h"));
        }
        for i in 0..100 {
            entries.push(format!("eigen-3.4/unsupported/Eigen/h{i}.h"));
        }
        assert_eq!(
            shown_paths(&entries),
            vec!["MyOldStuff/custom-sdk", "big-cpp/build", "eigen-3.4"]
        );
    }

    #[test]
    fn ecosystems_and_silent_pycache_and_packed_ffi_match() {
        let mut entries: Vec<String> = vec![
            "thesis/paper.tex".into(),
            "thesis/__pycache__/analysis.cpython-312.pyc".into(),
            "thesis/ml_env/pyvenv.cfg".into(),
            "thesis/ml_env/bin/python".into(),
            "ios-app/Podfile".into(),
            "ios-app/Pods/Manifest.lock".into(),
            "ios-app/Pods/Lib/a.swift".into(),
            "go-app/go.mod".into(),
            "go-app/vendor/modules.txt".into(),
            "go-app/vendor/pkg/a.go".into(),
            "rust-app/Cargo.toml".into(),
            "rust-app/src/main.rs".into(),
            "rust-app/target/CACHEDIR.TAG".into(),
            "rust-app/target/debug/app".into(),
            "unity-game/Assets/Player.cs".into(),
            "unity-game/ProjectSettings/ProjectVersion.txt".into(),
            "unity-game/Library/ArtifactDB".into(),
            "Downloads/App.app/Contents/Info.plist".into(),
            "Downloads/SDK.framework/Headers/API.h".into(),
        ];
        for i in 0..35 {
            entries.push(format!("toolchain/bin/t{i}"));
            entries.push(format!("toolchain/lib/l{i}.a"));
            entries.push(format!("toolchain/share/s{i}.txt"));
        }
        let all = detect_tree_packages(entries.iter().map(String::as_str));
        assert!(
            all.iter()
                .any(|h| h.rel_path == "thesis/__pycache__" && h.silent)
        );
        let shown: Vec<String> = all
            .iter()
            .filter(|h| !h.silent && !h.empty)
            .map(|h| h.rel_path.clone())
            .collect();
        assert_eq!(
            shown,
            vec![
                "Downloads/App.app",
                "Downloads/SDK.framework",
                "go-app/vendor",
                "ios-app/Pods",
                "rust-app/target",
                "thesis/ml_env",
                "toolchain",
                "unity-game/Library",
            ]
        );
        assert!(is_silent_cache_dir_name("__pycache__"));
        assert!(is_silent_cache_dir_name("__PYCACHE__"));
        assert!(!is_silent_cache_dir_name("node_modules"));

        let encode_classify =
            |name: &str, cdirs: &[&str], cfiles: &[&str], sdirs: &[&str], sfiles: &[&str]| {
                let mut buf = Vec::new();
                let push_str = |b: &mut Vec<u8>, s: &str| {
                    b.extend_from_slice(&(s.len() as u32).to_le_bytes());
                    b.extend_from_slice(s.as_bytes());
                };
                let push_list = |b: &mut Vec<u8>, items: &[&str]| {
                    b.extend_from_slice(&(items.len() as u32).to_le_bytes());
                    for item in items {
                        push_str(b, item);
                    }
                };
                push_str(&mut buf, name);
                push_list(&mut buf, cdirs);
                push_list(&mut buf, cfiles);
                push_list(&mut buf, sdirs);
                push_list(&mut buf, sfiles);
                buf
            };
        assert_eq!(
            classify_immediate_dir_binary(&encode_classify(
                "__pycache__",
                &[],
                &["a.pyc"],
                &["src"],
                &["main.py"]
            )),
            Some(ImmediateDirClass::SilentCache)
        );
        assert_eq!(
            classify_immediate_dir_binary(&encode_classify(
                "Pods",
                &["Headers"],
                &["Manifest.lock"],
                &["App"],
                &["Podfile"]
            )),
            Some(ImmediateDirClass::ExcludePackage)
        );
        assert_eq!(
            classify_immediate_dir_binary(&encode_classify(
                "Pods",
                &[],
                &["ep1\npart2.mp3"],
                &["Notes"],
                &["todo\tlist.md"]
            )),
            Some(ImmediateDirClass::Keep)
        );
        assert_eq!(classify_immediate_dir_binary(&[0xff, 0xff]), None);
    }

    #[test]
    fn merge_prefixes_drops_nested_descendants_and_respects_boundaries() {
        let merged = merge_package_prefixes(vec![
            "a/b/c".into(),
            "a/b".into(),
            "a/b2".into(),
            "a/b".into(),
            String::new(),
        ]);
        assert_eq!(merged, vec!["a/b", "a/b2"]);
        assert!(path_in_prefix("a/b/file.txt", "a/b"));
        assert!(!path_in_prefix("a/b2/file.txt", "a/b"));
        assert!(path_in_prefix_ci("A/B/File.txt", "a/b"));
        assert!(!path_in_prefix_ci("A/B2/File.txt", "a/b"));
    }

    #[test]
    fn watched_root_is_never_excluded_even_when_all_files_are_headers() {
        let entries: Vec<String> = (0..400).map(|i| format!("h{i}.h")).collect();
        assert!(shown_paths(&entries).is_empty());
    }

    #[test]
    fn tier2_sdks_cargo_vendor_threshold_compiled_tree_and_lf_wire() {
        let mut entries: Vec<String> = vec![
            // Small first-party vendor (< 10 Cargo.toml subdirs) stays in.
            "small-rust/Cargo.toml".into(),
            "small-rust/vendor/crate_a/Cargo.toml".into(),
            "small-rust/vendor/crate_a/src/lib.rs".into(),
            "small-rust/vendor/crate_b/Cargo.toml".into(),
            "small-rust/vendor/crate_b/src/lib.rs".into(),
            // Large cargo vendor (>= 10 Cargo.toml subdirs) excluded.
            "big-rust/Cargo.toml".into(),
            // Go SDK, Flutter SDK, Boost dist, Named SDK, installed pkgconfig lib, unix tool prefix, Win runtime.
            "go-sdk/VERSION".into(),
            "flutter-sdk/version".into(),
            "boost-dist/Jamroot".into(),
            "watch-sdk/bin/compiler".into(),
            "watch-sdk/share/devices.json".into(),
            "watch-sdk/doc/index.html".into(),
            "abseil/include/a.h".into(),
            "abseil/lib/pkgconfig/absl.pc".into(),
            "cmake-tool/bin/cmake".into(),
            "cmake-tool/share/man/cmake.1".into(),
            "win-py/Scripts/pip.exe".into(),
            "win-py/Lib/os.py".into(),
            "win-py/DLLs/ssl.pyd".into(),
            // Empty node_modules passed via trailing slash -> omitted from shown, marked E in LF output.
            "empty-proj/node_modules/".into(),
        ];
        for i in 0..12 {
            entries.push(format!("big-rust/vendor/dep_{i}/Cargo.toml"));
            entries.push(format!("big-rust/vendor/dep_{i}/src/lib.rs"));
        }
        for i in 0..35 {
            entries.push(format!("go-sdk/bin/tool{i}"));
            entries.push(format!("go-sdk/pkg/p{i}.a"));
            entries.push(format!("go-sdk/src/s{i}.go"));
            entries.push(format!("flutter-sdk/bin/f{i}"));
            entries.push(format!("flutter-sdk/packages/p{i}.dart"));
            entries.push(format!("flutter-sdk/engine/e{i}.txt"));
            entries.push(format!("boost-dist/boost/b{i}.hpp"));
            entries.push(format!("boost-dist/libs/l{i}.cpp"));
            entries.push(format!("watch-sdk/doc/p{i}.html"));
            entries.push(format!("abseil/include/h{i}.h"));
            entries.push(format!("cmake-tool/share/doc{i}.rst"));
            entries.push(format!("win-py/Lib/m{i}.py"));
        }
        // Compiled-artifact tree (>= 100 files, >= 50% compiled).
        for i in 0..110 {
            entries.push(format!("compiled-libs/lib_{i}.a"));
        }
        entries.push("compiled-libs/README.md".into());

        assert_eq!(
            shown_paths(&entries),
            vec![
                "abseil",
                "big-rust/vendor",
                "boost-dist",
                "cmake-tool",
                "compiled-libs",
                "flutter-sdk",
                "go-sdk",
                "watch-sdk",
                "win-py",
            ]
        );
        let mut wire_in = Vec::new();
        let all_wire_entries: Vec<(&str, bool)> = entries
            .iter()
            .map(|e| {
                if let Some(trimmed) = e.strip_suffix('/') {
                    (trimmed, true)
                } else {
                    (e.as_str(), false)
                }
            })
            .chain(std::iter::once((
                "weird\nname\tdir/node_modules/a.js",
                false,
            )))
            .collect();
        wire_in.extend_from_slice(&(all_wire_entries.len() as u32).to_le_bytes());
        for (path, is_empty_dir) in &all_wire_entries {
            wire_in.push(u8::from(*is_empty_dir));
            wire_in.extend_from_slice(&(path.len() as u32).to_le_bytes());
            wire_in.extend_from_slice(path.as_bytes());
        }
        let wire_out = detect_tree_packages_binary(&wire_in).unwrap();
        let mut r = WireReader::new(&wire_out);
        let count = r.read_u32().unwrap() as usize;
        let mut decoded = Vec::with_capacity(count);
        for _ in 0..count {
            let kind = r.read_u8().unwrap();
            let path = r.read_str().unwrap().to_owned();
            decoded.push((kind, path));
        }
        assert!(r.is_eof());
        assert!(decoded.contains(&(3, "empty-proj/node_modules".into())));
        assert!(decoded.contains(&(2, "big-rust/vendor".into())));
        assert!(decoded.contains(&(2, "weird\nname\tdir/node_modules".into())));
        assert!(!decoded.iter().any(|(_, p)| p.contains("small-rust")));
        assert!(detect_tree_packages_binary(&[0xff, 0xff, 0xff, 0xff]).is_none());
        assert!(path_under_prefixes("a/b/c.txt", &["a/b".into()]));
        assert!(!path_under_prefixes("a/b2/c.txt", &["a/b".into()]));
        assert!(path_under_prefixes_ci("A/B/c.txt", &["a/b".into()]));
        assert!(!path_under_prefixes_ci("A/B2/c.txt", &["a/b".into()]));
    }
}
