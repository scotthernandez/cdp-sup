const std = @import("std");
const config = @import("config.zig");
const main = @import("main.zig");
const net_util = @import("net_util.zig");
const script = @import("script.zig");
const testing = std.testing;

test "Config: finalizeTopology assigns non-overlapping ports and profiles" {
    const allocator = testing.allocator;
    var cfg = try config.getDefaultConfig(allocator);
    defer cfg.deinit(allocator);

    var s_engine = try script.ScriptEngine.init(allocator, "");
    defer s_engine.deinit();

    try config.finalizeTopology(allocator, &cfg, &s_engine);

    try testing.expect(cfg.browsers.len >= 1);

    // Dynamically discovered first browser
    try testing.expect(cfg.browsers[0].name.len > 0);
    try testing.expect(cfg.browsers[0].target_port >= cfg.base_port);
    try testing.expectEqual(cfg.browsers[0].target_port, cfg.browsers[0].getListenPort());
    try testing.expect(cfg.browsers[0].user_data_dir.len > 0);

    // Gateway default
    try testing.expectEqual(@as(u16, 9220), cfg.status_port);
}

test "Config: parse JSON configuration with custom bind and ports" {
    const allocator = testing.allocator;

    const sample_json =
        \\{
        \\  "bind_address": "127.0.0.1",
        \\  "status_port": 9330,
        \\  "browsers": [
        \\    {
        \\      "name": "custom_chrome",
        \\      "target_port": 9332,
        \\      "listen_port": 9332,
        \\      "user_data_dir": "./data/custom"
        \\    }
        \\  ],
        \\  "reaper": {
        \\    "interval_seconds": 30,
        \\    "keep_minimum_tabs": 2
        \\  }
        \\}
    ;

    const parsed = try std.json.parseFromSlice(config.Config, allocator, sample_json, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    });
    defer parsed.deinit();

    const cfg = parsed.value;
    try testing.expectEqualStrings("127.0.0.1", cfg.bind_address);
    try testing.expectEqual(@as(u16, 9330), cfg.status_port);
    try testing.expectEqual(@as(usize, 1), cfg.browsers.len);
    try testing.expectEqualStrings("custom_chrome", cfg.browsers[0].name);
    try testing.expectEqual(@as(u16, 9332), cfg.browsers[0].target_port);
    try testing.expectEqual(@as(u32, 30), cfg.reaper.interval_seconds);
    try testing.expectEqual(@as(usize, 2), cfg.reaper.keep_minimum_tabs);
}

test "Config: getListenPort falls back to target_port when listen_port is 0" {
    const b = config.BrowserConfig{
        .name = "test_browser",
        .target_port = 9555,
        .listen_port = 0,
    };
    try testing.expectEqual(@as(u16, 9555), b.getListenPort());
}

test "Config: finalizeTopology allocates non-overlapping ports with base_port offset" {
    const allocator = testing.allocator;
    var cfg = try config.getDefaultConfig(allocator);
    cfg.base_port = 19200;
    defer cfg.deinit(allocator);

    var s_engine = try script.ScriptEngine.init(allocator, "");
    defer s_engine.deinit();

    try config.finalizeTopology(allocator, &cfg, &s_engine);

    try testing.expect(cfg.browsers.len >= 1);
    for (cfg.browsers, 0..) |b, i| {
        try testing.expect(b.target_port >= 19200);
        try testing.expect(b.extra_args.len >= 1);
        if (i > 0) {
            try testing.expect(b.target_port > cfg.browsers[i - 1].target_port);
        }
    }
}

test "Config: finalizeTopology allocates available port when target_port is 0" {
    const allocator = testing.allocator;
    var cfg = config.Config{
        .bind_address = "127.0.0.1",
        .base_port = 29500,
        .browsers = &.{},
    };
    defer cfg.deinit(allocator);

    var s_engine = try script.ScriptEngine.init(allocator, "");
    defer s_engine.deinit();

    // Inject a script rule that defines a browser with target_port: 0
    _ = s_engine.evalRaw(
        \\function configure() {
        \\  return {
        \\    browsers: [{
        \\      name: "auto_port_browser",
        \\      target_port: 0,
        \\      executable: "dummy_exe",
        \\      user_data_dir: "dummy_dir",
        \\      flags: ["--remote-debugging-port=0"],
        \\      enabled: true
        \\    }]
        \\  };
        \\}
    );

    try config.finalizeTopology(allocator, &cfg, &s_engine);

    try testing.expectEqual(@as(usize, 1), cfg.browsers.len);
    try testing.expectEqualStrings("auto_port_browser", cfg.browsers[0].name);
    try testing.expect(cfg.browsers[0].target_port >= 29500);
    try testing.expectEqual(cfg.browsers[0].target_port, cfg.browsers[0].listen_port);
    try testing.expectEqual(@as(usize, 1), cfg.browsers[0].extra_args.len);
}


test "Config: finalizeTopology rejects duplicate browser names and duplicate target ports" {
    const allocator = testing.allocator;

    {
        var cfg = config.Config{
            .bind_address = "127.0.0.1",
            .base_port = 29510,
            .browsers = &.{},
        };
        defer cfg.deinit(allocator);

        var s_engine = try script.ScriptEngine.init(allocator, "");
        defer s_engine.deinit();

        _ = s_engine.evalRaw(
            \\function configure() {
            \\  return {
            \\    browsers: [
            \\      { name: "dup", target_port: 29511, enabled: true },
            \\      { name: "dup", target_port: 29512, enabled: true }
            \\    ]
            \\  };
            \\}
        );

        try testing.expectError(error.DuplicateBrowserName, config.finalizeTopology(allocator, &cfg, &s_engine));
    }

    {
        var cfg = config.Config{
            .bind_address = "127.0.0.1",
            .base_port = 29520,
            .browsers = &.{},
        };
        defer cfg.deinit(allocator);

        var s_engine = try script.ScriptEngine.init(allocator, "");
        defer s_engine.deinit();

        _ = s_engine.evalRaw(
            \\function configure() {
            \\  return {
            \\    browsers: [
            \\      { name: "browser_1", target_port: 29525, enabled: true },
            \\      { name: "browser_2", target_port: 29525, enabled: true }
            \\    ]
            \\  };
            \\}
        );

        try testing.expectError(error.DuplicateTargetPort, config.finalizeTopology(allocator, &cfg, &s_engine));
    }
}

test "Config: finalizeTopology skips explicitly pinned ports during auto-allocation" {
    const allocator = testing.allocator;
    const pinned_port = net_util.findNextAvailablePort(.{ 127, 0, 0, 1 }, 29600, 100) orelse return error.NoPortAvailable;

    var cfg = config.Config{
        .bind_address = "127.0.0.1",
        .base_port = pinned_port,
        .browsers = &.{},
    };
    defer cfg.deinit(allocator);

    var s_engine = try script.ScriptEngine.init(allocator, "");
    defer s_engine.deinit();

    var js_buf: [512]u8 = undefined;
    const js_code = try std.fmt.bufPrint(&js_buf,
        \\function configure() {{
        \\  return {{
        \\    browsers: [
        \\      {{ name: "auto_one", target_port: 0, enabled: true }},
        \\      {{ name: "pinned_one", target_port: {d}, enabled: true }}
        \\    ]
        \\  }};
        \\}}
    , .{pinned_port});
    _ = s_engine.evalRaw(js_code);

    try config.finalizeTopology(allocator, &cfg, &s_engine);
    try testing.expectEqual(@as(usize, 2), cfg.browsers.len);
    try testing.expectEqual(pinned_port, cfg.browsers[1].target_port);
    try testing.expect(cfg.browsers[0].target_port != pinned_port);
    try testing.expect(cfg.browsers[0].target_port > pinned_port);
}

test "Config: applyAndFinalize enforces configure() supervisor overrides, CLI precedence, and validation" {
    const allocator = testing.allocator;

    // 1. configure() overrides supervisor settings and CLI overrides win
    {
        var cfg = try config.getDefaultConfig(allocator);
        defer cfg.deinit(allocator);

        var s_engine = try script.ScriptEngine.init(allocator, "");
        defer s_engine.deinit();

        _ = s_engine.evalRaw(
            \\function configure(cfg) {
            \\  return {
            \\    bind_address: "0.0.0.0",
            \\    lan_ip: "192.168.1.50",
            \\    status_port: 9330,
            \\    base_port: 29700,
            \\    log_file: "./data/from_js.log",
            \\    watchdog: { enabled: false, interval_seconds: 12, cooldown_seconds: 45, idle_timeout_seconds: 900, lazy: false },
            \\    reaper: { enabled: false, interval_seconds: 40, keep_minimum_tabs: 2, blank_tab_grace_seconds: 15, orphan_tab_grace_seconds: 75 },
            \\    browsers: [{ name: "chrome", target_port: 0, enabled: true }]
            \\  };
            \\}
        );

        try config.applyAndFinalize(allocator, &cfg, &s_engine, .{
            .bind = "127.0.0.1",
            .idle_timeout = 123,
            .log_file = "./data/from_cli.log",
        });

        try testing.expectEqualStrings("127.0.0.1", cfg.bind_address);
        try testing.expectEqualStrings("127.0.0.1", cfg.lan_ip);
        try testing.expectEqual(@as(u16, 9330), cfg.status_port);
        try testing.expectEqual(@as(u16, 29700), cfg.base_port);
        try testing.expectEqualStrings("./data/from_cli.log", cfg.log_file);
        try testing.expect(!cfg.watchdog.enabled);
        try testing.expectEqual(@as(u32, 12), cfg.watchdog.interval_seconds);
        try testing.expectEqual(@as(u32, 45), cfg.watchdog.cooldown_seconds);
        try testing.expectEqual(@as(u32, 123), cfg.watchdog.idle_timeout_seconds);
        try testing.expect(!cfg.watchdog.lazy);
        try testing.expect(!cfg.reaper.enabled);
        try testing.expectEqual(@as(u32, 40), cfg.reaper.interval_seconds);
        try testing.expectEqual(@as(usize, 2), cfg.reaper.keep_minimum_tabs);
        try testing.expectEqual(@as(u32, 15), cfg.reaper.blank_tab_grace_seconds);
        try testing.expectEqual(@as(u32, 75), cfg.reaper.orphan_tab_grace_seconds);
    }

    // 2. Without CLI overrides, configure() bind_address/log_file/idle_timeout apply and base_port skips status_port
    {
        var cfg = try config.getDefaultConfig(allocator);
        defer cfg.deinit(allocator);

        var s_engine = try script.ScriptEngine.init(allocator, "");
        defer s_engine.deinit();

        const gw_port = net_util.findNextAvailablePort(.{ 127, 0, 0, 1 }, 29750, 100) orelse return error.NoPortAvailable;
        var js_buf: [512]u8 = undefined;
        const js_code = try std.fmt.bufPrint(&js_buf,
            \\function configure() {{
            \\  return {{
            \\    bind_address: "127.0.0.1",
            \\    status_port: {d},
            \\    base_port: {d},
            \\    log_file: "./data/js_only.log",
            \\    watchdog: {{ idle_timeout_seconds: 444 }},
            \\    browsers: [{{ name: "edge", target_port: 0, enabled: true }}]
            \\  }};
            \\}}
        , .{ gw_port, gw_port });
        _ = s_engine.evalRaw(js_code);

        try config.applyAndFinalize(allocator, &cfg, &s_engine, .{});
        try testing.expectEqualStrings("127.0.0.1", cfg.bind_address);
        try testing.expectEqualStrings("127.0.0.1", cfg.lan_ip);
        try testing.expectEqualStrings("./data/js_only.log", cfg.log_file);
        try testing.expectEqual(@as(u32, 444), cfg.watchdog.idle_timeout_seconds);
        try testing.expect(cfg.browsers[0].target_port != gw_port);
        try testing.expect(cfg.browsers[0].target_port > gw_port);
    }

    // 3. Invalid supervisor config & gateway port collision errors
    const invalid_cases = [_]struct { js: []const u8, err: anyerror }{
        .{ .js = "function configure() { return { status_port: 0, browsers: [] }; }", .err = error.InvalidConfig },
        .{ .js = "function configure() { return { watchdog: { interval_seconds: 0 }, browsers: [] }; }", .err = error.InvalidConfig },
        .{ .js = "function configure() { return { reaper: { interval_seconds: 0 }, browsers: [] }; }", .err = error.InvalidConfig },
        .{ .js = "function configure() { return { status_port: 9220, browsers: [{ name: 'c', target_port: 9220 }] }; }", .err = error.PortConflictsWithGateway },
    };

    for (invalid_cases) |tc| {
        var cfg = try config.getDefaultConfig(allocator);
        defer cfg.deinit(allocator);
        var s_engine = try script.ScriptEngine.init(allocator, "");
        defer s_engine.deinit();
        _ = s_engine.evalRaw(tc.js);
        try testing.expectError(tc.err, config.applyAndFinalize(allocator, &cfg, &s_engine, .{}));
    }
}

test "CLI: parseCliArgs validates flags, ordering, and error conditions" {
    const ok_args = [_][]const u8{ "cdp-sup", "--test", "./examples/modular_config", "--env-file", ".env", "--idle-timeout", "120" };
    const opts = try main.parseCliArgs(&ok_args);
    try testing.expect(opts.run_test);
    try testing.expectEqualStrings("./examples/modular_config", opts.test_path.?);
    try testing.expectEqualStrings(".env", opts.env_file.?);
    try testing.expectEqual(@as(?u32, 120), opts.idle_timeout);

    const init_args = [_][]const u8{ "cdp-sup", "--init", "--force" };
    const init_opts = try main.parseCliArgs(&init_args);
    try testing.expect(init_opts.init);
    try testing.expect(init_opts.force);

    try testing.expectError(error.InvalidArguments, main.parseCliArgs(&[_][]const u8{ "cdp-sup", "--unknown-flag" }));
    try testing.expectError(error.InvalidArguments, main.parseCliArgs(&[_][]const u8{ "cdp-sup", "--idle-timeout", "not_a_number" }));
    try testing.expectError(error.InvalidArguments, main.parseCliArgs(&[_][]const u8{ "cdp-sup", "--config" }));
}
