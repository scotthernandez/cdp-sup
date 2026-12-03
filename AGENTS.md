# AGENTS.md — cdp-sup

This document defines the architecture, engineering standards, tech/code decision rules, safety invariants, and validation workflow for AI agents working in `cdp-sup`.

> **Local Environment Guidance**: If `AGENTS.local.md` (gitignored, repo root) exists, read it at session start for machine-local toolchains, local configuration, and deployment workflows. **Never** copy local paths, usernames, hostnames, LAN IPs, or secrets from `AGENTS.local.md` into tracked files or commits.

---

## 1. System Overview & Module Map

`cdp-sup` is a lightweight Chrome DevTools Protocol (CDP) supervisor, HTTP/WebSocket reverse-proxy gateway, and anti-bot sentinel written in **Zig (`0.17.0`)** with an embedded QuickJS scripting engine (`vendor/quickjs`).

| File | Responsibility |
| :--- | :--- |
| `src/main.zig` | CLI parsing (`--config`, `--bind`, `--idle-timeout`, `--log-file`, `--env-file`, `--init`, `--force`, `--test`), instance lock (`./data/cdp-sup.lock`), startup/shutdown. |
| `src/config.zig` | Supervisor defaults, CLI precedence (`applyAndFinalize`), positive validation (`InvalidConfig`), gateway port conflict checks, non-overlapping dynamic port allocation. |
| `src/script.zig` | QuickJS runtime, cross-thread locking (`lockJs()`), `.env` loading, host primitives (`fetch`, `exec`, `env`, `sleep`, `load`, `findBrowser`, `discoverBrowsers`), per-file & `load()` hook chaining, `--test` dry-run runner. |
| `src/default_config.js` | Embedded fallback JS policy (`configure`, `route`, `on_challenge`, `should_reap`, `init_browser`, `test`). |
| `src/launcher.zig` | Process spawn/stop, PID anchor files (`cdp-sup.pid`), unmanaged detection, recursive profile dir creation, Windows `CommandLineToArgvW` quoting. |
| `src/watchdog.zig` | Background health loop, lazy start guard, crash-loop cooldowns, hung-PID deferred restart/termination. |
| `src/reaper.zig` | Tab/browser hygiene, blank/orphan tab reaping, idle browser culling, case-insensitive challenge detection & `on_challenge` sentinel orchestration. |
| `src/status.zig` | `httpz` unified gateway (default `:9220`), `/json/*` CDP endpoints, `/devtools/*` WS tunneling, `/status`, `/metrics`, `/cull`/`/sleep`, ephemeral `/devtools/page/new`. |
| `src/bridge.zig`, `http.zig`, `net_util.zig` | Async WS pipe tunneling, lightweight HTTP client, socket probes & IPv4 utilities. |
| `src/sync.zig`, `time.zig`, `root.zig` | Cross-platform mutexes (`SRWLOCK` / `pthread_mutex_t`), monotonic/wall timestamps, unit test root (`refAllDecls`). |
| `tests/cdp_compliance_e2e.mjs` | Live Node.js E2E CDP compliance suite against a running supervisor gateway. |
| `scripts/` | Windows Scheduled Task registration helpers (`register_task.ps1`, `unregister_task.ps1`). |
| `docs/SPEC.md` | Authoritative behavioral specification (CLI flags, hooks, defaults, lifecycle, unmanaged handling). |

---

## 2. Engineering Standards & Tech/Code Choices

### Mechanism vs. Policy Boundary
- **Native Zig (`src/`) owns mechanism**: process lifecycle, PID anchors, per-port and QuickJS mutexes, HTTP/WS proxying, telemetry counters (`last_active_time`, `request_count`, `error_count`, `spawn_count`, `cull_count`), load-balancing algorithms (`least_tabs`, `round_robin`, `first_healthy`), and validation.
- **User JavaScript (`default_config.js` / `config.js`) owns policy**: declarative hooks (`configure`, `route`, `on_challenge`, `on_challenge_resolved`, `should_reap`, `init_browser`, `test`).
- **Zero User-Space Accounting**: Never ask JS hooks to track request counts, error counts, or timestamps; read native telemetry from `ctx.browsers` instead.

### Clean Replacements & Explicit Precedence
- **JS-Only Configuration**: All runtime configuration lives in CLI flags, `.env`, or JS hooks. Prefer one canonical hook or flag over compatibility aliases — defining removed legacy hooks (`configure_browsers` or `on_launch`) is a hard startup/`--test` error.
- **Authoritative Precedence**: Keep `CLI flags > configure(cfg) chain > built-in defaults` and `.env` precedence aligned with [`docs/SPEC.md`](docs/SPEC.md).

### Dynamic Topology & Minimal Dependencies
- **No Hardcoded Browsers or Fallback Ports**: Never hardcode browser names, executable paths, or port numbers in native Zig logic. Discover host engines dynamically via `findBrowser()` / `discoverBrowsers()` and allocate `target_port == 0` entries sequentially from `base_port` (skipping `status_port` and pinned ports; rejecting `target_port == status_port`).
- **Keep Dependencies Minimal**: Stick to Zig `std`, `httpz`, and vendored `vendor/quickjs`. Avoid adding heavy libraries or external runtimes.

### Cross-Platform Parity & Latency Discipline
- **Windows + POSIX Parity**: Target both Linux and `x86_64-windows` on every change (`CommandLineToArgvW` quoting, Windows `DETACHED_PROCESS` breakaway fallback, recursive `resolveUserDataDir`, Win32/POSIX process checks).
- **Avoid Redundant Local Probes**: Closed Windows loopback ports stall ~2s in `SYN_SENT` per connect attempt. Check cached health/state before issuing extra TCP probes on known-dormant browsers, and only increment `error_count` after an actual wake/route failure (never on normal lazy cold starts).

### Zig & QuickJS Safety Invariants
- **QuickJS Threading**: Always enter `lockJs()` (acquiring the JS mutex and calling `JS_UpdateStackTop`) before touching `JSRuntime`/`JSContext` from worker or background threads.
- **Sentinel-Terminated `JS_Eval` Buffers**: QuickJS reads 1 byte past script length for lookahead; always allocate `allocSentinel(u8, size, 0)` when passing scripts into `JS_Eval`.
- **Per-Port Single-Flight Locking**: Guard launch and stop paths with `acquirePortMutex(port)` and `isStopping(port)` so watchdog probes and reaper culls never race on `cdp-sup.pid`.
- **Allocator, I/O & Log Hygiene**: Pair JS-duplicated config slices (`owned_*`) with `Config.deinit` and verify zero leaks under `std.testing.allocator`. Log negative/validation test paths via `std.log.warn`, not `std.log.err` (Zig's test runner fails builds on `error` logs). Never silently discard critical I/O write failures.
- **Keep Specs Synchronized**: Update [`docs/SPEC.md`](docs/SPEC.md) and [`docs/CONFIGURATION_AND_HOOKS.md`](docs/CONFIGURATION_AND_HOOKS.md) whenever CLI flags, hooks, defaults, or invariants change.

---

## 3. Lifecycle, Lazy Activation & Ownership Contracts

- **Lazy Activation**: Never spawn a dormant browser when healthy alternatives satisfy routing; use `least_tabs` with MRU (`last_active_time`) tie-breaking to minimize active browser footprint.
- **Safe Culling**: Auto-culling triggers only when no active WebSocket clients, human challenge holds, or protected tabs exist (`docs/SPEC.md`). Clear `desired_running` before `stopBrowser` so watchdog does not relaunch intentionally culled browsers.
- **Strict Ownership Anchor**: Never adopt, route to, reap, or terminate unmanaged/personal browser processes. Adoption strictly requires an active HTTP endpoint backed by `<user_data_dir>/cdp-sup.pid` containing a live OS PID; stale PID files are automatically purged.

---

## 4. Privacy, Isolation & Safety Mandates

1. **Zero Personal Identifiers**: Never commit, log in repo fixtures, or document real usernames, home directory paths (`C:\Users\...`, `/home/...`), hostnames, MAC addresses, or personal LAN IPs. Use placeholders (`127.0.0.1`, `192.168.1.X`, `localhost`, `./data`).
2. **Strict Project Isolation**: Never reference or cross-link external projects or workspaces.
3. **No Unsolicited Git Commits**: Never run `git commit` or `git push` unless explicitly instructed by the user.
4. **No Broad Process Kills**: Never execute wildcard kills (`Stop-Process -Name chrome`, `taskkill /f /im chrome.exe`, `pkill chrome`) that can terminate personal browser sessions. Target only verified supervised PIDs or the supervisor service/task.

---

## 5. Testing & Pre-Completion Validation Checklist

Every feature, hook change, or bugfix should include unit tests in `src/test_*.zig` (registered in `src/root.zig`) and assertions in `src/default_config.js` `test(assert)`. Before completing work, run (with Zig `0.17.0`):

1. **Native Unit & Conformance Tests** (0 failures, 0 leaked allocations):
   - `zig build build-test`
   - `./zig-out/bin/test`
2. **Release Builds (Native + Windows)**:
   - `zig build -Doptimize=ReleaseSafe`
   - `zig build -Dtarget=x86_64-windows -Doptimize=ReleaseSafe`
3. **Dry-Run Config Self-Tests**:
   - `./zig-out/bin/cdp-sup --test`
   - `./zig-out/bin/cdp-sup --test ./examples/modular_config`
4. **Privacy Check**: Confirm modified tracked files contain no personal paths, usernames, hostnames, or private IPs.
