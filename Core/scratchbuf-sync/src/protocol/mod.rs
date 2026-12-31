// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf-sync

//! Safe `ScratchSync` v1 protocol engine (`#![forbid(unsafe_code)]`).

#![forbid(unsafe_code)]

pub mod crypto;
pub mod error;
pub mod merge;
pub mod noise;
pub mod pairing;
pub mod spake2;
pub mod wire;
pub mod wordlist;
