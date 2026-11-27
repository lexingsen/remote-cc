use crate::claude::list_sessions;
use crate::state::AppState;
use axum::extract::State;
use axum::Json;
use serde_json::{json, Value};
use std::sync::Arc;

pub async fn health(State(state): State<Arc<AppState>>) -> Json<Value> {
    let sessions = list_sessions(
        &state.cfg.projects_dir(),
        &state.cfg.sessions_dir(),
        &state.meta_cache,
    );
    Json(json!({
        "ok": true,
        "version": env!("CARGO_PKG_VERSION"),
        "sessions": sessions.len(),
        "running_turns": state.turns.running_count(),
        "devices": state.devices.device_count().await,
        "workspaces": state.cfg.workspaces.len(),
    }))
}
