//! Rootless cross-platform userspace weak-network harness (`NetBench`).
//!
//! [`ImpairedUdpProxy`] sits between two loopback UDP endpoints on macOS,
//! Windows, or Linux (no root, no `tc`/`netem`, no kernel extensions) and
//! injects configurable impairments in both directions:
//! - Fixed one-way delay (half of configured RTT)
//! - Uniform jitter (`+/- jitter`)
//! - Independent random packet loss and Gilbert-Elliott burst loss
//! - Token-bucket bandwidth cap (bytes per second)
//! - Blackhole outage toggle (drops 100% of packets)
//! - NAT port remapping (rebinds upstream socket to a new ephemeral port)

#![cfg(test)]

use std::{
    net::SocketAddr,
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};

use tokio::{
    net::UdpSocket,
    sync::{Mutex, watch},
};

/// Network impairment profile applied independently in each direction.
#[derive(Debug, Clone)]
pub struct ImpairmentProfile {
    /// Total round-trip delay added (half applied per direction).
    pub rtt: Duration,
    /// Half-range uniform jitter added per direction.
    pub jitter: Duration,
    /// Independent packet loss probability in `[0.0, 1.0]`.
    pub loss_rate: f64,
    /// Optional Gilbert-Elliott burst loss transition probabilities:
    /// `(p_good_to_bad, p_bad_to_good)`.
    pub burst_loss: Option<(f64, f64)>,
    /// Optional token-bucket bandwidth cap in bits per second (per direction).
    pub bandwidth_bps: Option<u64>,
    /// Token bucket burst capacity in bytes.
    pub burst_bytes: usize,
}

impl ImpairmentProfile {
    /// Clean LAN / loopback baseline (zero added delay/loss).
    #[allow(dead_code)]
    pub fn lan() -> Self {
        Self {
            rtt: Duration::from_millis(0),
            jitter: Duration::from_millis(0),
            loss_rate: 0.0,
            burst_loss: None,
            bandwidth_bps: None,
            burst_bytes: 64 * 1024,
        }
    }

    /// Typical mobile profile from `docs/protocol-v3.md` Section 9.1.
    #[allow(dead_code)]
    pub fn typical_mobile() -> Self {
        Self {
            rtt: Duration::from_millis(80),
            jitter: Duration::from_millis(15),
            loss_rate: 0.005,
            burst_loss: None,
            bandwidth_bps: Some(10_000_000),
            burst_bytes: 64 * 1024,
        }
    }

    /// Harsh weak-network profile from `docs/protocol-v3.md` Section 9.1:
    /// 500 ms RTT ± 80 ms jitter, 2% loss, 1 Mbps cap.
    pub fn harsh_weak() -> Self {
        Self {
            rtt: Duration::from_millis(500),
            jitter: Duration::from_millis(80),
            loss_rate: 0.02,
            burst_loss: None,
            bandwidth_bps: Some(1_000_000),
            burst_bytes: 32 * 1024,
        }
    }
}

/// Deterministic XorShift64 PRNG so NetBench results are reproducible.
struct Rng(u64);

impl Rng {
    fn new(seed: u64) -> Self {
        Self(seed.max(1))
    }

    fn next_u64(&mut self) -> u64 {
        let mut x = self.0;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        self.0 = x;
        x
    }

    fn next_f64(&mut self) -> f64 {
        (self.next_u64() >> 11) as f64 / ((1u64 << 53) as f64)
    }
}

struct DirectionState {
    rng: Rng,
    in_bad_burst: bool,
    tokens: f64,
    last_refill: Instant,
}

impl DirectionState {
    fn new(seed: u64, burst_bytes: usize) -> Self {
        Self {
            rng: Rng::new(seed),
            in_bad_burst: false,
            tokens: burst_bytes as f64,
            last_refill: Instant::now(),
        }
    }

    fn should_drop(&mut self, profile: &ImpairmentProfile) -> bool {
        if let Some((p_gb, p_bg)) = profile.burst_loss {
            let r = self.rng.next_f64();
            if self.in_bad_burst {
                if r < p_bg {
                    self.in_bad_burst = false;
                }
            } else if r < p_gb {
                self.in_bad_burst = true;
            }
            if self.in_bad_burst {
                return true;
            }
        }
        profile.loss_rate > 0.0 && self.rng.next_f64() < profile.loss_rate
    }

    fn delay_for(&mut self, profile: &ImpairmentProfile, pkt_len: usize) -> Duration {
        let half_rtt = profile.rtt / 2;
        let jitter_offset = if profile.jitter.is_zero() {
            Duration::ZERO
        } else {
            let range = profile.jitter.as_micros() as i64;
            let sample = ((self.rng.next_f64() * 2.0 - 1.0) * range as f64) as i64;
            let base = half_rtt.as_micros() as i64;
            return Duration::from_micros((base + sample).max(0) as u64)
                + self.rate_wait(profile, pkt_len);
        };
        half_rtt + jitter_offset + self.rate_wait(profile, pkt_len)
    }

    fn rate_wait(&mut self, profile: &ImpairmentProfile, pkt_len: usize) -> Duration {
        let Some(bps) = profile.bandwidth_bps else {
            return Duration::ZERO;
        };
        if bps == 0 {
            return Duration::from_secs(1);
        }
        let bytes_per_sec = (bps as f64) / 8.0;
        let now = Instant::now();
        let elapsed = now
            .saturating_duration_since(self.last_refill)
            .as_secs_f64();
        self.last_refill = now;
        self.tokens = (self.tokens + elapsed * bytes_per_sec).min(profile.burst_bytes as f64);
        self.tokens -= pkt_len as f64;
        if self.tokens >= 0.0 {
            Duration::ZERO
        } else {
            Duration::from_secs_f64((-self.tokens) / bytes_per_sec)
        }
    }
}

/// Handle to a running userspace UDP impairment proxy.
pub struct ImpairedUdpProxy {
    front_addr: SocketAddr,
    blackhole: Arc<AtomicBool>,
    rebind_tx: watch::Sender<u64>,
    stop_tx: watch::Sender<bool>,
    pub dropped_packets: Arc<AtomicU64>,
    pub forwarded_packets: Arc<AtomicU64>,
}

impl ImpairedUdpProxy {
    /// Spawns a bidirectional proxy listening on `127.0.0.1:0` and forwarding
    /// packets to `backend_addr` under `profile`.
    pub async fn start(backend_addr: SocketAddr, profile: ImpairmentProfile) -> Self {
        let front = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let front_addr = front.local_addr().unwrap();
        let initial_back = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let back_slot = Arc::new(Mutex::new(initial_back.clone()));
        let client_addr: Arc<Mutex<Option<SocketAddr>>> = Arc::new(Mutex::new(None));
        let blackhole = Arc::new(AtomicBool::new(false));
        let dropped_packets = Arc::new(AtomicU64::new(0));
        let forwarded_packets = Arc::new(AtomicU64::new(0));
        let (rebind_tx, mut rebind_rx) = watch::channel(0u64);
        let (stop_tx, stop_rx) = watch::channel(false);

        // Client -> Backend loop.
        {
            let front = front.clone();
            let back_slot = back_slot.clone();
            let client_addr = client_addr.clone();
            let blackhole = blackhole.clone();
            let dropped = dropped_packets.clone();
            let forwarded = forwarded_packets.clone();
            let profile = profile.clone();
            let mut stop = stop_rx.clone();
            tokio::spawn(async move {
                let mut state = DirectionState::new(0xC1_1E77, profile.burst_bytes);
                let mut buf = vec![0u8; 65535];
                loop {
                    let recv = tokio::select! {
                        _ = stop.wait_for(|v| *v) => return,
                        r = front.recv_from(&mut buf) => r,
                    };
                    let Ok((n, src)) = recv else { return };
                    *client_addr.lock().await = Some(src);
                    if blackhole.load(Ordering::Acquire) || state.should_drop(&profile) {
                        dropped.fetch_add(1, Ordering::Relaxed);
                        continue;
                    }
                    let delay = state.delay_for(&profile, n);
                    let pkt = buf[..n].to_vec();
                    let back = back_slot.lock().await.clone();
                    let forwarded = forwarded.clone();
                    tokio::spawn(async move {
                        if !delay.is_zero() {
                            tokio::time::sleep(delay).await;
                        }
                        if back.send_to(&pkt, backend_addr).await.is_ok() {
                            forwarded.fetch_add(1, Ordering::Relaxed);
                        }
                    });
                }
            });
        }

        // Backend -> Client loop (supports NAT port remapping via `remap_nat_port`).
        {
            let front = front.clone();
            let back_slot = back_slot.clone();
            let client_addr = client_addr.clone();
            let blackhole = blackhole.clone();
            let dropped = dropped_packets.clone();
            let forwarded = forwarded_packets.clone();
            let mut stop = stop_rx;
            tokio::spawn(async move {
                let mut state = DirectionState::new(0xB4_C5E7, profile.burst_bytes);
                let mut buf = vec![0u8; 65535];
                let mut current_back = initial_back;
                loop {
                    let mut do_rebind = false;
                    let recv = tokio::select! {
                        _ = stop.wait_for(|v| *v) => return,
                        changed = rebind_rx.changed() => {
                            if changed.is_err() {
                                return;
                            }
                            do_rebind = true;
                            Err(std::io::Error::other("rebind"))
                        }
                        r = current_back.recv_from(&mut buf) => r,
                    };
                    if do_rebind {
                        if let Ok(new_sock) = UdpSocket::bind("127.0.0.1:0").await {
                            let new_sock = Arc::new(new_sock);
                            *back_slot.lock().await = new_sock.clone();
                            current_back = new_sock;
                        }
                        continue;
                    }
                    let Ok((n, _src)) = recv else { continue };
                    let Some(dst) = *client_addr.lock().await else {
                        continue;
                    };
                    if blackhole.load(Ordering::Acquire) || state.should_drop(&profile) {
                        dropped.fetch_add(1, Ordering::Relaxed);
                        continue;
                    }
                    let delay = state.delay_for(&profile, n);
                    let pkt = buf[..n].to_vec();
                    let front = front.clone();
                    let forwarded = forwarded.clone();
                    tokio::spawn(async move {
                        if !delay.is_zero() {
                            tokio::time::sleep(delay).await;
                        }
                        if front.send_to(&pkt, dst).await.is_ok() {
                            forwarded.fetch_add(1, Ordering::Relaxed);
                        }
                    });
                }
            });
        }

        Self {
            front_addr,
            blackhole,
            rebind_tx,
            stop_tx,
            dropped_packets,
            forwarded_packets,
        }
    }

    pub fn front_addr(&self) -> SocketAddr {
        self.front_addr
    }

    #[allow(dead_code)]
    pub fn set_blackhole(&self, enabled: bool) {
        self.blackhole.store(enabled, Ordering::Release);
    }

    /// Simulates NAT port remapping by replacing the upstream UDP socket with a
    /// freshly bound ephemeral port.
    #[allow(dead_code)]
    pub fn remap_nat_port(&self) {
        self.rebind_tx.send_modify(|v| *v = v.wrapping_add(1));
    }
}

impl Drop for ImpairedUdpProxy {
    fn drop(&mut self) {
        let _ = self.stop_tx.send(true);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        BindConfig, adaptive_cc::ActiveCc, bind, connection_stats_json, effective_alpns, frame_v3,
    };
    use iroh::{
        Endpoint, EndpointAddr, RelayMode, SecretKey, TransportAddr,
        endpoint::{
            NetReportConfig, PortmapperConfig, QuicTransportConfig, VarInt, ZeroRttStatus, presets,
            transports::{Addr, PathSelection, PathSelectionContext, PathSelector},
        },
    };

    /// Test-only selector that keeps 100% of client traffic pinned to the
    /// `ImpairedUdpProxy` socket so `iroh` cannot bypass impairment via QNT
    /// direct-address migration onto loopback or LAN interfaces.
    #[derive(Debug)]
    struct PinToAddrSelector(SocketAddr);

    impl PathSelector for PinToAddrSelector {
        fn select(&self, ctx: &PathSelectionContext<'_>) -> PathSelection {
            let mut sel = PathSelection::none();
            for psd in ctx.paths() {
                if let Addr::Ip(addr) = psd.network_path().remote()
                    && addr == self.0
                {
                    sel.set(&psd);
                    return sel;
                }
            }
            sel
        }
    }

    async fn bind_with_selector(
        secret: &[u8; 32],
        alpn: &str,
        selector: Arc<dyn PathSelector>,
    ) -> Endpoint {
        let transport = QuicTransportConfig::builder()
            .initial_rtt(crate::TUNED_INITIAL_RTT)
            .max_concurrent_bidi_streams(VarInt::from_u32(crate::TUNED_MAX_CONCURRENT_BIDI_STREAMS))
            .congestion_controller_factory(Arc::new(
                crate::adaptive_cc::AdaptiveControllerConfig::default(),
            ))
            .build();
        let mut net_report = NetReportConfig::default();
        net_report.captive_portal_check = false;
        Endpoint::builder(presets::Minimal)
            .secret_key(SecretKey::from_bytes(secret))
            .alpns(vec![alpn.as_bytes().to_vec()])
            .relay_mode(RelayMode::Disabled)
            .net_report_config(net_report)
            .portmapper_config(PortmapperConfig::Disabled)
            .transport_config(transport)
            .path_selector(selector)
            .bind()
            .await
            .unwrap()
    }

    fn test_config(alpn: &str, accept: bool, enable_0rtt: bool) -> BindConfig {
        BindConfig {
            alpn: alpn.into(),
            alpns: None,
            proxy_url: None,
            hold_open: false,
            enable_0rtt,
            session_cache_path: None,
            relays: Vec::new(),
            port: 0,
            strict_port: false,
            ip: true,
            portmap: false,
            external_addrs: Vec::new(),
            allowed_direct_addrs: Vec::new(),
            accept,
            keep_alive_ms: 5_000,
            idle_timeout_ms: 20_000,
        }
    }

    #[tokio::test]
    async fn netbench_proxy_blackhole_and_nat_remap() {
        let backend = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let backend_addr = backend.local_addr().unwrap();
        let client = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let proxy = ImpairedUdpProxy::start(backend_addr, ImpairmentProfile::lan()).await;

        client.send_to(b"one", proxy.front_addr()).await.unwrap();
        let mut buf = [0u8; 64];
        let (n, peer1) = tokio::time::timeout(Duration::from_secs(2), backend.recv_from(&mut buf))
            .await
            .unwrap()
            .unwrap();
        assert_eq!(&buf[..n], b"one");

        // Blackhole drops packet.
        proxy.set_blackhole(true);
        client.send_to(b"drop", proxy.front_addr()).await.unwrap();
        assert!(
            tokio::time::timeout(Duration::from_millis(120), backend.recv_from(&mut buf))
                .await
                .is_err()
        );
        assert!(proxy.dropped_packets.load(Ordering::Relaxed) >= 1);

        // Resume + NAT port remap changes upstream source port.
        proxy.set_blackhole(false);
        proxy.remap_nat_port();
        tokio::time::sleep(Duration::from_millis(30)).await;
        client.send_to(b"two", proxy.front_addr()).await.unwrap();
        let (n, peer2) = tokio::time::timeout(Duration::from_secs(2), backend.recv_from(&mut buf))
            .await
            .unwrap()
            .unwrap();
        assert_eq!(&buf[..n], b"two");
        assert_ne!(peer1.port(), peer2.port());
    }

    #[tokio::test]
    async fn netbench_harsh_weak_compression_priority_and_adaptive_cc() {
        let s_cfg = test_config("baocode/v3", true, true);
        let alpns = effective_alpns(&s_cfg).unwrap();
        let server = bind(&[31u8; 32], &s_cfg, &alpns, 0).await.unwrap().0;
        let backend_port = server.bound_sockets()[0].port();
        let backend_addr = SocketAddr::from(([127, 0, 0, 1], backend_port));

        // Harsh weak profile: 500ms RTT +/- 80ms jitter, 2% loss, 1 Mbps cap.
        let proxy = ImpairedUdpProxy::start(backend_addr, ImpairmentProfile::harsh_weak()).await;
        let client = bind_with_selector(
            &[32u8; 32],
            "baocode/v3",
            Arc::new(PinToAddrSelector(proxy.front_addr())),
        )
        .await;
        let via_proxy =
            EndpointAddr::from_parts(server.id(), [TransportAddr::Ip(proxy.front_addr())]);

        let accept_task = tokio::spawn({
            let server = server.clone();
            async move {
                let conn = server.accept().await.unwrap().await.unwrap();
                // Serve 1 low-priority bulk stream + 1 high-priority control echo stream.
                let mut tasks = Vec::new();
                for _ in 0..2 {
                    let (mut send, mut recv) = conn.accept_bi().await.unwrap();
                    tasks.push(tokio::spawn(async move {
                        let mut first = [0u8; 1];
                        if recv.read_exact(&mut first).await.is_err() {
                            return;
                        }
                        if first[0] == b'B' {
                            // Low priority 512 KiB bulk transfer (takes ~4s at 1 Mbps).
                            send.set_priority(-50).unwrap();
                            let blob = vec![0x5Au8; 512 * 1024];
                            let _ = send.write_all(&blob).await;
                            let _ = send.finish();
                        } else {
                            // High priority control echo using 15B v3 micro ping/pong.
                            send.set_priority(100).unwrap();
                            let mut hdr = [0u8; frame_v3::HEADER];
                            while recv.read_exact(&mut hdr).await.is_ok() {
                                let (len, flags, dict_id) = frame_v3::header(&hdr).unwrap();
                                let mut body = vec![0u8; len];
                                recv.read_exact(&mut body).await.unwrap();
                                let raw = frame_v3::decode(flags, dict_id, body).unwrap();
                                let (_, ts) = frame_v3::decode_micro_control(&raw).unwrap();
                                let pong = frame_v3::encode_micro_pong(ts);
                                send.write_all(&pong).await.unwrap();
                            }
                        }
                    }));
                }
                for t in tasks {
                    let _ = t.await;
                }
                // Keep the server-side Connection alive until the client finishes
                // reading all buffered stream bytes and closes cleanly.
                let _ = conn.closed().await;
            }
        });

        let t_conn = Instant::now();
        let conn = client.connect(via_proxy, b"baocode/v3").await.unwrap();
        let connect_ms = t_conn.elapsed().as_millis();

        // Start bulk download on LOW (-50) stream.
        let (mut bulk_send, mut bulk_recv) = conn.open_bi().await.unwrap();
        bulk_send.set_priority(-50).unwrap();
        bulk_send.write_all(b"B").await.unwrap();
        bulk_send.finish().unwrap();
        let bulk_task = tokio::spawn(async move {
            let mut total = 0usize;
            let mut buf = vec![0u8; 32 * 1024];
            while let Some(n) = bulk_recv.read(&mut buf).await.unwrap() {
                total += n;
            }
            total
        });

        // Simultaneously send 4 CRITICAL (+100) micro-PINGs while bulk flows.
        let (mut ctrl_send, mut ctrl_recv) = conn.open_bi().await.unwrap();
        ctrl_send.set_priority(100).unwrap();
        ctrl_send.write_all(b"C").await.unwrap();
        let mut ping_rtts_ms = Vec::new();
        for seq in 0u64..4 {
            let t0 = Instant::now();
            let ping = frame_v3::encode_micro_ping(seq);
            ctrl_send.write_all(&ping).await.unwrap();
            let mut hdr = [0u8; frame_v3::HEADER];
            ctrl_recv.read_exact(&mut hdr).await.unwrap();
            let (len, flags, dict_id) = frame_v3::header(&hdr).unwrap();
            let mut body = vec![0u8; len];
            ctrl_recv.read_exact(&mut body).await.unwrap();
            let decoded = frame_v3::decode(flags, dict_id, body).unwrap();
            assert_eq!(
                frame_v3::decode_micro_control(&decoded).unwrap(),
                (frame_v3::MICRO_PONG, seq)
            );
            ping_rtts_ms.push(t0.elapsed().as_millis());
        }
        ctrl_send.finish().unwrap();

        let bulk_bytes = bulk_task.await.unwrap();
        assert_eq!(bulk_bytes, 512 * 1024);

        let stats = connection_stats_json(&conn);
        let cc_mode = stats["selected"]["ccMode"].as_str().unwrap_or("unknown");
        let max_ping_ms = *ping_rtts_ms.iter().max().unwrap();
        println!(
            "NETBENCH harsh_weak (500ms RTT ±80ms, 2% loss, 1 Mbps): connect={connect_ms}ms, ctrl_rtts_ms={ping_rtts_ms:?}, max_ctrl={max_ping_ms}ms, bulk={bulk_bytes}B, cc_mode={cc_mode}, dropped={}, forwarded={}",
            proxy.dropped_packets.load(Ordering::Relaxed),
            proxy.forwarded_packets.load(Ordering::Relaxed)
        );
        // AdaptiveController MUST have switched from Cubic to Bbr3 on 500ms RTT / loss.
        assert!(
            proxy.forwarded_packets.load(Ordering::Relaxed) >= 50,
            "traffic bypassed ImpairedUdpProxy: forwarded={}",
            proxy.forwarded_packets.load(Ordering::Relaxed)
        );
        assert_eq!(
            cc_mode,
            ActiveCc::Bbr3.as_str(),
            "expected Bbr3 on harsh weak network, stats={stats}"
        );
        // Control stream must stay responsive during bulk download (well below serial starvation).
        assert!(
            max_ping_ms < 2_500,
            "control ping starved by bulk download: {ping_rtts_ms:?}"
        );

        conn.close(VarInt::from_u32(0), b"done");
        let _ = accept_task.await;
        client.close().await;
        server.close().await;
    }

    #[tokio::test]
    async fn netbench_zero_rtt_second_connection_uses_early_data() {
        let s_cfg = test_config("baocode/v3", true, true);
        let c_cfg = test_config("baocode/v3", false, true);
        let alpns = effective_alpns(&s_cfg).unwrap();
        let server = bind(&[41u8; 32], &s_cfg, &alpns, 0).await.unwrap().0;
        let client = bind(&[42u8; 32], &c_cfg, &alpns, 0).await.unwrap().0;
        let port = server.bound_sockets()[0].port();
        let addr = EndpointAddr::from_parts(
            server.id(),
            [TransportAddr::Ip(SocketAddr::from(([127, 0, 0, 1], port)))],
        );

        let saw_early_data = Arc::new(AtomicBool::new(false));
        let saw_early_clone = saw_early_data.clone();
        let server_task = tokio::spawn({
            let server = server.clone();
            async move {
                for round in 0..2 {
                    let incoming = server.accept().await.unwrap();
                    let accepting = incoming.accept().unwrap();
                    let conn = accepting.into_0rtt();
                    let (mut send, mut recv) = conn.accept_bi().await.unwrap();
                    if round == 1 && recv.is_0rtt() {
                        saw_early_clone.store(true, Ordering::Release);
                    }
                    let mut buf = [0u8; 15];
                    recv.read_exact(&mut buf).await.unwrap();
                    send.write_all(&buf).await.unwrap();
                    send.finish().unwrap();
                    let _ = conn.handshake_completed().await.unwrap();
                }
            }
        });

        // Connection 1: 1-RTT handshake primes in-memory TLS ticket cache.
        let conn1 = client.connect(addr.clone(), b"baocode/v3").await.unwrap();
        let (mut s1, mut r1) = conn1.open_bi().await.unwrap();
        s1.write_all(&frame_v3::encode_micro_ping(1)).await.unwrap();
        let mut echo = [0u8; 15];
        r1.read_exact(&mut echo).await.unwrap();
        // Give the server a brief moment to deliver the NewSessionTicket before closing.
        tokio::time::sleep(Duration::from_millis(50)).await;
        conn1.close(VarInt::from_u32(0), b"prime");

        // Connection 2: attempts real 0-RTT early data on the same Endpoint.
        let connecting = client
            .connect_with_opts(addr, b"baocode/v3", Default::default())
            .await
            .unwrap();
        let zrtt = connecting
            .into_0rtt()
            .expect("second connection should have cached TLS 0-RTT ticket");
        let (mut s2, mut r2) = zrtt.open_bi().await.unwrap();
        s2.write_all(&frame_v3::encode_micro_ping(2)).await.unwrap();
        let status = zrtt.handshake_completed().await.unwrap();
        assert!(
            matches!(status, ZeroRttStatus::Accepted(_)),
            "expected 0-RTT Accepted"
        );
        r2.read_exact(&mut echo).await.unwrap();
        assert!(
            saw_early_data.load(Ordering::Acquire),
            "server must observe TLS-authoritative recv.is_0rtt() == true"
        );

        server_task.await.unwrap();
        client.close().await;
        server.close().await;
    }
}
