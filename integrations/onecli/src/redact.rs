// SPDX-License-Identifier: Apache-2.0
// Copyright 2025-present ChartDB, Inc.
// Source: https://github.com/onecli/onecli/blob/90e874c0cf4e059401577f687bee93e9f376bc65/apps/gateway/crates/summary/src/redact.rs
// KeyPort: Extract secret field and URL credential predicates for the KeyPort response boundary.

use percent_encoding::percent_decode_str;

/// Whether a JSON / form key names a secret (`password`, `client_secret`,
/// `api_key`, a 2FA key, a session cookie, …). A header-style or spaced
/// spelling (`X-Api-Key`, `api key`) names the same secret as its snake_case
/// one.
#[must_use]
pub fn is_sensitive_key(k: &str) -> bool {
    let k = k.to_ascii_lowercase().replace(['-', ' '], "_");
    // A PIN only as the whole name: as a fragment, `pin` is in `shipping`.
    k == "pin"
        || [
            "authorization",
            "password",
            "passwd",
            "secret",
            "token",
            "api_key",
            "apikey",
            "access_key",
            "accesskey",
            "private_key",
            "client_secret",
            "refresh_token",
            "twofactor",
            "two_factor",
            "cookie",
        ]
        .iter()
        .any(|p| k.contains(p))
}

/// Name fragments that mark a credential in a URL query on top of the secret
/// keys a body is masked by ([`is_sensitive_key`]): request signatures
/// (`sig`, `X-Amz-Signature`), `X-Amz-Credential`, embedded auth tokens
/// (`tempauth`, `authtoken`), OAuth `code`, and session handles that
/// authorize on their own (`session_id`, a resumable upload's `upload_id`).
const URL_CREDENTIAL_FRAGMENTS: [&str; 6] =
    ["sig", "auth", "code", "credential", "session", "upload_id"];

/// Whether a URL query parameter's name looks like it carries a credential.
///
/// Substring-matched on the decoded, lowercased name, so a provider's new
/// `*_token` or `*_secret` is covered the day it appears, and any name ending
/// in `key` is one (Google's and Trello's `key`, `x-api-key`, Azure API
/// Management's `subscription-key`).
/// Deliberately over-inclusive: masking a harmless `next_token` cursor or a
/// `sort_key` costs a little readability, a missed credential costs a leak.
#[must_use]
pub fn is_url_credential(name: &str) -> bool {
    let name = percent_decode_str(name)
        .decode_utf8_lossy()
        .to_ascii_lowercase();
    name.ends_with("key")
        || is_sensitive_key(&name)
        || URL_CREDENTIAL_FRAGMENTS.iter().any(|f| name.contains(f))
}
