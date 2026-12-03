# Configuration & Lifecycle Hooks Specification ⚙️

This document serves as the complete reference for configuring **`cdp-sup`**, writing dynamic lifecycle hooks in JavaScript, organizing multi-file rule structures, and utilizing the built-in host runtime APIs.

---

## 📁 Configuration File Loading Model

`cdp-sup` supports flexible configuration loading to suit both simple single-file scripts and enterprise modular setups.

### 1. Single File Loading (`config.js`)
By default, `cdp-sup` searches the current working directory for `config.js`. You can also specify an explicit path using the `--config` flag:

```bash
# Load specific configuration script
cdp-sup --config my_custom_config.js
```

### 2. Modular Directory Loading (`config/`)
For larger architectures, you can point `--config` to a directory containing multiple `.js` files:

```bash
# Load a directory of configuration scripts
cdp-sup --config ./config/
```

When a directory path is passed:
1. `cdp-sup` scans the directory for all files ending in `.js`.
2. Files are sorted in **alphanumeric order** (e.g. `01_topology.js`, `10_routing.js`, `20_sentinel.js`, `99_tests.js`).
3. Each script is evaluated sequentially file-by-file inside the shared QuickJS context (preserving exact `filename:line` error reporting).
4. Functions and variables declared in earlier files remain available to subsequent files, while multiple `configure(cfg)` and `test(assert)` definitions across files (or `load()` imports) are chained in load order.

#### Recommended Directory Layout
```
my-cdp-config/
├── 01_environment.js    # Sets up global variables, API endpoints, tokens
├── 02_topology.js       # Implements configure(cfg) (supervisor settings & browsers)
├── 10_routing.js        # Implements route() and domain rules
├── 20_sentinel.js       # Implements on_challenge() anti-bot reactions
├── 30_reaper.js         # Implements should_reap() tab hygiene logic
├── 40_lifecycle.js      # Implements init_browser() pre-spawn flag overrides
└── 99_tests.js          # Implements test(assert) unit tests (chained)
```

### 3. Explicit Modular Imports via `load(path)`
Within any script, you can dynamically load other JavaScript files using the built-in `load()` helper:

```javascript
// 01_main.js
load('./modules/custom_domains.js');
load('./modules/ai_escalation.js');

function route(ctx) {
  return handleCustomDomainRouting(ctx) || ctx.strategy.least_tabs;
}
```

---

## 📋 The 6 Lifecycle Hooks

```
┌────────────────────────────────────────────────────────────────────────┐
│ 1. SUPERVISOR & TOPOLOGY: configure(cfg)                               │
│    • Fired once on startup before network binding and browser spawning │
│    • Chainable across directory files & load(); CLI flags win last     │
│    • Returns: Partial supervisor & optional browsers[] override object   │
└──────────────────────────────────┬─────────────────────────────────────┘
                                   │
┌──────────────────────────────────▼─────────────────────────────────────┐
│ 2. ROUTING & FAILOVER: route(ctx)                                      │
│    • Fired on every new connection or after a browser failure          │
│    • Inspects ctx.request.domain, tab counts, and health status        │
│    • Returns: Target browser object OR strategy string ('least_tabs')  │
└──────────────────────────────────┬─────────────────────────────────────┘
                                   │
┌──────────────────────────────────▼─────────────────────────────────────┐
│ 3. CHALLENGE SENTINEL: on_challenge(ctx)                               │
│    • Fired when CAPTCHA / Cloudflare blocker is detected in a tab      │
│    • Escalates via webhook or alerts AI solver agent                   │
│    • Returns: 'failover', 'notify_only', or 'ignore'                   │
└──────────────────────────────────┬─────────────────────────────────────┘
                                   │
┌──────────────────────────────────▼─────────────────────────────────────┐
│ 4. TAB HYGIENE REAPER: should_reap(ctx)                                │
│    • Fired during periodic tab sweeps (default every 60s)              │
│    • Built-in ctx.can_reap protects the last tab automatically         │
│    • Returns: boolean (true = close tab via CDP, false = keep open)    │
└──────────────────────────────────┬─────────────────────────────────────┘
                                   │
┌──────────────────────────────────▼─────────────────────────────────────┐
│ 5. PROCESS PRE-SPAWN: init_browser(ctx)                                │
│    • Fired immediately before spawning or restarting a browser process │
│    • Returns: { executable?, user_data_dir?, flags? } or string[]      │
└──────────────────────────────────┬─────────────────────────────────────┘
                                   │
┌──────────────────────────────────▼─────────────────────────────────────┐
│ 6. TEST HARNESS: test(assert)                                          │
│    • Fired during CLI dry-run validation (`cdp-sup --test`)            │
│    • Executes custom unit test assertions in under 50ms                │
└────────────────────────────────────────────────────────────────────────┘
```

---

## 1. Supervisor & Topology: `configure(cfg)`

Invoked on supervisor startup before network binding, port allocation, and process spawning. If multiple modular files (or `load()` imports) define `configure(cfg)`, each runs sequentially, passing the merged configuration forward. Precedence is strictly **`CLI flags > configure(cfg) chain > built-in defaults`**.

> **Deprecated hooks**: Defining removed legacy hooks `configure_browsers` or `on_launch` is a hard error at startup and in `--test`.

### Parameter
- **`cfg`** `(Object)` — Current accumulated supervisor configuration:
  - `cfg.bind_address` `(string)`: Gateway IPv4 bind address (default: `'0.0.0.0'`).
  - `cfg.lan_ip` `(string)`: Informational host LAN IP (default: `'0.0.0.0'`).
  - `cfg.status_port` `(number)`: Unified gateway HTTP/WS port (default: `9220`).
  - `cfg.base_port` `(number)`: Starting port for dynamic browser allocation (default: `9222`).
  - `cfg.log_file` `(string)`: Optional log file path (default: `''`; overridden by `--log-file`).
  - `cfg.watchdog` `(Object)`: `{ enabled, interval_seconds, auto_restart, max_consecutive_failures, cooldown_seconds, idle_timeout_seconds, lazy }`.
  - `cfg.reaper` `(Object)`: `{ enabled, interval_seconds, keep_minimum_tabs, blank_tab_grace_seconds, orphan_tab_grace_seconds }`.
  - `cfg.browsers` `(Array<Object>)`: Current browser pool (`[]` before any link defines one).

### Return Value Schema
Return a **partial Object** containing only the fields you want to override (`watchdog` and `reaper` merge key-by-key across chained `configure()` calls; returning a `browsers` array replaces `cfg.browsers` and enriches each entry; omitting `browsers` across the entire chain falls back to `discoverBrowsers()`):
```javascript
{
  bind_address: '127.0.0.1',
  status_port: 9220,
  base_port: 9222,
  log_file: './data/cdp-sup.log',
  watchdog: { idle_timeout_seconds: 300, lazy: true },
  reaper: { keep_minimum_tabs: 1 },
  browsers: [
    {
      name: 'chrome',                 // string (unique identifier)
      target_port: 0,                 // number (0 = auto-allocate skipping status_port)
      executable: 'auto',             // string (full binary path, or 'auto')
      user_data_dir: './data/chrome', // string (profile directory path)
      flags: [                        // string[] (CLI arguments)
        '--disable-blink-features=AutomationControlled',
        '--no-first-run',
        '--no-default-browser-check'
      ],
      enabled: true                   // boolean (true to launch and supervise)
    }
  ]
}
```

### Example Implementation
```javascript
// 01_supervisor.js — Global tuning & auto-discovered pool
function configure(cfg) {
  const browsers = cfg.browsers.length > 0 ? cfg.browsers : discoverBrowsers();
  return {
    bind_address: '0.0.0.0',
    watchdog: { idle_timeout_seconds: 300, lazy: true },
    reaper: { keep_minimum_tabs: 1 },
    browsers: browsers.map(b => ({
      ...b,
      flags: ['--disable-blink-features=AutomationControlled', '--no-first-run', '--no-default-browser-check']
    }))
  };
}

// 02_overrides.js — Optional chained partial tweak (leaves other watchdog keys intact)
function configure(cfg) {
  return {
    watchdog: { cooldown_seconds: 45 }
  };
}
```

---

## 2. Routing & Failover: `route(ctx)`

Invoked on every incoming connection to the Unified Gateway (`/json/version`, `/json/list`, WebSocket session) and whenever an assigned browser fails health checks or encounters a challenge.

### Parameters (`RouteContext`)
- **`ctx.status`**: `'new'` (initial request) or `'failover'` (previous browser crashed/blocked).
- **`ctx.failed_browser`**: `{ name: string }` (populated only when `ctx.status === 'failover'`, otherwise `null`).
- **`ctx.fail_reason`**: `'unreachable' | 'crash' | 'cooldown' | 'challenge' | null`.
- **`ctx.request`**:
  - `domain`: Target domain string (e.g. `'example.com'`) extracted from `?domain=` query parameter or `null`.
  - `client_ip`: Client IP address string (e.g. `'127.0.0.1'`).
  - `path`: Request path (e.g. `'/json/version'`).
- **`ctx.browsers`**: Array of configured browsers:
  ```javascript
  [
    { name: "chrome", target_port: 9222, is_healthy: true, tab_count: 2 },
    { name: "edge",   target_port: 9223, is_healthy: true, tab_count: 0 },
    { name: "brave",  target_port: 9224, is_healthy: false, tab_count: 0 }
  ]
  ```
- **`ctx.strategy`**: Dictionary of built-in load-balancing strategy strings:
  - `ctx.strategy.least_tabs` (`"least_tabs"`)
  - `ctx.strategy.round_robin` (`"round_robin"`)
  - `ctx.strategy.first_healthy` (`"first_healthy"`)

### Return Values
- Return a **Browser Object** from `ctx.browsers` (e.g. `return b;` or `return ctx.browsers[0];`), OR
- Return a **Strategy String** (e.g. `return ctx.strategy.least_tabs;`).

### Example Implementation
```javascript
function route(ctx) {
  // 1. Log failover events
  if (ctx.status === 'failover' && ctx.failed_browser) {
    console.warn(`[FAILOVER] Browser '${ctx.failed_browser.name}' failed (${ctx.fail_reason}) for domain: ${ctx.request.domain}`);
  }

  // 2. Domain Affinity
  if (ctx.request.domain) {
    const domain = ctx.request.domain.toLowerCase();

    // Route example.com -> Chrome
    if (domain.includes('example.com')) {
      const b = ctx.browsers.find(x => x.name === 'chrome' && x.is_healthy);
      if (b && (!ctx.failed_browser || b.name !== ctx.failed_browser.name)) {
        return b;
      }
    }

    // Route example.org -> Edge
    if (domain.includes('example.org')) {
      const b = ctx.browsers.find(x => x.name === 'edge' && x.is_healthy);
      if (b && (!ctx.failed_browser || b.name !== ctx.failed_browser.name)) {
        return b;
      }
    }
  }

  // 3. Fallback: balance across healthy browsers with least active tabs
  return ctx.strategy.least_tabs;
}
```

---

## 3. Challenge Sentinel: `on_challenge(ctx)`

Fired whenever the sentinel detects anti-bot blocker signatures (Cloudflare *"Just a moment..."*, Akamai *"Access Denied"*, DataDome, PerimeterX, etc.) in active tab titles.

### Parameters (`ChallengeContext`)
- **`ctx.browser`**: `{ name: string, target_port: number }` &rarr; The browser hosting the blocked tab.
- **`ctx.tab`**: `{ id: string, title: string, url: string }` &rarr; Tab metadata.
- **`ctx.challenge`**: `'cloudflare' | 'akamai' | 'datadome' | 'perimeterx' | 'kasada' | 'recaptcha' | 'generic'`.
- **`ctx.browsers`**: Array of all browsers in the pool with health and tab metrics.

### Return Values
- `{ action: 'await_human', hold_seconds: 900 }` (or `'await_human'`): Keeps the challenged tab open and immune to orphan reaping / idle culling for `hold_seconds`, focuses the tab, fails over multi-browser pools during the hold, and auto-resumes (`on_challenge_resolved`) once solved or cleared via `/resolve`.
- `'failover'`: Marks browser as blocked, closes challenged tab, and immediately rotates traffic to another healthy browser.
- `'notify_only'`: Sends webhooks/notifications but keeps routing traffic through this browser.
- `'ignore'`: Discards detection and takes no action.
- `{ cooldown: seconds }`: Places this browser in cooldown for a specified duration.

Built-in Gotify and Telegram dispatch (`notifyChallenge`) reads optional `.env` / environment keys: `GOTIFY_URL`, `GOTIFY_TOKEN`, `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID`, `TELEGRAM_THREAD_ID`, `CDP_UI_URL`, `CDP_PUBLIC_URL`, `CDP_HOST_LABEL`, `CDP_CHALLENGE_MODE`, and `CDP_HOLD_SECONDS`.

### Example: Async AI Escalation + Auto-Failover
```javascript
function on_challenge(ctx) {
  console.log(`[ALERT] Anti-bot challenge (${ctx.challenge}) detected on ${ctx.browser.name}: "${ctx.tab.title}"`);

  // Asynchronously alert Telegram webhook (fire-and-forget, non-blocking)
  const token = env('TELEGRAM_BOT_TOKEN');
  const chatId = env('TELEGRAM_CHAT_ID');
  if (token && chatId) {
    fetch(`https://api.telegram.org/bot${token}/sendMessage`, {
      method: 'POST',
      body: JSON.stringify({
        chat_id: chatId,
        text: `🚨 Challenge detected on ${ctx.browser.name}!\nURL: ${ctx.tab.url}\nTitle: ${ctx.tab.title}`
      }),
      async: true // Runs in detached background thread
    });
  }

  // Reroute future automation requests immediately
  return 'failover';
}
```

---

## 4. Tab Hygiene Reaper: `should_reap(ctx)`

Fired during periodic tab sweeps (default: every 30 seconds) for blank tabs past `blank_tab_grace_seconds` (`30`s) and orphaned non-blank tabs left idle past `orphan_tab_grace_seconds` (`60`s) while `active_ws_count === 0`. Before closing a browser's last active non-blank tab, `cdp-sup` opens a clean `about:blank` anchor tab so Chromium stays alive until idle-culled.

### Parameters (`ReapContext`)
- **`ctx.tab`**: `{ id: string, url: string, title: string, is_blank: boolean, is_orphan: boolean, age_seconds: number }`.
- **`ctx.browser`**: `{ name: string, tab_count: number, active_ws_count: number }`.
- **`ctx.can_reap`**: `boolean` &rarr; **`false`** if closing this tab would violate `keep_minimum_tabs` or the anchor blank-tab guard (`blank_page_count > 1`).

### Return Value
- `true`: Close the tab via CDP (`/json/close/<id>`).
- `false`: Keep the tab open.

### Example Implementation
```javascript
function should_reap(ctx) {
  // Safety guard: Never close tab if it violates minimum/anchor tab protection
  if (!ctx || !ctx.can_reap) {
    return false;
  }

  // Close extra blank tabs and orphaned non-blank tabs left behind by disconnected clients
  if (ctx.tab && (ctx.tab.is_blank || ctx.tab.is_orphan)) {
    return true;
  }

  return false;
}
```

---

## 5. Process Pre-Spawn: `init_browser(ctx)`

Invoked right before a browser process is launched or auto-restarted after a crash.

### Parameters (`LaunchContext`)
- **`ctx.browser` / `ctx.browser_name`**: string (e.g. `'chrome'`, `'edge'`).
- **`ctx.target_port`**: number (allocated remote debugging port, e.g. `9222`).
- **`ctx.user_data_dir`**: string (resolved profile directory path).
- **`ctx.is_restart`**: boolean (`true` if restarting after a crash or failure).

### Return Value
- **`Object`**:
  - `executable` *(string, optional)*: Explicit binary path.
  - `user_data_dir` *(string, optional)*: Custom profile path override.
  - `flags` *(string[], optional)*: CLI flags to append to browser process.
- **`string[]`**: Shorthand array of additional CLI arguments.

### Example Implementation
```javascript
function init_browser(ctx) {
  if (ctx.is_restart) {
    console.warn(`[RECOVERY] Restarting crashed browser instance: ${ctx.browser}...`);
  }

  return {
    flags: [
      '--disable-blink-features=AutomationControlled',
      '--no-first-run',
      '--no-default-browser-check',
      '--window-size=1920,1080'
    ]
  };
}
```

---

## 6. Unit Test Definition: `test(assert)`

Defines automated unit tests executed during `cdp-sup --test`.

### Parameters
- **`assert.ok(condition, message)`**: Verifies truthiness.
- **`assert.equal(actual, expected, message)`**: Verifies strict equality (`===`).
- **`assert.notEqual(actual, expected, message)`**: Verifies strict inequality (`!==`).

### Example Implementation
```javascript
function test(assert) {
  // Test domain affinity routing
  const decision = route({
    status: 'new',
    request: { domain: 'example.com', client_ip: '127.0.0.1' },
    browsers: [
      { name: 'chrome', target_port: 9222, is_healthy: true, tab_count: 0 },
      { name: 'edge', target_port: 9223, is_healthy: true, tab_count: 0 }
    ],
    strategy: { least_tabs: 'least_tabs' }
  });
  assert.equal(decision.name, 'chrome', 'example.com must route to chrome');

  // Test sentinel failover reaction
  const reaction = on_challenge({
    browser: { name: 'chrome' },
    tab: { title: 'Just a moment...', url: 'https://example.com' },
    challenge: 'cloudflare'
  });
  assert.equal(reaction, 'failover', 'cloudflare must trigger failover');
}
```

---

## 🛠️ Built-in Native Host APIs

The embedded QuickJS runtime provides direct access to high-performance native host utilities without external packages:

| API | Signature | Description |
| :--- | :--- | :--- |
| `console.log/warn/error` | `console.log(...args)` | Host-bridged logging (written to stderr and `--log-file`). |
| `env` / `process.env` | `env(key)` / `process.env[key]` | Reads host environment variables. |
| `sleep` | `sleep(ms)` | Synchronous millisecond pause. |
| `fetch` | `fetch(url, [options])` | HTTP client supporting custom `headers`, `method`, `body`, and sync or `{ async: true }` modes. |
| `exec` | `exec(cmd, [args])` | Executes host system binaries; returns `{ exit_code, ok }`. |
| `fs.existsSync` / `fileExists`| `fs.existsSync(path)` | Synchronous file existence check. |
| `process.platform` | `'win32' \| 'linux' \| 'darwin'` | Host operating system identifier. |
| `process.arch` | `'x64' \| 'arm64' \| 'unknown'` | Host CPU architecture identifier. |
| `findBrowser` | `findBrowser(name)` | Probes standard host paths and `<NAME>_PATH` env overrides for a browser (`chrome`, `edge`, `brave`, `chromium`, `vivaldi`, `opera`, `arc`, `thorium`). |
| `discoverBrowsers` | `discoverBrowsers()` | Scans all supported Chromium engines on the host and returns an enriched browser pool array. |
| `load` | `load(path)` | Dynamically loads and evaluates another JS file into scope, chaining any `configure()` / `test()` hooks it defines at the call site. |

### `fetch(url, [options])` Deep-Dive
```javascript
// Synchronous GET with JSON parsing:
const res = fetch('http://127.0.0.1:8000/api/health');
if (res.ok) {
  console.log('Status:', res.json().status);
}

// Fire-and-forget asynchronous POST (non-blocking):
fetch('http://127.0.0.1:8000/api/alert', {
  method: 'POST',
  body: JSON.stringify({ event: 'browser_down', name: 'chrome' }),
  async: true // Spawns detached native worker thread
});
```
