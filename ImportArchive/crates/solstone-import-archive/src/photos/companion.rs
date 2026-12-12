// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use std::collections::{BTreeMap, BTreeSet};

use serde_json::Value;
use solstone_folder_sync::photo_contract::{
    CandidateLocation, CaptureTimeEvidence, CaptureTimePrecision, CaptureTimeProvenance,
};

#[derive(Clone, Default, PartialEq)]
pub(super) struct Companion {
    title: Option<String>,
    pub instant: Option<String>,
    pub location: Option<CandidateLocation>,
    pub shared: bool,
    pub favorite: bool,
    pub trashed: bool,
}

fn location(value: &Value) -> Option<CandidateLocation> {
    let latitude = value.get("latitude")?.as_f64()?;
    let longitude = value.get("longitude")?.as_f64()?;
    if (latitude == 0.0 && longitude == 0.0)
        || !(-90.0..=90.0).contains(&latitude)
        || !(-180.0..=180.0).contains(&longitude)
    {
        return None;
    }
    Some(CandidateLocation {
        latitude,
        longitude,
        altitude: None,
        horizontal_accuracy_m: None,
    })
}

impl Companion {
    pub fn parse(raw: &[u8]) -> Result<Option<Self>, ()> {
        let v: Value = serde_json::from_slice(raw).map_err(|_| ())?;
        if v.get("albumData").is_some()
            || ![
                "photoTakenTime",
                "googlePhotosOrigin",
                "creationTime",
                "favorited",
                "trashed",
            ]
            .iter()
            .any(|k| v.get(k).is_some())
        {
            return Ok(None);
        }
        let title = v
            .get("title")
            .and_then(Value::as_str)
            .filter(|t| !t.is_empty())
            .map(str::to_owned);
        if title.as_ref().is_some_and(|t| t.len() > 1024) {
            return Err(());
        }
        let instant = v
            .pointer("/photoTakenTime/timestamp")
            .and_then(|x| x.as_i64().or_else(|| x.as_str()?.parse().ok()))
            .and_then(|sec| jiff::Timestamp::from_second(sec).ok())
            .filter(|ts| jiff::tz::Offset::UTC.to_datetime(*ts).year() > 0)
            .map(|ts| ts.to_string());
        let origin = &v["googlePhotosOrigin"];
        Ok(Some(Self {
            title,
            instant,
            location: location(&v["geoDataExif"]).or_else(|| location(&v["geoData"])),
            shared: origin.get("fromPartnerSharing").is_some()
                || origin.get("fromSharedAlbum").is_some(),
            favorite: v["favorited"] == true || v["favorite"] == true,
            trashed: v["trashed"] == true,
        }))
    }

    pub fn time(&self, fallback: &CaptureTimeEvidence) -> CaptureTimeEvidence {
        let Some(instant) = &self.instant else {
            return fallback.clone();
        };
        let recorded_offset_seconds = match fallback {
            CaptureTimeEvidence::ExactInstant {
                recorded_offset_seconds,
                ..
            } => *recorded_offset_seconds,
            _ => None,
        };
        CaptureTimeEvidence::ExactInstant {
            instant: instant.clone(),
            recorded_offset_seconds,
            precision: CaptureTimePrecision::Second,
            provenance: CaptureTimeProvenance::Sidecar,
        }
    }
}

fn split_counter(stem: &str) -> Option<(&str, &str)> {
    let (base, counter) = stem.strip_suffix(')')?.rsplit_once('(')?;
    if !counter.is_empty() && counter.bytes().all(|b| b.is_ascii_digit()) {
        Some((base, &stem[base.len()..]))
    } else {
        None
    }
}

pub(super) fn unedited(name: &str) -> Option<String> {
    let (stem, ext) = name.rsplit_once('.')?;
    let (bare, suffix) = split_counter(stem).unwrap_or((stem, ""));
    [
        "-edited",
        "-modifié",
        "-modificato",
        "-bearbeitet",
        "-editado",
        "-bewerkt",
        "-redigerad",
        "-muokattu",
        "-modificada",
        "-edytowane",
        "-upraveno",
        "-編集済み",
        "-수정됨",
        "-изменено",
    ]
    .iter()
    .find_map(|tag| bare.strip_suffix(tag))
    .map(|base| format!("{base}{suffix}.{ext}"))
}

// Index the small set of plausible companion stems once. A truncated prefix
// shared by several members requires an exact title to disambiguate.
fn stems(name: &str) -> BTreeSet<String> {
    let mut roots = vec![(name.to_owned(), "")];
    if let Some((base, ext)) = name.rsplit_once('.')
        && let Some((stem, n)) = split_counter(base)
    {
        roots.push((format!("{stem}.{ext}"), n));
    }
    let mut names = BTreeSet::new();
    for (root, counter) in roots {
        for suffix in ["", ".supplemental-metadata", ".supple"] {
            let full = format!("{root}{suffix}");
            names.insert(format!("{full}{counter}"));
            let mut units = 0;
            let utf16: String = full
                .chars()
                .take_while(|c| {
                    units += c.len_utf16();
                    units <= 46
                })
                .collect();
            names.insert(format!("{utf16}{counter}"));
            names.insert(format!(
                "{}{counter}",
                full.chars().take(46).collect::<String>()
            ));
        }
    }
    names
}

#[derive(Default)]
pub(super) struct Directory {
    pub companions: BTreeMap<String, Vec<Companion>>,
    pub media: BTreeSet<String>,
}

#[derive(Default)]
pub(super) struct Matches {
    pub paired: BTreeMap<String, Companion>,
    pub ambiguous: BTreeSet<String>,
}

impl Directory {
    pub fn resolve(self) -> Matches {
        let mut matches = Matches::default();
        let mut possible: BTreeMap<String, Vec<&str>> = BTreeMap::new();
        for name in &self.media {
            for stem in stems(name) {
                if self.companions.contains_key(&stem) {
                    possible.entry(stem).or_default().push(name);
                }
            }
        }
        for (stem, sidecars) in self.companions {
            let Some(names) = possible.get(&stem) else {
                continue;
            };
            for companion in sidecars {
                let targets: Vec<_> = names
                    .iter()
                    .copied()
                    .filter(|name| {
                        companion.title.as_deref().is_none_or(|title| {
                            title == *name
                                || name
                                    .rsplit_once('.')
                                    .and_then(|(s, ext)| {
                                        Some(format!("{}.{}", split_counter(s)?.0, ext))
                                    })
                                    .as_deref()
                                    == Some(title)
                        })
                    })
                    .collect();
                let [name] = targets.as_slice() else {
                    matches
                        .ambiguous
                        .extend(names.iter().map(|name| name.to_string()));
                    continue;
                };
                if matches
                    .paired
                    .get(*name)
                    .is_some_and(|previous| previous != &companion)
                {
                    matches.ambiguous.insert(name.to_string());
                } else {
                    matches.paired.insert(name.to_string(), companion);
                }
            }
        }
        matches
    }
}
