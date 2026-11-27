use super::error::ApiError;
use crate::claude::liveness::load_live;
use crate::claude::transcript::mtime_ms;
use crate::claude::{
    find_session, list_sessions, meta_for_path, read_message_image, read_messages,
    read_messages_tail,
};
use crate::state::{AppState, PendingSession};
use axum::extract::{Path, Query, State};
use axum::http::header;
use axum::response::{IntoResponse, Response};
use axum::Json;
use serde::Deserialize;
use serde_json::{json, Value};
use std::sync::Arc;
use uuid::Uuid;

#[derive(Debug, Deserialize)]
pub struct NewSessionRequest {
    pub workspace: String,
    #[serde(default)]
    pub model: Option<String>,
    #[serde(default)]
    pub permission: Option<String>,
}

pub async fn workspaces(State(state): State<Arc<AppState>>) -> Json<Value> {
    Json(json!({
        "workspaces": state.cfg.workspaces.iter().map(|w| json!({
            "name": w.name,
            "path": w.path,
            "permission": w.permission,
        })).collect::<Vec<_>>()
    }))
}

pub async fn list(State(state): State<Arc<AppState>>) -> Result<Json<Value>, ApiError> {
    let st = state.clone();
    let sessions = tokio::task::spawn_blocking(move || {
        list_sessions(
            &st.cfg.projects_dir(),
            &st.cfg.sessions_dir(),
            &st.meta_cache,
        )
    })
    .await?;
    Ok(Json(json!({ "sessions": sessions })))
}

pub async fn detail(
    State(state): State<Arc<AppState>>,
    Path(sid): Path<String>,
) -> Result<Json<Value>, ApiError> {
    let path = find_session(&state.cfg.projects_dir(), &sid)
        .ok_or_else(|| ApiError::not_found("会话不存在"))?;
    let project = path
        .parent()
        .and_then(|p| p.file_name())
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_default();
    let mut meta = meta_for_path(&path, &project, &state.meta_cache)
        .ok_or_else(|| ApiError::not_found("会话元数据读取失败"))?;
    if let Some(live) = load_live(&state.cfg.sessions_dir()).get(&sid) {
        meta.live = Some(live.clone());
    }
    Ok(Json(json!({
        "session": meta,
        "active_turn_id": state.turns.active_turn(&sid),
    })))
}

#[derive(Debug, Deserialize)]
pub struct MessagesQuery {
    #[serde(default)]
    pub limit: Option<usize>,
}

pub async fn messages(
    State(state): State<Arc<AppState>>,
    Path(sid): Path<String>,
    Query(query): Query<MessagesQuery>,
) -> Result<Json<Value>, ApiError> {
    let path = find_session(&state.cfg.projects_dir(), &sid)
        .ok_or_else(|| ApiError::not_found("会话不存在"))?;
    let md = std::fs::metadata(&path)
        .map_err(|_| ApiError::not_found("会话文件读取失败"))?;
    let size = md.len();
    let mtime = mtime_ms(&md);
    let limit = query.limit.unwrap_or(0);
    let base = path.to_string_lossy().to_string();
    let key = if limit > 0 {
        format!("{}#{}", base, limit)
    } else {
        base
    };

    let msgs = if let Some(entry) = state.msg_cache.get(&key) {
        let (cached_mtime, cached_size, cached) = entry.value();
        if *cached_mtime == mtime && *cached_size == size {
            cached.clone()
        } else {
            drop(entry);
            let path_for_read = path.clone();
            let fresh = tokio::task::spawn_blocking(move || {
                if limit > 0 {
                    read_messages_tail(&path_for_read, limit)
                } else {
                    read_messages(&path_for_read)
                }
            })
            .await??;
            state.msg_cache.insert(key, (mtime, size, fresh.clone()));
            fresh
        }
    } else {
        let path_for_read = path.clone();
        let fresh = tokio::task::spawn_blocking(move || {
            if limit > 0 {
                read_messages_tail(&path_for_read, limit)
            } else {
                read_messages(&path_for_read)
            }
        })
        .await??;
        state.msg_cache.insert(key, (mtime, size, fresh.clone()));
        fresh
    };

    Ok(Json(json!({ "session_id": sid, "messages": msgs })))
}

/// 返回消息内第 index 个图片块的原图字节，供 App 懒加载。
pub async fn message_image(
    State(state): State<Arc<AppState>>,
    Path((sid, mid, idx)): Path<(String, String, usize)>,
) -> Result<Response, ApiError> {
    let path = find_session(&state.cfg.projects_dir(), &sid)
        .ok_or_else(|| ApiError::not_found("会话不存在"))?;
    let mid_for_read = mid.clone();
    let found = tokio::task::spawn_blocking(move || {
        read_message_image(&path, &mid_for_read, idx)
    })
    .await??;
    let (media_type, bytes) = found.ok_or_else(|| ApiError::not_found("图片不存在"))?;
    Ok((
        [
            (header::CONTENT_TYPE, media_type),
            (header::CACHE_CONTROL, "private, max-age=86400".to_string()),
        ],
        bytes,
    )
        .into_response())
}

pub async fn create(
    State(state): State<Arc<AppState>>,
    Json(req): Json<NewSessionRequest>,
) -> Result<Json<Value>, ApiError> {
    let (name, path) = {
        let ws = state
            .cfg
            .workspace_named(&req.workspace)
            .ok_or_else(|| ApiError::bad_request("未知工作区"))?;
        (ws.name.clone(), ws.path.clone())
    };
    let id = Uuid::new_v4().to_string();
    state.pending.insert(
        id.clone(),
        PendingSession {
            workspace: name.clone(),
            model: req.model,
            permission: req.permission,
            created_at: chrono::Utc::now().timestamp_millis(),
        },
    );
    Ok(Json(json!({
        "id": id,
        "workspace": name,
        "path": path,
    })))
}
