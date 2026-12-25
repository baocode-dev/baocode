//! Names looked up by the system (`getaddrinfo`), on Android. iroh's own
//! resolver reads the system's nameservers through Java there, which this
//! library, loaded by Dart, is not given; without them it asks public ones
//! abroad, each time the relay is connected to. The system asks the
//! network's own, and keeps the answers.

use std::{
    net::{IpAddr, Ipv4Addr, Ipv6Addr},
    time::Duration,
};

use futures_util::{FutureExt, future::BoxFuture};
use iroh::dns::{BoxIter, DnsError, DnsResolver, Resolver, TxtRecordData};

/// Past this, the public nameservers are asked.
const PATIENCE: Duration = Duration::from_secs(1);
const TIMEOUT: Duration = Duration::from_secs(3);

type Answer<T> = BoxFuture<'static, Result<BoxIter<T>, DnsError>>;

pub fn system() -> DnsResolver {
    DnsResolver::custom(System::new())
}

#[derive(Debug)]
struct System {
    /// For when the system has no answer.
    public: DnsResolver,
}

impl System {
    fn new() -> Self {
        // No nameserver named: iroh's public ones.
        Self {
            public: DnsResolver::builder().build(),
        }
    }

    /// [host]'s addresses that [pick] takes.
    fn lookup<T: Send + 'static>(&self, host: String, pick: fn(IpAddr) -> Option<T>) -> Answer<T> {
        let public = self.public.clone();
        async move {
            let asked = tokio::net::lookup_host((host.as_str(), 0));
            let found: Vec<T> = match tokio::time::timeout(PATIENCE, asked).await {
                Ok(Ok(found)) => found.filter_map(|addr| pick(addr.ip())).collect(),
                _ => {
                    let found = public.lookup_ipv4_ipv6(&host, TIMEOUT).await?;
                    found.filter_map(pick).collect()
                }
            };
            Ok(Box::new(found.into_iter()) as BoxIter<T>)
        }
        .boxed()
    }
}

impl Resolver for System {
    fn lookup_ipv4(&self, host: String) -> Answer<Ipv4Addr> {
        self.lookup(host, |ip| match ip {
            IpAddr::V4(ip) => Some(ip),
            IpAddr::V6(_) => None,
        })
    }

    fn lookup_ipv6(&self, host: String) -> Answer<Ipv6Addr> {
        self.lookup(host, |ip| match ip {
            IpAddr::V6(ip) => Some(ip),
            IpAddr::V4(_) => None,
        })
    }

    /// Not among what the system looks up, and not used by the link.
    fn lookup_txt(&self, host: String) -> Answer<TxtRecordData> {
        let public = self.public.clone();
        async move {
            let found: Vec<_> = public.lookup_txt(host, TIMEOUT).await?.collect();
            Ok(Box::new(found.into_iter()) as BoxIter<_>)
        }
        .boxed()
    }

    fn clear_cache(&self) {
        self.public.clear_cache();
    }

    fn reset(&self) -> Box<dyn Resolver> {
        Box::new(Self::new())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn the_system_answers_by_family() {
        let dns = system();
        let v4: Vec<_> = dns
            .lookup_ipv4("localhost", TIMEOUT)
            .await
            .unwrap()
            .collect();
        assert!(
            v4.iter().all(|ip| ip.is_ipv4() && ip.is_loopback()),
            "{v4:?}"
        );
        let v6: Vec<_> = dns
            .lookup_ipv6("localhost", TIMEOUT)
            .await
            .unwrap()
            .collect();
        assert!(
            v6.iter().all(|ip| ip.is_ipv6() && ip.is_loopback()),
            "{v6:?}"
        );
        assert!(!v4.is_empty() || !v6.is_empty());
    }
}
