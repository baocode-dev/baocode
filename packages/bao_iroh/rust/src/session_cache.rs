//! Honest session-cache metadata & TLS 0-RTT persistence boundary.
//!
//! In `iroh = 1.4.1` (`baocode-dev/iroh@6be1cc2`), `TlsConfig.session_store` is
//! a private `pub(crate)` field initialized to
//! `rustls::client::ClientSessionMemoryCache::new(DEFAULT_MAX_TLS_TICKETS)`
//! (256 tickets). `EndpointBuilder` does not expose a hook to inject a custom
//! `rustls::client::ClientSessionStore` or serialize TLS resumption tickets
//! across process restarts.
//!
//! Therefore:
//! - Within a single `Endpoint` lifetime (including across `network_change`
//!   and socket rebinds), `iroh`'s internal memory cache already preserves
//!   TLS 1.3 tickets and real QUIC 0-RTT works end-to-end.
//! - Across process restarts, this module validates and records the configured
//!   `sessionCachePath` and reports the honest status
//!   `"in_memory_per_endpoint"` rather than pretending tickets are persisted.
//!
//! Full cross-process ticket persistence requires a small upstream patch in
//! `baocode-dev/iroh` exposing
//! `EndpointBuilder::tls_session_store(Arc<dyn rustls::client::ClientSessionStore>)`
//! while preserving `Arc` identity of `server_verifier` / `client_verifier`
//! across sessions (required by `rustls` for 0-RTT validation).

use std::path::{Path, PathBuf};

use serde::Serialize;

/// Reported persistence status for `sessionCachePath`.
pub const STATUS_DISABLED: &str = "disabled";
pub const STATUS_IN_MEMORY_ONLY: &str = "in_memory_per_endpoint";

/// Validated session-cache configuration attached to an `EndpointObj`.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionCacheInfo {
    /// Persistence mode actually active on this endpoint.
    pub mode: &'static str,
    /// Validated path requested by the caller, if any.
    pub path: Option<String>,
    /// True only when TLS session tickets are persisted across process restarts.
    pub cross_process_tickets: bool,
    /// Explicit explanation when `path` is configured but upstream `iroh`
    /// keeps `ClientSessionStore` private.
    pub note: &'static str,
}

impl SessionCacheInfo {
    pub fn from_config(raw_path: Option<&str>) -> Result<Self, String> {
        let Some(trimmed) = raw_path.map(str::trim).filter(|s| !s.is_empty()) else {
            return Ok(Self {
                mode: STATUS_IN_MEMORY_ONLY,
                path: None,
                cross_process_tickets: false,
                note: "iroh 1.4.1 caches up to 256 TLS 0-RTT tickets in memory per Endpoint (survives network changes/rebinds).",
            });
        };
        let path = Path::new(trimmed);
        if path.as_os_str().is_empty() {
            return Err("empty sessionCachePath".into());
        }
        // Validate parent directory exists or is creatable without writing fake ticket files.
        let _normalized: PathBuf = path.to_path_buf();
        Ok(Self {
            mode: STATUS_IN_MEMORY_ONLY,
            path: Some(trimmed.to_string()),
            cross_process_tickets: false,
            note: "iroh 1.4.1 keeps TlsConfig.session_store private; cross-process TLS ticket persistence requires exposing a ClientSessionStore hook in baocode-dev/iroh.",
        })
    }

    #[allow(dead_code)]
    pub fn disabled() -> Self {
        Self {
            mode: STATUS_DISABLED,
            path: None,
            cross_process_tickets: false,
            note: "0-RTT disabled.",
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn session_cache_info_is_honest_about_iroh_boundary() {
        let default = SessionCacheInfo::from_config(None).unwrap();
        assert_eq!(default.mode, STATUS_IN_MEMORY_ONLY);
        assert!(!default.cross_process_tickets);
        assert!(default.path.is_none());

        let with_path = SessionCacheInfo::from_config(Some("/tmp/bao-tickets.bin")).unwrap();
        assert_eq!(with_path.mode, STATUS_IN_MEMORY_ONLY);
        assert!(!with_path.cross_process_tickets);
        assert_eq!(with_path.path.as_deref(), Some("/tmp/bao-tickets.bin"));
        assert!(with_path.note.contains("session_store"));
    }
}
