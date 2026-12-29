//! BaoCode's panic-safe C ABI for on-device speech recognition (`tinyasr`),
//! Silero VAD, paragraph formatting (`tinypar`), and spoken language ID
//! (`tinylid`). Zero external crate or system library dependencies.

#![allow(clippy::missing_safety_doc)]

use std::ffi::{CStr, CString, c_char};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::Path;
use std::ptr;
use std::slice;
use std::sync::Arc;

use tinyasr::{DEFAULT_BEAM, Event, Files, Models, Options, Session, Transcription, Word, lid};

/// Loaded ASR + Silero VAD (+ optional tinypar) models behind an `Arc` so live
/// sessions safely retain their backing models even if freed out of order.
pub struct BaoAsrModels {
    inner: Arc<Models>,
    langs: Vec<CString>,
}

/// Live streaming + second-pass ASR session.
///
/// Field drop order is significant: `session` borrows from `_models` via a
/// `'static` lifetime and MUST be declared before `_models` so `session` drops
/// first.
pub struct BaoAsrSession {
    session: Session<'static>,
    out: Vec<u8>,
    lang: CString,
    _models: Arc<Models>,
}

/// Loaded `tinylid` spoken language ID model (optionally backed by Silero VAD).
pub struct BaoAsrLid {
    model: lid::Model,
    langs: Vec<CString>,
    threads: u32,
}

fn default_threads() -> u32 {
    std::thread::available_parallelism()
        .map(|n| n.get().clamp(1, 4) as u32)
        .unwrap_or(2)
}

unsafe fn bytes<'a>(p: *const u8, len: usize) -> Option<&'a [u8]> {
    if p.is_null() {
        None
    } else {
        Some(unsafe { slice::from_raw_parts(p, len) })
    }
}

unsafe fn samples<'a>(p: *const f32, n: usize) -> &'a [f32] {
    if p.is_null() || n == 0 {
        &[]
    } else {
        unsafe { slice::from_raw_parts(p, n) }
    }
}

unsafe fn cstr<'a>(p: *const c_char) -> Result<&'a str, &'static str> {
    if p.is_null() {
        return Ok("");
    }
    unsafe { CStr::from_ptr(p) }
        .to_str()
        .map_err(|_| "invalid UTF-8 string")
}

unsafe fn put_err(msg: &str, err: *mut c_char, err_len: usize) {
    if err.is_null() || err_len == 0 {
        return;
    }
    let mut n = msg.len().min(err_len - 1);
    while n > 0 && !msg.is_char_boundary(n) {
        n -= 1;
    }
    unsafe {
        ptr::copy_nonoverlapping(msg.as_ptr(), err as *mut u8, n);
        *err.add(n) = 0;
    }
}

fn put_buf(out: &mut Vec<u8>, s: &str) -> *const c_char {
    out.clear();
    out.extend_from_slice(s.as_bytes());
    out.push(0);
    out.as_ptr() as *const c_char
}

fn push_u64(o: &mut String, mut n: u64) {
    let mut buf = [0u8; 20];
    let mut i = 20;
    loop {
        i -= 1;
        buf[i] = b'0' + (n % 10) as u8;
        n /= 10;
        if n == 0 {
            break;
        }
    }
    for &b in &buf[i..] {
        o.push(b as char);
    }
}

fn push_fixed(o: &mut String, v: f32, dp: u32) {
    if !v.is_finite() {
        o.push_str(if dp == 3 { "0.000" } else { "0.00" });
        return;
    }
    let scale = if dp == 3 { 1000.0f64 } else { 100.0f64 };
    let mut n = v as f64 * scale;
    if n < 0.0 {
        o.push('-');
        n = -n;
    }
    let scaled = (n + 0.5) as u64;
    let div = if dp == 3 { 1000 } else { 100 };
    push_u64(o, scaled / div);
    o.push('.');
    let frac = scaled % div;
    if dp == 3 {
        o.push((b'0' + (frac / 100) as u8) as char);
        o.push((b'0' + ((frac / 10) % 10) as u8) as char);
        o.push((b'0' + (frac % 10) as u8) as char);
    } else {
        o.push((b'0' + (frac / 10) as u8) as char);
        o.push((b'0' + (frac % 10) as u8) as char);
    }
}

fn push_json_str(s: &str, o: &mut String) {
    o.push('"');
    for c in s.chars() {
        match c {
            '"' => o.push_str("\\\""),
            '\\' => o.push_str("\\\\"),
            '\n' => o.push_str("\\n"),
            '\r' => o.push_str("\\r"),
            '\t' => o.push_str("\\t"),
            c if (c as u32) < 0x20 => {
                const HEX: &[u8; 16] = b"0123456789abcdef";
                let v = c as usize;
                o.push_str("\\u00");
                o.push(HEX[(v >> 4) & 15] as char);
                o.push(HEX[v & 15] as char);
            }
            c => o.push(c),
        }
    }
    o.push('"');
}

fn push_words(ws: &[Word], o: &mut String) {
    o.push('[');
    for (i, w) in ws.iter().enumerate() {
        if i > 0 {
            o.push(',');
        }
        o.push_str("{\"text\":");
        push_json_str(&w.text, o);
        o.push_str(",\"start\":");
        push_fixed(o, w.start, 2);
        o.push_str(",\"end\":");
        push_fixed(o, w.end, 2);
        o.push_str(if w.join { ",\"join\":true}" } else { "}" });
    }
    o.push(']');
}

fn events_to_json(ev: &[Event]) -> String {
    let mut o = String::from("[");
    for (i, e) in ev.iter().enumerate() {
        if i > 0 {
            o.push(',');
        }
        match e {
            Event::Commit(w) => {
                o.push_str("{\"type\":\"commit\",\"words\":");
                push_words(w, &mut o);
                o.push('}');
            }
            Event::Replace(w) => {
                o.push_str("{\"type\":\"replace\",\"words\":");
                push_words(w, &mut o);
                o.push('}');
            }
            Event::Partial { open, tail } => {
                o.push_str("{\"type\":\"partial\",\"open\":");
                push_words(open, &mut o);
                o.push_str(",\"tail\":");
                push_words(tail, &mut o);
                o.push('}');
            }
            Event::Eou { at, p } => {
                o.push_str("{\"type\":\"eou\",\"at\":");
                push_fixed(&mut o, *at, 2);
                o.push_str(",\"p\":");
                push_fixed(&mut o, *p, 3);
                o.push('}');
            }
        }
    }
    o.push(']');
    o
}

fn finalize_models(mut m: Models, threads: u32) -> BaoAsrModels {
    let t = if threads == 0 {
        default_threads()
    } else {
        threads
    };
    if t > 1 {
        m.set_threads(t as usize);
    }
    let langs = m
        .langs()
        .into_iter()
        .map(|s| CString::new(s).unwrap_or_default())
        .collect();
    BaoAsrModels {
        inner: Arc::new(m),
        langs,
    }
}

/// Library / model format version (mirrors `tinyasr::version()`).
#[unsafe(no_mangle)]
pub extern "C" fn bao_asr_version() -> u32 {
    tinyasr::version()
}

/// Default worker thread count recommended for this machine (1..=4).
#[unsafe(no_mangle)]
pub extern "C" fn bao_asr_default_threads() -> u32 {
    default_threads()
}

/// Frees a heap-allocated NUL-terminated UTF-8 string returned by `bao_asr_transcribe`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_string_free(s: *mut c_char) {
    if !s.is_null() {
        let _ = catch_unwind(AssertUnwindSafe(|| {
            drop(unsafe { CString::from_raw(s) });
        }));
    }
}

/// Loads `.tzf`, `silero_vad.onnx`, and optional `tinypar.tpar` directly from disk.
/// Streams `.tzf` tensor-by-tensor to minimize peak RAM. `threads == 0` picks
/// `bao_asr_default_threads()`. Returns NULL on failure and writes a reason to `err`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_models_load_file(
    asr_path: *const c_char,
    vad_path: *const c_char,
    para_path: *const c_char,
    threads: u32,
    err: *mut c_char,
    err_len: usize,
) -> *mut BaoAsrModels {
    let res = catch_unwind(AssertUnwindSafe(|| -> Result<BaoAsrModels, String> {
        let asr = unsafe { cstr(asr_path) }.map_err(String::from)?;
        let vad = unsafe { cstr(vad_path) }.map_err(String::from)?;
        let para = unsafe { cstr(para_path) }.map_err(String::from)?;
        if asr.is_empty() {
            return Err("no recognizer model path".into());
        }
        if vad.is_empty() {
            return Err("no VAD model path".into());
        }
        let mut m = Models::load_file(asr, vad).map_err(String::from)?;
        if !para.is_empty() {
            m.set_para_file(Some(Path::new(para)))
                .map_err(String::from)?;
        }
        Ok(finalize_models(m, threads))
    }));
    match res {
        Ok(Ok(m)) => Box::into_raw(Box::new(m)),
        Ok(Err(e)) => {
            unsafe { put_err(&e, err, err_len) };
            ptr::null_mut()
        }
        Err(_) => {
            unsafe { put_err("panic while loading ASR models", err, err_len) };
            ptr::null_mut()
        }
    }
}

/// Loads `.tzf`, `silero_vad.onnx`, and optional `tinypar.tpar` from memory buffers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_models_load_bytes(
    asr: *const u8,
    asr_len: usize,
    vad: *const u8,
    vad_len: usize,
    para: *const u8,
    para_len: usize,
    threads: u32,
    err: *mut c_char,
    err_len: usize,
) -> *mut BaoAsrModels {
    let res = catch_unwind(AssertUnwindSafe(|| -> Result<BaoAsrModels, String> {
        let asr_b = unsafe { bytes(asr, asr_len) }.ok_or("no recognizer model bytes")?;
        let vad_b = unsafe { bytes(vad, vad_len) }.ok_or("no VAD model bytes")?;
        let mut m = Models::load(Files {
            asr: asr_b,
            vad: vad_b,
        })
        .map_err(String::from)?;
        if let Some(para_b) = unsafe { bytes(para, para_len) }.filter(|b| !b.is_empty()) {
            m.set_para(Some(para_b)).map_err(String::from)?;
        }
        Ok(finalize_models(m, threads))
    }));
    match res {
        Ok(Ok(m)) => Box::into_raw(Box::new(m)),
        Ok(Err(e)) => {
            unsafe { put_err(&e, err, err_len) };
            ptr::null_mut()
        }
        Err(_) => {
            unsafe { put_err("panic while loading ASR model bytes", err, err_len) };
            ptr::null_mut()
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_models_free(m: *mut BaoAsrModels) {
    if !m.is_null() {
        let _ = catch_unwind(AssertUnwindSafe(|| {
            drop(unsafe { Box::from_raw(m) });
        }));
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_models_chunk_ms(m: *const BaoAsrModels) -> u32 {
    unsafe { m.as_ref() }.map_or(0, |m| m.inner.chunk_ms())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_models_lang_count(m: *const BaoAsrModels) -> u32 {
    unsafe { m.as_ref() }.map_or(0, |m| m.langs.len() as u32)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_models_lang(m: *const BaoAsrModels, i: u32) -> *const c_char {
    unsafe { m.as_ref() }
        .and_then(|m| m.langs.get(i as usize))
        .map_or(ptr::null(), |s| s.as_ptr())
}

/// Starts a live streaming ASR session for a single language code (`beam == 0` uses default 4).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_session_new(
    m: *const BaoAsrModels,
    lang: *const c_char,
    beam: u32,
    low_cpu: i32,
    err: *mut c_char,
    err_len: usize,
) -> *mut BaoAsrSession {
    let res = catch_unwind(AssertUnwindSafe(|| -> Result<BaoAsrSession, String> {
        let Some(m) = (unsafe { m.as_ref() }) else {
            return Err("null ASR models handle".into());
        };
        let lang_str = unsafe { cstr(lang) }.map_err(String::from)?;
        let mut opt = Options::default();
        opt.beam = if beam > 0 {
            beam as usize
        } else {
            DEFAULT_BEAM
        };
        opt.low_cpu = low_cpu != 0;
        let arc = Arc::clone(&m.inner);
        // SAFETY: `arc` heap-allocates `Models` at a stable address and is stored
        // in `_models` after `session`, so `session` is always dropped before `arc`.
        let m_static: &'static Models = unsafe { &*Arc::as_ptr(&arc) };
        let session = Session::new(m_static, lang_str, opt)?;
        let resolved_lang = CString::new(session.lang()).unwrap_or_default();
        Ok(BaoAsrSession {
            session,
            out: Vec::new(),
            lang: resolved_lang,
            _models: arc,
        })
    }));
    match res {
        Ok(Ok(s)) => Box::into_raw(Box::new(s)),
        Ok(Err(e)) => {
            unsafe { put_err(&e, err, err_len) };
            ptr::null_mut()
        }
        Err(_) => {
            unsafe { put_err("panic while creating ASR session", err, err_len) };
            ptr::null_mut()
        }
    }
}

/// Feeds 16 kHz mono f32 samples into the live session and returns a JSON array
/// of events owned by `s` (valid until the next call on `s` or `bao_asr_session_free`).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_session_push(
    s: *mut BaoAsrSession,
    pcm: *const f32,
    n: usize,
) -> *const c_char {
    let Some(s) = (unsafe { s.as_mut() }) else {
        return ptr::null();
    };
    let res = catch_unwind(AssertUnwindSafe(|| {
        let ev = s.session.push(unsafe { samples(pcm, n) });
        events_to_json(&ev)
    }));
    match res {
        Ok(json) => put_buf(&mut s.out, &json),
        Err(_) => put_buf(&mut s.out, "[]"),
    }
}

/// Finishes the live session (running the full-context second-pass beam decode,
/// end-of-turn punctuation, and optional `tinypar` formatting) and returns the
/// final JSON events array owned by `s`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_session_finish(s: *mut BaoAsrSession) -> *const c_char {
    let Some(s) = (unsafe { s.as_mut() }) else {
        return ptr::null();
    };
    let res = catch_unwind(AssertUnwindSafe(|| {
        let ev = s.session.finish();
        events_to_json(&ev)
    }));
    match res {
        Ok(json) => put_buf(&mut s.out, &json),
        Err(_) => put_buf(&mut s.out, "[]"),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_session_lang(s: *const BaoAsrSession) -> *const c_char {
    unsafe { s.as_ref() }.map_or(ptr::null(), |s| s.lang.as_ptr())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_session_free(s: *mut BaoAsrSession) {
    if !s.is_null() {
        let _ = catch_unwind(AssertUnwindSafe(|| {
            drop(unsafe { Box::from_raw(s) });
        }));
    }
}

/// Runs a full-context `Transcription` second pass (`beam == 0` uses default 4)
/// over 16 kHz mono f32 audio and returns a heap-allocated JSON array of words
/// (caller must free with `bao_asr_string_free`), or NULL on failure.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_transcribe(
    m: *const BaoAsrModels,
    lang: *const c_char,
    beam: u32,
    pcm: *const f32,
    n: usize,
    err: *mut c_char,
    err_len: usize,
) -> *mut c_char {
    let res = catch_unwind(AssertUnwindSafe(|| -> Result<String, String> {
        let Some(m) = (unsafe { m.as_ref() }) else {
            return Err("null ASR models handle".into());
        };
        let lang_str = unsafe { cstr(lang) }.map_err(String::from)?;
        let beam = if beam > 0 {
            beam as usize
        } else {
            DEFAULT_BEAM
        };
        let mut tr = Transcription::new(&m.inner, lang_str, beam)?;
        let audio = unsafe { samples(pcm, n) };
        let mut all_words = Vec::new();
        for chunk in audio.chunks(80_000) {
            tr.push(chunk);
            while let Some(ws) = tr.next() {
                all_words.extend(ws);
            }
        }
        tr.finish();
        while let Some(ws) = tr.next() {
            all_words.extend(ws);
        }
        let mut o = String::new();
        push_words(&all_words, &mut o);
        Ok(o)
    }));
    match res {
        Ok(Ok(json)) => CString::new(json)
            .map(CString::into_raw)
            .unwrap_or(ptr::null_mut()),
        Ok(Err(e)) => {
            unsafe { put_err(&e, err, err_len) };
            ptr::null_mut()
        }
        Err(_) => {
            unsafe { put_err("panic during transcription", err, err_len) };
            ptr::null_mut()
        }
    }
}

fn finalize_lid(mut model: lid::Model, threads: u32) -> BaoAsrLid {
    let t = if threads == 0 {
        default_threads()
    } else {
        threads
    };
    if t > 1 {
        model.set_threads(t as usize);
    }
    let langs = model
        .languages()
        .iter()
        .map(|s| CString::new(s.as_str()).unwrap_or_default())
        .collect();
    BaoAsrLid {
        model,
        langs,
        threads: t,
    }
}

/// Loads `tinylid.bin` and optional `silero_vad.onnx` from disk paths.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_lid_load_file(
    lid_path: *const c_char,
    vad_path: *const c_char,
    threads: u32,
    err: *mut c_char,
    err_len: usize,
) -> *mut BaoAsrLid {
    let res = catch_unwind(AssertUnwindSafe(|| -> Result<BaoAsrLid, String> {
        let lid_p = unsafe { cstr(lid_path) }.map_err(String::from)?;
        let vad_p = unsafe { cstr(vad_path) }.map_err(String::from)?;
        if lid_p.is_empty() {
            return Err("no tinylid model path".into());
        }
        let mut model = lid::Model::from_file(lid_p).map_err(String::from)?;
        if !vad_p.is_empty() {
            let vad_bytes = std::fs::read(vad_p).map_err(|e| format!("vad file: {e}"))?;
            model.set_vad(&vad_bytes).map_err(String::from)?;
        }
        Ok(finalize_lid(model, threads))
    }));
    match res {
        Ok(Ok(h)) => Box::into_raw(Box::new(h)),
        Ok(Err(e)) => {
            unsafe { put_err(&e, err, err_len) };
            ptr::null_mut()
        }
        Err(_) => {
            unsafe { put_err("panic while loading tinylid model", err, err_len) };
            ptr::null_mut()
        }
    }
}

/// Loads `tinylid.bin` and optional `silero_vad.onnx` from memory buffers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_lid_load_bytes(
    lid_data: *const u8,
    lid_len: usize,
    vad_data: *const u8,
    vad_len: usize,
    threads: u32,
    err: *mut c_char,
    err_len: usize,
) -> *mut BaoAsrLid {
    let res = catch_unwind(AssertUnwindSafe(|| -> Result<BaoAsrLid, String> {
        let lid_b = unsafe { bytes(lid_data, lid_len) }.ok_or("no tinylid model bytes")?;
        let mut model = lid::Model::from_bytes(lid_b).map_err(String::from)?;
        if let Some(vad_b) = unsafe { bytes(vad_data, vad_len) }.filter(|b| !b.is_empty()) {
            model.set_vad(vad_b).map_err(String::from)?;
        }
        Ok(finalize_lid(model, threads))
    }));
    match res {
        Ok(Ok(h)) => Box::into_raw(Box::new(h)),
        Ok(Err(e)) => {
            unsafe { put_err(&e, err, err_len) };
            ptr::null_mut()
        }
        Err(_) => {
            unsafe { put_err("panic while loading tinylid bytes", err, err_len) };
            ptr::null_mut()
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_lid_free(h: *mut BaoAsrLid) {
    if !h.is_null() {
        let _ = catch_unwind(AssertUnwindSafe(|| {
            drop(unsafe { Box::from_raw(h) });
        }));
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_lid_num_languages(h: *const BaoAsrLid) -> u32 {
    unsafe { h.as_ref() }.map_or(0, |h| h.langs.len() as u32)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_lid_language(h: *const BaoAsrLid, i: u32) -> *const c_char {
    unsafe { h.as_ref() }
        .and_then(|h| h.langs.get(i as usize))
        .map_or(ptr::null(), |s| s.as_ptr())
}

/// Extracts only speech segments (via Silero VAD) from 16 kHz mono float audio
/// into `out` (capacity >= `n`). Returns samples written, or -1 if VAD is not
/// loaded or arguments are invalid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_lid_speech(
    h: *const BaoAsrLid,
    audio: *const f32,
    n: usize,
    out: *mut f32,
) -> i64 {
    let res = catch_unwind(AssertUnwindSafe(|| {
        let Some(h) = (unsafe { h.as_ref() }) else {
            return -1i64;
        };
        if n == 0 {
            return if h.model.has_vad() { 0 } else { -1 };
        }
        if audio.is_null() || out.is_null() {
            return -1;
        }
        let input = unsafe { slice::from_raw_parts(audio, n) };
        let Some(ranges) = h.model.speech_ranges(input) else {
            return -1;
        };
        let dst = unsafe { slice::from_raw_parts_mut(out, n) };
        let mut at = 0usize;
        for (s, e) in ranges {
            let len = e.saturating_sub(s);
            if at + len > dst.len() {
                break;
            }
            dst[at..at + len].copy_from_slice(&input[s..e]);
            at += len;
        }
        at as i64
    }));
    res.unwrap_or(-1)
}

/// Predicts language probabilities for mono float audio (`probs_out` has length
/// `bao_asr_lid_num_languages(h)`). Returns 0 on success, -1 on error.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_lid_predict(
    h: *const BaoAsrLid,
    audio: *const f32,
    n: usize,
    sample_rate: u32,
    exact: i32,
    probs_out: *mut f32,
) -> i32 {
    let res = catch_unwind(AssertUnwindSafe(|| {
        let Some(h) = (unsafe { h.as_ref() }) else {
            return -1;
        };
        if probs_out.is_null()
            || (n > 0 && audio.is_null())
            || !(sample_rate == lid::SAMPLE_RATE || lid::RATES.contains(&sample_rate))
        {
            return -1;
        }
        let input = unsafe { samples(audio, n) };
        let mode = if exact != 0 {
            lid::Mode::Exact
        } else {
            lid::Mode::Fast
        };
        let probs = if h.threads > 1 {
            h.model.predict_resampled_parallel(input, sample_rate, mode)
        } else {
            h.model.predict_resampled(input, sample_rate, mode)
        };
        if probs.len() != h.langs.len() {
            return -1;
        }
        unsafe { slice::from_raw_parts_mut(probs_out, probs.len()) }.copy_from_slice(&probs);
        0
    }));
    res.unwrap_or(-1)
}

/// Detects the likeliest spoken language among comma-separated `candidates`
/// (or all languages if NULL/empty) in 16 kHz mono float audio.
/// Returns 1 if detected, 0 if no speech or unknown candidates, -1 on error.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bao_asr_lid_detect(
    h: *const BaoAsrLid,
    audio: *const f32,
    n: usize,
    candidates: *const c_char,
    lang_out: *mut c_char,
    lang_len: usize,
    p_out: *mut f32,
) -> i32 {
    if lang_out.is_null() || lang_len == 0 {
        return -1;
    }
    unsafe { *lang_out = 0 };
    let res = catch_unwind(AssertUnwindSafe(|| {
        let Some(h) = (unsafe { h.as_ref() }) else {
            return -1;
        };
        if n > 0 && audio.is_null() {
            return -1;
        }
        let Ok(list_str) = (unsafe { cstr(candidates) }) else {
            return -1;
        };
        let list: Vec<&str> = list_str
            .split(',')
            .map(str::trim)
            .filter(|c| !c.is_empty())
            .collect();
        let input = unsafe { samples(audio, n) };
        let Some((lang, p)) = h.model.detect(input, &list) else {
            return 0;
        };
        if lang.len() >= lang_len {
            return -1;
        }
        unsafe {
            ptr::copy_nonoverlapping(lang.as_ptr(), lang_out as *mut u8, lang.len());
            *lang_out.add(lang.len()) = 0;
            if !p_out.is_null() {
                *p_out = p;
            }
        }
        1
    }));
    res.unwrap_or(-1)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn version_and_default_threads() {
        assert_eq!(bao_asr_version(), 10);
        let t = bao_asr_default_threads();
        assert!((1..=4).contains(&t));
    }

    #[test]
    fn null_handles_are_safe() {
        unsafe {
            assert_eq!(bao_asr_models_chunk_ms(ptr::null()), 0);
            assert_eq!(bao_asr_models_lang_count(ptr::null()), 0);
            assert!(bao_asr_models_lang(ptr::null(), 0).is_null());
            bao_asr_models_free(ptr::null_mut());

            assert!(bao_asr_session_push(ptr::null_mut(), ptr::null(), 0).is_null());
            assert!(bao_asr_session_finish(ptr::null_mut()).is_null());
            assert!(bao_asr_session_lang(ptr::null()).is_null());
            bao_asr_session_free(ptr::null_mut());

            assert_eq!(bao_asr_lid_num_languages(ptr::null()), 0);
            assert!(bao_asr_lid_language(ptr::null(), 0).is_null());
            assert_eq!(bao_asr_lid_speech(ptr::null(), ptr::null(), 0, ptr::null_mut()), -1);
            assert_eq!(
                bao_asr_lid_predict(ptr::null(), ptr::null(), 0, 16000, 0, ptr::null_mut()),
                -1
            );
            let mut lang_buf = [0 as c_char; 32];
            assert_eq!(
                bao_asr_lid_detect(
                    ptr::null(),
                    ptr::null(),
                    0,
                    ptr::null(),
                    lang_buf.as_mut_ptr(),
                    lang_buf.len(),
                    ptr::null_mut(),
                ),
                -1
            );
            bao_asr_lid_free(ptr::null_mut());
            bao_asr_string_free(ptr::null_mut());
        }
    }

    #[test]
    fn invalid_model_bytes_and_paths_report_errors() {
        let mut err = [0 as c_char; 256];
        let bad = b"not a valid tinyasr model";
        unsafe {
            let m = bao_asr_models_load_bytes(
                bad.as_ptr(),
                bad.len(),
                bad.as_ptr(),
                bad.len(),
                ptr::null(),
                0,
                1,
                err.as_mut_ptr(),
                err.len(),
            );
            assert!(m.is_null());
            let msg = CStr::from_ptr(err.as_ptr()).to_str().unwrap();
            assert!(!msg.is_empty());

            err.fill(0);
            let missing = CString::new("/nonexistent/bao_asr/model.tzf").unwrap();
            let m2 = bao_asr_models_load_file(
                missing.as_ptr(),
                missing.as_ptr(),
                ptr::null(),
                1,
                err.as_mut_ptr(),
                err.len(),
            );
            assert!(m2.is_null());
            let msg2 = CStr::from_ptr(err.as_ptr()).to_str().unwrap();
            assert!(!msg2.is_empty());

            err.fill(0);
            let lid = bao_asr_lid_load_bytes(
                bad.as_ptr(),
                bad.len(),
                ptr::null(),
                0,
                1,
                err.as_mut_ptr(),
                err.len(),
            );
            assert!(lid.is_null());
            let msg3 = CStr::from_ptr(err.as_ptr()).to_str().unwrap();
            assert!(!msg3.is_empty());

            err.fill(0);
            let s = bao_asr_session_new(
                ptr::null(),
                CString::new("en").unwrap().as_ptr(),
                4,
                0,
                err.as_mut_ptr(),
                err.len(),
            );
            assert!(s.is_null());
            let msg4 = CStr::from_ptr(err.as_ptr()).to_str().unwrap();
            assert!(msg4.contains("null"));
        }
    }

    #[test]
    fn events_json_escapes_and_formats_all_variants() {
        let ev = [
            Event::Commit(vec![Word {
                text: "你好\"\\\n\t".into(),
                start: 0.0,
                end: 1.236,
                join: true,
            }]),
            Event::Partial {
                open: vec![Word {
                    text: "Hello,".into(),
                    start: 1.25,
                    end: 1.5,
                    join: false,
                }],
                tail: vec![Word {
                    text: "world".into(),
                    start: 1.5,
                    end: 1.8,
                    join: false,
                }],
            },
            Event::Replace(vec![Word {
                text: "\n\n".into(),
                start: 1.8,
                end: 1.8,
                join: true,
            }]),
            Event::Eou {
                at: 2.344,
                p: 0.9126,
            },
        ];
        let got = events_to_json(&ev);
        assert_eq!(
            got,
            r#"[{"type":"commit","words":[{"text":"你好\"\\\n\t","start":0.00,"end":1.24,"join":true}]},{"type":"partial","open":[{"text":"Hello,","start":1.25,"end":1.50}],"tail":[{"text":"world","start":1.50,"end":1.80}]},{"type":"replace","words":[{"text":"\n\n","start":1.80,"end":1.80,"join":true}]},{"type":"eou","at":2.34,"p":0.913}]"#
        );
    }
}
