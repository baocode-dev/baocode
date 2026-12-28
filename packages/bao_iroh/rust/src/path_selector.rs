//! Custom [`PathSelector`] with virtual/TUN address demotion and fast
//! blackhole failover to relay paths (addresses #1572).
//!
//! Features:
//! - Preserves `iroh`'s default biased-RTT ordering (IPv6 gets a 3ms advantage
//!   over IPv4; relay is normally backup; 5ms stickiness prevents flapping).
//! - Demotes direct paths in RFC 2544 benchmark / Fake-IP space
//!   (`198.18.0.0/15`, including IPv4-mapped IPv6 `::ffff:198.18.0.0/111`)
//!   below relay paths so TUN/proxy fake-IP interfaces cannot hijack traffic.
//!   (Note: `iroh`'s `FourTuple` exposes socket IP addresses only, not OS
//!   interface names.)
//! - Monitors `PathStats::black_holes_detected` and sustained zero-response
//!   packet sends on direct IP paths, immediately penalizing dead direct paths
//!   and failing over to an available relay path with exponential cooldown
//!   (`5s -> 15s -> 30s -> 60s`), resetting baselines automatically when a new
//!   connection restarts counters from zero.
//! - Bounds tracked path-health state to [`MAX_HEALTH_ENTRIES`] with stale
//!   eviction so long-running endpoints do not leak memory across NAT rebinds.
//! - Optionally restricts direct IP selection to `allowed_direct_addrs` for
//!   strict proxy routing or deterministic `NetBench` proxy testing.

use std::{
    collections::{HashMap, HashSet},
    net::{IpAddr, Ipv4Addr, SocketAddr},
    sync::{
        Mutex,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};

use iroh::endpoint::transports::{
    Addr, AddrKind, FourTuple, PathSelection, PathSelectionContext, PathSelectionData, PathSelector,
};
use serde::Serialize;

/// How much IPv6 is preferred over IPv4 within the primary tier.
const IPV6_RTT_ADVANTAGE: Duration = Duration::from_millis(3);

/// Stickiness threshold for same-tier RTT comparisons to avoid flapping.
const RTT_SWITCHING_MIN: Duration = Duration::from_millis(5);

/// Minimum newly sent packets without any received datagrams on a direct path
/// before treating it as a silent blackhole.
const BLACKHOLE_SILENT_PACKETS: u64 = 12;

/// Minimum elapsed time since observing inbound traffic on a direct path
/// before silent-blackhole penalty triggers.
const BLACKHOLE_SILENT_DURATION: Duration = Duration::from_millis(2_500);

/// Exponential cooldown steps when penalizing a blackholed direct path.
const PENALTY_STEPS_SECS: &[u64] = &[5, 15, 30, 60];

/// Upper bound on tracked path entries to prevent unbounded memory growth.
const MAX_HEALTH_ENTRIES: usize = 1024;

/// Unpenalized entries idle longer than this are eligible for eviction first.
const STALE_HEALTH_AGE: Duration = Duration::from_secs(300);

/// Returns `true` if `ip` belongs to the RFC 2544 benchmarking range
/// `198.18.0.0/15` (commonly reused as Fake-IP space by TUN/VPN proxies),
/// including IPv4-mapped IPv6 addresses (`::ffff:198.18.0.0/111`).
pub fn is_virtual_or_benchmark_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => is_benchmark_v4(v4),
        IpAddr::V6(v6) => v6.to_ipv4_mapped().is_some_and(is_benchmark_v4),
    }
}

fn is_benchmark_v4(v4: Ipv4Addr) -> bool {
    let octets = v4.octets();
    octets[0] == 198 && (octets[1] == 18 || octets[1] == 19)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum PathTier {
    /// Healthy direct IPv4/IPv6 or custom transport.
    Primary,
    /// Relay fallback (normal backup).
    Backup,
    /// Demoted Fake-IP / `198.18.0.0/15` or currently penalized blackhole path.
    Demoted,
    /// Explicitly excluded by `allowed_direct_addrs` (never selected).
    Disallowed,
}

#[derive(Debug, Clone)]
struct PathHealth {
    last_black_holes: u64,
    last_rx_datagrams: u64,
    last_sent_packets: u64,
    last_rx_at: Instant,
    last_seen_at: Instant,
    sent_at_last_rx: u64,
    penalty_until: Option<Instant>,
    penalty_level: usize,
}

impl PathHealth {
    fn new(now: Instant, black_holes: u64, rx_datagrams: u64, sent_packets: u64) -> Self {
        Self {
            last_black_holes: black_holes,
            last_rx_datagrams: rx_datagrams,
            last_sent_packets: sent_packets,
            last_rx_at: now,
            last_seen_at: now,
            sent_at_last_rx: sent_packets,
            penalty_until: None,
            penalty_level: 0,
        }
    }

    fn reset_counters(
        &mut self,
        now: Instant,
        black_holes: u64,
        rx_datagrams: u64,
        sent_packets: u64,
    ) {
        self.last_black_holes = black_holes;
        self.last_rx_datagrams = rx_datagrams;
        self.last_sent_packets = sent_packets;
        self.last_rx_at = now;
        self.last_seen_at = now;
        self.sent_at_last_rx = sent_packets;
        if !self.is_penalized(now) {
            self.penalty_until = None;
            self.penalty_level = 0;
        }
    }

    fn is_penalized(&self, now: Instant) -> bool {
        self.penalty_until.is_some_and(|until| now < until)
    }

    fn penalize(&mut self, now: Instant) {
        let secs = PENALTY_STEPS_SECS[self.penalty_level.min(PENALTY_STEPS_SECS.len() - 1)];
        self.penalty_until = Some(now + Duration::from_secs(secs));
        self.penalty_level = self.penalty_level.saturating_add(1);
    }
}

fn ensure_capacity(map: &mut HashMap<FourTuple, PathHealth>, now: Instant) {
    if map.len() < MAX_HEALTH_ENTRIES {
        return;
    }
    map.retain(|_, h| {
        h.is_penalized(now) || now.saturating_duration_since(h.last_seen_at) < STALE_HEALTH_AGE
    });
    while map.len() >= MAX_HEALTH_ENTRIES {
        let Some(oldest) = map
            .iter()
            .min_by_key(|(_, h)| (h.is_penalized(now), h.last_seen_at))
            .map(|(k, _)| k.clone())
        else {
            break;
        };
        map.remove(&oldest);
    }
}

/// Telemetry snapshot exported from [`BaoPathSelector`].
#[derive(Debug, Clone, Copy, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PathSelectorStats {
    pub blackhole_switches: u64,
    pub virtual_ip_demotions: u64,
    pub penalized_paths: usize,
    pub force_network_changes: u64,
}

/// BaoCode's production [`PathSelector`] for `iroh::Endpoint`.
#[derive(Debug, Default)]
pub struct BaoPathSelector {
    health: Mutex<HashMap<FourTuple, PathHealth>>,
    allowed_direct_addrs: Option<HashSet<SocketAddr>>,
    blackhole_switches: AtomicU64,
    virtual_ip_demotions: AtomicU64,
    force_network_changes: AtomicU64,
}

impl BaoPathSelector {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn with_allowed_direct_addrs(addrs: impl IntoIterator<Item = SocketAddr>) -> Self {
        let set: HashSet<SocketAddr> = addrs.into_iter().collect();
        Self {
            allowed_direct_addrs: (!set.is_empty()).then_some(set),
            ..Self::default()
        }
    }

    /// Clears stale penalties and resets silence baselines when the caller
    /// explicitly forces a network change (e.g. foreground resume or
    /// cellular/Wi-Fi handoff with the same IP address). Returns the number of
    /// penalized entries cleared.
    pub fn on_force_network_change(&self) -> usize {
        self.force_network_changes.fetch_add(1, Ordering::Relaxed);
        let now = Instant::now();
        let mut map = self.health.lock().unwrap_or_else(|e| e.into_inner());
        let mut cleared = 0usize;
        for entry in map.values_mut() {
            if entry.penalty_until.take().is_some() {
                cleared += 1;
            }
            entry.penalty_level = 0;
            // Reset silence window so the very next `select()` does not
            // immediately re-penalize before fresh probes have a chance to land.
            entry.last_rx_at = now;
            entry.last_seen_at = now;
            entry.sent_at_last_rx = entry.last_sent_packets;
        }
        cleared
    }

    /// Returns a point-in-time diagnostics snapshot.
    pub fn stats(&self) -> PathSelectorStats {
        let now = Instant::now();
        let penalized_paths = self
            .health
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .values()
            .filter(|h| h.is_penalized(now))
            .count();
        PathSelectorStats {
            blackhole_switches: self.blackhole_switches.load(Ordering::Relaxed),
            virtual_ip_demotions: self.virtual_ip_demotions.load(Ordering::Relaxed),
            penalized_paths,
            force_network_changes: self.force_network_changes.load(Ordering::Relaxed),
        }
    }

    /// Evaluates tier & biased RTT for a candidate path while updating
    /// blackhole penalty state.
    fn classify(
        &self,
        now: Instant,
        network_path: &FourTuple,
        black_holes: u64,
        rx_datagrams: u64,
        sent_packets: u64,
        rtt: Duration,
    ) -> (PathTier, i128) {
        let mut rtt_bias: i128 = 0;
        if network_path.addr_kind() == AddrKind::IpV6 {
            rtt_bias -= IPV6_RTT_ADVANTAGE.as_nanos() as i128;
        }
        let biased_rtt = (rtt.as_nanos() as i128).saturating_add(rtt_bias);

        let ip_addr = match network_path.remote() {
            Addr::Relay(..) => return (PathTier::Backup, biased_rtt),
            Addr::Custom(..) => return (PathTier::Primary, biased_rtt),
            Addr::Ip(addr) => addr,
        };

        // Optional direct-address allowlist (strict proxy routing / NetBench).
        // Skip disallowed direct paths entirely rather than demoting them so
        // they are never selected as a fallback when no other path is ready yet.
        if let Some(allowed) = self.allowed_direct_addrs.as_ref()
            && !allowed.contains(&ip_addr)
        {
            return (PathTier::Disallowed, biased_rtt);
        }

        // Demote RFC 2544 / Fake-IP addresses below relays immediately.
        if is_virtual_or_benchmark_ip(ip_addr.ip()) {
            self.virtual_ip_demotions.fetch_add(1, Ordering::Relaxed);
            return (PathTier::Demoted, biased_rtt);
        }

        let mut map = self.health.lock().unwrap_or_else(|e| e.into_inner());
        if !map.contains_key(network_path) {
            ensure_capacity(&mut map, now);
        }
        let entry = map
            .entry(network_path.clone())
            .or_insert_with(|| PathHealth::new(now, black_holes, rx_datagrams, sent_packets));

        // New connection to the same FourTuple starts `noq` counters at 0.
        if rx_datagrams < entry.last_rx_datagrams
            || sent_packets < entry.sent_at_last_rx
            || black_holes < entry.last_black_holes
        {
            entry.reset_counters(now, black_holes, rx_datagrams, sent_packets);
        } else {
            entry.last_seen_at = now;
            entry.last_sent_packets = sent_packets;
        }

        let mut newly_penalized = false;
        if rx_datagrams > entry.last_rx_datagrams {
            entry.last_rx_datagrams = rx_datagrams;
            entry.last_rx_at = now;
            entry.sent_at_last_rx = sent_packets;
            // Recovery: if the path answers again after penalty expiry, reset level.
            if !entry.is_penalized(now) {
                entry.penalty_level = 0;
                entry.penalty_until = None;
            }
        }

        if black_holes > entry.last_black_holes {
            entry.last_black_holes = black_holes;
            entry.penalize(now);
            newly_penalized = true;
        } else if !entry.is_penalized(now)
            && sent_packets.saturating_sub(entry.sent_at_last_rx) >= BLACKHOLE_SILENT_PACKETS
            && now.saturating_duration_since(entry.last_rx_at) >= BLACKHOLE_SILENT_DURATION
        {
            entry.sent_at_last_rx = sent_packets;
            entry.penalize(now);
            newly_penalized = true;
        }

        if newly_penalized {
            self.blackhole_switches.fetch_add(1, Ordering::Relaxed);
        }

        let tier = if entry.is_penalized(now) {
            PathTier::Demoted
        } else {
            PathTier::Primary
        };
        (tier, biased_rtt)
    }

    #[cfg(test)]
    fn select_from_slice(
        &self,
        now: Instant,
        current: Option<&FourTuple>,
        candidates: &[(&FourTuple, u64, u64, u64, Duration)],
    ) -> Option<FourTuple> {
        let mut best: Option<(&FourTuple, (PathTier, i128))> = None;
        let mut current_key: Option<(PathTier, i128)> = None;
        for &(path, black_holes, rx_datagrams, sent_packets, rtt) in candidates {
            let key = self.classify(now, path, black_holes, rx_datagrams, sent_packets, rtt);
            if key.0 == PathTier::Disallowed {
                continue;
            }
            if current == Some(path) && current_key.is_none_or(|c| key < c) {
                current_key = Some(key);
            }
            if best.is_none_or(|(_, b)| key < b) {
                best = Some((path, key));
            }
        }
        let (best_path, (best_tier, best_biased)) = best?;
        let Some((current_tier, current_biased)) = current_key else {
            return Some(best_path.clone());
        };
        if current_tier != best_tier {
            return Some(best_path.clone());
        }
        if best_biased + RTT_SWITCHING_MIN.as_nanos() as i128 <= current_biased {
            return Some(best_path.clone());
        }
        None
    }
}

impl PathSelector for BaoPathSelector {
    fn select(&self, ctx: &PathSelectionContext<'_>) -> PathSelection {
        let now = Instant::now();
        let current = ctx.current();
        let mut best: Option<(PathSelectionData<'_>, (PathTier, i128))> = None;
        let mut current_key: Option<(PathTier, i128)> = None;

        for psd in ctx.paths() {
            let network_path = psd.network_path();
            let Some(stats) = psd.stats() else {
                continue;
            };
            let key = self.classify(
                now,
                network_path,
                stats.black_holes_detected,
                stats.udp_rx.datagrams,
                stats.sent_packets,
                stats.rtt,
            );
            if key.0 == PathTier::Disallowed {
                continue;
            }
            if Some(network_path) == current && current_key.is_none_or(|c| key < c) {
                current_key = Some(key);
            }
            if best.as_ref().is_none_or(|(_, b)| key < *b) {
                best = Some((psd, key));
            }
        }

        let mut selection = PathSelection::none();
        let Some((best_psd, (best_tier, best_biased))) = best else {
            return selection;
        };
        let Some((current_tier, current_biased)) = current_key else {
            selection.set(&best_psd);
            return selection;
        };
        if current_tier != best_tier
            || best_biased + RTT_SWITCHING_MIN.as_nanos() as i128 <= current_biased
        {
            selection.set(&best_psd);
        }
        selection
    }
}

#[cfg(test)]
mod tests {
    use std::net::{Ipv6Addr, SocketAddr, SocketAddrV4, SocketAddrV6};

    use iroh::{PublicKey, RelayUrl, SecretKey};

    use super::*;

    fn ip_v4_path(a: u8, b: u8, c: u8, d: u8, port: u16) -> FourTuple {
        FourTuple::from_remote(Addr::Ip(SocketAddr::V4(SocketAddrV4::new(
            Ipv4Addr::new(a, b, c, d),
            port,
        ))))
    }

    fn relay_path() -> FourTuple {
        let url: RelayUrl = "https://relay.example.com".parse().unwrap();
        let key: PublicKey = SecretKey::from_bytes(&[7u8; 32]).public();
        FourTuple::from_remote(Addr::Relay(url, key))
    }

    #[test]
    fn detects_virtual_benchmark_ips() {
        assert!(is_virtual_or_benchmark_ip(IpAddr::V4(Ipv4Addr::new(
            198, 18, 0, 1
        ))));
        assert!(is_virtual_or_benchmark_ip(IpAddr::V4(Ipv4Addr::new(
            198, 19, 255, 254
        ))));
        let mapped = Ipv4Addr::new(198, 18, 1, 2).to_ipv6_mapped();
        assert!(is_virtual_or_benchmark_ip(IpAddr::V6(mapped)));
        assert!(!is_virtual_or_benchmark_ip(IpAddr::V4(Ipv4Addr::new(
            198, 17, 255, 255
        ))));
        assert!(!is_virtual_or_benchmark_ip(IpAddr::V4(Ipv4Addr::new(
            198, 20, 0, 1
        ))));
        assert!(!is_virtual_or_benchmark_ip(IpAddr::V4(Ipv4Addr::new(
            192, 168, 1, 10
        ))));
        assert!(!is_virtual_or_benchmark_ip(IpAddr::V6(Ipv6Addr::LOCALHOST)));
    }

    #[test]
    fn resets_baseline_on_counter_drop_and_force_change() {
        let sel = BaoPathSelector::new();
        let direct = ip_v4_path(192, 0, 2, 77, 45001);
        let relay = relay_path();
        let t0 = Instant::now();

        // High counters from connection 1.
        let _ = sel.select_from_slice(
            t0,
            None,
            &[
                (&direct, 2, 100, 120, Duration::from_millis(10)),
                (&relay, 0, 5, 5, Duration::from_millis(80)),
            ],
        );

        // Connection 2 starts fresh from lower counters -> baseline resets cleanly,
        // so subsequent blackhole increment 0 -> 1 is detected immediately.
        let _ = sel.select_from_slice(
            t0 + Duration::from_millis(100),
            Some(&direct),
            &[
                (&direct, 0, 2, 3, Duration::from_millis(10)),
                (&relay, 0, 6, 6, Duration::from_millis(80)),
            ],
        );
        let switched = sel.select_from_slice(
            t0 + Duration::from_millis(200),
            Some(&direct),
            &[
                (&direct, 1, 2, 10, Duration::from_millis(10)),
                (&relay, 0, 7, 7, Duration::from_millis(80)),
            ],
        );
        assert_eq!(switched.as_ref(), Some(&relay));
        assert_eq!(sel.stats().blackhole_switches, 1);

        // After forced network change, silence timer and sent baseline are reset
        // so an immediate re-evaluation does not instantly re-penalize.
        assert_eq!(sel.on_force_network_change(), 1);
        let stayed = sel.select_from_slice(
            t0 + Duration::from_secs(10),
            Some(&direct),
            &[
                (&direct, 1, 2, 10, Duration::from_millis(10)),
                (&relay, 0, 8, 8, Duration::from_millis(80)),
            ],
        );
        assert!(stayed.is_none());
        assert_eq!(sel.stats().penalized_paths, 0);
    }

    #[test]
    fn health_map_stays_bounded_under_many_ephemeral_ports() {
        let sel = BaoPathSelector::new();
        let t0 = Instant::now();
        for i in 0..(MAX_HEALTH_ENTRIES + 200) {
            let port = (10_000 + (i % 50_000)) as u16;
            let p = ip_v4_path(192, 0, 2, 1, port);
            let _ = sel.classify(
                t0 + Duration::from_millis(i as u64),
                &p,
                0,
                1,
                1,
                Duration::from_millis(10),
            );
        }
        assert!(sel.health.lock().unwrap().len() <= MAX_HEALTH_ENTRIES);
    }

    #[test]
    fn allowed_direct_addrs_demotes_other_direct_ips() {
        let allowed_addr: SocketAddr = "127.0.0.1:49999".parse().unwrap();
        let sel = BaoPathSelector::with_allowed_direct_addrs([allowed_addr]);
        let proxy = FourTuple::from_remote(Addr::Ip(allowed_addr));
        let other = ip_v4_path(127, 0, 0, 1, 50000);
        let t0 = Instant::now();
        let picked = sel.select_from_slice(
            t0,
            Some(&other),
            &[
                (&other, 0, 5, 5, Duration::from_millis(1)),
                (&proxy, 0, 5, 5, Duration::from_millis(60)),
            ],
        );
        assert_eq!(picked.as_ref(), Some(&proxy));
    }

    #[test]
    fn fake_ip_direct_path_is_demoted_below_relay() {
        let sel = BaoPathSelector::new();
        let fake = ip_v4_path(198, 18, 0, 5, 40000);
        let relay = relay_path();
        let now = Instant::now();

        let picked = sel.select_from_slice(
            now,
            Some(&fake),
            &[
                (&fake, 0, 10, 10, Duration::from_millis(2)),
                (&relay, 0, 10, 10, Duration::from_millis(80)),
            ],
        );
        assert_eq!(picked.as_ref(), Some(&relay));
        assert!(sel.stats().virtual_ip_demotions >= 1);
    }

    #[test]
    fn blackholed_direct_path_fails_over_to_relay_and_clears_on_force_change() {
        let sel = BaoPathSelector::new();
        let direct = ip_v4_path(203, 0, 113, 10, 41234);
        let relay = relay_path();
        let t0 = Instant::now();

        // Initially healthy direct path wins over relay.
        let p0 = sel.select_from_slice(
            t0,
            None,
            &[
                (&direct, 0, 5, 5, Duration::from_millis(20)),
                (&relay, 0, 5, 5, Duration::from_millis(80)),
            ],
        );
        assert_eq!(p0.as_ref(), Some(&direct));

        // Blackhole counter increments on direct -> immediate switch to relay.
        let p1 = sel.select_from_slice(
            t0 + Duration::from_millis(100),
            Some(&direct),
            &[
                (&direct, 1, 5, 10, Duration::from_millis(20)),
                (&relay, 0, 6, 6, Duration::from_millis(80)),
            ],
        );
        assert_eq!(p1.as_ref(), Some(&relay));
        assert_eq!(sel.stats().blackhole_switches, 1);
        assert_eq!(sel.stats().penalized_paths, 1);

        // Forced network change clears penalty so direct can be re-probed.
        assert_eq!(sel.on_force_network_change(), 1);
        assert_eq!(sel.stats().penalized_paths, 0);
        assert_eq!(sel.stats().force_network_changes, 1);
        let p2 = sel.select_from_slice(
            t0 + Duration::from_millis(200),
            Some(&relay),
            &[
                (&direct, 1, 6, 11, Duration::from_millis(18)),
                (&relay, 0, 7, 7, Duration::from_millis(80)),
            ],
        );
        assert_eq!(p2.as_ref(), Some(&direct));
    }

    #[test]
    fn silent_packet_loss_penalizes_direct_path() {
        let sel = BaoPathSelector::new();
        let direct = ip_v4_path(192, 0, 2, 1, 45000);
        let relay = relay_path();
        let t0 = Instant::now();

        let _ = sel.select_from_slice(
            t0,
            None,
            &[
                (&direct, 0, 10, 10, Duration::from_millis(10)),
                (&relay, 0, 10, 10, Duration::from_millis(90)),
            ],
        );

        // 15 packets sent with zero new rx datagrams over 3s triggers penalty.
        let picked = sel.select_from_slice(
            t0 + Duration::from_secs(3),
            Some(&direct),
            &[
                (&direct, 0, 10, 25, Duration::from_millis(10)),
                (&relay, 0, 15, 15, Duration::from_millis(90)),
            ],
        );
        assert_eq!(picked.as_ref(), Some(&relay));
        assert_eq!(sel.stats().blackhole_switches, 1);
    }

    #[test]
    fn ipv6_gets_advantage_and_stickiness_prevents_flapping() {
        let sel = BaoPathSelector::new();
        let v4 = ip_v4_path(192, 168, 1, 20, 5000);
        let v6 = FourTuple::from_remote(Addr::Ip(SocketAddr::V6(SocketAddrV6::new(
            Ipv6Addr::new(0x2001, 0xdb8, 0, 0, 0, 0, 0, 1),
            5000,
            0,
            0,
        ))));
        let t0 = Instant::now();

        // IPv6 at 12ms beats IPv4 at 10ms due to 3ms advantage (12-3=9 < 10).
        let p = sel.select_from_slice(
            t0,
            None,
            &[
                (&v4, 0, 1, 1, Duration::from_millis(10)),
                (&v6, 0, 1, 1, Duration::from_millis(12)),
            ],
        );
        assert_eq!(p.as_ref(), Some(&v6));

        // Within 5ms stickiness margin, selector keeps current path (None).
        let stay = sel.select_from_slice(
            t0 + Duration::from_millis(50),
            Some(&v6),
            &[
                (&v4, 0, 2, 2, Duration::from_millis(8)),
                (&v6, 0, 2, 2, Duration::from_millis(12)),
            ],
        );
        assert!(stay.is_none());
    }
}
