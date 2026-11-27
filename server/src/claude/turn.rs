use anyhow::{bail, Result};
use dashmap::DashMap;
use serde::Deserialize;
use serde_json::{json, Value};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use tokio::sync::broadcast;
use tokio_util::sync::CancellationToken;

#[derive(Debug, Clone, Deserialize)]
pub struct TurnRequest {
    #[serde(default)]
    pub text: String,
    #[serde(default)]
    pub images: Vec<ImageInput>,
    #[serde(default)]
    pub model: Option<String>,
    #[serde(default)]
    pub permission: Option<String>,
    #[serde(default)]
    pub workspace: Option<String>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct ImageInput {
    pub media_type: String,
    pub data: String,
}

struct TurnInner {
    seq: u64,
    events: Vec<String>,
    status: String,
    cost_usd: Option<f64>,
    error: Option<String>,
}

pub struct Turn {
    pub id: String,
    pub session_id: String,
    pub started_at: i64,
    inner: Mutex<TurnInner>,
    /// 每个事件一行 NDJSON；新订阅者从订阅时刻开始收。
    pub tx: broadcast::Sender<String>,
    pub cancel: CancellationToken,
    pub pid: AtomicU32,
    done: AtomicBool,
}

impl Turn {
    fn new(session_id: &str) -> Self {
        let (tx, _) = broadcast::channel(8192);
        Self {
            id: format!("t_{}", &uuid::Uuid::new_v4().simple().to_string()[..16]),
            session_id: session_id.to_string(),
            started_at: chrono::Utc::now().timestamp_millis(),
            inner: Mutex::new(TurnInner {
                seq: 0,
                events: Vec::new(),
                status: "running".to_string(),
                cost_usd: None,
                error: None,
            }),
            tx,
            cancel: CancellationToken::new(),
            pid: AtomicU32::new(0),
            done: AtomicBool::new(false),
        }
    }

    /// 分配 seq、写入重放缓冲、广播，返回该行 NDJSON。
    pub fn emit(&self, mut body: Value) -> String {
        let mut inner = self.inner.lock().unwrap();
        inner.seq += 1;
        body["seq"] = json!(inner.seq);
        let line = body.to_string();
        inner.events.push(line.clone());
        let _ = self.tx.send(line.clone());
        line
    }

    /// 幂等结束；重复调用不会重复发送 turn_done。
    pub fn finish(
        &self,
        status: &str,
        cost_usd: Option<f64>,
        result: Option<Value>,
        error: Option<String>,
    ) {
        if self.done.swap(true, Ordering::SeqCst) {
            return;
        }
        self.emit(json!({
            "type": "turn_done",
            "status": status,
            "cost_usd": cost_usd,
            "result": result,
            "error": error,
        }));
        let mut inner = self.inner.lock().unwrap();
        inner.status = status.to_string();
        inner.cost_usd = cost_usd;
        inner.error = error;
    }

    pub fn is_done(&self) -> bool {
        self.done.load(Ordering::SeqCst)
    }

    pub fn status_json(&self) -> Value {
        let inner = self.inner.lock().unwrap();
        json!({
            "turn_id": self.id,
            "session_id": self.session_id,
            "status": inner.status,
            "cost_usd": inner.cost_usd,
            "error": inner.error,
            "events": inner.events.len(),
            "started_at": self.started_at,
        })
    }

    pub fn events_after(&self, after_seq: u64) -> Vec<String> {
        let inner = self.inner.lock().unwrap();
        inner
            .events
            .iter()
            .filter(|line| event_seq(line) > after_seq)
            .cloned()
            .collect()
    }
}

pub struct TurnManager {
    turns: DashMap<String, Arc<Turn>>,
    /// session_id -> turn_id，用于限制同一会话同时只有一个回合。
    active: DashMap<String, String>,
}

impl Default for TurnManager {
    fn default() -> Self {
        Self::new()
    }
}

impl TurnManager {
    pub fn new() -> Self {
        Self {
            turns: DashMap::new(),
            active: DashMap::new(),
        }
    }

    pub fn begin(&self, session_id: &str, max_concurrent: usize) -> Result<Arc<Turn>> {
        if self.active.contains_key(session_id) {
            bail!("该会话已有一个回合在运行");
        }
        if self.active.len() >= max_concurrent.max(1) {
            bail!("并发回合已满（上限 {max_concurrent}）");
        }
        let turn = Arc::new(Turn::new(session_id));
        self.active
            .insert(session_id.to_string(), turn.id.clone());
        self.turns.insert(turn.id.clone(), turn.clone());
        Ok(turn)
    }

    pub fn finish(&self, turn: &Turn) {
        self.active
            .remove_if(&turn.session_id, |_, v| v == &turn.id);
    }

    pub fn get(&self, turn_id: &str) -> Option<Arc<Turn>> {
        self.turns.get(turn_id).map(|t| t.value().clone())
    }

    pub fn active_turn(&self, session_id: &str) -> Option<String> {
        self.active
            .get(session_id)
            .map(|v| v.value().clone())
    }

    pub fn running_count(&self) -> usize {
        self.active.len()
    }
}

pub fn event_seq(line: &str) -> u64 {
    serde_json::from_str::<Value>(line)
        .ok()
        .and_then(|v| v.get("seq").and_then(|s| s.as_u64()))
        .unwrap_or(0)
}
