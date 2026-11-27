# RemoteCC 设计方案

> 目标：用纯血鸿蒙（HarmonyOS NEXT）App 远程访问本机的 Claude Code：浏览/搜索历史会话、继续对话、创建新对话，支持文字、语音、图片输入，消息按 Markdown 渲染。
> 本机运行 Rust 服务，通过 rathole-client 反向隧道经 `tx` 暴露，App 直连。

> ⚠️ 本文已脱敏：公网地址统一用保留测试网段 `203.0.113.10` 占位，本机路径用 `C:\...` 示例代替。
> 真实的服务器地址、证书私钥（`*.key`）、rathole token、设备 token、签名配置**不要**提交到 Git，也不要贴在聊天里。

---

## 0. 现状核查（已在本机验证）

| 项 | 实际值 |
|---|---|
| 工作目录 | `C:\code\remote-cc`（空目录，新建项目） |
| Claude CLI | `2.1.332`，实体 `C:\path\to\claude.exe` |
| Claude 配置目录 | `CLAUDE_CONFIG_DIR=C:\claude-config` |
| 会话历史 | `C:\claude-config\projects\<编码后的cwd>\<sessionId>.jsonl`，当前 19 个项目 / 38 个会话，最大 47MB |
| 会话元数据 | JSONL 内有 `ai-title`、`last-prompt`、`user/assistant`、`cwd`、`message.model`、`usage` 等 |
| 活跃会话注册表 | `C:\claude-config\sessions\<pid>.json`（含 `pid/sessionId/cwd/status/kind/name`） |
| 模型/网关 | `ANTHROPIC_BASE_URL` + `ANTHROPIC_AUTH_TOKEN`（第三方网关），模型 `deepseek-2/deepseek-v4-flash` |
| tx 服务器 | `203.0.113.10`（ssh 别名 `tx`），rathole `0.5.0` |
| rathole 服务端配置 | `/etc/rathole/server.toml`，noise 传输；现有 service `myweb` → `127.0.0.1:8081`，Caddy `:8080` 反代并加 basicauth |
| rathole noise 公钥（客户端要用） | 部署时从 tx 的 `server.toml` 推导（见 §4.2；只输出公钥，填入客户端配置） |
| HarmonyOS SDK | `C:\DevEco Studio\sdk\default`，API 26 / HarmonyOS 26.0.1 Beta1 |
| 构建工具 | `hvigorw`、`ohpm 26.0.1.220`、`hdc`:`...\sdk\default\openharmony\toolchains\hdc.exe` |
| devecocli | `1.3.0-stable`，支持 `create/build/run/device/signature/auth/check/log/ui/skills` |
| 已装 HarmonyOS skills | `devecocli skills list` 可见 59 个（如 `hmos-arkui-develop-skill`、`hmos-arkts-syntax-checker`） |

**已实测通过**（用一个临时 UUID 跑了一轮，随后已清理）：

```
printf '{"type":"user","message":{"role":"user","content":[{"type":"text","text":"只回复两个字：好的"}]}}\n' \
 | claude.exe -p --input-format stream-json --output-format stream-json --verbose \
     --session-id <UUID> --model deepseek-2/deepseek-v4-flash --permission-mode plan
```

输出 3 行事件：`system(init)` → `assistant(content:[{text:"好的"}])` → `result(success, usage, total_cost_usd)`。
说明：**stream-json 输入、content block、`--session-id`、流式输出、会话落盘都可用**。
stderr 的 `[claude-code:unrecognized_model]` 是网关模型的告警，不影响运行，服务端可过滤。

---

## 1. 总体架构

```
┌────────────────────────────┐
│ HarmonyOS App (RemoteCC)   │
│  ArkTS / API 26            │
│  Markdown / ASR / 相册     │
└────────────┬───────────────┘
             │ HTTPS + Bearer Token（TLS 端到端，App 内置 CA 校验）
             │ POST /v1/... （NDJSON 流式）
             ▼
┌────────────────────────────┐
│ tx 203.0.113.10 : 8443    │  ← rathole server 新增 service，TCP 透传
│  仅做端口转发，不解密 TLS   │
└────────────┬───────────────┘
             │ Noise 加密反向隧道（token 鉴权）
             ▼
┌────────────────────────────┐
│ 本机 Windows               │
│  rathole-client            │
│   127.0.0.1:7788           │
│        │                   │
│  ccbridge (Rust/axum)      │
│   ├ TLS(rustls) 终止        │
│   ├ 内存会话索引 + 事件环   │
│   ├ 进程池：claude -p ...   │
│   └ 读/写 JSONL 历史        │
│        │                   │
│  C:\claude-config     │
└────────────────────────────┘
```

设计要点：

1. **TLS 在 ccbridge 终止**，rathole 只做 TCP 透传（tx:8443 → 127.0.0.1:7788），隧道两端都拿不到明文之外的额外信任问题；即使隧道被监听也只是密文。
2. **不自研消息总线**：App 与服务端之间就是普通 HTTPS + NDJSON 流；断线后按 `seq` 续传。
3. **Claude 由服务端按“一轮一进程”调度**：每次用户发消息 spawn 一个 `claude -p --resume`，进程结束即释放会话，避免长期占用与桌面端写冲突。
4. **历史以 Claude 自己的 JSONL 为唯一事实源**，服务端只做增量索引与只读展示，不篡改（除 App 侧别名/星标等私有元数据）。

---

## 2. 关键决策

| 决策 | 选择 | 理由 |
|---|---|---|
| 隧道 | rathole 新增 `ccbridge` service，tx 监听 `0.0.0.0:8443` | rathole 以 uid 999 运行、`unprivileged_port_start=1024`，不能直接绑 443；8443 免改 systemd，且不影响现有隧道与 `myweb` |
| TLS | 自签 CA + 服务端证书（SAN=IP），App 预置 CA 做信任锚 | 没有域名也能端到端加密；App 可锁定只信任该 CA |
| 传输 | `POST` + `application/x-ndjson`，App 用 `requestInStream` 收流 | 鸿蒙官方 RAG 示例即此模式，比 WebSocket 更省心、易重连 |
| Claude 调度 | 一轮一进程；`--resume` + `--session-id` | 与桌面端共享同一份 JSONL；进程退出即解锁 |
| 并发 | 每会话 1 个 turn，全局默认 2 个 | 防止 CPU/额度被打满 |
| 权限 | 工作区级档位：`read / edit / auto / full` | 手机端无 TUI，不能交互式点“允许”；后续可加审批 |
| 输入 | 文字 + 端侧语音识别转文字 + 图片内联 base64 | 语音离线识别（Core Speech Kit）；图片直接作为 content block 写入 claude stdin |
| 渲染 | 自写轻量 Markdown 渲染器（无第三方依赖） | 覆盖代码块/标题/列表/引用/粗体/行内代码，规避第三方包兼容风险 |

---

## 3. Rust 服务端 `ccbridge`

### 3.1 目录结构

```
server/
├─ Cargo.toml
└─ src/
   ├─ main.rs            # 子命令: init / serve / doctor
   ├─ state.rs           # AppState：配置、设备、待建会话、turn 表、meta 缓存
   ├─ config/
   │  └─ mod.rs          # TOML 加载、路径展开、默认配置
   ├─ auth/
   │  └─ mod.rs          # 配对码、设备 token（SHA-256）、devices.json
   ├─ claude/
   │  ├─ mod.rs
   │  ├─ discover.rs     # projects/sessions 扫描、会话列表
   │  ├─ transcript.rs   # JSONL 解析
   │  ├─ runner.rs       # spawn claude、stdin、stdout、kill tree
   │  ├─ turn.rs         # TurnRequest/Turn、事件、取消
   │  └─ liveness.rs     # 读 sessions/*.json 判断桌面端是否在用
   └─ api/
      ├─ mod.rs          # 路由、鉴权中间件、body limit
      ├─ auth_mw.rs
      ├─ error.rs
      ├─ health.rs
      ├─ pair.rs
      ├─ sessions.rs
      └─ turns.rs
```

依赖：`axum`、`axum-server`（rustls TLS）、`tokio`、`tokio-util`（CancellationToken）、`tower-http`（trace/limit）、`serde/serde_json`、`uuid`、`chrono`、`anyhow`、`thiserror`、`tracing`、`sha2`、`rand`、`base64`、`dashmap`。**未使用** SQLite/rusqlite、rcgen、qrcode、tower_governor。

### 3.2 Claude 调度

**新建会话**（服务端先生成 UUID，App 立刻拿到 sessionId）：

```
claude.exe -p
  --input-format stream-json
  --output-format stream-json
  --verbose
  --include-partial-messages
  --session-id <uuid-v4>
  --model <model>
  --permission-mode <mode>
  --allowedTools <白名单>
  --disallowedTools <黑名单>
  --max-budget-usd <上限>
  --append-system-prompt "<手机端提示>"
```
- `cwd` = 工作区目录。
- stdin 写入一行：
  ```json
  {"type":"user","message":{"role":"user","content":[{"type":"text","text":"..."},{"type":"image","source":{"type":"base64","media_type":"image/jpeg","data":"..."}}]}}
  ```
  然后关闭 stdin，进程跑完本轮退出。

**继续会话**：
```
claude.exe -p --resume <uuid> --output-format stream-json --verbose --include-partial-messages ...
```
- `cwd` 必须是该会话 JSONL 中记录的 `cwd`（否则 `--resume` 找不到）。
- 默认复用原 sessionId（继续写同一个 JSONL），与桌面端共享。
- 如需“从历史处另开一支”，加 `--fork-session`，服务端从 `system/init` 事件读取新 sessionId 返回 App。

**读取事件**（逐行 stdout JSON）：
- `system/init`：`session_id`、`model`、`cwd`、`tools`、`permissionMode`
- `stream_event`（`--include-partial-messages`）：Anthropic 原始增量事件，用于打字机效果
- `assistant`：完整 assistant 消息（text/thinking/tool_use）
- `user`：工具结果（tool_result）
- `result`：`subtype/is_error/result/usage/total_cost_usd/session_id`
- stderr：只保留尾部 64KB 用于报错，过滤 `unrecognized_model` 等已知警告

**取消**：Windows 上 `taskkill /PID <pid> /T /F`（或用 Job Object 保证子进程树一起退出），并发 `turn_cancelled` 事件。

**环境清理**（非常重要，否则子进程会误以为自己是嵌套会话）：

必须 `env_remove`：`CLAUDECODE`、`CLAUDE_CODE_ENTRYPOINT`、`CLAUDE_CODE_SESSION_ID`、`CLAUDE_CODE_CHILD_SESSION`、`CLAUDE_PID`、`CLAUDE_CODE_MESSAGING_SOCKET`、`CLAUDE_CODE_MESSAGING_TOKEN`、`CLAUDE_CODE_SESSION_ATTENDED`、`CLAUDE_CODE_CHILD_NOTES_DIR`、`CLAUDE_EFFORT`。
必须设置：`CLAUDE_CONFIG_DIR=C:\claude-config`。
`ANTHROPIC_*` 由用户环境或 `settings.json` 的 `env` 提供，服务不要读也不要打印。

**并发与冲突**：
- 每会话一把 `DashMap<SessionId, Mutex>`；turn 未结束时再次发送返回 `409 busy`。
- 发送前读 `sessions/*.json`：
  - 该 sessionId 对应进程 `status=busy` → `409`，提示“桌面端正在使用”；
  - `status=idle` 但进程仍在 → 默认仍允许（用户可能只是停在桌面）；自动 fork 未实现。
- 服务端自己的子进程也会出现在 `sessions/*.json`，可据此在 App 里显示“手机端运行中”。

**权限档位映射**（建议，需在实现时用 CLI 实测确认语义）：

| 档位 | 参数 |
|---|---|
| `read` | `--permission-mode dontAsk --allowedTools "Read,Glob,Grep,LS,WebSearch,WebFetch" --disallowedTools "Bash,Write,Edit,NotebookEdit"` |
| `edit` | `--permission-mode acceptEdits --allowedTools "Read,Glob,Grep,LS,Write,Edit,NotebookEdit" --disallowedTools "Bash"` |
| `auto` | `--permission-mode auto`（由 Claude 自动判别安全操作） |
| `full` | `--dangerously-skip-permissions`（仅用户显式开启，App 二次确认） |

> 手机端无法回答 TUI 的权限弹窗。Phase 3 可用 `--permission-prompt-tool` 指向服务端内嵌的 MCP stdio 工具，把“允许/拒绝”弹到 App 上，实现真正的交互审批。

**成本与超时**：每轮 `claude -p --resume` 都会重发整段上下文（实测首轮 ~15k input tokens，单轮约 $0.08）。同一会话连续对话依赖 prompt cache，当前网关实测 `cache_read=0`（可能不缓存）；建议默认设置 `--max-budget-usd`（如 0.5），并在 App 里显示每轮费用。服务端对每轮设 `turn_timeout_secs`，超时杀进程树。

### 3.3 历史读取（只读；当前为内存索引）

当前实现：启动时扫描 `%CLAUDE_CONFIG_DIR%\projects\*\*.jsonl`，把会话元数据放进 `DashMap`，按 `mtime + size` 缓存详情；未建 SQLite。下列规则中 1/2/3/5/6/7 已实现，4/8/9 的增量与全文检索尚未实现。

1. 每行用 `read_until(b'\n')` 读取，**单行上限 1MB**；遇到超长行直接跳过（`api-request`、`api-request-blob` 可能几 MB）。
2. 只解析这些 `type`：`user`、`assistant`、`ai-title`、`last-prompt`；忽略 `mode`、`permission-mode`、`file-history-snapshot`、`api-request*`、`attachment`（附件可选）。
3. `user.message.content` 可能是 string 或 block 数组；合并成统一 block 模型。
4. 记录 `byte_offset`，下次只读新增部分；文件变小（被重写）则重建该会话。
5. 标题取最后一个 `ai-title.aiTitle`；没有则取首条 user 文本前 40 字。
6. `cwd` 取任意一条 user/assistant 的 `cwd` 字段（**不要从目录名反推**，路径里的 `-` 会歧义）。
7. 活跃状态来自 `sessions/<pid>.json`（校验 pid 存活、`pidDomain` 匹配），映射 `status: busy/idle`。
8. 全文搜索（未实现）：计划 SQLite FTS5 `tokenize='trigram'`；1~2 字查询回退 `LIKE`。
9. 巨大会话（47MB）当前整文件解析；工具输出只取摘要、完整内容按需再读源文件。

### 3.4 数据模型（SQLite，未来设计，未实现）

以下 schema 仅作为将来落库的参考；当前只有 `devices.json` 落盘。

```sql
CREATE TABLE sessions (
  id TEXT PRIMARY KEY,          -- Claude sessionId (uuid)
  project_dir TEXT NOT NULL,    -- 编码后的目录名
  cwd TEXT,
  file TEXT NOT NULL,
  file_mtime INTEGER, file_size INTEGER, indexed_bytes INTEGER,
  title TEXT, preview TEXT, model TEXT,
  created_at INTEGER, updated_at INTEGER,
  alias TEXT, starred INTEGER DEFAULT 0, archived INTEGER DEFAULT 0
);

CREATE TABLE messages (
  uuid TEXT PRIMARY KEY,
  session_id TEXT NOT NULL,
  seq INTEGER NOT NULL,         -- 文件内顺序
  role TEXT NOT NULL,           -- user | assistant
  ts INTEGER, model TEXT,
  blocks_json TEXT NOT NULL,    -- [{kind,text,...}]
  usage_json TEXT,
  sidechain INTEGER DEFAULT 0,
  UNIQUE(session_id, seq)
);

CREATE TABLE turns (
  id TEXT PRIMARY KEY,
  session_id TEXT NOT NULL,
  status TEXT NOT NULL,         -- running | ok | cancelled | error
  started_at INTEGER, ended_at INTEGER,
  cost_usd REAL, error TEXT,
  first_seq INTEGER
);

CREATE TABLE devices (
  id TEXT PRIMARY KEY, name TEXT,
  token_hash TEXT NOT NULL,     -- SHA-256(token)
  created_at INTEGER, last_seen INTEGER, revoked INTEGER DEFAULT 0
);

CREATE TABLE uploads (
  id TEXT PRIMARY KEY, session_id TEXT,
  orig_name TEXT, mime TEXT, size INTEGER, sha256 TEXT,
  stored_path TEXT, created_at INTEGER
);

CREATE VIRTUAL TABLE search_fts USING fts5(
  text, session_id UNINDEXED, msg_uuid UNINDEXED, role UNINDEXED, ts UNINDEXED,
  tokenize='trigram'
);
```

### 3.5 HTTP API

所有接口（除 `GET /v1/health`、`POST /v1/pair`）要求 `Authorization: Bearer <device_token>`。

| 方法 | 路径 | 说明 |
|---|---|---|
| POST | `/v1/pair` | `{code, device_name}` → `{device_id, token}`（仅 5 分钟内有效，限尝试次数） |
| GET | `/v1/health` | 版本、claude 版本、隧道/索引状态 |
| GET | `/v1/workspaces` | 允许的工作区（name/path/permission） |
| GET | `/v1/models` | 可选模型列表 |
| GET | `/v1/sessions?q=&project=&cursor=&limit=` | 会话列表（含 live 状态、星标） |
| GET | `/v1/sessions/{sid}` | 会话详情 + `active_turn_id` |
| GET | `/v1/sessions/{sid}/messages?limit=` | 历史消息（正序）；`limit` 取末尾 N 条，App 用 120：服务端只读 JSONL 末尾 8MB 反向解析，结果按 (mtime,size,limit) 缓存，大会话首屏从数秒降到百毫秒级 |
| GET | `/v1/sessions/{sid}/updates?after_seq=` | 桌面端正在运行时增量拉取 |
| POST | `/v1/sessions` | `{workspace, model, permission}` → `{sid}`（只分配 UUID，不发消息） |
| POST | `/v1/sessions/{sid}/turns` | `{text, images?, model?, permission?}`，`images` 为 `{media_type, data(base64)}`；返回 **NDJSON 流** |
| POST | `/v1/sessions/{sid}/fork` | 从当前会话 fork 出新会话 |
| PATCH | `/v1/sessions/{sid}` | `{alias?, starred?, archived?}` |
| POST | `/v1/turns/{turn_id}/cancel` | 取消 |
| GET | `/v1/turns/{turn_id}` | 状态 + 首事件 seq |
| GET | `/v1/turns/{turn_id}/events?since=seq` | 重放/续传（NDJSON） |
| ~~POST `/v1/uploads`~~ | ~~multipart 上传~~ → 已取消，图片随回合内联 |
| ~~GET `/v1/media/{upload_id}`~~ | ~~拉取图片~~ → 未实现 |
| GET | `/v1/search?q=` | 全文检索 |

实际已实现：`POST /v1/pair`、`GET /v1/health`、`GET /v1/workspaces`、`GET /v1/sessions`、`GET /v1/sessions/{sid}`、`GET /v1/sessions/{sid}/messages`、`POST /v1/sessions`、`POST /v1/sessions/{sid}/turns`、`GET /v1/turns/{id}`、`POST /v1/turns/{id}/cancel`、`GET /v1/turns/{id}/events`。其余（models/updates/fork/PATCH/search）尚未实现。

流式响应约定：
- `Content-Type: application/x-ndjson`、`Cache-Control: no-store`
- 每 15s 一行 `{"type":"ping"}`
- 行以 `\n` 分隔，App 侧必须缓冲半行（UTF-8 多字节可能被切在 chunk 边界）

### 3.6 事件协议（服务端归一化后）

```json
{"seq":1,"type":"turn_started","turn_id":"t_...","session_id":"...","model":"...","started_at":1795700000000}
{"seq":2,"type":"delta","text":"我先看一下"}
{"seq":3,"type":"tool_start","id":"toolu_...","name":"Bash","input":{"command":"ls"}}
{"seq":4,"type":"tool_end","id":"toolu_...","is_error":false,"preview":"DESIGN.md\n..."}
{"seq":5,"type":"assistant_done","uuid":"...","blocks":[{"kind":"text","text":"..."}],"usage":{...}}
{"seq":6,"type":"turn_done","status":"ok","cost_usd":0.078,"duration_ms":12345}
{"type":"ping","ts":1795700015000}
```

- App 用 `delta` 做打字机（服务端每 50ms 合并一次，节省流量）
- `tool_start/tool_end` 渲染成可折叠卡片
- `assistant_done` 用权威 blocks 覆盖流式草稿
- `turn_done.status`: `ok | cancelled | error`

### 3.7 配置示例

```toml
# C:\ccbridge\config.toml（ccbridge init 生成）
listen = "127.0.0.1:7788"
public_url = "https://203.0.113.10:8443"
tls_cert = 'C:\ccbridge\certs\leaf.crt'
tls_key  = 'C:\ccbridge\certs\leaf.key'
data_dir = 'C:\ccbridge\data'

claude_exe = 'C:\path\to\claude.exe'
claude_config_dir = 'C:\claude-config'
model = "deepseek-2/deepseek-v4-flash"
permission_mode = "acceptEdits"
allowed_tools = []
disallowed_tools = ["Bash"]
max_concurrent_turns = 2
turn_timeout_secs = 1800
max_budget_usd = 0.5
system_prompt_suffix = "你正在通过手机 App 远程对话：回答尽量简洁并使用 Markdown；涉及删除、覆盖、重置等破坏性操作前先说明。"

[[workspaces]]
name = "remote-cc"
path = 'C:\code\remote-cc'
permission = "acceptEdits"   # read | plan | acceptEdits | bypassPermissions 等，透传给 CLI
```

### 3.8 CLI 子命令

```
ccbridge init     # 生成默认 C:\ccbridge\config.toml
ccbridge serve    # 启动服务；日志打印 public_url 与一次性 6 位配对码
ccbridge doctor   # 检查 claude 路径/版本/配置目录/证书/数据目录/工作区/会话数
```

证书由 OpenSSL/脚本生成（未内置 `cert init`）；设备管理直接编辑 `data\devices.json` 后重启。

---

## 4. tx 上的 rathole 部署

### 4.1 新增 service（保留现有 `myweb`，不要动）

`/etc/rathole/server.toml` 追加：

```toml
[server.services.ccbridge]
token = "<openssl rand -hex 24 生成>"
bind_addr = "0.0.0.0:8443"
```

- rathole 0.5.0 带 `hot_reload`（文件监听）：只新增/删除 `[server.services.*]` 会自动生效，`journalctl -u rathole -n 30` 确认；**不要改 `[server.transport]`**，那会触发整体重启并短暂断开所有隧道。
- 系统服务以 `User=rathole`（uid 999）运行，`net.ipv4.ip_unprivileged_port_start=1024`，**不能直接绑 443**，所以默认 8443；需在云安全组放行 8443/TCP。
- 若一定要用 443：在 unit 里加 `AmbientCapabilities=CAP_NET_BIND_SERVICE` 与 `CapabilityBoundingSet=CAP_NET_BIND_SERVICE`，然后 `daemon-reload && restart`（会短暂断开现有隧道，需评估影响）。
- 现有 9 条 ESTAB 隧道说明有其他客户端在用，**不要重生成 noise key**。
- 现有服务 `myweb` 的 `token` 与 `ccbridge` 必须不同。

### 4.2 本机 rathole-client

```toml
# C:\ccbridge\rathole\client.toml
[client]
remote_addr = "203.0.113.10:2333"

[client.transport]
type = "noise"

[client.transport.noise]
remote_public_key = "<部署时推导，见下方命令>"

[client.services.ccbridge]
token = "<与 server.toml 中 ccbridge 一致>"
local_addr = "127.0.0.1:7788"
```

推导 `remote_public_key`（在 tx 上以 root 执行；只打印公钥，不打印私钥）：

```bash
python3 - <<'PY'
import base64, re
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey
conf = open("/etc/rathole/server.toml").read()
priv = re.search(r'local_private_key\s*=\s*"([^"]+)"', conf).group(1)
raw = base64.b64decode(priv)
print(base64.b64encode(
    X25519PrivateKey.from_private_bytes(raw).public_key().public_bytes_raw()
).decode())
PY
```

> 公钥可以写进客户端配置；`local_private_key`、service token 不要提交进 Git，也不要在聊天里贴出来。

- 使用 **0.5.0** 的 Windows x64 客户端，与服务器版本一致。
- **Windows Defender 会直接删掉官方 release 二进制**（下载即无文件）。解决：从源码用 debug 构建（隧道是 I/O 密集型，debug 足够）：
  ```bash
  git clone --depth 1 --branch v0.5.0 https://github.com/rathole-org/rathole.git
  cd rathole
  # 删除 build.rs 里的 vergen（旧 libgit2 在新 MSVC 下链接失败），改用静态 VERGEN_* 环境变量
  cargo build --no-default-features --features client,noise
  ```
  产物放 `C:\ccbridge\bin\rathole.exe`，源码在 `C:\ccbridge\src\rathole`。
- 启动顺序：`ccbridge serve` → `rathole -c C:\ccbridge\rathole\client.toml`（或直接运行 `scripts\start-bridge.bat`）。
- 开机自启：Task Scheduler（登录时，以当前用户运行）或 NSSM 服务。**必须以当前 Windows 用户运行**，否则 Claude 的 OAuth 凭据/凭据管理器不可用。
- 若 8443 被云厂商封禁，可给 systemd 加 `CAP_NET_BIND_SERVICE` 后改用 443（见 §4.1）。

### 4.3 索引现状

当前未引入 SQLite：`ccbridge serve` 启动时把 `projects/**/*.jsonl` 扫描进 `DashMap` 内存缓存（约 40 个会话，毫秒级），详情/消息按文件 mtime + size 做二级缓存。数据量大到需要搜索/分页时再按 §3.4 落 SQLite。`ccbridge doctor` 可检查配置、证书、claude 可执行文件与会话数量。

---

## 5. TLS 证书

不用域名，直接 IP + 自签 CA：

1. 用 OpenSSL 生成（一次性脚本，产物在 `C:\ccbridge\certs`）：
   - `ca.crt` / `ca.key`
   - `leaf.crt` / `leaf.key`（SAN：`IP:203.0.113.10`、`DNS:localhost`、`DNS:ccbridge.local`）
2. 服务端 `tls_cert/tls_key` 指向 leaf；App 预置 `ca.crt`。
3. `ca.key` 只留在本机并限制 ACL，不要提交 Git（泄露后可签发任意证书）；leaf 过期前换证并随 App 一起更新 CA 包。
4. App 的 `entry/src/main/resources/base/profile/network_config.json`：

```json
{
  "network-security-config": {
    "base-config": {
      "cleartextTrafficPermitted": false,
      "trust-anchors": [
        { "certificates": "/data/storage/el1/bundle/entry/resources/resfile/appCaCert" }
      ]
    }
  },
  "trust-global-user-ca": false,
  "trust-current-user-ca": false
}
```

CA 文件放 `entry/src/main/resources/resfile/appCaCert/ca.crt`（官方支持 crt/pem）；同时在 `HttpRequestOptions.caPath` 指向同一目录作为双保险。

**兜底方案**（若 base-config 对 IP 不生效）：把 `ca.crt` 从 rawfile 复制到 `context.filesDir`，在 `HttpRequestOptions.caPath` 指定该路径（API 10+，官方文档明确支持）。

以后若买域名，可改为 Caddy 自动 HTTPS + `domain-config` 证书锁定，App 无需内置 CA。

---

## 6. 鸿蒙 App `RemoteCC`

### 6.1 工程与 CLI 流程

```bash
# 1) 脚手架（API 26 SDK 已装；手机若低于 26，把 compatibleSdkVersion 调低）
devecocli create --project-path C:\code\remote-cc\app \
  --app-name RemoteCC --bundle-name com.xingsen.remotecc --api-level 26

# 2) 依赖
# 当前实现零第三方依赖（自写轻量 Markdown 渲染），无需 ohpm install

# 3) 签名（一次性，交互式登录华为账号）
devecocli auth login
devecocli signature generate

# 4) 构建 / 设备 / 运行
devecocli build --product default --build-mode debug
devecocli device list
devecocli run --device <serial> --module entry

# 5) 质量检查
devecocli check
devecocli log
```

可先用 `devecocli skills add --skill hmos-arkui-develop-skill`（以及 `hmos-arkts-syntax-checker`）把官方技能装进已检测到的 AI agent（不带 `--agent` 时安装到所有可用 agent），让实现遵循官方范式。

### 6.2 目录（已实现）

```
app/entry/src/main/ets/
├─ entryability/EntryAbility.ets
├─ pages/
│  ├─ Index.ets              # 配对/设置 + 会话列表 + 工作区 FAB
│  └─ Chat.ets               # 历史加载 + 流式对话 + 语音/图片输入
├─ components/
│  ├─ MessageView.ets        # 用户气泡 / 思考折叠 / 工具可展开卡片 / Markdown
│  └─ MdView.ets             # 自写轻量 Markdown 渲染器（代码复制、表格横滑）
├─ model/
│  ├─ Types.ets              # SessionMeta/Message/MsgBlock/TurnEvent/ChatParams + isText/pickText/shortModel
│  ├─ ChatMessage.ets        # @Observed 消息状态（含 ts/cost/tools）
│  ├─ ToolItem.ets           # 单次工具调用（id/name/detail/result/isError）
│  └─ Attachment.ets         # 选图 + 压缩 + base64 + 缩略图
└─ common/
   ├─ Api.ets                # REST + requestInStream NDJSON 客户端
   ├─ Settings.ets           # preferences 持久化 baseUrl/token/deviceId
   └─ Speech.ets             # Core Speech Kit 封装
resources/resfile/appCaCert/ca.crt   # 打包的 CA
resources/base/profile/network_config.json
```

相对设计稿的取舍：
- 合并为两个页面（`Index`/`Chat`），未拆 `PairPage`/`SettingsPage`/`NewSessionPage`；配对与设置是 Index 上的对话框，工作区选择用 FAB 菜单。
- 没有 `services/` 分层，`common/` 直接持有单例 `api`，状态用 `@State`/`@Observed`，足够当前规模。
- 未使用 `LazyForEach`；消息量（<几百条）用 `List + ForEach` 足够。

### 6.3 页面与交互（已实现）

**Index（配对/列表）**
- 未配对：服务器地址 + 6 位配对码输入 → `POST /v1/pair`，成功后 token 入 preferences；
- 已配对：顶部「对话」标题 + 工作区标签 + 搜索 + 新建按钮；搜索按钮展开输入框，按标题/预览/项目/路径/模型本地过滤；
- 过滤页签只有「全部」「最近7天」；列表按 置顶 / 今天 / 昨天 / 最近7天 / 更早 分组，组内卡片间距 12；
- 会话卡片：44 圆角彩色首字母头像、标题 + 置顶星标、两行预览、工作区 / 模型 chip、相对时间、live 绿点、右侧箭头；长按弹「置顶/取消置顶」「打开对话」；
- 右上「+」即新建对话：单工作区直接创建并进入 Chat，多工作区弹出选择菜单；
- 底部导航不贴底、无整条背景底线：用 `@kit.UIDesignKit` 的 `HdsTabs`（`barPosition: BarPosition.End`）+ `barOverlap(true)` + `barFloatingStyle({ barSideMargin: 16, barBottomMargin: 10, adaptToHandedness: true, lightColor: '#4C8DFF', systemMaterialEffect: { materialType: IMMERSIVE, materialLevel: EXQUISITE } })`，系统在内容之上渲染悬浮玻璃胶囊并自带沉浸光感（磨砂折射 + 触摸点光源），列表内容从胶囊下方穿到屏幕底部；只有系统作用域内的底栏/标题栏才渲染该材质，自绘 `Row` + `.systemMaterial()` 会报 "Material inactive: out of scope"；选中项图标用 `Shape + Path` 只描边不填充（`fillOpacity(0)`、选中 `#4C8DFF`、未选中 `#8E8EAC`），颜色只落在轮廓线上，文字同色；`Shape` 只改绑定属性不会重绘描边，选中/未选中必须写成两个分支；页签项用 `@Component` + `@Prop`（不要用 `@Builder` 读状态，否则 Tabs 索引会被重置）；页面背景透明，根节点自下而上铺 `#DDE9FF` 渐变 + 底部蓝色极光 `radialGradient(#664C8DFF → 透明)` 和右上冷色光斑 `#2E1FA9C7`，卡片用 `#D9FFFFFF` 半透明白，玻璃才有颜色可折射；列表用 `contentEndOffset(104)` 追加末尾留白（而不是给 List 加 bottom padding），避免可视区被整体抬高；
- 「我的」：设备/配对状态、服务器、工作区/会话数、连接状态、刷新数据、断开配对。

**Chat**
- 进入非新会话先拉最近 120 条历史（服务端只读 JSONL 尾部 8MB 并解析，见 §3.5），跳过 sidechain，图片块显示为 `[图片]`；
- 消息列表 `List + ForEach`（稳定 id），仅最后一条随流更新；`scrollEdge(Bottom)` 节流 100ms；
- 右下浮动「回顶部 / 回底部」小圆钮，由 `onScrollIndex` 的首末可见项决定显隐；
- 用户：右侧浅灰气泡 + 人像 icon；助手：左侧深色机器人 icon，思考折叠、工具可展开卡片（名称 + 参数摘要，点开看完整参数与输出，错误红色）、Markdown（代码块复制、表格横滑）；每条消息下方显示时间（当天 HH:mm，跨天 M-D HH:mm）与回合费用；
- 右上仅保留「···」（刷新标题 / 返回列表），没有新建按钮；新建对话在列表页完成；
- 输入区：左侧「+」直接打开系统图库选图片，圆角输入框（内嵌麦克风），右侧圆形发送/停止；录音时输入框上方显示聆听提示；
- 标题在回合结束后回填；错误以红条显示，可点 × 关闭。

**未实现**：会话搜索（服务端）、项目分组、归档/删除、主题/字号、证书指纹展示、用量明细。

### 6.4 网络层

```ts
import { http } from '@kit.NetworkKit';

const req = http.createHttp();
req.on('headersReceive', (h) => { /* 取 X-Turn-Id */ });
req.on('dataReceive', (buf: ArrayBuffer) => feedDecoder(buf)); // 缓冲半行
req.on('dataEnd', () => finish());

const opts: http.HttpRequestOptions = {
  method: http.RequestMethod.POST,
  header: { 'Content-Type': 'application/json', 'Authorization': `Bearer ${token}` },
  extraData: JSON.stringify(body),
  usingProtocol: http.HttpProtocol.HTTP1_1, // 避免 HTTP/2 缓冲
  readTimeout: 30 * 60 * 1000,             // 长回合
  connectTimeout: 15000,
  usingCache: false
};
req.requestInStream(`${base}/v1/sessions/${sid}/turns`, opts);
```

要点：
- `dataReceive` 的 chunk 可能切断 UTF-8 字符与 JSON 行 → 用 `Uint8Array` 累积，按 `\n` 切分，剩余保留；解码用流式 `TextDecoder`（`ignoreBOM: true`）。
- 实际实现把 `caPath` 一并放进 options；`onError`/`dataEnd` 都复位流式状态并 `destroy()` 请求。
- 断线/切后台：服务端继续跑且保留事件，但 App **尚未接入** `GET /v1/turns/{id}/events?since=seq` 续传；当前表现是流中断、消息停在已收到的部分。
- 未声明 `KEEP_BACKGROUND_RUNNING`；切后台后流是否被暂停未验证。

### 6.5 Markdown 渲染（已实现，零依赖）

实际采用自写轻量渲染器 `components/MdView.ets`，**未引入 ohpm 包**（避免第三方包与 API 26 的兼容风险）：

- 解析：围栏代码块（带语言标签、深色背景、横向滚动）、ATX 标题、无序/有序列表、引用、分隔线、段落；
- 行内：`**粗体**`、`` `代码` ``；其余按纯文本 Span 渲染；
- 流式：`ChatMessage.text` 增量更新，`MdView` 重新解析；代码块未闭合时按“进行中”渲染，不闪烁；
- 暂不支持：表格、链接、LaTeX、Mermaid、图片语法（原文按文本显示）。

后续若要完整语法，可整体替换 `MdView` 为 `@luvi/lv-markdown-in`，调用点只有 `MessageView` 一处。

### 6.6 语音（已实现）

封装在 `common/Speech.ets`（`VoiceInput`）：

```ts
import { speechRecognizer } from '@kit.CoreSpeechKit';

// online = 1 表示离线识别；当前仅支持 zh-CN
this.engine = await speechRecognizer.createEngine({
  language: 'zh-CN',
  online: 1,
  extraParams: { locate: 'CN', recognizerMode: 'short' }
});

await this.engine.startListening({
  sessionId,
  audioInfo: { audioType: 'pcm', sampleRate: 16000, soundChannel: 1, sampleBit: 16 },
  extraParams: { recognitionMode: 0, vadBegin: 5000, vadEnd: 1200, maxAudioDuration: 30000 }
});
```

- `recognitionMode: 0` = 直接开麦录音（需 `ohos.permission.MICROPHONE`，运行时 `requestPermissionsFromUser`）；
- 当前只消费 `isFinal=true` 的定稿结果（整句追加到输入框），**未做中间结果蹦字**；
- 用户点“停止” → `finish()`；页面离开 → `shutdown()`；
- 只支持中文离线；英文/多语种可后续接服务端 Whisper。

### 6.7 图片（已实现，内联 base64）

- 选择：`photoAccessHelper.PhotoViewPicker`（相册，无需权限），目前一次一张、可连续添加多张，输入区上方显示缩略图与删除按钮；
- 压缩：`image.createImageSource(fd)` → `createPixelMap({desiredSize})` 长边缩到 1400px → `ImagePacker` JPEG 质量 80 → `util.Base64Helper().encodeToStringSync`；
- 传输：随回合请求内联，**不存在 `/v1/uploads`**：
  ```json
  { "text": "...", "images": [ { "media_type": "image/jpeg", "data": "<base64>" } ] }
  ```
  服务端直接拼成 Anthropic 的 `image` content block 写入 claude stdin；`DefaultBodyLimit` 放宽到 24MB；
- 已在真机验证：发送一张转账截图，Claude 正确描述了图中信息；
- 局限：无拍照入口（可加 `cameraPicker`）、无进度条、单张请求体较大（base64 约 +33%）。

早期设计里的 `POST /v1/uploads` + `upload_ids` 方案**未采用**。

### 6.8 权限与配置

`module.json5`：

```json5
"requestPermissions": [
  { "name": "ohos.permission.INTERNET" },
  { "name": "ohos.permission.MICROPHONE",
    "reason": "$string:mic_reason",
    "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" } }
]
```

- `network_config.json` 见第 5 节
- Token 目前以明文存 `@ohos.data.preferences`（store `ccbridge`）；后续可用 HUKS 加密
- 不在日志里打印 token/消息内容

---

## 7. 安全设计

| 面 | 措施 |
|---|---|
| 网络暴露 | ccbridge 只绑 `127.0.0.1`；公网只有 tx 的 rathole 端口；隧道 noise 加密 |
| 传输 | 端到端 TLS（App 内置 CA，禁止系统用户 CA）；证书指纹展示未实现 |
| 鉴权 | 每设备 32 字节随机 token，仅存 SHA-256；配对码 6 位、5 分钟、限 5 次；可吊销 |
| 防爆破 | 配对码 6 位、单次有效；请求体上限 24MB（图片内联）；限流/锁定未实现 |
| 工作区 | 只允许配置里列出的目录；路径规范化后校验前缀，防 `..` 穿越 |
| 工具权限 | 当前 `permission_mode = "acceptEdits"` 且 `disallowed_tools = ["Bash"]`；App 不做二次确认 |
| 成本 | 每回合 `--max-budget-usd`；全局并发上限；`/v1/health` 暴露今日花费（可选） |
| 日志 | 不记录消息正文/token；错误只留尾部；审计只记 session/turn/耗时/费用 |
| 删除 | 未实现；会话目前只读 |

> 注意：拿到 token 的设备等价于能在这台电脑上让 Claude 读写文件/执行命令。请把它当 SSH 私钥对待；丢了就删 `data\devices.json` 中对应条目并重启服务端。

---

## 8. 里程碑

| 阶段 | 内容 | 状态 |
|---|---|---|
| P0 | rathole service + 证书 + 服务端骨架 + App 脚手架 + `GET /v1/health` 打通 | ✅ 真机公网 HTTPS 已验证 |
| P1 MVP | 会话列表/详情、Markdown、文字新建/续聊、流式、取消、配对鉴权 | ✅ 已验证（搜索未做） |
| P2 | 图片、语音、权限档位、fork、星标/别名、断线续传 | 🟡 图片/语音已完成；其余未做 |
| P3 | MCP 审批、FTS 高亮、通知、TTS、子代理展示、局域网直连 | ⬜ 未开始 |

已验收的端到端链路：手机 → 公网 TLS（内置 CA）→ tx rathole → Windows `ccbridge` → Claude headless；历史列表、继续会话、新建会话、NDJSON 流式、Markdown/代码块、图片理解、中文语音输入均在真机上跑通。

---

## 9. 风险与待验证点（按优先级）

1. ~~模型视觉能力~~：✅ 已实测图片 content block 可用，Claude 能读出截图内容。
2. ~~手机端 TLS 信任~~：✅ base-config 指向 `resfile/appCaCert` 即生效；代码同时设置 `caPath`。注意叶子证书 SAN 必须包含 `203.0.113.10`（IP SAN），否则按域名校验失败。
3. **桌面端占用同一会话**：`--resume` 与桌面端同时写仍可能冲突/分叉；当前未加锁，暂靠人工避免。
4. **`--permission-mode` 无 TUI 语义**：`acceptEdits`/`auto` 在 `-p` 模式下的实际表现未逐档位实测。
5. **超大 JSONL**：47MB 会话首屏可接受（详情缓存按 mtime+size）；搜索未实现。
6. **后台挂起**：切后台后流可能暂停；服务端事件已保留，但 App 端续传 UI 未接。
7. **Windows 服务账号**：✅ 明确必须当前用户上下文运行（Claude OAuth 凭据）。
8. **进程树清理**：取消/超时用 `taskkill /T /F`，已验证能带走子进程；Job Object 更稳但未做。
9. **API 26**：✅ 真机（API 26）安装运行正常。
10. **rathole 0.5.0**：✅ 与 tx 端一致；另注意 Windows Defender 会删官方二进制，见 §4.2。

---

## 10. 下一步

已完成 P0/P1 与 P2 的图片、语音。剩余优先级：

1. **断线/杀进程续传**：服务端已有 `GET /v1/turns/{id}/events?since=seq` 与 `active_turn_id`，App 尚未接入；
2. 会话列表搜索、会话归档/重命名；
3. 常驻运行：登录自启 + Windows 服务/计划任务（必须当前用户上下文），进程崩溃自动拉起；
4. 图片：拍照入口、多选、上传进度；
5. 发布构建：`scripts\start-bridge.bat` 已可切到 `target\release\ccbridge.exe`（6.5MB，构建 ~41s）。

---

## 11. 实现记录（2026-11-27）

### 11.1 已验证环境

- 服务端：Rust（axum 0.8 + axum-server 0.9 + rustls），Windows 11，debug/release 均可运行；release `ccbridge.exe` ≈ 6.5MB。
- 隧道：tx `203.0.113.10:2333`（rathole-server 0.5.0，noise），本地 0.5.0 客户端；tx 侧监听 `0.0.0.0:8443`，安全组已放行 TCP 8443。
- App：HarmonyOS NEXT API 26，真机 52S0224C11003642；`devecocli` 构建/安装/运行。
- 公网自检：`curl -k https://127.0.0.1:8443/v1/health`（tx 上）与 `curl --ssl-no-revoke --cacert ca.crt https://203.0.113.10:8443/v1/health`（Windows）均通过。

### 11.2 服务端实际形态

- 模块：`config/`（TOML + 路径展开）、`auth/`（配对码、token SHA-256、`devices.json`）、`claude/`（`discover.rs` 会话扫描、`transcript.rs` 解析、`runner.rs` 子进程、`turn.rs` 回合与事件）、`api/`（`pair.rs`/`sessions.rs`/`turns.rs`/`health`）、`state.rs`。
- `ccbridge serve` 启动时打印 `public_url` 与 6 位配对码（单次有效）；`ccbridge doctor` 检查 claude 可执行文件、配置目录、projects 目录、证书、数据目录、工作区、会话数。
- 端点：`POST /v1/pair`、`GET /v1/health`、`GET /v1/workspaces`、`GET /v1/sessions`、`GET /v1/sessions/{sid}`、`GET /v1/sessions/{sid}/messages`、`POST /v1/sessions`、`POST /v1/sessions/{sid}/turns`（NDJSON）、`GET /v1/turns/{id}`、`POST /v1/turns/{id}/cancel`、`GET /v1/turns/{id}/events?since=seq`。
- 回合：stdin 写 `stream-json` 用户消息（文本 + base64 图片 content block）；stdout 解析 `--include-partial-messages`；事件归一化为 `turn_started/init/delta/thinking_delta/tool_start/assistant_done/turn_done/error`，带单调 `seq`；广播 + `CancellationToken`，取消/超时 `taskkill /T /F`。
- 历史：直接读 `%CLAUDE_CONFIG_DIR%\projects\**\*.jsonl`（本机为 `C:\claude-config\projects`），内存索引（无 SQLite）；pending 新会话存 `data/pending/`，24h 清理。
- 请求体上限 24MB（图片）；监听 `127.0.0.1:7788`。

### 11.3 文件与启动

| 项 | 路径 |
|---|---|
| 服务端源码 | `C:\code\remote-cc\server`（`Cargo.toml` + `src/` 模块目录） |
| 服务端二进制 | `server\target\debug\ccbridge.exe` / `release\ccbridge.exe` |
| 服务端配置 | `C:\ccbridge\config.toml`（tx 上的 rathole 配置为 `/etc/rathole/server.toml`） |
| 设备 token | `C:\ccbridge\data\devices.json` |
| rathole 客户端配置 | `C:\ccbridge\rathole\client.toml` |
| rathole 二进制 | `C:\ccbridge\bin\rathole.exe`（自源码构建） |
| 一键启动 | `scripts\start-bridge.bat`（两个 minimized 窗口） |
| CA/leaf | `C:\ccbridge\certs`（`ca.key` 不入库、不粘贴） |
| App | `C:\code\remote-cc\app`，bundle `com.xingsen.remotecc` |
| App 内置 CA | `entry/src/main/resources/resfile/appCaCert/ca.crt` |

启动（当前用户会话，不能用 LocalSystem）：

```bat
C:\code\remote-cc\server\target\release\ccbridge.exe serve
C:\ccbridge\bin\rathole.exe -c C:\ccbridge\rathole\client.toml
```

### 11.4 App 实际行为

- 首次启动：设置页填服务端地址（默认 `https://203.0.113.10:8443`）与配对码 → 换 token 存 preferences；之后正常进会话列表。
- 列表：刷新按钮、忙碌小圆点、点击进对话；右下 FAB 选择工作区 → 新建会话。
- 对话：加载历史（跳过 sidechain）；流式渲染文本/思考/工具 chips；发送中按钮变“停止”（调 cancel + 断流）；标题在回合结束后回填。
- 输入：文本、语音（Core Speech Kit，中文离线，`recognitionMode: 0` 直接录音）、相册图片（压缩 1400px/JPEG 80/base64 内联），发送后清空并收起键盘。
- 已知粗糙点：列表不自动刷新（返回后需手动）；Markdown 无表格/链接；多图时用户气泡只显示第一张缩略图；无错误重试按钮。

### 11.5 安全注意

- `ca.key`、rathole `remote_public_key`、server 的 `token`、设备 token 均**不得**写入 Git 或文档；部署时从密钥库/密码管理器取。
- CA 私钥一旦泄露需重签 leaf 并重新打包 App；设备 token 泄露用 `devices.json` 删除对应条目并重启服务端。
- 本机若被他人接触，等同拿到 Claude 的读写/执行能力；建议开启 Windows 锁屏与 BitLocker。

---

## 参考

- HarmonyOS 网络连接安全配置 / 证书锁定 / 明文 HTTP：<https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/http-request>
- Core Speech Kit 语音识别：<https://developer.huawei.com/consumer/cn/doc/harmonyos-references/hms-ai-speechrecognizer>
- HarmonyOS HTTP 流式传输与 `requestInStream`：<https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/http-request>
- Markdown 库 `@luvi/lv-markdown-in`：<https://developer.huawei.com/consumer/cn/market/prod-detail/8252e9460e0143c78e9dda17c6ad4ee5/PLATFORM>
- 流式 Markdown `@jiujiang/stream-markdown`：<https://gitcode.com/next-lyle/steam-markdown>
- harsh 语法高亮/公式生态（Markdown4cj 等）：<https://gitcode.com/hxa-atpc/Markdown>
- rathole：<https://github.com/rapiz1/rathole>
- hvigorw 命令行构建：<https://developer.huawei.com/consumer/cn/doc/doccenter-deveco-studio/ide-hvigor-commandline>
