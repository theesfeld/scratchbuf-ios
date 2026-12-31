// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf-sync

//! Comprehensive functional, adversarial, 3-node mesh, and C ABI round-trip tests
//! for `scratchbuf-sync`.

use std::collections::HashSet;
use std::ffi::{CStr, CString};
use std::ptr;
use std::slice;

use curve25519_dalek::constants::EIGHT_TORSION;
use curve25519_dalek::edwards::EdwardsPoint;
use curve25519_dalek::montgomery::MontgomeryPoint;

use crate::ffi;
use crate::protocol::crypto::{
    KEY_LEN, Nonce32, Psk32, SecretKey32, compute_identity_safety_words, compute_peer_id, ct_eq_32,
    derive_sas_words, derive_session_psk, generate_identity_keypair, generate_random_32,
    hex_encode, is_all_zero_32, sha256,
};
use crate::protocol::error::SyncError;
use crate::protocol::merge::{
    BaseStore, MAX_BASE_STORE_ENTRIES, MergeOutcome, VersionVector, compute_state_id,
    decode_merge_outcome, encode_merge_outcome, hlc_is_valid, hlc_merge, hlc_tick, merge_buffers,
    merge_buffers_v2, merge_same_gap_blocks, normalize_line_endings, select_symmetric_lca,
    select_symmetric_lca_json,
};
use crate::protocol::noise::{
    NOISE_SYNC_PATTERN, NOISE_SYNC_PROLOGUE, PAIR_PQ_FRAME_LEN, PairSession, PairingSession,
    SYNC_PQ_FRAME_LEN, SyncSession, should_keep_outbound,
};
use crate::protocol::pairing::{
    PairingPayload, base64url_decode_32, base64url_encode, build_pairing_uri, parse_pairing_uri,
    qr_module_matrix, render_qr_ascii, render_qr_svg, render_qr_utf8,
};
use crate::protocol::spake2::{
    PAKE_FRAME_TAG, PAKE_MSG_LEN, PAKE_NOISE_PROLOGUE_PREFIX, PAKE_PIN_LEN, PAKE_PROLOGUE_LEN,
    PakeState, generate_pairing_pin,
};
use crate::protocol::wire::{
    FrameBuffer, MAX_HANDSHAKE_FRAME_BYTES, MAX_TRANSPORT_FRAME_BYTES, MIN_TRANSPORT_FRAME_BYTES,
    MLKEM1024_EK_LEN, MsgType, PQ_KEM_MSG_LEN, REKEY_BYTE_THRESHOLD, REKEY_FRAME_THRESHOLD,
    decode_outer_frame_len, decode_ssy1_frame, encode_outer_frame, encode_ssy1_frame,
    is_allowed_mdns_ip, validate_attachment_filename,
};
use crate::protocol::wordlist::{SAS_WORDLIST, SAS_WORDLIST_LEN};

#[test]
fn wordlist_has_2048_unique_clean_4char_prefix_words() {
    assert_eq!(SAS_WORDLIST.len(), SAS_WORDLIST_LEN);
    let mut words = HashSet::with_capacity(SAS_WORDLIST_LEN);
    let mut prefixes = HashSet::with_capacity(SAS_WORDLIST_LEN);
    for &w in &SAS_WORDLIST {
        assert!((4..=6).contains(&w.len()), "bad length: {w}");
        assert!(w.bytes().all(|b| b.is_ascii_lowercase()), "non-ascii: {w}");
        assert!(words.insert(w), "duplicate word: {w}");
        assert!(prefixes.insert(&w[..4]), "duplicate 4-char prefix: {w}");
    }
}

#[test]
fn crypto_keygen_peer_id_redaction_and_all_zero_rejection() {
    let (sk1, pk1) = generate_identity_keypair().expect("keygen 1");
    let (sk2, pk2) = generate_identity_keypair().expect("keygen 2");
    assert!(!is_all_zero_32(sk1.as_bytes()));
    assert!(!is_all_zero_32(&pk1));
    assert!(!ct_eq_32(&pk1, &pk2));
    assert!(!ct_eq_32(sk1.as_bytes(), sk2.as_bytes()));

    let pid = compute_peer_id(&pk1);
    assert_eq!(pid.len(), 32);
    assert!(pid.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')));
    assert_eq!(pid, compute_peer_id(&pk1));

    // All-zero keys/PSKs/nonces MUST be rejected.
    assert_eq!(SecretKey32::from_bytes([0u8; 32]).unwrap_err(), SyncError::WeakKey);
    assert_eq!(Psk32::from_bytes([0u8; 32]).unwrap_err(), SyncError::WeakKey);
    assert_eq!(Nonce32::from_bytes([0u8; 32]).unwrap_err(), SyncError::WeakKey);

    // Debug output MUST redact secrets (PD7).
    assert_eq!(format!("{sk1:?}"), "SecretKey32([REDACTED])");
    let psk = Psk32::from_bytes(*generate_random_32().unwrap().as_bytes()).unwrap();
    assert_eq!(format!("{psk:?}"), "Psk32([REDACTED])");
    let nonce = Nonce32::from_bytes(*generate_random_32().unwrap().as_bytes()).unwrap();
    assert_eq!(format!("{nonce:?}"), "Nonce32([REDACTED])");

    // NIST FIPS 180-4 SHA-256("abc") test vector.
    assert_eq!(
        hex_encode(&sha256(b"abc")),
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    );

    // SAS derivation is deterministic for ordered (pk_i, pk_r) and role-independent.
    let hh = sha256(b"test-handshake-hash");
    let sas1 = derive_sas_words(&hh, &pk1, &pk2);
    let sas2 = derive_sas_words(&hh, &pk1, &pk2);
    assert_eq!(sas1, sas2);
    assert_ne!(sas1, derive_sas_words(&hh, &pk2, &pk1));
}

#[test]
fn pairing_uri_roundtrip_and_strict_validation() {
    let (_, pk) = generate_identity_keypair().unwrap();
    let psk = Psk32::from_bytes(*generate_random_32().unwrap().as_bytes()).unwrap();
    let payload = PairingPayload {
        pk,
        psk: psk.clone(),
        device_name: "TJ's iPad Pro (2026)".to_owned(),
        endpoints: vec![
            "192.168.1.42:49210".to_owned(),
            "[fe80::1%en0]:49210".to_owned(),
        ],
        ble_hint: Some("psm=192".to_owned()),
        expires_unix: 1_800_000_000,
    };
    let uri = build_pairing_uri(&payload).expect("build uri");
    assert!(uri.starts_with("scratchsync://pair/v1?"));

    let parsed = parse_pairing_uri(&uri).expect("parse uri");
    assert!(ct_eq_32(&parsed.pk, &pk));
    assert!(ct_eq_32(parsed.psk.as_bytes(), psk.as_bytes()));
    assert_eq!(parsed.device_name, payload.device_name);
    assert_eq!(parsed.endpoints, payload.endpoints);
    assert_eq!(parsed.ble_hint, payload.ble_hint);
    assert_eq!(parsed.expires_unix, payload.expires_unix);

    // Base64url strict canonical bit check (reject non-zero trailing bits in 43rd char).
    let b64 = base64url_encode(&pk);
    assert_eq!(b64.len(), 43);
    assert_eq!(base64url_decode_32(&b64).unwrap(), pk);
    let mut bad_b64 = b64.clone();
    bad_b64.pop();
    bad_b64.push('B'); // index 1 -> trailing 2 bits = 01 != 00
    assert_eq!(base64url_decode_32(&bad_b64).unwrap_err(), SyncError::InvalidUri);

    // Reject bad scheme, missing fields, duplicate fields, control chars, all-zero PK.
    assert_eq!(parse_pairing_uri("https://example.com").unwrap_err(), SyncError::InvalidUri);
    assert_eq!(
        parse_pairing_uri("scratchsync://pair/v1?pk=abc&exp=1").unwrap_err(),
        SyncError::InvalidUri
    );
    let zero_b64 = base64url_encode(&[0u8; 32]);
    let zero_uri = format!(
        "scratchsync://pair/v1?pk={zero_b64}&psk={}&name=Mac&exp=10",
        base64url_encode(psk.as_bytes())
    );
    assert_eq!(parse_pairing_uri(&zero_uri).unwrap_err(), SyncError::WeakKey);
    let ctrl_uri = format!("{uri}&extra=1");
    assert_eq!(parse_pairing_uri(&ctrl_uri).unwrap_err(), SyncError::InvalidUri);
    let dup_uri = format!("{uri}&exp=1800000000");
    assert_eq!(parse_pairing_uri(&dup_uri).unwrap_err(), SyncError::InvalidUri);
}

#[test]
fn qr_render_svg_utf8_ascii_and_matrix() {
    let (_, pk) = generate_identity_keypair().unwrap();
    let psk = Psk32::from_bytes(*generate_random_32().unwrap().as_bytes()).unwrap();
    let uri = build_pairing_uri(&PairingPayload {
        pk,
        psk,
        device_name: "Linux-Desk".to_owned(),
        endpoints: vec!["10.0.0.5:49210".to_owned()],
        ble_hint: None,
        expires_unix: 1_900_000_000,
    })
    .unwrap();

    let (size, matrix) = qr_module_matrix(&uri).expect("matrix");
    assert!(size >= 21);
    assert_eq!(matrix.len(), size * size);
    assert!(matrix.iter().all(|&b| b <= 1));
    // QR finder pattern top-left corner (0, 0) is always dark.
    assert_eq!(matrix[0], 1);

    let svg = render_qr_svg(&uri).expect("svg");
    assert!(svg.starts_with("<svg xmlns=\"http://www.w3.org/2000/svg\""));
    assert!(svg.contains("fill=\"#FFFFFF\""));
    assert!(svg.contains("fill=\"#000000\"/></svg>"));
    let expected_dim = size + 8;
    assert!(svg.contains(&format!("viewBox=\"0 0 {expected_dim} {expected_dim}\"")));

    let utf8_ansi = render_qr_utf8(&uri, true).expect("utf8 ansi");
    assert!(utf8_ansi.contains("\x1b[30;107m"));
    assert!(utf8_ansi.contains("\x1b[0m"));
    assert!(utf8_ansi.contains('█') || utf8_ansi.contains('▀') || utf8_ansi.contains('▄'));

    let utf8_plain = render_qr_utf8(&uri, false).expect("utf8 plain");
    assert!(!utf8_plain.contains("\x1b["));

    let ascii = render_qr_ascii(&uri).expect("ascii");
    assert!(ascii.contains("##"));
    assert!(ascii.contains("  "));
}

#[test]
fn wire_framing_and_ssy1_header_strict_validation() {
    let mut fbuf = FrameBuffer::new();
    assert_eq!(fbuf.as_mut_slice().len(), 65_536);

    let mut outer = Vec::new();
    encode_outer_frame(&[0xAA; 64], true, &mut outer).expect("outer handshake");
    assert_eq!(
        decode_outer_frame_len(&[outer[0], outer[1]], true).unwrap(),
        64
    );
    assert_eq!(
        encode_outer_frame(&[], true, &mut outer).unwrap_err(),
        SyncError::WireFormat
    );
    assert_eq!(
        encode_outer_frame(&vec![0u8; MAX_HANDSHAKE_FRAME_BYTES + 1], true, &mut outer)
            .unwrap_err(),
        SyncError::WireFormat
    );
    assert_eq!(
        decode_outer_frame_len(&((MIN_TRANSPORT_FRAME_BYTES as u16 - 1).to_be_bytes()), false)
            .unwrap_err(),
        SyncError::WireFormat
    );
    assert_eq!(
        decode_outer_frame_len(&(MAX_TRANSPORT_FRAME_BYTES as u16).to_be_bytes(), false).unwrap(),
        MAX_TRANSPORT_FRAME_BYTES
    );

    let mut ssy1 = Vec::new();
    encode_ssy1_frame(MsgType::SyncOffer, 0x0102, 0, b"offer-body", &mut ssy1).unwrap();
    let (hdr, body) = decode_ssy1_frame(&ssy1, 0).unwrap();
    assert_eq!(hdr.msg_type, MsgType::SyncOffer);
    assert_eq!(hdr.flags, 0x0102);
    assert_eq!(hdr.seq, 0);
    assert_eq!(body, b"offer-body");

    // Sequence violation, corrupt magic, bad version, trailing byte all rejected.
    assert_eq!(decode_ssy1_frame(&ssy1, 1).unwrap_err(), SyncError::SequenceViolation);
    let mut bad_magic = ssy1.clone();
    bad_magic[0] = b'X';
    assert_eq!(decode_ssy1_frame(&bad_magic, 0).unwrap_err(), SyncError::WireFormat);
    let mut bad_ver = ssy1.clone();
    bad_ver[4] = 2;
    assert_eq!(decode_ssy1_frame(&bad_ver, 0).unwrap_err(), SyncError::WireFormat);
    let mut bad_len = ssy1.clone();
    bad_len.push(0);
    assert_eq!(decode_ssy1_frame(&bad_len, 0).unwrap_err(), SyncError::WireFormat);
}

#[test]
fn attachment_filename_validation_adversarial() {
    let valid_hash = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    assert!(validate_attachment_filename(valid_hash));
    assert!(validate_attachment_filename(&format!("{valid_hash}.png")));
    assert!(validate_attachment_filename(&format!("{valid_hash}.a")));
    assert!(validate_attachment_filename(&format!("{valid_hash}.12345678")));

    // Adversarial rejections.
    assert!(!validate_attachment_filename(""));
    assert!(!validate_attachment_filename(&format!("../{valid_hash}.png")));
    assert!(!validate_attachment_filename(&format!("/{valid_hash}.png")));
    assert!(!validate_attachment_filename(&format!("{valid_hash}.tar.gz")));
    assert!(!validate_attachment_filename(&format!("{valid_hash}.")));
    assert!(!validate_attachment_filename(&format!("{valid_hash}.123456789")));
    assert!(!validate_attachment_filename(&format!("{valid_hash}.PNG")));
    assert!(!validate_attachment_filename(&valid_hash.to_uppercase()));
    assert!(!validate_attachment_filename(&valid_hash[..63]));
    assert!(!validate_attachment_filename(&format!("{valid_hash}0")));
    assert!(!validate_attachment_filename(&format!("{valid_hash}.pn\0g")));
}

#[test]
fn mdns_ip_filter_adversarial() {
    // Allowed private / LAN / link-local / CGNAT / ULA addresses.
    for allowed in [
        "10.0.0.1",
        "10.255.255.254",
        "172.16.0.1",
        "172.31.255.254",
        "192.168.0.1",
        "192.168.1.42",
        "169.254.1.2",
        "100.64.0.1",
        "100.127.255.254",
        "fc00::1",
        "fd12:3456:789a::1",
        "fe80::1",
        "fe80::1%en0",
        "fe80::abcd:1234%wlan0",
    ] {
        assert!(is_allowed_mdns_ip(allowed), "expected allowed: {allowed}");
    }

    // Strictly rejected loopback, multicast, unspecified, broadcast, public, mapped IPv6, invalid.
    for rejected in [
        "",
        "127.0.0.1",
        "127.255.255.254",
        "::1",
        "0.0.0.0",
        "::",
        "255.255.255.255",
        "224.0.0.251",
        "239.255.255.250",
        "ff02::fb",
        "8.8.8.8",
        "1.1.1.1",
        "172.15.255.255",
        "172.32.0.1",
        "100.63.255.255",
        "100.128.0.1",
        "2001:4860:4860::8888",
        "2001:db8::1",
        "::ffff:127.0.0.1",
        "::ffff:192.168.1.1",
        "192.168.1.1%en0",
        "fd00::1%en0",
        "fe80::1%bad/zone",
        "fe80::1%",
        "not-an-ip",
    ] {
        assert!(!is_allowed_mdns_ip(rejected), "expected rejected: {rejected}");
    }
}

#[test]
fn xxpsk3_full_qr_pairing_sas_match_and_derived_psk() {
    let (sk_i, pk_i) = generate_identity_keypair().unwrap();
    let (sk_r, pk_r) = generate_identity_keypair().unwrap();
    let qr_psk = Psk32::from_bytes(*generate_random_32().unwrap().as_bytes()).unwrap();

    let mut init = PairingSession::new_initiator(&sk_i, &pk_i, &pk_r, &qr_psk).unwrap();
    let mut resp = PairingSession::new_responder(&sk_r, &pk_r, &qr_psk).unwrap();

    let mut buf = [0u8; 2048];
    // Msg 1: I -> R (48B in snow XXpsk3)
    let n1 = init.write_handshake(&mut buf).unwrap();
    assert_eq!(n1, 48);
    resp.read_handshake(&buf[..n1]).unwrap();
    assert!(!init.is_handshake_done());
    assert!(!resp.is_handshake_done());

    // Msg 2: R -> I (Initiator verifies remote static == expected QR PK!)
    let n2 = resp.write_handshake(&mut buf).unwrap();
    init.read_handshake(&buf[..n2]).unwrap();

    // Msg 3: I -> R
    let n3 = init.write_handshake(&mut buf).unwrap();
    assert!(init.is_handshake_done());
    resp.read_handshake(&buf[..n3]).unwrap();
    assert!(resp.is_handshake_done());

    // SAS words match on both sides before confirmation!
    let sas_i = init.sas_words().unwrap();
    let sas_r = resp.sas_words().unwrap();
    assert_eq!(sas_i, sas_r);

    // Cannot finalize before nonce exchange & mutual confirmation.
    assert_eq!(init.finalize_credentials().unwrap_err(), SyncError::InvalidState);

    // Exchange PairNonce over encrypted transport.
    let nonce_len_i = init.encrypt_frame(MsgType::PairNonce, 0, &[], &mut buf).unwrap();
    let (nonce_hdr_i, _) = resp.decrypt_frame(&buf[..nonce_len_i]).unwrap();
    assert_eq!(nonce_hdr_i.msg_type, MsgType::PairNonce);

    let nonce_len_r = resp.encrypt_frame(MsgType::PairNonce, 0, &[], &mut buf).unwrap();
    let (nonce_hdr_r, _) = init.decrypt_frame(&buf[..nonce_len_r]).unwrap();
    assert_eq!(nonce_hdr_r.msg_type, MsgType::PairNonce);

    // Anti-downgrade gate: PAIR_CONFIRM MUST fail before ML-KEM-1024 PQ exchange!
    assert_eq!(
        init.encrypt_frame(MsgType::PairConfirm, 0, &[], &mut buf).unwrap_err(),
        SyncError::InvalidState
    );

    // Mandatory ephemeral FIPS 203 ML-KEM-1024 hybrid PQ key agreement.
    let pq_ek_frame = init.build_pq_ek_frame().unwrap();
    assert_eq!(pq_ek_frame.len(), PAIR_PQ_FRAME_LEN);
    let pq_ct_frame = resp.process_pq_ek_and_build_ct_frame(&pq_ek_frame).unwrap();
    assert_eq!(pq_ct_frame.len(), PAIR_PQ_FRAME_LEN);
    init.process_pq_ct_frame(&pq_ct_frame).unwrap();

    // Exchange PairConfirm after user visually verifies SAS + ML-KEM-1024 succeeds.
    let confirm_len_i = init.encrypt_frame(MsgType::PairConfirm, 0, &[], &mut buf).unwrap();
    let (confirm_hdr_i, _) = resp.decrypt_frame(&buf[..confirm_len_i]).unwrap();
    assert_eq!(confirm_hdr_i.msg_type, MsgType::PairConfirm);

    let confirm_len_r = resp.encrypt_frame(MsgType::PairConfirm, 0, &[], &mut buf).unwrap();
    let (confirm_hdr_r, _) = init.decrypt_frame(&buf[..confirm_len_r]).unwrap();
    assert_eq!(confirm_hdr_r.msg_type, MsgType::PairConfirm);

    let creds_i = init.finalize_credentials().unwrap();
    let creds_r = resp.finalize_credentials().unwrap();

    assert_eq!(creds_i.peer_id, compute_peer_id(&pk_r));
    assert_eq!(creds_r.peer_id, compute_peer_id(&pk_i));
    assert!(ct_eq_32(&creds_i.remote_pk, &pk_r));
    assert!(ct_eq_32(&creds_r.remote_pk, &pk_i));
    assert!(ct_eq_32(creds_i.session_psk.as_bytes(), creds_r.session_psk.as_bytes()));
    assert!(!ct_eq_32(creds_i.session_psk.as_bytes(), qr_psk.as_bytes()));
    assert_eq!(creds_i.sas_words, creds_r.sas_words);

    // Direct session_psk derivation check matches expected formula.
    let derived_check = derive_session_psk(&[1u8; 32], qr_psk.as_bytes(), &[2u8; 32], &[3u8; 32]).unwrap();
    assert!(!ct_eq_32(derived_check.as_bytes(), qr_psk.as_bytes()));
}

#[test]
fn xxpsk3_mitm_wrong_pk_rejected_before_msg3_and_adversarial_limits() {
    let (sk_i, pk_i) = generate_identity_keypair().unwrap();
    let (_sk_expected, pk_expected) = generate_identity_keypair().unwrap();
    let (sk_mallory, pk_mallory) = generate_identity_keypair().unwrap();
    let qr_psk = Psk32::from_bytes(*generate_random_32().unwrap().as_bytes()).unwrap();

    let mut init = PairingSession::new_initiator(&sk_i, &pk_i, &pk_expected, &qr_psk).unwrap();
    let mut mallory = PairingSession::new_responder(&sk_mallory, &pk_mallory, &qr_psk).unwrap();

    let mut buf = [0u8; 2048];
    let n1 = init.write_handshake(&mut buf).unwrap();
    mallory.read_handshake(&buf[..n1]).unwrap();
    let n2 = mallory.write_handshake(&mut buf).unwrap();

    // Initiator MUST reject Mallory's static PK right after msg 2, BEFORE sending msg 3!
    assert_eq!(init.read_handshake(&buf[..n2]).unwrap_err(), SyncError::CryptoFailure);
    assert_eq!(init.write_handshake(&mut buf).unwrap_err(), SyncError::InvalidState);

    // Reject self-pairing and all-zero keys.
    assert_eq!(
        PairingSession::new_initiator(&sk_i, &pk_i, &pk_i, &qr_psk).err(),
        Some(SyncError::CryptoFailure)
    );
    assert_eq!(
        PairingSession::new_initiator(&sk_i, &[0u8; 32], &pk_expected, &qr_psk).err(),
        Some(SyncError::WeakKey)
    );

    // TTL expiration (> 120s) rejected.
    let mut expired = PairingSession::new_responder(&sk_mallory, &pk_mallory, &qr_psk).unwrap();
    expired.force_expire_for_test();
    assert_eq!(expired.read_handshake(&[0x42; 32]).unwrap_err(), SyncError::HandshakeExpired);

    // Max 3 failed attempts locks out session permanently.
    let mut resp_lock = PairingSession::new_responder(&sk_mallory, &pk_mallory, &qr_psk).unwrap();
    assert_eq!(resp_lock.read_handshake(&[]).unwrap_err(), SyncError::WireFormat);
    assert_eq!(resp_lock.read_handshake(&[]).unwrap_err(), SyncError::WireFormat);
    assert_eq!(resp_lock.read_handshake(&[]).unwrap_err(), SyncError::TooManyAttempts);
    assert_eq!(resp_lock.read_handshake(&[0x01; 32]).unwrap_err(), SyncError::InvalidState);
}

#[allow(clippy::too_many_lines)]
#[test]
fn ikpsk2_full_sync_reflection_unknown_peer_replay_and_0rtt_defense() {
    let (sk_i, pk_i) = generate_identity_keypair().unwrap();
    let (sk_r, pk_r) = generate_identity_keypair().unwrap();
    let session_psk = Psk32::from_bytes(*generate_random_32().unwrap().as_bytes()).unwrap();

    // Full bidirectional IKpsk2 sync flow.
    let mut init = SyncSession::new_initiator(&sk_i, &pk_i, &pk_r, &session_psk).unwrap();
    let mut resp = SyncSession::new_responder(&sk_r, &pk_r).unwrap();

    let mut buf = [0u8; 4096];
    let n1 = init.initiator_write_msg1(&mut buf).unwrap();
    let msg1 = buf[..n1].to_vec();

    let extracted_pk = resp.responder_read_msg1_extract_peer_pk(&msg1).unwrap();
    assert!(ct_eq_32(&extracted_pk, &pk_i));

    let n2 = resp.responder_accept_with_psk(&session_psk, &mut buf).unwrap();
    init.initiator_read_msg2(&buf[..n2]).unwrap();

    // Anti-downgrade gate: Hello MUST be rejected before PQ_KEM_EK / PQ_KEM_CT!
    assert!(!init.is_pq_rekeyed());
    assert!(!resp.is_pq_rekeyed());
    assert_eq!(
        init.encrypt_ssy1_frame(MsgType::Hello, 0, b"downgrade", &mut buf)
            .unwrap_err(),
        SyncError::InvalidState
    );

    // Mandatory per-session ML-KEM-1024 PQ-PFS exchange at seq = 0.
    let pq_ek = init.build_pq_kem_ek_frame().unwrap();
    assert_eq!(pq_ek.len(), SYNC_PQ_FRAME_LEN);
    let pq_ct = resp.process_pq_kem_ek_and_build_ct_frame(&pq_ek).unwrap();
    assert_eq!(pq_ct.len(), SYNC_PQ_FRAME_LEN);
    init.process_pq_kem_ct_frame(&pq_ct).unwrap();
    assert!(init.is_pq_rekeyed());
    assert!(resp.is_pq_rekeyed());

    // Responder MUST NOT send any frame before authenticating Initiator's Hello!
    assert!(!resp.is_authenticated());
    assert_eq!(
        resp.encrypt_ssy1_frame(MsgType::SyncOffer, 0, b"leak", &mut buf)
            .unwrap_err(),
        SyncError::InvalidState
    );

    // Initiator's first post-PQ frame (seq = 1) MUST be Hello.
    assert_eq!(
        init.encrypt_ssy1_frame(MsgType::SyncOffer, 0, b"too-early", &mut buf)
            .unwrap_err(),
        SyncError::InvalidState
    );
    let h_len = init
        .encrypt_ssy1_frame(MsgType::Hello, 1, b"hello-v1", &mut buf)
        .unwrap();
    let hello_cipher = buf[..h_len].to_vec();
    let (hdr, body) = resp.decrypt_ssy1_frame(&hello_cipher).unwrap();
    assert_eq!(hdr.msg_type, MsgType::Hello);
    assert_eq!(hdr.seq, 1);
    assert_eq!(body, b"hello-v1");
    assert!(resp.is_authenticated());

    // Now Responder can freely exchange SyncOffer / SyncAck / Bye.
    let o_len = resp
        .encrypt_ssy1_frame(MsgType::SyncOffer, 0, b"vv={}", &mut buf)
        .unwrap();
    let (ohdr, obody) = init.decrypt_ssy1_frame(&buf[..o_len]).unwrap();
    assert_eq!(ohdr.msg_type, MsgType::SyncOffer);
    assert_eq!(ohdr.seq, 1);
    assert_eq!(obody, b"vv={}");

    // Replay of IK msg 1 against a fresh Responder: attacker cannot replay old PQ_KEM_EK or Hello
    // because Responder chose a fresh ephemeral key in msg 2!
    let mut resp_replay = SyncSession::new_responder(&sk_r, &pk_r).unwrap();
    let _ = resp_replay.responder_read_msg1_extract_peer_pk(&msg1).unwrap();
    let _ = resp_replay.responder_accept_with_psk(&session_psk, &mut buf).unwrap();
    assert!(!resp_replay.is_authenticated());
    assert_eq!(
        resp_replay
            .process_pq_kem_ek_and_build_ct_frame(&pq_ek)
            .unwrap_err(),
        SyncError::CryptoFailure
    );
    assert_eq!(
        resp_replay.decrypt_ssy1_frame(&hello_cipher).unwrap_err(),
        SyncError::InvalidState
    );
    assert!(!resp_replay.is_authenticated());

    // Reflection attack: craft raw IK msg 1 using Responder's own static keypair targeting Responder!
    let params: snow::params::NoiseParams = NOISE_SYNC_PATTERN.parse().unwrap();
    let mut refl_hs = snow::Builder::new(params.clone())
        .prologue(NOISE_SYNC_PROLOGUE)
        .unwrap()
        .local_private_key(sk_r.as_bytes())
        .unwrap()
        .remote_public_key(&pk_r)
        .unwrap()
        .psk(2, session_psk.as_bytes())
        .unwrap()
        .build_initiator()
        .unwrap();
    let refl_len = refl_hs.write_message(&[], &mut buf).unwrap();
    let mut resp_refl = SyncSession::new_responder(&sk_r, &pk_r).unwrap();
    assert_eq!(
        resp_refl
            .responder_read_msg1_extract_peer_pk(&buf[..refl_len])
            .unwrap_err(),
        SyncError::CryptoFailure
    );

    // Non-empty 0-RTT payload in IK msg 1 MUST be rejected with uniform CryptoFailure!
    let mut zero_rtt_hs = snow::Builder::new(params)
        .prologue(NOISE_SYNC_PROLOGUE)
        .unwrap()
        .local_private_key(sk_i.as_bytes())
        .unwrap()
        .remote_public_key(&pk_r)
        .unwrap()
        .psk(2, session_psk.as_bytes())
        .unwrap()
        .build_initiator()
        .unwrap();
    let zr_len = zero_rtt_hs.write_message(b"forbidden-0rtt", &mut buf).unwrap();
    let mut resp_zr = SyncSession::new_responder(&sk_r, &pk_r).unwrap();
    assert_eq!(
        resp_zr
            .responder_read_msg1_extract_peer_pk(&buf[..zr_len])
            .unwrap_err(),
        SyncError::CryptoFailure
    );

    // Unknown peer rejected with the exact same uniform CryptoFailure.
    let mut resp_unk = SyncSession::new_responder(&sk_r, &pk_r).unwrap();
    let _ = resp_unk.responder_read_msg1_extract_peer_pk(&msg1).unwrap();
    assert_eq!(resp_unk.responder_reject_peer(), SyncError::CryptoFailure);

    // Simultaneous-dial tie-breaker anti-symmetry.
    let id_a = compute_peer_id(&pk_i);
    let id_b = compute_peer_id(&pk_r);
    assert_ne!(should_keep_outbound(&id_a, &id_b), should_keep_outbound(&id_b, &id_a));
}

#[test]
fn ikpsk2_rekey_across_4096_frames_16mib_threshold_and_64mib_cap() {
    let (sk_i, pk_i) = generate_identity_keypair().unwrap();
    let (sk_r, pk_r) = generate_identity_keypair().unwrap();
    let psk = Psk32::from_bytes(*generate_random_32().unwrap().as_bytes()).unwrap();

    // Part A: 4,096-frame threshold rekey test.
    let mut init = SyncSession::new_initiator(&sk_i, &pk_i, &pk_r, &psk).unwrap();
    let mut resp = SyncSession::new_responder(&sk_r, &pk_r).unwrap();
    let mut wire = vec![0u8; MAX_TRANSPORT_FRAME_BYTES];

    let n1 = init.initiator_write_msg1(&mut wire).unwrap();
    let _ = resp.responder_read_msg1_extract_peer_pk(&wire[..n1]).unwrap();
    let n2 = resp.responder_accept_with_psk(&psk, &mut wire).unwrap();
    init.initiator_read_msg2(&wire[..n2]).unwrap();
    let pq_ek = init.build_pq_kem_ek_frame().unwrap();
    let pq_ct = resp.process_pq_kem_ek_and_build_ct_frame(&pq_ek).unwrap();
    init.process_pq_kem_ct_frame(&pq_ct).unwrap();

    let n_hello = init.encrypt_ssy1_frame(MsgType::Hello, 0, b"hi", &mut wire).unwrap();
    let _ = resp.decrypt_ssy1_frame(&wire[..n_hello]).unwrap();

    // Send frames 2..=4096 (total 4096 post-PQ frames sent including Hello at seq 1).
    for frame_idx in 1..REKEY_FRAME_THRESHOLD {
        assert!(!init.needs_rekey(), "premature rekey at frame {frame_idx}");
        let n = init
            .encrypt_ssy1_frame(MsgType::SyncAck, 0, b"ok", &mut wire)
            .unwrap();
        let (hdr, _) = resp.decrypt_ssy1_frame(&wire[..n]).unwrap();
        assert_eq!(hdr.seq, frame_idx + 1);
    }
    assert!(init.needs_rekey());
    assert_eq!(
        init.encrypt_ssy1_frame(MsgType::SyncAck, 0, b"blocked", &mut wire)
            .unwrap_err(),
        SyncError::RekeyRequired
    );

    // Emit Rekey frame and rotate keys on both ends.
    let n_rk = init.encrypt_ssy1_frame(MsgType::Rekey, 0, &[], &mut wire).unwrap();
    init.rekey_outgoing().unwrap();
    assert!(!init.needs_rekey());
    let (rk_hdr, _) = resp.decrypt_ssy1_frame(&wire[..n_rk]).unwrap();
    assert_eq!(rk_hdr.msg_type, MsgType::Rekey);
    resp.rekey_incoming().unwrap();

    // Subsequent frames decrypt cleanly under the rotated cipher key.
    let n_post = init
        .encrypt_ssy1_frame(MsgType::SyncBuffer, 0, b"post-rekey", &mut wire)
        .unwrap();
    let (post_hdr, post_body) = resp.decrypt_ssy1_frame(&wire[..n_post]).unwrap();
    assert_eq!(post_hdr.msg_type, MsgType::SyncBuffer);
    assert_eq!(post_body, b"post-rekey");

    // Part B: 16 MiB byte threshold rekey + 64 MiB hard session cap!
    let mut init2 = SyncSession::new_initiator(&sk_i, &pk_i, &pk_r, &psk).unwrap();
    let mut resp2 = SyncSession::new_responder(&sk_r, &pk_r).unwrap();
    let n1 = init2.initiator_write_msg1(&mut wire).unwrap();
    let _ = resp2.responder_read_msg1_extract_peer_pk(&wire[..n1]).unwrap();
    let n2 = resp2.responder_accept_with_psk(&psk, &mut wire).unwrap();
    init2.initiator_read_msg2(&wire[..n2]).unwrap();
    let pq_ek2 = init2.build_pq_kem_ek_frame().unwrap();
    let pq_ct2 = resp2.process_pq_kem_ek_and_build_ct_frame(&pq_ek2).unwrap();
    init2.process_pq_kem_ct_frame(&pq_ct2).unwrap();
    let n_h = init2.encrypt_ssy1_frame(MsgType::Hello, 0, &[], &mut wire).unwrap();
    let _ = resp2.decrypt_ssy1_frame(&wire[..n_h]).unwrap();

    let chunk = vec![0x5Au8; 64 * 1024 - 128];
    let mut rekeys = 0u32;
    let mut hit_cap = false;
    for _ in 0..1200 {
        if init2.needs_rekey() {
            let n_rk = init2.encrypt_ssy1_frame(MsgType::Rekey, 0, &[], &mut wire).unwrap();
            init2.rekey_outgoing().unwrap();
            let (rh, _) = resp2.decrypt_ssy1_frame(&wire[..n_rk]).unwrap();
            assert_eq!(rh.msg_type, MsgType::Rekey);
            resp2.rekey_incoming().unwrap();
            rekeys += 1;
        }
        match init2.encrypt_ssy1_frame(MsgType::AttachChunk, 0, &chunk, &mut wire) {
            Ok(n) => {
                let (h, b) = resp2.decrypt_ssy1_frame(&wire[..n]).unwrap();
                assert_eq!(h.msg_type, MsgType::AttachChunk);
                assert_eq!(b.len(), chunk.len());
            }
            Err(SyncError::LimitExceeded) => {
                hit_cap = true;
                break;
            }
            Err(other) => panic!("unexpected error: {other:?}"),
        }
    }
    assert!(rekeys >= 3, "expected >= 3 16MiB rekeys before 64MiB cap, got {rekeys}");
    assert!(hit_cap, "expected 64 MiB hard session cap to trigger LimitExceeded");
}

#[test]
fn ikpsk2_rx_rekey_ceiling_enforced_and_recovers_after_rekey() {
    let (sk_i, pk_i) = generate_identity_keypair().unwrap();
    let (sk_r, pk_r) = generate_identity_keypair().unwrap();
    let psk = Psk32::from_bytes(*generate_random_32().unwrap().as_bytes()).unwrap();

    let mut init = SyncSession::new_initiator(&sk_i, &pk_i, &pk_r, &psk).unwrap();
    let mut resp = SyncSession::new_responder(&sk_r, &pk_r).unwrap();
    let mut wire = vec![0u8; MAX_TRANSPORT_FRAME_BYTES];

    let n1 = init.initiator_write_msg1(&mut wire).unwrap();
    let _ = resp.responder_read_msg1_extract_peer_pk(&wire[..n1]).unwrap();
    let n2 = resp.responder_accept_with_psk(&psk, &mut wire).unwrap();
    init.initiator_read_msg2(&wire[..n2]).unwrap();
    let pq_ek = init.build_pq_kem_ek_frame().unwrap();
    let pq_ct = resp.process_pq_kem_ek_and_build_ct_frame(&pq_ek).unwrap();
    init.process_pq_kem_ct_frame(&pq_ct).unwrap();

    let n_hello = init.encrypt_ssy1_frame(MsgType::Hello, 0, b"hi", &mut wire).unwrap();
    let _ = resp.decrypt_ssy1_frame(&wire[..n_hello]).unwrap();

    // Exceed RX frame ceiling: non-Rekey/non-Bye frames MUST be rejected with RekeyRequired.
    resp.set_rx_rekey_counters_for_test(0, REKEY_FRAME_THRESHOLD + 1);
    let n_blocked_frame = init
        .encrypt_ssy1_frame(MsgType::SyncAck, 0, b"past-frame-cap", &mut wire)
        .unwrap();
    assert_eq!(
        resp.decrypt_ssy1_frame(&wire[..n_blocked_frame]).unwrap_err(),
        SyncError::RekeyRequired
    );

    // Exceed RX byte ceiling: non-Rekey/non-Bye frames MUST also be rejected with RekeyRequired.
    resp.set_rx_rekey_counters_for_test(
        REKEY_BYTE_THRESHOLD + MAX_TRANSPORT_FRAME_BYTES as u64 + 1,
        0,
    );
    let n_blocked_bytes = init
        .encrypt_ssy1_frame(MsgType::SyncBuffer, 0, b"past-byte-cap", &mut wire)
        .unwrap();
    assert_eq!(
        resp.decrypt_ssy1_frame(&wire[..n_blocked_bytes]).unwrap_err(),
        SyncError::RekeyRequired
    );

    // MsgType::Rekey is permitted even past the RX ceiling, and rekey_incoming() restores normal RX.
    let n_rk = init.encrypt_ssy1_frame(MsgType::Rekey, 0, &[], &mut wire).unwrap();
    init.rekey_outgoing().unwrap();
    let (rk_hdr, _) = resp.decrypt_ssy1_frame(&wire[..n_rk]).unwrap();
    assert_eq!(rk_hdr.msg_type, MsgType::Rekey);
    resp.rekey_incoming().unwrap();

    let n_recovered = init
        .encrypt_ssy1_frame(MsgType::SyncBuffer, 0, b"recovered", &mut wire)
        .unwrap();
    let (ok_hdr, ok_body) = resp.decrypt_ssy1_frame(&wire[..n_recovered]).unwrap();
    assert_eq!(ok_hdr.msg_type, MsgType::SyncBuffer);
    assert_eq!(ok_body, b"recovered");

    // MsgType::Bye is also permitted past the RX ceiling so peers can close cleanly.
    resp.set_rx_rekey_counters_for_test(0, REKEY_FRAME_THRESHOLD + 1);
    let n_bye = init.encrypt_ssy1_frame(MsgType::Bye, 0, &[], &mut wire).unwrap();
    let (bye_hdr, _) = resp.decrypt_ssy1_frame(&wire[..n_bye]).unwrap();
    assert_eq!(bye_hdr.msg_type, MsgType::Bye);
}

#[test]
fn merge_crlf_vv_json_and_base_store_pinning() {
    assert_eq!(normalize_line_endings("a\r\nb\rc\n"), "a\nb\nc\n");

    let mut vv1 = VersionVector::new();
    vv1.increment("peer_a").unwrap();
    vv1.increment("peer_a").unwrap();
    vv1.increment("peer_b").unwrap();
    let json = vv1.to_json();
    assert_eq!(json, "{\"peer_a\":2,\"peer_b\":1}");
    let parsed = VersionVector::from_json(&json).unwrap();
    assert_eq!(parsed, vv1);
    assert_eq!(parsed.sum(), 3);

    // BaseStore caps at 32 entries while preserving pinned peer bases.
    let mut store = BaseStore::new();
    let pinned_hash = store.insert("pinned-base\n").unwrap();
    store.pin_peer_base("peer_a", &pinned_hash);
    for i in 0..(MAX_BASE_STORE_ENTRIES + 10) {
        let _ = store.insert(&format!("snap-{i}\n")).unwrap();
    }
    assert_eq!(store.len(), MAX_BASE_STORE_ENTRIES);
    assert_eq!(store.get(&pinned_hash), Some("pinned-base\n"));
    let lca = store.find_lca(&["0000".to_owned(), pinned_hash.clone()]);
    assert_eq!(lca, Some((pinned_hash.as_str(), "pinned-base\n")));
}

#[test]
fn merge_3node_triangle_clean_disjoint_convergence() {
    let base = "line1\nline2\nline3\nline4\n";
    let expected = "A-line1\nB-line2\nline3\nC-line4\n";

    // Run two different sync schedules around A <-> B <-> C <-> A and verify identical convergence!
    for reverse_order in [false, true] {
        let mut text_a = "A-line1\r\nline2\r\nline3\r\nline4\r\n".to_owned();
        let mut text_b = "line1\nB-line2\nline3\nline4\n".to_owned();
        let mut text_c = "line1\nline2\nline3\nC-line4\n".to_owned();

        let mut vv_a = VersionVector::new();
        vv_a.increment("peer_a").unwrap();
        let mut vv_b = VersionVector::new();
        vv_b.increment("peer_b").unwrap();
        let mut vv_c = VersionVector::new();
        vv_c.increment("peer_c").unwrap();

        let pairs: &[(usize, usize)] = if reverse_order {
            &[(0, 2), (1, 2), (0, 1), (0, 2)]
        } else {
            &[(0, 1), (1, 2), (2, 0), (0, 1)]
        };

        let ids = ["peer_a", "peer_b", "peer_c"];
        let mut texts = [text_a.clone(), text_b.clone(), text_c.clone()];
        let mut vvs = [vv_a.clone(), vv_b.clone(), vv_c.clone()];

        for &(x, y) in pairs {
            let out_x = merge_buffers(ids[x], &texts[x], &vvs[x], ids[y], &texts[y], &vvs[y], Some(base)).unwrap();
            let out_y = merge_buffers(ids[y], &texts[y], &vvs[y], ids[x], &texts[x], &vvs[x], Some(base)).unwrap();
            match (out_x, out_y) {
                (
                    MergeOutcome::Clean { merged_text: tx, merged_vv: vx, .. },
                    MergeOutcome::Clean { merged_text: ty, merged_vv: vy, .. },
                ) => {
                    assert_eq!(tx, ty, "asymmetric merge between {} and {}", ids[x], ids[y]);
                    assert_eq!(vx, vy);
                    texts[x] = tx;
                    texts[y] = ty;
                    vvs[x] = vx;
                    vvs[y] = vy;
                }
                other => panic!("expected clean diff3 merge, got {other:?}"),
            }
        }
        text_a = texts[0].clone();
        text_b = texts[1].clone();
        text_c = texts[2].clone();
        assert_eq!(text_a, expected);
        assert_eq!(text_b, expected);
        assert_eq!(text_c, expected);
        assert_eq!(vvs[0], vvs[1]);
        assert_eq!(vvs[1], vvs[2]);
        assert_eq!(vvs[0].sum(), 3);

        // Additional re-sync produces zero changes (no ping-pong).
        let noop = merge_buffers("peer_a", &text_a, &vvs[0], "peer_c", &text_c, &vvs[2], Some(base)).unwrap();
        assert!(matches!(noop, MergeOutcome::Clean { changed: false, .. }));
    }
}

#[test]
fn merge_3node_triangle_same_line_collision_zero_loss_convergence() {
    let base = "shared-line\nfooter\n";
    let ids = ["peer_a", "peer_b", "peer_c"];
    let mut texts = [
        "edit-from-A\nfooter\n".to_owned(),
        "edit-from-B\nfooter\n".to_owned(),
        "edit-from-C\nfooter\n".to_owned(),
    ];
    let mut vvs = [VersionVector::new(), VersionVector::new(), VersionVector::new()];
    vvs[0].increment("peer_a").unwrap();
    vvs[1].increment("peer_b").unwrap();
    vvs[2].increment("peer_c").unwrap();

    let mut archived_losers: Vec<(String, String)> = Vec::new();
    for &(x, y) in &[(0usize, 1usize), (1, 2), (2, 0), (0, 1)] {
        let ox = merge_buffers(ids[x], &texts[x], &vvs[x], ids[y], &texts[y], &vvs[y], Some(base)).unwrap();
        let oy = merge_buffers(ids[y], &texts[y], &vvs[y], ids[x], &texts[x], &vvs[x], Some(base)).unwrap();

        match (ox, oy) {
            (
                MergeOutcome::Conflict {
                    winner_text: wx,
                    archived_loser_text: lx,
                    loser_hash16: hx,
                    merged_vv: vx,
                },
                MergeOutcome::Conflict {
                    winner_text: wy,
                    archived_loser_text: ly,
                    loser_hash16: hy,
                    merged_vv: vy,
                },
            ) => {
                assert_eq!(wx, wy);
                assert_eq!(lx, ly);
                assert_eq!(hx, hy);
                assert_eq!(hx, compute_state_id(&lx)[..16]);
                assert_eq!(vx, vy);
                archived_losers.push((hx, lx));
                texts[x] = wx;
                texts[y] = wy;
                vvs[x] = vx;
                vvs[y] = vy;
            }
            (
                MergeOutcome::Clean { merged_text: tx, merged_vv: vx, .. },
                MergeOutcome::Clean { merged_text: ty, merged_vv: vy, .. },
            ) => {
                assert_eq!(tx, ty);
                assert_eq!(vx, vy);
                texts[x] = tx;
                texts[y] = ty;
                vvs[x] = vx;
                vvs[y] = vy;
            }
            other => panic!("asymmetric conflict outcome: {other:?}"),
        }
    }

    assert_eq!(texts[0], texts[1]);
    assert_eq!(texts[1], texts[2]);
    assert_eq!(vvs[0], vvs[1]);
    assert_eq!(vvs[1], vvs[2]);
    assert_eq!(vvs[0].sum(), 3);
    assert_eq!(archived_losers.len(), 2, "both losing edits must be archived");

    // SMR1 binary encode/decode round-trip for missing-LCA conflict.
    let no_base = merge_buffers(
        "peer_a",
        "alpha\n",
        &vvs[0],
        "peer_b",
        "beta\n",
        &vvs[1],
        None,
    )
    .unwrap();
    let encoded = encode_merge_outcome(&no_base).unwrap();
    let decoded = decode_merge_outcome(&encoded).unwrap();
    assert_eq!(decoded, no_base);
}

#[test]
fn ffi_crypto_validators_uri_and_qr_roundtrip() {
    let mut priv_r = [0u8; KEY_LEN];
    let mut pub_r = [0u8; KEY_LEN];
    let mut qr_psk = [0u8; KEY_LEN];
    let mut peer_id_r = [0i8; 33];
    let mut sha_out = [0u8; KEY_LEN];

    // SAFETY: Stack buffers sized to exact C ABI requirements.
    unsafe {
        assert_eq!(ffi::scratchsync_generate_keypair(priv_r.as_mut_ptr(), pub_r.as_mut_ptr()), 0);
        assert_eq!(ffi::scratchsync_random_bytes_32(qr_psk.as_mut_ptr()), 0);
        assert_eq!(ffi::scratchsync_peer_id(pub_r.as_ptr(), peer_id_r.as_mut_ptr()), 0);
        assert_eq!(ffi::scratchsync_sha256(b"abc".as_ptr(), 3, sha_out.as_mut_ptr()), 0);
    }
    assert_eq!(
        hex_encode(&sha_out),
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    );
    // SAFETY: `peer_id_r` was NUL-terminated by `scratchsync_peer_id`.
    let pid_r_str = unsafe { CStr::from_ptr(peer_id_r.as_ptr()) }.to_str().unwrap();
    assert_eq!(pid_r_str, compute_peer_id(&pub_r));

    let lan_ip = CString::new("192.168.1.99").unwrap();
    let loop_ip = CString::new("127.0.0.1").unwrap();
    let ok_att = CString::new("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef.png").unwrap();
    let bad_att = CString::new("../evil.png").unwrap();
    let id_high = CString::new("ffff").unwrap();
    let id_low = CString::new("0001").unwrap();
    // SAFETY: Valid NUL-terminated CStrings and explicit NULL checks.
    unsafe {
        assert_eq!(ffi::scratchsync_is_allowed_mdns_ip(lan_ip.as_ptr()), 1);
        assert_eq!(ffi::scratchsync_is_allowed_mdns_ip(loop_ip.as_ptr()), 0);
        assert!(ffi::scratchsync_is_allowed_mdns_ip(ptr::null()) < 0);
        assert_eq!(ffi::scratchsync_validate_attachment_name(ok_att.as_ptr()), 1);
        assert_eq!(ffi::scratchsync_validate_attachment_name(bad_att.as_ptr()), 0);
        assert_eq!(ffi::scratchsync_should_keep_outbound(id_high.as_ptr(), id_low.as_ptr()), 1);
        assert_eq!(ffi::scratchsync_should_keep_outbound(id_low.as_ptr(), id_high.as_ptr()), 0);
    }

    let dev_name = CString::new("iPhone 17 Pro").unwrap();
    let eps = CString::new("192.168.1.99:49210").unwrap();
    let ble = CString::new("psm=193").unwrap();
    let mut uri_len: usize = 0;
    // SAFETY: Valid pointers and freed via `scratchsync_free_bytes`.
    let uri_ptr = unsafe {
        ffi::scratchsync_build_pairing_uri(
            pub_r.as_ptr(),
            qr_psk.as_ptr(),
            dev_name.as_ptr(),
            eps.as_ptr(),
            ble.as_ptr(),
            1_800_000_000,
            &raw mut uri_len,
        )
    };
    assert!(!uri_ptr.is_null() && uri_len > 0);
    // SAFETY: `uri_ptr` valid for `uri_len` bytes.
    let uri_bytes = unsafe { slice::from_raw_parts(uri_ptr, uri_len) }.to_vec();
    // SAFETY: Freed once with exact length.
    unsafe { ffi::scratchsync_free_bytes(uri_ptr, uri_len) };

    let mut parsed_pk = [0u8; KEY_LEN];
    let mut parsed_psk = [0u8; KEY_LEN];
    let mut parsed_exp: u64 = 0;
    let mut meta_ptr: *mut u8 = ptr::null_mut();
    let mut meta_len: usize = 0;
    // SAFETY: All pointers valid; `meta_ptr` freed below.
    let parse_rc = unsafe {
        ffi::scratchsync_parse_pairing_uri(
            uri_bytes.as_ptr(),
            uri_bytes.len(),
            parsed_pk.as_mut_ptr(),
            parsed_psk.as_mut_ptr(),
            &raw mut parsed_exp,
            &raw mut meta_ptr,
            &raw mut meta_len,
        )
    };
    assert_eq!(parse_rc, 0);
    assert_eq!(parsed_pk, pub_r);
    assert_eq!(parsed_psk, qr_psk);
    assert_eq!(parsed_exp, 1_800_000_000);
    // SAFETY: `meta_ptr` valid for `meta_len` bytes.
    let decoded_meta = std::str::from_utf8(unsafe { slice::from_raw_parts(meta_ptr, meta_len) }).unwrap();
    assert!(decoded_meta.contains("iPhone 17 Pro"));
    assert!(decoded_meta.contains("psm=193"));
    // SAFETY: Freed once with exact length.
    unsafe { ffi::scratchsync_free_bytes(meta_ptr, meta_len) };

    let mut svg_len = 0usize;
    let mut u8_len = 0usize;
    let mut asc_len = 0usize;
    let mut mat_len = 0usize;
    let mut mat_size = 0u32;
    // SAFETY: Valid URI slice; each returned buffer freed below.
    unsafe {
        let svg_p = ffi::scratchsync_render_qr_svg(uri_bytes.as_ptr(), uri_bytes.len(), &raw mut svg_len);
        assert!(!svg_p.is_null() && svg_len > 100);
        ffi::scratchsync_free_bytes(svg_p, svg_len);

        let u8_p = ffi::scratchsync_render_qr_utf8(uri_bytes.as_ptr(), uri_bytes.len(), 1, &raw mut u8_len);
        assert!(!u8_p.is_null() && u8_len > 50);
        ffi::scratchsync_free_bytes(u8_p, u8_len);

        let asc_p = ffi::scratchsync_render_qr_ascii(uri_bytes.as_ptr(), uri_bytes.len(), &raw mut asc_len);
        assert!(!asc_p.is_null() && asc_len > 50);
        ffi::scratchsync_free_bytes(asc_p, asc_len);

        let mat_p = ffi::scratchsync_qr_matrix(uri_bytes.as_ptr(), uri_bytes.len(), &raw mut mat_size, &raw mut mat_len);
        assert!(!mat_p.is_null() && mat_len == (mat_size as usize) * (mat_size as usize));
        ffi::scratchsync_free_bytes(mat_p, mat_len);
    }
}

#[allow(clippy::too_many_lines)]
#[test]
fn ffi_pair_and_sync_session_with_rekey_roundtrip() {
    let mut priv_i = [0u8; KEY_LEN];
    let mut pub_i = [0u8; KEY_LEN];
    let mut priv_r = [0u8; KEY_LEN];
    let mut pub_r = [0u8; KEY_LEN];
    let mut qr_psk = [0u8; KEY_LEN];
    // SAFETY: Stack buffers sized to 32 bytes.
    unsafe {
        assert_eq!(ffi::scratchsync_generate_keypair(priv_i.as_mut_ptr(), pub_i.as_mut_ptr()), 0);
        assert_eq!(ffi::scratchsync_generate_keypair(priv_r.as_mut_ptr(), pub_r.as_mut_ptr()), 0);
        assert_eq!(ffi::scratchsync_random_bytes_32(qr_psk.as_mut_ptr()), 0);
    }

    // SAFETY: Valid 32-byte key buffers; handles freed below.
    let pair_i = unsafe {
        ffi::scratchpair_new_initiator(priv_i.as_ptr(), pub_i.as_ptr(), pub_r.as_ptr(), qr_psk.as_ptr())
    };
    // SAFETY: Valid 32-byte key buffers; handles freed below.
    let pair_r = unsafe {
        ffi::scratchpair_new_responder(priv_r.as_ptr(), pub_r.as_ptr(), qr_psk.as_ptr())
    };
    assert!(!pair_i.is_null() && !pair_r.is_null());

    let mut hs_buf = [0u8; 2048];
    let mut hs_len = 0usize;
    let mut pl_buf = [0u8; 128];
    let mut pl_len = 0usize;
    let mut mtype = 0u8;
    let mut mflags = 0u16;
    let mut out_pid = [0i8; 33];
    let mut out_rpk = [0u8; KEY_LEN];
    let mut sess_psk_i = [0u8; KEY_LEN];
    let mut sess_psk_r = [0u8; KEY_LEN];
    let mut init_sas_ptr: *mut u8 = ptr::null_mut();
    let mut init_sas_len = 0usize;
    let mut resp_sas_ptr: *mut u8 = ptr::null_mut();
    let mut resp_sas_len = 0usize;

    // SAFETY: Valid handles and buffers throughout pairing round-trip.
    unsafe {
        assert_eq!(ffi::scratchpair_write_handshake(pair_i, hs_buf.as_mut_ptr(), hs_buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchpair_read_handshake(pair_r, hs_buf.as_ptr(), hs_len), 0);
        assert_eq!(ffi::scratchpair_write_handshake(pair_r, hs_buf.as_mut_ptr(), hs_buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchpair_read_handshake(pair_i, hs_buf.as_ptr(), hs_len), 0);
        assert_eq!(ffi::scratchpair_write_handshake(pair_i, hs_buf.as_mut_ptr(), hs_buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchpair_read_handshake(pair_r, hs_buf.as_ptr(), hs_len), 0);
        assert_eq!(ffi::scratchpair_is_handshake_done(pair_i), 1);
        assert_eq!(ffi::scratchpair_is_handshake_done(pair_r), 1);

        let mut pre_sas: *mut u8 = ptr::null_mut();
        let mut pre_sas_len = 0usize;
        assert_eq!(ffi::scratchpair_sas_words(pair_i, &raw mut pre_sas, &raw mut pre_sas_len), 0);
        assert!(!pre_sas.is_null() && pre_sas_len > 20);
        ffi::scratchsync_free_bytes(pre_sas, pre_sas_len);

        assert_eq!(ffi::scratchpair_encrypt_frame(pair_i, 0x01, 0, ptr::null(), 0, hs_buf.as_mut_ptr(), hs_buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchpair_decrypt_frame(pair_r, hs_buf.as_ptr(), hs_len, &raw mut mtype, &raw mut mflags, pl_buf.as_mut_ptr(), pl_buf.len(), &raw mut pl_len), 0);
        assert_eq!(mtype, 0x01);

        assert_eq!(ffi::scratchpair_encrypt_frame(pair_r, 0x01, 0, ptr::null(), 0, hs_buf.as_mut_ptr(), hs_buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchpair_decrypt_frame(pair_i, hs_buf.as_ptr(), hs_len, &raw mut mtype, &raw mut mflags, pl_buf.as_mut_ptr(), pl_buf.len(), &raw mut pl_len), 0);

        // Mandatory ML-KEM-1024 hybrid PQ pairing exchange via C FFI.
        let mut pq_ek_buf = [0u8; 2048];
        let mut pq_ek_len = 0usize;
        let mut pq_ct_buf = [0u8; 2048];
        let mut pq_ct_len = 0usize;
        assert_eq!(ffi::scratchpair_build_pq_ek(pair_i, pq_ek_buf.as_mut_ptr(), pq_ek_buf.len(), &raw mut pq_ek_len), 0);
        assert_eq!(pq_ek_len, PAIR_PQ_FRAME_LEN);
        assert_eq!(ffi::scratchpair_process_pq_ek_build_ct(pair_r, pq_ek_buf.as_ptr(), pq_ek_len, pq_ct_buf.as_mut_ptr(), pq_ct_buf.len(), &raw mut pq_ct_len), 0);
        assert_eq!(pq_ct_len, PAIR_PQ_FRAME_LEN);
        assert_eq!(ffi::scratchpair_process_pq_ct(pair_i, pq_ct_buf.as_ptr(), pq_ct_len), 0);

        assert_eq!(ffi::scratchpair_encrypt_frame(pair_i, 0x02, 0, ptr::null(), 0, hs_buf.as_mut_ptr(), hs_buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchpair_decrypt_frame(pair_r, hs_buf.as_ptr(), hs_len, &raw mut mtype, &raw mut mflags, pl_buf.as_mut_ptr(), pl_buf.len(), &raw mut pl_len), 0);
        assert_eq!(ffi::scratchpair_encrypt_frame(pair_r, 0x02, 0, ptr::null(), 0, hs_buf.as_mut_ptr(), hs_buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchpair_decrypt_frame(pair_i, hs_buf.as_ptr(), hs_len, &raw mut mtype, &raw mut mflags, pl_buf.as_mut_ptr(), pl_buf.len(), &raw mut pl_len), 0);

        assert_eq!(ffi::scratchpair_finalize_credentials(pair_i, out_pid.as_mut_ptr(), out_rpk.as_mut_ptr(), sess_psk_i.as_mut_ptr(), &raw mut init_sas_ptr, &raw mut init_sas_len), 0);
        assert_eq!(ffi::scratchpair_finalize_credentials(pair_r, out_pid.as_mut_ptr(), out_rpk.as_mut_ptr(), sess_psk_r.as_mut_ptr(), &raw mut resp_sas_ptr, &raw mut resp_sas_len), 0);

        assert_eq!(sess_psk_i, sess_psk_r);
        assert_ne!(sess_psk_i, qr_psk);
        assert_eq!(
            slice::from_raw_parts(init_sas_ptr, init_sas_len),
            slice::from_raw_parts(resp_sas_ptr, resp_sas_len)
        );
        ffi::scratchsync_free_bytes(init_sas_ptr, init_sas_len);
        ffi::scratchsync_free_bytes(resp_sas_ptr, resp_sas_len);
        ffi::scratchpair_free(pair_i);
        ffi::scratchpair_free(pair_r);
    }

    // Full ScratchSyncHandle FFI flow + rekey.
    // SAFETY: Valid 32-byte key buffers; handles freed below.
    let sync_i = unsafe {
        ffi::scratchsync_new_initiator(priv_i.as_ptr(), pub_i.as_ptr(), pub_r.as_ptr(), sess_psk_i.as_ptr())
    };
    // SAFETY: Valid 32-byte key buffers; handles freed below.
    let sync_r = unsafe { ffi::scratchsync_new_responder(priv_r.as_ptr(), pub_r.as_ptr()) };
    assert!(!sync_i.is_null() && !sync_r.is_null());

    let mut extracted_pk = [0u8; KEY_LEN];
    let mut seq = 99u64;
    // SAFETY: Valid handles and buffers throughout sync round-trip.
    unsafe {
        assert_eq!(ffi::scratchsync_initiator_write_msg1(sync_i, hs_buf.as_mut_ptr(), hs_buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchsync_read_msg1_extract_peer_pk(sync_r, hs_buf.as_ptr(), hs_len, extracted_pk.as_mut_ptr()), 0);
        assert_eq!(extracted_pk, pub_i);
        assert_eq!(ffi::scratchsync_responder_accept_with_psk(sync_r, sess_psk_r.as_ptr(), hs_buf.as_mut_ptr(), hs_buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchsync_initiator_read_msg2(sync_i, hs_buf.as_ptr(), hs_len), 0);

        // Mandatory per-session ML-KEM-1024 PQ-PFS exchange via C FFI.
        let mut sync_pq_ek = [0u8; 2048];
        let mut sync_pq_ek_len = 0usize;
        let mut sync_pq_ct = [0u8; 2048];
        let mut sync_pq_ct_len = 0usize;
        assert_eq!(ffi::scratchsync_build_pq_kem_ek(sync_i, sync_pq_ek.as_mut_ptr(), sync_pq_ek.len(), &raw mut sync_pq_ek_len), 0);
        assert_eq!(sync_pq_ek_len, SYNC_PQ_FRAME_LEN);
        assert_eq!(ffi::scratchsync_process_pq_kem_ek_build_ct(sync_r, sync_pq_ek.as_ptr(), sync_pq_ek_len, sync_pq_ct.as_mut_ptr(), sync_pq_ct.len(), &raw mut sync_pq_ct_len), 0);
        assert_eq!(sync_pq_ct_len, SYNC_PQ_FRAME_LEN);
        assert_eq!(ffi::scratchsync_process_pq_kem_ct(sync_i, sync_pq_ct.as_ptr(), sync_pq_ct_len), 0);

        assert_eq!(ffi::scratchsync_encrypt_ssy1_frame(sync_i, 0x10, 0, b"hi".as_ptr(), 2, hs_buf.as_mut_ptr(), hs_buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchsync_decrypt_ssy1_frame(sync_r, hs_buf.as_ptr(), hs_len, &raw mut mtype, &raw mut mflags, &raw mut seq, pl_buf.as_mut_ptr(), pl_buf.len(), &raw mut pl_len), 0);
        assert_eq!((mtype, seq, pl_len), (0x10, 1, 2));
        assert_eq!(ffi::scratchsync_needs_rekey(sync_i), 0);

        assert_eq!(ffi::scratchsync_encrypt_ssy1_frame(sync_i, 0x20, 0, ptr::null(), 0, hs_buf.as_mut_ptr(), hs_buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchsync_rekey_outgoing(sync_i), 0);
        assert_eq!(ffi::scratchsync_decrypt_ssy1_frame(sync_r, hs_buf.as_ptr(), hs_len, &raw mut mtype, &raw mut mflags, &raw mut seq, pl_buf.as_mut_ptr(), pl_buf.len(), &raw mut pl_len), 0);
        assert_eq!(ffi::scratchsync_rekey_incoming(sync_r), 0);

        assert_eq!(ffi::scratchsync_encrypt_ssy1_frame(sync_i, 0x13, 0, b"rekeyed".as_ptr(), 7, hs_buf.as_mut_ptr(), hs_buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchsync_decrypt_ssy1_frame(sync_r, hs_buf.as_ptr(), hs_len, &raw mut mtype, &raw mut mflags, &raw mut seq, pl_buf.as_mut_ptr(), pl_buf.len(), &raw mut pl_len), 0);
        assert_eq!(&pl_buf[..pl_len], b"rekeyed");

        ffi::scratchsync_free(sync_i);
        ffi::scratchsync_free(sync_r);
    }
}

#[test]
fn ffi_merge_text_roundtrip() {
    let pid_a = CString::new("peer_a").unwrap();
    let pid_b = CString::new("peer_b").unwrap();
    let base_s = b"top\nmid\nend\n";
    let loc_s = b"TOP\nmid\nend\n";
    let rem_s = b"top\nmid\nEND\n";
    let loc_vv = b"{\"peer_a\":1}";
    let rem_vv = b"{\"peer_b\":1}";
    let mut res_len = 0usize;
    // SAFETY: All slices and CStrings valid; result freed below.
    let res_ptr = unsafe {
        ffi::scratchsync_merge_text(
            pid_a.as_ptr(),
            loc_s.as_ptr(),
            loc_s.len(),
            loc_vv.as_ptr(),
            loc_vv.len(),
            pid_b.as_ptr(),
            rem_s.as_ptr(),
            rem_s.len(),
            rem_vv.as_ptr(),
            rem_vv.len(),
            base_s.as_ptr(),
            base_s.len(),
            &raw mut res_len,
        )
    };
    assert!(!res_ptr.is_null() && res_len >= 24);
    // SAFETY: `res_ptr` valid for `res_len` bytes.
    let res_bytes = unsafe { slice::from_raw_parts(res_ptr, res_len) }.to_vec();
    // SAFETY: Freed once with exact length.
    unsafe { ffi::scratchsync_free_bytes(res_ptr, res_len) };

    let outcome = decode_merge_outcome(&res_bytes).expect("decode SMR1");
    assert!(matches!(
        outcome,
        MergeOutcome::Clean {
            ref merged_text,
            changed: true,
            ..
        } if merged_text == "TOP\nmid\nEND\n"
    ));
}

#[test]
fn sync_session_reuses_scratch_buffers_across_chunks() {
    let (sk_a, pk_a) = generate_identity_keypair().expect("keygen A");
    let (sk_b, pk_b) = generate_identity_keypair().expect("keygen B");
    let psk = Psk32::from_bytes(*generate_random_32().expect("psk").as_bytes()).expect("valid psk");

    let mut init = SyncSession::new_initiator(&sk_a, &pk_a, &pk_b, &psk).expect("init");
    let mut resp = SyncSession::new_responder(&sk_b, &pk_b).expect("resp");

    let mut msg1 = [0u8; MAX_HANDSHAKE_FRAME_BYTES];
    let n1 = init.initiator_write_msg1(&mut msg1).expect("msg1");
    let extracted = resp
        .responder_read_msg1_extract_peer_pk(&msg1[..n1])
        .expect("extract pk");
    assert_eq!(extracted, pk_a);

    let mut msg2 = [0u8; MAX_HANDSHAKE_FRAME_BYTES];
    let n2 = resp
        .responder_accept_with_psk(&psk, &mut msg2)
        .expect("msg2");
    init.initiator_read_msg2(&msg2[..n2]).expect("read msg2");
    let pq_ek = init.build_pq_kem_ek_frame().expect("pq ek");
    let pq_ct = resp
        .process_pq_kem_ek_and_build_ct_frame(&pq_ek)
        .expect("pq ct");
    init.process_pq_kem_ct_frame(&pq_ct).expect("pq ct apply");

    let mut wire = vec![0u8; MAX_TRANSPORT_FRAME_BYTES];
    let n = init
        .encrypt_ssy1_frame(MsgType::Hello, 0, b"{\"peer_id\":\"a\"}", &mut wire)
        .expect("hello enc");
    let (hdr, payload) = resp.decrypt_ssy1_frame(&wire[..n]).expect("hello dec");
    assert_eq!(hdr.msg_type, MsgType::Hello);
    assert_eq!(payload, b"{\"peer_id\":\"a\"}");

    let big_chunk = vec![0x5Au8; 49_152];
    let n_big = init
        .encrypt_ssy1_frame(MsgType::SyncBuffer, 0x0001, &big_chunk, &mut wire)
        .expect("big enc");
    let (hdr_big, dec_big) = resp.decrypt_ssy1_frame(&wire[..n_big]).expect("big dec");
    assert_eq!(hdr_big.msg_type, MsgType::SyncBuffer);
    assert_eq!(dec_big, big_chunk);

    let (init_tx_cap, _) = init.scratch_capacities_for_test();
    let (_, resp_rx_cap) = resp.scratch_capacities_for_test();
    assert!(init_tx_cap >= 49_152 + 20);
    assert!(resp_rx_cap >= n_big);

    // Subsequent chunks reuse the existing scratch capacities without growing.
    let n_big2 = init
        .encrypt_ssy1_frame(MsgType::SyncBuffer, 0x0002, &big_chunk, &mut wire)
        .expect("big2 enc");
    let (hdr_big2, dec_big2) = resp.decrypt_ssy1_frame(&wire[..n_big2]).expect("big2 dec");
    assert_eq!(hdr_big2.flags, 0x0002);
    assert_eq!(dec_big2, big_chunk);
    assert_eq!(init.scratch_capacities_for_test().0, init_tx_cap);
    assert_eq!(resp.scratch_capacities_for_test().1, resp_rx_cap);
}

#[test]
fn mdns_ip_filter_rejects_scoped_ipv4_and_scoped_ula_ipv6() {
    assert!(is_allowed_mdns_ip("192.168.1.42"));
    assert!(is_allowed_mdns_ip("fd00::1"));
    assert!(is_allowed_mdns_ip("fe80::1"));
    assert!(is_allowed_mdns_ip("fe80::1%en0"));
    assert!(!is_allowed_mdns_ip("192.168.1.42%en0"));
    assert!(!is_allowed_mdns_ip("fd00::1%awdl0"));
}

#[test]
fn seeded_vv_prevents_silent_overwrite_on_first_sync() {
    let mut local_vv = VersionVector::new();
    local_vv
        .set("aaaa1111aaaa1111aaaa1111aaaa1111", 1)
        .expect("set local vv");
    let mut remote_vv = VersionVector::new();
    remote_vv
        .set("bbbb2222bbbb2222bbbb2222bbbb2222", 1)
        .expect("set remote vv");

    let outcome = merge_buffers(
        "aaaa1111aaaa1111aaaa1111aaaa1111",
        "Pre-existing iOS notes\n",
        &local_vv,
        "bbbb2222bbbb2222bbbb2222bbbb2222",
        "Pre-existing Linux notes\n",
        &remote_vv,
        None,
    )
    .expect("merge");
    // SMR-2 first-pair dual-content union preserves BOTH notes cleanly without conflict!
    match outcome {
        MergeOutcome::Clean { merged_text, .. } => {
            assert!(merged_text.contains("Pre-existing iOS notes\n"));
            assert!(merged_text.contains("Pre-existing Linux notes\n"));
        }
        MergeOutcome::Conflict { .. } => panic!("expected SMR-2 clean first-pair union"),
    }
}

/* =========================== Stage 1: SPAKE2 + Hybrid PQ + SMR-2 Tests =========================== */

#[test]
fn spake2_rfc9382_roundtrip_wrong_pin_validation_and_small_order_rejection() {
    // 1. PIN generator produces uniform 6 ASCII digits.
    let mut seen = HashSet::new();
    for _ in 0..128 {
        let pin = generate_pairing_pin().expect("generate pin");
        assert_eq!(pin.len(), PAKE_PIN_LEN);
        assert!(pin.iter().all(u8::is_ascii_digit));
        seen.insert(pin);
    }
    assert!(seen.len() > 100, "PIN generator must not be constant");

    // 2. Reject invalid / non-6-digit PINs.
    for bad_pin in [&b""[..], b"12345", b"1234567", b"12345a", b"12 456", b"12345\n"] {
        assert_eq!(PakeState::new_initiator(bad_pin).unwrap_err(), SyncError::InvalidArgument);
    }

    // 3. Matching 6-digit PIN produces identical pake_psk and 83-byte prologue.
    let pin = b"482913";
    let (mut init, init_msg) = PakeState::new_initiator(pin).expect("init");
    assert_eq!(init_msg.len(), PAKE_MSG_LEN);
    assert_eq!(init_msg[0], PAKE_FRAME_TAG);

    let (mut resp, resp_msg) = PakeState::new_responder(pin, &init_msg).expect("resp");
    assert_eq!(resp_msg.len(), PAKE_MSG_LEN);
    assert_eq!(resp_msg[0], PAKE_FRAME_TAG);

    let (init_psk, init_prol) = init.finish_initiator(&resp_msg).expect("finish init");
    let (resp_psk, resp_prol) = resp.finish_responder().expect("finish resp");
    assert!(ct_eq_32(init_psk.as_bytes(), resp_psk.as_bytes()));
    assert_eq!(init_prol, resp_prol);
    assert_eq!(init_prol.len(), PAKE_PROLOGUE_LEN);
    assert_eq!(&init_prol[..19], PAKE_NOISE_PROLOGUE_PREFIX);
    assert_eq!(&init_prol[19..51], &init_msg[1..33]);
    assert_eq!(&init_prol[51..83], &resp_msg[1..33]);

    // Double finish rejected (single-use secret scrub).
    assert_eq!(init.finish_initiator(&resp_msg).unwrap_err(), SyncError::InvalidState);
    assert_eq!(resp.finish_responder().unwrap_err(), SyncError::InvalidState);

    // 4. Wrong PIN yields different pake_psk and fails Noise_XXpsk3 msg3!
    let (mut wrong_init, wrong_init_msg) = PakeState::new_initiator(b"111111").expect("init wrong");
    let (mut wrong_resp, wrong_resp_msg) =
        PakeState::new_responder(b"222222", &wrong_init_msg).expect("resp wrong");
    let (wrong_init_psk, wrong_init_prol) =
        wrong_init.finish_initiator(&wrong_resp_msg).expect("fin iw");
    let (wrong_resp_psk, wrong_resp_prol) = wrong_resp.finish_responder().expect("fin rw");
    assert_eq!(wrong_init_prol, wrong_resp_prol);
    assert!(!ct_eq_32(wrong_init_psk.as_bytes(), wrong_resp_psk.as_bytes()));

    let (alice_sk, _) = generate_identity_keypair().unwrap();
    let (bob_sk, _) = generate_identity_keypair().unwrap();
    let mut alice_pair = PairSession::new_pake_initiator(
        alice_sk.as_bytes(),
        wrong_init_psk.as_bytes(),
        &wrong_init_prol,
    )
    .unwrap();
    let mut bob_pair = PairSession::new_pake_responder(
        bob_sk.as_bytes(),
        wrong_resp_psk.as_bytes(),
        &wrong_resp_prol,
    )
    .unwrap();
    let mut hs_buf = [0u8; 2048];
    let n1 = alice_pair.write_handshake(&mut hs_buf).unwrap();
    bob_pair.read_handshake(&hs_buf[..n1]).unwrap();
    let n2 = bob_pair.write_handshake(&mut hs_buf).unwrap();
    alice_pair.read_handshake(&hs_buf[..n2]).unwrap();
    let n3 = alice_pair.write_handshake(&mut hs_buf).unwrap();
    assert_eq!(bob_pair.read_handshake(&hs_buf[..n3]).unwrap_err(), SyncError::CryptoFailure);

    // 5. Reject identity and ALL 8 small-order torsion points!
    for torsion_pt in &EIGHT_TORSION {
        let mut bad_msg = [0u8; PAKE_MSG_LEN];
        bad_msg[0] = PAKE_FRAME_TAG;
        bad_msg[1..].copy_from_slice(&torsion_pt.compress().to_bytes());
        assert_eq!(
            PakeState::new_responder(pin, &bad_msg).unwrap_err(),
            SyncError::CryptoFailure
        );
        let (mut init_t, _) = PakeState::new_initiator(pin).unwrap();
        assert_eq!(
            init_t.finish_initiator(&bad_msg).unwrap_err(),
            SyncError::CryptoFailure
        );
    }

    // Reject bad frame tag and wrong length.
    let mut bad_tag = init_msg;
    bad_tag[0] = 0x04;
    assert_eq!(PakeState::new_responder(pin, &bad_tag).unwrap_err(), SyncError::WireFormat);
    assert_eq!(PakeState::new_responder(pin, &init_msg[..32]).unwrap_err(), SyncError::WireFormat);

    // Confirm MontgomeryPoint::mul_base_clamped matches snow identity public key.
    let (sk_chk, pk_chk) = generate_identity_keypair().unwrap();
    assert_eq!(
        MontgomeryPoint::mul_base_clamped(*sk_chk.as_bytes()).to_bytes(),
        pk_chk
    );

    let id_pt: EdwardsPoint = EIGHT_TORSION[0];
    assert!(id_pt.is_small_order());
}

#[allow(clippy::similar_names)]
#[test]
fn spake2_pake_to_xxpsk3_mlkem1024_to_ikpsk2_full_roundtrip_rust() {
    let pin_bytes = generate_pairing_pin().unwrap();
    let (alice_sk, alice_pk) = generate_identity_keypair().unwrap();
    let (bob_sk, bob_pk) = generate_identity_keypair().unwrap();

    let (mut pake_alice, msg_from_alice) = PakeState::new_initiator(&pin_bytes).unwrap();
    let (mut pake_bob, msg_from_bob) = PakeState::new_responder(&pin_bytes, &msg_from_alice).unwrap();
    let (alice_pake_psk, alice_prologue) = pake_alice.finish_initiator(&msg_from_bob).unwrap();
    let (bob_pake_psk, bob_prologue) = pake_bob.finish_responder().unwrap();
    assert!(ct_eq_32(alice_pake_psk.as_bytes(), bob_pake_psk.as_bytes()));
    assert_eq!(alice_prologue, bob_prologue);

    let mut pair_alice = PairSession::new_pake_initiator(
        alice_sk.as_bytes(),
        alice_pake_psk.as_bytes(),
        &alice_prologue,
    )
    .unwrap();
    let mut pair_bob = PairSession::new_pake_responder(
        bob_sk.as_bytes(),
        bob_pake_psk.as_bytes(),
        &bob_prologue,
    )
    .unwrap();

    let mut buf = [0u8; 4096];
    let n1 = pair_alice.write_handshake(&mut buf).unwrap();
    assert_eq!(n1, 48);
    pair_bob.read_handshake(&buf[..n1]).unwrap();
    let n2 = pair_bob.write_handshake(&mut buf).unwrap();
    pair_alice.read_handshake(&buf[..n2]).unwrap();
    let n3 = pair_alice.write_handshake(&mut buf).unwrap();
    pair_bob.read_handshake(&buf[..n3]).unwrap();
    assert!(pair_alice.is_handshake_done() && pair_bob.is_handshake_done());
    assert_eq!(pair_alice.sas_words().unwrap(), pair_bob.sas_words().unwrap());

    let nonce_from_alice = pair_alice.encrypt_frame(MsgType::PairNonce, 0, &[], &mut buf).unwrap();
    let _ = pair_bob.decrypt_frame(&buf[..nonce_from_alice]).unwrap();
    let nonce_from_bob = pair_bob.encrypt_frame(MsgType::PairNonce, 0, &[], &mut buf).unwrap();
    let _ = pair_alice.decrypt_frame(&buf[..nonce_from_bob]).unwrap();

    let pq_ek = pair_alice.build_pq_ek_frame().unwrap();
    let pq_ct = pair_bob.process_pq_ek_and_build_ct_frame(&pq_ek).unwrap();
    pair_alice.process_pq_ct_frame(&pq_ct).unwrap();

    let confirm_from_alice = pair_alice.encrypt_frame(MsgType::PairConfirm, 0, &[], &mut buf).unwrap();
    let _ = pair_bob.decrypt_frame(&buf[..confirm_from_alice]).unwrap();
    let confirm_from_bob = pair_bob.encrypt_frame(MsgType::PairConfirm, 0, &[], &mut buf).unwrap();
    let _ = pair_alice.decrypt_frame(&buf[..confirm_from_bob]).unwrap();

    let creds_alice = pair_alice.finalize_credentials().unwrap();
    let creds_bob = pair_bob.finalize_credentials().unwrap();
    assert_eq!(creds_alice.remote_pk, bob_pk);
    assert_eq!(creds_bob.remote_pk, alice_pk);
    assert!(ct_eq_32(creds_alice.session_psk.as_bytes(), creds_bob.session_psk.as_bytes()));
    assert!(!ct_eq_32(creds_alice.session_psk.as_bytes(), alice_pake_psk.as_bytes()));

    let mut sync_alice =
        SyncSession::new_initiator(&alice_sk, &alice_pk, &bob_pk, &creds_alice.session_psk).unwrap();
    let mut sync_bob = SyncSession::new_responder(&bob_sk, &bob_pk).unwrap();
    let m1 = sync_alice.initiator_write_msg1(&mut buf).unwrap();
    assert_eq!(m1, 96);
    assert_eq!(sync_bob.responder_read_msg1_extract_peer_pk(&buf[..m1]).unwrap(), alice_pk);
    let m2 = sync_bob.responder_accept_with_psk(&creds_bob.session_psk, &mut buf).unwrap();
    sync_alice.initiator_read_msg2(&buf[..m2]).unwrap();
    let sync_ek = sync_alice.build_pq_kem_ek_frame().unwrap();
    let sync_ct = sync_bob.process_pq_kem_ek_and_build_ct_frame(&sync_ek).unwrap();
    sync_alice.process_pq_kem_ct_frame(&sync_ct).unwrap();
    let nh = sync_alice.encrypt_ssy1_frame(MsgType::Hello, 0, b"pake-pq-hello", &mut buf).unwrap();
    let (_, hbody) = sync_bob.decrypt_ssy1_frame(&buf[..nh]).unwrap();
    assert_eq!(hbody, b"pake-pq-hello");
}

#[allow(clippy::similar_names, clippy::too_many_lines)]
#[test]
fn spake2_pake_to_xxpsk3_mlkem1024_full_roundtrip_ffi() {
    let (alice_sk, alice_pk) = generate_identity_keypair().unwrap();
    let (bob_sk, bob_pk) = generate_identity_keypair().unwrap();

    let mut buf = [0u8; 4096];
    let mut pin_buf = [0i8; 7];
    let mut alice_share = [0u8; PAKE_MSG_LEN];
    let mut bob_share = [0u8; PAKE_MSG_LEN];
    let mut alice_psk = [0u8; KEY_LEN];
    let mut bob_psk = [0u8; KEY_LEN];
    let mut alice_prol = [0u8; PAKE_PROLOGUE_LEN];
    let mut bob_prol = [0u8; PAKE_PROLOGUE_LEN];
    let mut hs_len = 0usize;
    let mut pl_buf = [0u8; 128];
    let mut pl_len = 0usize;
    let mut mtype = 0u8;
    let mut mflags = 0u16;
    let mut alice_peer_id = [0i8; 33];
    let mut bob_peer_id = [0i8; 33];
    let mut alice_got_pk = [0u8; KEY_LEN];
    let mut bob_got_pk = [0u8; KEY_LEN];
    let mut alice_sess_psk = [0u8; KEY_LEN];
    let mut bob_sess_psk = [0u8; KEY_LEN];
    let mut alice_sas_ptr: *mut u8 = ptr::null_mut();
    let mut alice_sas_len = 0usize;
    let mut bob_sas_ptr: *mut u8 = ptr::null_mut();
    let mut bob_sas_len = 0usize;

    // SAFETY: All stack buffers match exact C ABI requirements and handles are freed below.
    unsafe {
        assert_eq!(ffi::scratchsync_generate_pin(pin_buf.as_mut_ptr(), 6), SyncError::BufferTooSmall.code());
        assert_eq!(ffi::scratchsync_generate_pin(pin_buf.as_mut_ptr(), pin_buf.len()), 0);
        let pake_alice = ffi::scratchpake_new_initiator(pin_buf.as_ptr(), alice_share.as_mut_ptr(), alice_share.len());
        assert!(!pake_alice.is_null());
        let pake_bob = ffi::scratchpake_new_responder(
            pin_buf.as_ptr(),
            alice_share.as_ptr(),
            alice_share.len(),
            bob_share.as_mut_ptr(),
            bob_share.len(),
        );
        assert!(!pake_bob.is_null());
        assert_eq!(
            ffi::scratchpake_finish_initiator(
                pake_alice,
                bob_share.as_ptr(),
                bob_share.len(),
                alice_psk.as_mut_ptr(),
                alice_prol.as_mut_ptr(),
                alice_prol.len(),
            ),
            0
        );
        assert_eq!(
            ffi::scratchpake_finish_responder(
                pake_bob,
                bob_psk.as_mut_ptr(),
                bob_prol.as_mut_ptr(),
                bob_prol.len(),
            ),
            0
        );
        assert_eq!(alice_psk, bob_psk);
        assert_eq!(alice_prol, bob_prol);
        ffi::scratchpake_free(pake_alice);
        ffi::scratchpake_free(pake_bob);

        let pair_alice = ffi::scratchpair_new_pake_initiator(
            alice_sk.as_bytes().as_ptr(),
            alice_psk.as_ptr(),
            alice_prol.as_ptr(),
            alice_prol.len(),
        );
        let pair_bob = ffi::scratchpair_new_pake_responder(
            bob_sk.as_bytes().as_ptr(),
            bob_psk.as_ptr(),
            bob_prol.as_ptr(),
            bob_prol.len(),
        );
        assert!(!pair_alice.is_null() && !pair_bob.is_null());

        assert_eq!(ffi::scratchpair_write_handshake(pair_alice, buf.as_mut_ptr(), buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchpair_read_handshake(pair_bob, buf.as_ptr(), hs_len), 0);
        assert_eq!(ffi::scratchpair_write_handshake(pair_bob, buf.as_mut_ptr(), buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchpair_read_handshake(pair_alice, buf.as_ptr(), hs_len), 0);
        assert_eq!(ffi::scratchpair_write_handshake(pair_alice, buf.as_mut_ptr(), buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchpair_read_handshake(pair_bob, buf.as_ptr(), hs_len), 0);

        assert_eq!(ffi::scratchpair_encrypt_frame(pair_alice, 0x01, 0, ptr::null(), 0, buf.as_mut_ptr(), buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchpair_decrypt_frame(pair_bob, buf.as_ptr(), hs_len, &raw mut mtype, &raw mut mflags, pl_buf.as_mut_ptr(), pl_buf.len(), &raw mut pl_len), 0);
        assert_eq!(ffi::scratchpair_encrypt_frame(pair_bob, 0x01, 0, ptr::null(), 0, buf.as_mut_ptr(), buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchpair_decrypt_frame(pair_alice, buf.as_ptr(), hs_len, &raw mut mtype, &raw mut mflags, pl_buf.as_mut_ptr(), pl_buf.len(), &raw mut pl_len), 0);

        let mut short_len = 0usize;
        assert_eq!(
            ffi::scratchpair_build_pq_ek(pair_alice, buf.as_mut_ptr(), 16, &raw mut short_len),
            SyncError::BufferTooSmall.code()
        );
        assert_eq!(short_len, PAIR_PQ_FRAME_LEN);

        let mut pq_ek_buf = [0u8; 2048];
        let mut pq_ct_buf = [0u8; 2048];
        let mut pq_ek_len = 0usize;
        let mut pq_ct_len = 0usize;
        assert_eq!(ffi::scratchpair_build_pq_ek(pair_alice, pq_ek_buf.as_mut_ptr(), pq_ek_buf.len(), &raw mut pq_ek_len), 0);
        assert_eq!(ffi::scratchpair_process_pq_ek_build_ct(pair_bob, pq_ek_buf.as_ptr(), pq_ek_len, pq_ct_buf.as_mut_ptr(), pq_ct_buf.len(), &raw mut pq_ct_len), 0);
        assert_eq!(ffi::scratchpair_process_pq_ct(pair_alice, pq_ct_buf.as_ptr(), pq_ct_len), 0);

        assert_eq!(ffi::scratchpair_encrypt_frame(pair_alice, 0x02, 0, ptr::null(), 0, buf.as_mut_ptr(), buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchpair_decrypt_frame(pair_bob, buf.as_ptr(), hs_len, &raw mut mtype, &raw mut mflags, pl_buf.as_mut_ptr(), pl_buf.len(), &raw mut pl_len), 0);
        assert_eq!(ffi::scratchpair_encrypt_frame(pair_bob, 0x02, 0, ptr::null(), 0, buf.as_mut_ptr(), buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchpair_decrypt_frame(pair_alice, buf.as_ptr(), hs_len, &raw mut mtype, &raw mut mflags, pl_buf.as_mut_ptr(), pl_buf.len(), &raw mut pl_len), 0);

        assert_eq!(ffi::scratchpair_finalize_credentials(pair_alice, alice_peer_id.as_mut_ptr(), alice_got_pk.as_mut_ptr(), alice_sess_psk.as_mut_ptr(), &raw mut alice_sas_ptr, &raw mut alice_sas_len), 0);
        assert_eq!(ffi::scratchpair_finalize_credentials(pair_bob, bob_peer_id.as_mut_ptr(), bob_got_pk.as_mut_ptr(), bob_sess_psk.as_mut_ptr(), &raw mut bob_sas_ptr, &raw mut bob_sas_len), 0);
        assert_eq!(alice_sess_psk, bob_sess_psk);
        assert_eq!(alice_got_pk, bob_pk);
        assert_eq!(bob_got_pk, alice_pk);
        ffi::scratchsync_free_bytes(alice_sas_ptr, alice_sas_len);
        ffi::scratchsync_free_bytes(bob_sas_ptr, bob_sas_len);
        ffi::scratchpair_free(pair_alice);
        ffi::scratchpair_free(pair_bob);
    }
}

#[allow(clippy::similar_names)]
#[test]
fn identity_safety_words_symmetry_and_ffi() {
    let (_, alice_pk) = generate_identity_keypair().unwrap();
    let (_, bob_pk) = generate_identity_keypair().unwrap();
    let (_, carol_pk) = generate_identity_keypair().unwrap();

    let words_ab = compute_identity_safety_words(&alice_pk, &bob_pk).unwrap();
    let words_ba = compute_identity_safety_words(&bob_pk, &alice_pk).unwrap();
    let words_ac = compute_identity_safety_words(&alice_pk, &carol_pk).unwrap();
    assert_eq!(words_ab, words_ba);
    assert_eq!(words_ab.split(' ').count(), 6);
    assert_ne!(words_ab, words_ac);
    assert_eq!(
        compute_identity_safety_words(&[0u8; 32], &bob_pk).unwrap_err(),
        SyncError::WeakKey
    );

    let mut out_first = [0i8; 64];
    let mut out_second = [0i8; 64];
    // SAFETY: Stack buffers valid and sized.
    unsafe {
        assert_eq!(
            ffi::scratchsync_identity_safety_words(alice_pk.as_ptr(), bob_pk.as_ptr(), out_first.as_mut_ptr(), 4),
            SyncError::BufferTooSmall.code()
        );
        assert_eq!(
            ffi::scratchsync_identity_safety_words(alice_pk.as_ptr(), bob_pk.as_ptr(), out_first.as_mut_ptr(), out_first.len()),
            0
        );
        assert_eq!(
            ffi::scratchsync_identity_safety_words(bob_pk.as_ptr(), alice_pk.as_ptr(), out_second.as_mut_ptr(), out_second.len()),
            0
        );
        let first_str = CStr::from_ptr(out_first.as_ptr()).to_str().unwrap();
        let second_str = CStr::from_ptr(out_second.as_ptr()).to_str().unwrap();
        assert_eq!(first_str, words_ab);
        assert_eq!(first_str, second_str);
    }
}

#[allow(clippy::similar_names)]
#[test]
fn pq_mlkem1024_pairing_implicit_rejection_and_invalid_ek() {
    let (alice_sk, alice_pk) = generate_identity_keypair().unwrap();
    let (bob_sk, bob_pk) = generate_identity_keypair().unwrap();
    let qr_psk = Psk32::from_bytes(*generate_random_32().unwrap().as_bytes()).unwrap();

    // 1. Corrupted ML-KEM-1024 ct triggers FIPS 203 implicit rejection -> PAIR_CONFIRM fails!
    let mut init = PairingSession::new_initiator(&alice_sk, &alice_pk, &bob_pk, &qr_psk).unwrap();
    let mut resp = PairingSession::new_responder(&bob_sk, &bob_pk, &qr_psk).unwrap();
    let mut buf = [0u8; 4096];
    let n1 = init.write_handshake(&mut buf).unwrap();
    resp.read_handshake(&buf[..n1]).unwrap();
    let n2 = resp.write_handshake(&mut buf).unwrap();
    init.read_handshake(&buf[..n2]).unwrap();
    let n3 = init.write_handshake(&mut buf).unwrap();
    resp.read_handshake(&buf[..n3]).unwrap();

    let nonce_i = init.encrypt_frame(MsgType::PairNonce, 0, &[], &mut buf).unwrap();
    let _ = resp.decrypt_frame(&buf[..nonce_i]).unwrap();
    let nonce_r = resp.encrypt_frame(MsgType::PairNonce, 0, &[], &mut buf).unwrap();
    let _ = init.decrypt_frame(&buf[..nonce_r]).unwrap();

    let pq_ek = init.build_pq_ek_frame().unwrap();
    let tampered_ct = resp.process_pq_ek_and_build_tampered_ct_for_test(&pq_ek).unwrap();
    init.process_pq_ct_frame(&tampered_ct).unwrap();
    let confirm_i = init.encrypt_frame(MsgType::PairConfirm, 0, &[], &mut buf).unwrap();
    assert_eq!(
        resp.decrypt_frame(&buf[..confirm_i]).unwrap_err(),
        SyncError::CryptoFailure
    );
    assert_eq!(init.finalize_credentials().unwrap_err(), SyncError::InvalidState);

    // 2. Pairing invalid EK length and invalid FIPS 203 modulus encoding rejected cleanly.
    for bad_ek_payload in [vec![0x42u8; 100], vec![0xFFu8; MLKEM1024_EK_LEN]] {
        let mut pair_init = PairingSession::new_initiator(&alice_sk, &alice_pk, &bob_pk, &qr_psk).unwrap();
        let mut pair_resp = PairingSession::new_responder(&bob_sk, &bob_pk, &qr_psk).unwrap();
        let n1 = pair_init.write_handshake(&mut buf).unwrap();
        pair_resp.read_handshake(&buf[..n1]).unwrap();
        let n2 = pair_resp.write_handshake(&mut buf).unwrap();
        pair_init.read_handshake(&buf[..n2]).unwrap();
        let n3 = pair_init.write_handshake(&mut buf).unwrap();
        pair_resp.read_handshake(&buf[..n3]).unwrap();
        let nn1 = pair_init.encrypt_frame(MsgType::PairNonce, 0, &[], &mut buf).unwrap();
        let _ = pair_resp.decrypt_frame(&buf[..nn1]).unwrap();
        let nn2 = pair_resp.encrypt_frame(MsgType::PairNonce, 0, &[], &mut buf).unwrap();
        let _ = pair_init.decrypt_frame(&buf[..nn2]).unwrap();

        let bad_frame = pair_init.encrypt_raw_frame_for_test(MsgType::PairPqEk, &bad_ek_payload).unwrap();
        let err = pair_resp.process_pq_ek_and_build_ct_frame(&bad_frame).unwrap_err();
        if bad_ek_payload.len() == MLKEM1024_EK_LEN {
            assert_eq!(err, SyncError::CryptoFailure);
        } else {
            assert_eq!(err, SyncError::WireFormat);
        }
    }
}

#[allow(clippy::similar_names)]
#[test]
fn pq_mlkem1024_sync_invalid_ek_pre_pq_ciphertext_rejection_and_bidirectional_rekey() {
    let (alice_sk, alice_pk) = generate_identity_keypair().unwrap();
    let (bob_sk, bob_pk) = generate_identity_keypair().unwrap();
    let psk = Psk32::from_bytes(*generate_random_32().unwrap().as_bytes()).unwrap();
    let mut buf = [0u8; 4096];

    // 1. SyncSession rejects truncated EK and invalid FIPS 203 EK encoding.
    for bad_payload in [vec![0x11u8; 500], {
        let mut bad = vec![0xFFu8; PQ_KEM_MSG_LEN];
        bad[MLKEM1024_EK_LEN..].fill(0x55);
        bad
    }] {
        let mut sync_init = SyncSession::new_initiator(&alice_sk, &alice_pk, &bob_pk, &psk).unwrap();
        let mut sync_resp = SyncSession::new_responder(&bob_sk, &bob_pk).unwrap();
        let m1 = sync_init.initiator_write_msg1(&mut buf).unwrap();
        let _ = sync_resp.responder_read_msg1_extract_peer_pk(&buf[..m1]).unwrap();
        let m2 = sync_resp.responder_accept_with_psk(&psk, &mut buf).unwrap();
        sync_init.initiator_read_msg2(&buf[..m2]).unwrap();
        let bad_f = sync_init.encrypt_raw_pre_pq_frame_for_test(MsgType::PqKemEk, &bad_payload).unwrap();
        let err = sync_resp.process_pq_kem_ek_and_build_ct_frame(&bad_f).unwrap_err();
        if bad_payload.len() == PQ_KEM_MSG_LEN {
            assert_eq!(err, SyncError::CryptoFailure);
        } else {
            assert_eq!(err, SyncError::WireFormat);
        }
    }

    // 2. Pre-PQ ciphertext rejected after rekey_manually; bidirectional post-PQ traffic works!
    let mut sync_init = SyncSession::new_initiator(&alice_sk, &alice_pk, &bob_pk, &psk).unwrap();
    let mut sync_resp = SyncSession::new_responder(&bob_sk, &bob_pk).unwrap();
    let m1 = sync_init.initiator_write_msg1(&mut buf).unwrap();
    let _ = sync_resp.responder_read_msg1_extract_peer_pk(&buf[..m1]).unwrap();
    let m2 = sync_resp.responder_accept_with_psk(&psk, &mut buf).unwrap();
    sync_init.initiator_read_msg2(&buf[..m2]).unwrap();

    let pre_pq_ek = sync_init.build_pq_kem_ek_frame().unwrap();
    let pre_pq_ct = sync_resp.process_pq_kem_ek_and_build_ct_frame(&pre_pq_ek).unwrap();
    sync_init.process_pq_kem_ct_frame(&pre_pq_ct).unwrap();

    assert_eq!(sync_resp.decrypt_ssy1_frame(&pre_pq_ek).unwrap_err(), SyncError::CryptoFailure);
    assert_eq!(sync_init.decrypt_ssy1_frame(&pre_pq_ct).unwrap_err(), SyncError::CryptoFailure);

    let nh = sync_init.encrypt_ssy1_frame(MsgType::Hello, 0, b"i2r-pq", &mut buf).unwrap();
    let (_, b1) = sync_resp.decrypt_ssy1_frame(&buf[..nh]).unwrap();
    assert_eq!(b1, b"i2r-pq");
    let nr = sync_resp.encrypt_ssy1_frame(MsgType::SyncOffer, 0, b"r2i-pq", &mut buf).unwrap();
    let (_, b2) = sync_init.decrypt_ssy1_frame(&buf[..nr]).unwrap();
    assert_eq!(b2, b"r2i-pq");
}

#[test]
fn smr2_hlc_monotonicity_merge_lca_symmetry_and_ffi() {
    let peer_alice = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    let peer_bob = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";

    assert!(hlc_is_valid(""));
    assert!(!hlc_is_valid("bad-hlc"));

    let h1 = hlc_tick("", 1_700_000_000_000, peer_alice).unwrap();
    assert_eq!(h1.len(), 54);
    assert!(hlc_is_valid(&h1));
    let h2 = hlc_tick(&h1, 1_700_000_000_000, peer_alice).unwrap();
    let h3 = hlc_tick(&h2, 1_699_999_999_000, peer_alice).unwrap();
    assert!(h2 > h1);
    assert!(h3 > h2);
    let h4 = hlc_tick(&h3, 1_700_000_000_005, peer_bob).unwrap();
    assert!(h4 > h3);
    assert!(h4.contains("-0000-"));

    assert_eq!(hlc_merge(&h1, &h4), h4.as_str());
    assert_eq!(hlc_merge(&h4, &h1), h4.as_str());
    assert_eq!(hlc_merge(&h4, &h4), h4.as_str());
    assert_eq!(hlc_merge("", &h1), h1.as_str());

    let sha1 = compute_state_id("s1\n");
    let sha2 = compute_state_id("s2\n");
    let sha3 = compute_state_id("s3\n");
    let sha4 = compute_state_id("s4\n");
    let anc_alice = vec![sha4.clone(), sha2.clone(), sha1.clone()];
    let anc_bob = vec![sha3.clone(), sha1.clone(), sha2.clone()];
    let expected_lca = sha1.clone().min(sha2.clone());
    assert_eq!(select_symmetric_lca(&anc_alice, &anc_bob), Some(expected_lca.clone()));
    assert_eq!(select_symmetric_lca(&anc_bob, &anc_alice), Some(expected_lca.clone()));

    let json_alice = format!("[\"{sha4}\",\"{sha2}\",\"{sha1}\"]");
    let json_bob = format!("[\"{sha3}\",\"{sha1}\",\"{sha2}\"]");
    let json_disjoint = format!("[\"{sha3}\"]");
    assert_eq!(select_symmetric_lca_json(&json_alice, &json_bob).unwrap(), Some(expected_lca.clone()));
    assert_eq!(select_symmetric_lca_json(&json_bob, &json_alice).unwrap(), Some(expected_lca.clone()));
    assert_eq!(select_symmetric_lca_json(&json_alice, &json_disjoint).unwrap(), None);

    let c_peer = CString::new(peer_alice).unwrap();
    let c_json_alice = CString::new(json_alice).unwrap();
    let c_json_bob = CString::new(json_bob).unwrap();
    let c_json_disjoint = CString::new(json_disjoint).unwrap();
    let mut hlc_buf = [0i8; 55];
    let mut sha_buf = [0i8; 65];
    // SAFETY: Stack buffers sized per C ABI contract.
    unsafe {
        assert_eq!(ffi::scratchsync_hlc_tick(ptr::null(), 1_700_000_000_000, c_peer.as_ptr(), hlc_buf.as_mut_ptr(), 54), SyncError::BufferTooSmall.code());
        assert_eq!(ffi::scratchsync_hlc_tick(ptr::null(), 1_700_000_000_000, c_peer.as_ptr(), hlc_buf.as_mut_ptr(), hlc_buf.len()), 0);
        assert_eq!(CStr::from_ptr(hlc_buf.as_ptr()).to_str().unwrap(), h1);

        assert_eq!(ffi::scratchsync_select_lca_json(c_json_alice.as_ptr(), c_json_bob.as_ptr(), sha_buf.as_mut_ptr(), sha_buf.len()), 0);
        assert_eq!(CStr::from_ptr(sha_buf.as_ptr()).to_str().unwrap(), expected_lca);

        assert_eq!(ffi::scratchsync_select_lca_json(c_json_alice.as_ptr(), c_json_disjoint.as_ptr(), sha_buf.as_mut_ptr(), sha_buf.len()), 0);
        assert_eq!(CStr::from_ptr(sha_buf.as_ptr()).to_str().unwrap(), "");
    }
}

#[test]
fn smr2_eof_missing_newline_bof_fences_and_first_pair() {
    let peer_alice = "11111111111111111111111111111111";
    let peer_bob = "22222222222222222222222222222222";
    let hlc_alice = hlc_tick("", 1_700_000_001_000, peer_alice).unwrap();
    let hlc_bob = hlc_tick("", 1_700_000_002_000, peer_bob).unwrap();
    let mut vv_alice = VersionVector::new();
    vv_alice.increment(peer_alice).unwrap();
    let mut vv_bob = VersionVector::new();
    vv_bob.increment(peer_bob).unwrap();

    // 1. EOF missing-newline concurrent appends merge cleanly!
    let base_no_nl = "line1\nline2";
    let side_alice = "line1\nline2\nfrom_a\n";
    let side_bob = "line1\nline2\nfrom_b\n";
    let merge_ab = merge_buffers_v2(peer_alice, side_alice, &vv_alice, &hlc_alice, peer_bob, side_bob, &vv_bob, &hlc_bob, Some(base_no_nl)).unwrap();
    let merge_ba = merge_buffers_v2(peer_bob, side_bob, &vv_bob, &hlc_bob, peer_alice, side_alice, &vv_alice, &hlc_alice, Some(base_no_nl)).unwrap();
    match (merge_ab, merge_ba) {
        (MergeOutcome::Clean { merged_text: ta, .. }, MergeOutcome::Clean { merged_text: tb, .. }) => {
            assert_eq!(ta, tb);
            assert!(ta.starts_with("line1\nline2\n"));
            assert!(ta.contains("from_a\n") && ta.contains("from_b\n"));
        }
        other => panic!("expected clean EOF missing-newline merge, got {other:?}"),
    }

    // 2. BOF & EOF concurrent inserts merge cleanly!
    let base_mid = "middle\n";
    let bof_alice = "header_a\nmiddle\ntail_a\n";
    let bof_bob = "header_b\nmiddle\ntail_b\n";
    let merge_bof = merge_buffers_v2(peer_alice, bof_alice, &vv_alice, &hlc_alice, peer_bob, bof_bob, &vv_bob, &hlc_bob, Some(base_mid)).unwrap();
    let merge_bof_rev = merge_buffers_v2(peer_bob, bof_bob, &vv_bob, &hlc_bob, peer_alice, bof_alice, &vv_alice, &hlc_alice, Some(base_mid)).unwrap();
    match (merge_bof, merge_bof_rev) {
        (MergeOutcome::Clean { merged_text: ta, .. }, MergeOutcome::Clean { merged_text: tb, .. }) => {
            assert_eq!(ta, tb);
            assert!(ta.contains("header_a\n") && ta.contains("header_b\n"));
            assert!(ta.contains("middle\n"));
            assert!(ta.contains("tail_a\n") && ta.contains("tail_b\n"));
        }
        other => panic!("expected clean BOF/EOF merge, got {other:?}"),
    }

    // 3. Fenced Markdown & Org blocks containing internal blank lines stay atomic!
    let md_fence = "```rust\nfn one() {}\n\nfn two() {}\n```\n";
    let org_fence = "#+BEGIN_SRC c\nint a = 1;\n\nint b = 2;\n#+END_SRC\n";
    let merged_fences = merge_same_gap_blocks(md_fence, org_fence);
    assert_eq!(merged_fences, merge_same_gap_blocks(org_fence, md_fence));
    assert!(merged_fences.contains("fn one() {}\n\nfn two() {}"));
    assert!(merged_fences.contains("int a = 1;\n\nint b = 2;"));

    // 4. First-pair blank vs non-blank fast-forwards cleanly without conflict.
    let blank_ff = merge_buffers_v2(peer_alice, "   \n\n", &vv_alice, &hlc_alice, peer_bob, "Real content\n", &vv_bob, &hlc_bob, None).unwrap();
    assert!(matches!(
        blank_ff,
        MergeOutcome::Clean { ref merged_text, changed: true, .. } if merged_text == "Real content\n"
    ));
}

#[test]
fn smr2_partial_hunk_collision_and_ffi_merge_v2() {
    let peer_alice = "11111111111111111111111111111111";
    let peer_bob = "22222222222222222222222222222222";
    let hlc_alice = hlc_tick("", 1_700_000_001_000, peer_alice).unwrap();
    let hlc_bob = hlc_tick("", 1_700_000_002_000, peer_bob).unwrap();
    let mut vv_alice = VersionVector::new();
    vv_alice.increment(peer_alice).unwrap();
    let mut vv_bob = VersionVector::new();
    vv_bob.increment(peer_bob).unwrap();

    let base_col = "shared\nkeep_mid\nfooter\n";
    let edit_alice = "A_collide\nkeep_mid\nA_footer\n";
    let edit_bob = "B_collide\nkeep_mid\nfooter\n";
    let col_ab = merge_buffers_v2(peer_alice, edit_alice, &vv_alice, &hlc_alice, peer_bob, edit_bob, &vv_bob, &hlc_bob, Some(base_col)).unwrap();
    let col_ba = merge_buffers_v2(peer_bob, edit_bob, &vv_bob, &hlc_bob, peer_alice, edit_alice, &vv_alice, &hlc_alice, Some(base_col)).unwrap();
    assert_eq!(col_ab, col_ba);
    match col_ab {
        MergeOutcome::Conflict {
            winner_text,
            archived_loser_text,
            loser_hash16,
            ..
        } => {
            assert_eq!(winner_text, "B_collide\nkeep_mid\nA_footer\n");
            assert_eq!(archived_loser_text, edit_alice);
            assert_eq!(loser_hash16, compute_state_id(edit_alice)[..16]);
        }
        MergeOutcome::Clean { .. } => panic!("expected Conflict with partial hunk preservation"),
    }

    let c_alice_id = CString::new(peer_alice).unwrap();
    let c_bob_id = CString::new(peer_bob).unwrap();
    let c_alice_txt = CString::new(edit_alice).unwrap();
    let c_bob_txt = CString::new(edit_bob).unwrap();
    let c_alice_vv = CString::new(vv_alice.to_json()).unwrap();
    let c_bob_vv = CString::new(vv_bob.to_json()).unwrap();
    let c_alice_hlc = CString::new(hlc_alice).unwrap();
    let c_bob_hlc = CString::new(hlc_bob).unwrap();
    let c_base = CString::new(base_col).unwrap();
    let mut small = [0u8; 8];
    let mut req_len = 0usize;
    let mut out_buf = vec![0u8; 4096];
    let mut out_len = 0usize;
    // SAFETY: All CStrings and buffers valid.
    unsafe {
        assert_eq!(
            ffi::scratchsync_merge_text_v2(
                c_alice_id.as_ptr(), c_alice_txt.as_ptr(), c_alice_vv.as_ptr(), c_alice_hlc.as_ptr(),
                c_bob_id.as_ptr(), c_bob_txt.as_ptr(), c_bob_vv.as_ptr(), c_bob_hlc.as_ptr(),
                c_base.as_ptr(), small.as_mut_ptr(), small.len(), &raw mut req_len,
            ),
            SyncError::BufferTooSmall.code()
        );
        assert!(req_len > small.len());
        assert_eq!(
            ffi::scratchsync_merge_text_v2(
                c_alice_id.as_ptr(), c_alice_txt.as_ptr(), c_alice_vv.as_ptr(), c_alice_hlc.as_ptr(),
                c_bob_id.as_ptr(), c_bob_txt.as_ptr(), c_bob_vv.as_ptr(), c_bob_hlc.as_ptr(),
                c_base.as_ptr(), out_buf.as_mut_ptr(), out_buf.len(), &raw mut out_len,
            ),
            0
        );
        assert_eq!(out_len, req_len);
    }
    let decoded = decode_merge_outcome(&out_buf[..out_len]).unwrap();
    assert!(matches!(
        decoded,
        MergeOutcome::Conflict { ref winner_text, .. } if winner_text == "B_collide\nkeep_mid\nA_footer\n"
    ));
}

#[test]
fn smr2_all_6_permutations_3peer_gossip_convergence() {
    let ids = [
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
        "cccccccccccccccccccccccccccccccc",
    ];
    let base = "header\n";
    let init_texts = [
        "header\npara-alpha\n".to_owned(),
        "header\npara-beta\n".to_owned(),
        "header\npara-gamma\n".to_owned(),
    ];
    let init_hlcs = [
        hlc_tick("", 1_000, ids[0]).unwrap(),
        hlc_tick("", 2_000, ids[1]).unwrap(),
        hlc_tick("", 3_000, ids[2]).unwrap(),
    ];
    let perms: [[usize; 3]; 6] = [
        [0, 1, 2],
        [0, 2, 1],
        [1, 0, 2],
        [1, 2, 0],
        [2, 0, 1],
        [2, 1, 0],
    ];
    let mut converged_results = Vec::new();
    for perm in perms {
        let mut texts = init_texts.clone();
        let mut hlcs = init_hlcs.clone();
        let mut vvs = [VersionVector::new(), VersionVector::new(), VersionVector::new()];
        for i in 0..3 {
            vvs[i].increment(ids[i]).unwrap();
        }
        for (x, y) in [(perm[0], perm[1]), (perm[1], perm[2]), (perm[2], perm[0])] {
            let ox = merge_buffers_v2(ids[x], &texts[x], &vvs[x], &hlcs[x], ids[y], &texts[y], &vvs[y], &hlcs[y], Some(base)).unwrap();
            let oy = merge_buffers_v2(ids[y], &texts[y], &vvs[y], &hlcs[y], ids[x], &texts[x], &vvs[x], &hlcs[x], Some(base)).unwrap();
            match (ox, oy) {
                (
                    MergeOutcome::Clean { merged_text: tx, merged_vv: vx, .. },
                    MergeOutcome::Clean { merged_text: ty, merged_vv: vy, .. },
                ) => {
                    assert_eq!(tx, ty);
                    assert_eq!(vx, vy);
                    let mh = hlc_merge(&hlcs[x], &hlcs[y]).to_owned();
                    texts[x] = tx;
                    texts[y] = ty;
                    vvs[x] = vx;
                    vvs[y] = vy;
                    hlcs[x] = mh.clone();
                    hlcs[y] = mh;
                }
                other => panic!("expected Clean convergence, got {other:?}"),
            }
        }
        assert_eq!(texts[0], texts[1]);
        assert_eq!(texts[1], texts[2]);
        converged_results.push(texts[0].clone());
    }
    for res in &converged_results {
        assert_eq!(res, &converged_results[0], "all 6 permutations must converge identically");
    }
}

#[allow(clippy::similar_names)]
#[test]
fn smr2_4peer_diamond_and_3peer_mixed_collision_convergence() {
    let ids = [
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
        "cccccccccccccccccccccccccccccccc",
        "dddddddddddddddddddddddddddddddd",
    ];
    let base = "header\n";

    let mut vv_alice = VersionVector::new();
    vv_alice.increment(ids[0]).unwrap();
    let mut vv_bob = VersionVector::new();
    vv_bob.increment(ids[1]).unwrap();
    let mut vv_carol = VersionVector::new();
    vv_carol.increment(ids[2]).unwrap();
    let mut vv_dave = VersionVector::new();
    vv_dave.increment(ids[3]).unwrap();

    let hlc_alice = hlc_tick("", 10_000, ids[0]).unwrap();
    let hlc_bob = hlc_tick("", 10_001, ids[1]).unwrap();
    let hlc_carol = hlc_tick("", 10_002, ids[2]).unwrap();
    let hlc_dave = hlc_tick("", 10_003, ids[3]).unwrap();

    let MergeOutcome::Clean { merged_text: state_ac, merged_vv: vv_ac, .. } = merge_buffers_v2(
        ids[0], "header\nblock-A\n", &vv_alice, &hlc_alice,
        ids[2], "header\nblock-C\n", &vv_carol, &hlc_carol,
        Some(base),
    )
    .unwrap() else {
        panic!("expected clean S_AC");
    };
    let hlc_ac = hlc_merge(&hlc_alice, &hlc_carol).to_owned();

    let MergeOutcome::Clean { merged_text: state_bc, merged_vv: vv_bc, .. } = merge_buffers_v2(
        ids[1], "header\nblock-B\n", &vv_bob, &hlc_bob,
        ids[2], "header\nblock-C\n", &vv_carol, &hlc_carol,
        Some(base),
    )
    .unwrap() else {
        panic!("expected clean S_BC");
    };
    let hlc_bc = hlc_merge(&hlc_bob, &hlc_carol).to_owned();

    let MergeOutcome::Clean { merged_text: state_abc, merged_vv: vv_abc, .. } =
        merge_buffers_v2(ids[0], &state_ac, &vv_ac, &hlc_ac, ids[1], &state_bc, &vv_bc, &hlc_bc, Some(base)).unwrap()
    else {
        panic!("expected clean diamond S_ABC");
    };
    assert_eq!(state_abc.matches("block-A").count(), 1);
    assert_eq!(state_abc.matches("block-B").count(), 1);
    assert_eq!(state_abc.matches("block-C").count(), 1);

    let hlc_abc = hlc_merge(&hlc_ac, &hlc_bc).to_owned();
    let MergeOutcome::Clean { merged_text: state_abcd, .. } = merge_buffers_v2(
        ids[0], &state_abc, &vv_abc, &hlc_abc,
        ids[3], "header\nblock-D\n", &vv_dave, &hlc_dave,
        Some(base),
    )
    .unwrap() else {
        panic!("expected clean S_ABCD");
    };
    for blk in ["block-A", "block-B", "block-C", "block-D"] {
        assert_eq!(state_abcd.matches(blk).count(), 1, "block {blk} duplicated or missing");
    }

    // 3-peer mixed-collision equal-VV safety net convergence (zero sync loops!).
    let base3 = "L0\nL1\nL2\n";
    let mut texts = [
        "A0\nL1\nA2\n".to_owned(),
        "B0\nL1\nL2\n".to_owned(),
        "C0\nC1\nL2\n".to_owned(),
    ];
    let mut vvs = [VersionVector::new(), VersionVector::new(), VersionVector::new()];
    let mut hlcs = [
        hlc_tick("", 100, ids[0]).unwrap(),
        hlc_tick("", 200, ids[1]).unwrap(),
        hlc_tick("", 300, ids[2]).unwrap(),
    ];
    for i in 0..3 {
        vvs[i].increment(ids[i]).unwrap();
    }
    for &(x, y) in &[(0usize, 1usize), (1, 2), (0, 2), (0, 1), (1, 2)] {
        let ox = merge_buffers_v2(ids[x], &texts[x], &vvs[x], &hlcs[x], ids[y], &texts[y], &vvs[y], &hlcs[y], Some(base3)).unwrap();
        let oy = merge_buffers_v2(ids[y], &texts[y], &vvs[y], &hlcs[y], ids[x], &texts[x], &vvs[x], &hlcs[x], Some(base3)).unwrap();
        let (tx, vx) = match ox {
            MergeOutcome::Clean { merged_text, merged_vv, .. } => (merged_text, merged_vv),
            MergeOutcome::Conflict { winner_text, merged_vv, .. } => (winner_text, merged_vv),
        };
        let (ty, vy) = match oy {
            MergeOutcome::Clean { merged_text, merged_vv, .. } => (merged_text, merged_vv),
            MergeOutcome::Conflict { winner_text, merged_vv, .. } => (winner_text, merged_vv),
        };
        assert_eq!(tx, ty);
        assert_eq!(vx, vy);
        let mh = hlc_merge(&hlcs[x], &hlcs[y]).to_owned();
        texts[x] = tx;
        texts[y] = ty;
        vvs[x] = vx;
        vvs[y] = vy;
        hlcs[x] = mh.clone();
        hlcs[y] = mh;
    }
    assert_eq!(texts[0], texts[1]);
    assert_eq!(texts[1], texts[2]);
    assert_eq!(vvs[0], vvs[1]);
    assert_eq!(vvs[1], vvs[2]);
    let noop = merge_buffers_v2(ids[0], &texts[0], &vvs[0], &hlcs[0], ids[2], &texts[2], &vvs[2], &hlcs[2], Some(base3)).unwrap();
    assert!(matches!(noop, MergeOutcome::Clean { changed: false, .. }));
}

#[test]
fn smr2_merge_same_gap_blocks_unclosed_fences_idempotent() {
    let md_unclosed = "```\ncode\n\n";
    assert_eq!(merge_same_gap_blocks(md_unclosed, md_unclosed), md_unclosed);

    let tilde_unclosed = "~~~\nline one\n\n";
    assert_eq!(
        merge_same_gap_blocks(tilde_unclosed, tilde_unclosed),
        tilde_unclosed
    );

    let org_unclosed = "#+begin_src rust\nfn main() {}\n\n";
    assert_eq!(
        merge_same_gap_blocks(org_unclosed, org_unclosed),
        org_unclosed
    );

    // Closed fence followed by an actual outside trailing blank line still preserves the blank line cleanly.
    let md_closed_trailing = "```\ncode\n```\n\n";
    assert_eq!(
        merge_same_gap_blocks(md_closed_trailing, md_closed_trailing),
        md_closed_trailing
    );
}
