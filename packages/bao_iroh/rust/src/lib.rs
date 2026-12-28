//! BaoCode's link transport for Dart: iroh endpoints, their connections,
//! and the framed streams on them, behind a small C interface.
//!
//! Dart holds integer handles; the objects are kept here. A call that
//! takes time is given a request number, and finishes by calling the
//! callback given to [bi_init] once, on some thread, with that number:
//! `status` [OK] (and `value`, a new handle where there is one, and `data`,
//! JSON or a message's bytes), [ERR] (`data`, what went wrong) or [END]
//! (the thing waited on is gone: `data`, why). `data` is this library's:
//! Dart copies it and gives it back with [bi_free].
//!
//! [bi_init] again (a hot restart) forgets every object, and calls for
//! what the old callback asked never come.

#![allow(clippy::missing_safety_doc)]

mod adaptive_cc;
#[cfg(any(target_os = "android", test))]
mod dns;
mod frame;
mod frame_v3;
mod log;
#[cfg(test)]
mod netbench;
mod path_selector;
mod session_cache;

use std::{
    collections::{HashMap, HashSet},
    net::{Ipv4Addr, Ipv6Addr, SocketAddr, SocketAddrV4, SocketAddrV6},
    panic::AssertUnwindSafe,
    sync::{
        Arc, LazyLock, Mutex, OnceLock,
        atomic::{AtomicBool, AtomicI64, Ordering},
    },
    time::Duration,
};

use futures_util::{FutureExt, StreamExt};
use iroh::{
    Endpoint, EndpointAddr, PublicKey, RelayConfig, RelayMap, RelayMode, RelayUrl, SecretKey,
    TransportAddr, Watcher,
    endpoint::{
        BindOpts, Connection, ConnectionError, IdleTimeout, IncomingZeroRttConnection,
        NetReportConfig, OutgoingZeroRttConnection, PortmapperConfig, QuicTransportConfig,
        ReadExactError, RecvStream, SendStream, VarInt, ZeroRttStatus, presets,
    },
};
use serde::Deserialize;
use serde_json::{Value, json};
use tokio::sync::{mpsc, oneshot, watch};

/// Done: `value` and `data` as the call says.
pub const OK: i32 = 0;
/// Failed: `data` says why.
pub const ERR: i32 = 1;
/// What was waited on is gone (closed, finished): `data` says why.
pub const END: i32 = 2;
/// Not an answer: a line for the log (`req` 0).
pub const LOG: i32 = 3;

/// How a call is answered (see the module's doc).
pub type Callback = extern "C" fn(req: i64, status: i32, data: *mut u8, len: usize, value: i64);

/// Bounded outbound queue high-water mark per stream.
const STREAM_OUT_CAPACITY: usize = 256;

/// Write chunk size so priority changes and resets take effect promptly even
/// while sending multi-megabyte messages.
const WRITE_CHUNK_SIZE: usize = 64 * 1024;

/// Default read buffer size for raw byte streams when `max_len == 0`.
const DEFAULT_RAW_READ_LEN: usize = 64 * 1024;
/// Upper bound on a single raw byte stream read allocation.
const MAX_RAW_READ_LEN: usize = 4 << 20;

/// Tuned QUIC defaults (see #1711 and #1130).
const TUNED_INITIAL_RTT: Duration = Duration::from_millis(120);
const TUNED_MAX_CONCURRENT_BIDI_STREAMS: u32 = 512;

/// Maximum unauthenticated inbound connections allowed to await handshake
/// completion concurrently when `enable_0rtt` is enabled.
const MAX_PENDING_INCOMING_HANDSHAKES: usize = 64;
const INCOMING_HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(20);

#[derive(Clone)]
enum Obj {
    Endpoint(Arc<EndpointObj>),
    Connection(Arc<ConnectionObj>),
    Stream(Arc<StreamObj>),
    StreamV3(Arc<StreamV3Obj>),
    RawStream(Arc<RawStreamObj>),
}

struct EndpointObj {
    endpoint: Endpoint,
    alpn: Vec<u8>,
    relays: Vec<RelayUrl>,
    path_selector: Arc<path_selector::BaoPathSelector>,
    session_cache: session_cache::SessionCacheInfo,
    #[allow(dead_code)]
    enable_0rtt: bool,
    /// Connections handshaken (or in incoming 0-RTT when enabled).
    incoming: tokio::sync::Mutex<mpsc::UnboundedReceiver<Arc<ConnectionObj>>>,
    /// What [endpoint_info] says, and how many times that changed: kept
    /// so by [watch_info], waited on by [bi_endpoint_watch].
    info: watch::Receiver<(i64, Value)>,
}

/// Underlying QUIC connection handle supporting 1-RTT, outgoing 0-RTT, and
/// incoming 0-RTT states.
#[derive(Clone)]
enum ConnInner {
    Completed(Connection),
    Outgoing0Rtt(OutgoingZeroRttConnection),
    Incoming0Rtt(IncomingZeroRttConnection),
}

impl ConnInner {
    fn open_bi(&self) -> impl Future<Output = Result<(SendStream, RecvStream), ConnectionError>> {
        match self {
            Self::Completed(c) => c.open_bi(),
            Self::Outgoing0Rtt(c) => c.open_bi(),
            Self::Incoming0Rtt(c) => c.open_bi(),
        }
    }

    fn accept_bi(&self) -> impl Future<Output = Result<(SendStream, RecvStream), ConnectionError>> {
        match self {
            Self::Completed(c) => c.accept_bi(),
            Self::Outgoing0Rtt(c) => c.accept_bi(),
            Self::Incoming0Rtt(c) => c.accept_bi(),
        }
    }

    fn close(&self, code: VarInt, reason: &[u8]) {
        match self {
            Self::Completed(c) => c.close(code, reason),
            Self::Outgoing0Rtt(c) => c.close(code, reason),
            Self::Incoming0Rtt(c) => c.close(code, reason),
        }
    }

    fn closed_reason_future(&self) -> futures_util::future::BoxFuture<'static, String> {
        match self {
            Self::Completed(c) => {
                let c = c.clone();
                Box::pin(async move { c.closed().await.to_string() })
            }
            Self::Outgoing0Rtt(c) => {
                let c = c.clone();
                Box::pin(async move { c.closed().await.to_string() })
            }
            Self::Incoming0Rtt(c) => {
                let c = c.clone();
                Box::pin(async move { c.closed().await.to_string() })
            }
        }
    }

    fn stats(&self) -> iroh::endpoint::ConnectionStats {
        match self {
            Self::Completed(c) => c.stats(),
            Self::Outgoing0Rtt(c) => c.stats(),
            Self::Incoming0Rtt(c) => c.stats(),
        }
    }

    fn remote_id_opt(&self) -> Option<PublicKey> {
        match self {
            Self::Completed(c) => Some(c.remote_id()),
            Self::Outgoing0Rtt(c) => c.remote_id().ok(),
            Self::Incoming0Rtt(c) => c.remote_id().ok(),
        }
    }

    fn alpn_opt(&self) -> Option<Vec<u8>> {
        match self {
            Self::Completed(c) => Some(c.alpn().to_vec()),
            Self::Outgoing0Rtt(c) => c.alpn(),
            Self::Incoming0Rtt(c) => c.alpn(),
        }
    }
}

#[derive(Clone)]
enum HandshakeState {
    Pending,
    Completed1Rtt(Connection),
    ZeroRttAccepted(Connection),
    ZeroRttRejected(Connection),
    Failed(String),
}

impl HandshakeState {
    fn status_str(&self) -> &'static str {
        match self {
            Self::Pending => "pending",
            Self::Completed1Rtt(_) => "completed1Rtt",
            Self::ZeroRttAccepted(_) => "accepted",
            Self::ZeroRttRejected(_) => "rejected",
            Self::Failed(_) => "failed",
        }
    }

    fn is_pending(&self) -> bool {
        matches!(self, Self::Pending)
    }

    fn completed_conn(&self) -> Option<&Connection> {
        match self {
            Self::Completed1Rtt(c) | Self::ZeroRttAccepted(c) | Self::ZeroRttRejected(c) => Some(c),
            Self::Pending | Self::Failed(_) => None,
        }
    }
}

type EarlyStreamTuple = (SendStream, RecvStream, bool);

struct ConnectionObj {
    inner: ConnInner,
    confirmed: watch::Receiver<HandshakeState>,
    zero_rtt_attempted: bool,
    /// Set to `true` when the server observes at least one incoming stream
    /// flagged by the TLS/QUIC stack as 0-RTT (`recv.is_0rtt() == true`).
    saw_early_data_stream: Arc<AtomicBool>,
    /// Bounded buffer (at most 1 pre-captured stream) populated by the
    /// `accepted_0rtt` watcher while the TLS handshake is still in progress so
    /// fast LAN/loopback handshakes do not lose the arrival-time `is_0rtt()`.
    early_streams: Arc<Mutex<Option<EarlyStreamTuple>>>,
    early_ready: Arc<tokio::sync::Notify>,
    path_selector: Arc<path_selector::BaoPathSelector>,
    /// Whether `hold_open` is permitted for this connection.
    hold_open_allowed: Arc<AtomicBool>,
    /// Ensures `hold_open` is spawned at most once per connection.
    hold_open_started: AtomicBool,
    /// Present for accepted connections so `hold_open` can be enabled later
    /// (after authentication).
    accept_ctx: Option<(Endpoint, Connected)>,
}

impl ConnectionObj {
    fn outbound(
        connection: Connection,
        path_selector: Arc<path_selector::BaoPathSelector>,
    ) -> Arc<Self> {
        let (_, confirmed) = watch::channel(HandshakeState::Completed1Rtt(connection.clone()));
        Arc::new(Self {
            inner: ConnInner::Completed(connection),
            confirmed,
            zero_rtt_attempted: false,
            saw_early_data_stream: Arc::new(AtomicBool::new(false)),
            early_streams: Arc::new(Mutex::new(None)),
            early_ready: Arc::new(tokio::sync::Notify::new()),
            path_selector,
            hold_open_allowed: Arc::new(AtomicBool::new(false)),
            hold_open_started: AtomicBool::new(false),
            accept_ctx: None,
        })
    }

    fn outbound_0rtt(
        connection: OutgoingZeroRttConnection,
        path_selector: Arc<path_selector::BaoPathSelector>,
    ) -> Arc<Self> {
        let (tx, confirmed) = watch::channel(HandshakeState::Pending);
        let obj = Arc::new(Self {
            inner: ConnInner::Outgoing0Rtt(connection.clone()),
            confirmed,
            zero_rtt_attempted: true,
            saw_early_data_stream: Arc::new(AtomicBool::new(false)),
            early_streams: Arc::new(Mutex::new(None)),
            early_ready: Arc::new(tokio::sync::Notify::new()),
            path_selector,
            hold_open_allowed: Arc::new(AtomicBool::new(false)),
            hold_open_started: AtomicBool::new(false),
            accept_ctx: None,
        });
        runtime().spawn(async move {
            let next = match connection.handshake_completed().await {
                Ok(ZeroRttStatus::Accepted(conn)) => HandshakeState::ZeroRttAccepted(conn),
                Ok(ZeroRttStatus::Rejected(conn)) => HandshakeState::ZeroRttRejected(conn),
                Err(e) => HandshakeState::Failed(e.to_string()),
            };
            tx.send_replace(next);
        });
        obj
    }

    fn accepted(
        connection: Connection,
        endpoint: Endpoint,
        connected: Connected,
        path_selector: Arc<path_selector::BaoPathSelector>,
        allow_hold_open: bool,
    ) -> Arc<Self> {
        let (_, confirmed) = watch::channel(HandshakeState::Completed1Rtt(connection.clone()));
        let obj = Arc::new(Self {
            inner: ConnInner::Completed(connection),
            confirmed,
            zero_rtt_attempted: false,
            saw_early_data_stream: Arc::new(AtomicBool::new(false)),
            early_streams: Arc::new(Mutex::new(None)),
            early_ready: Arc::new(tokio::sync::Notify::new()),
            path_selector,
            hold_open_allowed: Arc::new(AtomicBool::new(allow_hold_open)),
            hold_open_started: AtomicBool::new(false),
            accept_ctx: Some((endpoint, connected)),
        });
        if allow_hold_open {
            obj.ensure_hold_open_started();
        }
        obj
    }

    fn accepted_0rtt(
        connection: IncomingZeroRttConnection,
        endpoint: Endpoint,
        connected: Connected,
        path_selector: Arc<path_selector::BaoPathSelector>,
        allow_hold_open: bool,
        handshake_permit: tokio::sync::OwnedSemaphorePermit,
    ) -> (Arc<Self>, impl Future<Output = ()> + Send + 'static) {
        let (tx, confirmed) = watch::channel(HandshakeState::Pending);
        let saw_early_data_stream = Arc::new(AtomicBool::new(false));
        let early_streams = Arc::new(Mutex::new(None));
        let early_ready = Arc::new(tokio::sync::Notify::new());
        let obj = Arc::new(Self {
            inner: ConnInner::Incoming0Rtt(connection.clone()),
            confirmed,
            // Server cannot know whether a peer sent 0-RTT early data until a
            // stream arrives with `recv.is_0rtt() == true`.
            zero_rtt_attempted: false,
            saw_early_data_stream: saw_early_data_stream.clone(),
            early_streams: early_streams.clone(),
            early_ready: early_ready.clone(),
            path_selector,
            hold_open_allowed: Arc::new(AtomicBool::new(allow_hold_open)),
            hold_open_started: AtomicBool::new(false),
            accept_ctx: Some((endpoint, connected)),
        });
        let obj_weak = Arc::downgrade(&obj);
        let fut = async move {
            let _permit = handshake_permit;
            let deadline = tokio::time::sleep(INCOMING_HANDSHAKE_TIMEOUT);
            tokio::pin!(deadline);
            let handshake = connection.handshake_completed();
            tokio::pin!(handshake);
            let mut captured = false;
            let next = loop {
                tokio::select! {
                    biased;
                    stream = connection.accept_bi(), if !captured => {
                        captured = true;
                        if let Ok((send, recv)) = stream {
                            let is_early = recv.is_0rtt();
                            if is_early {
                                saw_early_data_stream.store(true, Ordering::Release);
                            }
                            *early_streams.lock().unwrap_or_else(|e| e.into_inner()) =
                                Some((send, recv, is_early));
                            early_ready.notify_one();
                        }
                    }
                    res = &mut handshake => {
                        break match res {
                            Ok(conn) => {
                                if saw_early_data_stream.load(Ordering::Acquire) {
                                    HandshakeState::ZeroRttAccepted(conn)
                                } else {
                                    HandshakeState::Completed1Rtt(conn)
                                }
                            }
                            Err(e) => HandshakeState::Failed(e.to_string()),
                        };
                    }
                    _ = &mut deadline => {
                        connection.close(VarInt::from_u32(0), b"handshake timeout");
                        break HandshakeState::Failed("handshake timed out".into());
                    }
                }
            };
            tx.send_replace(next);
            if let Some(obj) = obj_weak.upgrade()
                && obj.completed_connection().is_some()
                && obj.hold_open_allowed.load(Ordering::Acquire)
            {
                obj.ensure_hold_open_started();
            }
        };
        (obj, fut)
    }

    async fn accept_bi_with_early(
        &self,
    ) -> Result<(SendStream, RecvStream, bool), ConnectionError> {
        loop {
            let notified = self.early_ready.notified();
            if let Some(item) = self
                .early_streams
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .take()
            {
                self.record_accepted_stream(item.2);
                return Ok(item);
            }
            tokio::select! {
                _ = notified => continue,
                res = self.inner.accept_bi() => {
                    let (send, recv) = res?;
                    let is_early = recv.is_0rtt();
                    self.record_accepted_stream(is_early);
                    return Ok((send, recv, is_early));
                }
            }
        }
    }

    fn record_accepted_stream(&self, is_early_data: bool) {
        if is_early_data {
            self.saw_early_data_stream.store(true, Ordering::Release);
        }
    }

    fn is_zero_rtt_attempted(&self) -> bool {
        self.zero_rtt_attempted || self.saw_early_data_stream.load(Ordering::Acquire)
    }

    fn completed_connection(&self) -> Option<Connection> {
        self.confirmed.borrow().completed_conn().cloned()
    }

    fn ensure_hold_open_started(&self) {
        let Some((endpoint, connected)) = self.accept_ctx.as_ref() else {
            return;
        };
        let Some(conn) = self.completed_connection() else {
            return;
        };
        if self.hold_open_started.swap(true, Ordering::AcqRel) {
            return;
        }
        let alpn = conn.alpn().to_vec();
        runtime().spawn(hold_open(
            endpoint.clone(),
            alpn,
            connected.clone(),
            self.hold_open_allowed.clone(),
            &conn,
        ));
    }

    fn set_hold_open(&self, enabled: bool) -> bool {
        if self.accept_ctx.is_none() {
            return false;
        }
        self.hold_open_allowed.store(enabled, Ordering::Release);
        if enabled {
            self.ensure_hold_open_started();
        }
        true
    }

    fn remote_hex(&self) -> String {
        if let Some(c) = self.completed_connection() {
            return hex(c.remote_id().as_bytes());
        }
        self.inner
            .remote_id_opt()
            .map(|id| hex(id.as_bytes()))
            .unwrap_or_default()
    }

    fn alpn_string(&self) -> String {
        if let Some(c) = self.completed_connection() {
            return String::from_utf8_lossy(c.alpn()).into_owned();
        }
        self.inner
            .alpn_opt()
            .map(|a| String::from_utf8_lossy(&a).into_owned())
            .unwrap_or_default()
    }

    fn is_early_data(&self) -> bool {
        self.confirmed.borrow().is_pending()
    }
}

/// Strictly-ordered outbound sender that never blocks leaf FFI calls.
///
/// Fast path uses `mpsc::Sender::try_send` against the bounded channel
/// (`STREAM_OUT_CAPACITY`). When the hot queue is momentarily full, overflow
/// items are chained via `oneshot` tickets to preserve strict FIFO order
/// without blocking Dart's isolate thread or dropping frames; once the last
/// overflow ticket closes, `tail` is cleared by `try_recv()` and calls return
/// to the zero-spawn fast path. Note that because leaf FFI calls cannot await
/// backpressure, producers that ignore returned Dart `Future`s can still queue
/// overflow items in memory.
struct OrderedOut<T: Send + 'static> {
    tx: mpsc::Sender<T>,
    tail: Mutex<Option<oneshot::Receiver<()>>>,
    reset: watch::Receiver<bool>,
}

impl<T: Send + 'static> OrderedOut<T> {
    fn new(tx: mpsc::Sender<T>, reset: watch::Receiver<bool>) -> Self {
        Self {
            tx,
            tail: Mutex::new(None),
            reset,
        }
    }

    fn enqueue(&self, item: T, on_closed: impl FnOnce(T) + Send + 'static) {
        let mut tail = self.tail.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(rx) = tail.as_mut()
            && matches!(rx.try_recv(), Err(oneshot::error::TryRecvError::Closed))
        {
            *tail = None;
        }
        if tail.is_none() {
            match self.tx.try_send(item) {
                Ok(()) => return,
                Err(mpsc::error::TrySendError::Closed(item)) => {
                    drop(tail);
                    on_closed(item);
                    return;
                }
                Err(mpsc::error::TrySendError::Full(item)) => {
                    let (done_tx, done_rx) = oneshot::channel();
                    *tail = Some(done_rx);
                    drop(tail);
                    let tx = self.tx.clone();
                    let mut reset = self.reset.clone();
                    runtime().spawn(async move {
                        let send = tokio::select! {
                            biased;
                            _ = reset_asked(&mut reset) => Err(item),
                            res = tx.reserve() => match res {
                                Ok(permit) => {
                                    permit.send(item);
                                    Ok(())
                                }
                                Err(_) => Err(item),
                            },
                        };
                        drop(done_tx);
                        if let Err(item) = send {
                            on_closed(item);
                        }
                    });
                    return;
                }
            }
        }
        let (done_tx, done_rx) = oneshot::channel();
        let prev = tail.replace(done_rx);
        drop(tail);
        let tx = self.tx.clone();
        let mut reset = self.reset.clone();
        runtime().spawn(async move {
            if let Some(prev) = prev {
                tokio::select! {
                    biased;
                    _ = reset_asked(&mut reset) => {
                        drop(done_tx);
                        on_closed(item);
                        return;
                    }
                    _ = prev => {}
                }
            }
            let send = tokio::select! {
                biased;
                _ = reset_asked(&mut reset) => Err(item),
                res = tx.reserve() => match res {
                    Ok(permit) => {
                        permit.send(item);
                        Ok(())
                    }
                    Err(_) => Err(item),
                },
            };
            drop(done_tx);
            if let Err(item) = send {
                on_closed(item);
            }
        });
    }
}

struct StreamObj {
    /// What is to be written, in the order asked: one task writes it.
    out: OrderedOut<Out>,
    recv: tokio::sync::Mutex<RecvStream>,
    /// Set: a read under way, or asked for, gives up.
    stop_reading: watch::Sender<bool>,
    /// Set: what is not written yet is given up, and the stream reset.
    reset: watch::Sender<bool>,
    /// Desired QUIC send stream priority (applied by `write_loop`).
    priority: watch::Sender<i32>,
}

struct StreamV3Obj {
    out: OrderedOut<OutV3>,
    recv: tokio::sync::Mutex<RecvStream>,
    stop_reading: watch::Sender<bool>,
    reset: watch::Sender<bool>,
    priority: watch::Sender<i32>,
    /// TLS-authoritative 0-RTT status reported by `noq::RecvStream::is_0rtt()`.
    is_early_data: bool,
}

struct RawStreamObj {
    out: OrderedOut<RawOut>,
    recv: tokio::sync::Mutex<RecvStream>,
    stop_reading: watch::Sender<bool>,
    reset: watch::Sender<bool>,
    priority: watch::Sender<i32>,
}

/// A message to write (and the call to answer once written), or the end.
enum Out {
    Message(Vec<u8>, i64, u64),
    RawMessage(Vec<u8>, i64, u64),
    Finish(i64, u64),
}

/// A Protocol v3 framed message with caller-specified extra flags.
enum OutV3 {
    Message(Vec<u8>, u8, i64, u64),
    RawMessage(Vec<u8>, u8, i64, u64),
    Finish(i64, u64),
}

enum RawOut {
    Bytes(Vec<u8>, i64, u64),
    Finish(i64, u64),
}

impl Out {
    fn req(self) -> (i64, u64) {
        match self {
            Out::Message(_, req, generation)
            | Out::RawMessage(_, req, generation)
            | Out::Finish(req, generation) => (req, generation),
        }
    }
}

impl OutV3 {
    fn req(self) -> (i64, u64) {
        match self {
            OutV3::Message(_, _, req, generation)
            | OutV3::RawMessage(_, _, req, generation)
            | OutV3::Finish(req, generation) => (req, generation),
        }
    }
}

impl RawOut {
    fn req(self) -> (i64, u64) {
        match self {
            RawOut::Bytes(_, req, generation) | RawOut::Finish(req, generation) => {
                (req, generation)
            }
        }
    }
}

struct Shared {
    generation: u64,
    callback: Option<Callback>,
    objects: HashMap<i64, Obj>,
}

static SHARED: LazyLock<Mutex<Shared>> = LazyLock::new(|| {
    Mutex::new(Shared {
        generation: 0,
        callback: None,
        objects: HashMap::new(),
    })
});

static NEXT_HANDLE: AtomicI64 = AtomicI64::new(1);

fn shared() -> std::sync::MutexGuard<'static, Shared> {
    SHARED.lock().unwrap_or_else(|e| e.into_inner())
}

fn worker_threads() -> usize {
    std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(2)
        .clamp(2, 8)
}

fn runtime() -> &'static tokio::runtime::Runtime {
    static RUNTIME: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(worker_threads())
            .thread_name("bao-iroh")
            .enable_all()
            .build()
            .expect("a tokio runtime")
    })
}

fn generation() -> u64 {
    shared().generation
}

/// Hands [data] to Dart, unless the callback it was asked under is gone.
fn deliver(generation: u64, req: i64, status: i32, data: Vec<u8>, value: i64) {
    let callback = {
        let shared = shared();
        if shared.generation != generation {
            return;
        }
        shared.callback
    };
    let Some(callback) = callback else { return };
    let (ptr, len) = leak(data);
    callback(req, status, ptr, len, value);
}

pub(crate) fn log_line(line: String) {
    let generation = generation();
    deliver(generation, 0, LOG, line.into_bytes(), 0);
}

fn leak(data: Vec<u8>) -> (*mut u8, usize) {
    if data.is_empty() {
        return (std::ptr::null_mut(), 0);
    }
    let boxed = data.into_boxed_slice();
    let len = boxed.len();
    (Box::into_raw(boxed) as *mut u8, len)
}

/// How a call ends, when not done.
#[derive(Debug)]
enum Fail {
    Err(String),
    End(String),
}

type Done = Result<(Vec<u8>, i64), Fail>;

/// Runs [work] for [req]; its outcome goes to Dart.
fn spawn<F>(req: i64, work: F)
where
    F: Future<Output = Done> + Send + 'static,
{
    let generation = generation();
    runtime().spawn(async move {
        match AssertUnwindSafe(work).catch_unwind().await {
            Ok(done) => answer(generation, req, done),
            Err(_) => deliver(generation, req, ERR, b"panicked".to_vec(), 0),
        }
    });
}

/// Keeps [obj], if asked for under the callback there is now.
fn keep(generation: u64, obj: Obj) -> Option<i64> {
    let mut shared = shared();
    if shared.generation != generation {
        return None;
    }
    let handle = NEXT_HANDLE.fetch_add(1, Ordering::Relaxed);
    shared.objects.insert(handle, obj);
    Some(handle)
}

fn get(handle: i64) -> Option<Obj> {
    shared().objects.get(&handle).cloned()
}

fn endpoint_of(handle: i64) -> Result<Arc<EndpointObj>, Fail> {
    match get(handle) {
        Some(Obj::Endpoint(endpoint)) => Ok(endpoint),
        _ => Err(Fail::End("no such endpoint".into())),
    }
}

fn connection_obj_of(handle: i64) -> Result<Arc<ConnectionObj>, Fail> {
    match get(handle) {
        Some(Obj::Connection(connection)) => Ok(connection),
        _ => Err(Fail::End("no such connection".into())),
    }
}

fn stream_of(handle: i64) -> Result<Arc<StreamObj>, Fail> {
    match get(handle) {
        Some(Obj::Stream(stream)) => Ok(stream),
        _ => Err(Fail::End("no such stream".into())),
    }
}

fn stream_v3_of(handle: i64) -> Result<Arc<StreamV3Obj>, Fail> {
    match get(handle) {
        Some(Obj::StreamV3(stream)) => Ok(stream),
        _ => Err(Fail::End("no such v3 stream".into())),
    }
}

fn raw_stream_of(handle: i64) -> Result<Arc<RawStreamObj>, Fail> {
    match get(handle) {
        Some(Obj::RawStream(stream)) => Ok(stream),
        _ => Err(Fail::End("no such stream".into())),
    }
}

unsafe fn bytes<'a>(ptr: *const u8, len: usize) -> &'a [u8] {
    if ptr.is_null() || len == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(ptr, len) }
    }
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn unhex32(text: &str) -> Result<[u8; 32], Fail> {
    let text = text.trim();
    if text.len() != 64 {
        return Err(Fail::Err(format!("not a key: {text}")));
    }
    let mut out = [0u8; 32];
    for (i, byte) in out.iter_mut().enumerate() {
        *byte = u8::from_str_radix(&text[i * 2..i * 2 + 2], 16)
            .map_err(|_| Fail::Err(format!("not a key: {text}")))?;
    }
    Ok(out)
}

fn json_bytes(value: Value) -> Vec<u8> {
    serde_json::to_vec(&value).unwrap_or_default()
}

fn err<E: std::fmt::Display>(e: E) -> Fail {
    Fail::Err(e.to_string())
}

// --- Setup ----------------------------------------------------------------------

/// Takes [callback] for every answer from now on; what was kept before is
/// let go (its endpoints closed). 0.
#[unsafe(no_mangle)]
pub extern "C" fn bi_init(callback: Callback) -> i32 {
    log::install();
    let old = {
        let mut shared = shared();
        shared.generation += 1;
        shared.callback = Some(callback);
        std::mem::take(&mut shared.objects)
    };
    for obj in old.into_values() {
        if let Obj::Endpoint(endpoint) = obj {
            runtime().spawn(async move { endpoint.endpoint.close().await });
        }
    }
    0
}

/// Gives back what a callback was given.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bi_free(data: *mut u8, len: usize) {
    if data.is_null() || len == 0 {
        return;
    }
    drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(data, len)) });
}

/// Forgets [handle]: an endpoint or a connection is closed; a stream's read
/// under way ends, and what is not finished of it is let go.
#[unsafe(no_mangle)]
pub extern "C" fn bi_release(handle: i64) {
    let obj = shared().objects.remove(&handle);
    match obj {
        Some(Obj::Endpoint(endpoint)) => {
            runtime().spawn(async move { endpoint.endpoint.close().await });
        }
        // Calls still under way keep it: closed, it is let go with them.
        Some(Obj::Connection(obj)) => obj.inner.close(VarInt::from_u32(0), b"released"),
        // Written to the end, then finished: only the reading stops.
        Some(Obj::Stream(stream)) => {
            stream.stop_reading.send_replace(true);
        }
        Some(Obj::StreamV3(stream)) => {
            stream.stop_reading.send_replace(true);
        }
        Some(Obj::RawStream(stream)) => {
            stream.stop_reading.send_replace(true);
        }
        None => {}
    }
}

// --- Endpoints --------------------------------------------------------------------

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct BindConfig {
    /// Legacy single ALPN string (used when `alpns` is absent or empty).
    #[serde(default)]
    alpn: String,
    /// Optional list of ALPNs to advertise and accept (preferred over `alpn`).
    #[serde(default)]
    alpns: Option<Vec<String>>,
    /// Optional HTTP/HTTPS/SOCKS5 proxy URL forwarded to `Endpoint::builder().proxy_url(...)`.
    #[serde(default)]
    proxy_url: Option<String>,
    /// Whether accepted connections immediately register `hold_open` NAT keepalive
    /// probes on timeout. Defaults to `true` for backward compatibility; set `false`
    /// to delay enabling until after peer authentication via `bi_connection_set_hold_open`.
    #[serde(default = "yes")]
    hold_open: bool,
    /// Enable QUIC 0-RTT early data on accepted connections (`accept().into_0rtt()`).
    /// Defaults to `false` to preserve legacy `baocode/link/2` behavior.
    #[serde(default, rename = "enable0Rtt")]
    enable_0rtt: bool,
    /// Optional path for persistent TLS 0-RTT ticket cache configuration.
    /// Note: `iroh 1.4.1` keeps `TlsConfig.session_store` private, so tickets
    /// currently stay in-memory per `Endpoint` (see `session_cache.rs`).
    #[serde(default)]
    session_cache_path: Option<String>,
    #[serde(default)]
    relays: Vec<String>,
    /// The UDP port wanted (both IPv4 and IPv6); any free one if taken, or 0.
    #[serde(default)]
    port: u16,
    /// [port] alone: fail when it is taken, rather than take any other.
    /// A direct-only desktop needs the port it told its phones.
    #[serde(default)]
    strict_port: bool,
    /// Direct connections (UDP); off, only relays (under test).
    #[serde(default = "yes")]
    ip: bool,
    /// Automatic port mapping (UPnP / NAT-PMP / PCP).
    #[serde(default = "yes")]
    portmap: bool,
    /// Static external socket addresses (`ip:port`, `[ip6]:port`) advertised by
    /// this endpoint alongside discovered addresses.
    #[serde(default)]
    external_addrs: Vec<String>,
    /// Optional allowlist of direct IP `SocketAddr`s permitted by
    /// [`path_selector::BaoPathSelector`] (used for strict proxy routing and
    /// deterministic `NetBench` testing). Empty means all valid direct IPs.
    #[serde(default)]
    allowed_direct_addrs: Vec<String>,
    /// Takes connections ([bi_endpoint_accept]).
    #[serde(default)]
    accept: bool,
    #[serde(default = "keep_alive")]
    keep_alive_ms: u64,
    #[serde(default = "idle_timeout")]
    idle_timeout_ms: u64,
}

fn effective_alpns(config: &BindConfig) -> Result<Vec<Vec<u8>>, Fail> {
    let mut out = Vec::new();
    let mut seen = HashSet::new();
    if let Some(list) = config.alpns.as_ref() {
        for raw in list {
            let trimmed = raw.trim();
            if !trimmed.is_empty() && seen.insert(trimmed.to_string()) {
                out.push(trimmed.as_bytes().to_vec());
            }
        }
    }
    if out.is_empty() {
        let legacy = config.alpn.trim();
        if !legacy.is_empty() {
            out.push(legacy.as_bytes().to_vec());
        }
    }
    if out.is_empty() {
        return Err(Fail::Err("no alpn configured".into()));
    }
    Ok(out)
}

fn parse_proxy_url(raw: &str) -> Result<url::Url, Fail> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(Fail::Err("empty proxyUrl".into()));
    }
    let Some((_, after_scheme)) = trimmed.split_once("://") else {
        return Err(Fail::Err("proxyUrl missing scheme".into()));
    };
    if after_scheme.is_empty() || after_scheme.starts_with('/') || after_scheme.starts_with(':') {
        return Err(Fail::Err("proxyUrl missing host".into()));
    }
    let url = url::Url::parse(trimmed).map_err(|e| Fail::Err(format!("invalid proxyUrl: {e}")))?;
    match url.scheme() {
        // `iroh-relay 1.4.1` supports HTTP/HTTPS CONNECT proxies only.
        "http" | "https" => {}
        other => {
            return Err(Fail::Err(format!("unsupported proxyUrl scheme: {other}")));
        }
    }
    if url.host_str().is_none() {
        return Err(Fail::Err("proxyUrl missing host".into()));
    }
    Ok(url)
}

fn yes() -> bool {
    true
}
fn keep_alive() -> u64 {
    5_000
}
fn idle_timeout() -> u64 {
    20_000
}

/// Binds an endpoint as the 32 bytes at [secret] (an ed25519 key's seed),
/// configured as the JSON at [config] (see [BindConfig]). Answered with
/// its handle, and `{"id"}`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bi_endpoint_bind(
    req: i64,
    secret: *const u8,
    config: *const u8,
    config_len: usize,
) {
    let secret = unsafe { bytes(secret, 32) }.to_vec();
    let config = unsafe { bytes(config, config_len) }.to_vec();
    spawn(req, async move {
        let secret: [u8; 32] = secret.try_into().map_err(|_| Fail::Err("no key".into()))?;
        let config: BindConfig = serde_json::from_slice(&config).map_err(err)?;
        let alpns = effective_alpns(&config)?;
        let primary_alpn = alpns[0].clone();
        let session_cache =
            session_cache::SessionCacheInfo::from_config(config.session_cache_path.as_deref())
                .map_err(Fail::Err)?;
        let relays: Vec<RelayUrl> = config
            .relays
            .iter()
            .filter_map(|url| url.parse::<RelayUrl>().ok())
            .collect();
        let (endpoint, path_selector) = match bind(&secret, &config, &alpns, config.port).await {
            Ok(pair) => pair,
            // The port wanted is taken: any other, unless it was insisted on.
            Err(_) if config.port != 0 && !config.strict_port => {
                bind(&secret, &config, &alpns, 0).await?
            }
            Err(e) => return Err(e),
        };
        let (sender, receiver) = mpsc::unbounded_channel();
        if config.accept {
            runtime().spawn(accept_loop(
                endpoint.clone(),
                path_selector.clone(),
                config.hold_open,
                config.enable_0rtt,
                sender,
            ));
        }
        if !relays.is_empty() {
            runtime().spawn(relay_watchdog(endpoint.clone()));
        }
        let (info_sender, info) =
            watch::channel((1, endpoint_info(&endpoint, &path_selector, &session_cache)));
        runtime().spawn(watch_info(
            endpoint.clone(),
            path_selector.clone(),
            session_cache.clone(),
            info_sender,
        ));
        let id = hex(endpoint.id().as_bytes());
        let obj = Arc::new(EndpointObj {
            endpoint,
            alpn: primary_alpn,
            relays,
            path_selector,
            session_cache,
            enable_0rtt: config.enable_0rtt,
            incoming: tokio::sync::Mutex::new(receiver),
            info,
        });
        let handle = keep(generation(), Obj::Endpoint(obj.clone())).ok_or_else(|| {
            let endpoint = obj.endpoint.clone();
            runtime().spawn(async move { endpoint.close().await });
            Fail::End("restarted".into())
        })?;
        Ok((json_bytes(json!({ "id": id })), handle))
    });
}

async fn bind(
    secret: &[u8; 32],
    config: &BindConfig,
    alpns: &[Vec<u8>],
    port: u16,
) -> Result<(Endpoint, Arc<path_selector::BaoPathSelector>), Fail> {
    let relays: RelayMap = config
        .relays
        .iter()
        .filter_map(|url| url.parse::<RelayUrl>().ok())
        .collect();
    let relay_mode = if relays.is_empty() {
        RelayMode::Disabled
    } else {
        RelayMode::Custom(relays)
    };
    let idle = IdleTimeout::try_from(Duration::from_millis(config.idle_timeout_ms)).map_err(err)?;
    let transport = QuicTransportConfig::builder()
        .keep_alive_interval(Duration::from_millis(config.keep_alive_ms))
        .max_idle_timeout(Some(idle))
        .initial_rtt(TUNED_INITIAL_RTT)
        .max_concurrent_bidi_streams(VarInt::from_u32(TUNED_MAX_CONCURRENT_BIDI_STREAMS))
        .congestion_controller_factory(Arc::new(adaptive_cc::AdaptiveControllerConfig::default()))
        .build();
    let allowed_direct: Vec<SocketAddr> = config
        .allowed_direct_addrs
        .iter()
        .filter_map(|s| s.parse::<SocketAddr>().ok())
        .collect();
    let path_selector = Arc::new(if allowed_direct.is_empty() {
        path_selector::BaoPathSelector::new()
    } else {
        path_selector::BaoPathSelector::with_allowed_direct_addrs(allowed_direct)
    });
    let mut net_report = NetReportConfig::default();
    net_report.captive_portal_check = false;
    let mut builder = Endpoint::builder(presets::Minimal)
        .secret_key(SecretKey::from_bytes(secret))
        .alpns(alpns.to_vec())
        .relay_mode(relay_mode)
        .net_report_config(net_report)
        .transport_config(transport)
        .path_selector(path_selector.clone());
    if let Some(proxy_raw) = config.proxy_url.as_deref()
        && !proxy_raw.trim().is_empty()
    {
        builder = builder.proxy_url(parse_proxy_url(proxy_raw)?);
    }
    #[cfg(target_os = "android")]
    {
        builder = builder.dns_resolver(dns::system());
    }
    if !config.portmap {
        builder = builder.portmapper_config(PortmapperConfig::Disabled);
    }
    for addr in &config.external_addrs {
        if let Ok(addr) = addr.parse::<SocketAddr>() {
            builder = builder.external_addr(addr);
        }
    }
    if !config.ip {
        builder = builder.clear_ip_transports();
    } else if port != 0 {
        builder = builder
            .bind_addr(SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, port))
            .map_err(err)?
            // IPv6 may not be there.
            .bind_addr_with_opts(
                SocketAddrV6::new(Ipv6Addr::UNSPECIFIED, port, 0, 0),
                BindOpts::default().set_is_required(false),
            )
            .map_err(err)?;
    }
    let endpoint = builder.bind().await.map_err(err)?;
    Ok((endpoint, path_selector))
}

async fn accept_loop(
    endpoint: Endpoint,
    path_selector: Arc<path_selector::BaoPathSelector>,
    default_hold_open: bool,
    enable_0rtt: bool,
    sender: mpsc::UnboundedSender<Arc<ConnectionObj>>,
) {
    let connected = Connected::default();
    let pending_handshakes = Arc::new(tokio::sync::Semaphore::new(MAX_PENDING_INCOMING_HANDSHAKES));
    while let Some(incoming) = endpoint.accept().await {
        let sender = sender.clone();
        let (endpoint, connected, path_selector, pending_handshakes) = (
            endpoint.clone(),
            connected.clone(),
            path_selector.clone(),
            pending_handshakes.clone(),
        );
        if enable_0rtt {
            let Ok(permit) = pending_handshakes.try_acquire_owned() else {
                // Drop excess unauthenticated incoming handshakes under load.
                drop(incoming);
                continue;
            };
            runtime().spawn(async move {
                if let Ok(accepting) = incoming.accept() {
                    let zrtt = accepting.into_0rtt();
                    let (obj, watch_fut) = ConnectionObj::accepted_0rtt(
                        zrtt,
                        endpoint,
                        connected,
                        path_selector,
                        default_hold_open,
                        permit,
                    );
                    let _ = sender.send(obj);
                    // Poll inline (no extra spawn hop) so early-data streams
                    // are captured while `is_handshaking()` is still true.
                    watch_fut.await;
                }
            });
            continue;
        }
        runtime().spawn(async move {
            // One that never finishes its handshake holds up no other.
            if let Ok(Ok(connection)) =
                tokio::time::timeout(INCOMING_HANDSHAKE_TIMEOUT, incoming).await
            {
                let obj = ConnectionObj::accepted(
                    connection,
                    endpoint,
                    connected,
                    path_selector,
                    default_hold_open,
                );
                let _ = sender.send(obj);
            }
        });
    }
}

/// Who is connected now, and a per-peer generation counter so an older
/// `hold_open` loop stops as soon as the peer reconnects or closes cleanly.
#[derive(Default)]
struct Peers {
    connected: HashSet<(PublicKey, usize)>,
    generation: HashMap<PublicKey, u64>,
}

impl Peers {
    fn open(&mut self, remote: PublicKey, id: usize) -> u64 {
        self.connected.insert((remote, id));
        let peer_generation = self.generation.entry(remote).or_default();
        *peer_generation = peer_generation.wrapping_add(1);
        *peer_generation
    }

    fn close(&mut self, remote: PublicKey, id: usize, peer_generation: u64, timed_out: bool) {
        self.connected.remove(&(remote, id));
        if !timed_out
            && let Some(current) = self.generation.get_mut(&remote)
            && *current == peer_generation
        {
            *current = current.wrapping_add(1);
        }
    }

    fn should_hold(&self, remote: PublicKey, peer_generation: u64) -> bool {
        self.generation.get(&remote).copied() == Some(peer_generation)
            && !self.connected.iter().any(|(id, _)| *id == remote)
    }
}

type Connected = Arc<Mutex<Peers>>;

/// How often a packet goes to one that went quiet: NATs forget a way through
/// after 30 s without any (measured, 2026-12-24).
const HOLD_EVERY: Duration = Duration::from_secs(15);
const HOLD_FOR: Duration = Duration::from_secs(10 * 60);

/// Returns the selected path's remote IP address if a path is selected:
/// `Some(Some(addr))` for direct, `Some(None)` for relay/non-IP, and `None`
/// when no path is currently selected.
fn selected_direct(connection: &Connection) -> Option<Option<SocketAddr>> {
    let paths = connection.paths();
    let path = paths.iter().find(|path| path.is_selected())?;
    Some(match path.remote_addr() {
        TransportAddr::Ip(addr) => Some(*addr),
        _ => None,
    })
}

/// Once [connection] is lost to silence (the phone's system froze the app),
/// keeps the NAT on this side open to the address it was last at, so that,
/// thawed, it gets through at once on the socket it had. The packets are the
/// first of a dial, from this endpoint's own socket: a frozen phone answers
/// none, and one that takes no connections neither.
fn hold_open(
    endpoint: Endpoint,
    alpn: Vec<u8>,
    connected: Connected,
    allowed: Arc<AtomicBool>,
    connection: &Connection,
) -> impl Future<Output = ()> + Send + use<> {
    let remote = connection.remote_id();
    let id = connection.stable_id();
    let mut events = connection.path_events();
    let mut last = selected_direct(connection).flatten();
    // Weak: let go of by Dart, it closes.
    let weak = connection.weak_handle();
    let peer_generation = connected
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .open(remote, id);
    async move {
        let closed = weak.closed();
        tokio::pin!(closed);
        let closed = loop {
            tokio::select! {
                closed = &mut closed => break closed,
                Some(_) = events.next() => {
                    if let Some(connection) = weak.upgrade()
                        && let Some(addr) = selected_direct(&connection)
                    {
                        last = addr;
                    }
                }
            }
        };
        let lost = closed.is_some_and(|closed| matches!(closed.reason, ConnectionError::TimedOut));
        connected.lock().unwrap_or_else(|e| e.into_inner()).close(
            remote,
            id,
            peer_generation,
            lost,
        );
        let Some(addr) = last.filter(|_| lost) else {
            return;
        };
        let until = tokio::time::Instant::now() + HOLD_FOR;
        while tokio::time::Instant::now() < until
            && !endpoint.is_closed()
            && allowed.load(Ordering::Acquire)
            && connected
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .should_hold(remote, peer_generation)
        {
            let to = EndpointAddr::from_parts(remote, [TransportAddr::Ip(addr)]);
            let _ =
                tokio::time::timeout(Duration::from_millis(300), endpoint.connect(to, &alpn)).await;
            tokio::select! {
                _ = tokio::time::sleep(HOLD_EVERY) => {}
                _ = endpoint.closed() => return,
            }
        }
    }
}

/// When the home relay goes away iroh picks another only at its next
/// network report, 20 to 26 s on, and meanwhile no one reaches this end
/// through a relay. (`network_change` does not help: it looks only if the
/// interfaces changed.) A change to the relay map makes it report at once,
/// so the relay down is put in it again: after 3 s down, then less often
/// while it stays down.
async fn relay_watchdog(endpoint: Endpoint) {
    const FIRST: Duration = Duration::from_secs(3);
    let mut home = endpoint.home_relay_status();
    let mut wait = FIRST;
    // When to look again, while down. Status updates (each failed retry
    // has its own error) do not put it off.
    let mut kick: Option<tokio::time::Instant> = None;
    loop {
        let down: Vec<RelayUrl> = {
            let status = home.get();
            if status.iter().any(|s| s.is_connected()) {
                Vec::new()
            } else {
                status.iter().map(|s| s.url().clone()).collect()
            }
        };
        let down = (!down.is_empty()).then_some(down);
        if down.is_none() {
            wait = FIRST;
            kick = None;
        } else if kick.is_none() {
            kick = Some(tokio::time::Instant::now() + wait);
        }
        let at = kick.unwrap_or_else(tokio::time::Instant::now);
        tokio::select! {
            changed = home.updated() => if changed.is_err() { return },
            _ = endpoint.closed() => return,
            _ = tokio::time::sleep_until(at), if kick.is_some() => {
                for url in down.into_iter().flatten() {
                    endpoint.insert_relay(url.clone(), Arc::new(RelayConfig::from(url))).await;
                }
                wait = (wait * 2).min(Duration::from_secs(30));
                kick = None;
            }
        }
    }
}

fn endpoint_info(
    endpoint: &Endpoint,
    path_selector: &path_selector::BaoPathSelector,
    session_cache: &session_cache::SessionCacheInfo,
) -> Value {
    let addr = endpoint.addr();
    let home: Vec<Value> = endpoint
        .home_relay_status()
        .get()
        .iter()
        .map(|status| {
            json!({
                "url": status.url().to_string(),
                "connected": status.is_connected(),
                "error": status.last_error().map(|e| e.to_string()),
                "denied": status.auth_denied_reason(),
            })
        })
        .collect();
    json!({
        "id": hex(endpoint.id().as_bytes()),
        "addrs": addr.ip_addrs().map(|a| a.to_string()).collect::<Vec<_>>(),
        "relays": addr.relay_urls().map(|u| u.to_string()).collect::<Vec<_>>(),
        "home": home,
        "bound": endpoint.bound_sockets().iter().map(|a| a.to_string()).collect::<Vec<_>>(),
        "pathSelector": path_selector.stats(),
        "sessionCache": session_cache,
    })
}

/// Where the endpoint can be reached now: `{"id", "addrs", "relays",
/// "home": [{"url", "connected", "error", "denied"}], "bound"}`.
#[unsafe(no_mangle)]
pub extern "C" fn bi_endpoint_info(req: i64, handle: i64) {
    spawn(req, async move {
        let obj = endpoint_of(handle)?;
        Ok((
            json_bytes(endpoint_info(
                &obj.endpoint,
                &obj.path_selector,
                &obj.session_cache,
            )),
            0,
        ))
    });
}

/// Keeps [info] as [endpoint_info] says, counting each change, until the
/// endpoint is closed. Its watchers are kept from one change to the next:
/// one taken anew is a clone of iroh's own, as old as it, so says at once
/// it changed, ever after the first change.
async fn watch_info(
    endpoint: Endpoint,
    path_selector: Arc<path_selector::BaoPathSelector>,
    session_cache: session_cache::SessionCacheInfo,
    info: watch::Sender<(i64, Value)>,
) {
    let mut addr = endpoint.watch_addr();
    let mut home = endpoint.home_relay_status();
    addr.update();
    home.update();
    loop {
        tokio::select! {
            changed = addr.updated() => if changed.is_err() { return },
            changed = home.updated() => if changed.is_err() { return },
            // For what no watcher tells: the sockets bound.
            _ = tokio::time::sleep(Duration::from_secs(30)) => {}
            _ = endpoint.closed() => return,
            _ = info.closed() => return,
        }
        let now = endpoint_info(&endpoint, &path_selector, &session_cache);
        info.send_if_modified(|(count, value)| {
            if *value == now {
                return false;
            }
            *count += 1;
            *value = now;
            true
        });
    }
}

/// As [bi_endpoint_info], once it is other than the answer [seen] (that
/// answer's `value`; 0, none yet: at once), with `value` to give as [seen]
/// next; [END] once the endpoint is closed.
#[unsafe(no_mangle)]
pub extern "C" fn bi_endpoint_watch(req: i64, handle: i64, seen: i64) {
    spawn(req, async move {
        let mut info = endpoint_of(handle)?.info.clone();
        let (count, value) = info
            .wait_for(|(count, _)| *count != seen)
            .await
            .map_err(|_| Fail::End("closed".into()))?
            .clone();
        Ok((json_bytes(value), count))
    });
}

/// The next connection taken (its handshake done, or in 0-RTT if enabled):
/// its handle, and `{"remote", "alpn", "zeroRttAttempted", "zeroRttStatus"}`.
/// [END] once the endpoint is closed.
#[unsafe(no_mangle)]
pub extern "C" fn bi_endpoint_accept(req: i64, handle: i64) {
    spawn(req, async move {
        let obj = endpoint_of(handle)?;
        let conn_obj = obj
            .incoming
            .lock()
            .await
            .recv()
            .await
            .ok_or_else(|| Fail::End("closed".into()))?;
        let remote = conn_obj.remote_hex();
        let alpn = conn_obj.alpn_string();
        let zero_rtt_attempted = conn_obj.is_zero_rtt_attempted();
        let zero_rtt_status = conn_obj.confirmed.borrow().status_str();
        let handle = keep(generation(), Obj::Connection(conn_obj))
            .ok_or_else(|| Fail::End("restarted".into()))?;
        Ok((
            json_bytes(json!({
                "remote": remote,
                "alpn": alpn,
                "zeroRttAttempted": zero_rtt_attempted,
                "zeroRttStatus": zero_rtt_status,
            })),
            handle,
        ))
    });
}

fn unhex_vec(text: &str) -> Result<Vec<u8>, Fail> {
    let text = text.trim();
    if text.len() % 2 != 0 {
        return Err(Fail::Err("odd hex length".into()));
    }
    let mut out = Vec::with_capacity(text.len() / 2);
    for i in (0..text.len()).step_by(2) {
        let byte = u8::from_str_radix(&text[i..i + 2], 16)
            .map_err(|_| Fail::Err("invalid hex byte".into()))?;
        out.push(byte);
    }
    Ok(out)
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ConnectArgs {
    id: String,
    #[serde(default)]
    alpn: Option<String>,
    #[serde(default)]
    relays: Vec<String>,
    #[serde(default)]
    addrs: Vec<String>,
    #[serde(default = "connect_timeout")]
    timeout_ms: u64,
    /// Optional hex-encoded v3 payload sent immediately on a bidi stream
    /// inside the 0-RTT flight (eliminates extra FFI hops before early data).
    #[serde(default)]
    initial_v3_hex: Option<String>,
    #[serde(default)]
    initial_v3_flags: u8,
}

fn connect_timeout() -> u64 {
    15_000
}

fn parse_connect_args(
    args: &[u8],
) -> Result<(EndpointAddr, Option<Vec<u8>>, u64, Option<(Vec<u8>, u8)>), Fail> {
    let args: ConnectArgs = serde_json::from_slice(args).map_err(err)?;
    let id = PublicKey::from_bytes(&unhex32(&args.id)?).map_err(err)?;
    let mut parts = Vec::new();
    for url in &args.relays {
        if let Ok(url) = url.parse::<RelayUrl>() {
            parts.push(TransportAddr::Relay(url));
        }
    }
    for addr in &args.addrs {
        if let Ok(addr) = addr.parse::<SocketAddr>() {
            parts.push(TransportAddr::Ip(addr));
        }
    }
    if parts.is_empty() {
        return Err(Fail::Err("nowhere to reach it".into()));
    }
    let alpn = args
        .alpn
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(|s| s.as_bytes().to_vec());
    let initial_v3 = match args.initial_v3_hex.as_deref() {
        Some(h) if !h.trim().is_empty() => Some((unhex_vec(h)?, args.initial_v3_flags)),
        _ => None,
    };
    Ok((
        EndpointAddr::from_parts(id, parts),
        alpn,
        args.timeout_ms,
        initial_v3,
    ))
}

/// Connects to the endpoint the JSON at [args] says: `{"id", "alpn"?, "relays",
/// "addrs", "timeoutMs"}`, every relay and address tried at once. Its
/// handle, and `{"remote", "alpn"}`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bi_endpoint_connect(req: i64, handle: i64, args: *const u8, len: usize) {
    let args = unsafe { bytes(args, len) }.to_vec();
    spawn(req, async move {
        let obj = endpoint_of(handle)?;
        let (addr, alpn_override, timeout_ms, _) = parse_connect_args(&args)?;
        let alpn = alpn_override.unwrap_or_else(|| obj.alpn.clone());
        let connection = tokio::time::timeout(
            Duration::from_millis(timeout_ms),
            obj.endpoint.connect(addr, &alpn),
        )
        .await
        .map_err(|_| Fail::Err("timed out".into()))?
        .map_err(err)?;
        let remote = hex(connection.remote_id().as_bytes());
        let negotiated = String::from_utf8_lossy(connection.alpn()).into_owned();
        let handle = keep(
            generation(),
            Obj::Connection(ConnectionObj::outbound(
                connection,
                obj.path_selector.clone(),
            )),
        )
        .ok_or_else(|| Fail::End("restarted".into()))?;
        Ok((
            json_bytes(json!({ "remote": remote, "alpn": negotiated })),
            handle,
        ))
    });
}

/// Attempts a QUIC 0-RTT connection using any cached TLS ticket on this
/// `Endpoint`, falling back transparently to a standard 1-RTT handshake when
/// no ticket is cached. Returns `handle` and
/// `{"remote", "alpn", "zeroRttAttempted", "zeroRttStatus"}`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bi_endpoint_connect_0rtt(
    req: i64,
    handle: i64,
    args: *const u8,
    len: usize,
) {
    let args = unsafe { bytes(args, len) }.to_vec();
    spawn(req, async move {
        let obj = endpoint_of(handle)?;
        let (addr, alpn_override, timeout_ms, initial_v3) = parse_connect_args(&args)?;
        // Pre-encode optional initial v3 frame before starting the handshake so
        // it can be sent in the same flight immediately after `into_0rtt()`.
        let initial_encoded = match initial_v3 {
            Some((payload, flags)) => Some(frame_v3::encode(&payload, flags).map_err(Fail::Err)?),
            None => None,
        };
        let alpn = alpn_override.unwrap_or_else(|| obj.alpn.clone());
        let deadline = tokio::time::Instant::now() + Duration::from_millis(timeout_ms);
        let connecting = tokio::time::timeout_at(
            deadline,
            obj.endpoint
                .connect_with_opts(addr, &alpn, Default::default()),
        )
        .await
        .map_err(|_| Fail::Err("timed out".into()))?
        .map_err(err)?;
        match connecting.into_0rtt() {
            Ok(zrtt) => {
                let initial_stream_handle = if let Some(encoded) = initial_encoded {
                    let (mut send, recv) =
                        zrtt.open_bi().await.map_err(|e| Fail::End(e.to_string()))?;
                    send.write_all(&encoded)
                        .await
                        .map_err(|e| Fail::End(e.to_string()))?;
                    let (s_obj, _) = stream_v3_obj(send, recv);
                    Some(keep(generation(), s_obj).ok_or_else(|| Fail::End("restarted".into()))?)
                } else {
                    None
                };
                let conn_obj = ConnectionObj::outbound_0rtt(zrtt, obj.path_selector.clone());
                let remote = conn_obj.remote_hex();
                let negotiated = {
                    let s = conn_obj.alpn_string();
                    if s.is_empty() {
                        String::from_utf8_lossy(&alpn).into_owned()
                    } else {
                        s
                    }
                };
                let handle = keep(generation(), Obj::Connection(conn_obj))
                    .ok_or_else(|| Fail::End("restarted".into()))?;
                let mut reply = json!({
                    "remote": remote,
                    "alpn": negotiated,
                    "zeroRttAttempted": true,
                    "zeroRttStatus": "pending",
                });
                if let Some(sh) = initial_stream_handle {
                    reply["initialStreamHandle"] = json!(sh);
                }
                Ok((json_bytes(reply), handle))
            }
            Err(connecting) => {
                let connection = tokio::time::timeout_at(deadline, connecting)
                    .await
                    .map_err(|_| Fail::Err("timed out".into()))?
                    .map_err(err)?;
                let remote = hex(connection.remote_id().as_bytes());
                let negotiated = String::from_utf8_lossy(connection.alpn()).into_owned();
                let handle = keep(
                    generation(),
                    Obj::Connection(ConnectionObj::outbound(
                        connection,
                        obj.path_selector.clone(),
                    )),
                )
                .ok_or_else(|| Fail::End("restarted".into()))?;
                Ok((
                    json_bytes(json!({
                        "remote": remote,
                        "alpn": negotiated,
                        "zeroRttAttempted": false,
                        "zeroRttStatus": "notAttempted",
                    })),
                    handle,
                ))
            }
        }
    });
}

/// The network changed (Wi-Fi to cellular, back from the background):
/// looked at again, paths tried again.
#[unsafe(no_mangle)]
pub extern "C" fn bi_endpoint_network_change(handle: i64) {
    if let Some(Obj::Endpoint(obj)) = get(handle) {
        runtime().spawn(async move { obj.endpoint.network_change().await });
    }
}

/// Forces path re-evaluation even when the OS IP address appears unchanged
/// (addresses #1572 where `netwatch` treats unchanged-IP transitions as
/// `is_major = false` no-ops):
/// - clears stale blackhole penalties in [`path_selector::BaoPathSelector`];
/// - calls `endpoint.network_change().await`;
/// - re-inserts configured relays to kick `relay_watchdog` / STUN immediately.
///
/// Note: upstream `iroh 1.4.1` gates `ActorMessage::ForceNetworkChange(true)`
/// behind `#[cfg(test)]`; this reports `upstreamMajorForceAvailable: false`.
#[unsafe(no_mangle)]
pub extern "C" fn bi_endpoint_force_network_change(req: i64, handle: i64) {
    spawn(req, async move {
        let obj = endpoint_of(handle)?;
        let penalties_cleared = obj.path_selector.on_force_network_change();
        obj.endpoint.network_change().await;
        let mut relays_refreshed = 0usize;
        for url in &obj.relays {
            obj.endpoint
                .insert_relay(url.clone(), Arc::new(RelayConfig::from(url.clone())))
                .await;
            relays_refreshed += 1;
        }
        Ok((
            json_bytes(json!({
                "triggered": true,
                "penaltiesCleared": penalties_cleared,
                "relaysRefreshed": relays_refreshed,
                "pathSelector": obj.path_selector.stats(),
                "upstreamMajorForceAvailable": false,
            })),
            0,
        ))
    });
}

/// Closes the endpoint, and every connection on it.
#[unsafe(no_mangle)]
pub extern "C" fn bi_endpoint_close(req: i64, handle: i64) {
    spawn(req, async move {
        let obj = endpoint_of(handle)?;
        obj.endpoint.close().await;
        Ok((Vec::new(), 0))
    });
}

// --- Connections ------------------------------------------------------------------

fn stream_v3_obj_with_early(
    send: SendStream,
    recv: RecvStream,
    is_early_data: bool,
) -> (Obj, bool) {
    let (tx, queue) = mpsc::channel(STREAM_OUT_CAPACITY);
    let (reset, reset_seen) = watch::channel(false);
    let (priority, priority_seen) = watch::channel(0);
    let out = OrderedOut::new(tx, reset_seen.clone());
    runtime().spawn(write_v3_loop(send, queue, reset_seen, priority_seen));
    (
        Obj::StreamV3(Arc::new(StreamV3Obj {
            out,
            recv: tokio::sync::Mutex::new(recv),
            stop_reading: watch::channel(false).0,
            reset,
            priority,
            is_early_data,
        })),
        is_early_data,
    )
}

fn stream_v3_obj(send: SendStream, recv: RecvStream) -> (Obj, bool) {
    let is_early_data = recv.is_0rtt();
    stream_v3_obj_with_early(send, recv, is_early_data)
}

fn stream_obj(send: SendStream, recv: RecvStream) -> Obj {
    let (tx, queue) = mpsc::channel(STREAM_OUT_CAPACITY);
    let (reset, reset_seen) = watch::channel(false);
    let (priority, priority_seen) = watch::channel(0);
    let out = OrderedOut::new(tx, reset_seen.clone());
    runtime().spawn(write_loop(send, queue, reset_seen, priority_seen));
    Obj::Stream(Arc::new(StreamObj {
        out,
        recv: tokio::sync::Mutex::new(recv),
        stop_reading: watch::channel(false).0,
        reset,
        priority,
    }))
}

fn raw_stream_obj(send: SendStream, recv: RecvStream) -> Obj {
    let (tx, queue) = mpsc::channel(STREAM_OUT_CAPACITY);
    let (reset, reset_seen) = watch::channel(false);
    let (priority, priority_seen) = watch::channel(0);
    let out = OrderedOut::new(tx, reset_seen.clone());
    runtime().spawn(raw_write_loop(send, queue, reset_seen, priority_seen));
    Obj::RawStream(Arc::new(RawStreamObj {
        out,
        recv: tokio::sync::Mutex::new(recv),
        stop_reading: watch::channel(false).0,
        reset,
        priority,
    }))
}

fn apply_priority_if_changed(send: &SendStream, priority: &mut watch::Receiver<i32>) {
    if priority.has_changed().unwrap_or(false) {
        let _ = send.set_priority(*priority.borrow_and_update());
    }
}

async fn write_chunked(
    send: &mut SendStream,
    data: &[u8],
    priority: &mut watch::Receiver<i32>,
    reset: &mut watch::Receiver<bool>,
) -> Result<(), Fail> {
    apply_priority_if_changed(send, priority);
    let mut offset = 0;
    while offset < data.len() {
        apply_priority_if_changed(send, priority);
        let end = (offset + WRITE_CHUNK_SIZE).min(data.len());
        let written = tokio::select! {
            biased;
            _ = reset_asked(reset) => return Err(Fail::End("reset".into())),
            res = send.write(&data[offset..end]) => res.map_err(|e| Fail::End(e.to_string()))?,
        };
        if written == 0 {
            return Err(Fail::End("short write".into()));
        }
        offset += written;
    }
    Ok(())
}

async fn priority_changed(priority: &mut watch::Receiver<i32>) {
    if priority.changed().await.is_err() {
        std::future::pending::<()>().await;
    }
}

/// Writes [queue] to [send] in order, each message once deflated (offloaded
/// to the blocking pool above [frame::BLOCKING_THRESHOLD]); finishes the
/// stream once let go of.
async fn write_loop(
    mut send: SendStream,
    mut queue: mpsc::Receiver<Out>,
    mut reset: watch::Receiver<bool>,
    mut priority: watch::Receiver<i32>,
) {
    let mut drain_reason = "reset".to_string();
    loop {
        let next = tokio::select! {
            biased;
            _ = reset_asked(&mut reset) => {
                let _ = send.reset(VarInt::from_u32(0));
                break;
            }
            _ = priority_changed(&mut priority) => {
                let _ = send.set_priority(*priority.borrow_and_update());
                continue;
            }
            next = queue.recv() => next,
        };
        apply_priority_if_changed(&send, &mut priority);
        match next {
            None => {
                let _ = send.finish();
                return;
            }
            Some(Out::Message(message, req, generation)) => {
                let encoded = if message.len() > frame::BLOCKING_THRESHOLD {
                    match tokio::task::spawn_blocking(move || frame::encode(&message)).await {
                        Ok(res) => res,
                        Err(e) => Err(format!("encode task failed: {e}")),
                    }
                } else {
                    frame::encode(&message)
                };
                let written = match encoded {
                    Err(e) => Err(Fail::Err(e)),
                    Ok(frame) => write_chunked(&mut send, &frame, &mut priority, &mut reset).await,
                };
                let fatal = match &written {
                    Err(Fail::End(reason)) => {
                        drain_reason = reason.clone();
                        true
                    }
                    _ => false,
                };
                answer(generation, req, written.map(|()| (Vec::new(), 0)));
                if fatal {
                    // `noq::SendStream::drop` calls `finish()`, so reset explicitly
                    // to avoid turning a truncated frame/raw write into a clean EOF.
                    let _ = send.reset(VarInt::from_u32(0));
                    break;
                }
            }
            Some(Out::RawMessage(message, req, generation)) => {
                let written = match frame::encode_raw(&message) {
                    Err(e) => Err(Fail::Err(e)),
                    Ok(frame) => write_chunked(&mut send, &frame, &mut priority, &mut reset).await,
                };
                let fatal = match &written {
                    Err(Fail::End(reason)) => {
                        drain_reason = reason.clone();
                        true
                    }
                    _ => false,
                };
                answer(generation, req, written.map(|()| (Vec::new(), 0)));
                if fatal {
                    let _ = send.reset(VarInt::from_u32(0));
                    break;
                }
            }
            Some(Out::Finish(req, generation)) => {
                let _ = send.finish();
                answer(generation, req, Ok((Vec::new(), 0)));
            }
        }
    }
    // Reset or fatal write failure: drain remaining queued items without encoding.
    queue.close();
    while let Some(out) = queue.recv().await {
        let (req, generation) = out.req();
        answer(generation, req, Err(Fail::End(drain_reason.clone())));
    }
}

/// Writes Protocol v3 framed messages to [send] in order, using Zstd +
/// `dict_v1` (offloaded to Tokio's blocking pool above
/// [frame_v3::BLOCKING_THRESHOLD]); finishes the stream once dropped.
async fn write_v3_loop(
    mut send: SendStream,
    mut queue: mpsc::Receiver<OutV3>,
    mut reset: watch::Receiver<bool>,
    mut priority: watch::Receiver<i32>,
) {
    let mut drain_reason = "reset".to_string();
    loop {
        let next = tokio::select! {
            biased;
            _ = reset_asked(&mut reset) => {
                let _ = send.reset(VarInt::from_u32(0));
                break;
            }
            _ = priority_changed(&mut priority) => {
                let _ = send.set_priority(*priority.borrow_and_update());
                continue;
            }
            next = queue.recv() => next,
        };
        apply_priority_if_changed(&send, &mut priority);
        match next {
            None => {
                let _ = send.finish();
                return;
            }
            Some(OutV3::Message(message, extra_flags, req, generation)) => {
                let encoded = if message.len() > frame_v3::BLOCKING_THRESHOLD {
                    match tokio::task::spawn_blocking(move || {
                        frame_v3::encode(&message, extra_flags)
                    })
                    .await
                    {
                        Ok(res) => res,
                        Err(e) => Err(format!("v3 encode task failed: {e}")),
                    }
                } else {
                    frame_v3::encode(&message, extra_flags)
                };
                let written = match encoded {
                    Err(e) => Err(Fail::Err(e)),
                    Ok(frame) => write_chunked(&mut send, &frame, &mut priority, &mut reset).await,
                };
                let fatal = match &written {
                    Err(Fail::End(reason)) => {
                        drain_reason = reason.clone();
                        true
                    }
                    _ => false,
                };
                answer(generation, req, written.map(|()| (Vec::new(), 0)));
                if fatal {
                    let _ = send.reset(VarInt::from_u32(0));
                    break;
                }
            }
            Some(OutV3::RawMessage(message, extra_flags, req, generation)) => {
                let written = match frame_v3::encode_raw(&message, extra_flags) {
                    Err(e) => Err(Fail::Err(e)),
                    Ok(frame) => write_chunked(&mut send, &frame, &mut priority, &mut reset).await,
                };
                let fatal = match &written {
                    Err(Fail::End(reason)) => {
                        drain_reason = reason.clone();
                        true
                    }
                    _ => false,
                };
                answer(generation, req, written.map(|()| (Vec::new(), 0)));
                if fatal {
                    let _ = send.reset(VarInt::from_u32(0));
                    break;
                }
            }
            Some(OutV3::Finish(req, generation)) => {
                let _ = send.finish();
                answer(generation, req, Ok((Vec::new(), 0)));
            }
        }
    }
    queue.close();
    while let Some(out) = queue.recv().await {
        let (req, generation) = out.req();
        answer(generation, req, Err(Fail::End(drain_reason.clone())));
    }
}

/// Writes raw bytes directly to [send] without framing headers or compression.
async fn raw_write_loop(
    mut send: SendStream,
    mut queue: mpsc::Receiver<RawOut>,
    mut reset: watch::Receiver<bool>,
    mut priority: watch::Receiver<i32>,
) {
    let mut drain_reason = "reset".to_string();
    loop {
        let next = tokio::select! {
            biased;
            _ = reset_asked(&mut reset) => {
                let _ = send.reset(VarInt::from_u32(0));
                break;
            }
            _ = priority_changed(&mut priority) => {
                let _ = send.set_priority(*priority.borrow_and_update());
                continue;
            }
            next = queue.recv() => next,
        };
        apply_priority_if_changed(&send, &mut priority);
        match next {
            None => {
                let _ = send.finish();
                return;
            }
            Some(RawOut::Bytes(bytes, req, generation)) => {
                let written = write_chunked(&mut send, &bytes, &mut priority, &mut reset).await;
                let fatal = match &written {
                    Err(Fail::End(reason)) => {
                        drain_reason = reason.clone();
                        true
                    }
                    _ => false,
                };
                answer(generation, req, written.map(|()| (Vec::new(), 0)));
                if fatal {
                    let _ = send.reset(VarInt::from_u32(0));
                    break;
                }
            }
            Some(RawOut::Finish(req, generation)) => {
                let _ = send.finish();
                answer(generation, req, Ok((Vec::new(), 0)));
            }
        }
    }
    queue.close();
    while let Some(out) = queue.recv().await {
        let (req, generation) = out.req();
        answer(generation, req, Err(Fail::End(drain_reason.clone())));
    }
}

/// Once the stream is to be reset. Let go of without that (the handle
/// released, by Dart or its garbage collector), never: what was asked is
/// still written, then the stream finished.
async fn reset_asked(reset: &mut watch::Receiver<bool>) {
    if reset.wait_for(|reset| *reset).await.is_err() {
        std::future::pending::<()>().await;
    }
}

fn answer(generation: u64, req: i64, done: Done) {
    match done {
        Ok((data, value)) => deliver(generation, req, OK, data, value),
        Err(Fail::Err(message)) => deliver(generation, req, ERR, message.into_bytes(), 0),
        Err(Fail::End(message)) => deliver(generation, req, END, message.into_bytes(), 0),
    }
}

/// A new stream both ways: its handle.
#[unsafe(no_mangle)]
pub extern "C" fn bi_connection_open(req: i64, handle: i64) {
    spawn(req, async move {
        let conn_obj = connection_obj_of(handle)?;
        let (send, recv) = conn_obj
            .inner
            .open_bi()
            .await
            .map_err(|e| Fail::End(e.to_string()))?;
        let handle = keep(generation(), stream_obj(send, recv))
            .ok_or_else(|| Fail::End("restarted".into()))?;
        Ok((Vec::new(), handle))
    });
}

/// The next stream the other end opened: its handle. [END] once the
/// connection is closed.
#[unsafe(no_mangle)]
pub extern "C" fn bi_connection_accept(req: i64, handle: i64) {
    spawn(req, async move {
        let conn_obj = connection_obj_of(handle)?;
        let (send, recv, _) = conn_obj
            .accept_bi_with_early()
            .await
            .map_err(|e| Fail::End(e.to_string()))?;
        let handle = keep(generation(), stream_obj(send, recv))
            .ok_or_else(|| Fail::End("restarted".into()))?;
        Ok((Vec::new(), handle))
    });
}

/// A new Protocol v3 6-byte framed stream both ways: its handle.
#[unsafe(no_mangle)]
pub extern "C" fn bi_connection_open_v3(req: i64, handle: i64) {
    spawn(req, async move {
        let conn_obj = connection_obj_of(handle)?;
        let (send, recv) = conn_obj
            .inner
            .open_bi()
            .await
            .map_err(|e| Fail::End(e.to_string()))?;
        let (obj, is_early_data) = stream_v3_obj(send, recv);
        let handle = keep(generation(), obj).ok_or_else(|| Fail::End("restarted".into()))?;
        Ok((json_bytes(json!({ "isEarlyData": is_early_data })), handle))
    });
}

/// Accepts the next incoming stream as a Protocol v3 6-byte framed stream.
/// Returns `value = handle` and `data = {"isEarlyData": bool}` where
/// `isEarlyData` comes strictly from the TLS/QUIC stack (`recv.is_0rtt()`).
#[unsafe(no_mangle)]
pub extern "C" fn bi_connection_accept_v3(req: i64, handle: i64) {
    spawn(req, async move {
        let conn_obj = connection_obj_of(handle)?;
        let (send, recv, is_early) = conn_obj
            .accept_bi_with_early()
            .await
            .map_err(|e| Fail::End(e.to_string()))?;
        let (obj, is_early_data) = stream_v3_obj_with_early(send, recv, is_early);
        let handle = keep(generation(), obj).ok_or_else(|| Fail::End("restarted".into()))?;
        Ok((json_bytes(json!({ "isEarlyData": is_early_data })), handle))
    });
}

fn connection_info(conn_obj: &ConnectionObj) -> Value {
    let mut list = Vec::new();
    let mut selected = Value::Null;
    let closed = if let Some(connection) = conn_obj.completed_connection() {
        for path in connection.paths().iter() {
            let addr = match path.remote_addr() {
                TransportAddr::Ip(addr) => addr.to_string(),
                TransportAddr::Relay(url) => url.to_string(),
                other => format!("{other:?}"),
            };
            let item = json!({
                "kind": if path.is_relay() { "relay" } else { "ip" },
                "addr": addr,
                "selected": path.is_selected(),
                "rttMs": path.rtt().as_millis() as u64,
            });
            if path.is_selected() {
                selected = item.clone();
            }
            list.push(item);
        }
        connection.close_reason().map(|r| r.to_string())
    } else {
        None
    };
    json!({
        "remote": conn_obj.remote_hex(),
        "paths": list,
        "selected": selected,
        "closed": closed,
        "isEarlyData": conn_obj.is_early_data(),
        "zeroRttStatus": conn_obj.confirmed.borrow().status_str(),
    })
}

/// Its paths now: `{"remote", "paths": [{"kind": "ip"|"relay", "addr",
/// "selected", "rttMs"}], "selected", "closed"}`.
#[unsafe(no_mangle)]
pub extern "C" fn bi_connection_info(req: i64, handle: i64) {
    spawn(req, async move {
        let conn_obj = connection_obj_of(handle)?;
        Ok((json_bytes(connection_info(&conn_obj)), 0))
    });
}

/// As [bi_connection_info], once a path opened, closed or was chosen (or
/// ten seconds went by, for the round trip's time); [END] once closed.
#[unsafe(no_mangle)]
pub extern "C" fn bi_connection_watch(req: i64, handle: i64) {
    spawn(req, async move {
        let conn_obj = connection_obj_of(handle)?;
        if let Some(connection) = conn_obj.completed_connection() {
            let mut events = connection.path_events();
            tokio::select! {
                _ = events.next() => {}
                _ = tokio::time::sleep(Duration::from_secs(10)) => {}
                reason = connection.closed() => return Err(Fail::End(reason.to_string())),
            }
        } else {
            let mut confirmed = conn_obj.confirmed.clone();
            let closed = conn_obj.inner.closed_reason_future();
            tokio::select! {
                _ = confirmed.changed() => {}
                _ = tokio::time::sleep(Duration::from_secs(10)) => {}
                reason = closed => return Err(Fail::End(reason)),
            }
        }
        Ok((json_bytes(connection_info(&conn_obj)), 0))
    });
}

/// Once the connection is closed, by either end or by its going quiet:
/// why, as [OK]'s data.
#[unsafe(no_mangle)]
pub extern "C" fn bi_connection_closed(req: i64, handle: i64) {
    spawn(req, async move {
        let conn_obj = connection_obj_of(handle)?;
        let reason = conn_obj.inner.closed_reason_future().await;
        Ok((reason.into_bytes(), 0))
    });
}

/// Awaits TLS handshake confirmation (resolving immediately for 1-RTT
/// connections). Returns `{"confirmed", "zeroRttStatus", "remote", "alpn",
/// "error"?}`.
#[unsafe(no_mangle)]
pub extern "C" fn bi_connection_handshake_confirmed(req: i64, handle: i64) {
    spawn(req, async move {
        let conn_obj = connection_obj_of(handle)?;
        let mut rx = conn_obj.confirmed.clone();
        let state = rx
            .wait_for(|s| !s.is_pending())
            .await
            .map_err(|_| Fail::End("closed".into()))?
            .clone();
        let (confirmed, error) = match &state {
            HandshakeState::Failed(msg) => (false, Some(msg.clone())),
            _ => (true, None),
        };
        let mut payload = json!({
            "confirmed": confirmed,
            "zeroRttStatus": state.status_str(),
            "zeroRttAttempted": conn_obj.is_zero_rtt_attempted(),
            "remote": conn_obj.remote_hex(),
            "alpn": conn_obj.alpn_string(),
        });
        if let Some(err) = error {
            payload["error"] = Value::String(err);
        }
        Ok((json_bytes(payload), 0))
    });
}

/// Synchronously reports whether the connection's TLS handshake is still
/// pending (pre-confirmation 0-RTT): returns `1` while pending, `0` once
/// confirmed, or [END] (`2`) if the handle is missing.
///
/// Note: callers MUST compare explicitly against `1` / `0` / `END` (not `ERR`,
/// which also has numeric value `1`).
#[unsafe(no_mangle)]
pub extern "C" fn bi_connection_is_early_data(handle: i64) -> i32 {
    let Ok(obj) = connection_obj_of(handle) else {
        return END;
    };
    if obj.is_early_data() { 1 } else { 0 }
}

/// Enables or disables `hold_open` NAT keepalive probes for an accepted
/// connection. Returns [OK] if applied, [END] if missing, or [ERR] for an
/// outbound connection.
#[unsafe(no_mangle)]
pub extern "C" fn bi_connection_set_hold_open(handle: i64, enabled: i32) -> i32 {
    let Ok(obj) = connection_obj_of(handle) else {
        return END;
    };
    if obj.set_hold_open(enabled != 0) {
        OK
    } else {
        ERR
    }
}

/// A new unframed raw stream both ways: its handle.
#[unsafe(no_mangle)]
pub extern "C" fn bi_connection_open_raw(req: i64, handle: i64) {
    spawn(req, async move {
        let conn_obj = connection_obj_of(handle)?;
        let (send, recv) = conn_obj
            .inner
            .open_bi()
            .await
            .map_err(|e| Fail::End(e.to_string()))?;
        let handle = keep(generation(), raw_stream_obj(send, recv))
            .ok_or_else(|| Fail::End("restarted".into()))?;
        Ok((Vec::new(), handle))
    });
}

/// The next stream the other end opened, wrapped as an unframed raw byte
/// stream: its handle. [END] once the connection is closed.
#[unsafe(no_mangle)]
pub extern "C" fn bi_connection_accept_raw(req: i64, handle: i64) {
    spawn(req, async move {
        let conn_obj = connection_obj_of(handle)?;
        let (send, recv, _) = conn_obj
            .accept_bi_with_early()
            .await
            .map_err(|e| Fail::End(e.to_string()))?;
        let handle = keep(generation(), raw_stream_obj(send, recv))
            .ok_or_else(|| Fail::End("restarted".into()))?;
        Ok((Vec::new(), handle))
    });
}

/// Closes it now, with [code].
#[unsafe(no_mangle)]
pub extern "C" fn bi_connection_close(handle: i64, code: u32) {
    if let Some(Obj::Connection(obj)) = get(handle) {
        obj.inner.close(VarInt::from_u32(code), b"");
    }
}

fn connection_stats_json_obj(conn_obj: &ConnectionObj) -> Value {
    let mut json = if let Some(connection) = conn_obj.completed_connection() {
        connection_stats_json(&connection)
    } else {
        let stats = conn_obj.inner.stats();
        let loss_rate = if stats.sent_packets == 0 {
            0.0
        } else {
            stats.lost_packets as f64 / stats.sent_packets as f64
        };
        json!({
            "remote": conn_obj.remote_hex(),
            "alpn": conn_obj.alpn_string(),
            "sentPackets": stats.sent_packets,
            "sentBytes": stats.sent_bytes,
            "lostPackets": stats.lost_packets,
            "lostBytes": stats.lost_bytes,
            "lossRate": loss_rate,
            "selected": Value::Null,
        })
    };
    json["isEarlyData"] = Value::Bool(conn_obj.is_early_data());
    json["zeroRttStatus"] = Value::String(conn_obj.confirmed.borrow().status_str().into());
    json["pathSelector"] =
        serde_json::to_value(conn_obj.path_selector.stats()).unwrap_or(Value::Null);
    json
}

fn connection_stats_json(connection: &Connection) -> Value {
    let stats = connection.stats();
    let loss_rate = if stats.sent_packets == 0 {
        0.0
    } else {
        stats.lost_packets as f64 / stats.sent_packets as f64
    };
    let mut selected_path = Value::Null;
    for path in connection.paths().iter() {
        if !path.is_selected() {
            continue;
        }
        let ps = path.stats();
        let cc = connection.congestion_state(path.id()).and_then(|c| {
            c.into_any()
                .downcast::<adaptive_cc::AdaptiveController>()
                .ok()
        });
        selected_path = json!({
            "kind": if path.is_relay() { "relay" } else { "ip" },
            "rttMs": ps.rtt.as_millis() as u64,
            "cwnd": ps.cwnd,
            "currentMtu": ps.current_mtu,
            "congestionEvents": ps.congestion_events,
            "spuriousCongestionEvents": ps.spurious_congestion_events,
            "blackHolesDetected": ps.black_holes_detected,
            "bandwidthEstimate": ps.bandwidth_estimate,
            "sentPackets": ps.sent_packets,
            "sentBytes": ps.sent_bytes,
            "lostPackets": ps.lost_packets,
            "lostBytes": ps.lost_bytes,
            "ccMode": cc.as_ref().map(|c| c.active_mode().as_str()),
            "ccLossRate": cc.as_ref().map(|c| c.loss_rate()),
            "ccSwitches": cc.as_ref().map(|c| c.switch_count()),
        });
        break;
    }
    json!({
        "remote": hex(connection.remote_id().as_bytes()),
        "alpn": String::from_utf8_lossy(connection.alpn()).into_owned(),
        "sentPackets": stats.sent_packets,
        "sentBytes": stats.sent_bytes,
        "lostPackets": stats.lost_packets,
        "lostBytes": stats.lost_bytes,
        "lossRate": loss_rate,
        "udpTx": {
            "datagrams": stats.udp_tx.datagrams,
            "bytes": stats.udp_tx.bytes,
        },
        "udpRx": {
            "datagrams": stats.udp_rx.datagrams,
            "bytes": stats.udp_rx.bytes,
        },
        "frameTx": {
            "acks": stats.frame_tx.acks,
            "crypto": stats.frame_tx.crypto,
            "ping": stats.frame_tx.ping,
            "resetStream": stats.frame_tx.reset_stream,
            "stopSending": stats.frame_tx.stop_sending,
            "dataBlocked": stats.frame_tx.data_blocked,
            "streamDataBlocked": stats.frame_tx.stream_data_blocked,
            "streamsBlockedBidi": stats.frame_tx.streams_blocked_bidi,
            "streamsBlockedUni": stats.frame_tx.streams_blocked_uni,
        },
        "frameRx": {
            "acks": stats.frame_rx.acks,
            "crypto": stats.frame_rx.crypto,
            "ping": stats.frame_rx.ping,
            "resetStream": stats.frame_rx.reset_stream,
            "stopSending": stats.frame_rx.stop_sending,
            "dataBlocked": stats.frame_rx.data_blocked,
            "streamDataBlocked": stats.frame_rx.stream_data_blocked,
            "streamsBlockedBidi": stats.frame_rx.streams_blocked_bidi,
            "streamsBlockedUni": stats.frame_rx.streams_blocked_uni,
        },
        "selected": selected_path,
    })
}

/// Connection and selected-path transport statistics (loss, cwnd, RTT,
/// active congestion controller mode, UDP/frame counters).
#[unsafe(no_mangle)]
pub extern "C" fn bi_connection_stats(req: i64, handle: i64) {
    spawn(req, async move {
        let conn_obj = connection_obj_of(handle)?;
        Ok((json_bytes(connection_stats_json_obj(&conn_obj)), 0))
    });
}

/// Cumulative frame codec byte/compression statistics.
#[unsafe(no_mangle)]
pub extern "C" fn bi_frame_stats(req: i64) {
    spawn(req, async move {
        let stats = frame::stats();
        Ok((serde_json::to_vec(&stats).unwrap_or_default(), 0))
    });
}

// --- Streams ----------------------------------------------------------------------

/// Sets the QUIC send stream priority (higher transmits first) on either a
/// framed stream or a raw byte stream. Returns [OK] if found, [END] otherwise.
#[unsafe(no_mangle)]
pub extern "C" fn bi_stream_set_priority(handle: i64, priority: i32) -> i32 {
    match get(handle) {
        Some(Obj::Stream(stream)) => {
            stream.priority.send_replace(priority);
            OK
        }
        Some(Obj::StreamV3(stream)) => {
            stream.priority.send_replace(priority);
            OK
        }
        Some(Obj::RawStream(stream)) => {
            stream.priority.send_replace(priority);
            OK
        }
        _ => END,
    }
}

/// Sends the [len] bytes at [data] as one message, after those asked for
/// before; done once written.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bi_stream_send(req: i64, handle: i64, data: *const u8, len: usize) {
    let generation = generation();
    let message = unsafe { bytes(data, len) }.to_vec();
    match stream_of(handle) {
        Ok(stream) => {
            stream
                .out
                .enqueue(Out::Message(message, req, generation), |out| {
                    let (req, generation) = out.req();
                    answer(generation, req, Err(Fail::End("reset".into())));
                });
        }
        Err(fail) => answer(generation, req, Err(fail)),
    }
}

/// Sends the [len] bytes at [data] as one message without deflate (`flags = 0`),
/// after those asked for before; done once written.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bi_stream_send_raw(req: i64, handle: i64, data: *const u8, len: usize) {
    let generation = generation();
    let message = unsafe { bytes(data, len) }.to_vec();
    match stream_of(handle) {
        Ok(stream) => {
            stream
                .out
                .enqueue(Out::RawMessage(message, req, generation), |out| {
                    let (req, generation) = out.req();
                    answer(generation, req, Err(Fail::End("reset".into())));
                });
        }
        Err(fail) => answer(generation, req, Err(fail)),
    }
}

/// The next message: [OK] with its bytes; [END] once the other end
/// finished (or reset) the stream.
#[unsafe(no_mangle)]
pub extern "C" fn bi_stream_recv(req: i64, handle: i64) {
    spawn(req, async move {
        let stream = stream_of(handle)?;
        let mut recv = stream.recv.lock().await;
        let read = async {
            let mut header = [0u8; frame::HEADER];
            match recv.read_exact(&mut header).await {
                Ok(()) => {}
                Err(ReadExactError::FinishedEarly(0)) => return Err(Fail::End("finished".into())),
                Err(ReadExactError::FinishedEarly(_)) => {
                    return Err(Fail::Err("finished in a message".into()));
                }
                Err(ReadExactError::ReadError(e)) => return Err(Fail::End(e.to_string())),
            }
            let (len, flags) = frame::header(&header).map_err(Fail::Err)?;
            let mut body = vec![0u8; len];
            recv.read_exact(&mut body).await.map_err(|e| match e {
                ReadExactError::ReadError(e) => Fail::End(e.to_string()),
                other => Fail::Err(other.to_string()),
            })?;
            if flags & frame::DEFLATED != 0 && body.len() > frame::BLOCKING_THRESHOLD {
                match tokio::task::spawn_blocking(move || frame::decode(flags, body)).await {
                    Ok(res) => res.map_err(Fail::Err),
                    Err(e) => Err(Fail::Err(format!("decode task failed: {e}"))),
                }
            } else {
                frame::decode(flags, body).map_err(Fail::Err)
            }
        };
        let mut stop = stream.stop_reading.subscribe();
        if *stop.borrow_and_update() {
            return Err(Fail::End("reset".into()));
        }
        tokio::select! {
            message = read => Ok((message?, 0)),
            _ = stop.wait_for(|stop| *stop) => Err(Fail::End("reset".into())),
        }
    });
}

/// No more from this end, once what was asked before is written: the other
/// gets [END] once it read the rest.
#[unsafe(no_mangle)]
pub extern "C" fn bi_stream_finish(req: i64, handle: i64) {
    let generation = generation();
    match get(handle) {
        Some(Obj::Stream(stream)) => {
            stream.out.enqueue(Out::Finish(req, generation), |out| {
                let (req, generation) = out.req();
                answer(generation, req, Ok((Vec::new(), 0)));
            });
        }
        Some(Obj::StreamV3(stream)) => {
            stream.out.enqueue(OutV3::Finish(req, generation), |out| {
                let (req, generation) = out.req();
                answer(generation, req, Ok((Vec::new(), 0)));
            });
        }
        _ => answer(generation, req, Err(Fail::End("no such stream".into()))),
    }
}

/// Gives the stream up both ways, at once: a read under way ends, and what
/// is not written yet never is.
#[unsafe(no_mangle)]
pub extern "C" fn bi_stream_reset(handle: i64) {
    match get(handle) {
        Some(Obj::Stream(stream)) => {
            stream.stop_reading.send_replace(true);
            stream.reset.send_replace(true);
            runtime().spawn(async move {
                let _ = stream.recv.lock().await.stop(VarInt::from_u32(0));
            });
        }
        Some(Obj::StreamV3(stream)) => {
            stream.stop_reading.send_replace(true);
            stream.reset.send_replace(true);
            runtime().spawn(async move {
                let _ = stream.recv.lock().await.stop(VarInt::from_u32(0));
            });
        }
        _ => {}
    }
}

// --- Protocol v3 framed streams ---------------------------------------------------

/// Sends [len] bytes at [data] as a Protocol v3 6-byte framed message using
/// Zstd + `dict_v1` per `docs/protocol-v3.md`. `extra_flags` may carry
/// `RAW_PAYLOAD` (`0x04`), `IDEMPOTENT` (`0x08`), `END_OF_STREAM` (`0x10`), or
/// `MICRO_CONTROL` (`0x20`), never codec or reserved bits.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bi_stream_v3_send(
    req: i64,
    handle: i64,
    data: *const u8,
    len: usize,
    extra_flags: u8,
) {
    let generation = generation();
    let message = unsafe { bytes(data, len) }.to_vec();
    match stream_v3_of(handle) {
        Ok(stream) => {
            stream.out.enqueue(
                OutV3::Message(message, extra_flags, req, generation),
                |out| {
                    let (req, generation) = out.req();
                    answer(generation, req, Err(Fail::End("reset".into())));
                },
            );
        }
        Err(fail) => answer(generation, req, Err(fail)),
    }
}

/// Sends [len] bytes at [data] as a Protocol v3 6-byte framed message without
/// compression (`CODEC_RAW`, `dict_id = 0`).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bi_stream_v3_send_raw(
    req: i64,
    handle: i64,
    data: *const u8,
    len: usize,
    extra_flags: u8,
) {
    let generation = generation();
    let message = unsafe { bytes(data, len) }.to_vec();
    match stream_v3_of(handle) {
        Ok(stream) => {
            stream.out.enqueue(
                OutV3::RawMessage(message, extra_flags, req, generation),
                |out| {
                    let (req, generation) = out.req();
                    answer(generation, req, Err(Fail::End("reset".into())));
                },
            );
        }
        Err(fail) => answer(generation, req, Err(fail)),
    }
}

/// Receives the next Protocol v3 framed message.
/// On [OK]: `data` is the decoded payload bytes, and `value` packs:
/// - bits `0..7`: wire `flags` byte
/// - bits `8..15`: wire `dict_id` byte
/// - bit `16`: TLS-authoritative `is_early_data` (`recv.is_0rtt()`)
#[unsafe(no_mangle)]
pub extern "C" fn bi_stream_v3_recv(req: i64, handle: i64) {
    spawn(req, async move {
        let stream = stream_v3_of(handle)?;
        let is_early_data = stream.is_early_data;
        let mut recv = stream.recv.lock().await;
        let read = async {
            let mut header = [0u8; frame_v3::HEADER];
            match recv.read_exact(&mut header).await {
                Ok(()) => {}
                Err(ReadExactError::FinishedEarly(0)) => return Err(Fail::End("finished".into())),
                Err(ReadExactError::FinishedEarly(_)) => {
                    return Err(Fail::Err("finished in a v3 frame".into()));
                }
                Err(ReadExactError::ReadError(e)) => return Err(Fail::End(e.to_string())),
            }
            let (len, flags, dict_id) = frame_v3::header(&header).map_err(Fail::Err)?;
            let mut body = vec![0u8; len];
            recv.read_exact(&mut body).await.map_err(|e| match e {
                ReadExactError::ReadError(e) => Fail::End(e.to_string()),
                other => Fail::Err(other.to_string()),
            })?;
            let codec = flags & frame_v3::FLAG_CODEC_MASK;
            let decoded = if codec != frame_v3::CODEC_RAW
                && body.len() > frame_v3::BLOCKING_THRESHOLD
            {
                match tokio::task::spawn_blocking(move || frame_v3::decode(flags, dict_id, body))
                    .await
                {
                    Ok(res) => res.map_err(Fail::Err)?,
                    Err(e) => return Err(Fail::Err(format!("v3 decode task failed: {e}"))),
                }
            } else {
                frame_v3::decode(flags, dict_id, body).map_err(Fail::Err)?
            };
            let packed =
                i64::from(flags) | (i64::from(dict_id) << 8) | (i64::from(is_early_data) << 16);
            Ok((decoded, packed))
        };
        let mut stop = stream.stop_reading.subscribe();
        if *stop.borrow_and_update() {
            return Err(Fail::End("reset".into()));
        }
        tokio::select! {
            result = read => result,
            _ = stop.wait_for(|stop| *stop) => Err(Fail::End("reset".into())),
        }
    });
}

// --- Raw byte streams -------------------------------------------------------------

/// Writes raw bytes directly onto the stream without any framing or compression.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bi_raw_stream_write(req: i64, handle: i64, data: *const u8, len: usize) {
    let generation = generation();
    let payload = unsafe { bytes(data, len) }.to_vec();
    match raw_stream_of(handle) {
        Ok(stream) => {
            stream
                .out
                .enqueue(RawOut::Bytes(payload, req, generation), |out| {
                    let (req, generation) = out.req();
                    answer(generation, req, Err(Fail::End("reset".into())));
                });
        }
        Err(fail) => answer(generation, req, Err(fail)),
    }
}

/// Reads up to [max_len] raw bytes from the stream (defaults to 64 KiB when 0).
#[unsafe(no_mangle)]
pub extern "C" fn bi_raw_stream_read(req: i64, handle: i64, max_len: usize) {
    spawn(req, async move {
        let stream = raw_stream_of(handle)?;
        let cap = if max_len == 0 {
            DEFAULT_RAW_READ_LEN
        } else {
            max_len.min(MAX_RAW_READ_LEN)
        };
        let mut recv = stream.recv.lock().await;
        let mut stop = stream.stop_reading.subscribe();
        if *stop.borrow_and_update() {
            return Err(Fail::End("reset".into()));
        }
        let mut buf = vec![0u8; cap];
        tokio::select! {
            res = recv.read(&mut buf) => match res {
                Ok(Some(n)) => {
                    buf.truncate(n);
                    Ok((buf, 0))
                }
                Ok(None) => Err(Fail::End("finished".into())),
                Err(e) => Err(Fail::End(e.to_string())),
            },
            _ = stop.wait_for(|stop| *stop) => Err(Fail::End("reset".into())),
        }
    });
}

/// Finishes the send half of a raw byte stream once queued writes drain.
#[unsafe(no_mangle)]
pub extern "C" fn bi_raw_stream_finish(req: i64, handle: i64) {
    let generation = generation();
    match raw_stream_of(handle) {
        Ok(stream) => {
            stream.out.enqueue(RawOut::Finish(req, generation), |out| {
                let (req, generation) = out.req();
                answer(generation, req, Ok((Vec::new(), 0)));
            });
        }
        Err(fail) => answer(generation, req, Err(fail)),
    }
}

/// Resets both halves of a raw byte stream immediately.
#[unsafe(no_mangle)]
pub extern "C" fn bi_raw_stream_reset(handle: i64) {
    let Ok(stream) = raw_stream_of(handle) else {
        return;
    };
    stream.stop_reading.send_replace(true);
    stream.reset.send_replace(true);
    runtime().spawn(async move {
        let _ = stream.recv.lock().await.stop(VarInt::from_u32(0));
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key(byte: u8) -> PublicKey {
        SecretKey::from_bytes(&[byte; 32]).public()
    }

    #[test]
    fn peers_generation_stops_stale_hold_open() {
        let a = key(1);
        let b = key(2);
        let mut peers = Peers::default();

        // Timeout on latest connection keeps holding.
        let g1 = peers.open(a, 10);
        peers.close(a, 10, g1, true);
        assert!(peers.should_hold(a, g1));

        // Reconnect and then clean close invalidates g1 so it does not keep
        // dialing the old address for HOLD_FOR.
        let g2 = peers.open(a, 20);
        assert!(!peers.should_hold(a, g1));
        peers.close(a, 20, g2, false);
        assert!(!peers.should_hold(a, g1));
        assert!(!peers.should_hold(a, g2));

        // Repeated timeout supersedes the previous loop without stacking.
        let g3 = peers.open(a, 30);
        peers.close(a, 30, g3, true);
        let g4 = peers.open(a, 40);
        peers.close(a, 40, g4, true);
        assert!(!peers.should_hold(a, g3));
        assert!(peers.should_hold(a, g4));

        // Closing an older connection non-timeout does not invalidate the newer one.
        let g5 = peers.open(a, 50);
        let g6 = peers.open(a, 60);
        assert!(!peers.should_hold(a, g4));
        peers.close(a, 50, g5, false);
        assert!(!peers.should_hold(a, g5));
        assert!(!peers.should_hold(a, g6)); // still connected
        peers.close(a, 60, g6, true);
        assert!(peers.should_hold(a, g6));

        // Another peer is independent.
        let gb = peers.open(b, 1);
        peers.close(b, 1, gb, true);
        assert!(peers.should_hold(b, gb));
        assert!(peers.should_hold(a, g6));
    }

    #[test]
    fn effective_alpns_supports_multi_and_legacy() {
        let legacy: BindConfig = serde_json::from_str(r#"{"alpn":"baocode/link/2"}"#).unwrap();
        assert_eq!(
            effective_alpns(&legacy).unwrap(),
            vec![b"baocode/link/2".to_vec()]
        );
        assert!(legacy.hold_open);

        let multi: BindConfig = serde_json::from_str(
            r#"{"alpns":["baocode/v3","baocode/link/2","baocode/v3",""],"holdOpen":false,"enable0Rtt":true}"#,
        )
        .unwrap();
        assert_eq!(
            effective_alpns(&multi).unwrap(),
            vec![b"baocode/v3".to_vec(), b"baocode/link/2".to_vec()]
        );
        assert!(!multi.hold_open);
        assert!(multi.enable_0rtt);

        let empty: BindConfig = serde_json::from_str(r#"{"alpns":[]}"#).unwrap();
        assert!(effective_alpns(&empty).is_err());
    }

    #[test]
    fn parse_proxy_url_validates_schemes_and_host() {
        assert_eq!(
            parse_proxy_url("http://127.0.0.1:7890").unwrap().as_str(),
            "http://127.0.0.1:7890/"
        );
        assert_eq!(
            parse_proxy_url("https://proxy.example.com:8443")
                .unwrap()
                .scheme(),
            "https"
        );
        // `iroh-relay 1.4.1` only supports HTTP/HTTPS CONNECT proxies.
        assert!(parse_proxy_url("socks5://127.0.0.1:1080").is_err());
        assert!(parse_proxy_url("socks5h://127.0.0.1:1080").is_err());
        assert!(parse_proxy_url("").is_err());
        assert!(parse_proxy_url("ftp://127.0.0.1:21").is_err());
        assert!(parse_proxy_url("http:///no-host").is_err());
        assert!(parse_proxy_url("not a url").is_err());
    }

    #[test]
    fn worker_threads_clamped_between_2_and_8() {
        let w = worker_threads();
        assert!((2..=8).contains(&w));
    }

    #[tokio::test]
    async fn multi_alpn_raw_stream_priority_stats_and_hold_open_work_end_to_end() {
        let server_cfg = BindConfig {
            alpn: String::new(),
            alpns: Some(vec!["baocode/v3".into(), "baocode/link/2".into()]),
            proxy_url: None,
            hold_open: false,
            enable_0rtt: false,
            session_cache_path: None,
            relays: Vec::new(),
            port: 0,
            strict_port: false,
            ip: true,
            portmap: false,
            external_addrs: Vec::new(),
            allowed_direct_addrs: Vec::new(),
            accept: true,
            keep_alive_ms: 5_000,
            idle_timeout_ms: 20_000,
        };
        let client_cfg = BindConfig {
            alpn: "baocode/v3".into(),
            alpns: None,
            proxy_url: None,
            hold_open: false,
            enable_0rtt: false,
            session_cache_path: None,
            relays: Vec::new(),
            port: 0,
            strict_port: false,
            ip: true,
            portmap: false,
            external_addrs: Vec::new(),
            allowed_direct_addrs: Vec::new(),
            accept: false,
            keep_alive_ms: 5_000,
            idle_timeout_ms: 20_000,
        };
        let server_alpns = effective_alpns(&server_cfg).unwrap();
        let client_alpns = effective_alpns(&client_cfg).unwrap();
        let (server, server_selector) = bind(&[1u8; 32], &server_cfg, &server_alpns, 0)
            .await
            .ok()
            .unwrap();
        let (client, client_selector) = bind(&[2u8; 32], &client_cfg, &client_alpns, 0)
            .await
            .ok()
            .unwrap();
        let port = server.bound_sockets()[0].port();
        let addr = EndpointAddr::from_parts(
            server.id(),
            [TransportAddr::Ip(SocketAddr::from(([127, 0, 0, 1], port)))],
        );

        let accept_fut = async { server.accept().await.unwrap().await.unwrap() };
        let (c_conn, s_conn) = tokio::join!(client.connect(addr, b"baocode/v3"), accept_fut);
        let c_conn = c_conn.unwrap();
        assert_eq!(c_conn.alpn(), b"baocode/v3");
        assert_eq!(s_conn.alpn(), b"baocode/v3");

        // Open a raw bi-stream, set priority, exchange unframed bytes.
        let (mut c_send, mut c_recv) = c_conn.open_bi().await.unwrap();
        c_send.set_priority(100).unwrap();
        assert_eq!(c_send.priority().unwrap(), 100);
        c_send.write_all(b"raw-hello").await.unwrap();
        c_send.finish().unwrap();

        let (mut s_send, mut s_recv) = s_conn.accept_bi().await.unwrap();
        let mut buf = [0u8; 16];
        let n = s_recv.read(&mut buf).await.unwrap().unwrap();
        assert_eq!(&buf[..n], b"raw-hello");
        s_send.set_priority(-50).unwrap();
        s_send.write_all(b"raw-world").await.unwrap();
        s_send.finish().unwrap();

        let n = c_recv.read(&mut buf).await.unwrap().unwrap();
        assert_eq!(&buf[..n], b"raw-world");

        // Verify connection stats include AdaptiveController mode strictly as cubic on clean loopback.
        let stats = connection_stats_json(&c_conn);
        assert_eq!(stats["alpn"], "baocode/v3");
        assert!(stats["sentPackets"].as_u64().unwrap() > 0);
        assert!(stats["selected"]["cwnd"].as_u64().unwrap() > 0);
        assert_eq!(
            stats["selected"]["ccMode"].as_str(),
            Some("cubic"),
            "clean loopback must stay in cubic: {stats}"
        );

        // Verify ConnectionObj respects delayed hold_open toggling.
        let s_obj = ConnectionObj::accepted(
            s_conn,
            server.clone(),
            Connected::default(),
            server_selector,
            false,
        );
        assert!(!s_obj.hold_open_allowed.load(Ordering::Acquire));
        assert!(!s_obj.hold_open_started.load(Ordering::Acquire));
        assert!(s_obj.set_hold_open(true));
        assert!(s_obj.hold_open_allowed.load(Ordering::Acquire));
        assert!(s_obj.hold_open_started.load(Ordering::Acquire));
        assert!(s_obj.set_hold_open(false));
        assert!(!s_obj.hold_open_allowed.load(Ordering::Acquire));

        let c_obj = ConnectionObj::outbound(c_conn.clone(), client_selector);
        assert!(!c_obj.set_hold_open(true));

        c_conn.close(VarInt::from_u32(0), b"done");
        client.close().await;
        server.close().await;
    }

    #[tokio::test]
    async fn ordered_out_preserves_fifo_across_full_channel() {
        let (tx, mut rx) = mpsc::channel::<usize>(4);
        let (_reset_tx, reset_rx) = watch::channel(false);
        let out = OrderedOut::new(tx, reset_rx);
        let dropped = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        for i in 0..64 {
            let dropped = dropped.clone();
            out.enqueue(i, move |_| {
                dropped.fetch_add(1, Ordering::Relaxed);
            });
        }
        let mut got = Vec::new();
        for _ in 0..64 {
            got.push(rx.recv().await.unwrap());
        }
        assert_eq!(dropped.load(Ordering::Relaxed), 0);
        assert_eq!(got, (0..64).collect::<Vec<_>>());

        // After the overflow drains, the next enqueue returns to the fast path
        // and clears the completed ticket rather than spawning forever.
        tokio::task::yield_now().await;
        out.enqueue(64, |_| {});
        assert_eq!(rx.recv().await.unwrap(), 64);
        assert!(out.tail.lock().unwrap().is_none());
    }

    #[tokio::test]
    async fn raw_write_loop_mid_write_reset_sends_reset_not_eof() {
        let server_cfg = BindConfig {
            alpn: "baocode/test-reset".into(),
            alpns: None,
            proxy_url: None,
            hold_open: false,
            enable_0rtt: false,
            session_cache_path: None,
            relays: Vec::new(),
            port: 0,
            strict_port: false,
            ip: true,
            portmap: false,
            external_addrs: Vec::new(),
            allowed_direct_addrs: Vec::new(),
            accept: true,
            keep_alive_ms: 5_000,
            idle_timeout_ms: 20_000,
        };
        let client_cfg = BindConfig {
            alpn: "baocode/test-reset".into(),
            alpns: None,
            proxy_url: None,
            hold_open: false,
            enable_0rtt: false,
            session_cache_path: None,
            relays: Vec::new(),
            port: 0,
            strict_port: false,
            ip: true,
            portmap: false,
            external_addrs: Vec::new(),
            allowed_direct_addrs: Vec::new(),
            accept: false,
            keep_alive_ms: 5_000,
            idle_timeout_ms: 20_000,
        };
        let alpns = effective_alpns(&server_cfg).unwrap();
        let (server, _) = bind(&[3u8; 32], &server_cfg, &alpns, 0).await.unwrap();
        let (client, _) = bind(&[4u8; 32], &client_cfg, &alpns, 0).await.unwrap();
        let port = server.bound_sockets()[0].port();
        let addr = EndpointAddr::from_parts(
            server.id(),
            [TransportAddr::Ip(SocketAddr::from(([127, 0, 0, 1], port)))],
        );

        let accept_fut = async { server.accept().await.unwrap().await.unwrap() };
        let (c_conn, s_conn) =
            tokio::join!(client.connect(addr, b"baocode/test-reset"), accept_fut);
        let c_conn = c_conn.unwrap();

        let (c_send, _c_recv) = c_conn.open_bi().await.unwrap();
        let (tx, rx) = mpsc::channel(4);
        let (reset_tx, reset_rx) = watch::channel(false);
        let (_prio_tx, prio_rx) = watch::channel(0);
        let writer = tokio::spawn(raw_write_loop(c_send, rx, reset_rx, prio_rx));

        // Enqueue a payload larger than the initial flow-control window so
        // `write_chunked` is actively paused mid-write when reset triggers.
        let big = vec![0xABu8; 16 << 20];
        tx.send(RawOut::Bytes(big, 1, 0)).await.unwrap();

        let (_s_send, mut s_recv) = s_conn.accept_bi().await.unwrap();
        let mut first = [0u8; 1024];
        let n = s_recv.read(&mut first).await.unwrap().unwrap();
        assert!(n > 0);

        // Trigger reset mid-write; peer must observe a read error (reset), NOT EOF.
        reset_tx.send_replace(true);
        writer.await.unwrap();

        let mut buf = vec![0u8; 64 * 1024];
        let saw_error = loop {
            match s_recv.read(&mut buf).await {
                Ok(Some(_)) => continue,
                Ok(None) => break false,
                Err(_) => break true,
            }
        };
        assert!(saw_error, "peer saw clean EOF instead of stream reset");

        c_conn.close(VarInt::from_u32(0), b"done");
        client.close().await;
        server.close().await;
    }

    #[tokio::test]
    async fn accepted_0rtt_reports_completed1rtt_for_pure_1rtt_connection() {
        let server_cfg = BindConfig {
            alpn: "baocode/v3".into(),
            alpns: None,
            proxy_url: None,
            hold_open: false,
            enable_0rtt: true,
            session_cache_path: None,
            relays: Vec::new(),
            port: 0,
            strict_port: false,
            ip: true,
            portmap: false,
            external_addrs: Vec::new(),
            allowed_direct_addrs: Vec::new(),
            accept: true,
            keep_alive_ms: 5_000,
            idle_timeout_ms: 20_000,
        };
        let client_cfg = BindConfig {
            alpn: "baocode/v3".into(),
            alpns: None,
            proxy_url: None,
            hold_open: false,
            enable_0rtt: false,
            session_cache_path: None,
            relays: Vec::new(),
            port: 0,
            strict_port: false,
            ip: true,
            portmap: false,
            external_addrs: Vec::new(),
            allowed_direct_addrs: Vec::new(),
            accept: false,
            keep_alive_ms: 5_000,
            idle_timeout_ms: 20_000,
        };
        let alpns = effective_alpns(&server_cfg).unwrap();
        let (server, server_selector) = bind(&[51u8; 32], &server_cfg, &alpns, 0).await.unwrap();
        let (client, _) = bind(&[52u8; 32], &client_cfg, &alpns, 0).await.unwrap();
        let port = server.bound_sockets()[0].port();
        let addr = EndpointAddr::from_parts(
            server.id(),
            [TransportAddr::Ip(SocketAddr::from(([127, 0, 0, 1], port)))],
        );
        let permit = Arc::new(tokio::sync::Semaphore::new(1))
            .try_acquire_owned()
            .unwrap();
        let accept_fut = async {
            let incoming = server.accept().await.unwrap();
            let zrtt = incoming.accept().unwrap().into_0rtt();
            let (obj, watch_fut) = ConnectionObj::accepted_0rtt(
                zrtt,
                server.clone(),
                Connected::default(),
                server_selector.clone(),
                false,
                permit,
            );
            tokio::spawn(watch_fut);
            obj
        };
        let (c_conn, s_obj) = tokio::join!(client.connect(addr, b"baocode/v3"), accept_fut);
        let c_conn = c_conn.unwrap();
        let mut rx = s_obj.confirmed.clone();
        let state = rx.wait_for(|s| !s.is_pending()).await.unwrap().clone();
        assert_eq!(state.status_str(), "completed1Rtt");
        assert!(!s_obj.is_zero_rtt_attempted());

        c_conn.close(VarInt::from_u32(0), b"done");
        client.close().await;
        server.close().await;
    }
}
