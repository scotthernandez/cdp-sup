const std = @import("std");
const config = @import("config.zig");
const watchdog = @import("watchdog.zig");
const reaper = @import("reaper.zig");
const testing = std.testing;

test "Watchdog: failure counter and cooldown circuit-breaker" {
    const allocator = testing.allocator;

    var browsers = try allocator.alloc(config.BrowserConfig, 1);
    browsers[0] = .{
        .name = "test_chrome",
        .target_port = 9222,
        .listen_port = 9222,
        .enabled = true,
    };

    var cfg = config.Config{
        .browsers = browsers,
        .watchdog = .{
            .enabled = true,
            .interval_seconds = 5,
            .auto_restart = true,
            .max_consecutive_failures = 3,
            .cooldown_seconds = 60,
        },
    };
    defer cfg.deinit(allocator);

    var service = try watchdog.WatchdogService.init(allocator, cfg, null);
    defer service.deinit();

    try testing.expectEqual(@as(usize, 1), service.states.len);
    try testing.expectEqual(@as(u32, 0), service.states[0].consecutive_failures);
    try testing.expectEqual(@as(i64, 0), service.states[0].cooldown_until);

    try testing.expect(!service.isBrowserInCooldown(9222));

    service.states[0].consecutive_failures += 1;
    service.states[0].consecutive_failures += 1;
    try testing.expectEqual(@as(u32, 2), service.states[0].consecutive_failures);
    try testing.expect(!service.isBrowserInCooldown(9222));

    service.states[0].consecutive_failures += 1;
    if (service.states[0].consecutive_failures >= cfg.watchdog.max_consecutive_failures) {
        service.states[0].cooldown_until = @import("time.zig").getTimestamp() + @as(i64, cfg.watchdog.cooldown_seconds);
    }

    try testing.expect(service.isBrowserInCooldown(9222));

    service.states[0].consecutive_failures = 0;
    service.states[0].cooldown_until = 0;
    try testing.expect(!service.isBrowserInCooldown(9222));
    try testing.expectEqual(@as(u32, 0), service.states[0].consecutive_failures);
}

test "Watchdog: isBrowserInCooldown and setBrowserCooldownByName" {
    const allocator = testing.allocator;

    var browsers = try allocator.alloc(config.BrowserConfig, 2);
    browsers[0] = .{
        .name = "chrome",
        .target_port = 9222,
        .listen_port = 9222,
    };
    browsers[1] = .{
        .name = "edge",
        .target_port = 9224,
        .listen_port = 9224,
    };

    var cfg = config.Config{
        .browsers = browsers,
        .watchdog = .{
            .enabled = true,
            .cooldown_seconds = 45,
        },
    };
    defer cfg.deinit(allocator);

    var service = try watchdog.WatchdogService.init(allocator, cfg, null);
    defer service.deinit();

    try testing.expect(!service.isBrowserInCooldown(9222));
    try testing.expect(!service.isBrowserInCooldown(9224));
    try testing.expect(!service.isBrowserInCooldownByName("chrome"));

    service.setBrowserCooldown(9222, 45);
    try testing.expect(service.isBrowserInCooldown(9222));
    try testing.expect(service.isBrowserInCooldownByName("chrome"));
    try testing.expect(!service.isBrowserInCooldown(9224));

    const edge_port = service.setBrowserCooldownByName("edge", 30);
    try testing.expectEqual(@as(?u16, 9224), edge_port);
    try testing.expect(service.isBrowserInCooldown(9224));
    try testing.expect(service.isBrowserInCooldownByName("edge"));
}

test "Watchdog: desired_running tracks lazy activation and clear on cull" {
    const allocator = testing.allocator;

    var browsers = try allocator.alloc(config.BrowserConfig, 1);
    browsers[0] = .{ .name = "chrome", .target_port = 9222, .listen_port = 9222 };
    var cfg = config.Config{
        .browsers = browsers,
        .watchdog = .{ .lazy = true },
    };
    defer cfg.deinit(allocator);

    var service = try watchdog.WatchdogService.init(allocator, cfg, null);
    defer service.deinit();

    try testing.expect(!service.isBrowserDesired(9222));
    service.setBrowserDesired(9222, true);
    service.states[0].consecutive_failures = 2;
    try testing.expect(service.isBrowserDesired(9222));

    service.setBrowserDesired(9222, false);
    try testing.expect(!service.isBrowserDesired(9222));
    try testing.expectEqual(@as(u32, 0), service.states[0].consecutive_failures);
}

test "Reaper: blank tab guard, orphan expiration, per-browser isolation, and idle cull guard" {
    const allocator = testing.allocator;

    // 1. Blank URL recognition across Chromium variants
    try testing.expect(reaper.ReaperService.isBlankUrl(""));
    try testing.expect(reaper.ReaperService.isBlankUrl("about:blank"));
    try testing.expect(reaper.ReaperService.isBlankUrl("chrome://newtab/"));
    try testing.expect(reaper.ReaperService.isBlankUrl("edge://newtab/"));
    try testing.expect(reaper.ReaperService.isBlankUrl("brave://newtab/"));
    try testing.expect(!reaper.ReaperService.isBlankUrl("https://example.com"));

    // 2. Protect sole anchor blank tab; reap only extra blank tabs past grace
    try testing.expect(!reaper.ReaperService.canReapBlankTab(2, 1, 1, 60, 30));
    try testing.expect(reaper.ReaperService.canReapBlankTab(3, 2, 1, 60, 30));
    try testing.expect(!reaper.ReaperService.canReapBlankTab(3, 2, 1, 10, 30));
    try testing.expect(!reaper.ReaperService.canReapBlankTab(1, 1, 1, 60, 30));

    // 3. Orphan non-blank tab countdown/expiration when active_ws_count == 0
    try testing.expect(reaper.ReaperService.shouldStartOrphanCountdown(false, 0));
    try testing.expect(!reaper.ReaperService.shouldStartOrphanCountdown(false, 1));
    try testing.expect(!reaper.ReaperService.shouldStartOrphanCountdown(true, 0));
    try testing.expect(!reaper.ReaperService.isOrphanTabExpired(100, 150, 60, 0));
    try testing.expect(reaper.ReaperService.isOrphanTabExpired(100, 160, 60, 0));
    try testing.expect(!reaper.ReaperService.isOrphanTabExpired(100, 200, 60, 1));

    // 4. Idle-cull allowed only when active_ws_count == 0, no non-blank tabs, tabs <= minimum, past timeout
    try testing.expect(!reaper.ReaperService.shouldCullIdleBrowser(300, true, 1, 1, 0, 1, 100, 500));
    try testing.expect(!reaper.ReaperService.shouldCullIdleBrowser(300, true, 0, 1, 0, 1, 300, 500));
    try testing.expect(!reaper.ReaperService.shouldCullIdleBrowser(300, true, 0, 1, 1, 1, 100, 500)); // non-blank tab protects
    try testing.expect(!reaper.ReaperService.shouldCullIdleBrowser(300, true, 0, 2, 0, 1, 100, 500)); // extra blank tab above keep_minimum_tabs protects
    try testing.expect(reaper.ReaperService.shouldCullIdleBrowser(300, true, 0, 1, 0, 1, 100, 500));
    try testing.expect(reaper.ReaperService.shouldCullIdleBrowser(300, true, 0, 0, 0, 1, 100, 500));

    // 5. Per-browser tab tracker isolation and WS refcounting
    var browsers = try allocator.alloc(config.BrowserConfig, 2);
    browsers[0] = .{ .name = "chrome", .target_port = 9222, .listen_port = 9222 };
    browsers[1] = .{ .name = "edge", .target_port = 9223, .listen_port = 9223 };
    var cfg = config.Config{ .browsers = browsers };
    defer cfg.deinit(allocator);

    var s_engine = try @import("script.zig").ScriptEngine.init(allocator, "");
    defer s_engine.deinit();

    var r_svc = try reaper.ReaperService.init(allocator, cfg, null, &s_engine);
    defer r_svc.deinit();

    var tab_a = reaper.TrackedTab{ .first_seen = 100, .idle_since = 0 };
    @memcpy(tab_a.id[0..5], "tab_a");
    tab_a.id_len = 5;
    try r_svc.statuses[0].tracked_tabs.append(allocator, tab_a);

    var tab_b = reaper.TrackedTab{ .first_seen = 100, .idle_since = 0 };
    @memcpy(tab_b.id[0..5], "tab_b");
    tab_b.id_len = 5;
    try r_svc.statuses[1].tracked_tabs.append(allocator, tab_b);

    // Pruning browser 1 does not touch browser 0's tracked tabs
    reaper.ReaperService.pruneTrackedTabs(&r_svc.statuses[1].tracked_tabs, &.{});
    try testing.expectEqual(@as(usize, 0), r_svc.statuses[1].tracked_tabs.items.len);
    try testing.expectEqual(@as(usize, 1), r_svc.statuses[0].tracked_tabs.items.len);

    try testing.expectEqual(@as(usize, 0), r_svc.activeWebSocketCount(9222));
    r_svc.beginWebSocket(9222);
    r_svc.beginWebSocket(9222);
    try testing.expectEqual(@as(usize, 2), r_svc.activeWebSocketCount(9222));
    try testing.expect(r_svc.statuses[0].last_active_time > 0);
    r_svc.endWebSocket(9222);
    try testing.expectEqual(@as(usize, 1), r_svc.activeWebSocketCount(9222));
    r_svc.endWebSocket(9222);
    r_svc.endWebSocket(9222);
    try testing.expectEqual(@as(usize, 0), r_svc.activeWebSocketCount(9222));
}


test "Launcher: appendUniqueArg deduplicates flags while preserving order" {
    const allocator = testing.allocator;
    var argv = std.ArrayList([]const u8).empty;
    defer argv.deinit(allocator);

    try argv.append(allocator, "/usr/bin/chromium");
    try @import("launcher.zig").appendUniqueArg(&argv, allocator, "--no-sandbox");
    try @import("launcher.zig").appendUniqueArg(&argv, allocator, "--ozone-platform=x11");
    try @import("launcher.zig").appendUniqueArg(&argv, allocator, "--no-sandbox");
    try testing.expectEqual(@as(usize, 3), argv.items.len);
    try testing.expectEqualStrings("--ozone-platform=x11", argv.items[2]);
}

test "Reaper: shouldNotifyChallenge deduplicates repeats inside window" {
    try testing.expect(reaper.ReaperService.shouldNotifyChallenge("", "T1", 0, 1000));
    try testing.expect(!reaper.ReaperService.shouldNotifyChallenge("T1", "T1", 1000, 1200));
    try testing.expect(reaper.ReaperService.shouldNotifyChallenge("T1", "T2", 1000, 1200));
    try testing.expect(reaper.ReaperService.shouldNotifyChallenge("T1", "T1", 1000, 1700));
}

test "Watchdog: cooldown expiry resets failures and defers first timeout for live PID" {
    var st = watchdog.BrowserWatchState{
        .consecutive_failures = 3,
        .cooldown_until = 1000,
        .desired_running = true,
    };

    try testing.expect(!watchdog.WatchdogService.consumeExpiredCooldown(&st, 999));
    try testing.expectEqual(@as(u32, 3), st.consecutive_failures);
    try testing.expectEqual(@as(i64, 1000), st.cooldown_until);

    try testing.expect(watchdog.WatchdogService.consumeExpiredCooldown(&st, 1000));
    try testing.expectEqual(@as(u32, 0), st.consecutive_failures);
    try testing.expectEqual(@as(i64, 0), st.cooldown_until);

    try testing.expect(!watchdog.WatchdogService.consumeExpiredCooldown(&st, 1050));

    try testing.expect(watchdog.WatchdogService.shouldDeferRestartForLiveProcess(true, 1, 3));
    try testing.expect(!watchdog.WatchdogService.shouldDeferRestartForLiveProcess(false, 1, 3));
    try testing.expect(!watchdog.WatchdogService.shouldDeferRestartForLiveProcess(true, 2, 3));
    try testing.expect(!watchdog.WatchdogService.shouldDeferRestartForLiveProcess(true, 1, 2));
}

test "Reaper: case-insensitive challenge detection and provider classification" {
    try testing.expect(reaper.ReaperService.isChallenge("just a moment...", "https://example.com"));
    try testing.expectEqualStrings("cloudflare", reaper.ReaperService.identifyChallenge("just a moment...", "https://example.com"));

    try testing.expect(reaper.ReaperService.isChallenge("Checking browser", "https://example.com/DATADOME/check"));
    try testing.expectEqualStrings("datadome", reaper.ReaperService.identifyChallenge("Checking browser", "https://example.com/DATADOME/check"));

    try testing.expect(reaper.ReaperService.isChallenge("Press & Hold to confirm", "https://example.com"));
    try testing.expectEqualStrings("perimeterx", reaper.ReaperService.identifyChallenge("Press & Hold to confirm", "https://example.com"));

    try testing.expect(reaper.ReaperService.isChallenge("access denied", "https://example.com/_sec/cp_challenge"));
    try testing.expectEqualStrings("akamai", reaper.ReaperService.identifyChallenge("access denied", "https://example.com/_sec/cp_challenge"));

    try testing.expect(reaper.ReaperService.isChallenge("Loading", "https://example.com/149e9513-01fa-4fb0-aad4-566afd725d1b/2d206a39-8ed7-437e-a3be-862e0f06eea3/kpsdk/fp"));
    try testing.expectEqualStrings("kasada", reaper.ReaperService.identifyChallenge("Loading", "https://example.com/kpsdk/fp"));

    try testing.expect(reaper.ReaperService.isChallenge("Verify", "https://example.com/recaptcha/api2"));
    try testing.expectEqualStrings("recaptcha", reaper.ReaperService.identifyChallenge("Verify", "https://example.com/recaptcha/api2"));

    try testing.expect(reaper.ReaperService.isChallenge("bot detection", "https://example.com"));
    try testing.expectEqualStrings("generic", reaper.ReaperService.identifyChallenge("bot detection", "https://example.com"));

    try testing.expect(!reaper.ReaperService.isChallenge("Dashboard - Example", "https://example.com/app"));
}

test "Launcher: appendWindowsQuotedArg quotes spaces, embedded quotes, and backslashes" {
    const allocator = testing.allocator;
    const launcher = @import("launcher.zig");

    const cases = [_]struct { input: []const u8, expected: []const u8 }{
        .{ .input = "--headless=new", .expected = "--headless=new" },
        .{ .input = "", .expected = "\"\"" },
        .{ .input = "C:\\Program Files\\chrome.exe", .expected = "\"C:\\Program Files\\chrome.exe\"" },
        .{ .input = "foo \"bar\" baz", .expected = "\"foo \\\"bar\\\" baz\"" },
        .{ .input = "C:\\path with space\\", .expected = "\"C:\\path with space\\\\\"" },
        .{ .input = "val\\\"quoted", .expected = "\"val\\\\\\\"quoted\"" },
    };

    for (cases) |tc| {
        var buf = std.ArrayList(u8).empty;
        defer buf.deinit(allocator);
        try launcher.appendWindowsQuotedArg(&buf, allocator, tc.input);
        try testing.expectEqualStrings(tc.expected, buf.items);
    }
}

test "Launcher: resolveUserDataDir creates nested directories and PID anchor round-trips" {
    const allocator = testing.allocator;
    const launcher = @import("launcher.zig");

    const base_tmp = "/tmp/cdp_sup_nested_test";
    const nested = "/tmp/cdp_sup_nested_test/level1/level2/profile";
    std.Io.Dir.cwd().deleteTree(testing.io, base_tmp) catch {};
    defer std.Io.Dir.cwd().deleteTree(testing.io, base_tmp) catch {};

    const resolved = try launcher.resolveUserDataDir(allocator, nested);
    defer allocator.free(resolved);

    try testing.expect(launcher.writePidFile(allocator, resolved, 424242));
    const read_back = launcher.readPidFile(allocator, resolved);
    try testing.expectEqual(@as(?u32, 424242), read_back);

    launcher.deletePidFile(resolved);
    try testing.expect(launcher.readPidFile(allocator, resolved) == null);

    // Missing parent directory returns false instead of silently succeeding
    try testing.expect(!launcher.writePidFile(allocator, "/tmp/cdp_sup_missing_dir_xyz/nope", 12345));
}
