use std::collections::{HashSet, VecDeque};
use std::ffi::c_void;
use std::ptr::{null, null_mut};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde_json::{json, Value};
use windows_sys::Win32::Foundation::GetLastError;
use windows_sys::Win32::Networking::WinHttp::*;

use crate::config::{BotAi, BotConfig, BotRule};
use crate::util::{log, w};
use crate::{APP_NAME, APP_VERSION};

const API_BASE: &str = "https://bot-api.zaloplatforms.com";
const POLL_TIMEOUT_SECS: u32 = 25;
const POLL_RECEIVE_TIMEOUT_MS: i32 = 40_000;
const API_RECEIVE_TIMEOUT_MS: i32 = 20_000;
const AI_RECEIVE_TIMEOUT_MS: i32 = 60_000;
const ERROR_BACKOFF: Duration = Duration::from_secs(5);
const MAX_RESPONSE_BYTES: usize = 2 * 1024 * 1024;
const MAX_REPLY_CHARS: usize = 2000;
const MAX_AI_INPUT_CHARS: usize = 4000;
const SEEN_LIMIT: usize = 500;

struct Runner {
    stop: Arc<AtomicBool>,
    #[allow(dead_code)]
    handle: std::thread::JoinHandle<()>,
}

static RUNNER: Mutex<Option<Runner>> = Mutex::new(None);

pub fn stop() {
    if let Ok(mut g) = RUNNER.lock() {
        if let Some(r) = g.take() {
            r.stop.store(true, Ordering::SeqCst);
        }
    }
}

pub fn apply(cfg: &BotConfig) {
    stop();
    let token = cfg.token.trim();
    if !cfg.enabled || token.is_empty() {
        log("Bot: đang tắt");
        return;
    }
    let cfg = cfg.clone();
    let stop = Arc::new(AtomicBool::new(false));
    let stop_thread = Arc::clone(&stop);
    let handle = std::thread::spawn(move || run(cfg, stop_thread));
    if let Ok(mut g) = RUNNER.lock() {
        *g = Some(Runner { stop, handle });
    }
}

pub fn parse_rules(text: &str) -> Result<Vec<BotRule>, String> {
    let mut out = vec![];
    for (i, line) in text.lines().enumerate() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        let Some(pos) = line.find("=>") else {
            return Err(format!("Dòng {} thiếu dấu =>", i + 1));
        };
        let left = line[..pos].trim();
        let reply = line[pos + 2..].trim().to_string();
        let keywords: Vec<String> = left.split(',').map(|k| k.trim().to_string()).filter(|k| !k.is_empty()).collect();
        if keywords.is_empty() {
            return Err(format!("Dòng {} chưa có từ khóa", i + 1));
        }
        if reply.is_empty() {
            return Err(format!("Dòng {} chưa có câu trả lời", i + 1));
        }
        out.push(BotRule { keywords, reply });
    }
    Ok(out)
}

pub fn rules_to_text(rules: &[BotRule]) -> String {
    rules.iter().map(|r| format!("{} => {}", r.keywords.join(", "), r.reply)).collect::<Vec<_>>().join("\r\n")
}

struct Url {
    secure: bool,
    host: String,
    port: u16,
    path: String,
}

fn parse_url(raw: &str) -> Result<Url, String> {
    let raw = raw.trim();
    let (rest, secure) = if let Some(r) = raw.strip_prefix("https://") {
        (r, true)
    } else if let Some(r) = raw.strip_prefix("http://") {
        (r, false)
    } else {
        return Err("Địa chỉ phải bắt đầu bằng http:// hoặc https://".into());
    };
    let (host_port, path) = match rest.find('/') {
        Some(i) => (&rest[..i], &rest[i..]),
        None => (rest, "/"),
    };
    let (host, port) = if let Some(stripped) = host_port.strip_prefix('[') {
        let Some(end) = stripped.find(']') else { return Err("Địa chỉ IPv6 không hợp lệ".into()) };
        let host = &stripped[..end];
        let tail = &stripped[end + 1..];
        let port = if let Some(p) = tail.strip_prefix(':') {
            p.parse::<u16>().map_err(|_| "Cổng không hợp lệ".to_string())?
        } else if tail.is_empty() {
            if secure {
                443
            } else {
                80
            }
        } else {
            return Err("Địa chỉ không hợp lệ".into());
        };
        (host, port)
    } else if let Some(i) = host_port.rfind(':') {
        let host = &host_port[..i];
        let port = host_port[i + 1..].parse::<u16>().map_err(|_| "Cổng không hợp lệ".to_string())?;
        (host, port)
    } else {
        (host_port, if secure { 443 } else { 80 })
    };
    if host.is_empty() {
        return Err("Thiếu tên máy chủ trong địa chỉ".into());
    }
    Ok(Url { secure, host: host.to_string(), port, path: if path.is_empty() { "/".into() } else { path.to_string() } })
}

struct Handle(*mut c_void);

impl Drop for Handle {
    fn drop(&mut self) {
        if !self.0.is_null() {
            unsafe { WinHttpCloseHandle(self.0) };
        }
    }
}

struct Response {
    status: u32,
    body: String,
}

fn request(method: &str, url: &str, headers: &str, body: Option<&str>, receive_ms: i32) -> Result<Response, String> {
    let u = parse_url(url)?;
    unsafe {
        let agent = w(&format!("{APP_NAME}/{APP_VERSION}"));
        let session = Handle(WinHttpOpen(agent.as_ptr(), WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, null(), null(), 0));
        if session.0.is_null() {
            return Err(format!("WinHttpOpen lỗi {}", GetLastError()));
        }
        if WinHttpSetTimeouts(session.0, 10_000, 10_000, 15_000, receive_ms) == 0 {
            return Err(format!("WinHttpSetTimeouts lỗi {}", GetLastError()));
        }
        let host = w(&u.host);
        let connect = Handle(WinHttpConnect(session.0, host.as_ptr(), u.port, 0));
        if connect.0.is_null() {
            return Err(format!("Không kết nối được tới {}: lỗi {}", u.host, GetLastError()));
        }
        let verb = w(method);
        let path = w(&u.path);
        let flags = if u.secure { WINHTTP_FLAG_SECURE } else { 0 };
        let req = Handle(WinHttpOpenRequest(connect.0, verb.as_ptr(), path.as_ptr(), null(), null(), null(), flags));
        if req.0.is_null() {
            return Err(format!("WinHttpOpenRequest lỗi {}", GetLastError()));
        }
        let headers_w = if headers.is_empty() { None } else { Some(w(headers)) };
        let headers_ptr = headers_w.as_ref().map(|h| h.as_ptr()).unwrap_or(null());
        let headers_len = if headers_w.is_some() { u32::MAX } else { 0 };
        let bytes = body.map(str::as_bytes);
        let (body_ptr, body_len) = match bytes {
            Some(b) => (b.as_ptr() as *const c_void, b.len() as u32),
            None => (null(), 0),
        };
        if WinHttpSendRequest(req.0, headers_ptr, headers_len, body_ptr, body_len, body_len, 0) == 0 {
            return Err(format!("Gửi yêu cầu lỗi {}", GetLastError()));
        }
        if WinHttpReceiveResponse(req.0, null_mut()) == 0 {
            return Err(format!("Nhận phản hồi lỗi {}", GetLastError()));
        }
        let mut status: u32 = 0;
        let mut status_len = std::mem::size_of::<u32>() as u32;
        if WinHttpQueryHeaders(
            req.0,
            WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
            null(),
            &mut status as *mut u32 as *mut c_void,
            &mut status_len,
            null_mut(),
        ) == 0
        {
            return Err(format!("Đọc mã trạng thái lỗi {}", GetLastError()));
        }
        let mut out: Vec<u8> = Vec::new();
        let mut buf = [0u8; 8192];
        loop {
            let mut read: u32 = 0;
            if WinHttpReadData(req.0, buf.as_mut_ptr() as *mut c_void, buf.len() as u32, &mut read) == 0 {
                return Err(format!("Đọc dữ liệu lỗi {}", GetLastError()));
            }
            if read == 0 {
                break;
            }
            if out.len() + read as usize > MAX_RESPONSE_BYTES {
                return Err("Phản hồi từ máy chủ quá lớn".into());
            }
            out.extend_from_slice(&buf[..read as usize]);
        }
        Ok(Response { status, body: String::from_utf8_lossy(&out).into_owned() })
    }
}

fn zalo_call(token: &str, method: &str, body: &str, receive_ms: i32) -> Result<Value, String> {
    let url = format!("{API_BASE}/bot{token}/{method}");
    let resp = request("POST", &url, "Content-Type: application/json\r\n", Some(body), receive_ms)?;
    let v: Value = serde_json::from_str(&resp.body).map_err(|e| format!("{method}: phản hồi không phải JSON: {e}"))?;
    if resp.status != 200 || v.get("ok").and_then(Value::as_bool) != Some(true) {
        let desc = v.get("description").and_then(Value::as_str).unwrap_or("không rõ");
        let code = v.get("error_code").and_then(Value::as_i64).unwrap_or(0);
        return Err(format!("{method}: {desc} (mã {code}, HTTP {})", resp.status));
    }
    Ok(v.get("result").cloned().unwrap_or(Value::Null))
}

fn sleep_interruptible(stop: &AtomicBool, dur: Duration) {
    let mut left = dur;
    while !stop.load(Ordering::SeqCst) && !left.is_zero() {
        let step = left.min(Duration::from_millis(200));
        std::thread::sleep(step);
        left = left.saturating_sub(step);
    }
}

fn run(cfg: BotConfig, stop: Arc<AtomicBool>) {
    let token = cfg.token.trim().to_string();
    if token.is_empty() {
        return;
    }
    match zalo_call(&token, "getMe", "{}", API_RECEIVE_TIMEOUT_MS) {
        Ok(me) => {
            let name = me.get("account_name").and_then(Value::as_str).unwrap_or("?");
            log(&format!("Bot: đã kết nối @{name}"));
        }
        Err(e) => log(&format!("Bot: không lấy được thông tin bot: {e}")),
    }
    if stop.load(Ordering::SeqCst) {
        return;
    }
    if let Err(e) = zalo_call(&token, "deleteWebhook", "{}", API_RECEIVE_TIMEOUT_MS) {
        log(&format!("Bot: bỏ webhook lỗi: {e}"));
    }
    log("Bot: bắt đầu lắng nghe tin nhắn");
    let mut seen: HashSet<i64> = HashSet::new();
    let mut order: VecDeque<i64> = VecDeque::new();
    let mut last_err = String::new();
    let poll_body = format!("{{\"timeout\":{POLL_TIMEOUT_SECS}}}");
    while !stop.load(Ordering::SeqCst) {
        match zalo_call(&token, "getUpdates", &poll_body, POLL_RECEIVE_TIMEOUT_MS) {
            Ok(result) => {
                last_err.clear();
                if result.is_null() || stop.load(Ordering::SeqCst) {
                    continue;
                }
                handle_update(&cfg, &token, &result, &mut seen, &mut order, &stop);
            }
            Err(e) => {
                if stop.load(Ordering::SeqCst) {
                    break;
                }
                if e != last_err {
                    log(&format!("Bot: {e}"));
                    last_err = e;
                }
                sleep_interruptible(&stop, ERROR_BACKOFF);
            }
        }
    }
    log("Bot: đã dừng");
}

fn handle_update(
    cfg: &BotConfig,
    token: &str,
    update: &Value,
    seen: &mut HashSet<i64>,
    order: &mut VecDeque<i64>,
    stop: &AtomicBool,
) {
    let event = update.get("event_name").and_then(Value::as_str).unwrap_or("");
    if event != "message.text.received" {
        return;
    }
    let Some(msg) = update.get("message") else { return };
    let id =
        msg.get("message_id").and_then(|v| v.as_i64().or_else(|| v.as_str().and_then(|s| s.parse().ok()))).unwrap_or(0);
    if id != 0 {
        if seen.contains(&id) {
            return;
        }
        seen.insert(id);
        order.push_back(id);
        if order.len() > SEEN_LIMIT {
            if let Some(old) = order.pop_front() {
                seen.remove(&old);
            }
        }
    }
    if msg.pointer("/from/is_bot").and_then(Value::as_bool) == Some(true) {
        return;
    }
    let Some(text) = msg.get("text").and_then(Value::as_str) else { return };
    let text = text.trim();
    if text.is_empty() {
        return;
    }
    let Some(chat_id) = msg.pointer("/chat/id").cloned() else { return };
    if chat_id.is_null() {
        return;
    }
    let Some(reply) = build_reply(cfg, text) else { return };
    let reply: String = reply.trim().chars().take(MAX_REPLY_CHARS).collect();
    if reply.is_empty() || stop.load(Ordering::SeqCst) {
        return;
    }
    let payload = json!({ "chat_id": chat_id, "text": reply }).to_string();
    match zalo_call(token, "sendMessage", &payload, API_RECEIVE_TIMEOUT_MS) {
        Ok(_) => log(&format!("Bot: đã gửi trả lời cho tin {id}")),
        Err(e) => log(&format!("Bot: gửi trả lời lỗi: {e}")),
    }
}

fn build_reply(cfg: &BotConfig, text: &str) -> Option<String> {
    let lower = text.to_lowercase();
    for rule in &cfg.rules {
        if rule.reply.trim().is_empty() {
            continue;
        }
        let matched = rule.keywords.iter().any(|k| {
            let k = k.trim().to_lowercase();
            !k.is_empty() && lower.contains(&k)
        });
        if matched {
            return Some(rule.reply.clone());
        }
    }
    if cfg.ai.enabled && !cfg.ai.endpoint.trim().is_empty() && !cfg.ai.model.trim().is_empty() {
        match ask_ai(&cfg.ai, text) {
            Ok(r) if !r.trim().is_empty() => return Some(r),
            Ok(_) => log("Bot: AI trả lời rỗng"),
            Err(e) => log(&format!("Bot: AI lỗi: {e}")),
        }
    }
    if cfg.fallback.trim().is_empty() {
        None
    } else {
        Some(cfg.fallback.clone())
    }
}

fn ask_ai(ai: &BotAi, text: &str) -> Result<String, String> {
    let base = ai.endpoint.trim().trim_end_matches('/');
    let url = if base.ends_with("/chat/completions") { base.to_string() } else { format!("{base}/chat/completions") };
    let mut headers = String::from("Content-Type: application/json\r\n");
    let key: String = ai.api_key.trim().chars().filter(|c| *c != '\r' && *c != '\n').collect();
    if !key.is_empty() {
        headers.push_str(&format!("Authorization: Bearer {key}\r\n"));
    }
    let user_text: String = text.chars().take(MAX_AI_INPUT_CHARS).collect();
    let mut messages = vec![];
    if !ai.system_prompt.trim().is_empty() {
        messages.push(json!({ "role": "system", "content": ai.system_prompt }));
    }
    messages.push(json!({ "role": "user", "content": user_text }));
    let payload = json!({ "model": ai.model.trim(), "messages": messages, "max_tokens": 512 }).to_string();
    let resp = request("POST", &url, &headers, Some(&payload), AI_RECEIVE_TIMEOUT_MS)?;
    let v: Value = serde_json::from_str(&resp.body).map_err(|e| format!("phản hồi không phải JSON: {e}"))?;
    if !(200..300).contains(&resp.status) {
        let msg = v.pointer("/error/message").and_then(Value::as_str).unwrap_or("không rõ");
        return Err(format!("HTTP {}: {msg}", resp.status));
    }
    let content = v.pointer("/choices/0/message/content").and_then(Value::as_str).unwrap_or("");
    Ok(content.trim().to_string())
}
