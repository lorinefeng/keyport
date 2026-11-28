mod claude;
mod codex;

use serde::{Deserialize, Serialize};
use std::io::{Read, Write};

const NAME: &str = "keyport";

#[derive(Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Action { Inspect, Install, Remove }

#[derive(Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
enum State { Missing, Owned }

#[derive(Serialize)]
struct Plan {
    before: State,
    #[serde(skip_serializing_if = "Option::is_none")]
    replacement: Option<String>,
}

#[derive(Deserialize)]
struct Input {
    client: String,
    action: Action,
    executable: String,
    content: String,
}

fn run() -> Result<(), &'static str> {
    let mut bytes = Vec::new();
    std::io::stdin().take(16 * 1024 * 1024 + 1).read_to_end(&mut bytes).map_err(|_| "配置请求读取失败")?;
    if bytes.len() > 16 * 1024 * 1024 { return Err("客户端配置文件过大"); }
    let input: Input = serde_json::from_slice(&bytes).map_err(|_| "无效的配置请求")?;
    if !input.executable.starts_with('/') || input.executable.contains('\0') {
        return Err("KeyPort MCP 程序路径无效");
    }
    let plan = match input.client.as_str() {
        "codex" => codex::plan(&input.content, &input.executable, input.action),
        "claude" => claude::plan(&input.content, &input.executable, input.action),
        _ => Err("未支持的 MCP 适配器"),
    }?;
    let stdout = std::io::stdout();
    let mut out = stdout.lock();
    serde_json::to_writer(&mut out, &plan).map_err(|_| "无法返回配置结果")?;
    out.write_all(b"\n").map_err(|_| "无法返回配置结果")
}

fn main() {
    if let Err(reason) = run() {
        eprintln!("{reason}");
        std::process::exit(1);
    }
}
