//! The messages on a stream: each one `u32` length (big-endian), a flags
//! byte, then the payload, deflated when that is worth it (flag bit 0).

use std::{
    io::{Read, Write},
    sync::atomic::{AtomicU64, Ordering},
};

use flate2::{Compression, read::DeflateDecoder, write::DeflateEncoder};
use serde::Serialize;

/// The largest message, as sent (before compression) and as received
/// (after): an 8 MB picture is about 11 MB of base64 in JSON.
pub const MAX_MESSAGE: usize = 32 << 20;

/// Frames larger than this are encoded/decoded on Tokio's blocking pool so
/// worker threads stay responsive to small control frames.
pub const BLOCKING_THRESHOLD: usize = 64 * 1024;

/// Shorter than this is sent as it is: deflate gains little and costs a
/// header.
const COMPRESS_FROM: usize = 1024;

pub const DEFLATED: u8 = 1;

pub const HEADER: usize = 5;

static ENCODE_RAW_BYTES: AtomicU64 = AtomicU64::new(0);
static ENCODE_WIRE_BYTES: AtomicU64 = AtomicU64::new(0);
static ENCODE_FRAMES: AtomicU64 = AtomicU64::new(0);
static ENCODE_COMPRESSED_FRAMES: AtomicU64 = AtomicU64::new(0);
static ENCODE_RAW_PASSTHROUGH_BYTES: AtomicU64 = AtomicU64::new(0);
static ENCODE_RAW_PASSTHROUGH_FRAMES: AtomicU64 = AtomicU64::new(0);
static DECODE_WIRE_BYTES: AtomicU64 = AtomicU64::new(0);
static DECODE_RAW_BYTES: AtomicU64 = AtomicU64::new(0);
static DECODE_FRAMES: AtomicU64 = AtomicU64::new(0);

/// Cumulative compression/framing statistics for [`frame`] and [`crate::frame_v3`].
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FrameStatsSnapshot {
    pub encode_raw_bytes: u64,
    pub encode_wire_bytes: u64,
    pub encode_frames: u64,
    pub encode_compressed_frames: u64,
    pub encode_raw_passthrough_bytes: u64,
    pub encode_raw_passthrough_frames: u64,
    pub decode_wire_bytes: u64,
    pub decode_raw_bytes: u64,
    pub decode_frames: u64,
    pub compression_ratio: f64,
    pub v3_encode_raw_bytes: u64,
    pub v3_encode_wire_bytes: u64,
    pub v3_encode_frames: u64,
    pub v3_encode_compressed_frames: u64,
    pub v3_encode_dict_frames: u64,
    pub v3_encode_raw_passthrough_bytes: u64,
    pub v3_encode_raw_passthrough_frames: u64,
    pub v3_decode_wire_bytes: u64,
    pub v3_decode_raw_bytes: u64,
    pub v3_decode_frames: u64,
    pub v3_compression_ratio: f64,
    pub v3_dict_id: u8,
    pub v3_dict_sha256: &'static str,
}

pub fn stats() -> FrameStatsSnapshot {
    let encode_raw_bytes = ENCODE_RAW_BYTES.load(Ordering::Relaxed);
    let encode_wire_bytes = ENCODE_WIRE_BYTES.load(Ordering::Relaxed);
    let compression_ratio = if encode_raw_bytes == 0 {
        1.0
    } else {
        encode_wire_bytes as f64 / encode_raw_bytes as f64
    };
    let v3 = crate::frame_v3::stats();
    FrameStatsSnapshot {
        encode_raw_bytes,
        encode_wire_bytes,
        encode_frames: ENCODE_FRAMES.load(Ordering::Relaxed),
        encode_compressed_frames: ENCODE_COMPRESSED_FRAMES.load(Ordering::Relaxed),
        encode_raw_passthrough_bytes: ENCODE_RAW_PASSTHROUGH_BYTES.load(Ordering::Relaxed),
        encode_raw_passthrough_frames: ENCODE_RAW_PASSTHROUGH_FRAMES.load(Ordering::Relaxed),
        decode_wire_bytes: DECODE_WIRE_BYTES.load(Ordering::Relaxed),
        decode_raw_bytes: DECODE_RAW_BYTES.load(Ordering::Relaxed),
        decode_frames: DECODE_FRAMES.load(Ordering::Relaxed),
        compression_ratio,
        v3_encode_raw_bytes: v3.encode_raw_bytes,
        v3_encode_wire_bytes: v3.encode_wire_bytes,
        v3_encode_frames: v3.encode_frames,
        v3_encode_compressed_frames: v3.encode_compressed_frames,
        v3_encode_dict_frames: v3.encode_dict_frames,
        v3_encode_raw_passthrough_bytes: v3.encode_raw_passthrough_bytes,
        v3_encode_raw_passthrough_frames: v3.encode_raw_passthrough_frames,
        v3_decode_wire_bytes: v3.decode_wire_bytes,
        v3_decode_raw_bytes: v3.decode_raw_bytes,
        v3_decode_frames: v3.decode_frames,
        v3_compression_ratio: v3.compression_ratio,
        v3_dict_id: v3.dict_id,
        v3_dict_sha256: v3.dict_sha256,
    }
}

#[cfg(test)]
#[allow(dead_code)]
pub fn reset_stats() {
    ENCODE_RAW_BYTES.store(0, Ordering::Relaxed);
    ENCODE_WIRE_BYTES.store(0, Ordering::Relaxed);
    ENCODE_FRAMES.store(0, Ordering::Relaxed);
    ENCODE_COMPRESSED_FRAMES.store(0, Ordering::Relaxed);
    ENCODE_RAW_PASSTHROUGH_BYTES.store(0, Ordering::Relaxed);
    ENCODE_RAW_PASSTHROUGH_FRAMES.store(0, Ordering::Relaxed);
    DECODE_WIRE_BYTES.store(0, Ordering::Relaxed);
    DECODE_RAW_BYTES.store(0, Ordering::Relaxed);
    DECODE_FRAMES.store(0, Ordering::Relaxed);
}

/// [payload] as a frame, header and all.
pub fn encode(payload: &[u8]) -> Result<Vec<u8>, String> {
    if payload.len() > MAX_MESSAGE {
        return Err(format!(
            "message of {} bytes, over {}",
            payload.len(),
            MAX_MESSAGE
        ));
    }
    let (flags, body) = match deflate(payload) {
        Some(body) => {
            ENCODE_COMPRESSED_FRAMES.fetch_add(1, Ordering::Relaxed);
            (DEFLATED, body)
        }
        None => (0, payload.to_vec()),
    };
    ENCODE_RAW_BYTES.fetch_add(payload.len() as u64, Ordering::Relaxed);
    ENCODE_WIRE_BYTES.fetch_add(body.len() as u64, Ordering::Relaxed);
    ENCODE_FRAMES.fetch_add(1, Ordering::Relaxed);
    let mut frame = Vec::with_capacity(HEADER + body.len());
    frame.extend_from_slice(&(body.len() as u32).to_be_bytes());
    frame.push(flags);
    frame.extend_from_slice(&body);
    Ok(frame)
}

/// [payload] as a frame without attempting deflate (`flags = 0`), for
/// already-compressed data such as video frames.
pub fn encode_raw(payload: &[u8]) -> Result<Vec<u8>, String> {
    if payload.len() > MAX_MESSAGE {
        return Err(format!(
            "message of {} bytes, over {}",
            payload.len(),
            MAX_MESSAGE
        ));
    }
    ENCODE_RAW_PASSTHROUGH_BYTES.fetch_add(payload.len() as u64, Ordering::Relaxed);
    ENCODE_RAW_PASSTHROUGH_FRAMES.fetch_add(1, Ordering::Relaxed);
    let mut frame = Vec::with_capacity(HEADER + payload.len());
    frame.extend_from_slice(&(payload.len() as u32).to_be_bytes());
    frame.push(0);
    frame.extend_from_slice(payload);
    Ok(frame)
}

/// The length and flags a header says.
pub fn header(bytes: &[u8; HEADER]) -> Result<(usize, u8), String> {
    let len = u32::from_be_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]) as usize;
    if len > MAX_MESSAGE {
        return Err(format!("frame of {len} bytes, over {MAX_MESSAGE}"));
    }
    Ok((len, bytes[4]))
}

/// The payload of a frame's [body], read as its [flags] say.
pub fn decode(flags: u8, body: Vec<u8>) -> Result<Vec<u8>, String> {
    let wire_len = body.len() as u64;
    if flags & DEFLATED == 0 {
        DECODE_WIRE_BYTES.fetch_add(wire_len, Ordering::Relaxed);
        DECODE_RAW_BYTES.fetch_add(wire_len, Ordering::Relaxed);
        DECODE_FRAMES.fetch_add(1, Ordering::Relaxed);
        return Ok(body);
    }
    let mut out = Vec::with_capacity(body.len() * 4);
    DeflateDecoder::new(&body[..])
        .take(MAX_MESSAGE as u64 + 1)
        .read_to_end(&mut out)
        .map_err(|e| format!("not deflated: {e}"))?;
    if out.len() > MAX_MESSAGE {
        return Err(format!("inflates past {MAX_MESSAGE} bytes"));
    }
    DECODE_WIRE_BYTES.fetch_add(wire_len, Ordering::Relaxed);
    DECODE_RAW_BYTES.fetch_add(out.len() as u64, Ordering::Relaxed);
    DECODE_FRAMES.fetch_add(1, Ordering::Relaxed);
    Ok(out)
}

/// [payload] deflated, if it is long enough and comes out shorter.
fn deflate(payload: &[u8]) -> Option<Vec<u8>> {
    if payload.len() < COMPRESS_FROM {
        return None;
    }
    let mut encoder =
        DeflateEncoder::new(Vec::with_capacity(payload.len() / 3), Compression::new(3));
    encoder.write_all(payload).ok()?;
    let body = encoder.finish().ok()?;
    (body.len() + 16 < payload.len()).then_some(body)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn round_trip(payload: &[u8]) -> (Vec<u8>, u8) {
        let frame = encode(payload).unwrap();
        let (len, flags) = header(frame[..HEADER].try_into().unwrap()).unwrap();
        assert_eq!(len, frame.len() - HEADER);
        (decode(flags, frame[HEADER..].to_vec()).unwrap(), flags)
    }

    #[test]
    fn short_messages_go_as_they_are() {
        let (out, flags) = round_trip(b"{\"id\":1}");
        assert_eq!(out, b"{\"id\":1}");
        assert_eq!(flags, 0);
    }

    #[test]
    fn long_text_is_deflated() {
        let text = "{\"items\":[".to_string() + &"{\"text\":\"hello world\"},".repeat(500) + "]}";
        let (out, flags) = round_trip(text.as_bytes());
        assert_eq!(out, text.as_bytes());
        assert_eq!(flags, DEFLATED);
    }

    #[test]
    fn random_bytes_are_not() {
        let mut x: u32 = 1;
        let noise: Vec<u8> = (0..4096)
            .map(|_| {
                x ^= x << 13;
                x ^= x >> 17;
                x ^= x << 5;
                x as u8
            })
            .collect();
        let (out, flags) = round_trip(&noise);
        assert_eq!(out, noise);
        assert_eq!(flags, 0);
    }

    #[test]
    fn too_long_is_refused() {
        assert!(encode(&vec![0; MAX_MESSAGE + 1]).is_err());
        let mut bad = [0u8; HEADER];
        bad[..4].copy_from_slice(&((MAX_MESSAGE as u32) + 1).to_be_bytes());
        assert!(header(&bad).is_err());
    }

    #[test]
    fn a_bomb_is_refused() {
        // Deflated zeros: far past the limit once inflated.
        let mut encoder = DeflateEncoder::new(Vec::new(), Compression::best());
        let zeros = vec![0u8; 1 << 20];
        for _ in 0..40 {
            encoder.write_all(&zeros).unwrap();
        }
        let body = encoder.finish().unwrap();
        assert!(decode(DEFLATED, body).is_err());
    }

    #[test]
    fn raw_skips_deflate_and_round_trips() {
        let text = "{\"items\":[".to_string() + &"{\"text\":\"hello world\"},".repeat(500) + "]}";
        let frame = encode_raw(text.as_bytes()).unwrap();
        assert_eq!(frame.len(), HEADER + text.len());
        let (len, flags) = header(frame[..HEADER].try_into().unwrap()).unwrap();
        assert_eq!(len, text.len());
        assert_eq!(flags, 0);
        assert_eq!(
            decode(flags, frame[HEADER..].to_vec()).unwrap(),
            text.as_bytes()
        );
    }

    #[test]
    fn raw_empty_and_too_long() {
        let empty = encode_raw(b"").unwrap();
        assert_eq!(empty, [0, 0, 0, 0, 0]);
        let (len, flags) = header(empty[..HEADER].try_into().unwrap()).unwrap();
        assert_eq!((len, flags), (0, 0));
        assert_eq!(decode(flags, empty[HEADER..].to_vec()).unwrap(), b"");
        assert!(encode_raw(&vec![0; MAX_MESSAGE + 1]).is_err());
    }

    #[test]
    fn stats_track_encode_raw_and_decode_bytes() {
        let before = stats();
        let text = "{\"items\":[".to_string() + &"{\"text\":\"hello world\"},".repeat(500) + "]}";
        let frame = encode(text.as_bytes()).unwrap();
        let (_, flags) = header(frame[..HEADER].try_into().unwrap()).unwrap();
        let decoded = decode(flags, frame[HEADER..].to_vec()).unwrap();
        assert_eq!(decoded, text.as_bytes());
        let raw_frame = encode_raw(b"abcdef").unwrap();
        let (_, raw_flags) = header(raw_frame[..HEADER].try_into().unwrap()).unwrap();
        let _ = decode(raw_flags, raw_frame[HEADER..].to_vec()).unwrap();

        let after = stats();
        assert!(after.encode_raw_bytes >= before.encode_raw_bytes + text.len() as u64);
        assert!(after.encode_wire_bytes >= before.encode_wire_bytes);
        assert!(after.encode_frames >= before.encode_frames + 1);
        assert!(after.encode_compressed_frames >= before.encode_compressed_frames + 1);
        assert!(after.encode_raw_passthrough_bytes >= before.encode_raw_passthrough_bytes + 6);
        assert!(after.encode_raw_passthrough_frames >= before.encode_raw_passthrough_frames + 1);
        assert!(after.decode_raw_bytes >= before.decode_raw_bytes + text.len() as u64 + 6);
        assert!(after.decode_frames >= before.decode_frames + 2);
        assert!(after.compression_ratio > 0.0 && after.compression_ratio <= 1.0);
    }
}
