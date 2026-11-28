// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Jason Young
// Source: https://github.com/farion1231/cc-switch/blob/1963028ee162ac467e1b1a641e6be876e9a191ad/src-tauri/src/mcp/codex.rs
// Adapted from upsert_mcp_server_table and remove_mcp_server_from_doc.
// KeyPort preserves malformed tables and refuses changes to a legacy or unowned entry.

use toml_edit::{table, value, DocumentMut, Item, Table, TableLike};

use crate::{Action, Plan, State, NAME};

fn upsert_mcp_server_table(doc: &mut DocumentMut, id: &str, entry: Table) -> Result<(), &'static str> {
    if doc.get("mcp_servers").is_none() {
        doc["mcp_servers"] = table();
    }
    let servers = doc
        .get_mut("mcp_servers")
        .and_then(Item::as_table_like_mut)
        .ok_or("Codex 的 mcp_servers 不是表，保留原样")?;
    servers.insert(id, Item::Table(entry));
    Ok(())
}

fn remove_mcp_server_from_doc(doc: &mut DocumentMut, id: &str) {
    if let Some(servers) = doc.get_mut("mcp_servers").and_then(Item::as_table_like_mut) {
        servers.remove(id);
    }
}

fn is_owned(entry: &dyn TableLike, executable: &str) -> bool {
    let args = entry.get("args").and_then(Item::as_array);
    let env_empty = entry.get("env").is_none_or(|value| value.as_table_like().is_some_and(TableLike::is_empty));
    entry.get("command").and_then(Item::as_str) == Some(executable)
        && args.is_some_and(|args| args.len() == 1 && args.get(0).and_then(|v| v.as_str()) == Some("mcp"))
        && entry.get("url").is_none()
        && env_empty
}

pub fn plan(content: &str, executable: &str, action: Action) -> Result<Plan, &'static str> {
    let mut doc = content.parse::<DocumentMut>().map_err(|_| "Codex 配置不是有效的 TOML")?;
    let legacy = doc.get("mcp").and_then(Item::as_table_like)
        .and_then(|table| table.get("servers")).and_then(Item::as_table_like)
        .and_then(|table| table.get(NAME));
    if legacy.is_some() {
        if action != Action::Install {
            return Ok(Plan { before: State::Conflict, replacement: None });
        }
        return Err("发现旧格式的同名 MCP，请先处理配置冲突");
    }
    let current = match doc.get("mcp_servers") {
        Some(value) => value.as_table_like().ok_or("Codex 的 mcp_servers 不是表，保留原样")?.get(NAME),
        None => None,
    };
    let owned = match current {
        Some(value) => value.as_table_like().is_some_and(|entry| is_owned(entry, executable)),
        None => false,
    };
    if current.is_some() && !owned {
        if action != Action::Install {
            return Ok(Plan { before: State::Conflict, replacement: None });
        }
        return Err("Codex 已有同名 MCP，保留用户版本");
    }
    if action == Action::Inspect
        && current.and_then(Item::as_table_like)
            .and_then(|entry| entry.get("enabled"))
            .and_then(Item::as_bool) == Some(false)
    {
        return Ok(Plan { before: State::Disabled, replacement: None });
    }
    match (action, owned) {
        (Action::Install, false) => {
            let mut spec = Table::new();
            spec.insert("command", value(executable));
            let mut args = toml_edit::Array::new();
            args.push("mcp");
            spec.insert("args", value(args));
            upsert_mcp_server_table(&mut doc, NAME, spec)?;
            Ok(Plan { before: State::Missing, replacement: Some(doc.to_string()) })
        }
        (Action::Remove, true) => {
            remove_mcp_server_from_doc(&mut doc, NAME);
            Ok(Plan { before: State::Owned, replacement: Some(doc.to_string()) })
        }
        _ => Ok(Plan { before: if owned { State::Owned } else { State::Missing }, replacement: None }),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn preserves_existing_servers_in_a_valid_table() {
        let original = "# 用户配置\n[mcp_servers.keep]\ncommand = \"keep\"\n";
        let updated = plan(original, "/KeyPort", Action::Install).unwrap().replacement.unwrap();
        assert!(updated.starts_with(original));
        assert_eq!(plan(&updated, "/KeyPort", Action::Remove).unwrap().replacement.unwrap().trim_end(), original.trim_end());
    }

    #[test]
    fn accepts_inline_tables_without_removing_siblings() {
        let original = "mcp_servers = { keyport = { command = \"/KeyPort\", args = [\"mcp\"] }, keep = { command = \"y\" } }\n";
        let updated = plan(original, "/KeyPort", Action::Remove).unwrap().replacement.unwrap();
        assert!(updated.contains("keep"));
        assert!(!updated.contains("keyport"));
        let blank = "mcp_servers = { keep = { command = \"y\" } }\n";
        let inserted = plan(blank, "/KeyPort", Action::Install).unwrap().replacement.unwrap();
        assert!(inserted.contains("keep"));
        assert!(plan(&inserted,"/KeyPort",Action::Inspect).unwrap().before == State::Owned);
    }

    #[test]
    fn malformed_table_and_unowned_entries_are_preserved() {
        let malformed = "mcp_servers = 42\n";
        let custom = "[mcp_servers.keyport]\ncommand = \"/another\"\n";
        let legacy = "[mcp.servers.keyport]\ncommand = \"/KeyPort\"\n";
        assert!(plan(malformed, "/KeyPort", Action::Remove).is_err());
        for content in [custom, legacy] {
            assert!(plan(content, "/KeyPort", Action::Install).is_err());
            let remove = plan(content, "/KeyPort", Action::Remove).unwrap();
            assert!(remove.before == State::Conflict && remove.replacement.is_none());
        }
    }

    #[test]
    fn reports_a_disabled_managed_server_without_changing_it() {
        let content = "[mcp_servers.keyport]\ncommand = \"/KeyPort\"\nargs = [\"mcp\"]\nenabled = false\n";
        let current = plan(content, "/KeyPort", Action::Inspect).unwrap();
        assert!(current.before == State::Disabled && current.replacement.is_none());
        assert!(plan(content, "/KeyPort", Action::Install).unwrap().replacement.is_none());
    }
}
