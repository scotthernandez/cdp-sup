const std = @import("std");
const launcher = @import("launcher.zig");
const net_util = @import("net_util.zig");
const script = @import("script.zig");

pub const DomainRule = struct {
    domain: []const u8,
    browser: []const u8,
};

pub const BrowserConfig = struct {
    name: []const u8,
    target_port: u16 = 0, // 0 = auto-allocate from base_port
    listen_port: u16 = 0, // Defaults to target_port if omitted or 0
    target_host: []const u8 = "127.0.0.1",
    executable: []const u8 = "auto",
    user_data_dir: []const u8 = "",
    extra_args: []const []const u8 = &.{},
    enabled: bool = true,

    pub fn getListenPort(self: BrowserConfig) u16 {
        return if (self.listen_port != 0) self.listen_port else self.target_port;
    }
};

pub const ReaperConfig = struct {
    enabled: bool = true,
    interval_seconds: u32 = 60,
    keep_minimum_tabs: usize = 1,
    blank_tab_grace_seconds: u32 = 30,
};

pub const WatchdogConfig = struct {
    enabled: bool = true,
    interval_seconds: u32 = 5,
    auto_restart: bool = true,
    max_consecutive_failures: u32 = 3,
    cooldown_seconds: u32 = 60,
    lazy: bool = true, // If true, browsers are not spawned until requested by a client
    idle_timeout_seconds: u32 = 0, // 0 = disabled; if > 0, auto-culls idle browsers
};

pub const Config = struct {
    bind_address: []const u8 = "0.0.0.0",
    lan_ip: []const u8 = "0.0.0.0",
    base_port: u16 = 9222,
    status_port: u16 = 9220,
    script_path: []const u8 = "config.js",
    browsers: []BrowserConfig = &.{},
    domain_rules: []const DomainRule = &.{},
    reaper: ReaperConfig = .{},
    watchdog: WatchdogConfig = .{},
    is_allocated: bool = false,

    pub fn deinit(self: *Config, allocator: std.mem.Allocator) void {
        if (self.browsers.len > 0) {
            if (self.is_allocated) {
                for (self.browsers) |*b| {
                    allocator.free(b.name);
                    allocator.free(b.executable);
                    allocator.free(b.user_data_dir);
                    for (b.extra_args) |arg| {
                        allocator.free(arg);
                    }
                    allocator.free(b.extra_args);
                }
            }
            allocator.free(self.browsers);
            self.browsers = &.{};
        }
        if (self.domain_rules.len > 0) {
            allocator.free(self.domain_rules);
            self.domain_rules = &.{};
        }
    }
};

pub fn getDefaultConfig(allocator: std.mem.Allocator) !Config {
    _ = allocator;
    return Config{
        .bind_address = "0.0.0.0",
        .lan_ip = "0.0.0.0",
        .base_port = 9222,
        .status_port = 9220,
        .script_path = "config.js",
        .browsers = &.{},
        .domain_rules = &.{},
        .reaper = .{},
        .watchdog = .{},
    };
}

pub fn finalizeTopology(
    allocator: std.mem.Allocator,
    cfg: *Config,
    s_engine: ?*script.ScriptEngine,
) !void {
    const bind_ip = net_util.parseIpv4(cfg.bind_address);
    var current_port = cfg.base_port;

    if (s_engine) |se| {
        const discovered = try se.evalConfigureBrowsers(
            allocator,
            cfg.browsers,
            cfg.base_port,
            cfg.bind_address,
            cfg.lan_ip,
        );
        defer {
            for (discovered) |*d| d.deinit(allocator);
            allocator.free(discovered);
        }

        if (discovered.len > 0) {
            cfg.deinit(allocator);

            var new_browsers = try allocator.alloc(BrowserConfig, discovered.len);
            for (discovered, 0..) |d, i| {
                var target_port = d.target_port;
                if (target_port == 0) {
                    target_port = net_util.findNextAvailablePort(bind_ip, current_port, 100) orelse current_port;
                    current_port = target_port + 1;
                }

                var flags_copy = try allocator.alloc([]const u8, d.flags.len);
                for (d.flags, 0..) |fl, fl_idx| {
                    flags_copy[fl_idx] = try allocator.dupe(u8, fl);
                }

                new_browsers[i] = .{
                    .name = try allocator.dupe(u8, d.name),
                    .target_port = target_port,
                    .listen_port = target_port,
                    .target_host = "127.0.0.1",
                    .executable = try allocator.dupe(u8, d.executable),
                    .user_data_dir = try allocator.dupe(u8, d.user_data_dir),
                    .extra_args = flags_copy,
                    .enabled = d.enabled,
                };
            }
            cfg.browsers = new_browsers;
            cfg.is_allocated = true;
            return;
        }
    }

    // Fallback: If no script engine, allocate ports sequentially for configured browsers
    for (cfg.browsers) |*b| {
        if (b.target_port == 0) {
            b.target_port = net_util.findNextAvailablePort(bind_ip, current_port, 100) orelse current_port;
            current_port = b.target_port + 1;
        }
        if (b.listen_port == 0) {
            b.listen_port = b.target_port;
        }
    }
}

pub fn loadConfig(allocator: std.mem.Allocator, path: []const u8) !Config {
    const max_size = 64 * 1024;
    const content = script.readFileAlloc(allocator, path, max_size) catch |err| {
        if (err == error.FileNotFound) {
            return try getDefaultConfig(allocator);
        }
        return err;
    };
    defer allocator.free(content);

    const parsed = std.json.parseFromSlice(Config, allocator, content, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch |err| {
        std.log.warn("Failed to parse config file '{s}' ({any}), falling back to auto-discovery.", .{ path, err });
        return try getDefaultConfig(allocator);
    };

    const cfg = parsed.value;
    for (cfg.browsers) |*b| {
        if (b.listen_port == 0) {
            b.listen_port = b.target_port;
        }
    }

    return cfg;
}
