import assert from 'node:assert/strict';
import http from 'node:http';
import { chromium } from 'playwright-core';
import puppeteer from 'puppeteer-core';
import WebSocket from 'ws';

const GATEWAY_URL = (process.argv[2] || 'http://127.0.0.1:9220').replace(/\/+$/, '');
const FIXTURE_HOST = process.env.CDP_FIXTURE_HOST || '127.0.0.1';
const SKIP_CULL = process.env.CDP_SKIP_CULL === '1';

function toWsBase(httpUrl) {
  return httpUrl.replace(/^https:\/\//i, 'wss://').replace(/^http:\/\//i, 'ws://');
}

function httpReq(urlStr, { method = 'GET', headers = {} } = {}) {
  return new Promise((resolve, reject) => {
    const u = new URL(urlStr);
    const req = http.request(
      {
        hostname: u.hostname,
        port: u.port,
        path: u.pathname + u.search,
        method,
        headers,
      },
      (res) => {
        const chunks = [];
        res.on('data', (c) => chunks.push(c));
        res.on('end', () => {
          resolve({
            status: res.statusCode || 0,
            headers: res.headers,
            body: Buffer.concat(chunks).toString('utf8'),
          });
        });
      },
    );
    req.on('error', reject);
    req.end();
  });
}

async function httpJson(urlStr, opts = {}) {
  const res = await httpReq(urlStr, opts);
  assert.equal(res.status, 200, `Expected HTTP 200 from ${urlStr}, got ${res.status}: ${res.body}`);
  return { res, json: JSON.parse(res.body) };
}

function createCdpClient(wsUrl, headers = {}) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(wsUrl, { headers });
    let nextId = 1;
    const pending = new Map();
    const listeners = new Map();
    let settled = false;

    ws.once('open', () => {
      settled = true;
      resolve({
        ws,
        send(method, params = {}, sessionId = undefined) {
          const id = nextId++;
          const payload = sessionId ? { id, method, params, sessionId } : { id, method, params };
          return new Promise((res, rej) => {
            const timer = setTimeout(() => {
              pending.delete(id);
              rej(new Error(`CDP timeout on ${method}`));
            }, 10000);
            pending.set(id, {
              resolve: (v) => {
                clearTimeout(timer);
                res(v);
              },
              reject: (e) => {
                clearTimeout(timer);
                rej(e);
              },
            });
            ws.send(JSON.stringify(payload));
          });
        },
        on(method, fn) {
          if (!listeners.has(method)) listeners.set(method, new Set());
          listeners.get(method).add(fn);
        },
        async close() {
          if (ws.readyState === WebSocket.CLOSED) return;
          await new Promise((res) => {
            ws.once('close', res);
            ws.close();
          });
        },
      });
    });

    ws.on('message', (data) => {
      const msg = JSON.parse(data.toString('utf8'));
      if (msg.id && pending.has(msg.id)) {
        const p = pending.get(msg.id);
        pending.delete(msg.id);
        if (msg.error) {
          const err = new Error(`CDP error ${msg.error.code}: ${msg.error.message}`);
          err.code = msg.error.code;
          p.reject(err);
        } else {
          p.resolve(msg.result);
        }
        return;
      }
      if (msg.method && listeners.has(msg.method)) {
        for (const fn of listeners.get(msg.method)) fn(msg.params, msg.sessionId);
      }
    });

    ws.once('error', (err) => {
      if (!settled) {
        settled = true;
        reject(err);
      }
    });
  });
}

async function pollUntil(fn, timeoutMs = 6000, intervalMs = 100, label = 'condition') {
  const deadline = Date.now() + timeoutMs;
  let lastErr;
  while (Date.now() < deadline) {
    try {
      const val = await fn();
      if (val) return val;
    } catch (e) {
      lastErr = e;
    }
    await new Promise((r) => setTimeout(r, intervalMs));
  }
  throw new Error(`Timed out waiting for ${label}${lastErr ? `: ${lastErr.message}` : ''}`);
}

function startFixtureServer() {
  const server = http.createServer((req, res) => {
    if (req.url === '/popup.html') {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      res.end('<!doctype html><html><head><title>Compliance Popup</title></head><body><h1>Popup OK</h1></body></html>');
      return;
    }
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
    res.end(
      '<!doctype html><html><head><title>CDP Compliance Fixture</title></head>' +
        '<body><h1>Fixture Ready</h1>' +
        '<a id="open-popup" href="/popup.html" target="_blank">Open Popup</a>' +
        '</body></html>',
    );
  });
  return new Promise((resolve) => {
    server.listen(0, '0.0.0.0', () => {
      const addr = server.address();
      resolve({
        server,
        baseUrl: `http://${FIXTURE_HOST}:${addr.port}`,
        close: () => new Promise((r) => server.close(r)),
      });
    });
  });
}

async function main() {
  const gwUrl = new URL(GATEWAY_URL);
  const wsBase = toWsBase(GATEWAY_URL);
  const fixture = await startFixtureServer();

  try {
    // 1. /health and /status
    const health = await httpReq(`${GATEWAY_URL}/health`);
    assert.equal(health.status, 200);
    assert.equal(health.body.trim(), 'OK');

    const { json: initStatus } = await httpJson(`${GATEWAY_URL}/status`);
    assert.equal(initStatus.service, 'cdp-sup');
    assert.equal(initStatus.status, 'ok');
    assert.ok(Array.isArray(initStatus.browsers) && initStatus.browsers.length >= 1);
    console.log('PASS [1/7] /health & /status baseline');

    // 2. /json/version spec-compliant browser URL across all User-Agents (and side-effect-free)
    const getPageIds = async () => {
      const { json } = await httpJson(`${GATEWAY_URL}/json/list`);
      return json
        .filter((t) => t.type === 'page')
        .map((t) => t.id)
        .sort();
    };
    await pollUntil(async () => {
      const first = await getPageIds();
      if (first.length < 1) return false;
      await new Promise((r) => setTimeout(r, 250));
      const second = await getPageIds();
      return first.length === second.length && first.every((id, idx) => id === second[idx]);
    }, 6000, 150, 'cold-start page target settle');

    const pagesBeforeVer = await getPageIds();
    for (const ua of ['node', 'curl/8.5.0', 'Python-urllib/3.12', 'Playwright/1.50.0']) {
      const { res, json: ver } = await httpJson(`${GATEWAY_URL}/json/version`, {
        headers: { 'User-Agent': ua },
      });
      assert.equal(res.headers['access-control-allow-origin'], '*');
      assert.ok(
        ver.webSocketDebuggerUrl.startsWith(`ws://${gwUrl.host}/devtools/browser/`),
        `UA="${ua}" received non-browser URL: ${ver.webSocketDebuggerUrl}`,
      );
    }
    const pagesAfterVer = await getPageIds();
    assert.deepEqual(pagesAfterVer, pagesBeforeVer, 'GET /json/version must not open tabs');

    const { json: verPageOpt } = await httpJson(`${GATEWAY_URL}/json/version?target=page`, {
      headers: { 'User-Agent': 'curl/8.5.0' },
    });
    assert.ok(
      verPageOpt.webSocketDebuggerUrl.startsWith(`ws://${gwUrl.host}/devtools/page/`),
      `Explicit ?target=page expected /devtools/page/, got ${verPageOpt.webSocketDebuggerUrl}`,
    );
    console.log('PASS [2/7] /json/version spec compliance & ?target=page opt-in');

    // 3. HTTP devtools_http_handler parity
    const { json: jsonShort } = await httpJson(`${GATEWAY_URL}/json`);
    const { json: jsonList } = await httpJson(`${GATEWAY_URL}/json/list`);
    assert.ok(Array.isArray(jsonShort) && Array.isArray(jsonList) && jsonList.length >= 1);
    assert.ok(jsonList[0].webSocketDebuggerUrl.includes(`ws://${gwUrl.host}/devtools/page/`));
    if (jsonList[0].devtoolsFrontendUrl) {
      assert.ok(jsonList[0].devtoolsFrontendUrl.includes(`ws=${gwUrl.host}/devtools/page/`));
    }

    const { json: createdViaGet } = await httpJson(`${GATEWAY_URL}/json/new?about:blank`, { method: 'GET' });
    const { json: createdViaPut } = await httpJson(`${GATEWAY_URL}/json/new?about:blank`, { method: 'PUT' });
    assert.ok(createdViaGet.id && createdViaPut.id && createdViaGet.id !== createdViaPut.id);

    const actRes = await httpReq(`${GATEWAY_URL}/json/activate/${createdViaGet.id}`, { method: 'PUT' });
    assert.equal(actRes.status, 200);

    const closeGet = await httpReq(`${GATEWAY_URL}/json/close/${createdViaGet.id}`, { method: 'GET' });
    const closePut = await httpReq(`${GATEWAY_URL}/json/close/${createdViaPut.id}`, { method: 'PUT' });
    assert.equal(closeGet.status, 200);
    assert.equal(closePut.status, 200);

    const { json: proto } = await httpJson(`${GATEWAY_URL}/json/protocol`);
    assert.ok(Array.isArray(proto.domains) && proto.domains.length > 20, 'Protocol schema looks truncated');
    console.log('PASS [3/7] devtools_http_handler HTTP endpoints (/json/list, GET|PUT /json/new, activate, close, protocol)');

    // 4. Playwright connectOverCDP (navigation, DOM, network events, popup attach)
    const pwBrowser = await chromium.connectOverCDP(GATEWAY_URL);
    try {
      const ctx = pwBrowser.contexts()[0] || (await pwBrowser.newContext());
      const page = await ctx.newPage();
      let seenReq = false;
      page.on('request', (r) => {
        if (r.url().includes('/index.html')) seenReq = true;
      });

      await page.goto(`${fixture.baseUrl}/index.html`, { waitUntil: 'domcontentloaded' });
      assert.equal(await page.title(), 'CDP Compliance Fixture');
      assert.equal(await page.evaluate(() => document.querySelector('h1')?.textContent), 'Fixture Ready');
      assert.ok(seenReq, 'Playwright failed to observe Network request event over gateway');

      const [popup] = await Promise.all([ctx.waitForEvent('page'), page.click('#open-popup')]);
      await popup.waitForLoadState('domcontentloaded');
      assert.equal(await popup.title(), 'Compliance Popup');
      await popup.close();
      await page.close();
    } finally {
      await pwBrowser.close();
    }
    console.log('PASS [4/7] Playwright connectOverCDP + popup + network telemetry');

    // 5. Puppeteer connect({ browserURL }) over Node undici + ws
    const pupBrowser = await puppeteer.connect({
      browserURL: GATEWAY_URL,
      defaultViewport: null,
    });
    try {
      assert.ok(pupBrowser.browserContexts().length >= 1);
      const page = await pupBrowser.newPage();
      await page.goto(`${fixture.baseUrl}/index.html`, { waitUntil: 'domcontentloaded' });
      assert.equal(await page.title(), 'CDP Compliance Fixture');
      assert.equal(await page.evaluate(() => 6 * 7), 42);
      await page.close();
    } finally {
      await pupBrowser.disconnect();
    }
    console.log('PASS [5/7] Puppeteer browserURL (User-Agent: node) compliance');

    // 6. Raw browser-level CDP client (no hijack + Target.attachToTarget flatten sessionId)
    const { json: verRaw } = await httpJson(`${GATEWAY_URL}/json/version`, { headers: { 'User-Agent': 'node' } });
    const rawBrowserClient = await createCdpClient(verRaw.webSocketDebuggerUrl, { 'User-Agent': 'node' });
    try {
      const verInfo = await rawBrowserClient.send('Browser.getVersion');
      assert.ok(verInfo.product && verInfo.protocolVersion);

      let methodNotFoundCode = null;
      try {
        await rawBrowserClient.send('Runtime.evaluate', { expression: '1+1' });
      } catch (e) {
        methodNotFoundCode = e.code;
      }
      assert.equal(
        methodNotFoundCode,
        -32601,
        'Top-level Runtime.evaluate on /devtools/browser/ must return -32601 (browser socket was hijacked!)',
      );

      const { targetId } = await rawBrowserClient.send('Target.createTarget', { url: 'about:blank' });
      const { sessionId } = await rawBrowserClient.send('Target.attachToTarget', { targetId, flatten: true });
      await rawBrowserClient.send('Page.enable', {}, sessionId);
      await rawBrowserClient.send('Runtime.enable', {}, sessionId);
      await rawBrowserClient.send('Page.navigate', { url: `${fixture.baseUrl}/index.html` }, sessionId);

      const title = await pollUntil(async () => {
        const res = await rawBrowserClient.send(
          'Runtime.evaluate',
          { expression: 'document.title', returnByValue: true },
          sessionId,
        );
        return res?.result?.value === 'CDP Compliance Fixture' ? res.result.value : null;
      }, 6000, 100, 'raw flattened CDP navigation');
      assert.equal(title, 'CDP Compliance Fixture');

      await rawBrowserClient.send('Target.closeTarget', { targetId });
    } finally {
      await rawBrowserClient.close();
    }
    console.log('PASS [6/7] Raw browser CDP multiplexing (Target.attachToTarget flatten: true)');

    // 7. Concurrent ephemeral /devtools/page/new agents + auto-cleanup + /cull lazy wake cycle
    const { json: beforeEphemeral } = await httpJson(`${GATEWAY_URL}/json/list`);
    const beforeSet = new Set(beforeEphemeral.map((t) => t.id));

    const agentA = await createCdpClient(`${wsBase}/devtools/page/new`);
    const agentB = await createCdpClient(`${wsBase}/devtools/page/new`);
    try {
      await agentA.send('Page.enable');
      await agentA.send('Runtime.enable');
      await agentB.send('Page.enable');
      await agentB.send('Runtime.enable');

      await agentA.send('Page.navigate', { url: `${fixture.baseUrl}/index.html` });
      await agentB.send('Page.navigate', { url: `${fixture.baseUrl}/popup.html` });

      await pollUntil(async () => {
        const aReady = (await agentA.send('Runtime.evaluate', { expression: 'document.readyState', returnByValue: true }))?.result?.value;
        const bReady = (await agentB.send('Runtime.evaluate', { expression: 'document.readyState', returnByValue: true }))?.result?.value;
        return aReady === 'complete' && bReady === 'complete';
      }, 6000, 100, 'ephemeral pages load');

      await agentA.send('Runtime.evaluate', { expression: 'window.__agentSlot = "alpha"' });
      await agentB.send('Runtime.evaluate', { expression: 'window.__agentSlot = "beta"' });

      const slotA = await agentA.send('Runtime.evaluate', { expression: 'window.__agentSlot', returnByValue: true });
      const slotB = await agentB.send('Runtime.evaluate', { expression: 'window.__agentSlot', returnByValue: true });
      assert.equal(slotA.result.value, 'alpha');
      assert.equal(slotB.result.value, 'beta');

      const { json: midStatus } = await httpJson(`${GATEWAY_URL}/status`);
      const totalWs = midStatus.browsers.reduce((acc, b) => acc + (b.active_ws_count || 0), 0);
      assert.ok(totalWs >= 2, `Expected active_ws_count >= 2 across browsers, got ${totalWs}`);
    } finally {
      await agentA.close();
      await agentB.close();
    }

    await pollUntil(async () => {
      const { json: st } = await httpJson(`${GATEWAY_URL}/status`);
      const totalWs = st.browsers.reduce((acc, b) => acc + (b.active_ws_count || 0), 0);
      if (totalWs !== 0) return false;
      const { json: listNow } = await httpJson(`${GATEWAY_URL}/json/list`);
      const leaked = listNow.filter((t) => t.type === 'page' && !beforeSet.has(t.id));
      return leaked.length === 0;
    }, 6000, 100, 'ephemeral tab auto-cleanup');

    // ?keep=1 preserves the created tab past disconnect
    const keepClient = await createCdpClient(`${wsBase}/devtools/page/new?keep=1`);
    await keepClient.send('Runtime.enable');
    const keepEval = await keepClient.send('Runtime.evaluate', { expression: '10 + 5', returnByValue: true });
    assert.equal(keepEval.result.value, 15);
    await keepClient.close();

    const { json: listAfterKeep } = await httpJson(`${GATEWAY_URL}/json/list`);
    const keptTabs = listAfterKeep.filter((t) => t.type === 'page' && !beforeSet.has(t.id));
    assert.ok(keptTabs.length >= 1, 'Expected ?keep=1 tab to persist after WS close');
    for (const kt of keptTabs) {
      await httpReq(`${GATEWAY_URL}/json/close/${kt.id}`, { method: 'GET' });
    }

    if (!SKIP_CULL) {
      const { json: cullRes } = await httpJson(`${GATEWAY_URL}/cull?force=true`, { method: 'POST' });
      assert.equal(cullRes.status, 'ok');
      assert.ok(cullRes.culled_count >= 1, 'Expected at least 1 culled browser');

      await pollUntil(async () => {
        const { json: st } = await httpJson(`${GATEWAY_URL}/status`);
        return st.browsers.every((b) => b.healthy === false);
      }, 6000, 100, 'all browsers culled');

      const { json: wakeVer } = await httpJson(`${GATEWAY_URL}/json/version`);
      assert.ok(wakeVer.webSocketDebuggerUrl.startsWith(`ws://${gwUrl.host}/devtools/browser/`));
      console.log('PASS [7/7] Concurrent ephemeral /devtools/page/new isolation, auto-close, ?keep=1, & /cull lazy wake');
    } else {
      console.log('PASS [7/7] Concurrent ephemeral /devtools/page/new isolation, auto-close, & ?keep=1 (cull skipped)');
    }

    console.log('\nALL 7 E2E CDP COMPLIANCE CHECKS PASSED');
  } finally {
    await fixture.close();
  }
}

main().catch((err) => {
  console.error('CDP Compliance E2E FAILED:', err);
  process.exit(1);
});
