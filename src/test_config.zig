const std = @import("std");
const config = @import("config.zig");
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
        \\function configure_browsers(configured, ctx) {
        \\  return [{
        \\    name: "auto_port_browser",
        \\    target_port: 0,
        \\    executable: "dummy_exe",
        \\    user_data_dir: "dummy_dir",
        \\    flags: ["--remote-debugging-port=0"],
        \\    enabled: true
        \\  }];
        \\}
    );

    try config.finalizeTopology(allocator, &cfg, &s_engine);

    try testing.expectEqual(@as(usize, 1), cfg.browsers.len);
    try testing.expectEqualStrings("auto_port_browser", cfg.browsers[0].name);
    try testing.expect(cfg.browsers[0].target_port >= 29500);
    try testing.expectEqual(cfg.browsers[0].target_port, cfg.browsers[0].listen_port);
    try testing.expectEqual(@as(usize, 1), cfg.browsers[0].extra_args.len);
}


test "Config: loadConfig parses JSON without leaking" {
    const allocator = testing.allocator;
    const cfg_path = "/tmp/cdp_sup_test_config.json";
    try script.writeFile(cfg_path,
        \\{
        \\  "bind_address": "127.0.0.1",
        \\  "lan_ip": "127.0.0.1",
        \\  "status_port": 9440,
        \\  "browsers": [
        \\    {
        \\      "name": "chrome",
        \\      "target_port": 9442,
        \\      "user_data_dir": "./data/test_chrome",
        \\      "extra_args": ["--mute-audio"]
        \\    }
        \\  ],
        \\  "domain_rules": [
        \\    { "domain": "example.com", "browser": "chrome" }
        \\  ],
        \\  "reaper": { "orphan_tab_grace_seconds": 90 },
        \\  "watchdog": { "idle_timeout_seconds": 600 }
        \\}
    );

    var cfg = try config.loadConfig(allocator, cfg_path);
    defer cfg.deinit(allocator);

    try testing.expectEqual(@as(u16, 9440), cfg.status_port);
    try testing.expectEqual(@as(u32, 90), cfg.reaper.orphan_tab_grace_seconds);
    try testing.expectEqual(@as(u32, 600), cfg.watchdog.idle_timeout_seconds);
    try testing.expectEqual(@as(usize, 1), cfg.browsers.len);
    try testing.expectEqualStrings("--mute-audio", cfg.browsers[0].extra_args[0]);
    try testing.expectEqual(@as(usize, 1), cfg.domain_rules.len);
    try testing.expectEqualStrings("example.com", cfg.domain_rules[0].domain);
}
