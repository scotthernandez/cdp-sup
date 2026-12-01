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

test "ScriptEngine: on_launch() returns LaunchResult" {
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

test "ScriptEngine: evalConfigureBrowsers validates topology enrichment" {
    const allocator = testing.allocator;
    var engine = try script.ScriptEngine.init(allocator, "");
    defer engine.deinit();

    const discovered = try engine.evalConfigureBrowsers(allocator, &.{}, 19500, "0.0.0.0", "127.0.0.1");
    defer {
        for (discovered) |*d| d.deinit(allocator);
        allocator.free(discovered);
    }

    try testing.expect(discovered.len >= 1);
    try testing.expectEqualStrings("chrome", discovered[0].name);
    try testing.expect(discovered[0].flags.len >= 2);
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
            \\function configure_browsers() {
            \\  return [{ name: "chrome", target_port: 9222, enabled: true }];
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
}
