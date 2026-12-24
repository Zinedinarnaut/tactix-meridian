//! Host-only protection for MEN's local proxy, including non-browser lanes.
//! CONNECT provides no page context or URL path. Restrict these unconditional
//! rules to dedicated ad delivery and measurement hosts. Mixed-use sites,
//! shared CDNs, tag managers and path-specific rules belong in Chromium.

const BLOCKED: &[&str] = &[
    // Ad serving and exchanges.
    "adnxs.com",
    "ads.pubmatic.com",
    "adservice.google.com",
    "adsrvr.org",
    "amazon-adsystem.com",
    "bidswitch.net",
    "casalemedia.com",
    "criteo.net",
    "doubleclick.net",
    "googleadservices.com",
    "googlesyndication.com",
    "googletagservices.com",
    "openx.net",
    "rubiconproject.com",
    // Analytics collection and conversion pixels.
    "analytics.tiktok.com",
    "api.eu.amplitude.com",
    "api.segment.io",
    "api2.amplitude.com",
    "bat.bing.com",
    "ct.pinterest.com",
    "demdex.net",
    "google-analytics.com",
    "px.ads.linkedin.com",
    "tr.snapchat.com",
];

/// The proxy has already validated the ASCII authority and removed the port.
/// Match complete DNS labels only. No URL, request or decision is retained.
pub fn blocks(host: &str) -> bool {
    BLOCKED.iter().any(|suffix| {
        host.strip_suffix(suffix)
            .is_some_and(|prefix| prefix.is_empty() || prefix.ends_with('.'))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn matches_whole_labels_only() {
        for domain in BLOCKED {
            assert!(domain.contains('.'));
            assert!(blocks(domain));
            assert!(blocks(&format!("a.b.{domain}")));
            assert!(!blocks(&format!("not-{domain}")));
            assert!(!blocks(&format!("{domain}.example")));
        }
    }
}
