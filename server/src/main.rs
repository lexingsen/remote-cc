mod api;
mod auth;
mod claude;
mod config;
mod state;

use anyhow::{bail, Context, Result};
use auth::DeviceStore;
use axum_server::tls_rustls::RustlsConfig;
use config::Config;
use state::AppState;
use std::net::SocketAddr;
use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

#[tokio::main]
async fn main() -> Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| "ccbridge=info,tower_http=info".into()),
        )
        .init();

    let command = std::env::args()
        .skip(1)
        .find(|a| !a.starts_with('-'))
        .unwrap_or_else(|| "serve".to_string());
    let cfg_path = config::config_path_from_args();

    match command.as_str() {
        "init" => {
            config::write_default(&cfg_path)?;
            return Ok(());
        }
        "doctor" => return doctor(&cfg_path).await,
        "serve" => {}
        other => bail!("未知命令 {other}；用法: ccbridge [init|serve|doctor] [--config <path>]"),
    }

    serve(&cfg_path).await
}

async fn serve(cfg_path: &Path) -> Result<()> {
    let cfg = Config::load(cfg_path)
        .with_context(|| format!("请先运行 ccbridge init 生成 {}", cfg_path.display()))?;
    let devices = DeviceStore::load(&cfg.data_dir).context("初始化设备存储失败")?;
    let state = Arc::new(AppState::new(cfg, devices));

    let session_count = claude::list_sessions(
        &state.cfg.projects_dir(),
        &state.cfg.sessions_dir(),
        &state.meta_cache,
    )
    .len();
    tracing::info!(sessions = session_count, "已加载会话索引");

    // 清理 24 小时仍未发出首轮消息的待建会话。
    {
        let st = state.clone();
        tokio::spawn(async move {
            let mut tick = tokio::time::interval(Duration::from_secs(3600));
            loop {
                tick.tick().await;
                let cutoff = chrono::Utc::now().timestamp_millis() - 24 * 3600 * 1000;
                st.pending.retain(|_, p| p.created_at > cutoff);
            }
        });
    }

    let addr: SocketAddr = state
        .cfg
        .listen
        .parse()
        .with_context(|| format!("listen 地址无效: {}", state.cfg.listen))?;
    let tls = RustlsConfig::from_pem_file(&state.cfg.tls_cert, &state.cfg.tls_key)
        .await
        .with_context(|| {
            format!(
                "加载 TLS 证书失败: {}, {}",
                state.cfg.tls_cert, state.cfg.tls_key
            )
        })?;

    if let Some(code) = state.devices.pairing_code().await {
        println!();
        println!("手机 App 配对");
        println!(
            "  地址: {}",
            state
                .cfg
                .public_url
                .as_deref()
                .unwrap_or("(config.public_url 未设置)")
        );
        println!("  配对码: {code}");
        println!("  配对码在首次配对成功或服务重启后失效。");
        println!();
    }

    println!("CCBridge 正在监听 https://{addr}");
    let app = api::router(state.clone());
    axum_server::bind_rustls(addr, tls)
        .serve(app.into_make_service())
        .await
        .context("HTTPS 服务异常退出")?;
    Ok(())
}

async fn doctor(cfg_path: &Path) -> Result<()> {
    println!("检查配置文件: {}", cfg_path.display());
    let cfg = match Config::load(cfg_path) {
        Ok(cfg) => cfg,
        Err(e) => {
            println!("[FAIL] 配置不可用: {e:#}");
            println!("       可运行 ccbridge init 生成默认配置。");
            bail!("doctor 未通过");
        }
    };

    let mut failed = 0;
    macro_rules! check {
        ($cond:expr, $($arg:tt)*) => {{
            if $cond {
                println!("[ OK ] {}", format!($($arg)*));
            } else {
                println!("[FAIL] {}", format!($($arg)*));
                failed += 1;
            }
        }};
    }

    check!(
        std::path::Path::new(&cfg.claude_exe).is_file(),
        "claude 可执行文件: {}",
        cfg.claude_exe
    );
    check!(
        cfg.claude_config_dir.is_dir(),
        "CLAUDE_CONFIG_DIR: {}",
        cfg.claude_config_dir.display()
    );
    check!(
        cfg.projects_dir().is_dir(),
        "会话目录: {}",
        cfg.projects_dir().display()
    );
    check!(
        std::path::Path::new(&cfg.tls_cert).is_file(),
        "TLS 证书: {}",
        cfg.tls_cert
    );
    check!(
        std::path::Path::new(&cfg.tls_key).is_file(),
        "TLS 私钥: {}",
        cfg.tls_key
    );

    let data_ok = std::fs::create_dir_all(&cfg.data_dir).is_ok()
        && std::fs::write(cfg.data_dir.join(".doctor"), b"ok").is_ok();
    check!(data_ok, "数据目录可写: {}", cfg.data_dir.display());
    let _ = std::fs::remove_file(cfg.data_dir.join(".doctor"));

    check!(!cfg.workspaces.is_empty(), "工作区数量: {}", cfg.workspaces.len());
    for ws in &cfg.workspaces {
        check!(
            std::path::Path::new(&ws.path).is_dir(),
            "工作区 {}: {}",
            ws.name,
            ws.path
        );
    }

    if std::path::Path::new(&cfg.claude_exe).is_file() {
        let version = tokio::process::Command::new(&cfg.claude_exe)
            .arg("--version")
            .env("CLAUDE_CONFIG_DIR", &cfg.claude_config_dir)
            .output()
            .await;
        match version {
            Ok(out) if out.status.success() => {
                let text = String::from_utf8_lossy(&out.stdout).trim().to_string();
                check!(true, "claude --version: {text}");
            }
            Ok(out) => {
                let text = String::from_utf8_lossy(&out.stderr).trim().to_string();
                check!(false, "claude --version 退出码非零: {text}");
            }
            Err(e) => check!(false, "无法执行 claude: {e:#}"),
        }
    }

    let cache = dashmap::DashMap::new();
    let sessions = claude::list_sessions(&cfg.projects_dir(), &cfg.sessions_dir(), &cache);
    println!("[INFO] 已发现会话: {}", sessions.len());
    println!("[INFO] 监听地址: {}", cfg.listen);
    println!(
        "[INFO] 公网地址: {}",
        cfg.public_url.as_deref().unwrap_or("(未设置)")
    );

    if failed > 0 {
        bail!("doctor 发现 {failed} 个问题");
    }
    println!("doctor 通过。");
    Ok(())
}
