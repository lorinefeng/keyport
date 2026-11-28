// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Jason Young
// Source: https://github.com/farion1231/cc-switch/blob/1963028ee162ac467e1b1a641e6be876e9a191ad/src-tauri/src/mcp/claude.rs
// Adapted from its single-server merge and remove; check ownership before changing data.

use serde_json::{json, Value};

use crate::{Action, Plan, State, NAME};

pub fn plan(content: &str, executable: &str, action: Action) -> Result<Plan, &'static str> {
    let mut root: Value = if content.trim().is_empty() {
        json!({})
    } else {
        serde_json::from_str(content).map_err(|_| "Claude Code 配置不是有效的 JSON")?
    };
    let root = root.as_object_mut().ok_or("Claude Code 配置应为 JSON 对象")?;
    if !root.contains_key("mcpServers") {
        if action != Action::Install {
            return Ok(Plan { before: State::Missing, replacement: None });
        }
        root.insert("mcpServers".into(), json!({}));
    }
    let servers = root.get_mut("mcpServers").and_then(Value::as_object_mut)
        .ok_or("Claude Code 的 mcpServers 不是对象，保留原样")?;
    let expected = json!({ "type": "stdio", "command": executable, "args": ["mcp"] });
    let before = match servers.get(NAME) {
        Some(existing) => {
            let owns = existing["command"] == expected["command"] && existing["args"] == expected["args"]
                && existing.get("type").is_none_or(|value| value == "stdio")
                && existing.get("url").is_none()
                && existing.get("env").is_none_or(|value| value.as_object().is_some_and(|obj| obj.is_empty()));
            if !owns {
                if action != Action::Install {
                    return Ok(Plan { before: State::Conflict, replacement: None });
                }
                return Err("Claude Code 已有同名 MCP，保留用户版本");
            }
            State::Owned
        }
        None => State::Missing,
    };
    match (action, before) {
        (Action::Install, State::Missing) => { servers.insert(NAME.into(), expected); }
        (Action::Remove, State::Owned) => { servers.shift_remove(NAME); }
        _ => { return Ok(Plan { before, replacement: None }); }
    }
    let replacement = serde_json::to_string_pretty(root).map_err(|_| "无法序列化客户端配置")? + "\n";
    Ok(Plan { before, replacement: Some(replacement) })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn leaves_other_tools_projects_and_settings_intact() {
        let original = r#"{ "tools": true, "mcpServers": {"keep":{"command":"abc"}}, "projects":{"workspace":{"keep":true}} }"#;
        let installed = plan(original, "/KeyPort", Action::Install).unwrap().replacement.unwrap();
        let removed = plan(&installed, "/KeyPort", Action::Remove).unwrap().replacement.unwrap();
        assert_eq!(serde_json::from_str::<Value>(&removed).unwrap(), serde_json::from_str::<Value>(original).unwrap());
    }
}
