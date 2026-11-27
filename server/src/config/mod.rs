use anyhow::{bail, Context};
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct Config {
    pub listen: String,
    /// 手机端访问的公网地址，仅用于启动时打印配对信息。
    #[serde(default)]
    pub public_url: Option<String>,
    pub tls_cert: String,
    pub tls_key: String,
    pub data_dir: PathBuf,
    pub claude_exe: String,
    pub claude_config_dir: PathBuf,
    #[serde(default)]
    pub model: Option<String>,
    #[serde(default = "default_permission")]
    pub permission_mode: String,
    #[serde(default)]
    pub allowed_tools: Vec<String>,
    #[serde(default)]
    pub disallowed_tools: Vec<String>,
    #[serde(default = "default_timeout")]
    pub turn_timeout_secs: u64,
    #[serde(default = "default_max_turns")]
    pub max_concurrent_turns: usize,
    #[serde(default)]
    pub max_budget_usd: Option<f64>,
    #[serde(default)]
    pub system_prompt_suffix: Option<String>,
    #[serde(default)]
    pub workspaces: Vec<Workspace>,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct Workspace {
    pub name: String,
    pub path: String,
    #[serde(default = "default_permission")]
    pub permission: String,
}

fn default_permission() -> String {
    "acceptEdits".to_string()
}

fn default_timeout() -> u64 {
    1800
}

fn default_max_turns() -> usize {
    2
}

impl Config {
    pub fn load(path: &Path) -> anyhow::Result<Self> {
        let text = std::fs::read_to_string(path)
            .with_context(|| format!("读取配置失败: {}", path.display()))?;
        let cfg: Config = toml::from_str(&text)
            .with_context(|| format!("解析配置失败: {}", path.display()))?;
        Ok(cfg)
    }

    pub fn projects_dir(&self) -> PathBuf {
        self.claude_config_dir.join("projects")
    }

    pub fn sessions_dir(&self) -> PathBuf {
        self.claude_config_dir.join("sessions")
    }

    pub fn workspace_named(&self, name: &str) -> Option<&Workspace> {
        self.workspaces.iter().find(|w| w.name == name)
    }

    pub fn workspace_for_path(&self, path: &str) -> Option<&Workspace> {
        let p = Path::new(path);
        self.workspaces.iter().find(|w| Path::new(&w.path) == p)
    }
}

pub fn default_config() -> Config {
    let home = std::env::var("USERPROFILE")
        .or_else(|_| std::env::var("HOME"))
        .unwrap_or_default();
    let cwd = std::env::current_dir()
        .map(|p| p.display().to_string())
        .unwrap_or_else(|_| ".".to_string());
    Config {
        listen: "127.0.0.1:7788".to_string(),
        // 对外地址只用于启动时打印配对信息，按实际隧道域名/IP 填写。
        public_url: None,
        tls_cert: "C:\\ccbridge\\certs\\leaf.crt".to_string(),
        tls_key: "C:\\ccbridge\\certs\\leaf.key".to_string(),
        data_dir: PathBuf::from("C:\\ccbridge\\data"),
        claude_exe: "claude".to_string(),
        claude_config_dir: PathBuf::from(home).join(".claude"),
        model: None,
        permission_mode: default_permission(),
        allowed_tools: vec![],
        disallowed_tools: vec!["Bash".to_string()],
        turn_timeout_secs: default_timeout(),
        max_concurrent_turns: default_max_turns(),
        max_budget_usd: Some(0.5),
        system_prompt_suffix: Some(
            "你正在通过手机 App 远程对话：回答尽量简洁并使用 Markdown；涉及删除、覆盖、重置等破坏性操作前先说明。"
                .to_string(),
        ),
        workspaces: vec![Workspace {
            name: "default".to_string(),
            path: cwd,
            permission: default_permission(),
        }],
    }
}

pub fn write_default(path: &Path) -> anyhow::Result<()> {
    if path.exists() {
        bail!("{} 已存在，拒绝覆盖", path.display());
    }
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let text = toml::to_string_pretty(&default_config())?;
    std::fs::write(path, text)?;
    println!("已写入 {}", path.display());
    Ok(())
}

pub fn config_path_from_args() -> PathBuf {
    if let Ok(p) = std::env::var("CCBRIDGE_CONFIG") {
        return PathBuf::from(p);
    }
    let args: Vec<String> = std::env::args().collect();
    if let Some(i) = args.iter().position(|a| a == "--config") {
        if let Some(p) = args.get(i + 1) {
            return PathBuf::from(p);
        }
    }
    PathBuf::from("C:\\ccbridge\\config.toml")
}
