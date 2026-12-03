const std = @import("std");
const builtin = @import("builtin");
const config = @import("config.zig");
const bridge = @import("bridge.zig");
const launcher = @import("launcher.zig");
const reaper = @import("reaper.zig");
const watchdog = @import("watchdog.zig");
const status = @import("status.zig");
const script = @import("script.zig");
const sync = @import("sync.zig");
const time = @import("time.zig");

pub var io: std.Io = undefined;
var shutdown_requested = std.atomic.Value(bool).init(false);

pub const std_options: std.Options = .{
    .logFn = logFn,
};

extern "c" fn fflush(stream: ?*std.c.FILE) c_int;

var log_file_mutex: sync.Mutex = .{};
var log_file_handle: ?*std.c.FILE = null;
var log_path_buf: [1024:0]u8 = @splat(0);

pub fn openLogFile(path: []const u8) !void {
    if (path.len == 0 or path.len >= log_path_buf.len) return error.InvalidLogPath;
    if (std.mem.lastIndexOfAny(u8, path, "/\\")) |sep| {
        if (sep > 0) {
            std.Io.Dir.cwd().createDirPath(io, path[0..sep]) catch {};
        }
    }
    log_file_mutex.lock();
    defer log_file_mutex.unlock();
    if (log_file_handle) |prev| {
        _ = std.c.fclose(prev);
        log_file_handle = null;
    }
    @memcpy(log_path_buf[0..path.len], path);
    log_path_buf[path.len] = 0;
    log_file_handle = std.c.fopen(&log_path_buf, "ab") orelse return error.LogFileOpenFailed;
}

pub fn closeLogFile() void {
    log_file_mutex.lock();
    defer log_file_mutex.unlock();
    if (log_file_handle) |f| {
        _ = std.c.fclose(f);
        log_file_handle = null;
    }
}

pub fn logFn(
    comptime message_level: std.log.Level,
    comptime scope: @EnumLiteral(),
    comptime format: []const u8,
    args: anytype,
) void {
    const scope_prefix = if (scope == .default) "" else "(" ++ @tagName(scope) ++ "): ";
    const level_txt = comptime message_level.asText();

    var line_buf: [4096]u8 = undefined;
    const formatted = std.fmt.bufPrint(&line_buf, level_txt ++ ": " ++ scope_prefix ++ format ++ "\n", args) catch blk: {
        break :blk std.fmt.bufPrint(&line_buf, "{s}: (log message truncated)\n", .{level_txt}) catch "";
    };

    std.debug.print("{s}", .{formatted});

    log_file_mutex.lock();
    defer log_file_mutex.unlock();
    if (log_file_handle) |f| {
        const ts = time.getTimestamp();
        var ts_buf: [32]u8 = undefined;
        const ts_str = std.fmt.bufPrint(&ts_buf, "[{d}] ", .{ts}) catch "";
        if (ts_str.len > 0) _ = std.c.fwrite(ts_str.ptr, 1, ts_str.len, f);
        _ = std.c.fwrite(formatted.ptr, 1, formatted.len, f);
        _ = fflush(f);
    }
}

fn handlePosixSignal(_: std.posix.SIG) callconv(.c) void {
    shutdown_requested.store(true, .release);
}

const win_ctrl = if (builtin.os.tag == .windows) struct {
    extern "kernel32" fn SetConsoleCtrlHandler(
        HandlerRoutine: ?*const fn (c_ulong) callconv(.winapi) c_int,
        Add: c_int,
    ) callconv(.winapi) c_int;

    fn handler(_: c_ulong) callconv(.winapi) c_int {
        shutdown_requested.store(true, .release);
        return 1;
    }
} else struct {};

fn installSignalHandlers() void {
    if (comptime builtin.os.tag == .windows) {
        _ = win_ctrl.SetConsoleCtrlHandler(win_ctrl.handler, 1);
    } else if (comptime builtin.os.tag != .wasi) {
        const act = std.posix.Sigaction{
            .handler = .{ .handler = handlePosixSignal },
            .mask = std.posix.sigemptyset(),
            .flags = 0,
        };
        std.posix.sigaction(std.posix.SIG.INT, &act, null);
        std.posix.sigaction(std.posix.SIG.TERM, &act, null);
    }
}

pub const CliOptions = struct {
    help: bool = false,
    init: bool = false,
    force: bool = false,
    run_test: bool = false,
    test_path: ?[]const u8 = null,
    config_path: []const u8 = "config.js",
    bind: ?[]const u8 = null,
    idle_timeout: ?u32 = null,
    log_file: ?[]const u8 = null,
    env_file: ?[]const u8 = null,
};

pub fn parseCliArgs(args: []const []const u8) !CliOptions {
    var opts = CliOptions{};
    var arg_idx: usize = 1;
    while (arg_idx < args.len) : (arg_idx += 1) {
        const arg = args[arg_idx];
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            opts.help = true;
        } else if (std.mem.eql(u8, arg, "--init")) {
            opts.init = true;
        } else if (std.mem.eql(u8, arg, "--force")) {
            opts.force = true;
        } else if (std.mem.eql(u8, arg, "--test")) {
            opts.run_test = true;
            if (arg_idx + 1 < args.len and !std.mem.startsWith(u8, args[arg_idx + 1], "-")) {
                arg_idx += 1;
                opts.test_path = args[arg_idx];
            }
        } else if (std.mem.eql(u8, arg, "--config") or std.mem.eql(u8, arg, "-c")) {
            if (arg_idx + 1 >= args.len) {
                std.debug.print("[CLI ERROR] Missing value for option '{s}'\n", .{arg});
                return error.InvalidArguments;
            }
            arg_idx += 1;
            opts.config_path = args[arg_idx];
        } else if (std.mem.eql(u8, arg, "--bind") or std.mem.eql(u8, arg, "-b")) {
            if (arg_idx + 1 >= args.len) {
                std.debug.print("[CLI ERROR] Missing value for option '{s}'\n", .{arg});
                return error.InvalidArguments;
            }
            arg_idx += 1;
            opts.bind = args[arg_idx];
        } else if (std.mem.eql(u8, arg, "--idle-timeout")) {
            if (arg_idx + 1 >= args.len) {
                std.debug.print("[CLI ERROR] Missing value for option '{s}'\n", .{arg});
                return error.InvalidArguments;
            }
            arg_idx += 1;
            const val = args[arg_idx];
            opts.idle_timeout = std.fmt.parseInt(u32, val, 10) catch {
                std.debug.print("[CLI ERROR] Invalid --idle-timeout value '{s}': expected non-negative integer\n", .{val});
                return error.InvalidArguments;
            };
        } else if (std.mem.eql(u8, arg, "--log-file") or std.mem.eql(u8, arg, "-l")) {
            if (arg_idx + 1 >= args.len) {
                std.debug.print("[CLI ERROR] Missing value for option '{s}'\n", .{arg});
                return error.InvalidArguments;
            }
            arg_idx += 1;
            opts.log_file = args[arg_idx];
        } else if (std.mem.eql(u8, arg, "--env-file") or std.mem.eql(u8, arg, "-e")) {
            if (arg_idx + 1 >= args.len) {
                std.debug.print("[CLI ERROR] Missing value for option '{s}'\n", .{arg});
                return error.InvalidArguments;
            }
            arg_idx += 1;
            opts.env_file = args[arg_idx];
        } else {
            std.debug.print("[CLI ERROR] Unknown option or unexpected argument: '{s}'\n", .{arg});
            return error.InvalidArguments;
        }
    }
    return opts;
}

pub fn main(init: std.process.Init) !void {
    io = init.io;
    const allocator = std.heap.smp_allocator;
    installSignalHandlers();

    std.debug.print(
        \\
        \\=====================================================
        \\   cdp-sup :: Chrome DevTools Protocol Supervisor
        \\=====================================================
        \\
    , .{});

    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const opts = try parseCliArgs(args);
    defer closeLogFile();

    if (opts.help) {
        std.debug.print(
            \\Usage: cdp-sup [OPTIONS]
            \\
            \\Options:
            \\  -c, --config <PATH>       Path to config.js or config directory (default: ./config.js)
            \\  -b, --bind <IP>           IP address to bind the gateway (default: 0.0.0.0)
            \\  -l, --log-file <PATH>     Append clean UTF-8 logs directly to a file
            \\  -e, --env-file <PATH>     Load additional KEY=VALUE environment variables from file
            \\  --idle-timeout <SEC>      Auto-cull idle browsers after SEC seconds (default: 300, 0 = disabled)
            \\  --init                    Generate default config.js in current directory (requires --force to overwrite)
            \\  --force                   Allow --init to overwrite an existing config.js
            \\  --test [PATH]             Validate and dry-run configuration (default: ./config.js)
            \\  -h, --help                Print help information
            \\
            \\Endpoints:
            \\  http://<HOST>:<STATUS_PORT>/status  JSON status & health
            \\  POST http://<HOST>:<STATUS_PORT>/cull Cull idle browsers on demand
            \\  http://<HOST>:<STATUS_PORT>         Unified Gateway & WebSocket Router
            \\
        , .{});
        return;
    }

    if (opts.init) {
        if (launcher.fileExists("config.js") and !opts.force) {
            std.debug.print("[cdp-sup] Error: config.js already exists. Pass --force to overwrite.\n", .{});
            return error.ConfigFileAlreadyExists;
        }
        try script.dumpDefaultConfig("config.js");
        std.debug.print("[cdp-sup] Successfully generated default config.js in current directory!\n", .{});
        return;
    }

    if (opts.log_file) |lp| {
        openLogFile(lp) catch |err| {
            std.debug.print("[SUPERVISOR] Warning: could not open log file '{s}': {any}\n", .{ lp, err });
        };
    }

    if (opts.run_test) {
        const script_path = opts.test_path orelse opts.config_path;
        script.loadEnvForConfig(script_path, opts.env_file);
        var s_engine = try script.ScriptEngine.init(allocator, script_path);
        defer s_engine.deinit();

        const report = try s_engine.runRuleSelfTest(allocator);
        if (report.failed > 0) {
            return error.RuleSelfTestFailed;
        }
        return;
    }

    script.loadEnvForConfig(opts.config_path, opts.env_file);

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
    cfg.script_path = opts.config_path;
    defer cfg.deinit(allocator);

    // 3. Initialize QuickJS Scripting Engine & apply/finalize configuration (CLI > configure() > defaults)
    var script_engine = try script.ScriptEngine.init(allocator, cfg.script_path);
    defer script_engine.deinit();

    try config.applyAndFinalize(allocator, &cfg, &script_engine, .{
        .bind = opts.bind,
        .idle_timeout = opts.idle_timeout,
        .log_file = opts.log_file,
    });
    if (opts.log_file == null and cfg.log_file.len > 0) {
        openLogFile(cfg.log_file) catch |err| {
            std.debug.print("[SUPERVISOR] Warning: could not open log file '{s}': {any}\n", .{ cfg.log_file, err });
        };
    }
    if (cfg.browsers.len == 0) {
        std.log.warn("[SUPERVISOR] No browsers configured or discovered; gateway will return 503 until configured.", .{});
    }

    std.debug.print("Active config initialized for {d} browser(s). Binding to {s} (LAN IP: {s}, Gateway Port: {d}, Base Port: {d})\n\n", .{
        cfg.browsers.len,
        cfg.bind_address,
        cfg.lan_ip,
        cfg.status_port,
        cfg.base_port,
    });

    // 4. Start Watchdog Service
    var watchdog_service = try watchdog.WatchdogService.init(allocator, cfg, &script_engine);
    defer watchdog_service.deinit();
    try watchdog_service.start();

    // 5. Start Reaper & Sentinel Service
    var reaper_service = try reaper.ReaperService.init(allocator, cfg, &watchdog_service, &script_engine);
    defer reaper_service.deinit();
    try reaper_service.start();

    // 6. Start Unified Gateway & Status HTTP Server
    var status_server = status.StatusServer.init(allocator, cfg, &reaper_service, &watchdog_service, &script_engine);
    defer status_server.deinit();
    try status_server.start();

    // 7. Start TCP Port Bridges
    var bridges = try allocator.alloc(bridge.BridgeServer, cfg.browsers.len);
    defer allocator.free(bridges);

    for (cfg.browsers, 0..) |b, i| {
        bridges[i] = bridge.BridgeServer.init(allocator, cfg.bind_address, b, &script_engine);
        bridges[i].reaper_service = &reaper_service;
        bridges[i].watchdog_service = &watchdog_service;
        if (b.listen_port != 0 and b.listen_port != b.target_port) {
            try bridges[i].start();
            std.debug.print("  [Bridge] {s}: http://{s}:{d} -> internal port {d}\n", .{
                b.name,
                cfg.lan_ip,
                b.listen_port,
                b.target_port,
            });
        } else {
            std.debug.print("  [Direct] {s}: internal port {d} (managed via gateway :{d})\n", .{
                b.name,
                b.target_port,
                cfg.status_port,
            });
        }
    }

    std.debug.print("\n[cdp-sup] Daemon running. Press Ctrl+C to exit.\n", .{});

    while (!shutdown_requested.load(.acquire)) {
        time.sleepMs(250);
    }

    std.log.info("[SUPERVISOR] Shutdown signal received; stopping background services...", .{});
    watchdog_service.running.store(false, .release);
    reaper_service.running.store(false, .release);
    status_server.running.store(false, .release);
    for (bridges) |*br| {
        br.running.store(false, .release);
    }
}
