// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

use std::env;
use std::fs;
use std::path::PathBuf;

const PUBLIC_KEY_LEN: usize = 1952;

fn main() {
    let out_dir = PathBuf::from(env::var("OUT_DIR").expect("OUT_DIR missing"));
    let dest = out_dir.join("active-root.pub");

    #[cfg(feature = "qualification-test-authority")]
    {
        println!("cargo:rerun-if-env-changed=SOLPBC_QUAL_ROOT_PUB_PATH");
        let raw_path = env::var("SOLPBC_QUAL_ROOT_PUB_PATH").expect(
            "qualification-test-authority requires SOLPBC_QUAL_ROOT_PUB_PATH pointing to a 1952-byte ML-DSA-65 public key",
        );
        let src = PathBuf::from(&raw_path);
        println!("cargo:rerun-if-changed={}", src.display());
        let bytes = fs::read(&src).expect("failed to read SOLPBC_QUAL_ROOT_PUB_PATH");
        assert_eq!(
            bytes.len(),
            PUBLIC_KEY_LEN,
            "qualification root public key must be exactly {PUBLIC_KEY_LEN} bytes, got {}",
            bytes.len()
        );
        fs::write(&dest, &bytes).expect("failed to write active-root.pub");
    }

    #[cfg(not(feature = "qualification-test-authority"))]
    {
        let manifest_dir = PathBuf::from(env::var("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR"));
        let src = manifest_dir.join("pins/update-pq-root.pub");
        println!("cargo:rerun-if-changed={}", src.display());
        let bytes = fs::read(&src).expect("failed to read pins/update-pq-root.pub");
        assert_eq!(
            bytes.len(),
            PUBLIC_KEY_LEN,
            "production root public key must be exactly {PUBLIC_KEY_LEN} bytes, got {}",
            bytes.len()
        );
        fs::write(&dest, &bytes).expect("failed to write active-root.pub");
    }
}
