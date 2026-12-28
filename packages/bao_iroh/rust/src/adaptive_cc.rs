//! Dual-kernel adaptive congestion controller (`Cubic` + `Bbr3`).
//!
//! Clean, low-latency paths (`recent_min_rtt < 12ms` and loss `< 0.2%`) run
//! `Cubic` for full LAN throughput and minimal pacing overhead. Higher-RTT
//! (`>= 15ms`) or lossy (`>= 0.3%`) paths smoothly switch to `Bbr3`, carrying
//! over the current congestion window (`cwnd`). The `[12ms, 15ms)` /
//! `[0.2%, 0.3%)` deadband and [`SWITCH_COOLDOWN`] prevent oscillation.

use std::{
    any::Any,
    fmt,
    sync::Arc,
    time::{Duration, Instant},
};

use noq_proto::{
    RttEstimator,
    congestion::{Bbr3Config, Controller, ControllerFactory, ControllerMetrics, CubicConfig},
};

/// Initial congestion window (48 KiB, within the 32–48 KiB target range).
pub const DEFAULT_INITIAL_WINDOW: u64 = 48 * 1024;

/// Stay in / switch back to `Cubic` when `recent_min_rtt < 12ms` and loss `< 0.2%`.
pub const LOW_RTT_THRESHOLD: Duration = Duration::from_millis(12);
pub const LOW_LOSS_THRESHOLD: f64 = 0.002;

/// Switch to `Bbr3` when `recent_min_rtt >= 15ms` or loss `>= 0.3%`.
pub const HIGH_RTT_THRESHOLD: Duration = Duration::from_millis(15);
pub const HIGH_LOSS_THRESHOLD: f64 = 0.003;

/// Minimum time between consecutive mode switches to prevent flapping.
pub const SWITCH_COOLDOWN: Duration = Duration::from_secs(5);

/// Rolling window duration for recent minimum RTT tracking so path migrations
/// (e.g. Wi-Fi <-> cellular) are observed instead of pinned to lifetime min RTT.
const RTT_WINDOW_DURATION: Duration = Duration::from_secs(10);

/// `Cubic`'s multiplicative decrease factor (`BETA_CUBIC` in `noq-proto`).
const CUBIC_BETA: f64 = 0.7;

/// Minimum bytes observed before the loss-rate ratio is trusted.
const MIN_LOSS_SAMPLE_MTUS: u64 = 10;
/// Decay counters once the moving window reaches this many MTUs.
const LOSS_WINDOW_MTUS: u64 = 256;

/// Which congestion controller kernel is currently active.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ActiveCc {
    Cubic,
    Bbr3,
}

impl ActiveCc {
    pub fn as_str(self) -> &'static str {
        match self {
            ActiveCc::Cubic => "cubic",
            ActiveCc::Bbr3 => "bbr3",
        }
    }
}

#[derive(Debug, Clone, Copy)]
struct RecentRtt {
    window_start: Instant,
    min_rtt: Duration,
}

/// Configuration / factory for [`AdaptiveController`].
#[derive(Debug, Clone)]
pub struct AdaptiveControllerConfig {
    pub initial_window: u64,
}

impl AdaptiveControllerConfig {
    #[allow(dead_code)]
    pub fn initial_window(&mut self, value: u64) -> &mut Self {
        self.initial_window = value;
        self
    }
}

impl Default for AdaptiveControllerConfig {
    fn default() -> Self {
        Self {
            initial_window: DEFAULT_INITIAL_WINDOW,
        }
    }
}

impl ControllerFactory for AdaptiveControllerConfig {
    fn build(self: Arc<Self>, now: Instant, current_mtu: u16) -> Box<dyn Controller> {
        Box::new(AdaptiveController::new(
            self.initial_window,
            now,
            current_mtu,
        ))
    }
}

/// Dual-kernel controller wrapping `Cubic` and `Bbr3` with hysteresis,
/// cooldown debouncing, rolling RTT window, and `cwnd` preservation on switch.
pub struct AdaptiveController {
    active: ActiveCc,
    inner: Box<dyn Controller>,
    current_mtu: u16,
    initial_window: u64,
    /// First `rtt.get()` seen (unmeasured `initial_rtt` during batch 0 because
    /// `noq-proto` invokes `on_ack` and `on_end_acks` before `rtt.update`).
    initial_rtt_baseline: Option<Duration>,
    ack_batches_seen: u64,
    has_real_rtt: bool,
    recent_rtt: Option<RecentRtt>,
    acked_bytes_window: u64,
    lost_bytes_window: u64,
    last_loss_bytes: Option<u64>,
    last_loss_rate: f64,
    last_switch_at: Option<Instant>,
    switch_count: u64,
    ack_frequency: Option<(u64, Duration)>,
}

impl fmt::Debug for AdaptiveController {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("AdaptiveController")
            .field("active", &self.active)
            .field("cwnd", &self.inner.window())
            .field("current_mtu", &self.current_mtu)
            .field("has_real_rtt", &self.has_real_rtt)
            .field("recent_rtt", &self.recent_rtt)
            .field("last_loss_rate", &self.last_loss_rate)
            .field("switch_count", &self.switch_count)
            .finish()
    }
}

impl AdaptiveController {
    pub fn new(initial_window: u64, now: Instant, current_mtu: u16) -> Self {
        let mut cubic = CubicConfig::default();
        cubic.initial_window(initial_window);
        Self {
            active: ActiveCc::Cubic,
            inner: Arc::new(cubic).build(now, current_mtu),
            current_mtu,
            initial_window,
            initial_rtt_baseline: None,
            ack_batches_seen: 0,
            has_real_rtt: false,
            recent_rtt: None,
            acked_bytes_window: 0,
            lost_bytes_window: 0,
            last_loss_bytes: None,
            last_loss_rate: 0.0,
            last_switch_at: None,
            switch_count: 0,
            ack_frequency: None,
        }
    }

    pub fn active_mode(&self) -> ActiveCc {
        self.active
    }

    pub fn loss_rate(&self) -> f64 {
        self.last_loss_rate
    }

    pub fn switch_count(&self) -> u64 {
        self.switch_count
    }

    fn observe_rtt(&mut self, now: Instant, sample: Duration) {
        if let Some(window) = self.recent_rtt.as_mut() {
            if now.saturating_duration_since(window.window_start) >= RTT_WINDOW_DURATION {
                window.window_start = now;
                window.min_rtt = sample;
            } else {
                window.min_rtt = window.min_rtt.min(sample);
            }
        } else {
            self.recent_rtt = Some(RecentRtt {
                window_start: now,
                min_rtt: sample,
            });
        }
    }

    fn record_acked(&mut self, bytes: u64) {
        self.acked_bytes_window = self.acked_bytes_window.saturating_add(bytes);
        self.update_loss_rate();
    }

    fn record_lost(&mut self, bytes: u64) {
        self.lost_bytes_window = self.lost_bytes_window.saturating_add(bytes);
        self.last_loss_bytes = Some(bytes);
        self.update_loss_rate();
    }

    fn update_loss_rate(&mut self) {
        let mtu = u64::from(self.current_mtu).max(1200);
        let total = self
            .acked_bytes_window
            .saturating_add(self.lost_bytes_window);
        if total >= MIN_LOSS_SAMPLE_MTUS * mtu {
            self.last_loss_rate = self.lost_bytes_window as f64 / total as f64;
        }
        if total >= LOSS_WINDOW_MTUS * mtu {
            self.acked_bytes_window /= 2;
            self.lost_bytes_window /= 2;
            self.last_loss_bytes = self.last_loss_bytes.map(|b| b / 2);
        }
    }

    fn maybe_switch(&mut self, now: Instant) {
        if !self.has_real_rtt {
            return;
        }
        let Some(recent_min_rtt) = self.recent_rtt.map(|w| w.min_rtt) else {
            return;
        };
        if let Some(last) = self.last_switch_at
            && now.saturating_duration_since(last) < SWITCH_COOLDOWN
        {
            return;
        }
        let loss = self.last_loss_rate;
        let target = match self.active {
            ActiveCc::Cubic
                if recent_min_rtt >= HIGH_RTT_THRESHOLD || loss >= HIGH_LOSS_THRESHOLD =>
            {
                ActiveCc::Bbr3
            }
            ActiveCc::Bbr3 if recent_min_rtt < LOW_RTT_THRESHOLD && loss < LOW_LOSS_THRESHOLD => {
                ActiveCc::Cubic
            }
            _ => return,
        };
        self.switch_to(target, now);
    }

    fn switch_to(&mut self, target: ActiveCc, now: Instant) {
        if self.active == target {
            return;
        }
        let min_cwnd = 2 * u64::from(self.current_mtu).max(1200);
        let cwnd = self.inner.window().max(min_cwnd);
        let mut next: Box<dyn Controller> = match target {
            ActiveCc::Cubic => {
                // `CubicConfig` starts in slow start (`ssthresh = u64::MAX`).
                // Seed `initial_window = ceil(cwnd / BETA_CUBIC)` and trigger a
                // synthetic congestion event so `ssthresh = window ≈ cwnd`,
                // keeping Cubic in congestion avoidance rather than re-entering
                // slow start.
                let seed_window = (cwnd as f64 / CUBIC_BETA).ceil() as u64;
                let mut cfg = CubicConfig::default();
                cfg.initial_window(seed_window);
                let mut cubic = Arc::new(cfg).build(now, self.current_mtu);
                // Pass `is_ecn = true` so `Cubic` does not save the slow-start
                // state (`ssthresh = u64::MAX`) into `pre_congestion_state`.
                cubic.on_congestion_event(now, now, false, true, 0, 0);
                cubic
            }
            ActiveCc::Bbr3 => {
                let mut cfg = Bbr3Config::default();
                cfg.initial_window(cwnd);
                Arc::new(cfg).build(now, self.current_mtu)
            }
        };
        if let Some((threshold, max_delay)) = self.ack_frequency {
            next.on_ack_frequency_update(threshold, max_delay);
        }
        self.active = target;
        self.inner = next;
        self.last_switch_at = Some(now);
        self.switch_count += 1;
    }
}

impl Controller for AdaptiveController {
    fn on_sent(&mut self, now: Instant, bytes: u64, largest_pn: u64) {
        self.inner.on_sent(now, bytes, largest_pn);
    }

    fn on_packet_sent(&mut self, now: Instant, bytes: u16, pn: u64) {
        self.inner.on_packet_sent(now, bytes, pn);
    }

    fn on_cwnd_limited(&mut self) {
        self.inner.on_cwnd_limited();
    }

    fn on_ack(
        &mut self,
        now: Instant,
        sent: Instant,
        bytes: u64,
        pn: u64,
        app_limited: bool,
        rtt: &RttEstimator,
    ) {
        // In `noq-proto`, `on_ack` and `on_end_acks` run BEFORE `rtt.update()`,
        // so batch 0 always sees the unmeasured `initial_rtt`. Remember it and
        // wait until a subsequent batch observes a real RTT sample.
        let sample = rtt.get();
        if self.initial_rtt_baseline.is_none() {
            self.initial_rtt_baseline = Some(sample);
        }
        self.record_acked(bytes);
        if self.ack_batches_seen >= 1
            && (Some(sample) != self.initial_rtt_baseline || self.ack_batches_seen >= 2)
        {
            self.has_real_rtt = true;
            self.observe_rtt(now, sample);
        }
        self.inner.on_ack(now, sent, bytes, pn, app_limited, rtt);
    }

    fn on_end_acks(
        &mut self,
        now: Instant,
        in_flight: u64,
        app_limited: bool,
        largest_packet_num_acked: Option<u64>,
    ) {
        self.inner
            .on_end_acks(now, in_flight, app_limited, largest_packet_num_acked);
        self.ack_batches_seen = self.ack_batches_seen.saturating_add(1);
        self.maybe_switch(now);
    }

    fn on_congestion_event(
        &mut self,
        now: Instant,
        sent: Instant,
        is_persistent_congestion: bool,
        is_ecn: bool,
        lost_bytes: u64,
        largest_lost_pn: u64,
    ) {
        if !is_ecn && lost_bytes > 0 {
            self.record_lost(lost_bytes);
        }
        self.inner.on_congestion_event(
            now,
            sent,
            is_persistent_congestion,
            is_ecn,
            lost_bytes,
            largest_lost_pn,
        );
    }

    fn on_packet_lost(&mut self, lost_bytes: u16, pn: u64, now: Instant) {
        self.inner.on_packet_lost(lost_bytes, pn, now);
    }

    fn on_spurious_congestion_event(&mut self) {
        if let Some(bytes) = self.last_loss_bytes.take() {
            self.lost_bytes_window = self.lost_bytes_window.saturating_sub(bytes);
            self.update_loss_rate();
        }
        self.inner.on_spurious_congestion_event();
    }

    fn on_mtu_update(&mut self, new_mtu: u16) {
        self.current_mtu = new_mtu;
        self.inner.on_mtu_update(new_mtu);
    }

    fn on_ack_frequency_update(
        &mut self,
        ack_eliciting_threshold: u64,
        requested_max_ack_delay: Duration,
    ) {
        self.ack_frequency = Some((ack_eliciting_threshold, requested_max_ack_delay));
        self.inner
            .on_ack_frequency_update(ack_eliciting_threshold, requested_max_ack_delay);
    }

    fn window(&self) -> u64 {
        self.inner.window()
    }

    fn metrics(&self) -> ControllerMetrics {
        self.inner.metrics()
    }

    fn clone_box(&self) -> Box<dyn Controller> {
        Box::new(Self {
            active: self.active,
            inner: self.inner.clone_box(),
            current_mtu: self.current_mtu,
            initial_window: self.initial_window,
            initial_rtt_baseline: self.initial_rtt_baseline,
            ack_batches_seen: self.ack_batches_seen,
            has_real_rtt: self.has_real_rtt,
            recent_rtt: self.recent_rtt,
            acked_bytes_window: self.acked_bytes_window,
            lost_bytes_window: self.lost_bytes_window,
            last_loss_bytes: self.last_loss_bytes,
            last_loss_rate: self.last_loss_rate,
            last_switch_at: self.last_switch_at,
            switch_count: self.switch_count,
            ack_frequency: self.ack_frequency,
        })
    }

    fn initial_window(&self) -> u64 {
        self.initial_window
    }

    fn into_any(self: Box<Self>) -> Box<dyn Any> {
        self
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ack_batch(cc: &mut AdaptiveController, now: Instant, bytes: u64, rtt_ms: u64) {
        let sample = Duration::from_millis(rtt_ms);
        if cc.initial_rtt_baseline.is_none() {
            cc.initial_rtt_baseline = Some(sample);
        }
        cc.record_acked(bytes);
        if cc.ack_batches_seen >= 1
            && (Some(sample) != cc.initial_rtt_baseline || cc.ack_batches_seen >= 2)
        {
            cc.has_real_rtt = true;
            cc.observe_rtt(now, sample);
        }
        cc.ack_batches_seen = cc.ack_batches_seen.saturating_add(1);
        cc.maybe_switch(now);
    }

    #[test]
    fn starts_in_cubic_and_skips_unmeasured_initial_rtt() {
        let now = Instant::now();
        let mut cc = AdaptiveController::new(DEFAULT_INITIAL_WINDOW, now, 1200);
        assert_eq!(cc.active_mode(), ActiveCc::Cubic);
        assert_eq!(cc.window(), DEFAULT_INITIAL_WINDOW);

        // Batch 0 sees unmeasured initial_rtt=120ms and must NOT switch.
        ack_batch(&mut cc, now, 1200, 120);
        assert_eq!(cc.active_mode(), ActiveCc::Cubic);
        assert_eq!(cc.switch_count(), 0);
        assert!(!cc.has_real_rtt);

        // Batch 1 observes real LAN RTT=1ms -> stays Cubic.
        ack_batch(&mut cc, now + Duration::from_millis(1), 1200, 1);
        assert!(cc.has_real_rtt);
        assert_eq!(cc.active_mode(), ActiveCc::Cubic);
        assert_eq!(cc.switch_count(), 0);
    }

    #[test]
    fn switches_to_bbr3_on_high_rtt_with_cooldown_and_ssthresh_on_return() {
        let t0 = Instant::now();
        let mut cc = AdaptiveController::new(DEFAULT_INITIAL_WINDOW, t0, 1200);
        ack_batch(&mut cc, t0, 1200, 120);
        ack_batch(&mut cc, t0, 1200, 4);
        assert_eq!(cc.active_mode(), ActiveCc::Cubic);

        // Deadband (12..15ms) must not switch.
        ack_batch(&mut cc, t0 + Duration::from_secs(11), 1200, 13);
        assert_eq!(cc.active_mode(), ActiveCc::Cubic);

        // After rolling RTT window advances to >= 15ms, switch to Bbr3 preserving cwnd.
        let t1 = t0 + Duration::from_secs(22);
        let cwnd_before = cc.window();
        ack_batch(&mut cc, t1, 1200, 18);
        assert_eq!(cc.active_mode(), ActiveCc::Bbr3);
        assert_eq!(cc.switch_count(), 1);
        assert_eq!(cc.window(), cwnd_before);

        // Within cooldown (< 5s), even clean low RTT does not flip back.
        let t2 = t1 + Duration::from_secs(2);
        cc.observe_rtt(t2 + Duration::from_secs(11), Duration::from_millis(2));
        cc.maybe_switch(t2);
        assert_eq!(cc.active_mode(), ActiveCc::Bbr3);

        // After cooldown + rolling window expires with low RTT, switch back to Cubic
        // with `ssthresh == cwnd` (out of slow start).
        let t3 = t1 + Duration::from_secs(12);
        ack_batch(&mut cc, t3, 1200, 3);
        assert_eq!(cc.active_mode(), ActiveCc::Cubic);
        assert_eq!(cc.switch_count(), 2);
        let cwnd_back = cc.window();
        assert!(cwnd_back >= cwnd_before && cwnd_back <= cwnd_before + 1);
        assert_eq!(cc.metrics().ssthresh, Some(cwnd_back));

        // A spurious congestion event right after returning must NOT restore slow start.
        cc.on_spurious_congestion_event();
        assert_eq!(cc.metrics().ssthresh, Some(cwnd_back));
    }

    #[test]
    fn switches_on_loss_and_spurious_event_deducts_lost_bytes() {
        let t0 = Instant::now();
        let mut cc = AdaptiveController::new(DEFAULT_INITIAL_WINDOW, t0, 1200);
        ack_batch(&mut cc, t0, 1200, 120);
        for _ in 0..20 {
            ack_batch(&mut cc, t0, 1200, 3);
        }
        assert_eq!(cc.active_mode(), ActiveCc::Cubic);

        // Loss event followed by spurious undo restores loss_rate to 0.
        cc.on_congestion_event(t0, t0, false, false, 1200, 20);
        assert!(cc.loss_rate() >= HIGH_LOSS_THRESHOLD);
        cc.on_spurious_congestion_event();
        assert_eq!(cc.loss_rate(), 0.0);
        cc.on_end_acks(t0, 0, false, Some(20));
        assert_eq!(cc.active_mode(), ActiveCc::Cubic);

        // Genuine loss switches to Bbr3 on end of ACK batch.
        cc.on_congestion_event(t0, t0, false, false, 1200, 21);
        assert!(cc.loss_rate() >= HIGH_LOSS_THRESHOLD);
        cc.on_end_acks(t0, 0, false, Some(21));
        assert_eq!(cc.active_mode(), ActiveCc::Bbr3);

        // Clean ACKs after cooldown switch back to Cubic.
        let t1 = t0 + SWITCH_COOLDOWN + Duration::from_secs(1);
        for _ in 0..600 {
            ack_batch(&mut cc, t1, 1200, 3);
        }
        assert!(cc.loss_rate() < LOW_LOSS_THRESHOLD);
        assert_eq!(cc.active_mode(), ActiveCc::Cubic);
        assert_eq!(cc.switch_count(), 2);
    }

    #[test]
    fn ecn_event_does_not_inflate_loss_rate() {
        let now = Instant::now();
        let mut cc = AdaptiveController::new(DEFAULT_INITIAL_WINDOW, now, 1200);
        ack_batch(&mut cc, now, 1200, 120);
        for _ in 0..20 {
            ack_batch(&mut cc, now, 1200, 2);
        }
        cc.on_congestion_event(now, now, false, true, 0, 20);
        assert_eq!(cc.loss_rate(), 0.0);
        cc.on_end_acks(now, 0, false, Some(20));
        assert_eq!(cc.active_mode(), ActiveCc::Cubic);
    }
}
