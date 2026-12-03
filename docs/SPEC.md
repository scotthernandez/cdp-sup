# `cdp-sup` Specification

`cdp-sup` is a single-binary Zig + QuickJS supervisor and reverse-proxy gateway that manages a host-local pool of Chromium-family browsers behind a unified Chrome DevTools Protocol (CDP) endpoint (`:9220`).

---

## 1. Configuration

`cdp-sup` uses a **JavaScript-only** configuration model driven by QuickJS (`config.js` or a directory of `*.js` files).

### 1.1 CLI Options

All flags are parsed in full before executing any mode (`--init`, `--test`, or daemon startup), so flag order does not matter. Unknown flags, missing option values, and non-integer `--idle-timeout` values exit non-zero with a CLI error.

| Flag | Default | Behavior |
| :--- | :--- | :--- |
| `-c, --config <PATH>` | `./config.js` | Single `.js` file (≤256 KiB) or top-level directory of `*.js` files (each ≤256 KiB). Falls back to embedded defaults if missing/unreadable; JS syntax or runtime errors abort startup. |
| `-b, --bind <IP>` | `0.0.0.0` | IPv4 bind address for the gateway; also sets `lan_ip`. Overrides `configure().bind_address` / `lan_ip`. |
| `-l, --log-file <PATH>` | *(none)* | Appends UTF-8 `[<unix_ts>]` `std.log` output (including QuickJS `console.log`/`warn`/`error` and `[CONFIG]` messages) to `<PATH>`. Overrides `configure().log_file`. |
| `-e, --env-file <PATH>` | *(none)* | Loads additional `KEY=VALUE` environment variables (≤128 KiB). |
| `--idle-timeout <SEC>` | `300` | Auto-cull threshold in seconds for idle managed browsers (`0` disables). Overrides `configure().watchdog.idle_timeout_seconds`. |
| `--init` | — | Writes the default `config.js` to `./config.js` and exits. Refuses to overwrite an existing `config.js` unless `--force` is also passed. |
| `--force` | `false` | Allows `--init` to overwrite an existing `./config.js`. |
| `--test [PATH]` | `./config.js` *(or `--config`)* | Dry-run validates hooks (mocks `fetch()`) and runs optional `test(assert)`; exits non-zero on failure. |
| `-h, --help` | — | Prints CLI usage and exits. |

### 1.2 Environment & `.env` Loading

- **Resolution precedence** (highest to lowest): Host OS environment (`getenv`) > `--env-file` > `<config_dir>/.env` > `./.env`.
- Supports `export KEY=VALUE`, single/double-quoted values, and unquoted ` #` inline comments.
- **Built-in variables**:
  - Binary overrides: `<NAME_UPPER>_PATH` (e.g., `CHROME_PATH`, `EDGE_PATH`, `BRAVE_PATH`, `CHROMIUM_PATH`, `VIVALDI_PATH`, `OPERA_PATH`, `ARC_PATH`, `THORIUM_PATH`).
  - Challenge & notifier controls: `CDP_CHALLENGE_MODE` (`await_human` | `notify_only` | `ignore` | `failover`), `CDP_HOLD_SECONDS` (`900`), `CDP_HOST_LABEL` (`cdp-sup`), `CDP_UI_URL`, `CDP_PUBLIC_URL`, `GOTIFY_URL`, `GOTIFY_TOKEN`, `GOTIFY_PRIORITY` (`8`), `TELEGRAM_ENABLED` (disabled only when `'false'`), `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID`, `TELEGRAM_THREAD_ID`.

### 1.3 QuickJS Runtime, Prelude & Lifecycle Hooks

- **Directory loading & chaining**: Top-level `*.js` files are sorted lexicographically by byte order and evaluated sequentially file-by-file in a shared global QuickJS context (preserving exact `filename:line` error locations). Each file (and any file imported via `load(path)`, ≤512 KiB) may define `configure(cfg)` and/or `test(assert)`, which are captured at evaluation time and executed in load order as chains. Defining deprecated `configure_browsers` or `on_launch` is a hard error (`DeprecatedHookConfigureBrowsers` / `DeprecatedHookOnLaunch`).
- **Prelude globals**: `console.{log,warn,error}`, `env(key)`, `process.{env,platform,arch}`, `sleep(ms)`, `fetch(url, opts)` (sync or `{ async: true }`, supporting `method`, `body`, and arbitrary `headers` map), `exec(cmd, args)` → `{ exit_code, ok }`, `fs.existsSync(p)` / `fileExists(p)`, `load(path)`, `findBrowser(name)` (8 engines: `chrome`, `edge`, `brave`, `chromium`, `vivaldi`, `opera`, `arc`, `thorium`), `discoverBrowsers()`, `hasChallengeNotifier()`, `notifyChallenge(ctx)`.
- **Hooks**:

| Hook | Inputs | Return Contract | Fallback if Missing / Throws |
| :--- | :--- | :--- | :--- |
| `configure(cfg)` *(chainable)* | `{ bind_address, lan_ip, status_port, base_port, log_file, watchdog, reaper, browsers }` | Partial `{ bind_address?, lan_ip?, status_port?, base_port?, log_file?, watchdog?, reaper?, browsers? }` (nested `watchdog`/`reaper` merge key-by-key across the chain; `browsers[]` entries are enriched and replace `cfg.browsers`) | Missing `configure()` or omitted `browsers` falls back to `discoverBrowsers()`; invalid values fail startup |
| `route(ctx)` | `{ status, failed_browser, fail_reason, request: { domain, client_ip, path }, browsers[], strategy }` | Browser object (with `target_port > 0`) or `'least_tabs' \| 'round_robin' \| 'first_healthy'` | `'least_tabs'` |
| `on_challenge(ctx)` | `{ browser: { name, target_port }, tab: { id, title, url }, browsers[], challenge, dry_run }` | `'failover' \| 'notify_only' \| 'ignore' \| 'await_human'` or `{ action, hold_seconds?, cooldown? }` or `{ cooldown }` | `'failover'` |
| `on_challenge_resolved(ctx)` | `{ browser: { name, target_port }, previous_title }` | `void` (skipped in dry-run) | No-op |
| `should_reap(ctx)` | `{ tab: { id, url, title, is_blank, is_orphan, age_seconds }, browser: { name, tab_count, active_ws_count }, can_reap }` | `boolean` | `can_reap && (is_blank \|\| is_orphan)` |
| `init_browser(ctx)` | `{ browser, browser_name, target_port, user_data_dir, is_restart }` | `{ executable?, user_data_dir?, flags? \| args? }` or `string[]` | `{}` (uses default flags) |
| `test(assert)` *(chainable)* | `{ ok, equal, notEqual }` | `void` (every chained `test()` runs in order; throwing fails `--test`) | Skipped |

### 1.4 Built-In Runtime Defaults & Precedence

- **Precedence**: `CLI flags (--bind, --idle-timeout, --log-file) > configure(cfg) chain > built-in defaults`. CLI overrides are seeded into `cfg` before `configure(cfg)` runs and re-applied afterward.
- Gateway `status_port = 9220`; dynamic browser `base_port = 9222` (scans up to 100 ports per browser via TCP `bind()`, skipping `status_port` and any explicitly pinned ports; pinning a browser to `status_port` fails with `PortConflictsWithGateway`).
- Watchdog: `enabled = true`, `interval_seconds = 5`, `auto_restart = true`, `max_consecutive_failures = 3`, `cooldown_seconds = 60`, `lazy = true` (plus optional `idle_timeout_seconds`, overridable via `configure()` or `--idle-timeout`).
- Reaper: `enabled = true`, `interval_seconds = 30`, `keep_minimum_tabs = 1`, `blank_tab_grace_seconds = 30`, `orphan_tab_grace_seconds = 60`.
- Positive invariants validated after `configure()`: `status_port`, `base_port`, `watchdog.interval_seconds`, `reaper.interval_seconds`, and `watchdog.max_consecutive_failures` must all be `> 0`.
- Per-browser `target_host = "127.0.0.1"` and `listen_port = target_port` (direct bridge bypassed; all clients connect through `status_port`).

---

## 2. Expected Behavior

### 2.1 Startup, Locking & Adoption

1. Acquires an exclusive lock on `./data/cdp-sup.lock`; exits with `SupervisorAlreadyRunning` if already held.
2. Evaluates JS configuration and runs the `configure(cfg)` chain (resolving `CLI > configure() > defaults`, then opens `cfg.log_file` if set):
   - Aborts immediately with `DeprecatedHookConfigureBrowsers` or `DeprecatedHookOnLaunch` if deprecated hooks are defined.
   - Validates positive supervisor settings (`status_port`, `base_port`, intervals, `max_consecutive_failures` > 0 -> `InvalidConfig`).
   - Rejects empty browser names (`InvalidBrowserName`), duplicate names (`DuplicateBrowserName`), duplicate non-zero `target_port` values (`DuplicateTargetPort`), and `target_port == status_port` (`PortConflictsWithGateway`).
   - Allocates ports for `target_port == 0` via `canBindPort`, skipping `status_port` and all explicitly pinned/already-allocated ports; fails with `NoAvailablePort` if none can bind within 100 attempts.
3. Runs an initial adoption sweep: any enabled browser responding `200` on `/json/version` **and** backed by `<user_data_dir>/cdp-sup.pid` containing a live OS PID is adopted (`desired_running = true`) with zero restarts or tab loss. Stale PID files (dead PID) are deleted.
4. Starts the Watchdog thread (if `watchdog.enabled`), Reaper/Sentinel thread (if `reaper.enabled`), and `httpz` Gateway on `<bind>:<status_port>`.

### 2.2 Process Lifecycle

- **Single-flight locking**: Per-port mutexes serialize concurrent `ensureRunning` and `stopBrowser` calls.
- **Launch (`ensureRunning`)**:
  - Rejects launch (`PortOccupiedByUnmanagedProcess`) if `target_port` already answers `/json/version` without a valid `cdp-sup.pid`.
  - If a live tracked PID exists while the port is unresponsive: refuses duplicate spawn on normal wake (`SupervisedProcessUnresponsive`), or terminates the hung PID before respawning on `is_restart == true` (`SIGTERM` 1.5s → `SIGKILL` 1s on POSIX; `TerminateProcess` 1s on Windows).
  - Recursively creates `user_data_dir` (including `init_browser` overrides) and removes stale POSIX `SingletonLock`/`SingletonSocket`/`SingletonCookie`.
  - Builds deduplicated argv: `--remote-debugging-port=<port>`, `--remote-allow-origins=*`, `--user-data-dir=<dir>`, `init_browser` flags (or `--no-first-run`, `--no-default-browser-check`), `configure()` `flags`, `--remote-debugging-address=127.0.0.1` (unless overridden in `flags`/`extra_args`), anti-discard defaults (`--disable-session-crashed-bubble`, `--disable-backgrounding-occluded-windows`, `--disable-renderer-backgrounding`, `--disable-features=CalculateNativeWinOcclusion,IntensiveWakeUpThrottling`), and `about:blank`.
  - Spawns detached (Windows `DETACHED_PROCESS | CREATE_BREAKAWAY_FROM_JOB` with `CommandLineToArgvW`-compliant argument quoting and fallback if breakaway is denied; POSIX detached reaper thread calling `wait()`), writes `cdp-sup.pid`, and polls `/json/version` every 200ms up to 12s; returns `BrowserStartTimeout` if still unreachable.
- **Stop (`stopBrowser`)**:
  - Marks `stopping = true` to block watchdog re-adoption races. Refuses to stop browsers lacking a valid `cdp-sup.pid`.
  - Sends CDP `Browser.close` over WS and polls up to 2.5s for both PID exit and port closure; falls back to `terminateSupervisedPid`.
  - Deletes `cdp-sup.pid` only after the PID exits and only if the file still matches that PID.

### 2.3 Gateway Routing, CDP Proxying & Ephemeral Pages

- **Browser selection (`selectBrowser`)**:
  1. Calls `route(ctx)` (`status: 'new'`, `domain` from `?domain=` or `?session=`, actual `request.path` and formatted `request.client_ip`). Browsers in cooldown are exposed with `is_healthy: false`.
  2. If `route()` returns a browser object with `target_port`: uses it if not in cooldown and `isRoutable` (not `is_unmanaged` + live `/json/version`). Otherwise increments `error_count`, attempts lazy `ensureRunning` (if not in cooldown and not unmanaged), and on failure calls `route(ctx)` again with `status: 'failover'` (`fail_reason`: `'challenge'`, `'cooldown'`, or `'unreachable'`).
  3. Strategy selection across healthy, non-cooldown, non-unmanaged browsers (honoring `failover` or initial `route()` strategy return):
     - `'least_tabs'` *(default)*: lowest `tab_count`, tie-breaking by highest `last_active_time` (MRU).
     - `'round_robin'`: cycles sequentially across eligible healthy browsers using an atomic counter.
     - `'first_healthy'`: selects the first eligible healthy browser in configured order.
  4. Cold start: launches the first enabled, non-cooldown, non-unmanaged browser via `ensureRunning`. Returns `503` if none succeed.
- **CDP HTTP endpoints** (all rewrite `ws://` and `ws=` `127.0.0.1`/`localhost:<port>` URLs to the gateway `Host` and add `Access-Control-Allow-Origin: *`):
  - `GET /json/version`: Proxies `/json/version`, caches browser GUID in `GuidMap`. Always returns `/devtools/browser/<guid>` regardless of `User-Agent`; `?target=page` opts into returning/creating a `/devtools/page/<id>` target.
  - `GET /json`, `GET /json/list`: Proxies `/json/list` from the selected browser and indexes target IDs in `GuidMap`.
  - `GET|POST|PUT /json/new`: Always sent upstream as `PUT /json/new`. Strips `domain=`/`session=` hints; `?url=<target>` forwards as `/json/new?<target>`; non-gateway queries forward verbatim.
  - `GET|PUT /json/activate/:id`, `GET|POST|PUT /json/close/:id`: Resolves `:id` via `GuidMap` (with lazy backend scan on miss, skipping `is_unmanaged` and disabled backends and evicting unmanaged cache hits); `/json/close/:id` evicts `:id` on `200`.
  - `GET /json/protocol`: Proxies upstream `/json/protocol`.
- **CDP WebSocket endpoints**:
  - `/devtools/browser/:id`, `/devtools/page/:id`: Resolves `:id` via `GuidMap` (or lazy scan across managed backends), forwards upgrade headers (`Sec-WebSocket-{Key,Version,Protocol,Extensions}`), disowns the `httpz` socket, and pumps bidirectionally in detached `runWsPump` threads while tracking `active_ws_count` and `last_active_time`.
  - `/devtools/page/new`: Selects a browser (`?domain=`/`?session=`), opens a new tab via `PUT /json/new?<url|about:blank>`, proxies WS to `/devtools/page/<id>`, and **auto-closes** the tab on disconnect or upgrade failure unless `?keep=1|true` or `?ephemeral=0|false`.

### 2.4 Control & Observability Endpoints

All string values in JSON and Prometheus outputs are properly escaped.

| Endpoint | Methods | Behavior |
| :--- | :--- | :--- |
| `/health` | `GET` | Returns `200 OK` (`text/plain`). |
| `/status`, `/` | `GET` | JSON pool snapshot (`uptime_seconds`, `lan_ip`, `gateway_port`, per-browser `pid`, `healthy`, `in_cooldown`, `awaiting_human`, `human_hold_remaining_seconds`, `tab_count`, `active_ws_count`, `challenge_detected`, counters, `product`, `user_agent`). |
| `/metrics` | `GET` | Prometheus exposition (`cdp_sup_uptime_seconds` + 10 per-browser gauges/counters). |
| `/blocked`, `/challenges` | `GET` | Self-updating HTML table of all active challenged/blocked tabs across browsers (`?format=json` or `/blocked.json` for JSON). |
| `/cull`, `/sleep` | `GET`, `POST` | Stops idle managed browsers (`?browser=`, `?idle_seconds=`, `?force=true`). Without `force=true`, skips browsers with `tab_count > keep_minimum_tabs`, `non_blank_tab_count > 0`, `active_ws_count > 0`, or active `human_hold`. |
| `/rotate` | `GET`, `POST` | Places `?browser=` (or MRU browser) in cooldown (`?cooldown=<sec>`, default `60`). If `?restart=true`, stops it and prunes `GuidMap`. Immediately selects/wakes the next browser. |
| `/challenge` | `GET`, `POST` | Reports an external challenge (`?browser=`, `?tab_id=`, `?challenge=`/`?reason=`, `?title=`, `?url=`) into the sentinel pipeline. |
| `/resolve` | `GET`, `POST` | Clears `challenge_detected`, `human_hold_until`, and watchdog cooldown for `?browser=` (or all), invoking `on_challenge_resolved`. |

### 2.5 Watchdog

- Sweeps every `5s`. Never launches dormant (`desired_running == false`) browsers in lazy mode.
- Healthy + adoptable + not stopping → clears `consecutive_failures` / `cooldown_until` and sets `desired_running = true`.
- Unhealthy while `desired_running == true` and not in cooldown → increments `consecutive_failures`:
  - Failure `1` while tracked PID is still alive (`max_consecutive_failures > 2`) → defers restart to next sweep.
  - Failure `>= 3` → enters `60s` cooldown without restarting; once cooldown expires, resets `consecutive_failures = 0`.
  - Otherwise calls `ensureRunning(..., is_restart = true)`.

### 2.6 Tab Hygiene Reaper, Idle Culling & Challenge Sentinel

Runs every `30s` per enabled, owned browser:

- **Challenge Sentinel**: Scans `type == "page"` targets case-insensitively against challenge title/URL patterns and classifies `'datadome'`, `'cloudflare'`, `'perimeterx'`, `'akamai'`, `'kasada'`, `'recaptcha'`, or `'generic'`. Deduplicates alerts per `(tab_id || url || "__external__")` for `600s` (deduped hits return `notify_only`). Passes `ctx.browsers` to `on_challenge(ctx)`.
  - `await_human`: sets `human_hold_until = now + hold_seconds` (default `900s`), focuses tab via `/json/activate/:id`, blocks orphan reaping and idle culling, and cools down the browser when pool size `> 1`.
  - `failover`: places browser in `60s` cooldown and closes matching challenged tabs (opening an `about:blank` anchor first if needed).
  - `cooldown`: places browser in cooldown for `N` seconds.
  - Auto-clears and calls `on_challenge_resolved` on the first sweep with no challenged tabs.
- **Blank-tab reaping**: Blank URLs are `""`, `about:blank`, `{chrome,edge,brave}://newtab[/]`. Eligible (`can_reap`) when `page_count > keep_minimum_tabs (1)`, `blank_page_count > 1`, and `age >= 30s`; closes only if `should_reap(ctx)` returns `true`.
- **Orphan-tab reaping**: For non-blank tabs, `idle_since` starts when `active_ws_count == 0` (and no active human hold) and resets whenever a WS/hold is active. At `idle_age >= 60s`, opens an `about:blank` anchor if `blank_page_count == 0 || page_count <= keep_minimum_tabs`, then closes if `should_reap(ctx) && can_reap`.
- **Background idle culling**: If `idle_timeout_seconds > 0`, `is_healthy`, `active_ws_count == 0`, `non_blank_tab_count == 0`, `tab_count <= keep_minimum_tabs`, not in `human_hold`, and `now - last_active_time >= idle_timeout_seconds`, clears `desired_running`, stops the browser, increments `cull_count`, and marks it dormant.

### 2.7 Shutdown

- Handles `SIGINT`/`SIGTERM` (POSIX) and console control events (Windows): stops the HTTP server, signals background loops to exit, and releases `./data/cdp-sup.lock`.
- **Does not terminate supervised browsers** so a subsequent `cdp-sup` start can re-adopt them via `cdp-sup.pid`.

---

## 3. Unmanaged Behavior & Non-Goals

### 3.1 Unmanaged Resources (Explicit Ownership Boundaries)

- **Foreign / personal browsers**: Any browser listening on a `target_port` without a matching live-PID `cdp-sup.pid` is flagged `is_unmanaged = true`. `cdp-sup` will not adopt it, route gateway traffic or target lookups to it, bridge to it, reap its tabs, or stop it (`PortOccupiedByUnmanagedProcess`, warning rate-limited to once per `600s`/port).
- **Direct browser-port clients**: By default, browsers bind `--remote-debugging-address=127.0.0.1`. Local clients connecting directly to `target_port` instead of `:9220` (or remote clients if overridden to `0.0.0.0`) bypass gateway accounting (`active_ws_count`, `last_active_time`, `request_count`), so their tabs may be reaped as orphans after `60s` and the browser may be idle-culled once tabs close.
- **Non-`page` targets**: Service workers, extensions, iframes, webviews, and DevTools targets are ignored by tab counting, reaping, and challenge scanning.
- **Browser child process trees**: Fallback termination signals only the root PID in `cdp-sup.pid`; orphaned renderer/GPU subprocesses left behind after a hard kill are unmanaged.
- **Supervisor exit**: Running managed browsers persist indefinitely after `cdp-sup` exits unless explicitly culled (`/cull?force=true`).

### 3.2 Operational Constraints & Non-Goals

- **Transport security & clustering**: No TLS, authentication, authorization, CSRF protection, IPv6 gateway binding (`parseIpv4` / `AF_INET` only), remote-host proxying, or multi-node state sync. Management endpoints (`/cull`, `/rotate`, `/resolve`, `/challenge`) accept `GET` (for clickable webhook actions) and return `Access-Control-Allow-Origin: *`.
- **No hot-reload**: Changes to `config.js` or `.env` require restarting `cdp-sup` (running browsers are re-adopted in `<50ms` with zero tab loss).
- **Single-browser `/json/list`**: Returns targets from only the single browser selected by `selectBrowser()`, matching upstream Chromium `devtools_http_handler` semantics for CDP clients.
- **PID recycling**: `isPidAlive` checks PID existence (`kill(pid, 0)` / `STILL_ACTIVE`) without inspecting executable identity or process start time.
- **Per-port lock slots & cache**: Up to `64` distinct target ports have independent launch lock slots (extra ports alias slot `0`); `GuidMap` clears on reaching `4096` entries.
- **Upstream HTTP proxy & QuickJS serialization**:
  - Upstream HTTP proxy (`http.zig`) sends `Content-Length: 0` (control endpoints ignore POST bodies and read query params), with a `4s` socket timeout and `8 MiB` response cap.
  - All QuickJS hook evaluations share one global mutex—long synchronous `sleep()`, sync `fetch()`, or `exec()` calls block other routing/reaper hook calls; `fetch()` caps response bodies at `64 KiB`; `exec()` runs without a timeout and discards stdout/stderr; directory loading concatenates files into one global lexical scope.
- **Windows ANSI API**: Process launching uses Win32 `CreateProcessA` / `GetFullPathNameA` with `CommandLineToArgvW` quoting rules (non-ASCII paths require UTF-8/active-codepage compatibility).
