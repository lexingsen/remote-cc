use super::error::ApiError;
use crate::state::AppState;
use axum::extract::State;
use axum::Json;
use serde::Deserialize;
use serde_json::{json, Value};
use std::sync::Arc;

#[derive(Debug, Deserialize)]
pub struct PairRequest {
    pub code: String,
    #[serde(default)]
    pub device_name: Option<String>,
}

pub async fn pair(
    State(state): State<Arc<AppState>>,
    Json(req): Json<PairRequest>,
) -> Result<Json<Value>, ApiError> {
    let name = req
        .device_name
        .unwrap_or_else(|| "harmony-device".to_string());
    match state.devices.pair(&req.code, &name).await? {
        Some((device_id, token)) => Ok(Json(json!({
            "device_id": device_id,
            "token": token,
            "name": name,
        }))),
        None => Err(ApiError::unauthorized("配对码无效或已过期")),
    }
}
