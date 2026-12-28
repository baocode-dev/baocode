//! Dual-kernel adaptive congestion controller (`Cubic` + `Bbr3`).
//!
//! Clean, low-latency paths (`min_rtt < 12ms` and loss `< 0.2%`) run `Cubic`
//! for full LAN throughput and minimal pacing overhead. Higher-RTT (`>= 15ms`)
//! or lossy (`>= 0.3%`) paths smoothly switch to `Bbr3`, carrying over the
//! current congestion window (`cwnd`) so throughput stays high without
//! collapsing on packet loss. The `[12ms, 15ms)` / `[0.2%, 0.3%)` deadband
//! prevents oscillation.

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

/// Stay in / switch back to `Cubic` when `min_rtt < 12ms` and loss `< 0.2%`.
pub const LOW_RTT_THRESHOLD: Duration = Duration::from_millis(12);
pub const LOW_LOSS_THRESHOLD: f64 = 0.002;

/// Switch to `Bbr3` when `min_rtt >= 15ms` or loss `>= 0.3%`.
pub const HIGH_RTT_THRESHOLD: Duration = Duration::from_millis(15);
pub const HIGH_LOSS_THRESHOLD: f64 = 0.003;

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

/// Dual-kernel controller wrapping `Cubic` and `Bbr3` with hysteresis and
/// `cwnd` preservation on switch.
pub struct AdaptiveController {
    active: ActiveCc,
    inner: Box<dyn Controller>,
    current_mtu: u16,
    initial_window: u64,
    last_min_rtt: Option<Duration>,
    acked_bytes_window: u64,
    lost_bytes_window: u64,
    last_loss_rate: f64,
    switch_count: u64,
    ack_frequency: Option<(u64, Duration)>,
}

impl fmt::Debug for AdaptiveController {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("AdaptiveController")
            .field("active", &self.active)
            .field("cwnd", &self.inner.window())
            .field("current_mtu", &self.current_mtu)
            .field("last_min_rtt", &self.last_min_rtt)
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
            last_min_rtt: None,
            acked_bytes_window: 0,
            lost_bytes_window: 0,
            last_loss_rate: 0.0,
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

    fn record_acked(&mut self, bytes: u64) {
        self.acked_bytes_window = self.acked_bytes_window.saturating_add(bytes);
        self.update_loss_rate();
    }

    fn record_lost(&mut self, bytes: u64) {
        self.lost_bytes_window = self.lost_bytes_window.saturating_add(bytes);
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
        }
    }

    fn maybe_switch(&mut self, now: Instant, min_rtt: Duration) {
        let loss = self.last_loss_rate;
        let target = match self.active {
            ActiveCc::Cubic if min_rtt >= HIGH_RTT_THRESHOLD || loss >= HIGH_LOSS_THRESHOLD => {
                ActiveCc::Bbr3
            }
            ActiveCc::Bbr3 if min_rtt < LOW_RTT_THRESHOLD && loss < LOW_LOSS_THRESHOLD => {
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
                let mut cfg = CubicConfig::default();
                cfg.initial_window(cwnd);
                Arc::new(cfg).build(now, self.current_mtu)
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
        let min_rtt = rtt.min();
        self.last_min_rtt = Some(min_rtt);
        self.record_acked(bytes);
        self.inner.on_ack(now, sent, bytes, pn, app_limited, rtt);
        self.maybe_switch(now, min_rtt);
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
        if let Some(min_rtt) = self.last_min_rtt {
            self.maybe_switch(now, min_rtt);
        }
    }

    fn on_packet_lost(&mut self, lost_bytes: u16, pn: u64, now: Instant) {
        self.inner.on_packet_lost(lost_bytes, pn, now);
    }

    fn on_spurious_congestion_event(&mut self) {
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
            last_min_rtt: self.last_min_rtt,
            acked_bytes_window: self.acked_bytes_window,
            lost_bytes_window: self.lost_bytes_window,
            last_loss_rate: self.last_loss_rate,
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

    fn observe_ack(cc: &mut AdaptiveController, now: Instant, bytes: u64, rtt_ms: u64) {
        let min_rtt = Duration::from_millis(rtt_ms);
        cc.last_min_rtt = Some(min_rtt);
        cc.record_acked(bytes);
        cc.maybe_switch(now, min_rtt);
    }

    #[test]
    fn starts_in_cubic_with_tuned_initial_window() {
        let now = Instant::now();
        let cc = AdaptiveController::new(DEFAULT_INITIAL_WINDOW, now, 1200);
        assert_eq!(cc.active_mode(), ActiveCc::Cubic);
        assert_eq!(cc.window(), DEFAULT_INITIAL_WINDOW);
        assert_eq!(cc.initial_window(), DEFAULT_INITIAL_WINDOW);
        assert_eq!(cc.switch_count(), 0);
    }

    #[test]
    fn stays_cubic_on_clean_low_rtt_lan() {
        let now = Instant::now();
        let mut cc = AdaptiveController::new(DEFAULT_INITIAL_WINDOW, now, 1200);
        for _ in 0..20 {
            observe_ack(&mut cc, now, 1200, 4);
        }
        assert_eq!(cc.active_mode(), ActiveCc::Cubic);
        assert_eq!(cc.switch_count(), 0);
        assert_eq!(cc.window(), DEFAULT_INITIAL_WINDOW);
    }

    #[test]
    fn switches_to_bbr3_on_high_rtt_and_preserves_cwnd() {
        let now = Instant::now();
        let mut cc = AdaptiveController::new(DEFAULT_INITIAL_WINDOW, now, 1200);
        for _ in 0..5 {
            observe_ack(&mut cc, now, 1200, 5);
        }
        let cwnd_before = cc.window();
        assert_eq!(cc.active_mode(), ActiveCc::Cubic);

        // Deadband (12..15ms) must not switch yet.
        observe_ack(&mut cc, now, 1200, 13);
        assert_eq!(cc.active_mode(), ActiveCc::Cubic);

        // At >= 15ms, switch to Bbr3 while preserving cwnd.
        observe_ack(&mut cc, now, 1200, 15);
        assert_eq!(cc.active_mode(), ActiveCc::Bbr3);
        assert_eq!(cc.switch_count(), 1);
        assert_eq!(cc.window(), cwnd_before);

        // Deadband must not switch back either.
        observe_ack(&mut cc, now, 1200, 12);
        assert_eq!(cc.active_mode(), ActiveCc::Bbr3);

        // Below 12ms with 0% loss switches back to Cubic preserving cwnd.
        observe_ack(&mut cc, now, 1200, 11);
        assert_eq!(cc.active_mode(), ActiveCc::Cubic);
        assert_eq!(cc.switch_count(), 2);
        assert_eq!(cc.window(), cwnd_before);
    }

    #[test]
    fn switches_to_bbr3_on_loss_and_back_to_cubic_when_clean() {
        let now = Instant::now();
        let mut cc = AdaptiveController::new(DEFAULT_INITIAL_WINDOW, now, 1200);
        for _ in 0..30 {
            observe_ack(&mut cc, now, 1200, 3);
        }
        assert_eq!(cc.active_mode(), ActiveCc::Cubic);

        // Inject >= 0.3% loss on a low-RTT path: switches to Bbr3.
        cc.on_congestion_event(now, now, false, false, 1200, 30);
        assert!(cc.loss_rate() >= HIGH_LOSS_THRESHOLD);
        assert_eq!(cc.active_mode(), ActiveCc::Bbr3);
        let cwnd_after_loss = cc.window();
        assert!(cwnd_after_loss >= 2 * 1200);

        // Feed many clean ACKs until the decayed loss rate drops below 0.2%.
        for _ in 0..600 {
            observe_ack(&mut cc, now, 1200, 3);
        }
        assert!(cc.loss_rate() < LOW_LOSS_THRESHOLD);
        assert_eq!(cc.active_mode(), ActiveCc::Cubic);
        assert_eq!(cc.switch_count(), 2);
    }

    #[test]
    fn ecn_event_does_not_inflate_loss_rate() {
        let now = Instant::now();
        let mut cc = AdaptiveController::new(DEFAULT_INITIAL_WINDOW, now, 1200);
        for _ in 0..20 {
            observe_ack(&mut cc, now, 1200, 2);
        }
        cc.on_congestion_event(now, now, false, true, 0, 20);
        assert_eq!(cc.loss_rate(), 0.0);
        assert_eq!(cc.active_mode(), ActiveCc::Cubic);
    }
}
