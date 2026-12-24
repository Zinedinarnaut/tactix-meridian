use super::*;

const PAGE: &str = "https://news.example.com/";
const ADS: &str = "||ads.example.net^$third-party,image\n||example.com/promo.js$script\n##.ad-banner\n###ad-leader\nexample.com##.sponsored";
const PRIVACY: &str = "@@||ads.example.net/show.jpg$image,domain=example.com\n||pixel.example.org^$xmlhttprequest,third-party\nexample.com#@#.ad-banner\n@@||example.edu^$generichide\nexample.edu##.local";

fn bytes(text: &str) -> AtlasShieldBytes {
    AtlasShieldBytes {
        data: text.as_ptr().cast(),
        len: text.len(),
    }
}

#[test]
fn respects_party_type_path_and_cross_list_exceptions() {
    let e = AtlasShields::new(ADS, PRIVACY).unwrap();
    for (url, source, kind, blocked) in [
        ("https://ads.example.net/x", PAGE, "image", true),
        ("https://ads.example.net/x", PAGE, "script", false),
        (
            "https://ads.example.net/x",
            "https://www.example.net",
            "image",
            false,
        ),
        ("https://ads.example.net/show.jpg", PAGE, "image", false),
        (
            "https://ads.example.net/show.jpg",
            "https://other.org",
            "image",
            true,
        ),
        ("https://news.example.com/promo.js", PAGE, "script", true),
        ("https://news.example.com/main.js", PAGE, "script", false),
        ("https://pixel.example.org/x", PAGE, "xhr", true),
        ("https://pixel.example.org/x", PAGE, "document", false),
    ] {
        assert_eq!(
            e.check(url, source, kind, "GET"),
            Some(blocked),
            "{url} {source} {kind}"
        );
    }
}

#[test]
fn site_rules_and_generic_exceptions_apply_with_or_without_tokens() {
    let e = AtlasShields::new(ADS, PRIVACY).unwrap();
    for (classes, ids) in [("", ""), ("ad-banner", "ad-leader")] {
        let css = e.styles(PAGE, classes, ids, 4096);
        assert!(!css.contains(".ad-banner"), "{css}");
        assert!(
            css.contains(".sponsored") && css.contains("#ad-leader"),
            "{css}"
        );
        let elsewhere = e.styles("https://other.net/", classes, ids, 4096);
        assert!(elsewhere.contains(".ad-banner"), "{elsewhere}");
        let suppressed = e.styles("https://example.edu", classes, ids, 4096);
        assert_eq!(suppressed, ".local{display:none!important}\n");
    }
}

#[test]
fn private_suffixes_ip_literals_and_schemeful_websocket_sites() {
    for (url, top, expected) in [
        (
            "https://a.example.co.uk:443/x",
            "https://b.example.co.uk",
            0,
        ),
        ("https://a.co.uk", "https://b.co.uk", 1),
        ("https://a.github.io", "https://b.github.io", 1),
        ("https://x.a.github.io", "https://a.github.io", 0),
        ("https://a.b.com", "https://a.b.com.example.org", 1),
        ("wss://stream.example.com", "https://Example.com/", 0),
        ("http://example.com", "https://example.com", 1),
        ("http://127.0.0.1", "http://127.0.0.2", 1),
        ("http://[::1]", "http://[::2]", 1),
        ("http://[::1]", "http://[::1]:1234", 0),
        ("https://example.com", "about:blank", -1),
        ("bad URL", PAGE, -1),
    ] {
        assert_eq!(
            unsafe { atlas_shields_cross_site(bytes(url), bytes(top)) },
            expected,
            "{url} {top}"
        );
    }
}

#[test]
fn no_style_or_scriptlet_payloads_and_no_dom_injection() {
    let e = AtlasShields::new("example.com##.good\nexample.com##+js(noop)\nexample.com##.bad:style(color:red)\nexample.com##.test{background:url(https://external.invalid)}","##.ok").unwrap();
    let css = e.styles(
        PAGE,
        "fake{background:url(https://external.invalid)}",
        "anything",
        1024,
    );
    assert_eq!(css, ".good{display:none!important}\n");
}

#[test]
fn ffi_lifetimes_invalid_spans_and_termination() {
    let empty = AtlasShieldBytes {
        data: ptr::null(),
        len: 0,
    };
    let missing = AtlasShieldBytes {
        data: ptr::null(),
        len: 4,
    };
    let garbage = [0xffu8];
    let invalid = AtlasShieldBytes {
        data: garbage.as_ptr().cast(),
        len: 1,
    };
    let huge = AtlasShieldBytes {
        data: bytes("x").data,
        len: LIST_LIMIT + 1,
    };
    unsafe {
        for bad in [empty, missing, invalid, huge, bytes("a\0b")] {
            assert!(atlas_shields_new(bad, bytes(PRIVACY)).is_null());
            assert!(atlas_shields_new(bytes(ADS), bad).is_null());
        }
        let engine = {
            let ads = String::from(ADS);
            let privacy = String::from(PRIVACY);
            atlas_shields_new(bytes(&ads), bytes(&privacy))
        };
        assert!(!engine.is_null());
        let check =
            |e, target| atlas_shields_check(e, target, bytes(PAGE), bytes("image"), bytes("GET"));
        let url = bytes("https://ads.example.net/ad.jpg");
        assert_eq!(check(engine, url), 1);
        assert_eq!(check(engine, bytes(PAGE)), 0);
        assert_eq!(check(ptr::null(), url), -1);
        for bad in [empty, missing, invalid, huge] {
            assert_eq!(check(engine, bad), -1);
        }
        for cap in 0..=100 {
            let mut buf = [0x7fu8; 128];
            let written = atlas_shields_css(
                engine,
                bytes(PAGE),
                empty,
                empty,
                buf.as_mut_ptr().cast(),
                cap,
            );
            assert!(written <= cap);
            assert!(buf[written..].iter().all(|b| *b == 0x7f));
            let css = str::from_utf8(&buf[..written]).unwrap();
            assert!(css.is_empty() || css.ends_with("{display:none!important}\n"));
            assert!(!css.contains(".ad-banner"));
        }
        assert_eq!(
            atlas_shields_css(engine, bytes(PAGE), empty, empty, ptr::null_mut(), 4),
            0
        );
        atlas_shields_free(engine);
        atlas_shields_free(ptr::null_mut());
    }
}

#[test]
fn concurrent_matching_uses_shared_engine() {
    fn shareable<T: Send + Sync>() {}
    shareable::<AtlasShields>();
    let e = AtlasShields::new(ADS, PRIVACY).unwrap();
    std::thread::scope(|jobs| {
        for _ in 0..6 {
            jobs.spawn(|| {
                for _ in 0..32 {
                    assert_eq!(
                        e.check("https://ads.example.net/spot", PAGE, "image", "GET"),
                        Some(true)
                    );
                    assert!(e.styles(PAGE, "", "", 4096).contains(".sponsored"));
                }
            });
        }
    });
}

#[test]
fn bundled_lists_block_known_ad_and_analytics_requests() {
    let start = std::time::Instant::now();
    let e = AtlasShields::new(
        include_str!("../../../Resources/Shields/easylist.txt"),
        include_str!("../../../Resources/Shields/easyprivacy.txt"),
    )
    .unwrap();
    let elapsed = start.elapsed();
    let styles = e.styles(PAGE, "", "", 512 * 1024);
    println!(
        "Bundled initialization {elapsed:?}, default CSS {} bytes",
        styles.len()
    );
    assert_eq!(
        e.check("https://demand.supply/script.js", PAGE, "script", "GET"),
        Some(true)
    );
    assert_eq!(
        e.check(
            "https://www.google-analytics.com/analytics.js",
            PAGE,
            "script",
            "GET"
        ),
        Some(true)
    );
    assert_eq!(
        e.check("https://www.example.com/article", PAGE, "document", "GET"),
        Some(false)
    );
    assert!(styles.contains(".ad-unit") && styles.contains("#ad_banner"));
    assert!(
        e.styles("https://gamejolt.com", "", "", 512 * 1024)
            .contains(".-ad-widget")
    );
    assert!(styles.len() < 510 * 1024);
}
