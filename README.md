# cdp-sup

**`cdp-sup`** is a lightweight, zero-dependency Chrome DevTools Protocol (CDP) browser pool supervisor, reverse-proxy gateway, and QuickJS programmable router written in Zig.

---

## Architecture in 60 Seconds

`cdp-sup` compiles QuickJS and `httpz` directly into a single native executable (<5 MB, zero external Node.js or Python runtime dependencies):

```mermaid
flowchart TD
    Client["Automation Client\n(Playwright / Puppeteer / CDP Agent)"]

    subgraph Supervisor["cdp-sup Native Supervisor (:9220)"]
        Gateway["Unified Gateway Router\n(HTTP & Detached WS Pump)"]
        QuickJS["QuickJS Scripting Engine\n(Dynamic Hooks & Config)"]
        Watchdog["Process Watchdog\n(Health & Auto-Recovery)"]
        Reaper["Tab Hygiene Reaper\n(Blank Tab & Idle Reclamation)"]
        Sentinel["Challenge Sentinel\n(Anti-Bot Title Detection)"]
    end

    subgraph BrowserPool["Managed Browser Pool"]
        Chrome["Chrome / Chromium\n(127.0.0.1:9222)"]
        Edge["Microsoft Edge\n(127.0.0.1:9223)"]
        Brave["Brave Browser\n(127.0.0.1:9224)"]
    end

    Client -->|CDP HTTP / WS| Gateway
    Gateway <-->|Mutex + StackTop| QuickJS
    Gateway -->|pipeDirect / Socket Activation| Chrome
    Gateway -->|pipeDirect / Socket Activation| Edge
    Gateway -->|pipeDirect / Socket Activation| Brave
    Watchdog -.->|Probe / Cooldown / Reap| BrowserPool
    Reaper -.->|Anchor Guard + Idle Cull| BrowserPool
    Sentinel -.->|Inspect Tab Titles| BrowserPool
```

### Key Capabilities

1. **Unified Gateway Router (`:9220`)**:
   - Single CDP entry point (`http://127.0.0.1:9220/json/version`) with domain/session affinity (`?domain=`, `?session=`) and least-tabs or round-robin routing.
   - Automatic health checks and failover across configured browsers.
   - Detached WebSocket bidirectional pumps (`runWsPump`) with TCP half-close so long-lived CDP sessions never pin HTTP worker threads.
2. **Client Target Negotiation**:
   - Requests with `Playwright` or `Puppeteer` User-Agent headers automatically receive a `/devtools/browser/<guid>` target.
   - Direct CDP scripts and agents receive a `/devtools/page/<id>` target (auto-opening one if needed).
   - Override explicitly anytime via `?target=browser` or `?target=page`.
3. **Zero-Config Discovery & Dynamic Ports**:
   - Automatically discovers Chromium-family browsers across Windows, Linux, and macOS, or loads custom JS config (`config.js` or an alphanumerically sorted directory).
   - Probes port availability via live socket binding checks (`canBindPort`).
4. **Resilient Lifecycle & Tab Hygiene**:
   - Watchdog polls `/json/version` every 5s with crash-loop cooldown protection; a POSIX child-reaper thread prevents `<defunct>` zombies on Linux/macOS.
   - Tab reaper closes extra `about:blank` / newtab pages and orphaned non-blank tabs left idle with no active client (`orphan_tab_grace_seconds = 60`), while preserving an anchor `about:blank` tab (`blank_page_count > 1`).
   - Idle-timeout browser culling guards against killing active WS or 1:1 bridge sessions (`active_ws_count == 0` required; default `300`s).
   - Launches serialize per target port (single-flight lock) and inject anti-background-discard flags.
5. **Process Adoption Safety**:
   - Managed instances are tracked via isolated `./data/<name>/cdp-sup.pid` files. Restarting `cdp-sup` re-adopts managed browsers without disrupting active tabs and never touches personal/unmanaged browser processes.

---

## Building from Source

Requires **Zig 0.17+**.

```bash
# Build ReleaseSafe native binary (outputs ./zig-out/bin/cdp-sup)
zig build -Doptimize=ReleaseSafe

# Cross-compile for Windows x86_64 or static Linux musl
zig build -Dtarget=x86_64-windows -Doptimize=ReleaseSafe
zig build -Dtarget=x86_64-linux-musl -Doptimize=ReleaseSafe

# Build & run all native Zig unit tests
zig build build-test && ./zig-out/bin/test
# Or run via the Zig test runner:
zig build test --summary all
```

---

## Quick Start & CLI Reference

```bash
# Start in zero-config auto-discovery mode
cdp-sup

# Generate an editable starter config.js in the current directory
cdp-sup --init

# Load a specific config file or modular config directory
cdp-sup --config config.js
cdp-sup --config ./config/

# Bind to a specific interface and auto-cull idle browsers after 5 minutes
cdp-sup --config ./config/ --bind 192.168.1.X --idle-timeout 300

# Validate config and run QuickJS hook self-tests without launching browsers
cdp-sup --test
cdp-sup --test ./examples/modular_config
```

Supported flags (from [`src/main.zig`](src/main.zig)):

| Flag | Description |
| :--- | :--- |
| `-c, --config <PATH>` | Path to `config.js` or a modular configuration directory (default: `./config.js`). |
| `-b, --bind <IP>` | IP address to bind bridges and the gateway (default: `0.0.0.0`). |
| `--idle-timeout <SEC>` | Auto-cull idle browsers after `SEC` seconds (default: `300`, `0` = disabled). |
| `--init`, `--init-rules` | Generate default `config.js` in the current directory. |
| `--test`, `--test-rules [PATH]` | Validate and dry-run configuration (default: `./config.js`). |
| `-h, --help` | Print CLI help information. |

---

## Deployment Topologies

### 1. Local Workstation (Windows / macOS / Linux)
Run `cdp-sup` directly or register it at Windows logon via Task Scheduler:

```powershell
# Register scheduled task and start immediately in background
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\register_task.ps1 -StartNow

# Unregister at any time
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\unregister_task.ps1
```

### 2. Headless Linux Server / Container
Launch alongside a virtual display (`Xvfb`) or inside a container exposing `:9220` and optional direct bridge ports. Binding to `0.0.0.0` with injected `--remote-allow-origins=*` lets remote Playwright/CDP clients connect over the LAN without WebSocket `403` errors.

---

## HTTP & WebSocket Endpoints

| Endpoint | Method / Protocol | Description |
| :--- | :--- | :--- |
| `/health` | `GET` | Lightweight health probe (returns `200 OK`). |
| `/status`, `/` | `GET` | JSON status report (`uptime_seconds`, `healthy`, `in_cooldown`, `tab_count`, `active_ws_count`, `challenge_detected`, `product`, `user_agent`). |
| `/cull`, `/sleep` | `POST` / `GET` | Culls idle browsers on demand (`?browser=<name>`, `?force=true`, `?idle_seconds=300`). Respects active WS and non-blank tab guards unless `force=true`. |
| `/rotate` | `POST` / `GET` | Stops and rotates a browser instance (`?browser=<name>` optional). |
| `/json/version` | `GET` | Gateway browser metadata & rewritten `webSocketDebuggerUrl` (`?domain=`, `?session=`, `?target=browser\|page`). |
| `/json`, `/json/list` | `GET` | Proxies `/json/list` with gateway WebSocket URLs. |
| `/json/new` | `GET` / `PUT` | Opens a new tab on the selected browser and indexes its target ID. |
| `/json/activate/:id` | `GET` / `PUT` | Brings target `:id` to foreground. |
| `/json/close/:id` | `GET` / `POST` / `PUT` | Closes target `:id`. |
| `/json/protocol` | `GET` | Proxies DevTools protocol schema JSON. |
| `/devtools/browser/:id` | `WebSocket` | Stateful CDP browser-level WebSocket bridge. |
| `/devtools/page/:id` | `WebSocket` | Stateful CDP page-level WebSocket bridge. |
| `http://<HOST_IP>:<BROWSER_PORT>` | `HTTP / WS` | Direct 1:1 transparent TCP bridge per browser (with on-demand launch). |

---

## Testing & Verification

- **46 Native Zig Unit Tests**: Cover configuration topology, socket piping, HTTP parsing, QuickJS cross-thread stack-top updates, watchdog cooldowns, blank-tab anchor protection, and active WebSocket idle-cull guards. Every exported module is analyzed at compile time via `std.testing.refAllDecls(@This())` in [`src/root.zig`](src/root.zig).
- **CLI Dry-Run Validation (`--test`)**:
  ```bash
  ./zig-out/bin/cdp-sup --test
  ./zig-out/bin/cdp-sup --test ./examples/modular_config
  ```

---

## Documentation Guide

| Document | Contents |
| :--- | :--- |
| **[docs/GOALS.md](docs/GOALS.md)** | Project vision, problem statement, core architectural goals, and non-goals. |
| **[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)** | Subsystems, Gateway/WS pumping internals, watchdog/reaper mechanics, and threading model. |
| **[docs/CONFIGURATION_AND_HOOKS.md](docs/CONFIGURATION_AND_HOOKS.md)** | JS configuration loading (`config.js`, directories, `load()`), lifecycle hooks, and host APIs. |
| **[docs/FRAMEWORK_EXAMPLES.md](docs/FRAMEWORK_EXAMPLES.md)** | Copy-paste client examples for Playwright (Python/Node), Puppeteer, Selenium, and raw HTTP/WS. |
| **[docs/TESTING_AND_VALIDATION.md](docs/TESTING_AND_VALIDATION.md)** | CLI `--test` runner, native Zig unit suite details, and CI/CD templates. |
| **[docs/README.md](docs/README.md)** | Quick documentation index inside `docs/`. |

---

## License

MIT — see [LICENSE](LICENSE).
