use super::transcript::{blocks_from_content, tool_result_text, truncate};
use super::turn::{Turn, TurnRequest};
use crate::state::AppState;
use anyhow::{Context, Result};
use serde_json::{json, Value};
use std::process::Stdio;
use std::sync::atomic::Ordering;
use std::sync::Arc;
use std::time::Duration;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::process::Command;

/// 这些是父 Claude Code 会话注入的环境变量，子进程必须清掉，
/// 否则会被当成嵌套会话。
const REMOVE_ENV: &[&str] = &[
    "CLAUDECODE",
    "CLAUDE_CODE_ENTRYPOINT",
    "CLAUDE_CODE_SESSION_ID",
    "CLAUDE_CODE_CHILD_SESSION",
    "CLAUDE_PID",
    "CLAUDE_CODE_MESSAGING_SOCKET",
    "CLAUDE_CODE_MESSAGING_TOKEN",
    "CLAUDE_CODE_SESSION_ATTENDED",
    "CLAUDE_CODE_CHILD_NOTES_DIR",
    "CLAUDE_EFFORT",
];

pub async fn run_turn(
    state: Arc<AppState>,
    turn: Arc<Turn>,
    req: TurnRequest,
    cwd: String,
    is_new: bool,
    model: Option<String>,
    permission: String,
) {
    turn.emit(json!({
        "type": "turn_started",
        "turn_id": turn.id,
        "session_id": turn.session_id,
        "model": model,
    }));
    if let Err(e) = execute(&state, &turn, &req, &cwd, is_new, model.as_deref(), &permission).await
    {
        let msg = format!("{e:#}");
        turn.emit(json!({"type": "error", "message": msg}));
        turn.finish("error", None, None, Some(msg));
    }
    state.turns.finish(&turn);
}

async fn execute(
    state: &Arc<AppState>,
    turn: &Arc<Turn>,
    req: &TurnRequest,
    cwd: &str,
    is_new: bool,
    model: Option<&str>,
    permission: &str,
) -> Result<()> {
    let cfg = &state.cfg;
    let mut cmd = Command::new(&cfg.claude_exe);
    cmd.current_dir(cwd);
    cmd.arg("-p")
        .arg("--input-format")
        .arg("stream-json")
        .arg("--output-format")
        .arg("stream-json")
        .arg("--verbose")
        .arg("--include-partial-messages");

    if is_new {
        cmd.arg("--session-id").arg(&turn.session_id);
    } else {
        cmd.arg("--resume").arg(&turn.session_id);
    }
    if let Some(m) = model {
        cmd.arg("--model").arg(m);
    }
    cmd.arg("--permission-mode").arg(permission);
    if !cfg.allowed_tools.is_empty() {
        cmd.arg("--allowedTools").arg(cfg.allowed_tools.join(","));
    }
    if !cfg.disallowed_tools.is_empty() {
        cmd.arg("--disallowedTools")
            .arg(cfg.disallowed_tools.join(","));
    }
    if let Some(budget) = cfg.max_budget_usd {
        cmd.arg("--max-budget-usd").arg(format!("{budget}"));
    }
    if let Some(suffix) = &cfg.system_prompt_suffix {
        cmd.arg("--append-system-prompt").arg(suffix);
    }

    cmd.env("CLAUDE_CONFIG_DIR", &cfg.claude_config_dir);
    for key in REMOVE_ENV {
        cmd.env_remove(key);
    }
    cmd.stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());

    #[cfg(windows)]
    {
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }

    let mut child = cmd
        .spawn()
        .with_context(|| format!("启动 claude 失败: {}", cfg.claude_exe))?;
    let pid = child.id().unwrap_or(0);
    turn.pid.store(pid, Ordering::Relaxed);

    // 写入一条 user 消息后关闭 stdin。
    if let Some(mut stdin) = child.stdin.take() {
        let mut content = Vec::with_capacity(req.images.len() + 1);
        if !req.text.trim().is_empty() {
            content.push(json!({"type": "text", "text": req.text}));
        }
        for img in &req.images {
            content.push(json!({
                "type": "image",
                "source": {
                    "type": "base64",
                    "media_type": img.media_type,
                    "data": img.data,
                }
            }));
        }
        let payload = json!({
            "type": "user",
            "message": {
                "role": "user",
                "content": content
            }
        });
        let mut line = payload.to_string();
        line.push('\n');
        stdin
            .write_all(line.as_bytes())
            .await
            .context("写入 claude stdin 失败")?;
        let _ = stdin.shutdown().await;
    }

    let stderr = child.stderr.take().context("无法读取 claude stderr")?;
    let stderr_task = tokio::spawn(async move {
        let mut buf = Vec::new();
        let mut limited = stderr.take(64 * 1024);
        let _ = limited.read_to_end(&mut buf).await;
        String::from_utf8_lossy(&buf).to_string()
    });

    let stdout = child.stdout.take().context("无法读取 claude stdout")?;
    let mut lines = BufReader::new(stdout).lines();

    let sleep = tokio::time::sleep(Duration::from_secs(cfg.turn_timeout_secs.max(30)));
    tokio::pin!(sleep);

    let mut cancelled = false;
    let mut timed_out = false;

    loop {
        tokio::select! {
            _ = turn.cancel.cancelled() => {
                cancelled = true;
                break;
            }
            _ = &mut sleep => {
                timed_out = true;
                break;
            }
            line = lines.next_line() => {
                match line {
                    Ok(Some(l)) => {
                        handle_line(turn, &l);
                        if turn.is_done() {
                            break;
                        }
                    }
                    Ok(None) => break,
                    Err(e) => {
                        turn.emit(json!({"type": "error", "message": format!("读取 claude 输出失败: {e}")}));
                        break;
                    }
                }
            }
        }
    }

    if cancelled || timed_out {
        kill_tree(pid).await;
        let _ = child.start_kill();
    }

    drop(lines);
    let wait = child.wait().await;
    let stderr_text = tokio::time::timeout(Duration::from_secs(3), stderr_task)
        .await
        .ok()
        .and_then(|r| r.ok())
        .unwrap_or_default();
    let stderr_tail = truncate(stderr_text.trim(), 2000);

    if cancelled {
        turn.finish("cancelled", None, None, None);
    } else if timed_out {
        turn.finish("error", None, None, Some("回合超时".to_string()));
    } else if !turn.is_done() {
        let ok = wait.map(|s| s.success()).unwrap_or(false);
        let msg = if stderr_tail.is_empty() {
            if ok {
                "claude 退出但未返回 result".to_string()
            } else {
                "claude 异常退出".to_string()
            }
        } else {
            stderr_tail
        };
        turn.emit(json!({"type": "error", "message": msg}));
        turn.finish("error", None, None, Some(msg));
    }

    Ok(())
}

fn handle_line(turn: &Turn, line: &str) {
    let Ok(v) = serde_json::from_str::<Value>(line) else {
        return;
    };
    match v.get("type").and_then(|t| t.as_str()) {
        Some("system") => {
            if v.get("subtype").and_then(|s| s.as_str()) == Some("init") {
                turn.emit(json!({
                    "type": "init",
                    "session_id": v.get("session_id").cloned(),
                    "model": v.get("model").cloned(),
                    "cwd": v.get("cwd").cloned(),
                    "tools": v.get("tools").and_then(|t| t.as_array()).map(|a| a.len()).unwrap_or(0),
                }));
            }
        }
        Some("stream_event") => {
            let ev = &v["event"];
            match ev.get("type").and_then(|t| t.as_str()) {
                Some("content_block_delta") => {
                    let delta = &ev["delta"];
                    match delta.get("type").and_then(|t| t.as_str()) {
                        Some("text_delta") => {
                            if let Some(text) = delta.get("text").and_then(|t| t.as_str()) {
                                turn.emit(json!({"type": "delta", "text": text}));
                            }
                        }
                        Some("thinking_delta") => {
                            if let Some(text) = delta.get("thinking").and_then(|t| t.as_str()) {
                                turn.emit(json!({"type": "thinking_delta", "text": text}));
                            }
                        }
                        _ => {}
                    }
                }
                Some("content_block_start") => {
                    let cb = &ev["content_block"];
                    if cb.get("type").and_then(|t| t.as_str()) == Some("tool_use") {
                        turn.emit(json!({
                            "type": "tool_start",
                            "id": cb.get("id").cloned(),
                            "name": cb.get("name").cloned(),
                            "input": cb.get("input").cloned().unwrap_or(json!({})),
                        }));
                    }
                }
                _ => {}
            }
        }
        Some("assistant") => {
            let blocks = blocks_from_content(&v["message"]["content"]);
            if !blocks.is_empty() {
                turn.emit(json!({
                    "type": "assistant_done",
                    "uuid": v.get("uuid").cloned(),
                    "model": v["message"].get("model").cloned(),
                    "blocks": blocks,
                    "usage": v["message"].get("usage").cloned(),
                }));
            }
        }
        Some("user") => {
            if let Some(arr) = v["message"]["content"].as_array() {
                for b in arr {
                    if b.get("type").and_then(|t| t.as_str()) == Some("tool_result") {
                        turn.emit(json!({
                            "type": "tool_end",
                            "tool_use_id": b.get("tool_use_id").cloned(),
                            "is_error": b.get("is_error").and_then(|x| x.as_bool()).unwrap_or(false),
                            "preview": truncate(&tool_result_text(&b["content"]), 4000),
                        }));
                    }
                }
            }
        }
        Some("result") => {
            let is_error = v.get("is_error").and_then(|x| x.as_bool()).unwrap_or(false);
            let status = if is_error { "error" } else { "ok" };
            let cost = v.get("total_cost_usd").and_then(|x| x.as_f64());
            let result = v.get("result").cloned();
            let err = if is_error {
                result.as_ref().and_then(|r| r.as_str()).map(|s| s.to_string())
            } else {
                None
            };
            turn.finish(status, cost, result, err);
        }
        _ => {}
    }
}

async fn kill_tree(pid: u32) {
    if pid == 0 {
        return;
    }
    #[cfg(windows)]
    {
        let _ = Command::new("taskkill")
            .args(["/PID", &pid.to_string(), "/T", "/F"])
            .output()
            .await;
    }
    #[cfg(not(windows))]
    {
        let _ = Command::new("kill")
            .args(["-9", &pid.to_string()])
            .output()
            .await;
    }
}
