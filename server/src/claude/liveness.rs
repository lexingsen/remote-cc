use serde::Serialize;
use serde_json::Value;
use std::collections::HashMap;
use std::fs;
use std::path::Path;

/// 来自 `$CLAUDE_CONFIG_DIR/sessions/<pid>.json` 的活跃会话信息。
#[derive(Debug, Clone, Serialize)]
pub struct LiveInfo {
    pub pid: u32,
    pub status: String,
    pub kind: String,
    pub name: Option<String>,
}

/// 读取活跃会话注册表，返回 sessionId -> LiveInfo。
pub fn load_live(dir: &Path) -> HashMap<String, LiveInfo> {
    let mut out = HashMap::new();
    let Ok(rd) = fs::read_dir(dir) else {
        return out;
    };
    for f in rd.flatten() {
        let p = f.path();
        if p.extension().and_then(|e| e.to_str()) != Some("json") {
            continue;
        }
        let Ok(text) = fs::read_to_string(&p) else {
            continue;
        };
        let Ok(v) = serde_json::from_str::<Value>(&text) else {
            continue;
        };
        let Some(sid) = v["sessionId"].as_str() else {
            continue;
        };
        out.insert(
            sid.to_string(),
            LiveInfo {
                pid: v["pid"].as_u64().unwrap_or(0) as u32,
                status: v["status"].as_str().unwrap_or("unknown").to_string(),
                kind: v["kind"].as_str().unwrap_or("").to_string(),
                name: v["name"].as_str().map(|s| s.to_string()),
            },
        );
    }
    out
}
