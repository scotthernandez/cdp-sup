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
2. **Spec-Compliant Target Routing & Ephemeral Pages**:
   - `/json/version` always returns a Chrome-compliant `/devtools/browser/<guid>` target regardless of HTTP `User-Agent`, with zero unintended tab mutations (`?target=page` opt-in still available for legacy scripts).
   - Lightweight single-tab agents can connect directly to `ws://<HOST>:9220/devtools/page/new` to get a freshly allocated, isolated tab that auto-closes on WebSocket disconnect (`?keep=1` preserves it).
   - Translates `GET`/`POST`/`PUT /json/new` cleanly to upstream `PUT /json/new` and resolves target IDs across multi-browser pools lazily (`resolveTargetPort`).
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
| `-l, --log-file <PATH>` | Append clean UTF-8 logs directly to `<PATH>`. |
| `-e, --env-file <PATH>` | Load `KEY=VALUE` environment variables (e.g. notification tokens) from `<PATH>`. |
| `--idle-timeout <SEC>` | Auto-cull idle browsers after `SEC` seconds (default: `300`, `0` = disabled). |
| `--init` | Generate default `config.js` in the current directory (pass `--force` to overwrite). |
| `--force` | Allow `--init` to overwrite an existing `config.js`. |
| `--test [PATH]` | Validate and dry-run configuration (default: `./config.js`). |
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
| `/challenge` | `POST` / `GET` | Reports a detected challenge immediately (`?browser=`, `?url=`, `?title=`, `?tab_id=`). |
| `/resolve` | `POST` / `GET` | Clears human-hold challenge locks and cooldown (`?browser=<name>` optional). |
| `/metrics` | `GET` | Prometheus-formatted browser pool counters and gauges. |
| `/json/version` | `GET` | Chrome-compliant browser metadata & gateway `/devtools/browser/<guid>` URL (`?domain=`, `?session=`, optional `?target=page`). |
| `/json`, `/json/list` | `GET` | Proxies `/json/list` with rewritten gateway `ws://` and `devtoolsFrontendUrl` `ws=` URLs. |
| `/json/new` | `GET` / `PUT` / `POST` | Translates to upstream `PUT /json/new`, strips gateway hints (`?domain=`, `?session=`), and indexes target ID. |
| `/json/activate/:id` | `GET` / `PUT` | Brings target `:id` to foreground (lazily resolves across browsers). |
| `/json/close/:id` | `GET` / `POST` / `PUT` | Closes target `:id` across any managed browser. |
| `/json/protocol` | `GET` | Proxies DevTools protocol schema JSON. |
| `/devtools/browser/:id` | `WebSocket` | Stateful CDP browser-level multiplexer WebSocket bridge. |
| `/devtools/page/new` | `WebSocket` | Ephemeral isolated page session: opens a fresh tab on connect and auto-closes it on disconnect (`?keep=1`, `?url=`). |
| `/devtools/page/:id` | `WebSocket` | Stateful CDP page-level WebSocket bridge for an existing target. |
| `http://<HOST_IP>:<BROWSER_PORT>` | `HTTP / WS` | Direct 1:1 transparent TCP bridge per browser (with on-demand launch). |

---

## Testing & Verification

- **74 Native Zig Unit & Tier 1 CDP Conformance Tests**: Cover configuration topology and `configure()`/`test()` chaining, socket piping, HTTP parsing, QuickJS cross-thread stack-top updates, watchdog cooldowns, blank-tab anchor protection, active WebSocket idle-cull guards, and full hermetic `devtools_http_handler` / `/devtools/page/new` conformance in [`src/test_cdp_compliance.zig`](src/test_cdp_compliance.zig). Every exported module is checked via `std.testing.refAllDecls(@This())` in [`src/root.zig`](src/root.zig).
- **Tier 2 Live Multi-Framework E2E Suite (`tests/cdp_compliance_e2e.mjs`)**: Verifies live headless Chromium against Playwright (`connectOverCDP`), Puppeteer (`User-Agent: node` + `browserURL`), raw flattened CDP multiplexing, concurrent `/devtools/page/new` isolation/cleanup, and `/cull` lazy wake cycles in GitHub Actions CI.
- **CLI Dry-Run Validation (`--test`)**:
  ```bash
  ./zig-out/bin/cdp-sup --test
  ./zig-out/bin/cdp-sup --test ./examples/modular_config
  ```

---

## Documentation Guide

| Document | Contents |
| :--- | :--- |
| **[docs/SPEC.md](docs/SPEC.md)** | Concise specification covering configuration, expected behavior, and unmanaged/non-goal boundaries. |
| **[docs/GOALS.md](docs/GOALS.md)** | Project vision, problem statement, core architectural goals, and non-goals. |
| **[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)** | Subsystems, Gateway/WS pumping internals, watchdog/reaper mechanics, and threading model. |
| **[docs/CONFIGURATION_AND_HOOKS.md](docs/CONFIGURATION_AND_HOOKS.md)** | JS configuration loading (`config.js`, directories, `load()`), lifecycle hooks, and host APIs. |
| **[docs/FRAMEWORK_EXAMPLES.md](docs/FRAMEWORK_EXAMPLES.md)** | Copy-paste client examples for Playwright (Python/Node), Puppeteer, Selenium, and raw HTTP/WS. |
| **[docs/TESTING_AND_VALIDATION.md](docs/TESTING_AND_VALIDATION.md)** | CLI `--test` runner, native Zig unit suite details, and CI/CD templates. |
| **[docs/README.md](docs/README.md)** | Quick documentation index inside `docs/`. |

---

## License

MIT — see [LICENSE](LICENSE).
