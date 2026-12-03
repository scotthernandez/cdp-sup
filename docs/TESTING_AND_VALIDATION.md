# Testing, Validation & CI/CD Guide 🧪

Reliability is paramount when supervising browser automation pools. **`cdp-sup`** provides a multi-layered testing and verification architecture:

1. **CLI Test Runner (`cdp-sup --test`)**: Instant in-engine dry-run validation verifying JavaScript syntax, hook presence, synthetic traffic routing, sentinel reactions, and custom test assertions in <50ms without launching browsers.
2. **Native Zig Test Suite (`zig build test`)**: Comprehensive unit tests covering TCP socket pumps, dynamic port allocation, HTTP proxying, watchdog recovery, and QuickJS host bindings.
3. **CI/CD Integration**: Automated quality gates for GitHub Actions and GitLab CI.

---

## ⚡ CLI Test Runner (`cdp-sup --test`)

The `--test` flag allows operators and developers to validate configuration files and lifecycle rules before deploying to production:

```bash
# Validate default rules or config.js in current directory:
cdp-sup --test

# Validate a specific configuration script:
cdp-sup --test ./staging_config.js

# Validate an entire directory of modular configuration files:
cdp-sup --test ./config/
```

### 🔬 How `--test` Works Internally

When invoked with `--test`, `cdp-sup` executes an automated 5-stage verification pipeline:

```mermaid
flowchart TD
    Init["1. Initialize Isolated QuickJS Runtime"] --> Load["2. Load Script or Directory (Alphanumeric Sort)"]
    Load --> HookCheck["3. Hook Signature Verification\n(configure, route, on_challenge, should_reap, init_browser)"]
    HookCheck --> Simulation["4. Synthetic Simulation Suite\n• Supervisor & Discovery Check\n• Initial Route Simulation\n• Failover Bypass Check\n• Challenge Reaction Check\n• Tab Hygiene Guard Floor\n• Launch Flags Check"]
    Simulation --> UserTests["5. Custom User Assertion Suite\n(Execute chained test(assert) hooks)"]
    UserTests --> Report["6. Output Diagnostic Report & Exit Code\n(0 = Success, Error = Failure)"]
```

### 1. Script Parsing & Syntax Integrity
- Evaluates scripts in an isolated QuickJS context, immediately failing on deprecated hooks (`configure_browsers`, `on_launch`).
- Catches ECMAScript syntax errors, unhandled exceptions, and variable reference issues before runtime.

### 2. Hook Presence Verification
- Inspects the global scope and hook chains to verify which lifecycle hooks are defined:
  - `configure`
  - `route`
  - `on_challenge`
  - `should_reap`
  - `init_browser`

### 3. Synthetic Traffic Simulation
`cdp-sup` generates mock contexts to test how your rules respond to live production traffic patterns:
- **Supervisor & Browser Discovery**: Confirms `configure()` resolves valid supervisor settings and at least one valid browser configuration with valid profile paths and flags.
- **Initial Request Routing**: Simulates an incoming connection with domain affinity hints and confirms the target browser object or strategy is returned.
- **Failover Bypass**: Simulates a crash or blocker on the primary browser and verifies that `route()` reroutes traffic to an alternate browser rather than re-selecting the failed instance.
- **Sentinel Reaction**: Simulates a Cloudflare blocker and confirms a valid sentinel action (`'failover'`, `'notify_only'`, or `'ignore'`) is returned.
- **Tab Hygiene Floor Guard**: Simulates a tab sweep where `can_reap: false` and confirms that `should_reap()` respects the minimum tab floor and refuses to close the tab.
- **Process Launch Flags**: Simulates process startup and verifies that valid CLI arguments or browser paths are returned.

### 4. Custom User Assertion Suite (`test(assert)`)
If one or more `test(assert)` functions are defined across your script, modular directory, or `load()` imports, `cdp-sup` injects a test harness and executes the entire chain, reporting exact pass/fail tallies.

### 5. Exit Code Semantics
- **Exit Code 0**: All synthetic checks and user assertions passed.
- **Non-Zero Exit Code**: Rule, deprecated-hook, or assertion failure. Ideal for failing CI/CD deployment pipelines before changes reach production.

---

## 📊 Sample Output Report

```text
=====================================================
   cdp-sup :: Rule Validation & Dry Run Runner       
=====================================================
Testing: custom configuration file (QuickJS Engine)

  ✔ [Hook Defined]       configure()
  ✔ [Hook Defined]       route()
  ✔ [Hook Defined]       on_challenge()
  ✔ [Hook Defined]       should_reap()
  ✔ [Hook Defined]       init_browser()
  ✔ [configure]          valid supervisor config & 3 browser(s)
  ✔ [route: initial]     session routed successfully
  ✔ [route: failover]    failover safely bypassed failed browser
  ✔ [on_challenge]       Cloudflare block handled -> returns 'failover'
  ✔ [should_reap]        reaps blank tab, protects last tab
  ✔ [init_browser]       returns valid config (flags: 3, exe: auto)
  ✔ [custom test()]     7 user assertions PASSED

Summary: 12 passed, 0 failed (7 custom user assertions)
```

---

## ✍️ Writing Custom Tests in `test(assert)`

You can define a `test(assert)` function in your `config.js` or in a dedicated `99_tests.js` file:

### The `assert` API
- **`assert.ok(condition, [message])`**: Asserts that `condition` is truthy.
- **`assert.equal(actual, expected, [message])`**: Asserts strict equality (`actual === expected`).
- **`assert.notEqual(actual, expected, [message])`**: Asserts strict inequality (`actual !== expected`).

### Practical Test Recipes

```javascript
// Append to config.js or save in config/99_tests.js:
function test(assert) {
  // 1. Test Domain Affinity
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

  // 2. Test Failover Rerouting
  const failover = route({
    status: 'failover',
    failed_browser: { name: 'chrome' },
    fail_reason: 'challenge',
    request: { domain: 'example.com', client_ip: '127.0.0.1' },
    browsers: [
      { name: 'chrome', target_port: 9222, is_healthy: true, tab_count: 0 },
      { name: 'edge', target_port: 9223, is_healthy: true, tab_count: 0 }
    ],
    strategy: { least_tabs: 'least_tabs' }
  });
  assert.notEqual(failover.name, 'chrome', 'failover must not pick failed chrome');
  assert.equal(failover.name, 'edge', 'failover must route to edge');

  // 3. Test Safety Floor on Last Tab
  const reapResult = should_reap({
    tab: { title: 'about:blank', is_blank: true },
    browser: { name: 'chrome', tab_count: 1 },
    can_reap: false // Last tab guard
  });
  assert.equal(reapResult, false, 'should_reap must never close tab when can_reap is false');

  // 4. Test Native Host APIs
  assert.equal(typeof env, 'function', 'env() must be defined');
  assert.equal(typeof fetch, 'function', 'fetch() must be defined');
  assert.equal(typeof exec, 'function', 'exec() must be defined');
  assert.equal(typeof fs.existsSync, 'function', 'fs.existsSync must be defined');
  assert.ok(process.platform === 'win32' || process.platform === 'linux' || process.platform === 'darwin', 'valid platform');
}
```

---

## 🦀 Native Zig Internal Test Suite (`zig build test`)

In addition to JavaScript validation, `cdp-sup` includes comprehensive native unit tests for all internal subsystems.

### Running Zig Tests
```bash
# Build and run all 74 native unit & Tier 1 CDP conformance tests directly:
zig build build-test && ./zig-out/bin/test

# Or run via the Zig test runner:
zig build test --summary all
```

### Subsystems Covered
- **`src/test_config.zig`**:
  - `applyAndFinalize` & `finalizeTopology`: `configure(cfg)` supervisor overrides, `CLI > configure() > defaults` precedence, validation (`status_port`, `base_port`, intervals, gateway port conflict), and non-overlapping port assignment from `base_port` skipping `status_port` and pinned ports.
  - CLI argument validation (`parseCliArgs` flag ordering, missing values, unknown options).
  - `getListenPort`: Automatic fallback to `target_port`.
- **`src/test_script.zig`**:
  - Embedded default configuration initialization, syntax error reporting with `filename:line`, and deprecated hook hard errors (`DeprecatedHookConfigureBrowsers`, `DeprecatedHookOnLaunch`).
  - Cross-file and `load()` chaining for `configure(cfg)` and `test(assert)`.
  - `route()` domain affinity, failover bypass, host primitives (`env`, `sleep`, `exec`, `fetch`, file I/O), and cross-thread QuickJS stack-top updates.
- **`src/test_gateway.zig` & `src/test_cdp_compliance.zig` (Tier 1 Hermetic CDP Conformance)**:
  - Domain hint extraction (`?domain=`, `?session=`), `rewriteWebSocketUrls` (`ws://` & `devtoolsFrontendUrl` `ws=`), and `buildUpstreamNewTabPath` gateway-param stripping.
  - Mock multi-browser `devtools_http_handler` harness verifying `/json/version` User-Agent independence & non-mutation, `?target=page` opt-in, `GET -> PUT /json/new` translation, `resolveTargetPort` cross-browser cache-miss lookup, non-hijacked `/devtools/browser/<guid>` WebSockets, and concurrent ephemeral `/devtools/page/new` isolation/auto-cleanup.

## 🌐 Tier 2 Multi-Framework Live Chromium Compliance Suite (`tests/cdp_compliance_e2e.mjs`)

Run against a live `cdp-sup` gateway + Chromium/Chrome instance (also executed automatically on every push/PR in `.github/workflows/ci.yml`):

```bash
npm install --no-save playwright-core puppeteer-core ws
node tests/cdp_compliance_e2e.mjs http://127.0.0.1:9220
```

Validates Playwright (`connectOverCDP`), Puppeteer (`browserURL` with Node `undici` `User-Agent: node`), raw flattened CDP browser multiplexing (`Target.attachToTarget`), HTTP endpoint parity, concurrent ephemeral `/devtools/page/new` sessions, and `/cull` + lazy wake cycles.
- **`src/test_watchdog.zig`**:
  - Crash-loop consecutive failure counters and cooldown timers.
  - Blank anchor-tab guards (`canReapBlankTab`), idle-browser cull guards (`shouldCullIdleBrowser`), and atomic `active_ws_count` tracking.
- **`src/test_http.zig`**:
  - Native Zig HTTP client request synthesis and JSON parsing.

---

## 🚀 CI/CD Pipeline Integration

Ensure invalid configurations or broken routing rules never reach production by adding a validation step to your continuous integration workflow.

### GitHub Actions Example (`.github/workflows/validate.yml`)
```yaml
name: Validate CDP Supervisor Rules

on:
  push:
    branches: [ main ]
  pull_request:
    branches: [ main ]

jobs:
  validate:
    runs-on: ubuntu-latest
    steps:
      - name: Checkout repository
        uses: actions/checkout@v4

      - name: Setup Zig
        uses: mlugg/setup-zig@v1
        with:
          version: 0.17.0

      - name: Run Zig Native Unit Tests
        run: zig build test --summary all

      - name: Build cdp-sup Executable
        run: zig build -Doptimize=ReleaseSafe

      - name: Validate Configuration & Lifecycle Hooks
        run: ./zig-out/bin/cdp-sup --test ./config/
```

### GitLab CI Example (`.gitlab-ci.yml`)
```yaml
stages:
  - test

test_cdp_rules:
  stage: test
  image: alpine:latest
  before_script:
    - apk add --no-cache zig
  script:
    - zig build test
    - zig build -Doptimize=ReleaseSafe
    - ./zig-out/bin/cdp-sup --test ./config/
```
