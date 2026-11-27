use crate::auth::DeviceStore;
use crate::claude::transcript::{CachedMeta, Message};
use crate::claude::turn::TurnManager;
use crate::config::Config;
use dashmap::DashMap;

/// 服务进程共享状态。
pub struct AppState {
    pub cfg: Config,
    pub devices: DeviceStore,
    pub meta_cache: DashMap<String, CachedMeta>,
    pub msg_cache: DashMap<String, (i64, u64, Vec<Message>)>,
    pub turns: TurnManager,
    /// 新建会话后、首轮消息前，暂存工作区/模型/权限。
    pub pending: DashMap<String, PendingSession>,
}

#[derive(Debug, Clone)]
pub struct PendingSession {
    pub workspace: String,
    pub model: Option<String>,
    pub permission: Option<String>,
    pub created_at: i64,
}

impl AppState {
    pub fn new(cfg: Config, devices: DeviceStore) -> Self {
        Self {
            cfg,
            devices,
            meta_cache: DashMap::new(),
            msg_cache: DashMap::new(),
            turns: TurnManager::new(),
            pending: DashMap::new(),
        }
    }
}
