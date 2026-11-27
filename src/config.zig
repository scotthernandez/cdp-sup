const std = @import("std");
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
    interval_seconds: u32 = 30,
    keep_minimum_tabs: usize = 1,
    blank_tab_grace_seconds: u32 = 30,
    orphan_tab_grace_seconds: u32 = 60,
};

pub const WatchdogConfig = struct {
    enabled: bool = true,
    interval_seconds: u32 = 5,
    auto_restart: bool = true,
    max_consecutive_failures: u32 = 3,
    cooldown_seconds: u32 = 60,
    lazy: bool = true, // If true, browsers are not spawned until requested by a client
    idle_timeout_seconds: u32 = 300, // 0 = disabled; default 300s auto-cull for idle managed browsers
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
    alloc_strings: bool = false,

    pub fn deinit(self: *Config, allocator: std.mem.Allocator) void {
        if (self.alloc_strings) {
            allocator.free(self.bind_address);
            allocator.free(self.lan_ip);
            allocator.free(self.script_path);
        }
        if (self.browsers.len > 0) {
            if (self.is_allocated) {
                for (self.browsers) |*b| {
                    allocator.free(b.name);
                    if (self.alloc_strings) allocator.free(b.target_host);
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
            if (self.alloc_strings) {
                for (self.domain_rules) |r| {
                    allocator.free(r.domain);
                    allocator.free(r.browser);
                }
            }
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
            // Preserve only browsers array replacement while respecting top-level strings
            if (cfg.browsers.len > 0) {
                if (cfg.is_allocated) {
                    for (cfg.browsers) |*b| {
                        allocator.free(b.name);
                        if (cfg.alloc_strings) allocator.free(b.target_host);
                        allocator.free(b.executable);
                        allocator.free(b.user_data_dir);
                        for (b.extra_args) |arg| allocator.free(arg);
                        allocator.free(b.extra_args);
                    }
                }
                allocator.free(cfg.browsers);
                cfg.browsers = &.{};
            }

            var new_browsers = try allocator.alloc(BrowserConfig, discovered.len);
            for (discovered, 0..) |d, i| {
                var target_port = d.target_port;
                if (target_port == 0) {
                    target_port = net_util.findNextAvailablePort(bind_ip, current_port, 100) orelse current_port;
                    current_port = target_port + 1;
                }

                var owned_args = try allocator.alloc([]const u8, d.flags.len);
                for (d.flags, 0..) |f, fi| {
                    owned_args[fi] = try allocator.dupe(u8, f);
                }

                new_browsers[i] = .{
                    .name = try allocator.dupe(u8, d.name),
                    .target_port = target_port,
                    .listen_port = target_port,
                    .target_host = if (cfg.alloc_strings) try allocator.dupe(u8, "127.0.0.1") else "127.0.0.1",
                    .executable = try allocator.dupe(u8, d.executable),
                    .user_data_dir = try allocator.dupe(u8, d.user_data_dir),
                    .extra_args = owned_args,
                    .enabled = d.enabled,
                };
            }

            cfg.browsers = new_browsers;
            cfg.is_allocated = true;
            return;
        }
    }

    // Fallback: allocate missing target_port/listen_port for static configs without JS results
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
    defer parsed.deinit();

    const src_cfg = parsed.value;
    var out = Config{
        .bind_address = try allocator.dupe(u8, src_cfg.bind_address),
        .lan_ip = try allocator.dupe(u8, src_cfg.lan_ip),
        .base_port = src_cfg.base_port,
        .status_port = src_cfg.status_port,
        .script_path = try allocator.dupe(u8, src_cfg.script_path),
        .reaper = src_cfg.reaper,
        .watchdog = src_cfg.watchdog,
        .is_allocated = true,
        .alloc_strings = true,
    };
    errdefer out.deinit(allocator);

    var owned_browsers = try allocator.alloc(BrowserConfig, src_cfg.browsers.len);
    var built_b: usize = 0;
    errdefer {
        for (owned_browsers[0..built_b]) |*ob| {
            allocator.free(ob.name);
            allocator.free(ob.target_host);
            allocator.free(ob.executable);
            allocator.free(ob.user_data_dir);
            for (ob.extra_args) |a| allocator.free(a);
            allocator.free(ob.extra_args);
        }
        allocator.free(owned_browsers);
    }

    for (src_cfg.browsers, 0..) |b, i| {
        var args_copy = try allocator.alloc([]const u8, b.extra_args.len);
        var built_a: usize = 0;
        errdefer {
            for (args_copy[0..built_a]) |a| allocator.free(a);
            allocator.free(args_copy);
        }
        for (b.extra_args, 0..) |a, ai| {
            args_copy[ai] = try allocator.dupe(u8, a);
            built_a = ai + 1;
        }
        owned_browsers[i] = .{
            .name = try allocator.dupe(u8, b.name),
            .target_port = b.target_port,
            .listen_port = if (b.listen_port != 0) b.listen_port else b.target_port,
            .target_host = try allocator.dupe(u8, b.target_host),
            .executable = try allocator.dupe(u8, b.executable),
            .user_data_dir = try allocator.dupe(u8, b.user_data_dir),
            .extra_args = args_copy,
            .enabled = b.enabled,
        };
        built_b = i + 1;
    }
    out.browsers = owned_browsers;

    var owned_rules = try allocator.alloc(DomainRule, src_cfg.domain_rules.len);
    var built_r: usize = 0;
    errdefer {
        for (owned_rules[0..built_r]) |r| {
            allocator.free(r.domain);
            allocator.free(r.browser);
        }
        allocator.free(owned_rules);
    }
    for (src_cfg.domain_rules, 0..) |r, i| {
        owned_rules[i] = .{
            .domain = try allocator.dupe(u8, r.domain),
            .browser = try allocator.dupe(u8, r.browser),
        };
        built_r = i + 1;
    }
    out.domain_rules = owned_rules;

    return out;
}
