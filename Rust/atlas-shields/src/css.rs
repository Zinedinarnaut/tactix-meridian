//! Adblock supplies all actual selectors. Page content never becomes CSS.
//! For the host without a DOM token feed, precompute the generic class and
//! ID rules once. Site-specific exceptions still apply at lookup time.
use super::{AtlasShields, site};
use adblock::Engine;
use std::collections::HashSet;

const HIDE: &str = "{display:none!important}\n";

pub(super) struct Generic {
    selectors: Vec<String>,
    all: String,
}

fn simple(selector: &str) -> bool {
    selector.starts_with(['.', '#'])
        && selector[1..]
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
}

// Batch only plain class/ID selectors. Keep complex selectors independent so
// a browser ignoring an unsupported pseudo-class won't also ignore its peers.
fn write_css<'a>(out: &mut String, selectors: impl IntoIterator<Item = &'a str>, limit: usize) {
    let mut group = 0;
    for selector in selectors {
        if selector.is_empty()
            || selector.contains(['{', '}', '\0', '\n', '\r'])
            || selector.contains("</")
            || selector.contains("/*")
        {
            continue;
        }
        let plain = simple(selector);
        if group > 0 && (!plain || group >= 64) {
            out.push_str(HIDE);
            group = 0;
        }
        if out.len() + usize::from(group != 0) + selector.len() + HIDE.len() > limit {
            break;
        }
        if group > 0 {
            out.push(',');
        }
        out.push_str(selector);
        if plain {
            group += 1;
        } else {
            out.push_str(HIDE);
        }
    }
    if group != 0 {
        out.push_str(HIDE);
    }
}

fn sorted(mut selectors: Vec<String>) -> Vec<String> {
    selectors.sort_unstable_by(|a, b| a.len().cmp(&b.len()).then_with(|| a.cmp(b)));
    selectors.dedup();
    selectors
}

impl Generic {
    pub(super) fn index<'a>(engine: &Engine, lists: impl IntoIterator<Item = &'a str>) -> Self {
        let mut classes = HashSet::new();
        let mut ids = HashSet::new();
        for line in lists.into_iter().flat_map(str::lines) {
            // Also include generic rules with a negated domain prefix.
            let Some((_, selector)) = line.split_once("##") else {
                continue;
            };
            let (set, token) = if let Some(c) = selector.strip_prefix('.') {
                (&mut classes, c)
            } else if let Some(i) = selector.strip_prefix('#') {
                (&mut ids, i)
            } else {
                continue;
            };
            let name = token
                .split(|c: char| !(c.is_alphanumeric() || c == '-' || c == '_'))
                .next()
                .unwrap_or("");
            if !name.is_empty() {
                set.insert(name);
            }
        }
        let selectors = sorted(engine.hidden_class_id_selectors(classes, ids, &HashSet::new()));
        let mut all = String::new();
        write_css(&mut all, selectors.iter().map(String::as_str), 512 * 1024);
        Self { selectors, all }
    }
}

impl AtlasShields {
    pub(super) fn styles(&self, url: &str, classes: &str, ids: &str, limit: usize) -> String {
        let mut out = String::new();
        if site(url).is_none() {
            return out;
        }
        let page = self.engine.url_cosmetic_resources(url);
        let specific = sorted(page.hide_selectors.into_iter().collect());
        write_css(&mut out, specific.iter().map(String::as_str), limit);
        if page.generichide {
            return out;
        }
        if !classes.is_empty() || !ids.is_empty() {
            fn unique(s: &str) -> HashSet<&str> {
                s.split_ascii_whitespace()
                    .take(4096)
                    .collect::<HashSet<_>>()
            }
            let matched = sorted(self.engine.hidden_class_id_selectors(
                unique(classes),
                unique(ids),
                &page.exceptions,
            ));
            write_css(&mut out, matched.iter().map(String::as_str), limit);
        } else if page.exceptions.is_empty() && out.len() + self.generic.all.len() <= limit {
            out.push_str(&self.generic.all);
        } else {
            let applicable = self
                .generic
                .selectors
                .iter()
                .map(String::as_str)
                .filter(|s| !page.exceptions.contains(*s));
            write_css(&mut out, applicable, limit);
        }
        out
    }
}
