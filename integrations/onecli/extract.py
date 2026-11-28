"""重新生成从固定 OneCLI 源码取出的纯逻辑与原测试。"""
import argparse
import hashlib
import json
import re
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("checkout", type=Path)
parser.add_argument("--check", action="store_true")
args = parser.parse_args()
here = Path(__file__).resolve().parent
lock = json.loads((here.parents[1] / "upstreams.lock.json").read_bytes())["sources"]["onecli"]
base = "apps/gateway/crates/"


def upstream(relative):
    path = base + relative
    data = (args.checkout / path).read_bytes()
    if hashlib.sha256(data).hexdigest() != lock["files"][path]:
        raise SystemExit("OneCLI 来源锁不匹配 " + path)
    return data.decode()


def write(name, source, changes, code):
    result = (
        f"// SPDX-License-Identifier: Apache-2.0\n"
        f"// Copyright 2025-present ChartDB, Inc.\n"
        f"// Source: {lock['repository']}/blob/{lock['commit']}/{base + source}\n"
        f"// KeyPort: {changes}\n\n{code.strip()}\n"
    )
    path = here / "src" / name
    if args.check:
        if path.read_text() != result:
            raise SystemExit("派生文件与上游不一致 " + name)
    else:
        path.write_text(result)


def between(code, first, last):
    return code[code.index(first):code.index(last, code.index(first))].rstrip()


source = "proxy/src/egress.rs"
raw = upstream(source)
types = between(raw, "/// Why an address is not public.", "/// The error the guard")
rules = between(raw, "/// If `v6` carries an IPv4 address", "// ── Operator allowlist")
tests = between(raw, "    #[test]\n    fn public_addresses_pass()", "    #[test]\n    fn allowlist_opens_cidrs_ips_and_hosts()")
tests = "\n".join(line for line in tests.splitlines() if "strict().permits" not in line)
write("egress.rs", source, "Extract address classification and its tests; runtime endpoint policy stays in KeyPort.",
      "use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};\n\n" + types + "\n\n" + rules
      + "\n\n#[cfg(test)]\nmod tests {\n    use super::*;\n"
      + "    fn ip(addr: &str) -> IpAddr { addr.parse().unwrap() }\n\n" + tests + "\n}")

source = "inject/src/lib.rs"
raw = upstream(source)
rules = between(raw, "pub fn apply_injections(", "\n    count\n}")
rules = rules[:rules.index("                Injection::ReplaceHeader")] + rules[rules.index("                Injection::SetParam"):]
rules = rules[:rules.index("                Injection::SetPath")] + "            }\n        }\n    }\n\n    count\n}"
rules, replacements = re.subn(r' } else \{\s*warn!\([\s\S]*?\);\s*}', " }", rules, count=1)
assert replacements == 1
query = between(raw, "fn apply_set_param(", "// ── Path injection")
matchers = between(raw, "pub fn path_matches(", "// ── Vault credential")
base_types = """use http as hyper;
use http::header::{HeaderName, HeaderValue};

pub enum Injection {
    SetHeader { name: String, value: String },
    SetParam { name: String, value: String },
}

pub struct InjectionRule {
    pub path_pattern: String,
    pub injections: Vec<Injection>,
}"""
write("inject.rs", source, "Extract SetHeader/SetParam, path matching and query serialization; use http types directly.",
      base_types + "\n\n" + rules + "\n\n" + query + "\n\n" + matchers)

source = "summary/src/redact.rs"
raw = upstream(source)
predicates = between(raw, "/// Whether a JSON / form key", "/// A parsed value")
write("redact.rs", source, "Extract secret field and URL credential predicates for the KeyPort response boundary.",
      "use percent_encoding::percent_decode_str;\n\n" + predicates)

source = "common/src/method_override.rs"
raw = upstream(source)
write("method_override.rs", source, "Use the fixed HTTP method override lists in the gateway.",
      raw[raw.index("pub const HEADERS"):])
