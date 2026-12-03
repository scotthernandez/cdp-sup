const std = @import("std");
const script = @import("script.zig");
const testing = std.testing;

test "ScriptEngine: embedded default rules initialize cleanly" {
    const allocator = testing.allocator;
    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    try testing.expect(!engine.is_custom);
}

test "ScriptEngine: default route() returns least_tabs strategy on cold start" {
    const allocator = testing.allocator;
    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    const browsers = [_]script.BrowserMetric{
        .{ .name = "browser_a", .target_port = 10001, .is_healthy = false, .tab_count = 0 },
        .{ .name = "browser_b", .target_port = 10002, .is_healthy = false, .tab_count = 0 },
    };

    const ctx = script.RouteContext{
        .status = .new,
        .request = .{
            .domain = null,
            .client_ip = "127.0.0.1",
            .path = "/json/version",
        },
        .browsers = &browsers,
    };

    const decision = engine.evalRoute(ctx);
    try testing.expect(decision.strategy != null);
    try testing.expect(std.mem.eql(u8, decision.strategy.?, "least_tabs"));
}

test "ScriptEngine: default route() returns least_tabs strategy with active browsers" {
    const allocator = testing.allocator;
    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    const browsers = [_]script.BrowserMetric{
        .{ .name = "browser_a", .target_port = 10001, .is_healthy = false, .tab_count = 0 },
        .{ .name = "browser_b", .target_port = 10002, .is_healthy = true, .tab_count = 1 },
    };

    const ctx = script.RouteContext{
        .status = .new,
        .request = .{
            .domain = null,
            .client_ip = "127.0.0.1",
            .path = "/json/version",
        },
        .browsers = &browsers,
    };

    const decision = engine.evalRoute(ctx);
    try testing.expect(decision.strategy != null);
    try testing.expect(std.mem.eql(u8, decision.strategy.?, "least_tabs"));
}

test "ScriptEngine: route() custom script domain affinity" {
    const allocator = testing.allocator;
    const custom_js =
        \\function route(ctx) {
        \\  if (ctx.request.domain && ctx.request.domain.includes('custom-target.com')) {
        \\    return ctx.browsers.find(b => b.name === 'browser_b');
        \\  }
        \\  return ctx.strategy.least_tabs;
        \\}
    ;
    const tmp_path = "/tmp/test_custom_affinity.js";
    try script.writeFile(tmp_path, custom_js);

    var engine = try script.ScriptEngine.init(allocator, tmp_path);
    defer engine.deinit();

    const browsers = [_]script.BrowserMetric{
        .{ .name = "browser_a", .target_port = 10001, .is_healthy = true, .tab_count = 0 },
        .{ .name = "browser_b", .target_port = 10002, .is_healthy = true, .tab_count = 1 },
    };

    const ctx = script.RouteContext{
        .status = .new,
        .request = .{
            .domain = "custom-target.com",
            .client_ip = "127.0.0.1",
            .path = "/json/version",
        },
        .browsers = &browsers,
    };

    const decision = engine.evalRoute(ctx);
    try testing.expect(decision.target_port != null);
    try testing.expectEqual(@as(u16, 10002), decision.target_port.?);
}

test "ScriptEngine: route() failover bypasses failed browser" {
    const allocator = testing.allocator;
    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    const browsers = [_]script.BrowserMetric{
        .{ .name = "browser_a", .target_port = 10001, .is_healthy = true, .tab_count = 1 },
        .{ .name = "browser_b", .target_port = 10002, .is_healthy = true, .tab_count = 0 },
        .{ .name = "browser_c", .target_port = 10003, .is_healthy = true, .tab_count = 0 },
    };

    const ctx = script.RouteContext{
        .status = .failover,
        .failed_browser_name = "browser_a",
        .fail_reason = .challenge,
        .request = .{
            .domain = null,
            .client_ip = "127.0.0.1",
            .path = "/json/version",
        },
        .browsers = &browsers,
    };

    const decision = engine.evalRoute(ctx);
    if (decision.target_port) |port| {
        try testing.expect(port != 10001);
    } else if (decision.strategy) |strat| {
        try testing.expect(std.mem.eql(u8, strat, "least_tabs"));
    }
}

test "ScriptEngine: should_reap() respects can_reap guard" {
    const allocator = testing.allocator;
    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    // Blank tab with can_reap = true -> should reap
    const reap_blank = engine.evalShouldReap(true, true);
    try testing.expect(reap_blank == true);

    // Blank tab with can_reap = false -> MUST NOT reap (protects last tab!)
    const reap_last_tab = engine.evalShouldReap(true, false);
    try testing.expect(reap_last_tab == false);

    // Non-blank tab with can_reap = true -> should NOT reap
    const reap_content = engine.evalShouldReap(false, true);
    try testing.expect(reap_content == false);
}

test "ScriptEngine: on_challenge() returns failover" {
    const allocator = testing.allocator;
    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    const action = engine.evalChallenge("chrome", "Just a moment...", "https://example.com", "cloudflare");
    try testing.expect(action == .failover);
}

test "ScriptEngine: init_browser() returns LaunchResult" {
    const allocator = testing.allocator;
    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    var launch_res = try engine.evalLaunch(allocator, "test_browser", 10001, "./data/test_browser", false);
    defer launch_res.deinit(allocator);

    try testing.expect(launch_res.flags.len >= 2 or launch_res.executable != null);
}

test "ScriptEngine: built-in process.platform and fs.existsSync work" {
    const allocator = testing.allocator;
    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    const ok = engine.evalRaw(
        \\(function() {
        \\  return typeof process.platform === 'string' &&
        \\         typeof process.arch === 'string' &&
        \\         typeof fs.existsSync === 'function' &&
        \\         typeof fileExists === 'function' &&
        \\         fs.existsSync("non_existent_file_xyz_123.bin") === false;
        \\})()
    );
    try testing.expect(ok);
}

test "ScriptEngine: runRuleSelfTest executes synthetic checks and user test() assertions" {
    const allocator = testing.allocator;
    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    const report = try engine.runRuleSelfTest(allocator);
    try testing.expect(report.failed == 0);
    try testing.expect(report.passed >= 6);
    try testing.expect(report.custom_assertions >= 9);
}

test "ScriptEngine: built-in env() and process.env work" {
    const allocator = testing.allocator;
    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    const has_env = engine.evalRaw(
        \\(function() {
        \\  const p = env("PATH") || process.env.PATH || "";
        \\  return p.length > 0;
        \\})()
    );
    try testing.expect(has_env);

    const missing_env = engine.evalRaw(
        \\(function() {
        \\  return env("NONEXISTENT_VAR_ABCXYZ123") === undefined;
        \\})()
    );
    try testing.expect(missing_env);
}

test "ScriptEngine: built-in sleep() pauses without error" {
    const allocator = testing.allocator;
    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    const ok = engine.evalRaw(
        \\(function() {
        \\  sleep(1);
        \\  return true;
        \\})()
    );
    try testing.expect(ok);
}

test "ScriptEngine: built-in fetch() helper generates structured Response" {
    const allocator = testing.allocator;
    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    const ok = engine.evalRaw(
        \\(function() {
        \\  const res = __makeResponse(200, true, '{"msg":"ok"}', false);
        \\  return res.status === 200 && res.ok === true && res.text() === '{"msg":"ok"}' && res.json().msg === "ok";
        \\})()
    );
    try testing.expect(ok);
    try testing.expect(engine.evalRaw("typeof fetch === 'function'"));
}

test "ScriptEngine: jsExec handles empty and multiple arguments without slice panic" {
    const allocator = testing.allocator;
    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    const ok = engine.evalRaw(
        \\(function() {
        \\  const res = exec("echo", ["hello", "world"]);
        \\  return res && typeof res.exit_code === 'number';
        \\})()
    );
    try testing.expect(ok);
}

test "ScriptEngine: evalConfigure validates topology enrichment and supervisor defaults" {
    const allocator = testing.allocator;
    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    const config_mod = @import("config.zig");
    const defaults = try config_mod.getDefaultConfig(allocator);
    var res = try engine.evalConfigure(allocator, defaults);
    defer res.deinit(allocator);

    try testing.expectEqual(@as(u16, 9220), res.status_port);
    try testing.expectEqual(@as(u16, 9222), res.base_port);
    try testing.expect(res.browsers.len >= 1);
    try testing.expectEqualStrings("chrome", res.browsers[0].name);
    try testing.expect(res.browsers[0].flags.len >= 2);
}

test "ScriptEngine: readFileAlloc and writeFile file I/O operations" {
    const allocator = testing.allocator;
    const test_path = "/tmp/cdp_sup_test_io.txt";
    const test_payload = "cdp-sup test file i/o payload\nline 2";

    try script.writeFile(test_path, test_payload);

    const read_back = try script.readFileAlloc(allocator, test_path, 1024);
    defer allocator.free(read_back);

    try testing.expectEqualStrings(test_payload, read_back);

    // Test stream too long error condition
    const too_small = script.readFileAlloc(allocator, test_path, 5);
    try testing.expectError(error.StreamTooLong, too_small);

    // Test file not found condition
    const not_found = script.readFileAlloc(allocator, "/tmp/nonexistent_file_abc123.txt", 1024);
    try testing.expectError(error.FileNotFound, not_found);
}

test "ScriptEngine: evalLaunch handles custom object return with flags and args" {
    const allocator = testing.allocator;
    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    _ = engine.evalRaw(
        \\function init_browser(ctx) {
        \\  return {
        \\    executable: "/custom/bin/browser",
        \\    user_data_dir: "/custom/profile",
        \\    flags: ["--headless=new", "--remote-debugging-port=" + ctx.target_port]
        \\  };
        \\}
    );

    var res = try engine.evalLaunch(allocator, "custom_browser", 9288, "/default/profile", false);
    defer res.deinit(allocator);

    try testing.expect(res.executable != null);
    try testing.expectEqualStrings("/custom/bin/browser", res.executable.?);
    try testing.expect(res.user_data_dir != null);
    try testing.expectEqualStrings("/custom/profile", res.user_data_dir.?);
    try testing.expectEqual(@as(usize, 2), res.flags.len);
    try testing.expectEqualStrings("--headless=new", res.flags[0]);
    try testing.expectEqualStrings("--remote-debugging-port=9288", res.flags[1]);
}

test "ScriptEngine: syntax error handling in evalScript reports cleanly" {
    const allocator = testing.allocator;
    // ScriptEngine.init with a file containing invalid syntax should fail safely
    const bad_script_path = "/tmp/bad_syntax.js";
    try script.writeFile(bad_script_path, "function () { return ;");

    const result = script.ScriptEngine.init(allocator, bad_script_path);
    try testing.expectError(error.ScriptEvalFailed, result);
}

test "ScriptEngine: modular directory loading and alphanumeric evaluation" {
    const allocator = testing.allocator;
    const dir_path = "/tmp/cdp_config_test_dir";

    // Create test directory and write modular chunks
    _ = std.c.mkdir(dir_path, 0o755);

    try script.writeFile("/tmp/cdp_config_test_dir/01_base.js", "var testModuleVar = 100;");
    try script.writeFile("/tmp/cdp_config_test_dir/02_math.js", "testModuleVar += 50;");
    try script.writeFile("/tmp/cdp_config_test_dir/03_assert.js", "function getModuleVal() { return testModuleVar; }");

    var engine = try script.ScriptEngine.init(allocator, dir_path);
    defer engine.deinit();

    try testing.expect(engine.is_custom);
    try testing.expect(engine.evalRaw("getModuleVal() === 150"));
}

test "ScriptEngine: load() dynamic import function evaluates neighboring files" {
    const allocator = testing.allocator;
    const helper_path = "/tmp/cdp_helper_imported.js";
    try script.writeFile(helper_path, "function importedMultiplier(x) { return x * 3; }");

    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    _ = engine.evalRaw("load('/tmp/cdp_helper_imported.js');");
    try testing.expect(engine.evalRaw("typeof importedMultiplier === 'function' && importedMultiplier(7) === 21"));
}


test "ScriptEngine: worker thread hook evaluation updates stack top" {
    const allocator = testing.allocator;
    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    const custom_ok = engine.evalRaw(
        \\function route(ctx) {
        \\  if (ctx.request && ctx.request.domain === 'worker.test') {
        \\    return ctx.browsers[1];
        \\  }
        \\  return 'least_tabs';
        \\}
        \\function should_reap(ctx) {
        \\  return !!(ctx && ctx.can_reap && ctx.tab && ctx.tab.is_blank);
        \\}
        \\true;
    );
    try testing.expect(custom_ok);

    const WorkerState = struct {
        routed_port: ?u16 = null,
        reap_ok: bool = false,
        challenge_ok: bool = false,
        launch_ok: bool = false,
    };

    var st = WorkerState{};
    const Runner = struct {
        fn run(eng: *script.ScriptEngine, out: *WorkerState, alloc: std.mem.Allocator) void {
            const browsers = [_]script.BrowserMetric{
                .{ .name = "browser_a", .target_port = 10001, .is_healthy = true, .tab_count = 0 },
                .{ .name = "browser_b", .target_port = 10002, .is_healthy = true, .tab_count = 1 },
            };
            const decision = eng.evalRoute(.{
                .status = .new,
                .request = .{ .domain = "worker.test", .client_ip = "127.0.0.1", .path = "/json/version" },
                .browsers = &browsers,
            });
            out.routed_port = decision.target_port;
            out.reap_ok = eng.evalShouldReap(true, true) and !eng.evalShouldReap(true, false);
            out.challenge_ok = eng.evalChallenge("browser_b", "Just a moment...", "", "cloudflare") == .failover;
            var launch_res = eng.evalLaunch(alloc, "browser_b", 10002, "./data/browser_b", false) catch return;
            defer launch_res.deinit(alloc);
            out.launch_ok = launch_res.flags.len >= 1;
        }
    };

    const t = try std.Thread.spawn(.{}, Runner.run, .{ &engine, &st, allocator });
    t.join();

    try testing.expectEqual(@as(?u16, 10002), st.routed_port);
    try testing.expect(st.reap_ok);
    try testing.expect(st.challenge_ok);
    try testing.expect(st.launch_ok);
}


test "ScriptEngine: evalShouldReapDetailed passes full tab and browser context" {
    const allocator = testing.allocator;
    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    const reap_orphan = engine.evalShouldReapDetailed(.{
        .tab = .{
            .id = "TAB123",
            .url = "https://example.com",
            .title = "Example",
            .is_blank = false,
            .is_orphan = true,
            .age_seconds = 75,
        },
        .browser_name = "chrome",
        .tab_count = 2,
        .active_ws_count = 0,
        .can_reap = true,
    });
    try testing.expect(reap_orphan);

    const keep_active = engine.evalShouldReapDetailed(.{
        .tab = .{
            .id = "TAB456",
            .url = "https://example.com",
            .title = "Example",
            .is_blank = false,
            .is_orphan = false,
            .age_seconds = 10,
        },
        .browser_name = "chrome",
        .tab_count = 2,
        .active_ws_count = 1,
        .can_reap = true,
    });
    try testing.expect(!keep_active);
}


test "ScriptEngine: redactSecretUrl masks Gotify tokens and Telegram bot tokens" {
    var buf1: [256]u8 = undefined;
    const g = script.redactSecretUrl("http://127.0.0.1/message?token=SUPERSECRET123&priority=8", &buf1);
    try testing.expectEqualStrings("http://127.0.0.1/message?token=<REDACTED>&priority=8", g);

    var buf2: [256]u8 = undefined;
    const t = script.redactSecretUrl("https://api.telegram.org/bot999999:AAFakeSecretToken/sendMessage", &buf2);
    try testing.expectEqualStrings("https://api.telegram.org/bot<REDACTED>/sendMessage", t);
}

test "ScriptEngine: parseDotEnvContent populates env() and process.env" {
    const allocator = testing.allocator;
    script.clearDotEnv();
    defer script.clearDotEnv();

    script.parseDotEnvContent(
        \\# Sample comment
        \\CDP_HOST_LABEL="test-host"
        \\export CDP_CHALLENGE_MODE='await_human'
        \\CDP_HOLD_SECONDS=420 # inline comment
    );

    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    const action = engine.evalChallengeDetailed("chrome", 9222, "TAB1", "Just a moment...", "https://example.com", "cloudflare");
    try testing.expect(action == .await_human);
    try testing.expectEqual(@as(u32, 420), action.await_human);
}


test "ScriptEngine: custom config inherits prelude helpers findBrowser and notifyChallenge" {
    const allocator = testing.allocator;
    const tmp_path = "/tmp/test_custom_prelude_helpers.js";
    {
        const f = try std.Io.Dir.cwd().createFile(std.testing.io, tmp_path, .{});
        defer f.close(std.testing.io);
        try f.writeStreamingAll(std.testing.io,
            \\function configure() {
            \\  return { browsers: [{ name: "chrome", target_port: 9222, enabled: true }] };
            \\}
            \\function on_challenge(ctx) {
            \\  notifyChallenge(ctx);
            \\  return { action: "await_human", hold_seconds: 300 };
            \\}
        );
    }
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, tmp_path) catch {};

    var engine = try script.ScriptEngine.init(allocator, tmp_path);
    defer engine.deinit();

    try testing.expect(engine.evalRaw("typeof findBrowser === 'function' && typeof notifyChallenge === 'function' && typeof hasChallengeNotifier === 'function'"));
    const action = engine.evalChallengeDetailed("chrome", 9222, "TAB9", "Security Check", "https://example.com", "cloudflare");
    try testing.expect(action == .await_human);
    try testing.expectEqual(@as(u32, 300), action.await_human);

    // Verify Gotify/Telegram payloads use real newlines (not literal "\n")
    try testing.expect(engine.evalRaw(
        \\(() => {
        \\  const origEnv = globalThis.env;
        \\  const origFetch = globalThis.fetch;
        \\  let sent = [];
        \\  globalThis.env = (k) => {
        \\    if (k === 'GOTIFY_URL') return 'http://127.0.0.1:9999/message';
        \\    if (k === 'GOTIFY_TOKEN') return 'tok';
        \\    if (k === 'CDP_PUBLIC_URL') return 'http://127.0.0.1:9220';
        \\    return origEnv(k);
        \\  };
        \\  globalThis.fetch = (url, opts) => { sent.push({ url, body: JSON.parse(opts.body) }); return { ok: true, status: 200 }; };
        \\  notifyChallenge({ browser: { name: 'chrome' }, challenge: 'cloudflare', tab: { title: 'Just a moment...', url: 'https://example.com' } });
        \\  globalThis.env = origEnv;
        \\  globalThis.fetch = origFetch;
        \\  if (sent.length !== 1) return false;
        \\  const msg = sent[0].body.message;
        \\  return msg.indexOf('\n') > 0 && msg.indexOf('\\n') === -1 && msg.indexOf('/blocked') > 0;
        \\})()
    ));
}

test "ScriptEngine: custom config without configure() inherits discovery and evalChallengeWithBrowsers populates ctx.browsers" {
    const allocator = testing.allocator;
    const tmp_path = "/tmp/test_custom_no_configure.js";
    {
        const f = try std.Io.Dir.cwd().createFile(std.testing.io, tmp_path, .{});
        defer f.close(std.testing.io);
        try f.writeStreamingAll(std.testing.io,
            \\function on_challenge(ctx) {
            \\  if (!Array.isArray(ctx.browsers) || ctx.browsers.length !== 2) return 'ignore';
            \\  if (ctx.browsers[1].name === 'edge' && ctx.browsers[1].is_healthy) return 'failover';
            \\  return 'notify_only';
            \\}
            \\function route(ctx) {
            \\  return ctx.strategy.first_healthy;
            \\}
        );
    }
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, tmp_path) catch {};

    var engine = try script.ScriptEngine.init(allocator, tmp_path);
    defer engine.deinit();

    const browsers = [_]script.BrowserMetric{
        .{ .name = "chrome", .target_port = 9222, .is_healthy = false, .tab_count = 1 },
        .{ .name = "edge", .target_port = 9223, .is_healthy = true, .tab_count = 0 },
    };

    const action = engine.evalChallengeWithBrowsers("chrome", 9222, "TAB1", "Just a moment...", "https://example.com", "cloudflare", &browsers);
    try testing.expect(action == .failover);

    const decision = engine.evalRoute(.{
        .status = .new,
        .request = .{ .domain = null, .client_ip = "127.0.0.1", .path = "/json/version" },
        .browsers = &browsers,
    });
    try testing.expectEqualStrings("first_healthy", decision.strategy.?);

    const config_mod = @import("config.zig");
    var defaults = try config_mod.getDefaultConfig(allocator);
    defaults.base_port = 19600;
    var conf_res = try engine.evalConfigure(allocator, defaults);
    defer conf_res.deinit(allocator);
    try testing.expect(conf_res.browsers.len >= 1);
    try testing.expect(engine.evalRaw("findBrowser('vivaldi') === null || typeof findBrowser('vivaldi') === 'string'"));
}

test "ScriptEngine: chained configure() and test() across modular directory and load()" {
    const allocator = testing.allocator;
    const dir_path = "/tmp/cdp_sup_chain_test_dir";
    const sub_file = "/tmp/cdp_sup_chain_loaded.js";
    std.Io.Dir.cwd().deleteTree(std.testing.io, dir_path) catch {};
    std.Io.Dir.cwd().deleteFile(std.testing.io, sub_file) catch {};
    defer std.Io.Dir.cwd().deleteTree(std.testing.io, dir_path) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, sub_file) catch {};

    try std.Io.Dir.cwd().createDirPath(std.testing.io, dir_path);
    try script.writeFile(sub_file,
        \\function configure(cfg) {
        \\  return { watchdog: { cooldown_seconds: 77 } };
        \\}
    );
    try script.writeFile("/tmp/cdp_sup_chain_test_dir/01_supervisor.js",
        \\load('/tmp/cdp_sup_chain_loaded.js');
        \\function configure(cfg) {
        \\  return {
        \\    bind_address: '127.0.0.1',
        \\    base_port: 9400,
        \\    watchdog: { idle_timeout_seconds: 600 }
        \\  };
        \\}
        \\function test(assert) {
        \\  assert.equal(1 + 1, 2, 'first test chained');
        \\}
    );
    try script.writeFile("/tmp/cdp_sup_chain_test_dir/02_browsers.js",
        \\function configure(cfg) {
        \\  return {
        \\    browsers: [
        \\      { name: 'chrome', target_port: cfg.base_port, enabled: true },
        \\      { name: 'edge', target_port: 0, enabled: true }
        \\    ]
        \\  };
        \\}
    );
    try script.writeFile("/tmp/cdp_sup_chain_test_dir/03_flags.js",
        \\function configure(cfg) {
        \\  return {
        \\    browsers: cfg.browsers.map(function(b) {
        \\      return {
        \\        name: b.name,
        \\        target_port: b.target_port,
        \\        flags: b.flags.concat(['--headless=new'])
        \\      };
        \\    })
        \\  };
        \\}
        \\function init_browser(ctx) {
        \\  return { flags: ['--no-first-run'] };
        \\}
        \\function test(assert) {
        \\  const c = configure();
        \\  assert.equal(c.watchdog.cooldown_seconds, 77, 'loaded configure preserved');
        \\  assert.equal(c.watchdog.idle_timeout_seconds, 600, 'first configure merged');
        \\}
    );

    var engine = try script.ScriptEngine.init(allocator, dir_path);
    defer engine.deinit();

    const config_mod = @import("config.zig");
    const defaults = try config_mod.getDefaultConfig(allocator);
    var res = try engine.evalConfigure(allocator, defaults);
    defer res.deinit(allocator);

    try testing.expectEqualStrings("127.0.0.1", res.bind_address.?);
    try testing.expectEqual(@as(u16, 9400), res.base_port);
    try testing.expectEqual(@as(u32, 77), res.watchdog.cooldown_seconds);
    try testing.expectEqual(@as(u32, 600), res.watchdog.idle_timeout_seconds);
    try testing.expectEqual(@as(usize, 2), res.browsers.len);
    try testing.expectEqual(@as(u16, 9400), res.browsers[0].target_port);
    try testing.expectEqualStrings("--headless=new", res.browsers[0].flags[res.browsers[0].flags.len - 1]);

    const report = try engine.runRuleSelfTest(allocator);
    try testing.expectEqual(@as(usize, 0), report.failed);
    try testing.expectEqual(@as(usize, 3), report.custom_assertions);
}

test "ScriptEngine: deprecated configure_browsers() and on_launch() hooks fail loudly" {
    const allocator = testing.allocator;

    const p1 = "/tmp/test_deprecated_configure_browsers.js";
    try script.writeFile(p1, "function configure_browsers() { return []; }");
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, p1) catch {};
    try testing.expectError(error.DeprecatedHookConfigureBrowsers, script.ScriptEngine.init(allocator, p1));

    const p2 = "/tmp/test_deprecated_on_launch.js";
    try script.writeFile(p2, "function on_launch() { return []; }");
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, p2) catch {};
    try testing.expectError(error.DeprecatedHookOnLaunch, script.ScriptEngine.init(allocator, p2));
}

test "ScriptEngine: fetch() forwards arbitrary custom headers" {
    const allocator = testing.allocator;
    const net_util = @import("net_util.zig");
    net_util.initNetworking();

    const port = net_util.findNextAvailablePort(.{ 127, 0, 0, 1 }, 28800, 200) orelse return error.NoPortAvailable;
    const listener = try net_util.listenTcp(.{ 127, 0, 0, 1 }, port);
    defer net_util.closeSocket(listener);

    const ServerState = struct {
        listener: std.posix.fd_t,
        captured: [2048]u8 = @splat(0),
        captured_len: usize = 0,
    };
    var srv_state = ServerState{ .listener = listener };

    const ServerFn = struct {
        fn run(st: *ServerState) void {
            const client = net_util.acceptTcp(st.listener) catch return;
            defer net_util.closeSocket(client);
            net_util.setSocketTimeouts(client, 2000);
            var total: usize = 0;
            while (total < st.captured.len) {
                const n = net_util.recvSocket(client, st.captured[total..]);
                if (n <= 0) break;
                total += @intCast(n);
                if (std.mem.indexOf(u8, st.captured[0..total], "\r\n\r\n") != null) {
                    // Check if body is also expected
                    if (std.mem.indexOf(u8, st.captured[0..total], "payload-abc") != null) break;
                }
            }
            st.captured_len = total;
            _ = net_util.sendSocket(client, "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok");
        }
    };

    const thr = try std.Thread.spawn(.{}, ServerFn.run, .{&srv_state});

    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    var code_buf: [512]u8 = undefined;
    const js_code = try std.fmt.bufPrint(&code_buf,
        \\(function() {{
        \\  const res = fetch('http://127.0.0.1:{d}/hook', {{
        \\    method: 'POST',
        \\    headers: {{
        \\      'Authorization': 'Bearer secret-tok',
        \\      'X-Test-Header': 'hello-zig',
        \\      'Content-Type': 'text/plain'
        \\    }},
        \\    body: 'payload-abc'
        \\  }});
        \\  return res.status === 200 && res.text() === 'ok';
        \\}})()
    , .{port});

    const ok = engine.evalRaw(js_code);
    if (!ok) {
        if (net_util.connectTcp(.{ 127, 0, 0, 1 }, port) catch null) |wfd| {
            net_util.closeSocket(wfd);
        }
    }
    thr.join();

    try testing.expect(ok);
    const req_str = srv_state.captured[0..srv_state.captured_len];
    try testing.expect(std.mem.indexOf(u8, req_str, "Bearer secret-tok") != null);
    try testing.expect(std.mem.indexOf(u8, req_str, "hello-zig") != null);
    try testing.expect(std.mem.indexOf(u8, req_str, "text/plain") != null);
    try testing.expect(std.mem.indexOf(u8, req_str, "payload-abc") != null);
}
