// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf-sync

//! `scratchbuf-sync`: `ScratchSync` v1 Noise-encrypted P2P LAN/BLE sync protocol,
//! QR pairing + 6-word SAS, and deterministic Version Vector `diff3` merge engine.
//!
//! All protocol logic resides under `crate::protocol` with `#![forbid(unsafe_code)]`.
//! Clean C ABI bindings live in `crate::ffi` (`include/scratchbuf_sync.h`).

pub mod ffi;
pub mod protocol;

#[cfg(test)]
mod tests;
