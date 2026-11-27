const std = @import("std");
const config = @import("config.zig");
const watchdog = @import("watchdog.zig");
const reaper = @import("reaper.zig");
const testing = std.testing;

test "Watchdog: failure counter and cooldown circuit-breaker" {
    const allocator = testing.allocator;

    var browsers = try allocator.alloc(config.BrowserConfig, 1);
    browsers[0] = .{
        .name = "test_browser",
        .target_port = 9222,
        .listen_port = 9222,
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

    // Simulate 2 failures (below threshold)
    service.states[0].consecutive_failures += 1;
    service.states[0].consecutive_failures += 1;
    try testing.expectEqual(@as(u32, 2), service.states[0].consecutive_failures);
    try testing.expect(service.states[0].cooldown_until == 0);

    // Simulate 3rd failure (trips circuit breaker)
    service.states[0].consecutive_failures += 1;
    const now: i64 = 1000;
    if (service.states[0].consecutive_failures >= cfg.watchdog.max_consecutive_failures) {
        service.states[0].cooldown_until = now + @as(i64, cfg.watchdog.cooldown_seconds);
    }

    try testing.expectEqual(@as(u32, 3), service.states[0].consecutive_failures);
    try testing.expectEqual(@as(i64, 1060), service.states[0].cooldown_until);

    // Simulate recovery
    service.states[0].consecutive_failures = 0;
    service.states[0].cooldown_until = 0;
    try testing.expectEqual(@as(u32, 0), service.states[0].consecutive_failures);
    try testing.expectEqual(@as(i64, 0), service.states[0].cooldown_until);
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

    // Initially neither browser is in cooldown
    try testing.expect(!service.isBrowserInCooldown(9222));
    try testing.expect(!service.isBrowserInCooldown(9224));
    try testing.expect(!service.isBrowserInCooldownByName("chrome"));

    // Set cooldown on chrome
    service.setBrowserCooldown(9222, 45);
    try testing.expect(service.isBrowserInCooldown(9222));
    try testing.expect(service.isBrowserInCooldownByName("chrome"));
    try testing.expect(!service.isBrowserInCooldown(9224));

    // Set cooldown on edge by name
    const edge_port = service.setBrowserCooldownByName("edge", 30);
    try testing.expectEqual(@as(?u16, 9224), edge_port);
    try testing.expect(service.isBrowserInCooldown(9224));
    try testing.expect(service.isBrowserInCooldownByName("edge"));
}


test "Reaper: blank tab guard, idle cull guard, and active WebSocket tracking" {
    const allocator = testing.allocator;

    // 1. Protect sole anchor about:blank tab even past grace period; reap only extra blank tabs
    try testing.expect(!reaper.ReaperService.canReapBlankTab(2, 1, 1, 60, 30));
    try testing.expect(reaper.ReaperService.canReapBlankTab(3, 2, 1, 60, 30));
    try testing.expect(!reaper.ReaperService.canReapBlankTab(3, 2, 1, 10, 30));
    try testing.expect(!reaper.ReaperService.canReapBlankTab(1, 1, 1, 60, 30));

    // 2. Do not idle-cull while WebSockets are active or non-blank tabs are open
    try testing.expect(!reaper.ReaperService.shouldCullIdleBrowser(300, true, 1, 0, 1, 100, 500));
    try testing.expect(!reaper.ReaperService.shouldCullIdleBrowser(300, true, 1, 1, 0, 100, 500));
    try testing.expect(!reaper.ReaperService.shouldCullIdleBrowser(300, true, 1, 0, 0, 300, 500));
    try testing.expect(reaper.ReaperService.shouldCullIdleBrowser(300, true, 1, 0, 0, 100, 500));

    // 3. Atomic WebSocket refcounting on ReaperService
    var browsers = try allocator.alloc(config.BrowserConfig, 1);
    browsers[0] = .{
        .name = "chrome",
        .target_port = 9222,
        .listen_port = 9222,
    };
    var cfg = config.Config{ .browsers = browsers };
    defer cfg.deinit(allocator);

    var s_engine = try @import("script.zig").ScriptEngine.init(allocator, "");
    defer s_engine.deinit();

    var r_svc = try reaper.ReaperService.init(allocator, cfg, null, &s_engine);
    defer r_svc.deinit();

    try testing.expectEqual(@as(usize, 0), r_svc.activeWebSocketCount(9222));
    r_svc.beginWebSocket(9222);
    r_svc.beginWebSocket(9222);
    try testing.expectEqual(@as(usize, 2), r_svc.activeWebSocketCount(9222));
    try testing.expect(r_svc.statuses[0].last_active_time > 0);
    r_svc.endWebSocket(9222);
    try testing.expectEqual(@as(usize, 1), r_svc.activeWebSocketCount(9222));
    r_svc.endWebSocket(9222);
    r_svc.endWebSocket(9222); // Clamp safely at zero
    try testing.expectEqual(@as(usize, 0), r_svc.activeWebSocketCount(9222));
}
