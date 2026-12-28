//! Protocol v3 (`baocode/v3`) 6-byte framed codec using Zstd + pre-trained
//! dictionary `dict_v1` (see `docs/protocol-v3.md` Section 2 & Section 3).
//!
//! Wire layout:
//! ```text
//! [body_len: u32 BE][flags: u8][dict_id: u8][body bytes...]
//! ```
//!
//! `flags` bits:
//! - `0..1` (`0x03`): `CODEC` (`00` = RAW, `01` = ZSTD, `10` = ZSTD_DICT, `11` = reserved/rejected)
//! - `2`    (`0x04`): `RAW_PAYLOAD` (skips compression; raw binary payload)
//! - `3`    (`0x08`): `IDEMPOTENT` (advisory client hint only; hosts MUST NOT trust for 0-RTT admission)
//! - `4`    (`0x10`): `END_OF_STREAM`
//! - `5`    (`0x20`): `MICRO_CONTROL` (9-byte body: `[u8 msg_type][u64 BE monotonic_us]`, 15B wire)
//! - `6..7` (`0xC0`): `RESERVED` (must be 0)

use std::{
    io::{Cursor, Read},
    sync::{
        LazyLock,
        atomic::{AtomicU64, Ordering},
    },
};

use sha2::{Digest, Sha256};
use zstd::{
    bulk::Compressor,
    dict::{DecoderDictionary, EncoderDictionary},
};

/// 6-byte frame header length (`u32 BE body_len + u8 flags + u8 dict_id`).
pub const HEADER: usize = 6;

/// Protocol ceiling for framed v3 payloads (32 MiB).
pub const MAX_MESSAGE: usize = 32 << 20;

/// Strict control-stream frame limit (4 KiB, per `docs/protocol-v3.md` Section 2.2).
#[allow(dead_code)]
pub const CONTROL_MAX_MESSAGE: usize = 4096;

/// Offload compression/decompression to Tokio's blocking pool above 32 KiB.
pub const BLOCKING_THRESHOLD: usize = 32 * 1024;

/// Do not attempt compression below 256 bytes.
pub const COMPRESS_FROM: usize = 256;

/// Prefer pre-trained dictionary `dict_v1` up to 16 KiB; stateless Zstd above.
pub const DICT_SIZE_MAX: usize = 16 * 1024;

/// Keep compressed output only if it saves at least 16 bytes.
const MIN_SAVINGS: usize = 16;

/// Balanced fast Zstd level (spec allows 1–3).
pub const ZSTD_LEVEL: i32 = 3;

/// Codec bit values (`flags & FLAG_CODEC_MASK`).
pub const FLAG_CODEC_MASK: u8 = 0x03;
pub const CODEC_RAW: u8 = 0x00;
pub const CODEC_ZSTD: u8 = 0x01;
pub const CODEC_ZSTD_DICT: u8 = 0x02;
pub const CODEC_RESERVED: u8 = 0x03;

/// Additional v3 frame header flag bits.
pub const FLAG_RAW_PAYLOAD: u8 = 0x04;
#[allow(dead_code)]
pub const FLAG_IDEMPOTENT: u8 = 0x08;
#[allow(dead_code)]
pub const FLAG_END_OF_STREAM: u8 = 0x10;
pub const FLAG_MICRO_CONTROL: u8 = 0x20;
pub const FLAG_RESERVED_MASK: u8 = 0xC0;

/// Well-known dictionary identifiers.
pub const DICT_ID_NONE: u8 = 0;
pub const DICT_ID_V1: u8 = 1;

/// Micro control PING/PONG body layout (9 bytes body, 15 bytes total on wire).
pub const MICRO_CONTROL_BODY_LEN: usize = 9;
pub const MICRO_PING: u8 = 0x01;
pub const MICRO_PONG: u8 = 0x02;

/// Embedded 32 KiB synthetic-trained `dict_v1` dictionary.
static DICT_V1_BYTES: &[u8] = include_bytes!("../assets/dict_v1.zstd");

/// Expected lowercase hex SHA-256 of `assets/dict_v1.zstd`.
/// Updated whenever `train_dict_v1` regenerates the dictionary.
pub const DICT_V1_SHA256: &str = "fea8b39024ff1932701d2dc55d9999b556d157d1749d0ffb54f7276dc9a1db9a";

/// Prepared encoder dictionary cached once per process (zero per-frame re-parse).
static ENCODER_DICT_V1: LazyLock<EncoderDictionary<'static>> =
    LazyLock::new(|| EncoderDictionary::copy(DICT_V1_BYTES, ZSTD_LEVEL));

/// Prepared decoder dictionary cached once per process (zero per-frame re-parse).
static DECODER_DICT_V1: LazyLock<DecoderDictionary<'static>> =
    LazyLock::new(|| DecoderDictionary::copy(DICT_V1_BYTES));

static V3_ENCODE_RAW_BYTES: AtomicU64 = AtomicU64::new(0);
static V3_ENCODE_WIRE_BYTES: AtomicU64 = AtomicU64::new(0);
static V3_ENCODE_FRAMES: AtomicU64 = AtomicU64::new(0);
static V3_ENCODE_COMPRESSED_FRAMES: AtomicU64 = AtomicU64::new(0);
static V3_ENCODE_DICT_FRAMES: AtomicU64 = AtomicU64::new(0);
static V3_ENCODE_RAW_PASSTHROUGH_BYTES: AtomicU64 = AtomicU64::new(0);
static V3_ENCODE_RAW_PASSTHROUGH_FRAMES: AtomicU64 = AtomicU64::new(0);
static V3_DECODE_WIRE_BYTES: AtomicU64 = AtomicU64::new(0);
static V3_DECODE_RAW_BYTES: AtomicU64 = AtomicU64::new(0);
static V3_DECODE_FRAMES: AtomicU64 = AtomicU64::new(0);

/// Cumulative v3 codec statistics rolled into `frame::FrameStatsSnapshot`.
#[derive(Debug, Clone, Copy)]
pub struct V3FrameStats {
    pub encode_raw_bytes: u64,
    pub encode_wire_bytes: u64,
    pub encode_frames: u64,
    pub encode_compressed_frames: u64,
    pub encode_dict_frames: u64,
    pub encode_raw_passthrough_bytes: u64,
    pub encode_raw_passthrough_frames: u64,
    pub decode_wire_bytes: u64,
    pub decode_raw_bytes: u64,
    pub decode_frames: u64,
    pub compression_ratio: f64,
    pub dict_id: u8,
    pub dict_sha256: &'static str,
}

pub fn stats() -> V3FrameStats {
    let encode_raw_bytes = V3_ENCODE_RAW_BYTES.load(Ordering::Relaxed);
    let encode_wire_bytes = V3_ENCODE_WIRE_BYTES.load(Ordering::Relaxed);
    let compression_ratio = if encode_raw_bytes == 0 {
        1.0
    } else {
        encode_wire_bytes as f64 / encode_raw_bytes as f64
    };
    V3FrameStats {
        encode_raw_bytes,
        encode_wire_bytes,
        encode_frames: V3_ENCODE_FRAMES.load(Ordering::Relaxed),
        encode_compressed_frames: V3_ENCODE_COMPRESSED_FRAMES.load(Ordering::Relaxed),
        encode_dict_frames: V3_ENCODE_DICT_FRAMES.load(Ordering::Relaxed),
        encode_raw_passthrough_bytes: V3_ENCODE_RAW_PASSTHROUGH_BYTES.load(Ordering::Relaxed),
        encode_raw_passthrough_frames: V3_ENCODE_RAW_PASSTHROUGH_FRAMES.load(Ordering::Relaxed),
        decode_wire_bytes: V3_DECODE_WIRE_BYTES.load(Ordering::Relaxed),
        decode_raw_bytes: V3_DECODE_RAW_BYTES.load(Ordering::Relaxed),
        decode_frames: V3_DECODE_FRAMES.load(Ordering::Relaxed),
        compression_ratio,
        dict_id: DICT_ID_V1,
        dict_sha256: DICT_V1_SHA256,
    }
}

/// Returns the lowercase hex SHA-256 of the embedded `dict_v1.zstd` bytes.
#[allow(dead_code)]
pub fn dict_v1_sha256_actual() -> String {
    let digest = Sha256::digest(DICT_V1_BYTES);
    digest.iter().map(|b| format!("{b:02x}")).collect()
}

/// Encodes `payload` using the Protocol v3 compression policy:
/// - Rejects reserved flag bits (`0xC0`) and caller-supplied codec bits (`0x03`).
/// - `FLAG_RAW_PAYLOAD` bypasses compression entirely.
/// - `FLAG_MICRO_CONTROL` enforces the exact 9-byte `PING`/`PONG` body.
/// - `< 256 B`: `CODEC_RAW`.
/// - `256 B ..= 16 KiB`: `CODEC_ZSTD_DICT` (`dict_id = 1`) if it saves `>= 16 B`.
/// - `> 16 KiB`: stateless `CODEC_ZSTD` if it saves `>= 16 B`.
pub fn encode(payload: &[u8], extra_flags: u8) -> Result<Vec<u8>, String> {
    if extra_flags & FLAG_RESERVED_MASK != 0 {
        return Err(format!("reserved v3 flag bits set: 0x{extra_flags:02x}"));
    }
    if extra_flags & FLAG_CODEC_MASK != 0 {
        return Err(format!(
            "caller must not set codec bits in extra_flags: 0x{extra_flags:02x}"
        ));
    }
    if payload.len() > MAX_MESSAGE {
        return Err(format!(
            "message of {} bytes, over {MAX_MESSAGE}",
            payload.len()
        ));
    }
    if extra_flags & FLAG_MICRO_CONTROL != 0 {
        let _ = decode_micro_control(payload)?;
        return Ok(build_raw_frame(payload, extra_flags, true));
    }
    if extra_flags & FLAG_RAW_PAYLOAD != 0 {
        return Ok(build_raw_frame(payload, extra_flags, true));
    }

    if payload.len() < COMPRESS_FROM {
        return Ok(build_raw_frame(payload, extra_flags, false));
    }

    let (codec, dict_id, body) = if payload.len() <= DICT_SIZE_MAX {
        match compress_with_dict(payload) {
            Some(compressed) if compressed.len() + MIN_SAVINGS <= payload.len() => {
                (CODEC_ZSTD_DICT, DICT_ID_V1, compressed)
            }
            _ => (CODEC_RAW, DICT_ID_NONE, payload.to_vec()),
        }
    } else {
        match compress_stateless(payload) {
            Some(compressed) if compressed.len() + MIN_SAVINGS <= payload.len() => {
                (CODEC_ZSTD, DICT_ID_NONE, compressed)
            }
            _ => (CODEC_RAW, DICT_ID_NONE, payload.to_vec()),
        }
    };

    V3_ENCODE_RAW_BYTES.fetch_add(payload.len() as u64, Ordering::Relaxed);
    V3_ENCODE_WIRE_BYTES.fetch_add(body.len() as u64, Ordering::Relaxed);
    V3_ENCODE_FRAMES.fetch_add(1, Ordering::Relaxed);
    match codec {
        CODEC_ZSTD => {
            V3_ENCODE_COMPRESSED_FRAMES.fetch_add(1, Ordering::Relaxed);
        }
        CODEC_ZSTD_DICT => {
            V3_ENCODE_COMPRESSED_FRAMES.fetch_add(1, Ordering::Relaxed);
            V3_ENCODE_DICT_FRAMES.fetch_add(1, Ordering::Relaxed);
        }
        _ => {}
    }

    let mut frame = Vec::with_capacity(HEADER + body.len());
    frame.extend_from_slice(&(body.len() as u32).to_be_bytes());
    frame.push(extra_flags | codec);
    frame.push(dict_id);
    frame.extend_from_slice(&body);
    Ok(frame)
}

/// Encodes `payload` without attempting compression (`CODEC_RAW`, `dict_id = 0`).
pub fn encode_raw(payload: &[u8], extra_flags: u8) -> Result<Vec<u8>, String> {
    if extra_flags & FLAG_RESERVED_MASK != 0 {
        return Err(format!("reserved v3 flag bits set: 0x{extra_flags:02x}"));
    }
    if extra_flags & FLAG_CODEC_MASK != 0 {
        return Err(format!(
            "caller must not set codec bits in extra_flags: 0x{extra_flags:02x}"
        ));
    }
    if payload.len() > MAX_MESSAGE {
        return Err(format!(
            "message of {} bytes, over {MAX_MESSAGE}",
            payload.len()
        ));
    }
    Ok(build_raw_frame(payload, extra_flags, true))
}

/// Encodes `payload` with an explicit codec (`CODEC_RAW`, `CODEC_ZSTD`, or
/// `CODEC_ZSTD_DICT`), primarily for benchmarks and tests.
#[allow(dead_code)]
pub fn encode_with_codec(payload: &[u8], codec: u8, extra_flags: u8) -> Result<Vec<u8>, String> {
    if extra_flags & (FLAG_RESERVED_MASK | FLAG_CODEC_MASK) != 0 {
        return Err(format!("invalid extra_flags: 0x{extra_flags:02x}"));
    }
    let (body, dict_id) = match codec {
        CODEC_RAW => (payload.to_vec(), DICT_ID_NONE),
        CODEC_ZSTD => (
            compress_stateless(payload).ok_or_else(|| "zstd compression failed".to_string())?,
            DICT_ID_NONE,
        ),
        CODEC_ZSTD_DICT => (
            compress_with_dict(payload)
                .ok_or_else(|| "zstd dict compression failed".to_string())?,
            DICT_ID_V1,
        ),
        other => return Err(format!("unsupported v3 codec: {other}")),
    };
    let mut frame = Vec::with_capacity(HEADER + body.len());
    frame.extend_from_slice(&(body.len() as u32).to_be_bytes());
    frame.push(extra_flags | codec);
    frame.push(dict_id);
    frame.extend_from_slice(&body);
    Ok(frame)
}

fn build_raw_frame(payload: &[u8], extra_flags: u8, passthrough: bool) -> Vec<u8> {
    if passthrough {
        V3_ENCODE_RAW_PASSTHROUGH_BYTES.fetch_add(payload.len() as u64, Ordering::Relaxed);
        V3_ENCODE_RAW_PASSTHROUGH_FRAMES.fetch_add(1, Ordering::Relaxed);
    } else {
        V3_ENCODE_RAW_BYTES.fetch_add(payload.len() as u64, Ordering::Relaxed);
        V3_ENCODE_WIRE_BYTES.fetch_add(payload.len() as u64, Ordering::Relaxed);
        V3_ENCODE_FRAMES.fetch_add(1, Ordering::Relaxed);
    }
    let mut frame = Vec::with_capacity(HEADER + payload.len());
    frame.extend_from_slice(&(payload.len() as u32).to_be_bytes());
    frame.push(extra_flags | CODEC_RAW);
    frame.push(DICT_ID_NONE);
    frame.extend_from_slice(payload);
    frame
}

/// Zero-allocation 15-byte wire frame for micro `PING`.
#[cfg(test)]
pub fn encode_micro_ping(monotonic_us: u64) -> [u8; HEADER + MICRO_CONTROL_BODY_LEN] {
    encode_micro_control(MICRO_PING, monotonic_us)
}

/// Zero-allocation 15-byte wire frame for micro `PONG`.
#[cfg(test)]
pub fn encode_micro_pong(monotonic_us: u64) -> [u8; HEADER + MICRO_CONTROL_BODY_LEN] {
    encode_micro_control(MICRO_PONG, monotonic_us)
}

#[cfg(test)]
fn encode_micro_control(msg_type: u8, monotonic_us: u64) -> [u8; HEADER + MICRO_CONTROL_BODY_LEN] {
    let mut out = [0u8; HEADER + MICRO_CONTROL_BODY_LEN];
    out[0..4].copy_from_slice(&(MICRO_CONTROL_BODY_LEN as u32).to_be_bytes());
    out[4] = FLAG_MICRO_CONTROL | CODEC_RAW;
    out[5] = DICT_ID_NONE;
    out[6] = msg_type;
    out[7..15].copy_from_slice(&monotonic_us.to_be_bytes());
    out
}

/// Parses a 9-byte micro control body into `(msg_type, monotonic_us)`.
pub fn decode_micro_control(body: &[u8]) -> Result<(u8, u64), String> {
    if body.len() != MICRO_CONTROL_BODY_LEN {
        return Err(format!(
            "micro control body must be {MICRO_CONTROL_BODY_LEN} bytes, got {}",
            body.len()
        ));
    }
    let msg_type = body[0];
    if msg_type != MICRO_PING && msg_type != MICRO_PONG {
        return Err(format!("unknown micro control msg_type: 0x{msg_type:02x}"));
    }
    let ts = u64::from_be_bytes(body[1..9].try_into().expect("9-byte slice"));
    Ok((msg_type, ts))
}

/// Parses and validates a 6-byte v3 header: returns `(body_len, flags, dict_id)`.
pub fn header(bytes: &[u8; HEADER]) -> Result<(usize, u8, u8), String> {
    let len = u32::from_be_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]) as usize;
    let flags = bytes[4];
    let dict_id = bytes[5];
    if len > MAX_MESSAGE {
        return Err(format!("v3 frame of {len} bytes, over {MAX_MESSAGE}"));
    }
    if flags & FLAG_RESERVED_MASK != 0 {
        return Err(format!("reserved v3 flag bits set: 0x{flags:02x}"));
    }
    let codec = flags & FLAG_CODEC_MASK;
    if codec == CODEC_RESERVED {
        return Err("unsupported v3 codec (0b11)".into());
    }
    if codec != CODEC_ZSTD_DICT && dict_id != DICT_ID_NONE {
        return Err(format!(
            "non-zero dict_id ({dict_id}) with non-dict codec ({codec})"
        ));
    }
    if flags & FLAG_MICRO_CONTROL != 0 && (len != MICRO_CONTROL_BODY_LEN || codec != CODEC_RAW) {
        return Err(format!(
            "invalid micro control frame: len={len}, codec={codec}"
        ));
    }
    Ok((len, flags, dict_id))
}

/// Decodes a v3 frame body according to `flags` and `dict_id`.
/// Uses streaming `Read::take(MAX_MESSAGE + 1)` for bomb protection.
pub fn decode(flags: u8, dict_id: u8, body: Vec<u8>) -> Result<Vec<u8>, String> {
    if flags & FLAG_RESERVED_MASK != 0 {
        return Err(format!("reserved v3 flag bits set: 0x{flags:02x}"));
    }
    let wire_len = body.len() as u64;
    let codec = flags & FLAG_CODEC_MASK;
    let out = match codec {
        CODEC_RAW => {
            if dict_id != DICT_ID_NONE {
                return Err(format!("non-zero dict_id ({dict_id}) with RAW codec"));
            }
            if flags & FLAG_MICRO_CONTROL != 0 {
                let _ = decode_micro_control(&body)?;
            }
            body
        }
        CODEC_ZSTD => {
            if dict_id != DICT_ID_NONE {
                return Err(format!("non-zero dict_id ({dict_id}) with ZSTD codec"));
            }
            decompress_bounded(&body, None)?
        }
        CODEC_ZSTD_DICT => {
            if dict_id != DICT_ID_V1 {
                return Err(format!("unknown dict_id: {dict_id}"));
            }
            decompress_bounded(&body, Some(&DECODER_DICT_V1))?
        }
        _ => return Err("unsupported v3 codec (0b11)".into()),
    };

    V3_DECODE_WIRE_BYTES.fetch_add(wire_len, Ordering::Relaxed);
    V3_DECODE_RAW_BYTES.fetch_add(out.len() as u64, Ordering::Relaxed);
    V3_DECODE_FRAMES.fetch_add(1, Ordering::Relaxed);
    Ok(out)
}

fn compress_stateless(payload: &[u8]) -> Option<Vec<u8>> {
    let mut compressor = Compressor::new(ZSTD_LEVEL).ok()?;
    compressor.compress(payload).ok()
}

fn compress_with_dict(payload: &[u8]) -> Option<Vec<u8>> {
    let mut compressor = Compressor::with_prepared_dictionary(&ENCODER_DICT_V1).ok()?;
    compressor.compress(payload).ok()
}

/// Rejects declared Zstd content sizes above `MAX_MESSAGE` using `u64`
/// arithmetic so 32-bit targets (e.g. `armv7-linux-androideabi`) cannot wrap
/// values >= 4 GiB via `as usize`.
fn check_declared_content_size(declared: Option<u64>) -> Result<(), String> {
    if let Some(size) = declared
        && size > MAX_MESSAGE as u64
    {
        return Err(format!(
            "v3 frame declares {size} bytes, over {MAX_MESSAGE}"
        ));
    }
    Ok(())
}

/// Safe streaming decompression with strict `MAX_MESSAGE` guard.
/// Never preallocates based on the untrusted frame header's content size,
/// preventing small frames claiming 32 MiB from causing OOM spikes.
fn decompress_bounded(
    body: &[u8],
    dict: Option<&DecoderDictionary<'static>>,
) -> Result<Vec<u8>, String> {
    let declared = zstd::zstd_safe::get_frame_content_size(body).ok().flatten();
    check_declared_content_size(declared)?;

    let mut out = Vec::with_capacity(body.len().saturating_mul(4).min(64 * 1024));
    match dict {
        Some(d) => {
            let mut decoder =
                zstd::stream::read::Decoder::with_prepared_dictionary(Cursor::new(body), d)
                    .map_err(|e| format!("zstd dict stream init failed: {e}"))?;
            decoder
                .by_ref()
                .take(MAX_MESSAGE as u64 + 1)
                .read_to_end(&mut out)
                .map_err(|e| format!("zstd decompress failed: {e}"))?;
        }
        None => {
            let mut decoder = zstd::stream::read::Decoder::new(Cursor::new(body))
                .map_err(|e| format!("zstd stream init failed: {e}"))?;
            decoder
                .by_ref()
                .take(MAX_MESSAGE as u64 + 1)
                .read_to_end(&mut out)
                .map_err(|e| format!("zstd decompress failed: {e}"))?;
        }
    }
    if out.len() > MAX_MESSAGE {
        return Err(format!("v3 frame inflates past {MAX_MESSAGE} bytes"));
    }
    Ok(out)
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    /// Deterministic synthetic corpus generator strictly matching `docs/protocol-v3.md`
    /// Section 3.2 (zero real user data, zero private paths):
    /// - 30% streaming assistant markdown deltas & tool-call summaries
    /// - 25% unified code diffs, synthetic file paths, compiler/test outputs
    /// - 20% catalog deltas & session/project/bot/group summaries
    /// - 15% RPC envelopes (`SyncHello`, `SyncHelloAck`, `SessionSyncRequest`, `BoardDelta`)
    /// - 10% `RemoteHostBroker` metadata headers & error messages
    pub(crate) fn build_synthetic_dict_corpus(seed_offset: usize, count: usize) -> Vec<Vec<u8>> {
        let mut samples = Vec::with_capacity(count);
        let paths = [
            "packages/core/lib/src/sync_client.dart",
            "packages/transport/rust/src/frame_codec.rs",
            "apps/desktop/lib/features/chat/session_view.dart",
            "apps/mobile/lib/screens/workspace_list.dart",
            "services/relay/src/router.rs",
            "docs/protocol/wire_format.md",
        ];
        let methods = [
            "catalog.sync",
            "session.open",
            "session.earlier",
            "session.stateDelta",
            "files.read",
            "files.list",
            "git.status",
            "board.subscribe",
            "remote.openSession",
            "blob.stat",
        ];
        let tools = ["read_file", "edit_file", "run_command", "search_text"];
        let statuses = ["running", "idle", "completed", "pending", "cancelled"];
        let roles = ["assistant", "user", "system", "tool"];

        for idx in 0..count {
            let i = idx + seed_offset;
            let bucket = idx % 100;
            let path = paths[i % paths.len()];
            let method = methods[i % methods.len()];
            let tool = tools[i % tools.len()];
            let status = statuses[i % statuses.len()];
            let role = roles[i % roles.len()];
            let ts = 1_766_900_000_000i64 + (i as i64) * 137;
            let seq = (i as u64) * 3 + 1;
            let sample = if bucket < 30 {
                // 30%: streaming assistant markdown delta & tool-call summary
                format!(
                    "\n\x08{seq}\x12\x10session-{:08x}\x1a\x18item-{:08x}\"{role}\" method={method}\n\
                     {{\"event\":\"item_delta\",\"sessionId\":\"sess_{:06x}\",\"itemId\":\"msg_{:06x}\",\
                     \"deltaSeq\":{seq},\"timestampMs\":{ts},\"status\":\"{status}\",\
                     \"toolCall\":{{\"name\":\"{tool}\",\"path\":\"{path}\",\"lineStart\":{},\"lineEnd\":{}}},\
                     \"appendUtf8\":\"Updated handler in `{path}` to preserve strict FIFO ordering and validate the 6-byte frame header before decoding.\"}}",
                    i,
                    i + 1000,
                    i % 64,
                    i % 512,
                    (i % 200) + 1,
                    (i % 200) + 28,
                )
            } else if bucket < 55 {
                // 25%: unified code diff + compiler/test output
                format!(
                    "{{\"kind\":\"code_diff\",\"path\":\"{path}\",\"revision\":{seq},\"timestampMs\":{ts},\
                     \"unifiedDiff\":\"--- a/{path}\\n+++ b/{path}\\n@@ -{},7 +{},9 @@\\n fn handle_frame(header: &[u8; 6]) -> Result<(), String> {{\\n-    if len > MAX_LEGACY {{\\n+    if len > MAX_MESSAGE {{\\n         return Err(format!(\\\"frame too large: {{len}}\\\"));\\n     }}\\n+    tracing::debug!(len, flags, dict_id, \\\"decoded v3 frame\\\");\\n     Ok(())\\n }}\",\
                     \"output\":\"running 4 tests\\ntest frame_codec::tests::round_trip ... ok\\ntest result: ok. 4 passed; 0 failed\"}}",
                    (i % 150) + 10,
                    (i % 150) + 10,
                )
            } else if bucket < 75 {
                // 20%: catalog deltas & session/project/bot/group summaries
                format!(
                    "{{\"type\":\"catalog_delta\",\"epoch\":\"ep_{:04x}\",\"catalogSeq\":{seq},\"timestampMs\":{ts},\
                     \"ops\":[{{\"kind\":\"upsert_session\",\"sessionId\":\"sess_{:06x}\",\"projectId\":\"proj_{:03x}\",\
                     \"title\":\"Refactor transport framing {}\",\"status\":\"{status}\",\"unreadCount\":{},\
                     \"modelId\":\"model-standard-v2\",\"lastActivityMs\":{ts},\"pinned\":{},\"chunkCount\":{}}}]}}",
                    i % 4,
                    i % 128,
                    i % 16,
                    i % 50,
                    i % 7,
                    i % 3 == 0,
                    (i % 12) + 1,
                )
            } else if bucket < 90 {
                // 15%: RPC envelopes (SyncHello, SessionSyncRequest, BoardDelta)
                format!(
                    "{{\"envelope\":{{\"requestId\":{seq},\"replyTo\":0,\"subscriptionId\":{},\"method\":\"{method}\",\
                     \"idempotent\":{},\"clientOpId\":\"01950000-0000-7000-8000-{:012x}\",\"timestampMs\":{ts},\
                     \"traceId\":\"tr_{:08x}\"}},\"payload\":{{\"alpn\":\"baocode/v3\",\"supportedDicts\":[1],\
                     \"activeDictSha256\":\"0123456789abcdef\",\"etag\":\"etag_{:06x}\",\"readOnly\":true,\
                     \"windowSize\":20,\"cursorSeq\":{seq},\"knownChunkCount\":{}}}}}",
                    (i % 8) + 1,
                    i % 2 == 0,
                    i,
                    (i as u32).wrapping_mul(2654435761u32),
                    i % 32,
                    i % 16,
                )
            } else {
                // 10%: RemoteHostBroker metadata headers & error messages
                format!(
                    "{{\"method\":\"remote.openSession\",\"requestId\":{seq},\"timestampMs\":{ts},\
                     \"serverVersion\":\"0.9.12\",\"platform\":\"darwin-arm64\",\"cacheTier\":\"CACHE_HIT\",\
                     \"expectedSha256\":\"abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789\",\
                     \"capabilities\":[\"session.read\",\"session.interact\",\"files.project\",\"remote.host\"],\
                     \"error\":{{\"code\":\"ERROR_CODE_UNSPECIFIED\",\"message\":\"ok\",\"retryable\":false,\"retryAfterMs\":0}}}}"
                )
            };
            samples.push(sample.into_bytes());
        }
        samples
    }

    /// Reproducible offline training command:
    /// `cargo test --lib --features dict-train train_dict_v1 -- --ignored --nocapture`
    #[cfg(feature = "dict-train")]
    #[test]
    #[ignore]
    fn train_dict_v1() {
        let samples = build_synthetic_dict_corpus(0, 1800);
        let dict = zstd::dict::from_samples(&samples, 32 * 1024).expect("dict training failed");
        let digest = Sha256::digest(&dict);
        let hex: String = digest.iter().map(|b| format!("{b:02x}")).collect();
        let assets = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("assets");
        std::fs::create_dir_all(&assets).unwrap();
        std::fs::write(assets.join("dict_v1.zstd"), &dict).unwrap();
        std::fs::write(
            assets.join("dict_v1.sha256"),
            format!("{hex}  dict_v1.zstd\n"),
        )
        .unwrap();
        println!("trained dict_v1.zstd: {} bytes, sha256={hex}", dict.len());
    }

    #[test]
    fn embedded_dict_v1_matches_sha256_and_size() {
        assert!(!DICT_V1_BYTES.is_empty());
        assert!(DICT_V1_BYTES.len() <= 64 * 1024);
        assert!(DICT_V1_BYTES.len() >= 16 * 1024);
        let actual = dict_v1_sha256_actual();
        assert_eq!(
            actual, DICT_V1_SHA256,
            "update DICT_V1_SHA256 in frame_v3.rs to {actual}"
        );
        let sha_file = std::fs::read_to_string(
            std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("assets/dict_v1.sha256"),
        )
        .unwrap();
        assert!(sha_file.starts_with(&actual));
    }

    #[test]
    fn small_frames_under_256b_stay_raw_and_round_trip() {
        let payload = br#"{"method":"catalog.sync","ok":true}"#;
        let encoded = encode(payload, FLAG_IDEMPOTENT).unwrap();
        let (len, flags, dict_id) = header(encoded[..HEADER].try_into().unwrap()).unwrap();
        assert_eq!(len, payload.len());
        assert_eq!(flags, FLAG_IDEMPOTENT | CODEC_RAW);
        assert_eq!(dict_id, DICT_ID_NONE);
        assert_eq!(
            decode(flags, dict_id, encoded[HEADER..].to_vec()).unwrap(),
            payload
        );
    }

    #[test]
    fn structured_medium_frames_use_zstd_dict_and_achieve_strong_compression() {
        let held_out = build_synthetic_dict_corpus(100_000, 200);
        let mut raw_total = 0usize;
        let mut wire_dict_total = 0usize;
        let mut wire_stateless_total = 0usize;
        for sample in &held_out {
            assert!(sample.len() >= COMPRESS_FROM && sample.len() <= DICT_SIZE_MAX);
            raw_total += sample.len();

            let framed = encode(sample, 0).unwrap();
            let (len, flags, dict_id) = header(framed[..HEADER].try_into().unwrap()).unwrap();
            assert_eq!(len, framed.len() - HEADER);
            assert_eq!(flags & FLAG_CODEC_MASK, CODEC_ZSTD_DICT);
            assert_eq!(dict_id, DICT_ID_V1);
            assert_eq!(
                decode(flags, dict_id, framed[HEADER..].to_vec()).unwrap(),
                *sample
            );
            wire_dict_total += framed.len();

            let stateless = encode_with_codec(sample, CODEC_ZSTD, 0).unwrap();
            wire_stateless_total += stateless.len();
        }
        let dict_ratio = raw_total as f64 / wire_dict_total as f64;
        let savings_pct = (1.0 - wire_dict_total as f64 / raw_total as f64) * 100.0;
        let stateless_ratio = raw_total as f64 / wire_stateless_total as f64;
        println!(
            "held-out 200 samples: raw={raw_total}B, zstd_dict={wire_dict_total}B ({dict_ratio:.2}x, -{savings_pct:.1}%), stateless_zstd={wire_stateless_total}B ({stateless_ratio:.2}x)"
        );
        assert!(
            dict_ratio >= 2.5,
            "expected >=2.5x compression ratio with dict_v1, got {dict_ratio:.2}x"
        );
        assert!(
            wire_dict_total < wire_stateless_total,
            "dict_v1 should beat stateless zstd on small structured frames"
        );

        // Also measure on completely unseen prose/fields to confirm honest generalization.
        let novel_samples = [
            br#"{"event":"item_delta","sessionId":"novel_a91b","itemId":"m_882","deltaSeq":9182,"timestampMs":1790001234567,"status":"completed","appendUtf8":"Added retry backoff and bounded channel handling for websocket reconnects during subway tunnels."}"#.as_slice(),
            br#"{"type":"catalog_delta","epoch":"e91","catalogSeq":441,"ops":[{"kind":"upsert_session","sessionId":"s_9901","title":"Audit TLS ticket store","status":"idle","unreadCount":3,"lastActivityMs":1790009999000}]}"#.as_slice(),
            br#"{"envelope":{"requestId":77,"method":"session.open","clientOpId":"01970000-0000-7000-8000-deadbeefcafe","timestampMs":1790005555111},"payload":{"readOnly":true,"windowSize":40,"cursorSeq":512,"etag":"v9_abc"}}"#.as_slice(),
        ];
        let mut n_raw = 0usize;
        let mut n_dict = 0usize;
        let mut n_plain = 0usize;
        for s in novel_samples {
            n_raw += s.len();
            n_dict += encode_with_codec(s, CODEC_ZSTD_DICT, 0).unwrap().len();
            n_plain += encode_with_codec(s, CODEC_ZSTD, 0).unwrap().len();
        }
        println!(
            "unseen 3 samples (harder): raw={n_raw}B, zstd_dict={n_dict}B ({:.2}x, -{:.1}%), stateless_zstd={n_plain}B ({:.2}x)",
            n_raw as f64 / n_dict as f64,
            (1.0 - n_dict as f64 / n_raw as f64) * 100.0,
            n_raw as f64 / n_plain as f64,
        );
        assert!(n_dict < n_plain);
    }

    #[test]
    fn large_text_uses_stateless_zstd_and_raw_payload_skips_compression() {
        let large = "{\"items\":[".to_string() + &"{\"text\":\"hello world\"},".repeat(1500) + "]}";
        assert!(large.len() > DICT_SIZE_MAX);
        let framed = encode(large.as_bytes(), FLAG_END_OF_STREAM).unwrap();
        let (_, flags, dict_id) = header(framed[..HEADER].try_into().unwrap()).unwrap();
        assert_eq!(flags, FLAG_END_OF_STREAM | CODEC_ZSTD);
        assert_eq!(dict_id, DICT_ID_NONE);
        assert_eq!(
            decode(flags, dict_id, framed[HEADER..].to_vec()).unwrap(),
            large.as_bytes()
        );

        let raw_framed = encode(large.as_bytes(), FLAG_RAW_PAYLOAD).unwrap();
        let (raw_len, raw_flags, raw_dict) =
            header(raw_framed[..HEADER].try_into().unwrap()).unwrap();
        assert_eq!(raw_len, large.len());
        assert_eq!(raw_flags, FLAG_RAW_PAYLOAD | CODEC_RAW);
        assert_eq!(raw_dict, DICT_ID_NONE);
    }

    #[test]
    fn micro_control_ping_pong_are_exact_15_bytes_on_wire() {
        let ts = 0x0102_0304_0506_0708u64;
        let ping = encode_micro_ping(ts);
        assert_eq!(ping.len(), 15);
        let (len, flags, dict_id) = header(ping[..HEADER].try_into().unwrap()).unwrap();
        assert_eq!((len, flags, dict_id), (9, FLAG_MICRO_CONTROL, 0));
        assert_eq!(
            decode_micro_control(&ping[HEADER..]).unwrap(),
            (MICRO_PING, ts)
        );

        let pong = encode_micro_pong(ts);
        assert_eq!(pong.len(), 15);
        assert_eq!(
            decode_micro_control(&pong[HEADER..]).unwrap(),
            (MICRO_PONG, ts)
        );
        assert!(decode_micro_control(&[0x03, 0, 0, 0, 0, 0, 0, 0, 1]).is_err());
        assert!(decode_micro_control(&[0x01, 0, 0]).is_err());
    }

    #[test]
    fn rejects_reserved_codec_reserved_flags_unknown_dict_and_bombs() {
        // Reserved codec 0b11 rejected.
        let bad_codec = [0, 0, 0, 4, CODEC_RESERVED, 0];
        assert!(header(&bad_codec).is_err());
        assert!(decode(CODEC_RESERVED, 0, vec![1, 2, 3, 4]).is_err());

        // Reserved flags 0xC0 rejected.
        let bad_flags = [0, 0, 0, 4, 0x40, 0];
        assert!(header(&bad_flags).is_err());
        assert!(encode(b"hello", 0x80).is_err());

        // Non-zero dict_id with non-dict codec rejected.
        let bad_dict = [0, 0, 0, 4, CODEC_RAW, 1];
        assert!(header(&bad_dict).is_err());

        // Unknown dict_id rejected cleanly.
        assert!(decode(CODEC_ZSTD_DICT, 99, vec![1, 2, 3]).is_err());

        // Zstd decompression bomb past MAX_MESSAGE rejected.
        let zeros = vec![0u8; MAX_MESSAGE + 1024];
        let bomb = compress_stateless(&zeros).unwrap();
        assert!(decode(CODEC_ZSTD, 0, bomb).is_err());

        // 32-bit overflow guard: values >= 4 GiB must be rejected via u64 check.
        assert!(check_declared_content_size(Some((1u64 << 32) + 100)).is_err());
        assert!(check_declared_content_size(Some(MAX_MESSAGE as u64 + 1)).is_err());
        assert!(check_declared_content_size(Some(MAX_MESSAGE as u64)).is_ok());

        // Crafted Zstd frame header declaring 32 MiB with truncated body must fail
        // cleanly without preallocating 32 MiB.
        let mut fake_32mib = vec![0x28, 0xB5, 0x2F, 0xFD]; // Zstd magic
        fake_32mib.push(0xA0); // FHD: FCS_Field_Size = 4 bytes (single_segment=0)
        fake_32mib.push(0x00); // window descriptor
        fake_32mib.extend_from_slice(&(MAX_MESSAGE as u32).to_le_bytes()); // declares 32 MiB
        fake_32mib.extend_from_slice(&[0x01, 0x00, 0x00]); // tiny invalid/truncated block
        assert!(decode(CODEC_ZSTD, 0, fake_32mib).is_err());

        // Crafted Zstd frame header declaring > 4 GiB (8-byte FCS) rejected early.
        let mut fake_over_4gib = vec![0x28, 0xB5, 0x2F, 0xFD];
        fake_over_4gib.push(0xE0); // FHD: FCS_Field_Size = 8 bytes
        fake_over_4gib.push(0x00); // window descriptor
        fake_over_4gib.extend_from_slice(&((1u64 << 32) + 64).to_le_bytes());
        fake_over_4gib.extend_from_slice(&[0x01, 0x00, 0x00]);
        assert!(decode(CODEC_ZSTD, 0, fake_over_4gib).is_err());
    }
}
