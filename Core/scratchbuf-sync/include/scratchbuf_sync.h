/* SPDX-License-Identifier: LicenseRef-MITNC-1.0 */
/* Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf-sync */

#ifndef SCRATCHBUF_SYNC_H
#define SCRATCHBUF_SYNC_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/** ScratchSync v1 protocol limits. */
#define SCRATCHSYNC_KEY_LEN                 32u
#define SCRATCHSYNC_PEER_ID_HEX_BUF_LEN     33u
#define SCRATCHSYNC_XXPSK3_MSG1_LEN         48u
#define SCRATCHSYNC_IKPSK2_MSG1_LEN         96u
#define SCRATCHSYNC_SSY1_HEADER_LEN         20u
#define SCRATCHSYNC_MAX_HANDSHAKE_BYTES     2048u
#define SCRATCHSYNC_MIN_TRANSPORT_BYTES     17u
#define SCRATCHSYNC_MAX_TRANSPORT_BYTES     65535u
#define SCRATCHSYNC_MAX_BUFFER_BYTES        1048576u
#define SCRATCHSYNC_MAX_ATTACHMENT_BYTES    26214400u
#define SCRATCHSYNC_MAX_ATTACHMENTS_SESSION 64u
#define SCRATCHSYNC_MAX_ATTACHMENT_QUOTA    268435456u
#define SCRATCHSYNC_MAX_PEERS               16u
#define SCRATCHSYNC_REKEY_BYTES             16777216u
#define SCRATCHSYNC_REKEY_FRAMES            4096u
#define SCRATCHSYNC_MAX_SESSION_BYTES       67108864u

/** Inner SSY1 message type codes. */
#define SCRATCHSYNC_MSG_PAIR_NONCE          0x01u
#define SCRATCHSYNC_MSG_PAIR_CONFIRM        0x02u
#define SCRATCHSYNC_MSG_HELLO               0x10u
#define SCRATCHSYNC_MSG_SYNC_OFFER          0x11u
#define SCRATCHSYNC_MSG_SYNC_REQUEST        0x12u
#define SCRATCHSYNC_MSG_SYNC_BUFFER         0x13u
#define SCRATCHSYNC_MSG_WANT_ATTACH         0x14u
#define SCRATCHSYNC_MSG_ATTACH_CHUNK        0x15u
#define SCRATCHSYNC_MSG_ATTACH_DONE         0x16u
#define SCRATCHSYNC_MSG_SYNC_ACK            0x17u
#define SCRATCHSYNC_MSG_REKEY               0x20u
#define SCRATCHSYNC_MSG_BYE                 0x21u

/** Status codes (0 = OK, negative = SyncError). */
#define SCRATCHSYNC_OK                       0
#define SCRATCHSYNC_ERR_INVALID_ARGUMENT    -1
#define SCRATCHSYNC_ERR_INVALID_LENGTH      -2
#define SCRATCHSYNC_ERR_INVALID_UTF8        -3
#define SCRATCHSYNC_ERR_WEAK_KEY            -4
#define SCRATCHSYNC_ERR_RNG_FAILURE         -5
#define SCRATCHSYNC_ERR_CRYPTO_FAILURE      -6
#define SCRATCHSYNC_ERR_HANDSHAKE_EXPIRED   -7
#define SCRATCHSYNC_ERR_TOO_MANY_ATTEMPTS   -8
#define SCRATCHSYNC_ERR_INVALID_STATE       -9
#define SCRATCHSYNC_ERR_WIRE_FORMAT        -10
#define SCRATCHSYNC_ERR_SEQUENCE_VIOLATION -11
#define SCRATCHSYNC_ERR_LIMIT_EXCEEDED     -12
#define SCRATCHSYNC_ERR_REKEY_REQUIRED     -13
#define SCRATCHSYNC_ERR_INVALID_URI        -14
#define SCRATCHSYNC_ERR_QR_ERROR           -15
#define SCRATCHSYNC_ERR_BUFFER_TOO_SMALL   -16

/**
 * Packed big-endian binary merge result ("SMR1") returned by `scratchsync_merge_text`:
 *   [0..4]   magic = "SMR1"
 *   [4]      outcome: 0 = Clean, 1 = Conflict
 *   [5]      changed: 0 = unchanged, 1 = changed
 *   [6..8]   reserved = 0
 *   [8..12]  u32_be winner_text_len
 *   [12..16] u32_be merged_vv_json_len
 *   [16..20] u32_be archived_loser_text_len (0 if Clean)
 *   [20..24] u32_be loser_hash16_len (16 if Conflict, 0 if Clean)
 *   [24..]   winner_text | merged_vv_json | archived_loser_text | loser_hash16
 */
#define SCRATCHSYNC_MERGE_RESULT_HEADER_LEN 24u
#define SCRATCHSYNC_MERGE_OUTCOME_CLEAN     0u
#define SCRATCHSYNC_MERGE_OUTCOME_CONFLICT  1u

/** Opaque QR pairing session handle (`Noise_XXpsk3_25519_ChaChaPoly_BLAKE2s`). */
typedef struct ScratchPairHandle ScratchPairHandle;

/** Opaque paired-peer sync session handle (`Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s`). */
typedef struct ScratchSyncHandle ScratchSyncHandle;

/* =========================== Crypto & Utilities =========================== */

int32_t scratchsync_generate_keypair(uint8_t *out_priv_32, uint8_t *out_pub_32);
int32_t scratchsync_random_bytes_32(uint8_t *out_32);
int32_t scratchsync_peer_id(const uint8_t *pub_32, char *out_hex_33);
int32_t scratchsync_sha256(const uint8_t *data, size_t len, uint8_t *out_32);

/** Returns 1 if allowed LAN/ULA/Link-Local/CGNAT IP, 0 if rejected, <0 on invalid arg. */
int32_t scratchsync_is_allowed_mdns_ip(const char *ip_cstr);

/** Returns 1 if matches `^[a-f0-9]{64}(\.[a-z0-9]{1,8})?$`, 0 if invalid, <0 on NULL. */
int32_t scratchsync_validate_attachment_name(const char *name_cstr);

/** Simultaneous-dial tie-breaker: returns 1 iff `local_id > remote_id`, 0 otherwise, <0 on NULL. */
int32_t scratchsync_should_keep_outbound(const char *local_id, const char *remote_id);

/** Free any heap buffer returned by `scratchsync_*` or `scratchpair_*`. Safe with NULL/0. */
void scratchsync_free_bytes(uint8_t *ptr, size_t len);

/* =========================== Pairing URI & QR =========================== */

uint8_t *scratchsync_build_pairing_uri(
    const uint8_t *pk_32,
    const uint8_t *psk_32,
    const char *device_name,
    const char *endpoints_csv,
    const char *ble_hint_or_null,
    uint64_t expires_unix,
    size_t *out_len
);

int32_t scratchsync_parse_pairing_uri(
    const uint8_t *uri_ptr,
    size_t uri_len,
    uint8_t *out_pk_32,
    uint8_t *out_psk_32,
    uint64_t *out_expires_unix,
    uint8_t **out_meta_json,
    size_t *out_meta_json_len
);

uint8_t *scratchsync_render_qr_svg(
    const uint8_t *uri_ptr,
    size_t uri_len,
    size_t *out_len
);

uint8_t *scratchsync_render_qr_utf8(
    const uint8_t *uri_ptr,
    size_t uri_len,
    uint8_t ansi_bool,
    size_t *out_len
);

uint8_t *scratchsync_render_qr_ascii(
    const uint8_t *uri_ptr,
    size_t uri_len,
    size_t *out_len
);

uint8_t *scratchsync_qr_matrix(
    const uint8_t *uri_ptr,
    size_t uri_len,
    uint32_t *out_size,
    size_t *out_len
);

/* =========================== ScratchPairHandle =========================== */

ScratchPairHandle *scratchpair_new_initiator(
    const uint8_t *local_priv_32,
    const uint8_t *local_pub_32,
    const uint8_t *expected_remote_pub_32,
    const uint8_t *qr_psk_32
);

ScratchPairHandle *scratchpair_new_responder(
    const uint8_t *local_priv_32,
    const uint8_t *local_pub_32,
    const uint8_t *qr_psk_32
);

int32_t scratchpair_write_handshake(
    ScratchPairHandle *handle,
    uint8_t *out_buf,
    size_t out_cap,
    size_t *out_len
);

int32_t scratchpair_read_handshake(
    ScratchPairHandle *handle,
    const uint8_t *msg_ptr,
    size_t msg_len
);

int32_t scratchpair_is_handshake_done(const ScratchPairHandle *handle);

int32_t scratchpair_sas_words(
    const ScratchPairHandle *handle,
    uint8_t **out_utf8,
    size_t *out_len
);

int32_t scratchpair_encrypt_frame(
    ScratchPairHandle *handle,
    uint8_t msg_type,
    uint16_t flags,
    const uint8_t *payload_ptr,
    size_t payload_len,
    uint8_t *out_buf,
    size_t out_cap,
    size_t *out_len
);

int32_t scratchpair_decrypt_frame(
    ScratchPairHandle *handle,
    const uint8_t *cipher_ptr,
    size_t cipher_len,
    uint8_t *out_msg_type,
    uint16_t *out_flags,
    uint8_t *out_payload,
    size_t out_cap,
    size_t *out_payload_len
);

int32_t scratchpair_finalize_credentials(
    ScratchPairHandle *handle,
    char *out_peer_id_33,
    uint8_t *out_remote_pk_32,
    uint8_t *out_session_psk_32,
    uint8_t **out_sas_utf8,
    size_t *out_sas_len
);

void scratchpair_free(ScratchPairHandle *handle);

/* =========================== ScratchSyncHandle =========================== */

ScratchSyncHandle *scratchsync_new_initiator(
    const uint8_t *local_priv_32,
    const uint8_t *local_pub_32,
    const uint8_t *remote_pub_32,
    const uint8_t *session_psk_32
);

ScratchSyncHandle *scratchsync_new_responder(
    const uint8_t *local_priv_32,
    const uint8_t *local_pub_32
);

int32_t scratchsync_initiator_write_msg1(
    ScratchSyncHandle *handle,
    uint8_t *out_buf,
    size_t out_cap,
    size_t *out_len
);

int32_t scratchsync_read_msg1_extract_peer_pk(
    ScratchSyncHandle *handle,
    const uint8_t *msg1_ptr,
    size_t msg1_len,
    uint8_t *out_peer_pk_32
);

int32_t scratchsync_responder_accept_with_psk(
    ScratchSyncHandle *handle,
    const uint8_t *peer_psk_32,
    uint8_t *out_msg2_buf,
    size_t out_cap,
    size_t *out_len
);

int32_t scratchsync_initiator_read_msg2(
    ScratchSyncHandle *handle,
    const uint8_t *msg2_ptr,
    size_t msg2_len
);

int32_t scratchsync_encrypt_ssy1_frame(
    ScratchSyncHandle *handle,
    uint8_t msg_type,
    uint16_t flags,
    const uint8_t *payload_ptr,
    size_t payload_len,
    uint8_t *out_buf,
    size_t out_cap,
    size_t *out_len
);

int32_t scratchsync_decrypt_ssy1_frame(
    ScratchSyncHandle *handle,
    const uint8_t *cipher_ptr,
    size_t cipher_len,
    uint8_t *out_msg_type,
    uint16_t *out_flags,
    uint64_t *out_seq,
    uint8_t *out_payload,
    size_t out_cap,
    size_t *out_payload_len
);

int32_t scratchsync_needs_rekey(const ScratchSyncHandle *handle);
int32_t scratchsync_rekey_outgoing(ScratchSyncHandle *handle);
int32_t scratchsync_rekey_incoming(ScratchSyncHandle *handle);
void scratchsync_free(ScratchSyncHandle *handle);

/* =========================== Deterministic Merge =========================== */

uint8_t *scratchsync_merge_text(
    const char *local_peer_id,
    const uint8_t *local_text_ptr,
    size_t local_text_len,
    const uint8_t *local_vv_json_ptr,
    size_t local_vv_json_len,
    const char *remote_peer_id,
    const uint8_t *remote_text_ptr,
    size_t remote_text_len,
    const uint8_t *remote_vv_json_ptr,
    size_t remote_vv_json_len,
    const uint8_t *base_text_ptr_or_null,
    size_t base_text_len,
    size_t *out_result_len
);

#ifdef __cplusplus
}
#endif

#endif /* SCRATCHBUF_SYNC_H */
