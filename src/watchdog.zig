const std = @import("std");
const config = @import("config.zig");
const launcher = @import("launcher.zig");
const script = @import("script.zig");
const sync = @import("sync.zig");
const time = @import("time.zig");

pub const BrowserWatchState = struct {
    consecutive_failures: u32 = 0,
    cooldown_until: i64 = 0,
    desired_running: bool = false,
};

pub const WatchdogService = struct {
    allocator: std.mem.Allocator,
    cfg: config.Config,
    states: []BrowserWatchState,
    running: std.atomic.Value(bool),
    script_engine: ?*script.ScriptEngine = null,
    mutex: sync.Mutex = .{},

    pub fn init(allocator: std.mem.Allocator, cfg: config.Config, s_engine: ?*script.ScriptEngine) !WatchdogService {
        const states = try allocator.alloc(BrowserWatchState, cfg.browsers.len);
        for (states) |*s| {
            s.* = .{
                .desired_running = !cfg.watchdog.lazy,
            };
        }

        return .{
            .allocator = allocator,
            .cfg = cfg,
            .states = states,
            .running = std.atomic.Value(bool).init(true),
            .script_engine = s_engine,
        };
    }

    pub fn deinit(self: *WatchdogService) void {
        self.allocator.free(self.states);
    }

    pub fn setBrowserDesired(self: *WatchdogService, port: u16, desired: bool) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        for (self.cfg.browsers, 0..) |b, i| {
            if (b.target_port == port) {
                self.states[i].desired_running = desired;
                if (!desired) {
                    self.states[i].consecutive_failures = 0;
                }
                break;
            }
        }
    }

    pub fn isBrowserDesired(self: *WatchdogService, port: u16) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        for (self.cfg.browsers, 0..) |b, i| {
            if (b.target_port == port) {
                return self.states[i].desired_running;
            }
        }
        return false;
    }

    pub fn isBrowserInCooldown(self: *WatchdogService, port: u16) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        const now = time.getTimestamp();
        for (self.cfg.browsers, 0..) |b, i| {
            if (b.target_port == port) {
                return now < self.states[i].cooldown_until;
            }
        }
        return false;
    }

    pub fn isBrowserInCooldownByName(self: *WatchdogService, name: []const u8) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        const now = time.getTimestamp();
        for (self.cfg.browsers, 0..) |b, i| {
            if (std.mem.eql(u8, b.name, name)) {
                return now < self.states[i].cooldown_until;
            }
        }
        return false;
    }

    pub fn setBrowserCooldown(self: *WatchdogService, port: u16, seconds: u32) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const now = time.getTimestamp();
        for (self.cfg.browsers, 0..) |b, i| {
            if (b.target_port == port) {
                self.states[i].cooldown_until = now + @as(i64, seconds);
                std.log.info("[WATCHDOG] Browser {s} (port {d}) placed in cooldown for {d}s", .{ b.name, port, seconds });
                break;
            }
        }
    }

    pub fn clearBrowserCooldown(self: *WatchdogService, port: u16) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        for (self.cfg.browsers, 0..) |b, i| {
            if (b.target_port == port) {
                self.states[i].cooldown_until = 0;
                self.states[i].consecutive_failures = 0;
                break;
            }
        }
    }

    pub fn setBrowserCooldownByName(self: *WatchdogService, name: []const u8, seconds: u32) ?u16 {
        self.mutex.lock();
        defer self.mutex.unlock();
        const now = time.getTimestamp();
        for (self.cfg.browsers, 0..) |b, i| {
            if (std.mem.eql(u8, b.name, name)) {
                self.states[i].cooldown_until = now + @as(i64, seconds);
                std.log.info("[WATCHDOG] Browser {s} (port {d}) placed in cooldown for {d}s", .{ b.name, b.target_port, seconds });
                return b.target_port;
            }
        }
        return null;
    }

    pub fn consumeExpiredCooldown(state: *BrowserWatchState, now: i64) bool {
        if (state.cooldown_until > 0 and now >= state.cooldown_until) {
            state.cooldown_until = 0;
            state.consecutive_failures = 0;
            return true;
        }
        return false;
    }

    pub fn shouldDeferRestartForLiveProcess(live_pid_present: bool, failure_count: u32, max_failures: u32) bool {
        return live_pid_present and failure_count == 1 and (failure_count + 1) < max_failures;
    }

    pub fn start(self: *WatchdogService) !void {
        if (!self.cfg.watchdog.enabled) {
            std.log.info("[WATCHDOG] Disabled by configuration.", .{});
            return;
        }
        const thread = try std.Thread.spawn(.{}, runLoop, .{self});
        thread.detach();
    }

    fn runLoop(self: *WatchdogService) void {
        const interval_us = @as(u32, self.cfg.watchdog.interval_seconds) * 1000 * 1000;

        // Initial sweep to ensure all enabled browsers are started (only if not lazy)
        if (!self.cfg.watchdog.lazy) {
            for (self.cfg.browsers, 0..) |b, i| {
                if (!b.enabled) continue;
                launcher.ensureRunning(self.allocator, b, self.script_engine, false) catch |err| {
                    std.log.warn("[WATCHDOG] Initial start failed for {s}: {any}", .{ b.name, err });
                    self.mutex.lock();
                    self.states[i].consecutive_failures += 1;
                    self.mutex.unlock();
                };
            }
        }

        while (self.running.load(.acquire)) {
            time.sleepUs(interval_us);
            if (!self.running.load(.acquire)) break;
            if (!self.cfg.watchdog.auto_restart) continue;

            const now = time.getTimestamp();

            for (self.cfg.browsers, 0..) |b, i| {
                if (!b.enabled) continue;

                // Snapshot state before any blocking network I/O
                self.mutex.lock();
                const in_cooldown = now < self.states[i].cooldown_until;
                const cooldown_expired = if (!in_cooldown) consumeExpiredCooldown(&self.states[i], now) else false;
                const desired = self.states[i].desired_running;
                self.mutex.unlock();

                if (in_cooldown) continue;
                if (cooldown_expired) {
                    std.log.info("[WATCHDOG] Cooldown expired for {s} (port {d}); resetting failure counter for recovery.", .{ b.name, b.target_port });
                }

                if (launcher.isBrowserHealthy(self.allocator, b.target_host, b.target_port)) {
                    const adoptable = launcher.isProcessAdoptable(self.allocator, b);
                    self.mutex.lock();
                    if (self.states[i].consecutive_failures > 0) {
                        self.states[i].consecutive_failures = 0;
                        self.states[i].cooldown_until = 0;
                        std.log.info("[WATCHDOG] Browser {s} (port {d}) is healthy again.", .{ b.name, b.target_port });
                    }
                    if (adoptable and !launcher.isStopping(b.target_port)) {
                        self.states[i].desired_running = true;
                    }
                    self.mutex.unlock();
                    continue;
                }

                // Do not auto-spawn idle/culled browsers in lazy mode unless previously requested
                if (self.cfg.watchdog.lazy and !desired) {
                    continue;
                }

                const live_pid = launcher.getLiveTrackedPid(self.allocator, b);

                self.mutex.lock();
                if ((self.cfg.watchdog.lazy and !self.states[i].desired_running) or (now < self.states[i].cooldown_until)) {
                    self.mutex.unlock();
                    continue;
                }

                self.states[i].consecutive_failures += 1;
                const failure_count = self.states[i].consecutive_failures;
                std.log.warn("[WATCHDOG] Browser {s} (port {d}) is down! Failure {d}/{d}", .{
                    b.name,
                    b.target_port,
                    failure_count,
                    self.cfg.watchdog.max_consecutive_failures,
                });

                if (failure_count >= self.cfg.watchdog.max_consecutive_failures) {
                    self.states[i].cooldown_until = now + @as(i64, self.cfg.watchdog.cooldown_seconds);
                    self.mutex.unlock();
                    std.log.err("[WATCHDOG] Browser {s} exceeded max consecutive failures ({d}). Cooling down for {d}s to prevent thrashing.", .{
                        b.name,
                        failure_count,
                        self.cfg.watchdog.cooldown_seconds,
                    });
                    continue;
                }
                self.mutex.unlock();

                if (shouldDeferRestartForLiveProcess(live_pid != null, failure_count, self.cfg.watchdog.max_consecutive_failures)) {
                    std.log.warn("[WATCHDOG] Browser {s} (port {d}, PID {d}) missed health check {d}/{d} while process is alive; deferring restart until next sweep", .{
                        b.name,
                        b.target_port,
                        live_pid.?,
                        failure_count,
                        self.cfg.watchdog.max_consecutive_failures,
                    });
                    continue;
                }

                // Attempt auto-restart outside the state lock
                launcher.ensureRunning(self.allocator, b, self.script_engine, true) catch |err| {
                    std.log.err("[WATCHDOG] Auto-restart failed for {s}: {any}", .{ b.name, err });
                };
            }
        }
    }
};
