const std = @import("std");
const config = @import("config.zig");
const bridge = @import("bridge.zig");
const reaper = @import("reaper.zig");
const watchdog = @import("watchdog.zig");
const status = @import("status.zig");
const script = @import("script.zig");
const time = @import("time.zig");

pub var io: std.Io = undefined;

pub fn main(init: std.process.Init) !void {
    io = init.io;
    const allocator = std.heap.smp_allocator;

    std.debug.print(
        \\
        \\=====================================================
        \\   cdp-sup :: Chrome DevTools Protocol Supervisor
        \\=====================================================
        \\
    , .{});

    // Parse CLI arguments
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    var config_path: []const u8 = "config.js";
    var custom_bind: ?[]const u8 = null;
    var custom_idle_timeout: ?u32 = null;

    var arg_idx: usize = 1;
    while (arg_idx < args.len) : (arg_idx += 1) {
        const arg = args[arg_idx];
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            std.debug.print(
                \\Usage: cdp-sup [OPTIONS]
                \\
                \\Options:
                \\  -c, --config <PATH>       Path to config.js or config directory (default: ./config.js)
                \\  -b, --bind <IP>           IP address to bind bridges and gateway (default: 0.0.0.0)
                \\  --idle-timeout <SEC>      Auto-cull idle browsers after SEC seconds (default: 0 = disabled)
                \\  --init, --init-rules      Generate default config.js in current directory
                \\  --test, --test-rules [P]  Validate and dry-run configuration (default: ./config.js)
                \\  -h, --help                Print help information
                \\
                \\Endpoints:
                \\  http://<HOST>:<STATUS_PORT>/status  JSON status & health
                \\  POST http://<HOST>:<STATUS_PORT>/cull Cull idle browsers on demand
                \\  http://<HOST>:<STATUS_PORT>         Unified Gateway & WebSocket Router
                \\  http://<HOST>:<BRIDGE_PORT>         1:1 Direct Transparent CDP Bridges (auto-allocated)
                \\
            , .{});
            return;
        } else if (std.mem.eql(u8, arg, "--init") or std.mem.eql(u8, arg, "--init-rules")) {
            try script.dumpDefaultConfig("config.js");
            std.debug.print("[cdp-sup] Successfully generated default config.js in current directory!\n", .{});
            return;
        } else if (std.mem.eql(u8, arg, "--test") or std.mem.eql(u8, arg, "--test-rules")) {
            var script_path: []const u8 = "config.js";
            if (arg_idx + 1 < args.len and !std.mem.startsWith(u8, args[arg_idx + 1], "-")) {
                arg_idx += 1;
                script_path = args[arg_idx];
            }
            var s_engine = try script.ScriptEngine.init(allocator, script_path);
            defer s_engine.deinit();

            const report = try s_engine.runRuleSelfTest(allocator);
            if (report.failed > 0) {
                return error.RuleSelfTestFailed;
            }
            return;
        } else if (std.mem.eql(u8, arg, "--config") or std.mem.eql(u8, arg, "-c")) {
            if (arg_idx + 1 < args.len) {
                arg_idx += 1;
                config_path = args[arg_idx];
            }
        } else if (std.mem.eql(u8, arg, "--bind") or std.mem.eql(u8, arg, "-b")) {
            if (arg_idx + 1 < args.len) {
                arg_idx += 1;
                custom_bind = args[arg_idx];
            }
        } else if (std.mem.eql(u8, arg, "--idle-timeout")) {
            if (arg_idx + 1 < args.len) {
                arg_idx += 1;
                custom_idle_timeout = std.fmt.parseInt(u32, args[arg_idx], 10) catch null;
            }
        }
    }

    // 1. Acquire supervisor instance lock to prevent duplicate conflicting supervisors
    var lock_file: ?std.Io.File = null;
    const cwd_dir = std.Io.Dir.cwd();
    cwd_dir.createDirPath(io, "data") catch {};
    if (cwd_dir.createFile(io, "data/cdp-sup.lock", .{})) |f| {
        const locked = f.tryLock(io, .exclusive) catch false;
        if (!locked) {
            std.log.err("[SUPERVISOR] Another instance of cdp-sup is already running with data/cdp-sup.lock held. Exiting to prevent port conflicts.", .{});
            f.close(io);
            return error.SupervisorAlreadyRunning;
        }
        lock_file = f;
    } else |err| {
        std.log.warn("[SUPERVISOR] Could not open data/cdp-sup.lock: {any}", .{err});
    }
    defer if (lock_file) |f| {
        f.unlock(io);
        f.close(io);
    };

    // 2. Load configuration (defaults with JS script engine driving dynamic topology)
    var cfg = try config.getDefaultConfig(allocator);
    cfg.script_path = config_path;
    defer cfg.deinit(allocator);

    if (custom_bind) |bind_ip| {
        cfg.bind_address = bind_ip;
        cfg.lan_ip = bind_ip;
    }
    if (custom_idle_timeout) |timeout| {
        cfg.watchdog.idle_timeout_seconds = timeout;
    }

    // 2. Initialize QuickJS Scripting Engine
    var script_engine = try script.ScriptEngine.init(allocator, cfg.script_path);
    defer script_engine.deinit();

    // 3. Finalize dynamic browser topology & port allocation via configure_browsers hook
    try config.finalizeTopology(allocator, &cfg, &script_engine);

    std.debug.print("Active config initialized for {d} browser(s). Binding to {s} (LAN IP: {s}, Base Port: {d})\n\n", .{
        cfg.browsers.len,
        cfg.bind_address,
        cfg.lan_ip,
        cfg.base_port,
    });

    // 3. Start Watchdog Service (Process Auto-Spawner & Auto-Healer)
    var watchdog_service = try watchdog.WatchdogService.init(allocator, cfg, &script_engine);
    defer watchdog_service.deinit();
    try watchdog_service.start();

    // 4. Start Reaper & Sentinel Service
    var reaper_service = try reaper.ReaperService.init(allocator, cfg, &watchdog_service, &script_engine);
    defer reaper_service.deinit();
    try reaper_service.start();

    // 5. Start Unified Gateway & Status HTTP Server
    var status_server = status.StatusServer.init(allocator, cfg, &reaper_service, &watchdog_service, &script_engine);
    defer status_server.deinit();
    try status_server.start();

    // 6. Start TCP Port Bridges (only if an external listen_port differs from target_port)
    var bridges = try allocator.alloc(bridge.BridgeServer, cfg.browsers.len);
    defer allocator.free(bridges);

    for (cfg.browsers, 0..) |b, i| {
        bridges[i] = bridge.BridgeServer.init(allocator, cfg.bind_address, b, &script_engine);
        if (b.listen_port != 0 and b.listen_port != b.target_port) {
            try bridges[i].start();
            std.debug.print("  [Bridge] {s}: http://{s}:{d} -> internal port {d}\n", .{
                b.name,
                cfg.lan_ip,
                b.listen_port,
                b.target_port,
            });
        } else {
            std.debug.print("  [Direct] {s}: internal port {d} (managed via gateway :9220)\n", .{
                b.name,
                b.target_port,
            });
        }
    }

    std.debug.print("\n[cdp-sup] Daemon running. Press Ctrl+C to exit.\n", .{});

    // Main supervisor sleep loop
    while (true) {
        time.sleepMs(10_000);
    }
}
