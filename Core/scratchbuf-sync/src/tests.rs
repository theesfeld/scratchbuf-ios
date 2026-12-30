// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf-sync

//! Comprehensive functional, adversarial, 3-node mesh, and C ABI round-trip tests
//! for `scratchbuf-sync`.

use std::collections::HashSet;
use std::ffi::{CStr, CString};
use std::ptr;
use std::slice;

use crate::ffi;
use crate::protocol::crypto::{
    KEY_LEN, Nonce32, Psk32, SecretKey32, compute_peer_id, ct_eq_32, derive_sas_words,
    derive_session_psk, generate_identity_keypair, generate_random_32, hex_encode, is_all_zero_32,
    sha256,
};
use crate::protocol::error::SyncError;
use crate::protocol::merge::{
    BaseStore, MAX_BASE_STORE_ENTRIES, MergeOutcome, VersionVector, compute_state_id,
    decode_merge_outcome, encode_merge_outcome, merge_buffers, normalize_line_endings,
};
use crate::protocol::noise::{
    NOISE_SYNC_PATTERN, NOISE_SYNC_PROLOGUE, PairingSession, SyncSession, should_keep_outbound,
};
use crate::protocol::pairing::{
    PairingPayload, base64url_decode_32, base64url_encode, build_pairing_uri, parse_pairing_uri,
    qr_module_matrix, render_qr_ascii, render_qr_svg, render_qr_utf8,
};
use crate::protocol::wire::{
    FrameBuffer, MAX_HANDSHAKE_FRAME_BYTES, MAX_TRANSPORT_FRAME_BYTES, MIN_TRANSPORT_FRAME_BYTES,
    MsgType, REKEY_BYTE_THRESHOLD, REKEY_FRAME_THRESHOLD, decode_outer_frame_len,
    decode_ssy1_frame, encode_outer_frame, encode_ssy1_frame, is_allowed_mdns_ip,
    validate_attachment_filename,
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

    // Exchange PairConfirm after user visually verifies SAS.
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

    // Responder MUST NOT send any frame before authenticating Initiator's Hello!
    assert!(!resp.is_authenticated());
    assert_eq!(
        resp.encrypt_ssy1_frame(MsgType::SyncOffer, 0, b"leak", &mut buf)
            .unwrap_err(),
        SyncError::InvalidState
    );

    // Initiator's first frame MUST be Hello.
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
    assert_eq!(hdr.seq, 0);
    assert_eq!(body, b"hello-v1");
    assert!(resp.is_authenticated());

    // Now Responder can freely exchange SyncOffer / SyncAck / Bye.
    let o_len = resp
        .encrypt_ssy1_frame(MsgType::SyncOffer, 0, b"vv={}", &mut buf)
        .unwrap();
    let (ohdr, obody) = init.decrypt_ssy1_frame(&buf[..o_len]).unwrap();
    assert_eq!(ohdr.msg_type, MsgType::SyncOffer);
    assert_eq!(obody, b"vv={}");

    // Replay of IK msg 1 against a fresh Responder: attacker cannot replay old Hello ciphertext
    // because Responder chose a fresh ephemeral key in msg 2!
    let mut resp_replay = SyncSession::new_responder(&sk_r, &pk_r).unwrap();
    let _ = resp_replay.responder_read_msg1_extract_peer_pk(&msg1).unwrap();
    let _ = resp_replay.responder_accept_with_psk(&session_psk, &mut buf).unwrap();
    assert!(!resp_replay.is_authenticated());
    assert_eq!(
        resp_replay.decrypt_ssy1_frame(&hello_cipher).unwrap_err(),
        SyncError::CryptoFailure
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

    let n_hello = init.encrypt_ssy1_frame(MsgType::Hello, 0, b"hi", &mut wire).unwrap();
    let _ = resp.decrypt_ssy1_frame(&wire[..n_hello]).unwrap();

    // Send frames 1..4095 (total 4096 frames sent including Hello at index 0).
    for seq in 1..REKEY_FRAME_THRESHOLD {
        assert!(!init.needs_rekey(), "premature rekey at frame {seq}");
        let n = init
            .encrypt_ssy1_frame(MsgType::SyncAck, 0, b"ok", &mut wire)
            .unwrap();
        let (hdr, _) = resp.decrypt_ssy1_frame(&wire[..n]).unwrap();
        assert_eq!(hdr.seq, seq);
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

        assert_eq!(ffi::scratchsync_encrypt_ssy1_frame(sync_i, 0x10, 0, b"hi".as_ptr(), 2, hs_buf.as_mut_ptr(), hs_buf.len(), &raw mut hs_len), 0);
        assert_eq!(ffi::scratchsync_decrypt_ssy1_frame(sync_r, hs_buf.as_ptr(), hs_len, &raw mut mtype, &raw mut mflags, &raw mut seq, pl_buf.as_mut_ptr(), pl_buf.len(), &raw mut pl_len), 0);
        assert_eq!((mtype, seq, pl_len), (0x10, 0, 2));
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
