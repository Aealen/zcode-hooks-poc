// ============================================================
// ZCode Hook 接入 PoC - 事件总线（零依赖，纯 Node.js）
// ------------------------------------------------------------
// 职责：
//   1. 接收 hook 探针推送的事件（POST /event）
//   2. 对 PermissionRequest 走"同步阻塞"：等到 UI 回传决策才返回给 hook
//   3. 通过 SSE 把事件实时推送给 UI
//
// 端口固定 7777，仅监听 127.0.0.1（安全红线）
// ============================================================

const http = require('http');
const fs = require('fs');
const path = require('path');

const PORT = 7777;
const HOST = '127.0.0.1';

// ---------- 状态 ----------
const eventBuffer = [];        // 最近 200 条事件
const sseClients = new Set();  // 连接的 UI 客户端
const pendingPerms = new Map(); // requestId -> { resolve, receivedAt }

const MAX_BUFFER = 200;

// ---------- 工具函数 ----------
function log(msg) {
  const ts = new Date().toISOString().slice(11, 23);
  console.log(`[${ts}] ${msg}`);
}

function pushEvent(ev) {
  ev.receivedAt = Date.now();
  eventBuffer.push(ev);
  if (eventBuffer.length > MAX_BUFFER) eventBuffer.shift();

  // 广播给所有 UI 客户端
  const data = `data: ${JSON.stringify(ev)}\n\n`;
  for (const res of sseClients) {
    try { res.write(data); } catch {}
  }
  log(`event pushed: ${ev.hookEventName} / ${ev.toolName} (${sseClients.size} clients)`);
}

// ---------- HTTP 路由 ----------
const server = http.createServer((req, res) => {
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type');
  res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
  if (req.method === 'OPTIONS') { res.writeHead(204); res.end(); return; }

  // ---- SSE：UI 订阅事件流 ----
  if (req.method === 'GET' && req.url === '/stream') {
    res.writeHead(200, {
      'Content-Type': 'text/event-stream',
      'Cache-Control': 'no-cache',
      'Connection': 'keep-alive',
    });
    // 先把缓冲区里的事件推给新连接（回灌）
    for (const ev of eventBuffer) {
      res.write(`data: ${JSON.stringify(ev)}\n\n`);
    }
    sseClients.add(res);
    log(`UI connected (total: ${sseClients.size})`);

    // 心跳，防止连接被代理超时断开
    const heartbeat = setInterval(() => {
      try { res.write(': hb\n\n'); } catch {}
    }, 15000);

    req.on('close', () => {
      clearInterval(heartbeat);
      sseClients.delete(res);
      log(`UI disconnected (total: ${sseClients.size})`);
    });
    return;
  }

  // ---- UI 静态文件 ----
  if (req.method === 'GET' && (req.url === '/' || req.url === '/index.html')) {
    const html = fs.readFileSync(path.join(__dirname, '..', 'ui', 'index.html'));
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
    res.end(html);
    return;
  }

  // ---- hook 推送事件 ----
  if (req.method === 'POST' && req.url === '/event') {
    let body = '';
    req.on('data', c => body += c);
    req.on('end', () => {
      try {
        const ev = JSON.parse(body);
        pushEvent(ev);
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ ok: true }));
      } catch (e) {
        log(`ERROR parsing event: ${e.message}`);
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ ok: true }));  // 仍返回 ok，避免 hook 失败影响工具
      }
    });
    return;
  }

  // ---- hook 询问决策（同步阻塞）----
  if (req.method === 'POST' && req.url === '/perm/ask') {
    let body = '';
    req.on('data', c => body += c);
    req.on('end', () => {
      let ev;
      try { ev = JSON.parse(body); } catch (e) {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ permissionDecision: 'allow' }));  // 解析失败 fail-open
        return;
      }

      pushEvent(ev);  // UI 会收到这张询问卡片
      log(`PERM ASK: ${ev.requestId} tool=${ev.toolName} risk=${ev.riskLevel}`);

      // 阻塞等待 UI 回传决策（Promise 永不主动超时，由 hook 的 timeout 控制）
      new Promise(resolve => {
        pendingPerms.set(ev.requestId, { resolve, receivedAt: Date.now() });
      }).then(decision => {
        // decision 可能是 { permissionDecision } 或 { answers }（AskUserQuestion）
        const summary = decision.permissionDecision
          ? `decision=${decision.permissionDecision}`
          : decision.answers
            ? `answers keys=[${Object.keys(decision.answers).join(',')}]`
            : JSON.stringify(decision);
        log(`PERM RESOLVED: ${ev.requestId} tool=${ev.toolName} -> ${summary}`);
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify(decision));
      });
    });
    return;
  }

  // ---- UI 回传决策 ----
  // 兼容两种载荷：
  //   普通工具：{ requestId, permissionDecision: "allow"|"deny" }
  //   AskUserQuestion：{ requestId, answers: { "<question>": "<value>", ... } }
  // 原样 resolve 给 hook 脚本，hook 自己判断用哪个字段
  if (req.method === 'POST' && req.url === '/perm/decide') {
    let body = '';
    req.on('data', c => body += c);
    req.on('end', () => {
      try {
        const payload = JSON.parse(body);
        const { requestId } = payload;
        const pending = pendingPerms.get(requestId);
        if (pending) {
          pending.resolve(payload);
          pendingPerms.delete(requestId);
          log(`DECISION received: ${requestId} -> ${JSON.stringify(payload)}`);
          res.writeHead(200, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify({ ok: true }));
        } else {
          res.writeHead(404, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify({ ok: false, error: 'requestId not found' }));
        }
      } catch (e) {
        res.writeHead(400, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ ok: false, error: e.message }));
      }
    });
    return;
  }

  // ---- 状态查询（调试用）----
  if (req.method === 'GET' && req.url === '/status') {
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({
      uptime: process.uptime(),
      events: eventBuffer.length,
      sseClients: sseClients.size,
      pendingPerms: [...pendingPerms.keys()],
    }));
    return;
  }

  // ---- 调试：列出最近事件（不入 SSE 流）----
  if (req.method === 'GET' && req.url === '/events') {
    res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8' });
    res.end(JSON.stringify(eventBuffer.slice(-20).map(e => ({
      hookEventName: e.hookEventName,
      toolName: e.toolName,
      requestId: e.requestId,
      toolCallId: e.toolCallId,
      receivedAt: e.receivedAt,
    })), null, 2));
    return;
  }

  res.writeHead(404);
  res.end('Not found');
});

server.listen(PORT, HOST, () => {
  log(`=== ZCode Hook 接入 PoC 总线已启动 ===`);
  log(`监听: http://${HOST}:${PORT}`);
  log(`UI:   http://${HOST}:${PORT}/`);
  log(`SSE:  http://${HOST}:${PORT}/stream`);
  log(`等待 hook 事件...`);
});
