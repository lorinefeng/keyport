mod claude;
mod codex;

use serde::{Deserialize, Serialize};
use std::fs::OpenOptions;
use std::io::{Read, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::Path;

const NAME: &str = "keyport";

#[derive(Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Action { Inspect, Install, Remove }

#[derive(Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
enum State { Missing, Owned, Disabled, Conflict }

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

fn hold_lock(path: &Path) -> Result<(), &'static str> {
    if !path.is_absolute() || path.file_name().and_then(|name| name.to_str()) != Some(".keyport-agent.lock") {
        return Err("同步锁路径无效");
    }
    if let Ok(metadata) = path.symlink_metadata() {
        if !metadata.is_file() { return Err("同步锁由用户管理"); }
    }
    let lock = OpenOptions::new().read(true).write(true).create(true).mode(0o600)
        .open(path).map_err(|_| "无法打开同步锁")?;
    lock.try_lock().map_err(|_| "已有 KeyPort 同步正在运行")?;
    let mut stdout = std::io::stdout().lock();
    stdout.write_all(b"ready\n").and_then(|_| stdout.flush()).map_err(|_| "无法确认同步锁")?;
    let _ = std::io::stdin().read(&mut [0]);
    Ok(())
}

fn main() {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    let result = match args.as_slice() {
        [] => run(),
        [flag, path] if flag == "--hold-lock" => hold_lock(Path::new(path)),
        _ => Err("无效的 KeyPort 配置命令"),
    };
    if let Err(reason) = result {
        eprintln!("{reason}");
        std::process::exit(1);
    }
}
