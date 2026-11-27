# AGENTS.md — cdp-sup

This document outlines the architectural boundaries, system invariants, security/privacy constraints, and operational mandates for AI agents, models, and automated harnesses (including Antigravity, Hermes, and Pi) working in the `cdp-sup` codebase.

---

## 1. Purpose & System Overview

`cdp-sup` is a lightweight, high-performance Chrome DevTools Protocol (CDP) supervisor, reverse-proxy gateway, and anti-bot watchdog written in Zig and scriptable via an embedded QuickJS engine.

Key capabilities:
- Single gateway entrypoint (default port `9220`) for automation clients.
- Multi-browser instance pooling with dynamic discovery across all major Chromium-based browsers.
- On-demand / lazy activation: launches browser processes only when needed.
- Anti-bot / CAPTCHA sentinel reaction with automated session failover.
- Orphan and blank tab hygiene/reaping while safeguarding active workflows.

---

## 2. Architectural Boundaries: Mechanism vs. Policy

Maintain a strict separation between mechanism (native engine) and policy (user configuration):

### A. Mechanism belongs in Native Zig (`src/`)
- Process lifecycle management, PID tracking, and graceful signal handling (`launcher.zig`, `watchdog.zig`).
- High-throughput TCP proxying, streaming WebSocket frame tunneling, and connection multiplexing (`bridge.zig`, `http.zig`, `net_util.zig`).
- Low-level telemetry metrics: tracking `last_active_time`, `request_count`, and `error_count` per browser instance (`reaper.zig`, `status.zig`).
- Load-balancing and tie-breaking algorithms: routing to the least-loaded healthy browser with Most Recently Used (MRU) priority (`status.zig`).
- Memory safety: using sentinel-terminated buffers (`allocSentinel(u8, size, 0)`) for QuickJS token lookahead safety and allocator parity (`script.zig`).

### B. Policy belongs in User JavaScript (`src/default_config.js` / `config.js`)
- Declarative lifecycle hooks:
  - `configure_browsers(configured, ctx)`: topology and executable discovery/enrichment.
  - `route(ctx)`: session routing and failover policy.
  - `on_challenge(ctx)`: anti-bot challenge reaction (e.g. Cloudflare sentinel).
  - `should_reap(ctx)`: tab hygiene decisions.
  - `init_browser(ctx)`: CLI arguments and flag configuration.
  - `test(assert)`: dry-run self-test assertions.
- Custom domain affinity overrides (e.g. routing specific domains to specific browsers).
- **Zero User-Space Accounting Boilerplate**: User-facing JS hooks must **never** maintain internal state dictionaries, request counters, or manual timestamp tracking. All telemetry is managed natively by Zig and exposed read-only in `ctx.browsers`. Default routing hooks should delegate to `ctx.strategy.least_tabs`.

---

## 3. Dynamic Topology & Zero Hardcoded Fallbacks

- **No Hardcoded Browsers or Ports**: Never hardcode browser names, executable paths, or fallback port numbers in native Zig or JS logic.
- **Dynamic Engine Discovery**: Automatically detect all standard CDP-compatible Chromium engines (Google Chrome, Microsoft Edge, Brave, Chromium, Vivaldi, Opera/Opera GX, Arc, Thorium) across Windows, Linux, and macOS.
- **Dynamic Port Allocation**: Instance ports must be dynamically assigned based on `base_port` (default `9222`) plus offsets if not explicitly pinned in user configuration.

---

## 4. Lazy Activation, Connection Reuse & Culling Contract

- In lazy mode (`--lazy`), the system must **never** spawn a dormant browser if any healthy browser instance is already running.
- Routing strategies (`least_tabs`) must resolve ties using the Most Recently Used (`last_active_time`) instance to maximize resource reuse and keep browser memory footprint minimal.
- Dormant browser instances should only be spawned on cold start (no healthy instances exist) or when failover demands an alternate instance.
- **On-Demand & Background Culling**:
  - The gateway exposes `POST /cull` (and `/sleep`) to gracefully terminate idle browser processes via the standard CDP `Browser.close` frame without touching unrelated host processes.
  - Supports query filters: `?browser=<name>`, `?force=true`, `?idle_seconds=<threshold>`.
  - An optional `--idle-timeout <seconds>` flag enables automatic background culling for browsers that have been idle with $\le 1$ tab.
  - Culled browsers transition back to dormant state (`is_healthy = false`), freeing 100% of their RAM, and are woken up seamlessly on the next client request.
- **Process Ownership & Adoption Safety Contract**:
  - **No Unmanaged Adoption**: Manually started or personal user browsers (even if listening on a debugging port) will **NEVER** be adopted, hijacked, reaped, or managed by `cdp-sup`.
  - **Verified PID Anchor**: Adoption across `cdp-sup` restarts/upgrades strictly requires a verified PID anchor in `./data/<browser_name>/cdp-sup.pid` matching an active, living process on the host OS.
  - **Seamless Upgrade**: When `cdp-sup` restarts or is upgraded, it runs an initial adoption sweep verifying running `cdp-sup.pid` processes. Verified instances are adopted in `<50ms` with zero tab loss, zero restarts, and zero cookie loss.
  - **Stale PID Cleanup**: If a `cdp-sup.pid` points to a dead or recycled PID, `cdp-sup` automatically purges the stale file and marks the instance dormant for clean lazy launch.

---

## 5. Privacy, Isolation & Security Mandates

1. **Zero Personal Identifiers**:
   - Never commit, log, or leak usernames, local home directory paths (`C:\Users\...`, `/home/...`), host MAC addresses, or personal LAN IPs.
   - Always use generic placeholders in code, documentation, examples, and test fixtures: `127.0.0.1`, `192.168.1.X`, `localhost`, `./data`.
2. **Strict Project Isolation**:
   - `cdp-sup` is a completely independent, standalone utility.
   - Never import, cross-reference, or mention identifiers, files, or concepts from other workspaces or external projects.
3. **No Unsolicited Git Commits**:
   - Do not make git commits unless specifically and explicitly instructed by the user. Maintain an uncommitted working tree during iterative development.
4. **Process Management Safety**:
   - **Never** execute broad process termination commands (e.g., `Stop-Process -Name chrome`, `taskkill /f /im chrome.exe`), as this can kill personal applications on the user's host machine.
   - Always target specific process IDs (PIDs) associated with supervised instances, or prompt the user for permission.

---

## 6. Testing & Quality Verification

- **Comprehensive Test Coverage**:
  - Every new feature, hook, or bugfix must include corresponding unit tests in `src/test_*.zig` and assertions in `test(assert)` in `src/default_config.js`.
- **Pre-Completion Validation Checklist**:
  1. All Zig unit tests pass cleanly:
     - Direct test execution: `/tmp/zig-cache/o/<hash>/test` or `zig test src/root.zig ...`
  2. The Windows binary builds cleanly:
     - `zig build -Dtarget=x86_64-windows`
  3. The built binary passes all internal dry-run validations:
     - `.\zig-out\bin\cdp-sup.exe --test`
     - `.\zig-out\bin\cdp-sup.exe --test .\examples\modular_config`
