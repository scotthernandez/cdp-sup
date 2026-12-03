const std = @import("std");
const net_util = @import("net_util.zig");
const script = @import("script.zig");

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

pub const CliOverrides = struct {
    bind: ?[]const u8 = null,
    idle_timeout: ?u32 = null,
    log_file: ?[]const u8 = null,
};

pub const Config = struct {
    bind_address: []const u8 = "0.0.0.0",
    lan_ip: []const u8 = "0.0.0.0",
    base_port: u16 = 9222,
    status_port: u16 = 9220,
    log_file: []const u8 = "",
    script_path: []const u8 = "config.js",
    browsers: []BrowserConfig = &.{},
    reaper: ReaperConfig = .{},
    watchdog: WatchdogConfig = .{},
    is_allocated: bool = false,
    owned_bind_address: ?[]u8 = null,
    owned_lan_ip: ?[]u8 = null,
    owned_log_file: ?[]u8 = null,

    pub fn deinit(self: *Config, allocator: std.mem.Allocator) void {
        if (self.owned_bind_address) |s| {
            allocator.free(s);
            self.owned_bind_address = null;
        }
        if (self.owned_lan_ip) |s| {
            allocator.free(s);
            self.owned_lan_ip = null;
        }
        if (self.owned_log_file) |s| {
            allocator.free(s);
            self.owned_log_file = null;
        }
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
    }
};

pub fn getDefaultConfig(allocator: std.mem.Allocator) !Config {
    _ = allocator;
    return Config{
        .bind_address = "0.0.0.0",
        .lan_ip = "0.0.0.0",
        .base_port = 9222,
        .status_port = 9220,
        .log_file = "",
        .script_path = "config.js",
        .browsers = &.{},
        .reaper = .{},
        .watchdog = .{},
    };
}

fn isPortInSlice(port: u16, ports: []const u16) bool {
    for (ports) |p| {
        if (p == port) return true;
    }
    return false;
}

fn findAvailableUnreservedPort(bind_ip: [4]u8, start_port: u16, max_attempts: u16, reserved: []const u16) ?u16 {
    var candidate: u32 = start_port;
    var attempts: u16 = 0;
    while (attempts < max_attempts and candidate <= 65535) : ({
        attempts += 1;
        candidate += 1;
    }) {
        const port: u16 = @intCast(candidate);
        if (port == 0) continue;
        if (isPortInSlice(port, reserved)) continue;
        if (net_util.canBindPort(bind_ip, port)) {
            return port;
        }
    }
    return null;
}

fn validateSupervisorConfig(cfg: Config) !void {
    if (cfg.status_port == 0 or
        cfg.base_port == 0 or
        cfg.watchdog.interval_seconds == 0 or
        cfg.reaper.interval_seconds == 0 or
        cfg.watchdog.max_consecutive_failures == 0)
    {
        std.log.warn("[CONFIG] Invalid supervisor settings: status_port, base_port, intervals, and max_consecutive_failures must be > 0.", .{});
        return error.InvalidConfig;
    }
}

pub fn finalizeTopology(
    allocator: std.mem.Allocator,
    cfg: *Config,
    s_engine: ?*script.ScriptEngine,
) !void {
    return applyAndFinalize(allocator, cfg, s_engine, .{});
}

pub fn applyAndFinalize(
    allocator: std.mem.Allocator,
    cfg: *Config,
    s_engine: ?*script.ScriptEngine,
    cli: CliOverrides,
) !void {
    if (cli.bind) |b_ip| {
        cfg.bind_address = b_ip;
        cfg.lan_ip = b_ip;
    }
    if (cli.idle_timeout) |t| {
        cfg.watchdog.idle_timeout_seconds = t;
    }
    if (cli.log_file) |lf| {
        cfg.log_file = lf;
    }

    if (s_engine) |se| {
        var conf_res = try se.evalConfigure(allocator, cfg.*);
        defer conf_res.deinit(allocator);

        if (cli.bind == null) {
            if (conf_res.bind_address) |ba| {
                if (ba.len > 0) {
                    const ba_dup = try allocator.dupe(u8, ba);
                    if (cfg.owned_bind_address) |old| allocator.free(old);
                    cfg.owned_bind_address = ba_dup;
                    cfg.bind_address = ba_dup;
                }
            }
            if (conf_res.lan_ip) |li| {
                if (li.len > 0) {
                    const li_dup = try allocator.dupe(u8, li);
                    if (cfg.owned_lan_ip) |old| allocator.free(old);
                    cfg.owned_lan_ip = li_dup;
                    cfg.lan_ip = li_dup;
                }
            } else if (conf_res.bind_address) |ba| {
                if (ba.len > 0) {
                    const li_dup = try allocator.dupe(u8, ba);
                    if (cfg.owned_lan_ip) |old| allocator.free(old);
                    cfg.owned_lan_ip = li_dup;
                    cfg.lan_ip = li_dup;
                }
            }
        }

        cfg.status_port = conf_res.status_port;
        cfg.base_port = conf_res.base_port;
        cfg.watchdog = conf_res.watchdog;
        if (cli.idle_timeout) |t| {
            cfg.watchdog.idle_timeout_seconds = t;
        }
        cfg.reaper = conf_res.reaper;

        if (cli.log_file == null) {
            if (conf_res.log_file) |lf| {
                const lf_dup = try allocator.dupe(u8, lf);
                if (cfg.owned_log_file) |old| allocator.free(old);
                cfg.owned_log_file = lf_dup;
                cfg.log_file = lf_dup;
            }
        }

        try validateSupervisorConfig(cfg.*);

        const bind_ip = net_util.parseIpv4(cfg.bind_address);
        var current_port = cfg.base_port;
        const discovered = conf_res.browsers;

        // Pass 1: Validate unique non-empty names, non-overlapping pinned ports, and gateway collision
        for (discovered, 0..) |d, i| {
            if (d.name.len == 0) {
                std.log.warn("[CONFIG] Browser entry at index {d} has an empty name.", .{i});
                return error.InvalidBrowserName;
            }
            if (d.target_port != 0 and d.target_port == cfg.status_port) {
                std.log.warn("[CONFIG] Browser '{s}' target_port {d} conflicts with gateway status_port.", .{ d.name, d.target_port });
                return error.PortConflictsWithGateway;
            }
            for (discovered[0..i]) |prev| {
                if (std.mem.eql(u8, prev.name, d.name)) {
                    std.log.warn("[CONFIG] Duplicate browser name '{s}' in configure().", .{d.name});
                    return error.DuplicateBrowserName;
                }
                if (d.target_port != 0 and prev.target_port == d.target_port) {
                    std.log.warn("[CONFIG] Duplicate target_port {d} for browsers '{s}' and '{s}'.", .{ d.target_port, prev.name, d.name });
                    return error.DuplicateTargetPort;
                }
            }
        }

        // Pass 2: Allocate ports for target_port == 0, skipping status_port and pinned/assigned ports
        const reserved = try allocator.alloc(u16, discovered.len + 1);
        defer allocator.free(reserved);
        for (discovered, 0..) |d, i| {
            reserved[i] = d.target_port;
        }
        reserved[discovered.len] = cfg.status_port;

        for (discovered, 0..) |d, i| {
            if (reserved[i] == 0) {
                const port = findAvailableUnreservedPort(bind_ip, current_port, 100, reserved) orelse {
                    std.log.warn("[CONFIG] Could not find an available port for browser '{s}' starting at {d}.", .{ d.name, current_port });
                    return error.NoAvailablePort;
                };
                reserved[i] = port;
                current_port = if (port < 65535) port + 1 else port;
            }
        }

        var new_browsers = try allocator.alloc(BrowserConfig, discovered.len);
        var built_b: usize = 0;
        errdefer {
            for (new_browsers[0..built_b]) |*nb| {
                allocator.free(nb.name);
                allocator.free(nb.executable);
                allocator.free(nb.user_data_dir);
                for (nb.extra_args) |arg| allocator.free(arg);
                allocator.free(nb.extra_args);
            }
            allocator.free(new_browsers);
        }

        for (discovered, 0..) |d, i| {
            const target_port = reserved[i];

            var owned_args = try allocator.alloc([]const u8, d.flags.len);
            var built_a: usize = 0;
            errdefer {
                for (owned_args[0..built_a]) |a| allocator.free(a);
                allocator.free(owned_args);
            }
            for (d.flags, 0..) |f, fi| {
                owned_args[fi] = try allocator.dupe(u8, f);
                built_a = fi + 1;
            }

            const name_dup = try allocator.dupe(u8, d.name);
            errdefer allocator.free(name_dup);
            const exe_dup = try allocator.dupe(u8, d.executable);
            errdefer allocator.free(exe_dup);
            const dir_dup = try allocator.dupe(u8, d.user_data_dir);
            errdefer allocator.free(dir_dup);

            new_browsers[i] = .{
                .name = name_dup,
                .target_port = target_port,
                .listen_port = target_port,
                .target_host = "127.0.0.1",
                .executable = exe_dup,
                .user_data_dir = dir_dup,
                .extra_args = owned_args,
                .enabled = d.enabled,
            };
            built_b = i + 1;
        }

        if (cfg.browsers.len > 0) {
            if (cfg.is_allocated) {
                for (cfg.browsers) |*b| {
                    allocator.free(b.name);
                    allocator.free(b.executable);
                    allocator.free(b.user_data_dir);
                    for (b.extra_args) |arg| allocator.free(arg);
                    allocator.free(b.extra_args);
                }
            }
            allocator.free(cfg.browsers);
        }

        cfg.browsers = new_browsers;
        cfg.is_allocated = true;
        return;
    }

    try validateSupervisorConfig(cfg.*);

    // Fallback: validate and allocate missing target_port/listen_port for static configs
    if (cfg.browsers.len > 0) {
        const bind_ip = net_util.parseIpv4(cfg.bind_address);
        var current_port = cfg.base_port;

        for (cfg.browsers, 0..) |b, i| {
            if (b.name.len == 0) {
                std.log.warn("[CONFIG] Static browser entry at index {d} has an empty name.", .{i});
                return error.InvalidBrowserName;
            }
            if (b.target_port != 0 and b.target_port == cfg.status_port) {
                std.log.warn("[CONFIG] Static browser '{s}' target_port {d} conflicts with gateway status_port.", .{ b.name, b.target_port });
                return error.PortConflictsWithGateway;
            }
            for (cfg.browsers[0..i]) |prev| {
                if (std.mem.eql(u8, prev.name, b.name)) {
                    std.log.warn("[CONFIG] Duplicate static browser name '{s}'.", .{b.name});
                    return error.DuplicateBrowserName;
                }
                if (b.target_port != 0 and prev.target_port == b.target_port) {
                    std.log.warn("[CONFIG] Duplicate static target_port {d} for '{s}' and '{s}'.", .{ b.target_port, prev.name, b.name });
                    return error.DuplicateTargetPort;
                }
            }
        }

        const reserved = try allocator.alloc(u16, cfg.browsers.len + 1);
        defer allocator.free(reserved);
        for (cfg.browsers, 0..) |b, i| {
            reserved[i] = b.target_port;
        }
        reserved[cfg.browsers.len] = cfg.status_port;

        for (cfg.browsers, 0..) |b, i| {
            if (reserved[i] == 0) {
                const port = findAvailableUnreservedPort(bind_ip, current_port, 100, reserved) orelse {
                    std.log.warn("[CONFIG] Could not find an available port for browser '{s}' starting at {d}.", .{ b.name, current_port });
                    return error.NoAvailablePort;
                };
                reserved[i] = port;
                current_port = if (port < 65535) port + 1 else port;
            }
        }
        for (cfg.browsers, 0..) |*b, i| {
            b.target_port = reserved[i];
            if (b.listen_port == 0) {
                b.listen_port = b.target_port;
            }
        }
    }
}
