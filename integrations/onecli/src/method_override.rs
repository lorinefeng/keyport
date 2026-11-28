// SPDX-License-Identifier: Apache-2.0
// Copyright 2025-present ChartDB, Inc.
// Source: https://github.com/onecli/onecli/blob/90e874c0cf4e059401577f687bee93e9f376bc65/apps/gateway/crates/common/src/method_override.rs
// KeyPort: Use the fixed HTTP method override lists in the gateway.

pub const HEADERS: &[&str] = &[
    "x-http-method-override",
    "x-http-method",
    "x-method-override",
    "x-goog-http-method-override",
];

/// Override query parameters, lowercase; compare a decoded name
/// case-insensitively. `_HttpMethod` is Salesforce's (documented as
/// case-sensitive there, so folding case only ever adds refusals) and
/// `_method` the Rails/Laravel convention. `$httpMethod` is not among
/// Google's documented system parameters, but Google reads every `$` name as
/// one, so it is listed defensively.
pub const PARAMS: &[&str] = &["_httpmethod", "_method", "$httpmethod"];
