// ==============================================================================
// cdp-sup :: Default Lifecycle Hooks & Dynamic Configuration
// ==============================================================================
// This file can be customized. Run `cdp-sup --init` to generate a copy.
//
// Available Hooks:
//   1. configure_browsers(configured, ctx) - Topology & executable enrichment
//   2. route(ctx)                          - Session routing & automatic failover
//   3. on_challenge(ctx)                   - Anti-bot / CAPTCHA sentinel reaction
//   4. should_reap(ctx)                    - Tab hygiene decision
//   5. init_browser(ctx)                   - Process startup arguments and flags
//   6. test(assert)                        - Custom dry-run validation assertions
//
// Built-in Utilities:
//   - env(key) / process.env[key]  - Access environment variables
//   - sleep(ms)                    - Millisecond delay
//   - fetch(url, options)          - HTTP requests (sync or { async: true })
//   - exec(cmd, args)              - Subprocess execution
//   - console.log/warn/error       - Host-bridged logging
// ==============================================================================

/**
 * 1. ROUTING & FAILOVER HOOK
 *
 * Invoked on every new gateway connection (/json/version, /json/list, devtools WebSocket)
 * or when a previous browser has failed or encountered a challenge.
 *
 * Telemetry metrics (last_active_time, request_count, error_count) and MRU load balancing
 * are managed natively by the Zig core engine.
 *
 * @param {Object} ctx
 * @param {'new'|'failover'} ctx.status - 'new' on first request, 'failover' if previous browser failed
 * @param {Object|null} ctx.failed_browser - The browser that failed (null if status === 'new')
 * @param {'unreachable'|'crash'|'cooldown'|'challenge'|null} ctx.fail_reason
 * @param {Object} ctx.request
 * @param {string|null} ctx.request.domain - Target domain (e.g. from ?domain= or URL)
 * @param {string} ctx.request.client_ip - Client IP address
 * @param {string} ctx.request.path - Request path
 * @param {Array<Object>} ctx.browsers - List of all configured browsers
 *        Each browser: { name: string, target_port: number, is_healthy: boolean, tab_count: number, last_active_time: number, request_count: number, error_count: number }
 * @param {Object} ctx.strategy - Strategy identifiers:
 *        ctx.strategy.least_tabs, ctx.strategy.round_robin, ctx.strategy.first_healthy
 *
 * @returns {Object|string} Target browser object OR strategy name (e.g. 'least_tabs')
 */
function route(ctx) {
  if (!ctx) return 'least_tabs';
  // 1. Failover handling: log and route to an alternate healthy browser if available
  if (ctx.status === 'failover' && ctx.failed_browser && ctx.failed_browser.name) {
    const failedName = ctx.failed_browser.name;
    const domain = (ctx.request && ctx.request.domain) ? ctx.request.domain : 'none';
    const reason = ctx.fail_reason || 'unknown';
    console.log(`[ROUTE-FAILOVER] ${failedName} failed (${reason}), rerouting domain: ${domain}`);

    const browsers = ctx.browsers || [];
    for (let i = 0; i < browsers.length; i++) {
      if (browsers[i].is_healthy && browsers[i].name !== failedName) {
        return browsers[i];
      }
    }
  }

  // 2. Custom Domain Affinity Rules (optional user overrides):
  // if (ctx.request && ctx.request.domain && ctx.request.domain.includes('target-site.com')) {
  //   const browsers = ctx.browsers || [];
  //   for (let i = 0; i < browsers.length; i++) {
  //     if (browsers[i].name === 'brave') return browsers[i];
  //   }
  // }

  // 3. Default Strategy:
  if (ctx.strategy && ctx.strategy.least_tabs) {
    return ctx.strategy.least_tabs;
  }
  return 'least_tabs';
}

/**
 * 2. CHALLENGE SENTINEL HOOK
 *
 * Invoked when anti-bot challenge (Cloudflare, Akamai, DataDome, etc.) is detected in a tab.
 *
 * @param {Object} ctx
 * @param {Object} ctx.browser - The browser object running the tab
 * @param {Object} ctx.tab - { id: string, url: string, title: string }
 * @param {string} ctx.challenge - 'cloudflare' | 'akamai' | 'datadome' | 'kasada' | 'generic'
 * @param {Array<Object>} ctx.browsers - All configured browsers
 *
 * @returns {'failover'|'notify_only'|'ignore'|{cooldown: number}}
 */
function hasChallengeNotifier() {
  return Boolean((env('GOTIFY_URL') && env('GOTIFY_TOKEN')) || (env('TELEGRAM_BOT_TOKEN') && env('TELEGRAM_CHAT_ID')));
}

function notifyChallenge(ctx) {
  const bName = (ctx && ctx.browser && ctx.browser.name) ? ctx.browser.name : 'browser';
  const kind = (ctx && ctx.challenge) ? ctx.challenge : 'generic';
  const title = (ctx && ctx.tab && ctx.tab.title) ? ctx.tab.title : '';
  const tabUrl = (ctx && ctx.tab && ctx.tab.url) ? ctx.tab.url : '';
  const hostLabel = env('CDP_HOST_LABEL') || 'cdp-sup';
  const uiUrl = env('CDP_UI_URL') || '';
  const pubUrl = (env('CDP_PUBLIC_URL') || '').replace(/\/+$/, '');

  console.log(`[SENTINEL ALERT] ${kind} detected on ${bName}: "${title}"`);
  if ((ctx && ctx.dry_run) || globalThis.__CDP_DRY_RUN || !hasChallengeNotifier()) {
    return;
  }

  const lines = [
    `Host: ${hostLabel}`,
    `Browser: ${bName} (${kind})`,
    title ? `Title: ${title}` : '',
    tabUrl ? `Page: ${tabUrl}` : '',
    uiUrl ? `UI: ${uiUrl}` : '',
    pubUrl ? `Resolve: ${pubUrl}/resolve?browser=${encodeURIComponent(bName)}` : '',
    pubUrl ? `Rotate: ${pubUrl}/rotate?browser=${encodeURIComponent(bName)}&restart=true` : ''
  ].filter(Boolean);
  const bodyText = lines.join('\n');

  const gUrl = env('GOTIFY_URL');
  const gToken = env('GOTIFY_TOKEN');
  if (gUrl && gToken) {
    const sep = gUrl.indexOf('?') >= 0 ? '&' : '?';
    const prio = Number(env('GOTIFY_PRIORITY') || '8');
    fetch(`${gUrl}${sep}token=${gToken}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        title: `[cdp-sup] ${hostLabel}: ${kind} challenge (${bName})`,
        message: bodyText,
        priority: prio,
        extras: { 'client::display': { contentType: 'text/plain' } }
      }),
      async: true
    });
  }

  const tgEnabled = env('TELEGRAM_ENABLED');
  const tgToken = env('TELEGRAM_BOT_TOKEN');
  const tgChat = env('TELEGRAM_CHAT_ID');
  if (tgToken && tgChat && tgEnabled !== 'false') {
    const payload = {
      chat_id: tgChat,
      text: `[cdp-sup] ${hostLabel} - ${kind} challenge\n${bodyText}`,
      disable_web_page_preview: true
    };
    const tgThread = env('TELEGRAM_THREAD_ID');
    if (tgThread) {
      const tid = Number(tgThread);
      if (!Number.isNaN(tid) && tid > 0) payload.message_thread_id = tid;
    }
    fetch(`https://api.telegram.org/bot${tgToken}/sendMessage`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload),
      async: true
    });
  }
}

function on_challenge(ctx) {
  notifyChallenge(ctx);
  const mode = env('CDP_CHALLENGE_MODE') || '';
  const holdSeconds = Number(env('CDP_HOLD_SECONDS') || '900');

  if (mode === 'await_human') {
    return { action: 'await_human', hold_seconds: holdSeconds };
  }
  if (mode === 'notify_only' || mode === 'ignore' || mode === 'failover') {
    return mode;
  }
  if (!(ctx && ctx.dry_run) && !globalThis.__CDP_DRY_RUN && (hasChallengeNotifier() || env('CDP_UI_URL'))) {
    return { action: 'await_human', hold_seconds: holdSeconds };
  }
  return 'failover';
}

function on_challenge_resolved(ctx) {
  const bName = (ctx && ctx.browser && ctx.browser.name) ? ctx.browser.name : 'browser';
  const hostLabel = env('CDP_HOST_LABEL') || 'cdp-sup';
  console.log(`[SENTINEL RESOLVED] ${bName} challenge cleared on ${hostLabel}`);
}

/**
 * 3. TAB HYGIENE HOOK
 *
 * Invoked during tab cleanup sweeps to determine if a specific tab should be closed.
 *
 * @param {Object} ctx
 * @param {Object} ctx.tab - { id: string, url: string, title: string, is_blank: boolean, is_orphan: boolean, age_seconds: number }
 * @param {Object} ctx.browser - { name: string, tab_count: number, active_ws_count: number }
 * @param {boolean} ctx.can_reap - False if closing this tab violates keep_minimum_tabs
 *
 * @returns {boolean} True to close the tab via CDP, false to keep it open
 */
function should_reap(ctx) {
  // Guard: Protect minimum required tab count
  if (!ctx || !ctx.can_reap) {
    return false;
  }

  // Close blank tabs and orphaned non-blank tabs left idle with no active client
  if (ctx.tab && (ctx.tab.is_blank || ctx.tab.is_orphan)) {
    return true;
  }

  return false;
}

/**
 * Browser Discovery Helper
 *
 * Locates installed browser executables across Windows, macOS, and Linux
 * using standard directory paths and fs.existsSync().
 *
 * @param {string} name - 'chrome', 'edge', or 'brave'
 * @returns {string|null} Full path to executable or null
 */
function findBrowser(name) {
  const platform = (typeof process !== 'undefined' && process.platform) || 'win32';
  const target = (name || '').toLowerCase();

  // 1. Direct environment variable overrides (e.g. CHROME_PATH, EDGE_PATH, BRAVE_PATH)
  const envKey = `${target.toUpperCase()}_PATH`;
  if (process.env && process.env[envKey]) {
    const custom = process.env[envKey];
    if (typeof fs !== 'undefined' && fs.existsSync && fs.existsSync(custom)) return custom;
    if (typeof fileExists === 'function' && fileExists(custom)) return custom;
  }

  const winProgFiles = (process.env && process.env.ProgramFiles) || 'C:\\Program Files';
  const winProgFilesX86 = (process.env && process.env['ProgramFiles(x86)']) || 'C:\\Program Files (x86)';
  const winLocalApp = (process.env && process.env.LOCALAPPDATA) || '';
  const winUserProf = (process.env && process.env.USERPROFILE) || '';

  const registry = {
    chrome: {
      win32: [
        winProgFiles + '\\Google\\Chrome\\Application\\chrome.exe',
        winProgFilesX86 + '\\Google\\Chrome\\Application\\chrome.exe',
        winLocalApp + '\\Google\\Chrome\\Application\\chrome.exe',
      ],
      darwin: [
        '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
      ],
      linux: [
        '/usr/bin/google-chrome',
        '/usr/bin/google-chrome-stable',
        '/usr/bin/chromium',
        '/usr/bin/chromium-browser',
      ],
    },
    edge: {
      win32: [
        winProgFilesX86 + '\\Microsoft\\Edge\\Application\\msedge.exe',
        winProgFiles + '\\Microsoft\\Edge\\Application\\msedge.exe',
      ],
      darwin: [
        '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
      ],
      linux: [
        '/usr/bin/microsoft-edge',
        '/usr/bin/microsoft-edge-stable',
      ],
    },
    brave: {
      win32: [
        winProgFiles + '\\BraveSoftware\\Brave-Browser\\Application\\brave.exe',
        winLocalApp + '\\BraveSoftware\\Brave-Browser\\Application\\brave.exe',
      ],
      darwin: [
        '/Applications/Brave Browser.app/Contents/MacOS/Brave Browser',
      ],
      linux: [
        '/usr/bin/brave-browser',
        '/usr/bin/brave',
      ],
    },
    chromium: {
      win32: [
        winLocalApp + '\\Chromium\\Application\\chrome.exe',
        winProgFiles + '\\Chromium\\Application\\chrome.exe',
      ],
      darwin: [
        '/Applications/Chromium.app/Contents/MacOS/Chromium',
      ],
      linux: [
        '/usr/bin/chromium',
        '/usr/bin/chromium-browser',
        '/snap/bin/chromium',
      ],
    },
    vivaldi: {
      win32: [
        winLocalApp + '\\Vivaldi\\Application\\vivaldi.exe',
        winProgFiles + '\\Vivaldi\\Application\\vivaldi.exe',
      ],
      darwin: [
        '/Applications/Vivaldi.app/Contents/MacOS/Vivaldi',
      ],
      linux: [
        '/usr/bin/vivaldi',
        '/usr/bin/vivaldi-stable',
      ],
    },
    opera: {
      win32: [
        winLocalApp + '\\Programs\\Opera\\launcher.exe',
        winLocalApp + '\\Programs\\Opera GX\\launcher.exe',
        winProgFiles + '\\Opera\\launcher.exe',
      ],
      darwin: [
        '/Applications/Opera.app/Contents/MacOS/Opera',
        '/Applications/Opera GX.app/Contents/MacOS/Opera',
      ],
      linux: [
        '/usr/bin/opera',
      ],
    },
    arc: {
      win32: [
        winLocalApp + '\\Arc\\Arc.exe',
        winLocalApp + '\\Programs\\Arc\\Arc.exe',
      ],
      darwin: [
        '/Applications/Arc.app/Contents/MacOS/Arc',
      ],
      linux: [],
    },
    thorium: {
      win32: [
        winLocalApp + '\\Thorium\\Application\\thorium.exe',
        winProgFiles + '\\Thorium\\Application\\thorium.exe',
      ],
      darwin: [
        '/Applications/Thorium.app/Contents/MacOS/Thorium',
      ],
      linux: [
        '/usr/bin/thorium-browser',
        '/usr/bin/thorium',
      ],
    },
  };

  const candidates = (registry[target] && registry[target][platform]) || [];
  for (let i = 0; i < candidates.length; i++) {
    if (typeof fs !== 'undefined' && fs.existsSync && fs.existsSync(candidates[i])) {
      return candidates[i];
    }
    if (typeof fileExists === 'function' && fileExists(candidates[i])) {
      return candidates[i];
    }
  }

  return null;
}

/**
 * 0. BROWSER TOPOLOGY & ENRICHMENT HOOK
 *
 * Invoked on startup to finalize the browser inventory.
 * Receives any browsers defined in config.json and host context (base_port, bind_address, lan_ip).
 *
 * Default behavior:
 *   - If config.json specified browsers: enrich 'auto' executables, keep them, do not add extra.
 *   - If zero-config (no browsers configured): discover and register all installed browsers.
 *
 * @param {Array<Object>} configured - Configured browsers from config.json (or [] if none)
 * @param {Object} ctx - { base_port: number, bind_address: string, lan_ip: string }
 * @returns {Array<Object>} Final list of browser objects
 */
function configure_browsers(configured, ctx) {
  // Case 1: config.json already defined browsers -> enrich and respect them
  if (Array.isArray(configured) && configured.length > 0) {
    return configured.map(b => {
      const exe = (b.executable && b.executable !== 'auto') ? b.executable : findBrowser(b.name);
      return {
        name: b.name,
        target_port: b.target_port || 0,
        executable: exe || 'auto',
        user_data_dir: b.user_data_dir || `./data/${b.name}`,
        flags: b.flags || [
          '--disable-blink-features=AutomationControlled',
          '--no-first-run',
          '--no-default-browser-check'
        ],
        enabled: b.enabled !== false
      };
    });
  }

  // Case 2: Zero-config mode -> discover all installed browsers on this host
  const supported = ['chrome', 'edge', 'brave', 'chromium', 'vivaldi', 'opera', 'arc', 'thorium'];
  const discovered = [];

  for (let i = 0; i < supported.length; i++) {
    const name = supported[i];
    const exe = findBrowser(name);
    if (exe) {
      discovered.push({
        name: name,
        target_port: 0, // Auto-allocated sequentially from base_port
        executable: exe,
        user_data_dir: `./data/${name}`,
        flags: [
          '--disable-blink-features=AutomationControlled',
          '--no-first-run',
          '--no-default-browser-check'
        ],
        enabled: true
      });
    }
  }

  // Fallback if none found on host: default placeholder Chrome
  if (discovered.length === 0) {
    discovered.push({
      name: 'chrome',
      target_port: 0,
      executable: 'auto',
      user_data_dir: './data/chrome',
      flags: ['--no-first-run', '--no-default-browser-check'],
      enabled: true
    });
  }

  return discovered;
}

/**
 * 4. OPTIONAL RUNTIME SPAWN HOOK
 *
 * Invoked right before an actual browser process is spawned or auto-restarted.
 * Only needed for dynamic runtime adjustments (e.g. crash recovery safe-mode).
 *
 * @param {Object} ctx
 * @param {string} ctx.browser - 'chrome', 'edge', 'brave', etc.
 * @param {number} ctx.target_port - Remote debugging port (e.g. 9222)
 * @param {string} ctx.user_data_dir - Profile path
 * @param {boolean} ctx.is_restart - True if restarting after crash
 *
 * @returns {Object|Array<string>|void} Optional overrides for this spawn event
 */
function init_browser(ctx) {
  if (ctx && ctx.is_restart) {
    console.warn(`[SUPERVISOR] Safe-restarting crashed ${ctx.browser}...`);
  }
  return {
    flags: [
      '--disable-blink-features=AutomationControlled',
      '--no-first-run',
      '--no-default-browser-check'
    ]
  };
}

// Backward-compatibility alias
function on_launch(ctx) {
  return init_browser(ctx);
}

/**
 * 5. OPTIONAL UNIT TESTS
 *
 * Executed when running: `cdp-sup --test`
 *
 * @param {Object} assert
 * @param {Function} assert.ok(condition, message)
 * @param {Function} assert.equal(actual, expected, message)
 * @param {Function} assert.notEqual(actual, expected, message)
 */
function test(assert) {
  // Test 1: Default routing returns least_tabs strategy (native engine handles MRU & tab distribution)
  const defaultDecision = route({
    status: 'new',
    request: { domain: null, client_ip: '127.0.0.1' },
    browsers: [
      { name: 'browser_a', target_port: 10001, is_healthy: true, tab_count: 1, last_active_time: 100 },
      { name: 'browser_b', target_port: 10002, is_healthy: true, tab_count: 0, last_active_time: 200 },
    ],
    strategy: { least_tabs: 'least_tabs', round_robin: 'round_robin' },
  });
  assert.equal(defaultDecision, 'least_tabs', 'default route must return least_tabs strategy');

  // Test 2: Failover bypasses failed browser
  const failoverDecision = route({
    status: 'failover',
    failed_browser: { name: 'browser_a' },
    fail_reason: 'challenge',
    request: { domain: null, client_ip: '127.0.0.1' },
    browsers: [
      { name: 'browser_a', target_port: 10001, is_healthy: true, tab_count: 0 },
      { name: 'browser_b', target_port: 10002, is_healthy: true, tab_count: 0 },
    ],
    strategy: { least_tabs: 'least_tabs', round_robin: 'round_robin' },
  });
  assert.notEqual(failoverDecision.name, 'browser_a', 'failover must not select failed browser');

  // Test 3: Safety guard protects last tab & reaps idle orphan tabs
  const keepLastTab = should_reap({
    tab: { title: 'about:blank', is_blank: true, is_orphan: false },
    can_reap: false,
  });
  assert.equal(keepLastTab, false, 'should_reap must protect last tab when can_reap is false');

  const reapOrphanTab = should_reap({
    tab: { url: 'https://example.com', is_blank: false, is_orphan: true, age_seconds: 90 },
    can_reap: true,
  });
  assert.equal(reapOrphanTab, true, 'should_reap must reap idle orphan tabs when can_reap is true');

  // Test 4: Sentinel triggers failover on bot challenge
  const challengeAction = on_challenge({
    browser: { name: 'browser_a' },
    tab: { title: 'Security Check', url: '' },
    challenge: 'cloudflare',
  });
  assert.equal(challengeAction, 'failover', 'on_challenge must return failover for cloudflare');

  // Test 5: Built-in runtime helpers
  assert.equal(typeof env, 'function', 'env must be a function');
  assert.equal(typeof sleep, 'function', 'sleep must be a function');
  assert.equal(typeof fetch, 'function', 'fetch must be a function');
  assert.equal(typeof exec, 'function', 'exec must be a function');
  assert.equal(typeof process.env, 'object', 'process.env must be an object');

  // Test 6: Node-standard host APIs & browser discovery
  assert.equal(typeof process.platform, 'string', 'process.platform must be string');
  assert.equal(typeof process.arch, 'string', 'process.arch must be string');
  assert.equal(typeof fs.existsSync, 'function', 'fs.existsSync must be function');
  assert.equal(typeof fileExists, 'function', 'fileExists must be function');
  assert.equal(typeof findBrowser, 'function', 'findBrowser must be function');
  assert.equal(typeof configure_browsers, 'function', 'configure_browsers must be function');
  assert.equal(typeof init_browser, 'function', 'init_browser must be function');

  // Test 7: configure_browsers combining static config and discovery
  const zeroConfig = configure_browsers([], { base_port: 9222 });
  assert.ok(Array.isArray(zeroConfig) && zeroConfig.length >= 1, 'zero-config must return at least 1 browser');

  const withConfig = configure_browsers([{ name: 'custom', target_port: 9999, executable: 'auto' }], { base_port: 9222 });
  assert.equal(withConfig.length, 1, 'configured browsers must not be augmented with unconfigured browsers by default');
  assert.equal(withConfig[0].name, 'custom', 'configured browser name must match');
}
