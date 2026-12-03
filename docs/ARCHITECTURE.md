# cdp-sup System Architecture 🏗️

This document details the internal design, subsystem decomposition, data flow, concurrency model, and networking mechanics of **`cdp-sup`**.

---

## 🏛️ System Overview

`cdp-sup` is engineered in **Zig** for deterministic memory control, zero runtime overhead, and low latency. It embeds the **QuickJS** C engine to provide dynamic, programmable lifecycle management.

```mermaid
flowchart TD
    subgraph External["External Network"]
        Client["Automation Client\n(Playwright / Puppeteer / AI Agent)"]
    end

    subgraph GatewaySubsystem["Unified Gateway & Bridge (:9220 & Direct Ports)"]
        Httpz["httpz HTTP Server\n(/json/version, /status, /health, /cull)"]
        GuidMap["GuidMap State Store\n(Session GUID -> Upstream Port)"]
        DirectBridges["Direct TCP Bridges\n(:9222, :9223, :9224)"]
        PipeDirect["pipeDirect\n(Bidirectional Streaming Pump)"]
    end

    subgraph ScriptSubsystem["QuickJS Scripting Subsystem"]
        QJS["QuickJS Context\n(config.js / config/)"]
        GlobalHelpers["Global Primitives\n(fetch, env, exec, sleep, fs)"]
        ScriptMutex["script.Mutex\n(Thread-Safe Hook Dispatch)"]
    end

    subgraph BackgroundServices["Background Services"]
        Watchdog["Watchdog Service\n(Polls /json/version every 5s)"]
        Reaper["Reaper & Sentinel Service\n(Polls /json/list every 60s)"]
    end

    subgraph ProcessManager["Process Management"]
        Launcher["Browser Launcher\n(Spawns Chrome / Edge / Brave)"]
        PortAllocator["Dynamic Port Allocator\n(canBindPort Socket Probe)"]
    end

    subgraph BrowserPool["Upstream Chromium Instances"]
        Chrome["Chrome (:9222)"]
        Edge["Edge (:9223)"]
        Brave["Brave (:9224)"]
    end

    Client -->|HTTP / WebSocket| Httpz
    Client -->|Direct Connection| DirectBridges
    Httpz <--> GuidMap
    Httpz -->|Route Query| ScriptMutex
    ScriptMutex <--> QJS
    QJS <--> GlobalHelpers

    Httpz -->|Handshake & Disown| PipeDirect
    DirectBridges -->|Socket Activation| Launcher
    DirectBridges -->|Stream| PipeDirect
    PipeDirect <--> BrowserPool

    Watchdog -->|Health Check| BrowserPool
    Watchdog -->|Auto-Restart| Launcher
    Reaper -->|Tab Hygiene / Sentinel| BrowserPool
    Reaper -->|Challenge Detected| ScriptMutex
    Launcher --> PortAllocator
    Launcher -->|Spawns| BrowserPool
```

---

## 🔄 Interaction & Sequence Flows

### 1. CDP Client Connection & WebSocket Session Routing

When an automation client connects via `connectOverCDP()`, `cdp-sup` routes the initial discovery request, resolves the target browser via QuickJS, records the session GUID, and transparently streams the subsequent WebSocket connection.

```mermaid
sequenceDiagram
    autonumber
    participant Client as Automation Client
    participant Gateway as Unified Gateway (:9220)
    participant QJS as QuickJS Engine (route)
    participant GuidMap as Session Cache (GuidMap)
    participant Chrome as Upstream Browser (:9222)

    Client->>Gateway: GET /json/version?domain=example.com
    Gateway->>QJS: route(ctx) [status: 'new', domain: 'example.com']
    QJS-->>Gateway: Decision: chrome (:9222)
    Gateway->>Chrome: Upstream GET /json/version
    Chrome-->>Gateway: 200 OK {"webSocketDebuggerUrl": "ws://127.0.0.1:9222/devtools/browser/<guid>"}
    Gateway->>GuidMap: put("<guid>", 9222)
    Gateway-->>Client: 200 OK {"webSocketDebuggerUrl": "ws://<HOST_IP>:9220/devtools/browser/<guid>"}

    Note over Client,Gateway: Client initiates WebSocket CDP handshake
    Client->>Gateway: GET /devtools/browser/<guid> [Upgrade: websocket]
    Gateway->>GuidMap: get("<guid>") -> 9222
    Gateway->>Chrome: TCP Connect (127.0.0.1:9222)
    Gateway->>Chrome: Forward Upgrade Request
    Chrome-->>Gateway: 101 Switching Protocols
    Gateway-->>Client: 101 Switching Protocols
    Note over Gateway: Gateway disowns socket from httpz loop & detaches runWsPump thread (active_ws_count++)
    Gateway<<-->>Chrome: Bidirectional Raw TCP Stream (pipeDirect)
    Client<<-->>Gateway: Full Duplex CDP Commands & Events
```

### 2. Autonomous Anti-Bot Challenge & Pool Failover Flow

```mermaid
flowchart TD
    Sweep["Reaper Periodic Sweep (:60s)"] --> ListQuery["Query GET /json/list across pool"]
    ListQuery --> CheckTitles{"Inspect Page Titles\n(Cloudflare, Akamai, DataDome?)"}
    
    CheckTitles -->|No Challenges| Healthy["Maintain Healthy Pool Status"]
    CheckTitles -->|Challenge Detected| Sentinel["Sentinel Detects Challenge Title"]
    
    Sentinel --> DispatchHook["Invoke QuickJS: on_challenge(ctx)"]
    DispatchHook --> Decision{"Hook Return Value"}
    
    Decision -->|"failover"| SetFlag["Mark Browser Status: challenge_detected = true"]
    Decision -->|"notify_only"| AlertOnly["Trigger Webhook / Telegram Alert Only"]
    Decision -->|"ignore"| NoAction["Do Nothing"]

    SetFlag --> IncomingReq["Next Client Request: GET /json/version"]
    IncomingReq --> RouteFailover["Invoke QuickJS: route(ctx)\n[status: 'failover', failed: 'chrome', reason: 'challenge']"]
    RouteFailover --> Reroute["Select Alternate Healthy Browser (Edge / Brave)"]
    Reroute --> ReturnAlt["Serve Request from Alternate Instance"]
```

---

## 🧩 Subsystem Breakdown

### 1. Gateway & TCP Bridge (`src/bridge.zig`, `src/net_util.zig`)
The gateway subsystem provides high-throughput network multiplexing between external clients and internal browser processes.

- **Unified HTTP & WebSocket Gateway (`src/status.zig`)**:
  - Powered by the native Zig `httpz` HTTP engine.
  - Intercepts `/json/version`, `/json`, `/json/list`, `/json/new`, `/json/activate/:id`, `/json/close/:id`, `/json/protocol`, `/devtools/browser/:id`, `/devtools/page/new`, and `/devtools/page/:id`.
  - Returns Chrome-compliant `/devtools/browser/<guid>` from `GET /json/version` unconditionally across all HTTP `User-Agent`s with zero unintended tab mutations (`?target=page` opt-in retained).
  - Supports first-class ephemeral page WebSockets at `/devtools/page/new`: allocates an isolated tab via `PUT /json/new`, tracks it in `GuidMap`, and auto-closes it via `/json/close/:id` on disconnect (unless `?keep=1` is passed).
  - Translates `GET`/`POST`/`PUT /json/new` to upstream `PUT /json/new` and strips gateway routing params (`?domain=`, `?session=`).
  - Rewrites both `webSocketDebuggerUrl` (`ws://127.0.0.1:<PORT>/`) and `devtoolsFrontendUrl` (`ws=127.0.0.1:<PORT>/`) to `<HOST_IP>:9220` and lazily resolves target IDs across multi-browser pools (`resolveTargetPort`).
  - Verifies live `launcher.isBrowserHealthy()` during strategy fallback routing so stale health states never cause `502` errors.
  - Detaches each upgraded WebSocket session into a dedicated `runWsPump` thread (tracking `active_ws_count` atomically on `BrowserStatus`) so `httpz` worker threads are never pinned.
- **Session State Cache (`GuidMap`)**:
  - Thread-safe mapping of browser session GUIDs to their corresponding backend TCP ports (`StringHashMap(u16)` protected by `script.Mutex`).
  - Ensures all subsequent page openings, DOM evaluations, and screenshot captures within that session remain pinned to the correct browser instance.
- **Direct 1:1 Port Bridges (`BridgeServer`)**:
  - Each browser instance has an independent TCP bridge listening on its designated public port (e.g. `9222`, `9223`, `9224`).
  - When an incoming connection arrives, the bridge verifies process health via `launcher.ensureRunning` (**on-demand socket activation**) before forwarding bytes.
- **Zero-Copy Stream Piping (`pipeDirect`)**:
  - Bidirectional byte pump connecting client and upstream sockets.
  - Implements graceful TCP half-close (`shutdown(fd, SD_SEND)` / `shutdown(fd, SHUT_WR)`) so WebSockets terminate cleanly without hanging connections.
  - Optimized for Windows (`ws2_32`) and POSIX (`std.posix`) streaming.

### 2. Process Lifecycle & Launcher (`src/launcher.zig`)
The launcher is responsible for executing browser binaries, generating profile paths, synthesizing CLI flags, and monitoring startup health.

- **Cross-Platform Process Spawning & Zombie Prevention**:
  - Uses `std.process.spawn` via `main.io` to launch browsers in detached processes (Windows `DETACHED_PROCESS` / `CREATE_BREAKAWAY_FROM_JOB`, POSIX detached processes).
  - On POSIX platforms, spawns a lightweight background reaper thread (`reapChildThread`) calling `child.wait()` so exited browser processes never linger as `<defunct>` zombies.
- **Flag Synthesis**:
  - Automatically synthesizes core CDP flags:
    ```bash
    --remote-debugging-port=<PORT>
    --remote-debugging-address=127.0.0.1
    --remote-allow-origins=*
    --user-data-dir=<RESOLVED_PROFILE_PATH>
    --no-first-run
    --no-default-browser-check
    --disable-blink-features=AutomationControlled
    about:blank
    ```
- **Profile Directory Resolution**:
  - Resolves relative profile paths (e.g. `./data/chrome`) to canonical paths, automatically creating the parent directory structure with `mkdir(0755)`.
- **Pre-Launch Hook (`init_browser`)**:
  - Queries QuickJS prior to spawning, allowing dynamic injection of custom proxy flags, user-agent overrides, or crash recovery safe-mode flags.
- **Startup Health Probing**:
  - Loops for up to 12 seconds (probing `/json/version` every 200ms) until the browser is confirmed healthy and accepting TCP connections.

### 3. Scripting Engine (`src/script.zig`)
The scripting engine embeds the lightweight QuickJS C library, compiling directly into the binary without external runtime requirements.

- **In-Memory Sandboxed Execution**:
  - Allocates a dedicated `JSRuntime` and `JSContext`.
  - Embedded defaults (`@embedFile("default_config.js")`) ensure `cdp-sup` operates immediately out of the box with zero external configuration files.
- **Cross-Thread Mutex & StackTop Guard (`lockJs()`)**:
  - A lightweight blocking OS mutex (`src/sync.zig`: Win32 `SRWLOCK` / POSIX `pthread_mutex_t`) synchronizes access to QuickJS across concurrent `httpz` worker threads, the watchdog loop, and tab reaper sweeps.
  - Because `httpz` worker threads and background services have distinct OS call stacks, `lockJs()` calls `JS_UpdateStackTop(self.rt)` immediately upon acquiring the mutex and logs caught QuickJS exceptions cleanly.
- **Host Utility Primitives**:
  - `console.log`, `console.warn`, `console.error`: Bridges JavaScript logging directly to stdout/stderr.
  - `env(key)` / `process.env[key]`: Host OS environment variable access.
  - `sleep(ms)`: Synchronous millisecond sleep.
  - `fetch(url, options)`: Built-in HTTP client supporting synchronous requests and fire-and-forget asynchronous background worker threads (`{ async: true }`).
  - `exec(cmd, args)`: Spawns host system binaries and returns `{ exit_code, ok }`.
  - `fs.existsSync(path)` / `fileExists(path)`: Fast synchronous file existence checks.
  - `process.platform` ('win32' | 'linux' | 'darwin') & `process.arch` ('x64' | 'arm64').

### 4. Dynamic Port & Network Allocator (`src/net_util.zig`, `src/config.zig`)
Eliminates port collision risks by dynamically probing and allocating local socket bindings.

- **Live Socket Probe (`canBindPort`)**:
  - Creates a temporary TCP stream socket, applies `SO_REUSEADDR`, and attempts to bind to the candidate address/port.
  - Returns `true` if bind succeeds (port is free), `false` if occupied.
- **Sequential Port Hunt (`findNextAvailablePort`)**:
  - Beginning at `base_port` (default `9222`), scans sequentially up to 100 ports until an available, bindable port is secured.
- **Topology Finalization (`applyAndFinalize` / `finalizeTopology`)**:
  - Evaluates the `configure(cfg)` hook chain, enforces CLI precedence (`CLI > configure() > defaults`), validates supervisor settings, and assigns guaranteed non-overlapping ports skipping `status_port` and pinned ports.

### 5. Health Watchdog & Sentinel (`src/watchdog.zig`)
The watchdog service ensures high availability and protects against unrecoverable crash loops.

- **Background Health Loop**:
  - Runs in a dedicated background thread, polling `/json/version` on all enabled browsers at a configurable interval (default: 5 seconds).
- **Crash-Loop Backoff & Cooldown**:
  - Tracks consecutive failure counts (`consecutive_failures`).
  - If failures exceed `max_consecutive_failures` (default: 3), the browser enters a cooldown state for `cooldown_seconds` (default: 60s) before further restart attempts are permitted.
  - Automatically resets failure counters once a browser responds successfully.

### 6. Tab Reaper & Hygiene Service (`src/reaper.zig`)
Maintains browser health by eliminating memory leaks caused by abandoned tabs.

- **Target Sweep**:
  - Inspects `/json/list` per browser every 30 seconds (`tracked_tabs` scoped per `BrowserStatus`), reclaiming extra blank tabs (`blank_tab_grace_seconds = 30`) and orphaned non-blank tabs when idle (`orphan_tab_grace_seconds = 60`).
- **Blank Tab Identification**:
  - Identifies target pages where URL is `about:blank` or `chrome://newtab/`.
- **Anchor Tab & Minimum Tab Guards (`canReapBlankTab`)**:
  - Checks both `page_count > keep_minimum_tabs` (default: 1) and `blank_page_count > 1` for blank targets. Chromium processes exit if their last open tab closes; keeping at least one anchor `about:blank` tab prevents closing client tabs from killing the browser.
- **Idle Browser Cull Guards (`shouldCullIdleBrowser`)**:
  - When `--idle-timeout` or `GET/POST /cull` runs without `force=true`, browsers are culled only when `active_ws_count == 0` for `idle_timeout_seconds` (default `300`s, tracking both Gateway WS and 1:1 Bridge connections).
- **QuickJS Delegation**:
  - Calls `should_reap(ctx)` with `tab.is_blank` and `can_reap` to decide blank-tab cleanup.
- **Anti-Bot Inspection**:
  - Evaluates page titles against known challenge signatures: *"Just a moment..."*, *"Cloudflare"*, *"Access Denied"*, *"Pardon Our Interruption"*, *"Verify you are human"*.
  - Calls `on_challenge(ctx)` for autonomous handling.

### 7. Observability & Status Gateway (`src/status.zig`)
Provides operational visibility into the browser pool.

- **`/health`**: Returns HTTP 200 `OK`.
- **`/status`**: Returns JSON payload:
  ```json
  {
    "service": "cdp-sup",
    "status": "ok",
    "uptime_seconds": 360,
    "lan_ip": "127.0.0.1",
    "gateway_port": 9220,
    "browsers_count": 3,
    "browsers": [
      {
        "name": "chrome",
        "listen_port": 9222,
        "target_port": 9222,
        "healthy": true,
        "in_cooldown": false,
        "tab_count": 2,
        "active_ws_count": 0,
        "challenge_detected": false,
        "product": "Chrome/157.0.8103.39",
        "user_agent": "Mozilla/5.0..."
      }
    ]
  }
  ```
- **`/cull` (alias `/sleep`)**: `GET` or `POST` endpoint to reclaim idle browsers (`?browser=name`, `?force=true`, `?idle_seconds=N`), respecting active WebSocket and non-blank tab guards unless `force=true`.
- **`/rotate`**: `GET` or `POST` endpoint to stop and cycle a browser instance (`?browser=name` optional).
- **`/challenge`** & **`/resolve`**: External challenge reporting (`await_human` hold trigger) and manual resolution/unlock endpoints.
- **`/metrics`**: Prometheus exposition metrics for health, tabs, WebSockets, spawns, culls, and challenges.

---

## 🧵 Concurrency & Threading Model

`cdp-sup` utilizes an efficient hybrid threading model designed for high concurrent throughput with minimal lock contention:

```
┌─────────────────────────────────────────────────────────────┐
│                 Main Supervisor Thread                      │
│             (CLI parsing, setup, sleep loop)                │
└──────┬──────────────────────┬────────────────────────┬──────┘
       │ Spawns               │ Spawns                 │ Spawns
┌──────▼──────┐        ┌──────▼──────┐          ┌──────▼──────┐
│ httpz Server│        │  Watchdog   │          │Tab Reaper & │
│ Thread Pool │        │Loop Thread  │          │Sentinel Loop│
└──────┬──────┘        └─────────────┘          └─────────────┘
       │ Handles incoming connections
┌──────▼──────────────────────────────────────────────────────┐
│ Dynamic Worker Threads (Detached)                            │
│  • WebSocket pipeDirect stream worker (Client -> Upstream)   │
│  • WebSocket pipeDirect stream worker (Upstream -> Client)   │
│  • Async fetch() background worker threads                   │
│  • Per-bridge direct listener accept threads                 │
└─────────────────────────────────────────────────────────────┘
```

### Mutex Safety & Synchronization
1. **Script Mutex (`script.Mutex`)**:
   - QuickJS execution is serialized by a non-re-entrant atomic spin-mutex (`std.atomic.Mutex`), and `lockJs()` invokes `JS_UpdateStackTop(rt)` on entry so arbitrary worker and timer threads execute hooks safely.
2. **Session Map Mutex (`GuidMap.mutex`)**:
   - Protects the session GUID cache during concurrent `/json/version` requests and WebSocket connection upgrades.
3. **Atomic State Flags**:
   - Supervisor lifecycle states (`running`), round-robin counters, and consecutive failure metrics use `std.atomic.Value` for lock-free reads.
