// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

//! Forward-only ML-DSA-65 (`solpbc-update-auth/1`) and Ed25519 verification
//! library linked statically into macOS update components.

pub mod cbor;
#[allow(clippy::not_unsafe_ptr_arg_deref, clippy::too_many_arguments)]
pub mod ffi;
pub mod fs_verify;
pub mod host;
pub mod profile;
pub mod state;

#[cfg(feature = "qualification-test-authority")]
#[no_mangle]
pub static SOLPBC_QUAL_TEST_AUTHORITY_MARKER: &[u8; 27] = b"SOLPBC_QUAL_TEST_AUTHORITY\0";

#[cfg(test)]
mod tests;
