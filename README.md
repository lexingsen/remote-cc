# RemoteCC

用纯血鸿蒙（HarmonyOS NEXT）App 远程访问本机的 Claude Code：浏览/搜索历史会话、继续对话、创建新对话，支持文字、语音、图片输入，消息按 Markdown 渲染。

本机运行 Rust 服务 `ccbridge`（封装 Claude Code CLI），通过反向隧道暴露到公网；App 与服务器之间使用 TLS + Bearer token 鉴权。

## 架构

```
HarmonyOS App ──HTTPS(8443)──▶ 公网服务器 (rathole server)
                                    ▲ 反向隧道 (noise)
                                    │
                              本机 rathole client
                                    │
                         127.0.0.1:7788  ccbridge
                                    │
                          claude CLI（每轮一个子进程）
```

## 目录

```
app/        HarmonyOS App（ArkTS / Stage 模型）
server/     Rust 服务 ccbridge（axum + rustls）
scripts/    本机启动脚本（服务 + 隧道）
DESIGN.md   完整设计方案与部署细节
```

## 快速开始

### 服务端

```bash
cd server
cargo build --release
./target/release/ccbridge init     # 生成 C:\ccbridge\config.toml（默认配置）
./target/release/ccbridge doctor   # 检查 claude 路径、证书、数据目录等
./target/release/ccbridge serve    # 启动，终端打印配对码
```

- 证书：需要一张自签 CA 与 leaf 证书（`leaf.crt`/`leaf.key`），leaf 的 SAN 必须包含 App 访问服务器时使用的 IP/域名。
- 客户端 App 内置该 CA（`app/entry/src/main/resources/resfile/appCaCert`）用于固定校验。
- 隧道：`rathole` 客户端配置默认位于 `C:\ccbridge\rathole\client.toml`。

### App

用 DevEco Studio 打开 `app/`。签名信息属于个人凭据，仓库只提供模板：

```bash
cp app/build-profile.example.json5 app/build-profile.json5
# 填入本机证书路径与密码，或让 DevEco 的「自动生成签名」写入
```

首次启动时输入服务端地址与 6 位配对码完成配对。

## 配置说明

`C:\ccbridge\config.toml` 主要字段：

| 字段 | 说明 |
|---|---|
| `listen` | 本机监听地址，默认 `127.0.0.1:7788`，只经隧道暴露 |
| `tls_cert` / `tls_key` | leaf 证书与私钥路径 |
| `data_dir` | 设备 token 等运行数据（`devices.json`） |
| `claude_exe` | claude CLI 路径（默认取 `PATH` 中的 `claude`） |
| `claude_config_dir` | Claude 配置目录，默认 `~/.claude` |
| `workspaces` | 允许访问的工作区白名单 |
| `max_budget_usd` | 单轮费用上限 |

## 安全须知

- **不要提交**：`config.toml`、`*.key`、`*.pem`、`build-profile.json5`（含签名密码）、`devices.json`、rathole 的 `token` 与 `local_private_key`。以上均在 `.gitignore` 中。
- 设备 token 等同于“能在本机让 Claude 读写文件/执行命令”的凭据，请按 SSH 私钥对待；泄露后在 `devices.json` 删除对应设备并重启服务。
- 服务端默认禁用 `Bash` 工具，可执行工具集与权限模式在 `config.toml` 中调整。
- 公网只暴露隧道端口，服务本身只监听回环地址。

更多设计细节、部署步骤与已知限制见 [DESIGN.md](DESIGN.md)。
