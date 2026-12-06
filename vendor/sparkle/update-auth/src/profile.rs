// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! `solpbc-update-auth/1` strict COSE_Sign1 ML-DSA-65 verification.

use aws_lc_rs::digest;
use aws_lc_rs::signature::{ED25519, ML_DSA_65, UnparsedPublicKey};

use crate::cbor::{Value, decode, encode};

pub const COSE_SIGN1_TAG: u64 = 18;
pub const ALG_ML_DSA_65_NINT: u64 = 48; // COSE alg -49 = -1 - 48
pub const PUBLIC_KEY_LEN: usize = 1952;
pub const SIGNATURE_LEN: usize = 3309;
pub const ED25519_PUBLIC_KEY_LEN: usize = 32;
pub const ED25519_SIGNATURE_LEN: usize = 64;

pub const TYP_OFFER: &str = "application/vnd.solpbc.update-offer.v1+cbor";
pub const TYP_POLICY: &str = "application/vnd.solpbc.update-policy.v1+cbor";
pub const TYP_TRANSITION: &str = "application/vnd.solpbc.update-root-transition.v1+cbor";

pub const PRODUCT_MACOS_DESKTOP: &str = "solstone-macos";
pub const PRODUCT_MACOS_JOURNAL: &str = "solstone-journal-macos";
pub const BUNDLE_ID_MACOS_DESKTOP: &str = "app.solstone.observer";
pub const BUNDLE_ID_MACOS_JOURNAL: &str = "app.solstone.journal";
pub const LANE_RELEASE: &str = "release";
pub const KIND_DMG: &str = "dmg";

pub const PRODUCTION_ROOT_KID_HEX: &str =
    "fb5e780adab5e79a9afabc56b3cb83410f97ae0f4adf431170b382e935cc22bd";

static ACTIVE_ROOT_PUB: &[u8; PUBLIC_KEY_LEN] =
    include_bytes!(concat!(env!("OUT_DIR"), "/active-root.pub"));

// Exact byte bounds from solpbc-update-auth/1 profile.
pub const MAX_OFFER_BYTES: usize = 128 * 1024;
pub const MAX_POLICY_BYTES: usize = 64 * 1024;
pub const MAX_TRANSITION_BYTES: usize = 16 * 1024;
pub const MAX_BUNDLE_BYTES: usize = 1024 * 1024;
pub const MAX_DMG_BYTES: u64 = 1024 * 1024 * 1024;
pub const MAX_TRANSITIONS: usize = 64;
pub const MAX_SIGNERS: usize = 16;
pub const MAX_SCOPES: usize = 16;
pub const MAX_LANES: usize = 8;
pub const MAX_REVOKED: usize = 256;
pub const MAX_TARGETS: usize = 256;
pub const MAX_PATH_BYTES: usize = 255;

pub const DAY: u64 = 86_400;
pub const POLICY_MAX_VALIDITY: u64 = 90 * DAY;
pub const OFFER_MAX_VALIDITY: u64 = 30 * DAY;
pub const CLOCK_SKEW: u64 = 300;
pub const ARCHES: [&str; 2] = ["aarch64", "x86_64"];

// Status codes matching include/solpbc_update_auth.h.
pub const STATUS_OK: i32 = 0;
pub const STATUS_INVALID_ARG: i32 = 1;
pub const STATUS_IO: i32 = 2;
pub const STATUS_TOO_LARGE: i32 = 3;
pub const STATUS_CBOR: i32 = 4;
pub const STATUS_PIN: i32 = 5;
pub const STATUS_TRANSITION: i32 = 6;
pub const STATUS_POLICY_SIG: i32 = 7;
pub const STATUS_POLICY_EXPIRED: i32 = 8;
pub const STATUS_POLICY_FUTURE: i32 = 9;
pub const STATUS_POLICY_ROLLBACK: i32 = 10;
pub const STATUS_OFFER_SIG: i32 = 11;
pub const STATUS_SIGNER_REVOKED: i32 = 12;
pub const STATUS_SIGNER_UNKNOWN: i32 = 13;
pub const STATUS_SIGNER_SCOPE: i32 = 14;
pub const STATUS_OFFER_EXPIRED: i32 = 15;
pub const STATUS_OFFER_FUTURE: i32 = 16;
pub const STATUS_OFFER_SCOPE: i32 = 17;
pub const STATUS_OFFER_SEQUENCE: i32 = 18;
pub const STATUS_OFFER_CONFLICT: i32 = 19;
pub const STATUS_OFFER_DOWNGRADE: i32 = 20;
pub const STATUS_OFFER_MISMATCH: i32 = 21;
pub const STATUS_FEED_LAG: i32 = 22;
pub const STATUS_UNSUPPORTED_ARCH: i32 = 23;
pub const STATUS_ED_MISSING: i32 = 24;
pub const STATUS_ED_INVALID: i32 = 25;
pub const STATUS_LENGTH_MISMATCH: i32 = 26;
pub const STATUS_DIGEST_MISMATCH: i32 = 27;
pub const STATUS_NOT_REGULAR: i32 = 28;
pub const STATUS_STATE_CORRUPT: i32 = 29;
pub const STATUS_STATE_CONFLICT: i32 = 30;
pub const STATUS_PRIVILEGE: i32 = 31;

pub type Kid = [u8; 32];

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Refusal {
    pub status: i32,
    pub code: &'static str,
    pub detail: String,
}

impl std::fmt::Display for Refusal {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}: {}", self.code, self.detail)
    }
}

impl std::error::Error for Refusal {}

pub type R<T> = Result<T, Refusal>;

pub fn refuse<T>(status: i32, code: &'static str, detail: impl Into<String>) -> R<T> {
    Err(Refusal {
        status,
        code,
        detail: detail.into(),
    })
}

pub fn sha256(bytes: &[u8]) -> [u8; 32] {
    digest::digest(&digest::SHA256, bytes)
        .as_ref()
        .try_into()
        .expect("sha256 is 32 bytes")
}

pub fn kid_of(public_key: &[u8]) -> Kid {
    sha256(public_key)
}

pub fn hex(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        use std::fmt::Write;
        let _ = write!(&mut out, "{b:02x}");
    }
    out
}

pub fn is_hex64(s: &str) -> bool {
    s.len() == 64 && s.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

pub fn unhex32(s: &str) -> Option<[u8; 32]> {
    if !is_hex64(s) {
        return None;
    }
    let mut out = [0u8; 32];
    for (i, slot) in out.iter_mut().enumerate() {
        *slot = u8::from_str_radix(&s[i * 2..i * 2 + 2], 16).ok()?;
    }
    Some(out)
}

/// Strict RFC 4648 standard base64 decoder (with canonical padding and zero whitespace).
pub fn decode_base64_strict(input: &str) -> Option<Vec<u8>> {
    let bytes = input.as_bytes();
    if bytes.is_empty() || !bytes.len().is_multiple_of(4) {
        return None;
    }
    let val = |c: u8| -> Option<u8> {
        match c {
            b'A'..=b'Z' => Some(c - b'A'),
            b'a'..=b'z' => Some(c - b'a' + 26),
            b'0'..=b'9' => Some(c - b'0' + 52),
            b'+' => Some(62),
            b'/' => Some(63),
            _ => None,
        }
    };
    let mut out = Vec::with_capacity((bytes.len() / 4) * 3);
    let chunks = bytes.len() / 4;
    for (idx, chunk) in bytes.chunks_exact(4).enumerate() {
        let is_last = idx + 1 == chunks;
        let a = val(chunk[0])?;
        let b = val(chunk[1])?;
        if chunk[2] == b'=' {
            if !is_last || chunk[3] != b'=' || (b & 0x0f) != 0 {
                return None;
            }
            out.push((a << 2) | (b >> 4));
        } else if chunk[3] == b'=' {
            if !is_last {
                return None;
            }
            let c = val(chunk[2])?;
            if (c & 0x03) != 0 {
                return None;
            }
            out.push((a << 2) | (b >> 4));
            out.push((b << 4) | (c >> 2));
        } else {
            let c = val(chunk[2])?;
            let d = val(chunk[3])?;
            out.push((a << 2) | (b >> 4));
            out.push((b << 4) | (c >> 2));
            out.push((c << 6) | d);
        }
    }
    Some(out)
}

pub fn verify_ed25519(public_key: &[u8; 32], message: &[u8], signature: &[u8; 64]) -> bool {
    UnparsedPublicKey::new(&ED25519, public_key)
        .verify(message, signature)
        .is_ok()
}

pub fn parse_semver_triple(s: &str) -> R<[u64; 3]> {
    let parts: Vec<&str> = s.split('.').collect();
    if parts.len() != 3 {
        return refuse(
            STATUS_INVALID_ARG,
            "version-invalid",
            format!("short version {s:?} must be major.minor.patch"),
        );
    }
    let mut out = [0u64; 3];
    for (i, part) in parts.into_iter().enumerate() {
        if part.is_empty()
            || !part.bytes().all(|b| b.is_ascii_digit())
            || (part.len() > 1 && part.starts_with('0'))
        {
            return refuse(
                STATUS_INVALID_ARG,
                "version-invalid",
                format!("short version {s:?} has invalid numeric component {part:?}"),
            );
        }
        out[i] = part.parse::<u64>().map_err(|_| Refusal {
            status: STATUS_INVALID_ARG,
            code: "version-invalid",
            detail: format!("short version {s:?} overflows u64"),
        })?;
    }
    Ok(out)
}

pub fn product_for_bundle_id(bundle_id: &str) -> R<&'static str> {
    match bundle_id {
        BUNDLE_ID_MACOS_DESKTOP => Ok(PRODUCT_MACOS_DESKTOP),
        BUNDLE_ID_MACOS_JOURNAL => Ok(PRODUCT_MACOS_JOURNAL),
        _ => refuse(
            STATUS_OFFER_SCOPE,
            "bundle-id-unsupported",
            format!("unsupported host bundle identifier {bundle_id:?}"),
        ),
    }
}

pub fn canonical_mac_target_path(product: &str, version: [u64; 3], revision: u64) -> R<String> {
    if revision == 0 {
        return refuse(
            STATUS_OFFER_SCOPE,
            "release-revision",
            "macOS release build revision must be >= 1",
        );
    }
    let v = format!("{}.{}.{}", version[0], version[1], version[2]);
    match product {
        PRODUCT_MACOS_DESKTOP => Ok(format!("solstone-macos/releases/v{v}/solstone-{v}.dmg")),
        PRODUCT_MACOS_JOURNAL => Ok(format!(
            "journal-macos/releases/v{v}/build-{revision}/journal-{v}-build-{revision}.dmg"
        )),
        _ => refuse(
            STATUS_OFFER_SCOPE,
            "product-unsupported",
            format!("unsupported macOS update product {product:?}"),
        ),
    }
}

pub fn active_root_pin() -> R<Root> {
    let root = Root::new(1, ACTIVE_ROOT_PUB.to_vec())?;
    #[cfg(not(feature = "qualification-test-authority"))]
    {
        if hex(&root.kid) != PRODUCTION_ROOT_KID_HEX {
            return refuse(
                STATUS_PIN,
                "pin-invalid",
                "compiled production root public key does not match expected key identifier",
            );
        }
    }
    Ok(root)
}

pub fn verify_raw_mldsa65(public_key: &[u8], msg: &[u8], sig: &[u8]) -> bool {
    public_key.len() == PUBLIC_KEY_LEN
        && sig.len() == SIGNATURE_LEN
        && UnparsedPublicKey::new(&ML_DSA_65, public_key)
            .verify(msg, sig)
            .is_ok()
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Sign1 {
    pub protected: Vec<u8>,
    pub kid: Kid,
    pub typ: String,
    pub payload: Vec<u8>,
    pub signature: Vec<u8>,
}

pub fn sig_structure(protected: &[u8], payload: &[u8]) -> Vec<u8> {
    encode(&Value::Array(vec![
        Value::text("Signature1"),
        Value::Bytes(protected.to_vec()),
        Value::Bytes(Vec::new()),
        Value::Bytes(payload.to_vec()),
    ]))
}

fn decode_bounded_cbor(bytes: &[u8], max: usize, what: &str) -> R<Value> {
    if bytes.len() > max {
        return refuse(
            STATUS_TOO_LARGE,
            "too-large",
            format!("{what} is {} bytes, limit {max}", bytes.len()),
        );
    }
    decode(bytes).map_err(|e| Refusal {
        status: STATUS_CBOR,
        code: "cbor",
        detail: format!("{what}: {}", e.0),
    })
}

fn parse_sign1_value(v: &Value) -> R<Sign1> {
    let Value::Tag(COSE_SIGN1_TAG, inner) = v else {
        return refuse(STATUS_CBOR, "cose-shape", "not a tagged COSE_Sign1");
    };
    let Value::Array(items) = inner.as_ref() else {
        return refuse(STATUS_CBOR, "cose-shape", "COSE_Sign1 is not an array");
    };
    let [
        Value::Bytes(protected),
        Value::Map(unprotected),
        Value::Bytes(payload),
        Value::Bytes(signature),
    ] = items.as_slice()
    else {
        return refuse(
            STATUS_CBOR,
            "cose-shape",
            "COSE_Sign1 must be [bstr, map, bstr, bstr]",
        );
    };
    if !unprotected.is_empty() {
        return refuse(
            STATUS_CBOR,
            "cose-unprotected",
            "the unprotected header must be empty",
        );
    }
    if signature.len() != SIGNATURE_LEN {
        return refuse(
            STATUS_CBOR,
            "cose-signature-length",
            "signature is not 3309 bytes",
        );
    }
    let header = decode(protected).map_err(|e| Refusal {
        status: STATUS_CBOR,
        code: "cose-protected",
        detail: e.0.into(),
    })?;
    let Value::Map(entries) = header else {
        return refuse(STATUS_CBOR, "cose-protected", "protected header is not a map");
    };
    let [
        (Value::Uint(1), Value::Nint(alg)),
        (Value::Uint(4), Value::Bytes(kid)),
        (Value::Uint(16), Value::Text(typ)),
    ] = entries.as_slice()
    else {
        return refuse(
            STATUS_CBOR,
            "cose-protected",
            "protected header must be exactly {1: alg, 4: kid, 16: typ}",
        );
    };
    if *alg != ALG_ML_DSA_65_NINT {
        return refuse(STATUS_CBOR, "cose-alg", "algorithm is not ML-DSA-65 (-49)");
    }
    let kid: Kid = kid.as_slice().try_into().map_err(|_| Refusal {
        status: STATUS_CBOR,
        code: "cose-kid",
        detail: "kid is not 32 bytes".into(),
    })?;
    Ok(Sign1 {
        protected: protected.clone(),
        kid,
        typ: typ.clone(),
        payload: payload.clone(),
        signature: signature.clone(),
    })
}

pub fn parse_sign1(bytes: &[u8], max: usize, typ: &str) -> R<Sign1> {
    let s = parse_sign1_value(&decode_bounded_cbor(bytes, max, "COSE_Sign1")?)?;
    if s.typ != typ {
        return refuse(
            STATUS_CBOR,
            "cose-typ",
            format!("document type is {:?}, want {typ:?}", s.typ),
        );
    }
    Ok(s)
}

fn verify_sign1(s: &Sign1, public_key: &[u8], sig_status: i32) -> R<()> {
    if kid_of(public_key) != s.kid {
        return refuse(sig_status, "kid-mismatch", "header kid does not name this key");
    }
    if !verify_raw_mldsa65(
        public_key,
        &sig_structure(&s.protected, &s.payload),
        &s.signature,
    ) {
        return refuse(
            sig_status,
            "signature-invalid",
            "ML-DSA-65 signature does not verify",
        );
    }
    Ok(())
}

struct Fields(Vec<(String, Value)>);

impl Fields {
    fn exact(v: Value, keys: &[&str], what: &str) -> R<Fields> {
        let Value::Map(entries) = v else {
            return refuse(STATUS_CBOR, "payload-shape", format!("{what} is not a map"));
        };
        let mut out = Vec::with_capacity(entries.len());
        for (k, v) in entries {
            let Value::Text(k) = k else {
                return refuse(
                    STATUS_CBOR,
                    "payload-shape",
                    format!("{what} has a non-text key"),
                );
            };
            out.push((k, v));
        }
        let mut have: Vec<&str> = out.iter().map(|(k, _)| k.as_str()).collect();
        have.sort_unstable();
        let mut want = keys.to_vec();
        want.sort_unstable();
        if have != want {
            return refuse(
                STATUS_CBOR,
                "payload-fields",
                format!("{what} has keys {have:?}, want exactly {want:?}"),
            );
        }
        Ok(Fields(out))
    }

    fn take(&mut self, key: &str) -> Value {
        let i = self
            .0
            .iter()
            .position(|(k, _)| k == key)
            .expect("checked by exact");
        self.0.swap_remove(i).1
    }

    fn uint(&mut self, key: &str) -> R<u64> {
        match self.take(key) {
            Value::Uint(n) => Ok(n),
            _ => refuse(
                STATUS_CBOR,
                "payload-type",
                format!("{key} is not an unsigned integer"),
            ),
        }
    }

    fn text(&mut self, key: &str) -> R<String> {
        match self.take(key) {
            Value::Text(s) => Ok(s),
            _ => refuse(STATUS_CBOR, "payload-type", format!("{key} is not text")),
        }
    }

    fn bytes(&mut self, key: &str, len: usize) -> R<Vec<u8>> {
        match self.take(key) {
            Value::Bytes(b) if b.len() == len => Ok(b),
            _ => refuse(
                STATUS_CBOR,
                "payload-type",
                format!("{key} is not a {len}-byte string"),
            ),
        }
    }

    fn kid(&mut self, key: &str) -> R<Kid> {
        Ok(self.bytes(key, 32)?.try_into().expect("32 bytes"))
    }

    fn array(&mut self, key: &str, min: usize, max: usize) -> R<Vec<Value>> {
        match self.take(key) {
            Value::Array(a) if a.len() >= min && a.len() <= max => Ok(a),
            Value::Array(a) => refuse(
                STATUS_CBOR,
                "payload-count",
                format!("{key} has {} items, allowed {min}..={max}", a.len()),
            ),
            _ => refuse(STATUS_CBOR, "payload-type", format!("{key} is not an array")),
        }
    }
}

pub fn is_token(s: &str) -> bool {
    let b = s.as_bytes();
    !b.is_empty()
        && b.len() <= 64
        && (b[0].is_ascii_lowercase() || b[0].is_ascii_digit())
        && b.iter()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || b"._-".contains(c))
}

pub fn is_target_path(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= MAX_PATH_BYTES
        && s.split('/').all(|seg| {
            !seg.is_empty()
                && seg != "."
                && seg != ".."
                && seg
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || b"._+-".contains(&c))
        })
}

fn token(s: String, what: &str) -> R<String> {
    if is_token(&s) {
        Ok(s)
    } else {
        refuse(
            STATUS_CBOR,
            "payload-token",
            format!("{what} {s:?} is not a token"),
        )
    }
}

fn strictly_sorted<T: Ord>(items: &[T], what: &str) -> R<()> {
    if items.windows(2).all(|w| w[0] < w[1]) {
        Ok(())
    } else {
        refuse(
            STATUS_CBOR,
            "payload-order",
            format!("{what} must be sorted and unique"),
        )
    }
}

fn texts(items: Vec<Value>, what: &str) -> R<Vec<String>> {
    let mut out = Vec::with_capacity(items.len());
    for item in items {
        let Value::Text(s) = item else {
            return refuse(
                STATUS_CBOR,
                "payload-type",
                format!("{what} item is not text"),
            );
        };
        out.push(token(s, what)?);
    }
    strictly_sorted(&out, what)?;
    Ok(out)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Scope {
    pub product: String,
    pub lanes: Vec<String>,
    pub arches: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PolicySigner {
    pub kid: Kid,
    pub public_key: Vec<u8>,
    pub role: String,
    pub scopes: Vec<Scope>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Policy {
    pub root_generation: u64,
    pub root_kid: Kid,
    pub generation: u64,
    pub issued: u64,
    pub expires: u64,
    pub signers: Vec<PolicySigner>,
    pub revoked: Vec<Kid>,
}

impl Policy {
    pub fn from_payload(payload: &[u8]) -> R<Policy> {
        let v = decode_bounded_cbor(payload, MAX_POLICY_BYTES, "policy payload")?;
        let mut f = Fields::exact(
            v,
            &[
                "v",
                "root_generation",
                "root_kid",
                "generation",
                "issued",
                "expires",
                "signers",
                "revoked",
            ],
            "policy",
        )?;
        if f.uint("v")? != 1 {
            return refuse(STATUS_CBOR, "payload-version", "policy v is not 1");
        }
        let root_generation = f.uint("root_generation")?;
        let root_kid = f.kid("root_kid")?;
        let generation = f.uint("generation")?;
        let issued = f.uint("issued")?;
        let expires = f.uint("expires")?;
        if root_generation == 0 || generation == 0 {
            return refuse(STATUS_CBOR, "payload-range", "generations start at 1");
        }
        if expires <= issued || expires - issued > POLICY_MAX_VALIDITY {
            return refuse(
                STATUS_CBOR,
                "policy-validity",
                "policy validity must be positive and at most 90 days",
            );
        }
        let mut signers = Vec::new();
        for s in f.array("signers", 1, MAX_SIGNERS)? {
            let mut sf = Fields::exact(s, &["kid", "public_key", "role", "scopes"], "signer")?;
            let kid = sf.kid("kid")?;
            let public_key = sf.bytes("public_key", PUBLIC_KEY_LEN)?;
            if kid_of(&public_key) != kid {
                return refuse(
                    STATUS_CBOR,
                    "signer-kid",
                    "signer kid is not SHA-256 of its public key",
                );
            }
            if kid == root_kid {
                return refuse(
                    STATUS_CBOR,
                    "signer-is-root",
                    "the root cannot be a policy signer",
                );
            }
            let role = sf.text("role")?;
            if role != "release" {
                return refuse(
                    STATUS_CBOR,
                    "signer-role",
                    format!("unknown role {role:?}"),
                );
            }
            let mut scopes = Vec::new();
            for sc in sf.array("scopes", 1, MAX_SCOPES)? {
                let mut cf = Fields::exact(sc, &["arches", "lanes", "product"], "scope")?;
                let product = token(cf.text("product")?, "product")?;
                let lanes = texts(cf.array("lanes", 1, MAX_LANES)?, "lanes")?;
                let arches = texts(cf.array("arches", 1, ARCHES.len())?, "arches")?;
                if arches.iter().any(|a| !ARCHES.contains(&a.as_str())) {
                    return refuse(
                        STATUS_CBOR,
                        "scope-arch",
                        "scope arches must be aarch64 and/or x86_64",
                    );
                }
                scopes.push(Scope {
                    product,
                    lanes,
                    arches,
                });
            }
            let products: Vec<&String> = scopes.iter().map(|s| &s.product).collect();
            strictly_sorted(&products, "scopes by product")?;
            signers.push(PolicySigner {
                kid,
                public_key,
                role,
                scopes,
            });
        }
        let kids: Vec<Kid> = signers.iter().map(|s| s.kid).collect();
        strictly_sorted(&kids, "signers by kid")?;
        let mut revoked = Vec::new();
        for r in f.array("revoked", 0, MAX_REVOKED)? {
            let Value::Bytes(b) = r else {
                return refuse(STATUS_CBOR, "payload-type", "revoked item is not bytes");
            };
            let k: Kid = b.try_into().map_err(|_| Refusal {
                status: STATUS_CBOR,
                code: "payload-type",
                detail: "revoked kid is not 32 bytes".into(),
            })?;
            if kids.contains(&k) || k == root_kid {
                return refuse(
                    STATUS_CBOR,
                    "revoked-overlap",
                    "a revoked kid is also a signer or the root",
                );
            }
            revoked.push(k);
        }
        strictly_sorted(&revoked, "revoked")?;
        Ok(Policy {
            root_generation,
            root_kid,
            generation,
            issued,
            expires,
            signers,
            revoked,
        })
    }

    pub fn signer(&self, kid: &Kid) -> Option<&PolicySigner> {
        self.signers.iter().find(|s| &s.kid == kid)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Root {
    pub generation: u64,
    pub public_key: Vec<u8>,
    pub kid: Kid,
}

impl Root {
    pub fn new(generation: u64, public_key: Vec<u8>) -> R<Root> {
        if generation == 0 {
            return refuse(STATUS_PIN, "payload-range", "root generation starts at 1");
        }
        if public_key.len() != PUBLIC_KEY_LEN {
            return refuse(
                STATUS_PIN,
                "root-length",
                "root public key is not 1952 bytes",
            );
        }
        let kid = kid_of(&public_key);
        Ok(Root {
            generation,
            public_key,
            kid,
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Transition {
    pub from_generation: u64,
    pub to_generation: u64,
    pub from_kid: Kid,
    pub to_kid: Kid,
    pub to_public_key: Vec<u8>,
    pub issued: u64,
}

impl Transition {
    pub fn from_payload(payload: &[u8]) -> R<Transition> {
        let v = decode_bounded_cbor(payload, MAX_TRANSITION_BYTES, "transition payload")?;
        let mut f = Fields::exact(
            v,
            &[
                "v",
                "from_generation",
                "to_generation",
                "from_kid",
                "to_kid",
                "to_public_key",
                "issued",
            ],
            "transition",
        )?;
        if f.uint("v")? != 1 {
            return refuse(STATUS_TRANSITION, "payload-version", "transition v is not 1");
        }
        let t = Transition {
            from_generation: f.uint("from_generation")?,
            to_generation: f.uint("to_generation")?,
            from_kid: f.kid("from_kid")?,
            to_kid: f.kid("to_kid")?,
            to_public_key: f.bytes("to_public_key", PUBLIC_KEY_LEN)?,
            issued: f.uint("issued")?,
        };
        if t.from_generation == 0 || t.from_generation.checked_add(1) != Some(t.to_generation) {
            return refuse(
                STATUS_TRANSITION,
                "transition-generation",
                "to_generation must be from_generation + 1",
            );
        }
        if kid_of(&t.to_public_key) != t.to_kid || t.to_kid == t.from_kid {
            return refuse(
                STATUS_TRANSITION,
                "transition-kid",
                "to_kid must hash to_public_key and differ from from_kid",
            );
        }
        Ok(t)
    }
}

pub fn verify_transition(bytes: &[u8], current: &Root) -> R<Root> {
    let v = decode_bounded_cbor(bytes, MAX_TRANSITION_BYTES, "transition")?;
    let Value::Array(items) = v else {
        return refuse(
            STATUS_TRANSITION,
            "transition-shape",
            "transition is not an array",
        );
    };
    let [a, b] = items.as_slice() else {
        return refuse(
            STATUS_TRANSITION,
            "transition-shape",
            "transition must hold exactly two signatures",
        );
    };
    let (old, new) = (parse_sign1_value(a)?, parse_sign1_value(b)?);
    if old.typ != TYP_TRANSITION || new.typ != TYP_TRANSITION {
        return refuse(
            STATUS_TRANSITION,
            "cose-typ",
            "transition signatures must carry the transition type",
        );
    }
    if old.payload != new.payload {
        return refuse(
            STATUS_TRANSITION,
            "transition-payload",
            "the two signatures cover different payloads",
        );
    }
    let t = Transition::from_payload(&old.payload)?;
    if t.from_generation != current.generation || t.from_kid != current.kid {
        return refuse(
            STATUS_TRANSITION,
            "transition-chain",
            "transition does not start at the trusted root",
        );
    }
    if old.kid != t.from_kid || new.kid != t.to_kid {
        return refuse(
            STATUS_TRANSITION,
            "transition-signers",
            "signatures are not by from_kid then to_kid",
        );
    }
    verify_sign1(&old, &current.public_key, STATUS_TRANSITION)?;
    verify_sign1(&new, &t.to_public_key, STATUS_TRANSITION)?;
    Root::new(t.to_generation, t.to_public_key)
}

pub fn apply_transitions(start: &Root, transitions: &[Vec<u8>]) -> R<Root> {
    if transitions.len() > MAX_TRANSITIONS {
        return refuse(
            STATUS_TRANSITION,
            "too-many-transitions",
            "more than 64 transitions",
        );
    }
    let mut root = start.clone();
    for (expected_from, bytes) in (1u64..).zip(transitions.iter()) {
        let v = decode_bounded_cbor(bytes, MAX_TRANSITION_BYTES, "transition")?;
        let Value::Array(items) = v else {
            return refuse(
                STATUS_TRANSITION,
                "transition-shape",
                "transition is not an array",
            );
        };
        let [a, b] = items.as_slice() else {
            return refuse(
                STATUS_TRANSITION,
                "transition-shape",
                "transition must hold exactly two signatures",
            );
        };
        let (first, second) = (parse_sign1_value(a)?, parse_sign1_value(b)?);
        if first.typ != TYP_TRANSITION
            || second.typ != TYP_TRANSITION
            || first.payload != second.payload
        {
            return refuse(
                STATUS_TRANSITION,
                "transition-shape",
                "transition signatures must share type and payload",
            );
        }
        let from = Transition::from_payload(&first.payload)?.from_generation;
        if from != expected_from {
            return refuse(
                STATUS_TRANSITION,
                "transition-gap",
                format!("transition from {from} where {expected_from} was expected"),
            );
        }
        if from < root.generation {
            continue;
        }
        root = verify_transition(bytes, &root)?;
    }
    Ok(root)
}

pub struct Bundle {
    pub policy: Vec<u8>,
    pub transitions: Vec<Vec<u8>>,
}

impl Bundle {
    pub fn parse(bytes: &[u8]) -> R<Bundle> {
        let v = decode_bounded_cbor(bytes, MAX_BUNDLE_BYTES, "trust bundle")?;
        let mut f = Fields::exact(v, &["v", "policy", "transitions"], "bundle")?;
        if f.uint("v")? != 1 {
            return refuse(STATUS_CBOR, "payload-version", "bundle v is not 1");
        }
        let Value::Bytes(policy) = f.take("policy") else {
            return refuse(
                STATUS_CBOR,
                "payload-type",
                "bundle policy is not bytes",
            );
        };
        let mut transitions = Vec::new();
        for t in f.array("transitions", 0, MAX_TRANSITIONS)? {
            let Value::Bytes(t) = t else {
                return refuse(
                    STATUS_CBOR,
                    "payload-type",
                    "bundle transition is not bytes",
                );
            };
            transitions.push(t);
        }
        Ok(Bundle {
            policy,
            transitions,
        })
    }
}

pub fn authenticate_policy(bytes: &[u8], root: &Root) -> R<Policy> {
    let s = parse_sign1(bytes, MAX_POLICY_BYTES, TYP_POLICY)?;
    if s.kid != root.kid {
        return refuse(
            STATUS_POLICY_SIG,
            "policy-root",
            "policy is not signed by the trusted root",
        );
    }
    verify_sign1(&s, &root.public_key, STATUS_POLICY_SIG)?;
    let p = Policy::from_payload(&s.payload)?;
    if p.root_kid != root.kid || p.root_generation != root.generation {
        return refuse(
            STATUS_POLICY_SIG,
            "policy-root",
            "policy names a different root or root generation",
        );
    }
    Ok(p)
}

pub fn authenticate_bundle(bytes: &[u8], pinned: &Root) -> R<(Root, Policy, [u8; 32])> {
    let b = Bundle::parse(bytes)?;
    let root = apply_transitions(pinned, &b.transitions)?;
    let policy = authenticate_policy(&b.policy, &root)?;
    let policy_sha = sha256(&b.policy);
    Ok((root, policy, policy_sha))
}

pub fn verify_bundle(bytes: &[u8], pinned: &Root, now: u64) -> R<(Root, Policy, [u8; 32])> {
    let (root, policy, policy_sha) = authenticate_bundle(bytes, pinned)?;
    if policy.issued > now.saturating_add(CLOCK_SKEW) {
        return refuse(
            STATUS_POLICY_FUTURE,
            "policy-future",
            "policy issued in the future",
        );
    }
    if now >= policy.expires {
        return refuse(STATUS_POLICY_EXPIRED, "policy-expired", "policy has expired");
    }
    Ok((root, policy, policy_sha))
}

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Release {
    pub version: [u64; 3],
    pub revision: u64,
    pub coordinate: String,
}

impl Release {
    pub fn new(version: [u64; 3], revision: u64) -> Release {
        let [a, b, c] = version;
        let coordinate = if revision == 0 {
            format!("{a}.{b}.{c}")
        } else {
            format!("{a}.{b}.{c}-r{revision}")
        };
        Release {
            version,
            revision,
            coordinate,
        }
    }

    pub fn key(&self) -> ([u64; 3], u64) {
        (self.version, self.revision)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Target {
    pub path: String,
    pub kind: String,
    pub arch: String,
    pub length: u64,
    pub sha256: [u8; 32],
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AdvisoryRef {
    pub path: String,
    pub length: u64,
    pub sha256: [u8; 32],
    pub sequence: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Offer {
    pub product: String,
    pub lane: String,
    pub policy_generation: u64,
    pub sequence: u64,
    pub issued: u64,
    pub expires: u64,
    pub release: Release,
    pub targets: Vec<Target>,
    pub advisories: Vec<AdvisoryRef>,
}

impl Offer {
    pub fn from_payload(payload: &[u8]) -> R<Offer> {
        let v = decode_bounded_cbor(payload, MAX_OFFER_BYTES, "offer payload")?;
        let mut f = Fields::exact(
            v,
            &[
                "v",
                "product",
                "lane",
                "policy_generation",
                "sequence",
                "issued",
                "expires",
                "release",
                "targets",
                "advisories",
            ],
            "offer",
        )?;
        if f.uint("v")? != 1 {
            return refuse(STATUS_CBOR, "payload-version", "offer v is not 1");
        }
        let product = token(f.text("product")?, "product")?;
        let lane = token(f.text("lane")?, "lane")?;
        let policy_generation = f.uint("policy_generation")?;
        let sequence = f.uint("sequence")?;
        let issued = f.uint("issued")?;
        let expires = f.uint("expires")?;
        if policy_generation == 0 || sequence == 0 {
            return refuse(
                STATUS_CBOR,
                "payload-range",
                "policy_generation and sequence start at 1",
            );
        }
        if expires <= issued || expires - issued > OFFER_MAX_VALIDITY {
            return refuse(
                STATUS_CBOR,
                "offer-validity",
                "offer validity must be positive and at most 30 days",
            );
        }
        let mut rf = Fields::exact(
            f.take("release"),
            &["coordinate", "version", "revision"],
            "release",
        )?;
        let coordinate = rf.text("coordinate")?;
        let revision = rf.uint("revision")?;
        let version = rf.array("version", 3, 3)?;
        let mut nums = [0u64; 3];
        for (i, n) in version.into_iter().enumerate() {
            let Value::Uint(n) = n else {
                return refuse(
                    STATUS_CBOR,
                    "payload-type",
                    "release version item is not an unsigned integer",
                );
            };
            nums[i] = n;
        }
        let release = Release::new(nums, revision);
        if release.coordinate != coordinate {
            return refuse(
                STATUS_CBOR,
                "release-coordinate",
                format!("coordinate {coordinate:?} does not match its numeric tuple"),
            );
        }
        let mut targets = Vec::new();
        for t in f.array("targets", 1, MAX_TARGETS)? {
            let mut tf =
                Fields::exact(t, &["path", "kind", "arch", "length", "sha256"], "target")?;
            let path = tf.text("path")?;
            if !is_target_path(&path) {
                return refuse(
                    STATUS_CBOR,
                    "target-path",
                    format!("target path {path:?} is not a safe relative path"),
                );
            }
            let kind = token(tf.text("kind")?, "kind")?;
            let arch = tf.text("arch")?;
            if arch != "any" && !ARCHES.contains(&arch.as_str()) {
                return refuse(
                    STATUS_OFFER_SCOPE,
                    "target-arch",
                    format!("unknown arch {arch:?}"),
                );
            }
            let length = tf.uint("length")?;
            let sha256 = tf.bytes("sha256", 32)?.try_into().expect("32 bytes");
            targets.push(Target {
                path,
                kind,
                arch,
                length,
                sha256,
            });
        }
        let paths: Vec<&String> = targets.iter().map(|t| &t.path).collect();
        strictly_sorted(&paths, "targets by path")?;
        let mut advisories = Vec::new();
        for a in f.array("advisories", 0, 1)? {
            let mut af = Fields::exact(a, &["path", "length", "sha256", "sequence"], "advisory")?;
            let path = af.text("path")?;
            if !is_target_path(&path) || paths.contains(&&path) {
                return refuse(
                    STATUS_CBOR,
                    "advisory-path",
                    "advisory path is unsafe or repeats a target",
                );
            }
            let length = af.uint("length")?;
            let sha256 = af.bytes("sha256", 32)?.try_into().expect("32 bytes");
            let sequence = af.uint("sequence")?;
            if sequence == 0 {
                return refuse(
                    STATUS_CBOR,
                    "payload-range",
                    "advisory sequence starts at 1",
                );
            }
            advisories.push(AdvisoryRef {
                path,
                length,
                sha256,
                sequence,
            });
        }
        Ok(Offer {
            product,
            lane,
            policy_generation,
            sequence,
            issued,
            expires,
            release,
            targets,
            advisories,
        })
    }
}

/// Authenticate an offer under `policy` for `(product, lane)` and optional `host_arch`.
///
/// When `host_arch` is `Some(arch)`, the signer's scope MUST explicitly grant `arch`
/// even when a target declares `arch == "any"`, preventing a narrowed single-arch leaf
/// from authorizing a universal binary on an excluded host architecture.
pub fn authenticate_offer(
    bytes: &[u8],
    policy: &Policy,
    product: &str,
    lane: &str,
    host_arch: Option<&str>,
) -> R<(Offer, Kid)> {
    let s = parse_sign1(bytes, MAX_OFFER_BYTES, TYP_OFFER)?;
    if s.kid == policy.root_kid {
        return refuse(
            STATUS_OFFER_SIG,
            "offer-signed-by-root",
            "the root never signs an offer",
        );
    }
    if policy.revoked.contains(&s.kid) {
        return refuse(
            STATUS_SIGNER_REVOKED,
            "signer-revoked",
            "offer signer is revoked",
        );
    }
    let Some(signer) = policy.signer(&s.kid) else {
        return refuse(
            STATUS_SIGNER_UNKNOWN,
            "signer-unknown",
            "offer signer is not in the policy",
        );
    };
    verify_sign1(&s, &signer.public_key, STATUS_OFFER_SIG)?;
    let o = Offer::from_payload(&s.payload)?;
    if o.product != product || o.lane != lane {
        return refuse(
            STATUS_OFFER_SCOPE,
            "offer-scope",
            format!(
                "offer is for {}/{}, wanted {product}/{lane}",
                o.product, o.lane
            ),
        );
    }
    let Some(scope) = signer.scopes.iter().find(|sc| sc.product == product) else {
        return refuse(
            STATUS_SIGNER_SCOPE,
            "signer-scope",
            "signer is not authorized for this product",
        );
    };
    if !scope.lanes.iter().any(|l| l == lane) {
        return refuse(
            STATUS_SIGNER_SCOPE,
            "signer-scope",
            "signer is not authorized for this lane",
        );
    }
    if let Some(arch) = host_arch {
        if !ARCHES.contains(&arch) {
            return refuse(
                STATUS_UNSUPPORTED_ARCH,
                "unsupported-arch",
                format!("unsupported host architecture {arch:?}"),
            );
        }
        if !scope.arches.iter().any(|a| a == arch) {
            return refuse(
                STATUS_SIGNER_SCOPE,
                "signer-scope",
                format!("signer scope does not cover host architecture {arch}"),
            );
        }
    }
    for t in &o.targets {
        if t.arch != "any" && !scope.arches.contains(&t.arch) {
            return refuse(
                STATUS_SIGNER_SCOPE,
                "signer-scope",
                format!("signer is not authorized for arch {}", t.arch),
            );
        }
        if let Some(arch) = host_arch {
            if t.arch != "any" && t.arch != arch {
                return refuse(
                    STATUS_UNSUPPORTED_ARCH,
                    "target-arch",
                    format!("target {} is authorized for {}, not {arch}", t.path, t.arch),
                );
            }
        }
    }
    if o.product == "solstone-linux-tree" && o.release.revision == 0 {
        return refuse(
            STATUS_OFFER_SCOPE,
            "release-coordinate",
            "solstone-linux-tree coordinates require revision >= 1",
        );
    }
    if o.policy_generation > policy.generation {
        return refuse(
            STATUS_POLICY_ROLLBACK,
            "offer-policy-generation",
            "offer names a newer policy generation than the one verified",
        );
    }
    Ok((o, s.kid))
}

pub fn verify_offer(
    bytes: &[u8],
    policy: &Policy,
    product: &str,
    lane: &str,
    host_arch: Option<&str>,
    now: u64,
) -> R<(Offer, Kid)> {
    let (o, kid) = authenticate_offer(bytes, policy, product, lane, host_arch)?;
    if o.issued > now.saturating_add(CLOCK_SKEW) {
        return refuse(
            STATUS_OFFER_FUTURE,
            "offer-future",
            "offer issued in the future",
        );
    }
    if now >= o.expires {
        return refuse(STATUS_OFFER_EXPIRED, "offer-expired", "offer has expired");
    }
    Ok((o, kid))
}

/// Validate strict Mac product release offer shape and return its single DMG target.
pub fn validate_mac_offer_target<'a>(offer: &'a Offer, host_arch: &str) -> R<&'a Target> {
    if offer.lane != LANE_RELEASE {
        return refuse(
            STATUS_OFFER_SCOPE,
            "offer-lane",
            format!("unsupported lane {:?}; only release is accepted", offer.lane),
        );
    }
    if !offer.advisories.is_empty() {
        return refuse(
            STATUS_OFFER_SCOPE,
            "offer-advisories",
            "macOS release offers must carry empty advisories",
        );
    }
    if offer.release.revision == 0 {
        return refuse(
            STATUS_OFFER_SCOPE,
            "release-revision",
            "macOS release revision (build number) must be >= 1",
        );
    }
    if offer.targets.len() != 1 {
        return refuse(
            STATUS_OFFER_SCOPE,
            "target-count",
            format!("expected exactly 1 DMG target, found {}", offer.targets.len()),
        );
    }
    let target = &offer.targets[0];
    if target.kind != KIND_DMG {
        return refuse(
            STATUS_OFFER_SCOPE,
            "target-kind",
            format!("expected target kind dmg, got {:?}", target.kind),
        );
    }
    if target.length == 0 || target.length > MAX_DMG_BYTES {
        return refuse(
            STATUS_LENGTH_MISMATCH,
            "target-length",
            format!("DMG target length {} outside 1..={MAX_DMG_BYTES}", target.length),
        );
    }
    let expected_path =
        canonical_mac_target_path(&offer.product, offer.release.version, offer.release.revision)?;
    if target.path != expected_path {
        return refuse(
            STATUS_OFFER_MISMATCH,
            "target-path",
            format!("target path {:?} differs from canonical {expected_path:?}", target.path),
        );
    }
    match offer.product.as_str() {
        PRODUCT_MACOS_DESKTOP => {
            if !ARCHES.contains(&host_arch) {
                return refuse(
                    STATUS_UNSUPPORTED_ARCH,
                    "unsupported-arch",
                    format!("unsupported host architecture {host_arch:?}"),
                );
            }
            if target.arch != "any" {
                return refuse(
                    STATUS_OFFER_SCOPE,
                    "target-arch",
                    format!("solstone-macos target arch must be any, got {:?}", target.arch),
                );
            }
        }
        PRODUCT_MACOS_JOURNAL => {
            if host_arch != "aarch64" {
                return refuse(
                    STATUS_UNSUPPORTED_ARCH,
                    "unsupported-arch",
                    format!("solstone-journal-macos requires aarch64 host, got {host_arch:?}"),
                );
            }
            if target.arch != "aarch64" {
                return refuse(
                    STATUS_OFFER_SCOPE,
                    "target-arch",
                    format!(
                        "solstone-journal-macos target arch must be aarch64, got {:?}",
                        target.arch
                    ),
                );
            }
        }
        other => {
            return refuse(
                STATUS_OFFER_SCOPE,
                "product-unsupported",
                format!("unsupported macOS product {other:?}"),
            );
        }
    }
    Ok(target)
}

#[cfg(test)]
pub mod test_support {
    use super::*;
    use aws_lc_rs::signature::{KeyPair, ML_DSA_65_SIGNING, PqdsaKeyPair};

    pub struct TestSigningKey {
        pair: PqdsaKeyPair,
        pub public_key: Vec<u8>,
        pub kid: Kid,
    }

    impl TestSigningKey {
        pub fn from_label(label: &str) -> Self {
            let seed = sha256(label.as_bytes());
            let pair = PqdsaKeyPair::from_seed(&ML_DSA_65_SIGNING, &seed).expect("seed");
            let public_key = pair.public_key().as_ref().to_vec();
            let kid = kid_of(&public_key);
            Self {
                pair,
                public_key,
                kid,
            }
        }

        pub fn sign1(&self, typ: &str, payload: &[u8]) -> Vec<u8> {
            let protected = encode(&Value::Map(vec![
                (Value::Uint(1), Value::Nint(ALG_ML_DSA_65_NINT)),
                (Value::Uint(4), Value::Bytes(self.kid.to_vec())),
                (Value::Uint(16), Value::text(typ)),
            ]));
            let mut sig = vec![0u8; SIGNATURE_LEN];
            let n = self
                .pair
                .sign(&sig_structure(&protected, payload), &mut sig)
                .expect("sign");
            assert_eq!(n, SIGNATURE_LEN);
            encode(&Value::Tag(
                COSE_SIGN1_TAG,
                Box::new(Value::Array(vec![
                    Value::Bytes(protected),
                    Value::Map(Vec::new()),
                    Value::Bytes(payload.to_vec()),
                    Value::Bytes(sig),
                ])),
            ))
        }
    }

    pub fn encode_policy_payload(p: &Policy) -> Vec<u8> {
        let signers = p
            .signers
            .iter()
            .map(|s| {
                Value::map(vec![
                    ("kid", Value::Bytes(s.kid.to_vec())),
                    ("public_key", Value::Bytes(s.public_key.clone())),
                    ("role", Value::text(&s.role)),
                    (
                        "scopes",
                        Value::Array(
                            s.scopes
                                .iter()
                                .map(|sc| {
                                    Value::map(vec![
                                        (
                                            "arches",
                                            Value::Array(
                                                sc.arches.iter().map(|a| Value::text(a)).collect(),
                                            ),
                                        ),
                                        (
                                            "lanes",
                                            Value::Array(
                                                sc.lanes.iter().map(|l| Value::text(l)).collect(),
                                            ),
                                        ),
                                        ("product", Value::text(&sc.product)),
                                    ])
                                })
                                .collect(),
                        ),
                    ),
                ])
            })
            .collect();
        encode(&Value::map(vec![
            ("v", Value::Uint(1)),
            ("root_generation", Value::Uint(p.root_generation)),
            ("root_kid", Value::Bytes(p.root_kid.to_vec())),
            ("generation", Value::Uint(p.generation)),
            ("issued", Value::Uint(p.issued)),
            ("expires", Value::Uint(p.expires)),
            ("signers", Value::Array(signers)),
            (
                "revoked",
                Value::Array(
                    p.revoked
                        .iter()
                        .map(|k| Value::Bytes(k.to_vec()))
                        .collect(),
                ),
            ),
        ]))
    }

    pub fn encode_bundle(policy_cose: &[u8], transitions: &[Vec<u8>]) -> Vec<u8> {
        encode(&Value::map(vec![
            ("v", Value::Uint(1)),
            ("policy", Value::Bytes(policy_cose.to_vec())),
            (
                "transitions",
                Value::Array(transitions.iter().map(|t| Value::Bytes(t.clone())).collect()),
            ),
        ]))
    }

    pub fn sign_transition(
        old_root: &TestSigningKey,
        new_root: &TestSigningKey,
        from_gen: u64,
        issued: u64,
    ) -> Vec<u8> {
        let payload = encode(&Value::map(vec![
            ("v", Value::Uint(1)),
            ("from_generation", Value::Uint(from_gen)),
            ("to_generation", Value::Uint(from_gen + 1)),
            ("from_kid", Value::Bytes(old_root.kid.to_vec())),
            ("to_kid", Value::Bytes(new_root.kid.to_vec())),
            ("to_public_key", Value::Bytes(new_root.public_key.clone())),
            ("issued", Value::Uint(issued)),
        ]));
        let a = decode(&old_root.sign1(TYP_TRANSITION, &payload)).unwrap();
        let b = decode(&new_root.sign1(TYP_TRANSITION, &payload)).unwrap();
        encode(&Value::Array(vec![a, b]))
    }

    pub fn sign_offer(leaf: &TestSigningKey, o: &Offer) -> Vec<u8> {
        let [a, b, c] = o.release.version;
        let payload = encode(&Value::map(vec![
            ("v", Value::Uint(1)),
            ("product", Value::text(&o.product)),
            ("lane", Value::text(&o.lane)),
            ("policy_generation", Value::Uint(o.policy_generation)),
            ("sequence", Value::Uint(o.sequence)),
            ("issued", Value::Uint(o.issued)),
            ("expires", Value::Uint(o.expires)),
            (
                "release",
                Value::map(vec![
                    ("coordinate", Value::text(&o.release.coordinate)),
                    (
                        "version",
                        Value::Array(vec![Value::Uint(a), Value::Uint(b), Value::Uint(c)]),
                    ),
                    ("revision", Value::Uint(o.release.revision)),
                ]),
            ),
            (
                "targets",
                Value::Array(
                    o.targets
                        .iter()
                        .map(|t| {
                            Value::map(vec![
                                ("path", Value::text(&t.path)),
                                ("kind", Value::text(&t.kind)),
                                ("arch", Value::text(&t.arch)),
                                ("length", Value::Uint(t.length)),
                                ("sha256", Value::Bytes(t.sha256.to_vec())),
                            ])
                        })
                        .collect(),
                ),
            ),
            ("advisories", Value::Array(Vec::new())),
        ]));
        leaf.sign1(TYP_OFFER, &payload)
    }
}
