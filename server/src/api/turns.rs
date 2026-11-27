use super::error::ApiError;
use crate::claude::runner::run_turn;
use crate::claude::turn::{event_seq, TurnRequest};
use crate::claude::{find_session, meta_for_path};
use crate::state::AppState;
use axum::body::Body;
use axum::extract::{Path, Query, State};
use axum::http::{header, StatusCode};
use axum::response::Response;
use axum::Json;
use bytes::Bytes;
use serde::Deserialize;
use serde_json::{json, Value};
use std::sync::Arc;
use tokio::sync::broadcast;

#[derive(Debug, Deserialize)]
pub struct EventsQuery {
    #[serde(default)]
    pub since: u64,
}

pub async fn create(
    State(state): State<Arc<AppState>>,
    Path(sid): Path<String>,
    Json(req): Json<TurnRequest>,
) -> Result<Response, ApiError> {
    if req.text.trim().is_empty() && req.images.is_empty() {
        return Err(ApiError::bad_request("消息内容和图片不能都为空"));
    }

    let existing = find_session(&state.cfg.projects_dir(), &sid);
    let (cwd, is_new, model, permission) = match existing {
        Some(path) => {
            let project = path
                .parent()
                .and_then(|p| p.file_name())
                .map(|s| s.to_string_lossy().to_string())
                .unwrap_or_default();
            let meta = meta_for_path(&path, &project, &state.meta_cache)
                .ok_or_else(|| ApiError::not_found("会话不存在"))?;
            let cwd = meta
                .cwd
                .ok_or_else(|| ApiError::bad_request("会话缺少工作目录，无法继续"))?;
            let permission = req
                .permission
                .clone()
                .or_else(|| {
                    state
                        .cfg
                        .workspace_for_path(&cwd)
                        .map(|w| w.permission.clone())
                })
                .unwrap_or_else(|| state.cfg.permission_mode.clone());
            let model = req.model.clone().or_else(|| state.cfg.model.clone());
            (cwd, false, model, permission)
        }
        None => {
            let pending = state
                .pending
                .remove(&sid)
                .map(|(_, v)| v)
                .ok_or_else(|| ApiError::not_found("会话不存在，请先调用 POST /v1/sessions"))?;
            if let Some(w) = req.workspace.as_deref() {
                if w != pending.workspace {
                    return Err(ApiError::bad_request("工作区与创建会话时不一致"));
                }
            }
            let ws = state
                .cfg
                .workspace_named(&pending.workspace)
                .ok_or_else(|| ApiError::bad_request("工作区已从配置中移除"))?;
            let cwd = ws.path.clone();
            let permission = req
                .permission
                .clone()
                .or(pending.permission.clone())
                .unwrap_or_else(|| ws.permission.clone());
            let model = req
                .model
                .clone()
                .or(pending.model)
                .or_else(|| state.cfg.model.clone());
            (cwd, true, model, permission)
        }
    };

    let turn = state
        .turns
        .begin(&sid, state.cfg.max_concurrent_turns)
        .map_err(|e| ApiError::bad_request(e.to_string()))?;
    let rx = turn.tx.subscribe();
    let turn_id = turn.id.clone();

    let st = state.clone();
    let t = turn.clone();
    tokio::spawn(async move {
        run_turn(st, t, req, cwd, is_new, model, permission).await;
    });

    let stream = async_stream::stream! {
        let mut rx = rx;
        loop {
            match rx.recv().await {
                Ok(line) => {
                    let done = line.contains("\"type\":\"turn_done\"");
                    yield Ok::<Bytes, std::io::Error>(Bytes::from(format!("{line}\n")));
                    if done {
                        break;
                    }
                }
                Err(broadcast::error::RecvError::Lagged(_)) => continue,
                Err(broadcast::error::RecvError::Closed) => break,
            }
        }
    };

    Ok(Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, "application/x-ndjson; charset=utf-8")
        .header(header::CACHE_CONTROL, "no-store")
        .header("X-Turn-Id", turn_id)
        .body(Body::from_stream(stream))
        .map_err(|e| ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?)
}

pub async fn status(
    State(state): State<Arc<AppState>>,
    Path(tid): Path<String>,
) -> Result<Json<Value>, ApiError> {
    let turn = state
        .turns
        .get(&tid)
        .ok_or_else(|| ApiError::not_found("回合不存在"))?;
    Ok(Json(turn.status_json()))
}

pub async fn cancel(
    State(state): State<Arc<AppState>>,
    Path(tid): Path<String>,
) -> Result<Json<Value>, ApiError> {
    let turn = state
        .turns
        .get(&tid)
        .ok_or_else(|| ApiError::not_found("回合不存在"))?;
    turn.cancel.cancel();
    Ok(Json(json!({ "ok": true, "turn_id": tid })))
}

pub async fn events(
    State(state): State<Arc<AppState>>,
    Path(tid): Path<String>,
    Query(q): Query<EventsQuery>,
) -> Result<Response, ApiError> {
    let turn = state
        .turns
        .get(&tid)
        .ok_or_else(|| ApiError::not_found("回合不存在"))?;
    let rx = turn.tx.subscribe();
    let existing = turn.events_after(q.since);
    let mut last = q.since;
    for line in &existing {
        last = last.max(event_seq(line));
    }
    let done = turn.is_done();

    let stream = async_stream::stream! {
        for line in existing {
            yield Ok::<Bytes, std::io::Error>(Bytes::from(format!("{line}\n")));
        }
        if done {
            return;
        }
        let mut rx = rx;
        loop {
            match rx.recv().await {
                Ok(line) => {
                    let seq = event_seq(&line);
                    if seq <= last {
                        continue;
                    }
                    last = seq;
                    let is_done = line.contains("\"type\":\"turn_done\"");
                    yield Ok::<Bytes, std::io::Error>(Bytes::from(format!("{line}\n")));
                    if is_done {
                        break;
                    }
                }
                Err(broadcast::error::RecvError::Lagged(_)) => continue,
                Err(broadcast::error::RecvError::Closed) => break,
            }
        }
    };

    Ok(Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, "application/x-ndjson; charset=utf-8")
        .header(header::CACHE_CONTROL, "no-store")
        .header("X-Turn-Id", turn.id.clone())
        .body(Body::from_stream(stream))
        .map_err(|e| ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?)
}
