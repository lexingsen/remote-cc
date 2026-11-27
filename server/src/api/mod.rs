pub mod auth_mw;
pub mod error;
pub mod health;
pub mod pair;
pub mod sessions;
pub mod turns;

use crate::state::AppState;
use axum::extract::DefaultBodyLimit;
use axum::middleware;
use axum::routing::{get, post};
use axum::Router;
use std::sync::Arc;

/// 组装全部 HTTP 路由。除健康检查与配对外的接口都需要 Bearer token。
pub fn router(state: Arc<AppState>) -> Router {
    let public = Router::new()
        .route("/v1/health", get(health::health))
        .route("/v1/pair", post(pair::pair));

    let protected = Router::new()
        .route("/v1/workspaces", get(sessions::workspaces))
        .route("/v1/sessions", get(sessions::list).post(sessions::create))
        .route("/v1/sessions/{sid}", get(sessions::detail))
        .route("/v1/sessions/{sid}/messages", get(sessions::messages))
        .route(
            "/v1/sessions/{sid}/messages/{mid}/images/{idx}",
            get(sessions::message_image),
        )
        .route("/v1/sessions/{sid}/turns", post(turns::create))
        .route("/v1/turns/{tid}", get(turns::status))
        .route("/v1/turns/{tid}/cancel", post(turns::cancel))
        .route("/v1/turns/{tid}/events", get(turns::events))
        .layer(middleware::from_fn_with_state(
            state.clone(),
            auth_mw::require_auth,
        ));

    public
        .merge(protected)
        .layer(DefaultBodyLimit::max(24 * 1024 * 1024))
        .layer(tower_http::trace::TraceLayer::new_for_http())
        .with_state(state)
}
