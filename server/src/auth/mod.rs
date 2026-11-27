use anyhow::{Context, Result};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _};
use rand::Rng;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::path::{Path, PathBuf};
use tokio::sync::RwLock;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Device {
    pub id: String,
    pub name: String,
    pub token_hash: String,
    pub created_at: i64,
}

pub struct DeviceStore {
    path: PathBuf,
    devices: RwLock<Vec<Device>>,
    pairing_code: RwLock<Option<String>>,
}

impl DeviceStore {
    pub fn load(data_dir: &Path) -> Result<Self> {
        std::fs::create_dir_all(data_dir)?;
        let path = data_dir.join("devices.json");
        let devices = if path.exists() {
            let text = std::fs::read_to_string(&path)?;
            serde_json::from_str::<Vec<Device>>(&text).unwrap_or_default()
        } else {
            Vec::new()
        };
        Ok(Self {
            path,
            devices: RwLock::new(devices),
            pairing_code: RwLock::new(Some(new_code())),
        })
    }

    pub async fn pairing_code(&self) -> Option<String> {
        self.pairing_code.read().await.clone()
    }

    pub async fn device_count(&self) -> usize {
        self.devices.read().await.len()
    }

    pub async fn pair(&self, code: &str, name: &str) -> Result<Option<(String, String)>> {
        let mut pc = self.pairing_code.write().await;
        if pc.as_deref() != Some(code) {
            return Ok(None);
        }
        let token = new_token();
        let id = uuid::Uuid::new_v4().to_string();
        let mut devs = self.devices.write().await;
        devs.push(Device {
            id: id.clone(),
            name: name.to_string(),
            token_hash: hash_token(&token),
            created_at: chrono::Utc::now().timestamp_millis(),
        });
        self.persist(devs.as_slice()).context("写入 devices.json 失败")?;
        *pc = None;
        Ok(Some((id, token)))
    }

    pub async fn verify(&self, token: &str) -> bool {
        let h = hash_token(token);
        self.devices.read().await.iter().any(|d| d.token_hash == h)
    }

    fn persist(&self, devices: &[Device]) -> Result<()> {
        let json = serde_json::to_vec_pretty(devices)?;
        std::fs::write(&self.path, json)?;
        Ok(())
    }
}

fn hash_token(token: &str) -> String {
    use base64::engine::general_purpose::STANDARD;
    STANDARD.encode(Sha256::digest(token.as_bytes()))
}

fn new_token() -> String {
    let mut buf = [0u8; 32];
    rand::rng().fill_bytes(&mut buf);
    URL_SAFE_NO_PAD.encode(buf)
}

fn new_code() -> String {
    format!("{:06}", rand::rng().next_u32() % 1_000_000)
}
