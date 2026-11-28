// SPDX-License-Identifier: MIT

mod egress;
mod inject;
mod method_override;
mod redact;

use std::ffi::{c_char, CStr, CString};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use std::ptr;

use inject::{apply_injections, Injection, InjectionRule};

/// The caller supplies either null or a valid NUL-terminated string for this call.
unsafe fn text<'a>(value: *const c_char) -> Option<&'a str> {
    if value.is_null() {
        None
    } else {
        unsafe { CStr::from_ptr(value) }.to_str().ok()
    }
}

fn optional_text(value: String) -> *mut c_char {
    CString::new(value).map_or(ptr::null_mut(), CString::into_raw)
}

#[no_mangle]
pub extern "C" fn kp_public_ipv4(address: u32) -> i32 {
    i32::from(egress::classify(IpAddr::V4(Ipv4Addr::from(address))).is_none())
}

/// The caller supplies 16 readable bytes in network order.
#[no_mangle]
pub unsafe extern "C" fn kp_public_ipv6(address: *const u8) -> i32 {
    if address.is_null() {
        return 0;
    }
    let octets = unsafe { address.cast::<[u8; 16]>().read() };
    i32::from(egress::classify(IpAddr::V6(Ipv6Addr::from(octets))).is_none())
}

/// Explicitly configured IPv6 loopback or unique local address.
#[no_mangle]
pub unsafe extern "C" fn kp_private_ipv6(address: *const u8) -> i32 {
    if address.is_null() {
        return 0;
    }
    let octets = unsafe { address.cast::<[u8; 16]>().read() };
    let ip = Ipv6Addr::from(octets);
    i32::from((ip.is_loopback() || octets[0] & 0xfe == 0xfc)
        && egress::classify(IpAddr::V6(ip)) == Some(egress::Restricted::Internal))
}

fn inject_header(name: &str, value: &str) -> Option<String> {
    let rule = InjectionRule {
        path_pattern: "/".into(),
        injections: vec![Injection::SetHeader { name: name.into(), value: value.into() }],
    };
    let mut headers = http::HeaderMap::new();
    let count = apply_injections(&mut headers, &mut "/".into(), &[rule]);
    let checked = headers.get(name)?.to_str().ok()?;
    (count == 1).then(|| format!("{name}: {checked}"))
}

/// The returned header is owned by Rust. It must be released with kp_drop_string.
#[no_mangle]
pub unsafe extern "C" fn kp_format_header(name: *const c_char, value: *const c_char) -> *mut c_char {
    let (Some(name), Some(value)) = (unsafe { text(name) }, unsafe { text(value) }) else {
        return ptr::null_mut();
    };
    let lower = name.to_ascii_lowercase();
    if method_override::HEADERS.contains(&lower.as_str())
        || ["host", "proxy-authorization", "proxy-connection", "connection", "content-length",
            "transfer-encoding", "upgrade", "te", "trailer"].contains(&lower.as_str())
    {
        return ptr::null_mut();
    }
    inject_header(name, value).map_or(ptr::null_mut(), optional_text)
}

/// Transform the already validated target URL. The credential name must be absent
/// from the original query so that one request never contains competing values.
#[no_mangle]
pub unsafe extern "C" fn kp_append_auth_query(
    url: *const c_char,
    name: *const c_char,
    value: *const c_char,
) -> *mut c_char {
    let (Some(url), Some(name), Some(value)) =
        (unsafe { text(url) }, unsafe { text(name) }, unsafe { text(value) })
    else { return ptr::null_mut(); };
    if method_override::PARAMS.iter().any(|param| name.eq_ignore_ascii_case(param))
        || !valid_target_query(url, Some(name))
    {
        return ptr::null_mut();
    }
    let rule = InjectionRule {
        path_pattern: "*".into(),
        injections: vec![Injection::SetParam { name: name.into(), value: value.into() }],
    };
    let mut target = url.to_string();
    let changed = apply_injections(&mut http::HeaderMap::new(), &mut target, &[rule]);
    if changed == 1 { optional_text(target) } else { ptr::null_mut() }
}

fn valid_target_query(url: &str, reserved: Option<&str>) -> bool {
    url.split_once('?').map_or(true, |(_, query)| {
        form_urlencoded::parse(query.as_bytes()).all(|(name, _)| {
            !method_override::PARAMS.iter().any(|blocked| name.eq_ignore_ascii_case(blocked))
                && !reserved.is_some_and(|key| name.eq_ignore_ascii_case(key))
        })
    })
}

#[no_mangle]
pub unsafe extern "C" fn kp_target_query_allowed(url: *const c_char) -> i32 {
    i32::from(unsafe { text(url) }.is_some_and(|url| valid_target_query(url, None)))
}

#[no_mangle]
pub unsafe extern "C" fn kp_sensitive_name(name: *const c_char, query: i32) -> i32 {
    i32::from(unsafe { text(name) }.is_some_and(|name| {
        if query != 0 {
            redact::is_url_credential(name)
        } else {
            redact::is_sensitive_key(name)
                || ["credential", "signature", "signedurl"].contains(&name.to_ascii_lowercase().as_str())
        }
    }))
}

/// Only pointers returned by a KeyPort Rust string function can be released here.
#[no_mangle]
pub unsafe extern "C" fn kp_drop_string(value: *mut c_char) {
    if !value.is_null() {
        drop(unsafe { CString::from_raw(value) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn header_and_query_preserve_request_shape() {
        assert_eq!(inject_header("Authorization", "Bearer synthetic").as_deref(), Some("Authorization: Bearer synthetic"));
        assert_eq!(inject_header("X-Api-Key", "bad\nvalue"), None);
        let mut headers = http::HeaderMap::new();
        let mut request = "https://example.test/v1?sort=a%20b".to_string();
        let rule = InjectionRule {
            path_pattern: "*".into(),
            injections: vec![Injection::SetParam { name: "access_key".into(), value: "a+b & c".into() }],
        };
        assert_eq!(apply_injections(&mut headers, &mut request, &[rule]), 1);
        assert_eq!(request, "https://example.test/v1?sort=a%20b&access_key=a%2Bb+%26+c");
        assert!(valid_target_query(&request, None));
        assert!(!valid_target_query(&request, Some("access_key")));
        assert!(!valid_target_query("https://example.test/v1?_method=POST", None));
    }

    #[test]
    fn derives_redaction_predicates_from_onecli() {
        assert!(redact::is_sensitive_key("X-Api-Key"));
        assert!(redact::is_url_credential("X-Amz-Signature"));
        assert!(!redact::is_sensitive_key("display_name"));
    }
}
