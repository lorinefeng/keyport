// SPDX-License-Identifier: Apache-2.0
// Copyright 2025-present ChartDB, Inc.
// Source: https://github.com/onecli/onecli/blob/90e874c0cf4e059401577f687bee93e9f376bc65/apps/gateway/crates/inject/src/lib.rs
// KeyPort: Extract SetHeader/SetParam, path matching and query serialization; use http types directly.

use http as hyper;
use http::header::{HeaderName, HeaderValue};

pub enum Injection {
    SetHeader { name: String, value: String },
    SetParam { name: String, value: String },
}

pub struct InjectionRule {
    pub path_pattern: String,
    pub injections: Vec<Injection>,
}

pub fn apply_injections(
    headers: &mut hyper::HeaderMap,
    request_path: &mut String,
    rules: &[InjectionRule],
) -> usize {
    let mut count = 0;

    for rule in rules {
        if !path_matches(request_path, &rule.path_pattern) {
            continue;
        }

        for injection in &rule.injections {
            match injection {
                Injection::SetHeader { name, value } => {
                    if let (Ok(header_name), Ok(header_value)) = (
                        HeaderName::from_bytes(name.as_bytes()),
                        HeaderValue::from_str(value),
                    ) {
                        headers.insert(header_name, header_value);
                        count += 1;
                    }
                }
                Injection::SetParam { name, value } => {
                    apply_set_param(request_path, name, value);
                    count += 1;
                }
            }
        }
    }

    count
}

fn apply_set_param(request_path: &mut String, name: &str, value: &str) {
    let encoded_pair = form_urlencoded::Serializer::new(String::new())
        .append_pair(name, value)
        .finish();
    let encoded_name = &encoded_pair[..encoded_pair
        .find('=')
        .expect("BUG: form_urlencoded always produces name=value")];

    // Strip fragment — query params must appear before it.
    let fragment = request_path.find('#').map(|pos| {
        let frag = request_path[pos..].to_string();
        request_path.truncate(pos);
        frag
    });

    match request_path.find('?') {
        None => {
            request_path.push('?');
            request_path.push_str(&encoded_pair);
        }
        Some(qmark) => {
            let query_start = qmark + 1;
            let query = request_path[query_start..].to_string();

            if query.is_empty() {
                request_path.push_str(&encoded_pair);
            } else {
                let mut result =
                    String::with_capacity(query_start + query.len() + 1 + encoded_pair.len());
                result.push_str(&request_path[..query_start]);

                let mut replaced = false;
                for (i, segment) in query.split('&').enumerate() {
                    if i > 0 {
                        result.push('&');
                    }
                    let seg_name = segment.split_once('=').map_or(segment, |(n, _)| n);
                    if seg_name == encoded_name && !replaced {
                        result.push_str(&encoded_pair);
                        replaced = true;
                    } else {
                        result.push_str(segment);
                    }
                }

                if !replaced {
                    result.push('&');
                    result.push_str(&encoded_pair);
                }

                *request_path = result;
            }
        }
    }

    if let Some(frag) = fragment {
        request_path.push_str(&frag);
    }
}

pub fn path_matches(request_path: &str, pattern: &str) -> bool {
    let path = request_path.split('?').next().unwrap_or(request_path);
    if pattern == "*" {
        return true;
    }
    if has_mid_path_wildcard(pattern) {
        return segment_wildcard_matches(path, pattern);
    }
    if let Some(prefix) = pattern.strip_suffix("/*") {
        return path == prefix
            || (path.starts_with(prefix) && path.as_bytes().get(prefix.len()) == Some(&b'/'));
    }
    if let Some(prefix) = pattern.strip_suffix('*') {
        return path.starts_with(prefix);
    }
    path == pattern
}

fn has_mid_path_wildcard(pattern: &str) -> bool {
    pattern.len() > 1 && pattern[..pattern.len() - 1].contains('*')
}

/// Match patterns with `*` wildcards in path segments. Each `*` matches
/// any characters within a single segment (no `/` crossing), except a
/// trailing standalone `*` which matches one or more remaining segments.
///
/// - `*` as a full segment matches any segment
/// - `*:predict` matches `abc:predict` (glob within a segment)
/// - trailing `*` matches 1+ remaining segments
/// - a pattern ending in `/` matches with OR without that trailing slash, at
///   the SAME depth: `/sobjects/*/` matches `/sobjects/Contact/` and
///   `/sobjects/Contact`, never `/sobjects/Contact/003xx`. The trailing slash
///   exists to pin depth (a terminal `*` would otherwise take 1+ segments),
///   and APIs such as Salesforce and Sentry accept both spellings of the same
///   endpoint. Mirrored in `packages/api/src/lib/path-match.ts`.
fn segment_wildcard_matches(path: &str, pattern: &str) -> bool {
    let mut path_segs: Vec<&str> = path.split('/').collect();
    let pat_segs: Vec<&str> = pattern.split('/').collect();

    // Slash-optional: a pattern ending in `/` (last segment empty) also
    // accepts the same path without its trailing slash, by matching as if the
    // empty last segment were there. The depth check below stays exact, so
    // this never lets the pattern reach one segment deeper.
    if pat_segs.len() > 1
        && pat_segs.last() == Some(&"")
        && path_segs.last() != Some(&"")
        && path_segs.len() + 1 == pat_segs.len()
    {
        path_segs.push("");
    }

    let trailing_wild = pat_segs.last() == Some(&"*");
    let fixed_pats = if trailing_wild {
        &pat_segs[..pat_segs.len() - 1]
    } else {
        &pat_segs[..]
    };

    if trailing_wild {
        if path_segs.len() < fixed_pats.len() + 1 {
            return false;
        }
    } else if path_segs.len() != pat_segs.len() {
        return false;
    }

    for (pat, seg) in fixed_pats.iter().zip(path_segs.iter()) {
        if !segment_matches(seg, pat) {
            return false;
        }
    }
    true
}

fn segment_matches(segment: &str, pattern: &str) -> bool {
    match pattern.find('*') {
        None => segment == pattern,
        Some(pos) => {
            let prefix = &pattern[..pos];
            let suffix = &pattern[pos + 1..];
            segment.starts_with(prefix)
                && segment.ends_with(suffix)
                && segment.len() >= prefix.len() + suffix.len()
        }
    }
}
