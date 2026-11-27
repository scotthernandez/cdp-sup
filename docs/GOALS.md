# cdp-sup Project Goals & Vision 🎯

This document outlines the architectural vision, problem statement, core mandates, and non-goals of **`cdp-sup`**. It explains why `cdp-sup` was created, what problems it solves in modern browser automation and AI agent infrastructure, and the core engineering principles governing its design.

---

## 🌍 The Problem Statement

Desktop browsers (Google Chrome, Microsoft Edge, Brave, Chromium) are the standard foundation for modern web scraping, automated testing, and autonomous AI agents. However, operating pools of desktop browsers in production has historically relied on brittle wrapper scripts (Bash, PowerShell, Python, or Node.js). This introduces several critical operational failure modes:

### 1. Port Collisions & Race Conditions
- Scripts spawn Chromium instances with hardcoded or static ports (e.g. `9222`, `9224`).
- Concurrent runs, lingering browser zombie processes, or multiple test workers attempting to bind the same port cause silent startup failures, port collision errors (`EADDRINUSE`), or unintended session interception.

### 2. Tab Leaks & Memory Exhaustion (Zombie Tabs)
- Scraper pipelines and AI agents frequently crash or disconnect abruptly without closing their allocated tabs.
- Chromium instances accumulate hundreds of orphaned `about:blank` or discarded navigation pages over time.
- Memory consumption compounds until the host machine enters swap thrashing or triggers the OS Out-Of-Memory (OOM) killer.

### 3. Anti-Bot Blockers & Single Points of Failure
- Modern anti-bot services (Cloudflare Turnstile, DataDome, PerimeterX, Akamai) dynamically challenge or block browser sessions based on IP, fingerprint, or request rate.
- Traditional scrapers pinned to a single browser instance freeze or crash when hitting a challenge page.
- There is no automated, transparent mechanism to instantly route traffic to an alternate browser instance, place the blocked browser in cooldown, or escalate the challenge to an autonomous solver.

### 4. Tight Coupling & Host Inflexibility
- Scraper client code is often tightly coupled to the exact executable path, operating system paths, and remote debugging parameters of specific browsers.
- Migrating workloads between developer workstations (Windows/macOS) and CI/CD or production servers (Linux) requires maintaining complex environment variable matrices and platform-specific launcher scripts.

### 5. Runtime Bloat of Wrapper Daemons
- Node.js or Python-based supervisor daemons carry significant operational overhead: multi-megabyte runtime installations, hundreds of megabytes of `node_modules` dependencies, long startup latencies, and high baseline memory footprints (100MB+ RSS per supervisor process).

---

## 🎯 The `cdp-sup` Solution

`cdp-sup` solves these challenges by providing a **single, zero-dependency, ultra-lightweight native binary (<5MB)** written in Zig with an embedded QuickJS engine. It serves as an intelligent reverse-proxy gateway and autonomous process supervisor positioned between your automation clients (Playwright, Puppeteer, AI agents) and the underlying browser engines.

```
┌────────────────────────────────────────────────────────┐
│ Automation Clients (Playwright / Puppeteer / AI Agents) │
└───────────────────────────┬────────────────────────────┘
                            │ Single Gateway Endpoint (:9220)
┌───────────────────────────▼────────────────────────────┐
│                       cdp-sup                          │
│                                                        │
│  • Dynamic Topology & Socket Binding Test (canBindPort) │
│  • Unified Reverse Proxy with Automatic Failover       │
│  • Automated Process Lifecycle & Crash-Loop Backoff    │
│  • Periodic Tab Reaper (Reclaims blank tabs safely)    │
│  • Anti-Bot Sentinel with QuickJS Escalation Hooks     │
│  • Embedded QuickJS Scripting (<1ms Execution)         │
└──────┬────────────────────┬────────────────────┬───────┘
       │ :9222              │ :9223              │ :9224
┌──────▼──────┐      ┌──────▼──────┐      ┌──────▼──────┐
│Google Chrome│      │MicrosoftEdge│      │Brave Browser│
└─────────────┘      └─────────────┘      └─────────────┘
```

---

## 🏆 Core Goals

### 1. Zero Hardcoded Paths or Ports in Compiled Binary
- **Full Separation of Code and Topology**: The compiled native Zig binary contains zero hardcoded browser file paths (e.g. `C:\Program Files\...`, `/usr/bin/...`) and zero static debugging ports.
- **Dynamic Topology Synthesis**: Browser topology, ports, profile paths, and startup flags are dynamically configured via a lightweight JavaScript environment (`config.js` or `config/` directory) or automatically discovered at runtime.
- **Port Collision Elimination**: Every port allocation is dynamically verified via live socket binding probes (`canBindPort`). If a port is occupied by another process, `cdp-sup` automatically finds the next sequential available port starting from `base_port` (default: `9222`).

### 2. Ultra-Low Memory & Latency Footprint
- **Minimal Executable Size**: Compiled as a single static native binary under 5MB (including the complete QuickJS C runtime and embedded default rules).
- **Sub-Millisecond Bridge Latency**: High-throughput bidirectional TCP stream piping (`pipeDirect`) introduces near-zero overhead (<0.5ms) for HTTP requests and WebSocket CDP streaming frames.
- **Tiny Resident Memory (RSS)**: Baseline idle footprint is under 15MB RSS, making it suitable for deployment on low-memory edge devices, developer laptops, and dense container hosts.

### 3. Automated Resilience & Autonomous Self-Healing
- **Process Watchdog**: Continuous background health tracking probes `/json/version` every 5 seconds.
- **Crash-Loop Protection**: Detects rapid consecutive failures and enters an automated cooldown (e.g., 60 seconds after 3 consecutive failures) to prevent CPU and disk thrashing.
- **Tab Hygiene Reaper**: A background reaper periodically sweeps `/json/list` (every 60s) and closes idle `about:blank` and `chrome://newtab/` pages left behind by disconnected automation clients.
- **Safety Minimum Guards**: Tab reaping strictly enforces a `keep_minimum_tabs` floor (default: 1) so that closing tabs never triggers Chromium's auto-exit behavior.
- **On-Demand Socket Activation**: Browsers can remain dormant until a client connects to the gateway or direct port, instantly waking the target browser on demand.

### 4. Dynamic Discovery & Multi-Platform Topology
- **Zero-Config Out-of-the-Box**: Running `cdp-sup` without any configuration automatically scans the host OS for installed browsers (Chrome, Edge, Brave, Chromium), generates isolated user profile directories, and exposes them immediately.
- **Multi-OS Parity**: Works natively across Windows, Linux, and macOS with platform-appropriate executable detection and path resolution.
- **Hybrid Configuration**: Allows explicit static browser definitions in config files to be seamlessly enriched with dynamic discovery.

### 5. Modular JavaScript Extensibility (QuickJS)
- **Programmable Routing & Lifecycle**: Developers can customize routing logic, load-balancing algorithms, domain affinities, anti-bot challenge actions, and process launch flags using standard JavaScript.
- **Embedded C Runtime**: QuickJS is compiled directly into the binary—no Node.js, Deno, or external package managers are required on the host system.
- **Modular Directory Loading**: Supports splitting rules across organized files in a `config/` directory loaded in alphanumeric order (`01_discovery.js`, `10_routing.js`, `99_tests.js`), with a built-in `load(path)` helper.
- **Native Host Primitives**: Injects thread-safe host utilities directly into the JS runtime: `console.log/warn/error`, `env(key)` / `process.env`, `sleep(ms)`, `fetch(url, options)`, `exec(cmd, args)`, and `fs.existsSync(path)`.

### 6. High Developer Velocity & Observability
- **Instant Dry-Run Test Runner (`--test`)**: Developers and CI/CD pipelines can validate configuration files, hook signatures, synthetic traffic routing, and custom assertions in under 50ms without launching browsers.
- **First-Class Observability**:
  - `/health`: Fast HTTP 200 health check for load balancers.
  - `/status`: Real-time JSON status payload with browser health, uptime, tab counts, `active_ws_count`, cooldown, and challenge states.
  - `/cull` (`/sleep`) and `/rotate`: On-demand pool lifecycle management endpoints.

---

## 🚫 Non-Goals

To maintain high performance, reliability, and architectural clarity, `cdp-sup` explicitly excludes the following from its scope:

### 1. Not a Browser Engine Implementation
`cdp-sup` does not implement rendering engines, JavaScript runtimes for web pages, or layout engines (Blink, V8, Gecko, WebKit). It manages, supervises, and reverse-proxies official upstream desktop browser executables.

### 2. Not a High-Level Automation Framework
`cdp-sup` does not replace high-level automation libraries like Playwright, Puppeteer, Selenium, or SeleniumBase. It provides the **infrastructure layer** that those frameworks connect to. Your scrapers continue to use standard `connectOverCDP()` or `puppeteer.connect()`.

### 3. No Heavy Runtime or NPM Dependencies
`cdp-sup` will never require Node.js, Python, Ruby, or a `node_modules` tree to run in production. All scripting capabilities are powered entirely by the self-contained embedded QuickJS engine.

### 4. Not a Distributed Multi-Host Cloud Grid
`cdp-sup` is designed as a host-local supervisor and LAN gateway for single machines, virtual machines, and container pods. While multiple `cdp-sup` nodes can be placed behind an external load balancer (such as NGINX or Envoy), `cdp-sup` itself does not implement distributed consensus or cluster-wide state synchronization.

---

## 📐 Summary Matrix

| Metric / Feature | Traditional Wrapper Scripts | Node.js Supervisor Daemon | `cdp-sup` Native Daemon |
| :--- | :--- | :--- | :--- |
| **Binary Size** | N/A (requires interpreter) | > 50 MB (Node runtime + node_modules) | **< 5 MB (Single static binary)** |
| **Memory Footprint** | 40 MB - 80 MB (Python/Bash) | 120 MB - 250 MB (V8 runtime) | **< 15 MB RSS** |
| **Startup Time** | 500 ms - 2000 ms | 800 ms - 3000 ms | **< 10 ms** |
| **Bridge Latency** | High (socket overhead) | Medium (event loop queuing) | **Sub-millisecond (`pipeDirect`)** |
| **Port Conflicts** | Common (static ports) | Common (manual config) | **Zero (Socket binding probe)** |
| **Tab Leaks** | Unchecked (OOM risk) | Custom scripts needed | **Automated tab hygiene reaper** |
| **Bot Failover** | None (crashes pipeline) | Complex custom handlers | **Native Sentinel & Failover** |
| **Configuration** | Static JSON / Env vars | JSON / Node scripts | **Dynamic QuickJS modular configs** |
| **Dry-Run Tests** | None | Manual Jest/Mocha setup | **Built-in `cdp-sup --test` (<50ms)** |
