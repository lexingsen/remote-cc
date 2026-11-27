use super::liveness::{load_live, LiveInfo};
use anyhow::Context;
use dashmap::DashMap;
use serde::Serialize;
use serde_json::{json, Value};
use std::fs::{self, File};
use std::io::{BufRead, BufReader, Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

#[derive(Debug, Clone, Serialize)]
pub struct SessionMeta {
    pub id: String,
    pub project: String,
    pub cwd: Option<String>,
    pub title: Option<String>,
    pub preview: Option<String>,
    pub model: Option<String>,
    pub updated_at: i64,
    pub created_at: i64,
    pub size: u64,
    pub path: String,
    pub live: Option<LiveInfo>,
}

#[derive(Debug, Clone, Serialize)]
pub struct Message {
    pub uuid: String,
    pub role: String,
    pub ts: Option<String>,
    pub model: Option<String>,
    pub blocks: Vec<Block>,
    pub usage: Option<Value>,
    pub sidechain: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Block {
    Text {
        text: String,
    },
    Thinking {
        thinking: String,
    },
    ToolUse {
        id: String,
        name: String,
        input: Value,
    },
    ToolResult {
        tool_use_id: String,
        content: String,
        is_error: bool,
    },
    Image {
        media_type: String,
        index: usize,
        data: Option<String>,
    },
}

#[derive(Debug, Clone)]
pub struct CachedMeta {
    pub mtime: i64,
    pub size: u64,
    pub meta: SessionMeta,
}

#[derive(Default)]
struct MetaAcc {
    preview: Option<String>,
    title: Option<String>,
    cwd: Option<String>,
    model: Option<String>,
    created_at: Option<i64>,
}

pub fn mtime_ms(md: &fs::Metadata) -> i64 {
    md.modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn read_region(path: &Path, offset: u64, len: usize) -> std::io::Result<Vec<u8>> {
    let mut f = File::open(path)?;
    f.seek(SeekFrom::Start(offset))?;
    let mut buf = vec![0u8; len];
    let n = f.read(&mut buf)?;
    buf.truncate(n);
    Ok(buf)
}

fn ts_ms(v: &Value) -> Option<i64> {
    v.as_str()
        .and_then(|s| chrono::DateTime::parse_from_rfc3339(s).ok())
        .map(|d| d.timestamp_millis())
}

fn content_text(content: &Value) -> Option<String> {
    match content {
        Value::String(s) => Some(s.clone()),
        Value::Array(a) => a.iter().find_map(|b| {
            if b["type"].as_str() == Some("text") {
                b["text"].as_str().map(|s| s.to_string())
            } else {
                None
            }
        }),
        _ => None,
    }
}

fn parse_meta_lines(bytes: &[u8], skip_first: bool, acc: &mut MetaAcc) {
    let text = String::from_utf8_lossy(bytes);
    let mut it = text.split('\n');
    if skip_first {
        it.next();
    }
    for line in it {
        let line = line.trim();
        if line.len() < 8 || line.len() > 4 * 1024 * 1024 || !line.starts_with('{') {
            continue;
        }
        let v: Value = match serde_json::from_str(line) {
            Ok(v) => v,
            Err(_) => continue,
        };
        match v["type"].as_str() {
            Some("user") => {
                if acc.created_at.is_none() {
                    acc.created_at = ts_ms(&v["timestamp"]);
                }
                if acc.cwd.is_none() {
                    if let Some(c) = v["cwd"].as_str() {
                        acc.cwd = Some(c.to_string());
                    }
                }
                if acc.preview.is_none() {
                    if let Some(t) = content_text(&v["message"]["content"]) {
                        let t = t.trim();
                        if !t.is_empty() {
                            acc.preview = Some(truncate(&t.replace('\r', " ").replace('\n', " "), 160));
                        }
                    }
                }
            }
            Some("assistant") => {
                if let Some(m) = v["message"]["model"].as_str() {
                    acc.model = Some(m.to_string());
                }
            }
            Some("ai-title") => {
                if let Some(t) = v["aiTitle"].as_str() {
                    if !t.trim().is_empty() {
                        acc.title = Some(t.trim().to_string());
                    }
                }
            }
            _ => {}
        }
    }
}

fn parse_meta(path: &Path, project: &str, size: u64, mtime: i64) -> Option<SessionMeta> {
    let head_len = size.min(256 * 1024) as usize;
    let head = read_region(path, 0, head_len).ok()?;
    let mut acc = MetaAcc::default();
    parse_meta_lines(&head, false, &mut acc);

    let tail_start = size.saturating_sub(512 * 1024);
    if tail_start > head_len as u64 {
        if let Ok(tail) = read_region(path, tail_start, (size - tail_start) as usize) {
            parse_meta_lines(&tail, true, &mut acc);
        }
    }

    let id = path.file_stem()?.to_string_lossy().to_string();
    let created_at = acc.created_at.unwrap_or(mtime);
    let title = acc
        .title
        .clone()
        .or_else(|| acc.preview.as_ref().map(|p| truncate(p, 40)));

    Some(SessionMeta {
        id,
        project: project.to_string(),
        cwd: acc.cwd,
        title,
        preview: acc.preview,
        model: acc.model,
        updated_at: mtime,
        created_at,
        size,
        path: path.to_string_lossy().to_string(),
        live: None,
    })
}

pub fn meta_for_path(
    path: &Path,
    project: &str,
    cache: &DashMap<String, CachedMeta>,
) -> Option<SessionMeta> {
    let md = fs::metadata(path).ok()?;
    let size = md.len();
    let mtime = mtime_ms(&md);
    let key = path.to_string_lossy().to_string();
    if let Some(c) = cache.get(&key) {
        if c.mtime == mtime && c.size == size {
            return Some(c.meta.clone());
        }
    }
    let meta = parse_meta(path, project, size, mtime)?;
    cache.insert(
        key,
        CachedMeta {
            mtime,
            size,
            meta: meta.clone(),
        },
    );
    Some(meta)
}

pub fn list_sessions(
    projects_dir: &Path,
    sessions_dir: &Path,
    cache: &DashMap<String, CachedMeta>,
) -> Vec<SessionMeta> {
    let live = load_live(sessions_dir);
    let mut out = Vec::new();
    let Ok(dirs) = fs::read_dir(projects_dir) else {
        return out;
    };
    for d in dirs.flatten() {
        if !d.file_type().map(|t| t.is_dir()).unwrap_or(false) {
            continue;
        }
        let project = d.file_name().to_string_lossy().to_string();
        let Ok(files) = fs::read_dir(d.path()) else {
            continue;
        };
        for f in files.flatten() {
            let p = f.path();
            if p.extension().and_then(|e| e.to_str()) != Some("jsonl") {
                continue;
            }
            if let Some(mut m) = meta_for_path(&p, &project, cache) {
                if let Some(l) = live.get(&m.id) {
                    m.live = Some(l.clone());
                }
                out.push(m);
            }
        }
    }
    out.sort_by(|a, b| b.updated_at.cmp(&a.updated_at));
    out
}

pub fn find_session(projects_dir: &Path, sid: &str) -> Option<PathBuf> {
    let target = format!("{sid}.jsonl");
    let rd = fs::read_dir(projects_dir).ok()?;
    for d in rd.flatten() {
        let dir = d.path();
        if !dir.is_dir() {
            continue;
        }
        let p = dir.join(&target);
        if p.is_file() {
            return Some(p);
        }
    }
    None
}

fn parse_message_line(line: &str) -> Option<Message> {
    if line.len() < 10 || line.len() > 8 * 1024 * 1024 {
        return None;
    }
    if !line.contains("\"type\":\"user\"") && !line.contains("\"type\":\"assistant\"") {
        return None;
    }
    if line.contains("\"type\":\"api-request") {
        return None;
    }
    let v: Value = serde_json::from_str(line).ok()?;
    if v["isSidechain"].as_bool().unwrap_or(false) {
        return None;
    }
    message_from_value(&v)
}

pub fn read_messages(path: &Path) -> anyhow::Result<Vec<Message>> {
    let file = File::open(path).with_context(|| format!("打开会话失败: {}", path.display()))?;
    let reader = BufReader::new(file);
    let mut out = Vec::new();
    for line in reader.lines() {
        let line = match line {
            Ok(l) => l,
            Err(_) => continue,
        };
        if let Some(m) = parse_message_line(&line) {
            out.push(m);
        }
    }
    Ok(out)
}

/// 只读取文件尾部并解析最后 `limit` 条消息，避免大会话全量解析。
pub fn read_messages_tail(path: &Path, limit: usize) -> anyhow::Result<Vec<Message>> {
    const TAIL_BYTES: u64 = 8 * 1024 * 1024;
    let file = File::open(path).with_context(|| format!("打开会话失败: {}", path.display()))?;
    let size = file.metadata()?.len();
    let start = size.saturating_sub(TAIL_BYTES);
    let mut reader = BufReader::new(file);
    if start > 0 {
        reader.seek(SeekFrom::Start(start))?;
    }
    let mut buf = Vec::new();
    reader.read_to_end(&mut buf)?;
    let text = String::from_utf8_lossy(&buf);
    let mut lines = text.split('\n');
    if start > 0 {
        // 首个不完整行直接丢弃
        lines.next();
    }
    let mut out: Vec<Message> = Vec::new();
    for line in lines {
        if let Some(m) = parse_message_line(line) {
            out.push(m);
        }
    }
    if out.len() < limit && start > 0 {
        // 尾部条数不够时回退到全量读取
        return read_messages(path);
    }
    if out.len() > limit {
        out = out.split_off(out.len() - limit);
    }
    Ok(out)
}

fn message_from_value(v: &Value) -> Option<Message> {
    let ty = v["type"].as_str()?;
    if ty != "user" && ty != "assistant" {
        return None;
    }
    let msg = &v["message"];
    let blocks = blocks_from_content(&msg["content"]);
    if blocks.is_empty() {
        return None;
    }
    Some(Message {
        uuid: v["uuid"].as_str().unwrap_or("").to_string(),
        role: ty.to_string(),
        ts: v["timestamp"].as_str().map(|s| s.to_string()),
        model: msg["model"].as_str().map(|s| s.to_string()),
        blocks,
        usage: msg.get("usage").cloned(),
        sidechain: v["isSidechain"].as_bool().unwrap_or(false),
    })
}

pub fn blocks_from_content(content: &Value) -> Vec<Block> {
    match content {
        Value::String(s) => vec![Block::Text { text: s.clone() }],
        Value::Array(a) => {
            let mut out = Vec::new();
            let mut img = 0usize;
            for v in a {
                match v["type"].as_str() {
                    Some("image") => {
                        out.push(image_block(v, img));
                        img += 1;
                    }
                    Some("tool_result") => {
                        if let Some(b) = block_from_value(v) {
                            out.push(b);
                        }
                        if let Some(inner) = v["content"].as_array() {
                            for b in inner {
                                if b["type"].as_str() == Some("image") {
                                    out.push(image_block(b, img));
                                    img += 1;
                                }
                            }
                        }
                    }
                    _ => {
                        if let Some(b) = block_from_value(v) {
                            out.push(b);
                        }
                    }
                }
            }
            out
        }
        _ => Vec::new(),
    }
}

fn block_from_value(v: &Value) -> Option<Block> {
    match v["type"].as_str()? {
        "text" => Some(Block::Text {
            text: v["text"].as_str().unwrap_or("").to_string(),
        }),
        "thinking" => Some(Block::Thinking {
            thinking: v["thinking"]
                .as_str()
                .or_else(|| v["text"].as_str())
                .unwrap_or("")
                .to_string(),
        }),
        "tool_use" => Some(Block::ToolUse {
            id: v["id"].as_str().unwrap_or("").to_string(),
            name: v["name"].as_str().unwrap_or("tool").to_string(),
            input: v.get("input").cloned().unwrap_or(json!({})),
        }),
        "tool_result" => Some(Block::ToolResult {
            tool_use_id: v["tool_use_id"].as_str().unwrap_or("").to_string(),
            content: truncate(&tool_result_text(&v["content"]), 8000),
            is_error: v["is_error"].as_bool().unwrap_or(false),
        }),
        _ => None,
    }
}

fn image_block(v: &Value, index: usize) -> Block {
    Block::Image {
        media_type: v["source"]["media_type"]
            .as_str()
            .unwrap_or("image/png")
            .to_string(),
        index,
        data: None,
    }
}

/// 按消息内“图片出现顺序”取第 index 个图片（含 tool_result 内嵌图片）。
fn nth_image<'a>(content: &'a Value, index: usize) -> Option<&'a Value> {
    let arr = content.as_array()?;
    let mut img = 0usize;
    for v in arr {
        if v["type"].as_str() == Some("image") {
            if img == index {
                return Some(v);
            }
            img += 1;
        } else if v["type"].as_str() == Some("tool_result") {
            if let Some(inner) = v["content"].as_array() {
                for b in inner {
                    if b["type"].as_str() == Some("image") {
                        if img == index {
                            return Some(b);
                        }
                        img += 1;
                    }
                }
            }
        }
    }
    None
}

/// 按消息 uuid 取出第 `index` 个图片块的原始字节。
pub fn read_message_image(
    path: &Path,
    uuid: &str,
    index: usize,
) -> anyhow::Result<Option<(String, Vec<u8>)>> {
    use base64::engine::general_purpose::STANDARD;
    use base64::Engine as _;

    let file = File::open(path).with_context(|| format!("打开会话失败: {}", path.display()))?;
    let reader = BufReader::new(file);
    for line in reader.lines() {
        let line = match line {
            Ok(l) => l,
            Err(_) => continue,
        };
        if !line.contains(uuid) {
            continue;
        }
        let v: Value = match serde_json::from_str(&line) {
            Ok(v) => v,
            Err(_) => continue,
        };
        if v["uuid"].as_str() != Some(uuid) {
            continue;
        }
        let content = &v["message"]["content"];
        let b = match nth_image(content, index) {
            Some(b) => b,
            None => return Ok(None),
        };
        let media_type = b["source"]["media_type"]
            .as_str()
            .unwrap_or("image/png")
            .to_string();
        let data = b["source"]["data"].as_str().unwrap_or("");
        let bytes = STANDARD.decode(data).unwrap_or_default();
        return Ok(Some((media_type, bytes)));
    }
    Ok(None)
}

pub fn tool_result_text(content: &Value) -> String {
    match content {
        Value::String(s) => s.clone(),
        Value::Array(a) => a
            .iter()
            .filter_map(|b| match b["type"].as_str() {
                Some("text") => b["text"].as_str().map(|s| s.to_string()),
                Some("image") => Some("[image]".to_string()),
                _ => None,
            })
            .collect::<Vec<_>>()
            .join("\n"),
        _ => String::new(),
    }
}

pub fn truncate(s: &str, max_chars: usize) -> String {
    if s.chars().count() <= max_chars {
        return s.to_string();
    }
    let mut out: String = s.chars().take(max_chars).collect();
    out.push_str("…");
    out
}
