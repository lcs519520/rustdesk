use crate::peer::PeerMap;
use hbb_common::{
    log,
    tokio::{
        io::{AsyncReadExt, AsyncWriteExt},
        net::TcpStream,
    },
    ResultType,
};
use serde_derive::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    net::SocketAddr,
    sync::Mutex,
    time::{Instant, SystemTime, UNIX_EPOCH},
};

const INVITE_TTL_SECS: u64 = 120;
const MAX_ACTIVE_INVITES: usize = 64;
const MAX_HTTP_BODY_BYTES: usize = 16 * 1024;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct InviteRecord {
    pub invite_id: String,
    pub from_id: String,
    pub from_name: String,
    pub password: String,
    pub to_id: String,
    pub note: String,
    pub status: String, // pending | accepted | rejected
    pub by_id: String,
    pub created_at: u64,
    pub expires_in: u64,
    #[serde(skip)]
    pub created_instant: Option<Instant>,
}

lazy_static::lazy_static! {
    static ref INVITES: Mutex<Vec<InviteRecord>> = Mutex::new(Vec::new());
}

fn now_epoch_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn prune_invites(list: &mut Vec<InviteRecord>) {
    list.retain(|item| {
        item.created_instant
            .map(|t| t.elapsed().as_secs() < INVITE_TTL_SECS)
            .unwrap_or(false)
    });
    if list.len() > MAX_ACTIVE_INVITES {
        let excess = list.len() - MAX_ACTIVE_INVITES;
        list.drain(0..excess);
    }
}

fn normalize_id(raw: &str) -> String {
    raw.chars().filter(|c| !c.is_whitespace()).collect()
}

fn parse_query_params(query: &str) -> HashMap<String, String> {
    let mut map = HashMap::new();
    for pair in query.split('&') {
        if pair.is_empty() {
            continue;
        }
        let mut parts = pair.splitn(2, '=');
        let k = parts.next().unwrap_or("");
        let v = parts.next().unwrap_or("");
        map.insert(percent_decode(k), percent_decode(v));
    }
    map
}

fn percent_decode(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let (Some(h), Some(l)) = (hex_val(bytes[i + 1]), hex_val(bytes[i + 2])) {
                out.push((h << 4) | l);
                i += 3;
                continue;
            }
        } else if bytes[i] == b'+' {
            out.push(b' ');
            i += 1;
            continue;
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).to_string()
}

fn hex_val(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    }
}

fn check_auth(headers: &HashMap<String, String>, query: &HashMap<String, String>, server_key: &str) -> bool {
    let expected = std::env::var("WANFENG_API_KEY")
        .ok()
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| server_key.to_owned());
    if expected.is_empty() || expected == "-" {
        return true;
    }
    if let Some(provided) = headers.get("x-wf-key") {
        if provided.trim() == expected {
            return true;
        }
    }
    if let Some(provided) = query.get("key") {
        if provided.trim() == expected {
            return true;
        }
    }
    false
}

async fn write_response(
    stream: &mut TcpStream,
    status: &str,
    content_type: &str,
    body: &[u8],
) -> ResultType<()> {
    let header = format!(
        "HTTP/1.1 {status}\r\n\
         Content-Type: {content_type}\r\n\
         Content-Length: {}\r\n\
         Access-Control-Allow-Origin: *\r\n\
         Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n\
         Access-Control-Allow-Headers: Content-Type, X-WF-Key\r\n\
         Cache-Control: no-store\r\n\
         Connection: close\r\n\r\n",
        body.len()
    );
    stream.write_all(header.as_bytes()).await?;
    stream.write_all(body).await?;
    stream.flush().await?;
    Ok(())
}

async fn write_json(stream: &mut TcpStream, status: &str, val: serde_json::Value) -> ResultType<()> {
    let body = val.to_string();
    write_response(
        stream,
        status,
        "application/json; charset=utf-8",
        body.as_bytes(),
    )
    .await
}

pub(crate) async fn handle_http(
    mut stream: TcpStream,
    addr: SocketAddr,
    server_key: &str,
    pm: &PeerMap,
    reg_timeout_ms: i64,
) -> ResultType<()> {
    let mut raw = Vec::with_capacity(2048);
    let mut chunk = [0u8; 2048];
    let mut header_end = None;
    let mut content_length = 0usize;

    let read_deadline = Instant::now() + std::time::Duration::from_secs(5);
    loop {
        if Instant::now() >= read_deadline {
            return write_json(
                &mut stream,
                "408 Request Timeout",
                serde_json::json!({"ok": false, "error": "timeout"}),
            )
            .await;
        }
        let n = match hbb_common::tokio::time::timeout(
            std::time::Duration::from_secs(2),
            stream.read(&mut chunk),
        )
        .await
        {
            Ok(Ok(0)) => break,
            Ok(Ok(n)) => n,
            _ => break,
        };
        raw.extend_from_slice(&chunk[..n]);
        if header_end.is_none() {
            if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
                header_end = Some(pos + 4);
                let head_str = String::from_utf8_lossy(&raw[..pos]);
                for line in head_str.lines().skip(1) {
                    if let Some((k, v)) = line.split_once(':') {
                        if k.trim().eq_ignore_ascii_case("content-length") {
                            content_length = v.trim().parse::<usize>().unwrap_or(0);
                        }
                    }
                }
                if content_length > MAX_HTTP_BODY_BYTES {
                    return write_json(
                        &mut stream,
                        "413 Payload Too Large",
                        serde_json::json!({"ok": false, "error": "body too large"}),
                    )
                    .await;
                }
            }
        }
        if let Some(end) = header_end {
            if raw.len() >= end + content_length {
                break;
            }
        }
        if raw.len() > MAX_HTTP_BODY_BYTES + 8192 {
            break;
        }
    }

    let Some(body_start) = header_end else {
        return Ok(());
    };
    let head_str = String::from_utf8_lossy(&raw[..body_start - 4]);
    let mut lines = head_str.lines();
    let req_line = lines.next().unwrap_or("");
    let mut req_parts = req_line.split_whitespace();
    let method = req_parts.next().unwrap_or("");
    let target = req_parts.next().unwrap_or("/");
    let (path, query_str) = target.split_once('?').unwrap_or((target, ""));
    let query = parse_query_params(query_str);

    let mut headers = HashMap::new();
    for line in lines {
        if let Some((k, v)) = line.split_once(':') {
            headers.insert(k.trim().to_ascii_lowercase(), v.trim().to_owned());
        }
    }
    let body_end = std::cmp::min(raw.len(), body_start + content_length);
    let body_bytes = &raw[body_start..body_end];

    if method == "OPTIONS" {
        return write_response(&mut stream, "204 No Content", "text/plain", b"").await;
    }

    if method == "GET" && (path == "/" || path == "/index.html") {
        let web_remote_url = std::env::var("WEB_REMOTE_URL").unwrap_or_default();
        let html = PORTAL_HTML.replace("__WEB_REMOTE_URL__", &web_remote_url);
        return write_response(
            &mut stream,
            "200 OK",
            "text/html; charset=utf-8",
            html.as_bytes(),
        )
        .await;
    }

    if method == "GET" && path == "/api/wf/health" {
        let online_count = pm.list_online_peers(reg_timeout_ms).await.len();
        let web_remote_url = std::env::var("WEB_REMOTE_URL").unwrap_or_default();
        return write_json(
            &mut stream,
            "200 OK",
            serde_json::json!({
                "ok": true,
                "service": "wanfeng-hbbs",
                "online_peers": online_count,
                "web_remote_url": web_remote_url,
            }),
        )
        .await;
    }

    if !check_auth(&headers, &query, server_key) {
        return write_json(
            &mut stream,
            "401 Unauthorized",
            serde_json::json!({"ok": false, "error": "invalid key"}),
        )
        .await;
    }

    match (method, path) {
        ("POST", "/api/wf/invite") => {
            let parsed: serde_json::Value = match serde_json::from_slice(body_bytes) {
                Ok(v) => v,
                Err(_) => {
                    return write_json(
                        &mut stream,
                        "400 Bad Request",
                        serde_json::json!({"ok": false, "error": "invalid json"}),
                    )
                    .await;
                }
            };
            let from_id = normalize_id(parsed.get("from_id").and_then(|v| v.as_str()).unwrap_or(""));
            if from_id.is_empty() {
                return write_json(
                    &mut stream,
                    "400 Bad Request",
                    serde_json::json!({"ok": false, "error": "missing from_id"}),
                )
                .await;
            }
            let from_name = parsed
                .get("from_name")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .chars()
                .take(64)
                .collect::<String>();
            let password = parsed
                .get("password")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .chars()
                .take(128)
                .collect::<String>();
            let to_id = normalize_id(parsed.get("to_id").and_then(|v| v.as_str()).unwrap_or(""));
            let note = parsed
                .get("note")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .chars()
                .take(200)
                .collect::<String>();
            let invite_id = uuid::Uuid::new_v4().to_string();
            let rec = InviteRecord {
                invite_id: invite_id.clone(),
                from_id: from_id.clone(),
                from_name,
                password,
                to_id: to_id.clone(),
                note,
                status: "pending".to_owned(),
                by_id: String::new(),
                created_at: now_epoch_secs(),
                expires_in: INVITE_TTL_SECS,
                created_instant: Some(Instant::now()),
            };
            {
                let mut list = INVITES.lock().unwrap();
                prune_invites(&mut list);
                // Replace any previous pending invite from the same peer to avoid spam
                list.retain(|x| !(x.from_id == from_id && x.status == "pending"));
                list.push(rec);
            }
            log::info!(
                "WanFeng invite created: id={} from={} to={} addr={}",
                invite_id,
                from_id,
                if to_id.is_empty() { "*" } else { &to_id },
                addr
            );
            write_json(
                &mut stream,
                "200 OK",
                serde_json::json!({
                    "ok": true,
                    "invite_id": invite_id,
                    "expires_in": INVITE_TTL_SECS,
                }),
            )
            .await
        }
        ("GET", "/api/wf/invites") => {
            let to_id = normalize_id(query.get("to_id").map(|s| s.as_str()).unwrap_or(""));
            let pending: Vec<InviteRecord> = {
                let mut list = INVITES.lock().unwrap();
                prune_invites(&mut list);
                list.iter()
                    .filter(|item| {
                        item.status == "pending"
                            && (item.to_id.is_empty() || (!to_id.is_empty() && item.to_id == to_id))
                            && (to_id.is_empty() || item.from_id != to_id)
                    })
                    .map(|item| {
                        let mut c = item.clone();
                        let elapsed = item
                            .created_instant
                            .map(|t| t.elapsed().as_secs())
                            .unwrap_or(INVITE_TTL_SECS);
                        c.expires_in = INVITE_TTL_SECS.saturating_sub(elapsed);
                        c
                    })
                    .collect()
            };
            write_json(
                &mut stream,
                "200 OK",
                serde_json::json!({"ok": true, "invites": pending}),
            )
            .await
        }
        ("POST", "/api/wf/invite/ack") => {
            let parsed: serde_json::Value = match serde_json::from_slice(body_bytes) {
                Ok(v) => v,
                Err(_) => {
                    return write_json(
                        &mut stream,
                        "400 Bad Request",
                        serde_json::json!({"ok": false, "error": "invalid json"}),
                    )
                    .await;
                }
            };
            let invite_id = parsed.get("invite_id").and_then(|v| v.as_str()).unwrap_or("");
            let status = parsed.get("status").and_then(|v| v.as_str()).unwrap_or("accepted");
            let by_id = normalize_id(parsed.get("by_id").and_then(|v| v.as_str()).unwrap_or(""));
            let valid_status = if status == "rejected" || status == "cancelled" {
                status
            } else {
                "accepted"
            };
            let mut found = false;
            {
                let mut list = INVITES.lock().unwrap();
                prune_invites(&mut list);
                if let Some(item) = list.iter_mut().find(|x| x.invite_id == invite_id) {
                    item.status = valid_status.to_owned();
                    item.by_id = by_id.clone();
                    found = true;
                }
            }
            write_json(
                &mut stream,
                "200 OK",
                serde_json::json!({"ok": found, "status": valid_status}),
            )
            .await
        }
        ("GET", "/api/wf/invite/status") => {
            let invite_id = query.get("invite_id").map(|s| s.as_str()).unwrap_or("");
            let maybe = {
                let mut list = INVITES.lock().unwrap();
                prune_invites(&mut list);
                list.iter().find(|x| x.invite_id == invite_id).cloned()
            };
            match maybe {
                Some(item) => {
                    let elapsed = item
                        .created_instant
                        .map(|t| t.elapsed().as_secs())
                        .unwrap_or(INVITE_TTL_SECS);
                    write_json(
                        &mut stream,
                        "200 OK",
                        serde_json::json!({
                            "ok": true,
                            "status": item.status,
                            "by_id": item.by_id,
                            "expires_in": INVITE_TTL_SECS.saturating_sub(elapsed),
                        }),
                    )
                    .await
                }
                None => {
                    write_json(
                        &mut stream,
                        "200 OK",
                        serde_json::json!({"ok": true, "status": "expired", "by_id": "", "expires_in": 0}),
                    )
                    .await
                }
            }
        }
        ("GET", "/api/wf/peers") => {
            let peers = pm.list_online_peers(reg_timeout_ms).await;
            let items: Vec<serde_json::Value> = peers
                .into_iter()
                .map(|(id, ip)| serde_json::json!({"id": id, "ip": ip, "online": true}))
                .collect();
            write_json(
                &mut stream,
                "200 OK",
                serde_json::json!({"ok": true, "peers": items}),
            )
            .await
        }
        _ => {
            write_json(
                &mut stream,
                "404 Not Found",
                serde_json::json!({"ok": false, "error": "not found"}),
            )
            .await
        }
    }
}

const PORTAL_HTML: &str = r#"<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0" />
<title>晚风远程助手 · 浏览器远程控制台</title>
<style>
  :root {
    --bg: #eef4fc;
    --card: rgba(255,255,255,0.88);
    --border: rgba(186,208,236,0.72);
    --text: #1e293b;
    --muted: #64748b;
    --accent: #2575d6;
    --green: #10b981;
    --red: #ef4444;
  }
  * { box-sizing: border-box; }
  body {
    margin: 0; font-family: "Microsoft YaHei", -apple-system, BlinkMacSystemFont, sans-serif;
    background: radial-gradient(circle at top left, #dcebff, #f5f9ff 52%, #e8f0fc);
    color: var(--text); min-height: 100vh;
  }
  header {
    display: flex; align-items: center; justify-content: space-between; gap: 12px;
    padding: 14px 22px; background: var(--card); backdrop-filter: blur(14px);
    border-bottom: 1px solid var(--border); position: sticky; top: 0; z-index: 10;
  }
  .brand { display: flex; align-items: center; gap: 10px; }
  .logo {
    width: 34px; height: 34px; border-radius: 10px;
    background: linear-gradient(135deg, #2575d6, #5aa2f8);
    color: #fff; display: grid; place-items: center; font-weight: 800; font-size: 16px;
  }
  .title { font-weight: 700; font-size: 16px; }
  .sub { font-size: 11.5px; color: var(--muted); }
  .pill {
    display: inline-flex; align-items: center; gap: 6px; padding: 5px 11px;
    border-radius: 999px; font-size: 12px; font-weight: 600;
    background: rgba(16,185,129,0.12); color: #047857;
  }
  .dot { width: 8px; height: 8px; border-radius: 50%; background: var(--green); }
  main { max-width: 1180px; margin: 18px auto; padding: 0 16px 32px; }
  .tabs { display: flex; gap: 8px; flex-wrap: wrap; margin-bottom: 14px; }
  .tab {
    padding: 8px 16px; border-radius: 10px; border: 1px solid var(--border);
    background: var(--card); color: var(--text); cursor: pointer; font-weight: 600; font-size: 13px;
  }
  .tab.active { background: var(--accent); color: #fff; border-color: var(--accent); }
  .card {
    background: var(--card); border: 1px solid var(--border); border-radius: 16px;
    padding: 16px; box-shadow: 0 8px 24px rgba(37,117,214,0.08);
  }
  .row { display: flex; align-items: center; gap: 10px; flex-wrap: wrap; }
  input[type=text], input[type=password] {
    padding: 9px 12px; border-radius: 10px; border: 1px solid var(--border);
    font-size: 13px; outline: none; min-width: 240px; flex: 1;
  }
  button {
    padding: 8px 14px; border-radius: 10px; border: none; cursor: pointer;
    font-weight: 600; font-size: 13px; background: var(--accent); color: #fff;
  }
  button.ghost { background: transparent; color: var(--accent); border: 1px solid rgba(37,117,214,0.4); }
  button.danger { background: var(--red); color: #fff; }
  .grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(260px, 1fr)); gap: 12px; margin-top: 12px; }
  .item {
    background: #fff; border: 1px solid var(--border); border-radius: 12px;
    padding: 13px; display: flex; flex-direction: column; gap: 6px;
  }
  .muted { color: var(--muted); font-size: 12px; }
  .mono { font-family: Consolas, monospace; font-weight: 700; font-size: 15px; }
  iframe.webdesk {
    width: 100%; height: 74vh; border: 1px solid var(--border); border-radius: 12px;
    background: #0f172a; margin-top: 10px;
  }
  .hidden { display: none !important; }
  .toast {
    position: fixed; bottom: 20px; left: 50%; transform: translateX(-50%);
    background: #0f172a; color: #fff; padding: 9px 18px; border-radius: 999px;
    font-size: 13px; z-index: 99; display: none;
  }
</style>
</head>
<body>
<header>
  <div class="brand">
    <div class="logo">晚</div>
    <div>
      <div class="title">晚风远程助手 · 浏览器远程控制台</div>
      <div class="sub">晚风吻尽，云卷云舒 · 自建群晖中继与协助邀请中心</div>
    </div>
  </div>
  <div class="row">
    <span class="pill"><span class="dot"></span><span id="onlineStat">连接检测中...</span></span>
    <button class="ghost" onclick="logoutKey()">更换密钥</button>
  </div>
</header>

<main>
  <div id="authCard" class="card">
    <h3 style="margin:0 0 8px;">请输入服务器 Key 解锁浏览器控制台</h3>
    <p class="muted" style="margin:0 0 12px;">仅需验证一次，密钥保存在当前浏览器本地，不会对外暴露您的设备与协助邀请。</p>
    <div class="row">
      <input id="keyInput" type="password" placeholder="粘贴晚风服务端 Key（id_ed25519.pub）" />
      <button onclick="saveKey()">解锁控制台</button>
    </div>
  </div>

  <div id="portalBody" class="hidden">
    <div class="tabs">
      <button class="tab active" id="tabBtnWeb" onclick="switchTab('web')">🌐 浏览器远程桌面</button>
      <button class="tab" id="tabBtnInv" onclick="switchTab('inv')">📨 协助邀请 (<span id="invCount">0</span>)</button>
      <button class="tab" id="tabBtnPeers" onclick="switchTab('peers')">🖥️ 在线设备 (<span id="peerCount">0</span>)</button>
    </div>

    <section id="paneWeb" class="card">
      <div class="row">
        <input id="webUrlInput" type="text" placeholder="群晖浏览器远控桌面地址，如 https://183.233.155.146:3001" />
        <button onclick="loadWebDesk()">加载远控桌面</button>
        <button class="ghost" onclick="openWebDeskNewTab()">新标签页全屏打开</button>
      </div>
      <div class="muted" style="margin-top:8px;">
        提示：在群晖同时启用 <code>wanfeng-web</code> 容器后，可直接在此浏览器窗口内免安装控制任意被控电脑（支持 Chrome / Edge / Safari / 手机浏览器）。若启用 HTTPS 自签证书，首次请点「新标签页全屏打开」信任证书一次。
      </div>
      <iframe id="webDeskFrame" class="webdesk" src="about:blank" allow="clipboard-read; clipboard-write; fullscreen"></iframe>
    </section>

    <section id="paneInv" class="card hidden">
      <div class="row" style="justify-content:space-between;">
        <strong>被控端主动发来的远程协助邀请</strong>
        <button class="ghost" onclick="refreshAll()">立即刷新</button>
      </div>
      <div id="invList" class="grid"></div>
    </section>

    <section id="panePeers" class="card hidden">
      <div class="row" style="justify-content:space-between;">
        <strong>当前在线注册到本服务端的设备</strong>
        <button class="ghost" onclick="refreshAll()">立即刷新</button>
      </div>
      <div id="peerList" class="grid"></div>
    </section>
  </div>
</main>
<div id="toast" class="toast"></div>

<script>
const DEFAULT_WEB_URL = "__WEB_REMOTE_URL__" || (location.protocol + "//" + location.hostname + ":3000");
let wfKey = localStorage.getItem("wf_portal_key") || "";
let webUrl = localStorage.getItem("wf_web_remote_url") || DEFAULT_WEB_URL;

function toast(msg) {
  const el = document.getElementById("toast");
  el.textContent = msg; el.style.display = "block";
  clearTimeout(window._tt);
  window._tt = setTimeout(() => el.style.display = "none", 2400);
}
function fmtId(id) {
  const s = (id || "").replace(/\s+/g, "");
  return s.replace(/(\d{3})(?=\d)/g, "$1 ");
}
function copyText(t, tip) {
  navigator.clipboard.writeText(t).then(() => toast(tip || "已复制")).catch(() => toast("请手动复制: " + t));
}
function switchTab(name) {
  for (const [k, btn, pane] of [["web","tabBtnWeb","paneWeb"],["inv","tabBtnInv","paneInv"],["peers","tabBtnPeers","panePeers"]]) {
    document.getElementById(btn).classList.toggle("active", k === name);
    document.getElementById(pane).classList.toggle("hidden", k !== name);
  }
}
function loadWebDesk() {
  const u = document.getElementById("webUrlInput").value.trim();
  if (!u) return toast("请输入群晖浏览器远控地址");
  webUrl = u;
  localStorage.setItem("wf_web_remote_url", webUrl);
  document.getElementById("webDeskFrame").src = webUrl;
}
function openWebDeskNewTab() {
  const u = document.getElementById("webUrlInput").value.trim() || webUrl;
  window.open(u, "_blank");
}
async function api(path, opts = {}) {
  const headers = Object.assign({ "X-WF-Key": wfKey }, opts.headers || {});
  const res = await fetch(path, Object.assign({}, opts, { headers }));
  if (res.status === 401) throw new Error("unauthorized");
  return res.json();
}
async function saveKey() {
  wfKey = document.getElementById("keyInput").value.trim();
  if (!wfKey) return toast("请输入 Key");
  try {
    await api("/api/wf/peers");
    localStorage.setItem("wf_portal_key", wfKey);
    enterPortal();
  } catch (e) {
    toast("Key 验证失败，请检查是否正确");
  }
}
function logoutKey() {
  localStorage.removeItem("wf_portal_key");
  wfKey = "";
  document.getElementById("portalBody").classList.add("hidden");
  document.getElementById("authCard").classList.remove("hidden");
}
function enterPortal() {
  document.getElementById("authCard").classList.add("hidden");
  document.getElementById("portalBody").classList.remove("hidden");
  document.getElementById("webUrlInput").value = webUrl;
  refreshAll();
}
async function ackInvite(inviteId, status, id, pwd) {
  try {
    await api("/api/wf/invite/ack", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ invite_id: inviteId, status, by_id: "web-console" })
    });
    if (status === "accepted") {
      copyText(pwd ? (id + " / " + pwd) : id, "已接受邀请并复制 ID/密码，请在浏览器桌面粘贴连接");
      switchTab("web");
      if (document.getElementById("webDeskFrame").src === "about:blank") loadWebDesk();
    } else {
      toast("已暂缓该协助邀请");
    }
    refreshAll();
  } catch (e) { toast("操作失败"); }
}
async function refreshAll() {
  try {
    const h = await fetch("/api/wf/health").then(r => r.json());
    document.getElementById("onlineStat").textContent = "服务端在线 · " + (h.online_peers || 0) + " 台设备";
  } catch (e) {
    document.getElementById("onlineStat").textContent = "服务端离线";
  }
  if (!wfKey) return;
  try {
    const [invData, peerData] = await Promise.all([api("/api/wf/invites"), api("/api/wf/peers")]);
    const invites = invData.invites || [];
    const peers = peerData.peers || [];
    document.getElementById("invCount").textContent = invites.length;
    document.getElementById("peerCount").textContent = peers.length;
    const invList = document.getElementById("invList");
    invList.innerHTML = invites.length ? invites.map(i => `
      <div class="item">
        <div class="row" style="justify-content:space-between;">
          <strong>${i.from_name || "被控电脑"}</strong>
          <span class="muted">剩余 ${i.expires_in}s</span>
        </div>
        <div class="mono">${fmtId(i.from_id)}</div>
        <div class="muted">${i.note || "请求远程协助"}</div>
        <div class="row" style="margin-top:6px;">
          <button onclick="ackInvite('${i.invite_id}','accepted','${i.from_id}','${(i.password||'').replace(/'/g,'')}')">浏览器接管</button>
          <button class="ghost" onclick="copyText('${i.from_id}','已复制 ID')">复制 ID</button>
          <button class="danger" onclick="ackInvite('${i.invite_id}','rejected','${i.from_id}','')">暂缓</button>
        </div>
      </div>`).join("") : '<div class="muted" style="padding:18px;">当前暂无待处理的被控端协助邀请</div>';
    const peerList = document.getElementById("peerList");
    peerList.innerHTML = peers.length ? peers.map(p => `
      <div class="item">
        <div class="row" style="justify-content:space-between;">
          <span class="mono">${fmtId(p.id)}</span>
          <span class="pill" style="padding:2px 8px;font-size:11px;">在线</span>
        </div>
        <div class="muted">出口 IP：${p.ip || "-"}</div>
        <div class="row" style="margin-top:6px;">
          <button onclick="copyText('${p.id}','已复制设备 ID，切到浏览器桌面粘贴即可连接');switchTab('web');">去浏览器连接</button>
          <button class="ghost" onclick="location.href='rustdesk://${p.id}'">唤起本地客户端</button>
        </div>
      </div>`).join("") : '<div class="muted" style="padding:18px;">当前暂无在线设备</div>';
  } catch (e) {
    if (e.message === "unauthorized") logoutKey();
  }
}
if (wfKey) { enterPortal(); } else { refreshAll(); }
setInterval(refreshAll, 3000);
</script>
</body>
</html>
"#;
