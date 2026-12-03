const std = @import("std");
const builtin = @import("builtin");
const config = @import("config.zig");
const http = @import("http.zig");
const main = @import("main.zig");
const time = @import("time.zig");
const script = @import("script.zig");
const net_util = @import("net_util.zig");
const sync = @import("sync.zig");

const PortLockSlot = struct {
    port: u16 = 0,
    mutex: sync.Mutex = .{},
    last_unmanaged_warn: std.atomic.Value(i64) = std.atomic.Value(i64).init(0),
    spawn_count: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    stopping: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
};

const UNMANAGED_WARN_INTERVAL_SECONDS: i64 = 600;

var port_lock_table_mutex: sync.Mutex = .{};
var port_lock_slots: [64]PortLockSlot = @splat(.{});

fn getPortSlot(port: u16) *PortLockSlot {
    port_lock_table_mutex.lock();
    defer port_lock_table_mutex.unlock();

    for (&port_lock_slots) |*slot| {
        if (slot.port == port) return slot;
        if (slot.port == 0) {
            slot.port = port;
            return slot;
        }
    }
    return &port_lock_slots[0];
}

fn acquirePortMutex(port: u16) *sync.Mutex {
    return &getPortSlot(port).mutex;
}

pub fn getSpawnCount(port: u16) usize {
    return getPortSlot(port).spawn_count.load(.acquire);
}

pub fn getSupervisedPid(allocator: std.mem.Allocator, b_conf: config.BrowserConfig) u32 {
    const resolved_dir = resolveUserDataDir(allocator, b_conf.user_data_dir) catch return 0;
    defer allocator.free(resolved_dir);
    const pid = readPidFile(allocator, resolved_dir) orelse return 0;
    return if (isPidAlive(pid)) pid else 0;
}

pub fn appendUniqueArg(argv: *std.ArrayList([]const u8), allocator: std.mem.Allocator, arg: []const u8) !void {
    if (arg.len == 0) return;
    if (argv.items.len > 1) {
        for (argv.items[1..]) |existing| {
            if (std.mem.eql(u8, existing, arg)) return;
        }
    }
    try argv.append(allocator, arg);
}

pub fn fileExists(path: []const u8) bool {
    var buf: [4096:0]u8 = undefined;
    if (path.len >= buf.len) return false;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    const f = std.c.fopen(&buf, "rb") orelse return false;
    _ = std.c.fclose(f);
    return true;
}

const win_k32 = if (builtin.os.tag == .windows) struct {
    pub const PROCESS_INFORMATION = extern struct {
        hProcess: ?*anyopaque,
        hThread: ?*anyopaque,
        dwProcessId: u32,
        dwThreadId: u32,
    };

    pub const STARTUPINFOA = extern struct {
        cb: u32 = @sizeOf(STARTUPINFOA),
        lpReserved: ?*anyopaque = null,
        lpDesktop: ?[*:0]const u8 = null,
        lpTitle: ?[*:0]const u8 = null,
        dwX: u32 = 0,
        dwY: u32 = 0,
        dwXSize: u32 = 0,
        dwYSize: u32 = 0,
        dwXCountChars: u32 = 0,
        dwYCountChars: u32 = 0,
        dwFillAttribute: u32 = 0,
        dwFlags: u32 = 0,
        wShowWindow: u16 = 0,
        cbReserved2: u16 = 0,
        lpReserved2: ?*anyopaque = null,
        hStdInput: ?*anyopaque = null,
        hStdOutput: ?*anyopaque = null,
        hStdError: ?*anyopaque = null,
    };

    extern "kernel32" fn GetFullPathNameA(lpFileName: [*:0]const u8, nBufferLength: u32, lpBuffer: [*]u8, lpFilePart: ?*?[*:0]u8) callconv(.winapi) u32;
    extern "kernel32" fn CreateDirectoryA(lpPathName: [*:0]const u8, lpSecurityAttributes: ?*anyopaque) callconv(.winapi) c_int;
    extern "kernel32" fn GetProcessId(Process: ?*anyopaque) callconv(.winapi) u32;
    extern "kernel32" fn OpenProcess(dwDesiredAccess: u32, bInheritHandle: c_int, dwProcessId: u32) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn TerminateProcess(hProcess: ?*anyopaque, uExitCode: c_uint) callconv(.winapi) c_int;
    extern "kernel32" fn CloseHandle(hObject: ?*anyopaque) callconv(.winapi) c_int;
    extern "kernel32" fn GetExitCodeProcess(hProcess: ?*anyopaque, lpExitCode: *u32) callconv(.winapi) c_int;
    extern "kernel32" fn GetLastError() callconv(.winapi) u32;
    extern "kernel32" fn DeleteFileA(lpFileName: [*:0]const u8) callconv(.winapi) c_int;
    extern "kernel32" fn CreateProcessA(
        lpApplicationName: ?[*:0]const u8,
        lpCommandLine: ?[*]u8,
        lpProcessAttributes: ?*anyopaque,
        lpThreadAttributes: ?*anyopaque,
        bInheritHandles: c_int,
        dwCreationFlags: u32,
        lpEnvironment: ?*anyopaque,
        lpCurrentDirectory: ?[*:0]const u8,
        lpStartupInfo: *const STARTUPINFOA,
        lpProcessInformation: *PROCESS_INFORMATION,
    ) callconv(.winapi) c_int;
} else struct {};

pub fn resolveUserDataDir(allocator: std.mem.Allocator, raw_path: []const u8) ![]const u8 {
    if (raw_path.len == 0) {
        return try allocator.dupe(u8, ".");
    }

    const io_instance = if (builtin.is_test) std.testing.io else main.io;
    std.Io.Dir.cwd().createDirPath(io_instance, raw_path) catch {};

    if (builtin.os.tag == .windows) {
        var buf: [4096:0]u8 = undefined;
        if (raw_path.len < buf.len) {
            @memcpy(buf[0..raw_path.len], raw_path);
            buf[raw_path.len] = 0;

            var full_buf: [4096]u8 = undefined;
            const len = win_k32.GetFullPathNameA(&buf, full_buf.len, &full_buf, null);
            if (len > 0 and len < full_buf.len) {
                return try allocator.dupe(u8, full_buf[0..len]);
            }
        }
    }

    return try allocator.dupe(u8, raw_path);
}

pub fn getChildPid(child: *std.process.Child) ?u32 {
    if (comptime builtin.os.tag == .windows) {
        if (child.id) |h| {
            const pid = win_k32.GetProcessId(h);
            if (pid > 0) return pid;
        }
    } else if (comptime builtin.os.tag != .wasi) {
        if (child.id) |p| {
            return @intCast(p);
        }
    }
    return null;
}

const posix_c = if (builtin.os.tag != .windows) struct {
    extern "c" fn kill(pid: std.posix.pid_t, sig: c_int) c_int;
} else struct {};

pub fn isPidAlive(pid: u32) bool {
    if (pid == 0) return false;
    if (comptime builtin.os.tag == .windows) {
        const PROCESS_QUERY_LIMITED_INFORMATION: u32 = 0x1000;
        const STILL_ACTIVE: u32 = 259;
        const handle = win_k32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid) orelse return false;
        defer _ = win_k32.CloseHandle(handle);

        var exit_code: u32 = 0;
        if (win_k32.GetExitCodeProcess(handle, &exit_code) != 0) {
            return exit_code == STILL_ACTIVE;
        }
        return false;
    } else {
        return posix_c.kill(@intCast(pid), 0) == 0;
    }
}

fn terminateSupervisedPid(pid: u32) void {
    if (pid == 0) return;
    if (comptime builtin.os.tag == .windows) {
        const PROCESS_TERMINATE: u32 = 0x0001;
        if (win_k32.OpenProcess(PROCESS_TERMINATE, 0, pid)) |handle| {
            defer _ = win_k32.CloseHandle(handle);
            _ = win_k32.TerminateProcess(handle, 1);
        }
        var wait_i: usize = 0;
        while (wait_i < 10 and isPidAlive(pid)) : (wait_i += 1) {
            time.sleepMs(100);
        }
    } else {
        _ = posix_c.kill(@intCast(pid), 15); // SIGTERM
        var wait_i: usize = 0;
        while (wait_i < 15 and isPidAlive(pid)) : (wait_i += 1) {
            time.sleepMs(100);
        }
        if (isPidAlive(pid)) {
            _ = posix_c.kill(@intCast(pid), 9); // SIGKILL
            var kill_wait: usize = 0;
            while (kill_wait < 10 and isPidAlive(pid)) : (kill_wait += 1) {
                time.sleepMs(100);
            }
        }
    }
}

pub fn writePidFile(allocator: std.mem.Allocator, data_dir: []const u8, pid: u32) bool {
    _ = allocator;
    var path_buf: [1024]u8 = undefined;
    const pid_path = std.fmt.bufPrint(&path_buf, "{s}/cdp-sup.pid", .{data_dir}) catch return false;

    var buf: [1024:0]u8 = undefined;
    if (pid_path.len >= buf.len) return false;
    @memcpy(buf[0..pid_path.len], pid_path);
    buf[pid_path.len] = 0;

    const f = std.c.fopen(&buf, "wb") orelse return false;
    defer _ = std.c.fclose(f);

    var pid_str_buf: [32]u8 = undefined;
    const pid_str = std.fmt.bufPrint(&pid_str_buf, "{d}\n", .{pid}) catch return false;
    return std.c.fwrite(pid_str.ptr, 1, pid_str.len, f) == pid_str.len;
}

pub fn readPidFile(allocator: std.mem.Allocator, data_dir: []const u8) ?u32 {
    _ = allocator;
    var path_buf: [1024]u8 = undefined;
    const pid_path = std.fmt.bufPrint(&path_buf, "{s}/cdp-sup.pid", .{data_dir}) catch return null;

    var buf: [1024:0]u8 = undefined;
    if (pid_path.len >= buf.len) return null;
    @memcpy(buf[0..pid_path.len], pid_path);
    buf[pid_path.len] = 0;

    const f = std.c.fopen(&buf, "rb") orelse return null;
    defer _ = std.c.fclose(f);

    var content: [64]u8 = undefined;
    const n = std.c.fread(&content, 1, content.len, f);
    if (n == 0) return null;

    const trimmed = std.mem.trim(u8, content[0..n], " \r\n\t");
    return std.fmt.parseInt(u32, trimmed, 10) catch null;
}

pub fn deletePidFile(data_dir: []const u8) void {
    var path_buf: [1024]u8 = undefined;
    const pid_path = std.fmt.bufPrint(&path_buf, "{s}/cdp-sup.pid", .{data_dir}) catch return;

    var buf: [1024:0]u8 = undefined;
    if (pid_path.len >= buf.len) return;
    @memcpy(buf[0..pid_path.len], pid_path);
    buf[pid_path.len] = 0;

    if (comptime builtin.os.tag == .windows) {
        _ = win_k32.DeleteFileA(&buf);
    } else {
        _ = std.c.unlink(&buf);
    }
}

pub fn isProcessAdoptable(allocator: std.mem.Allocator, b_conf: config.BrowserConfig) bool {
    const slot = getPortSlot(b_conf.target_port);
    if (!isBrowserHealthy(allocator, b_conf.target_host, b_conf.target_port)) {
        return false;
    }

    const resolved_dir = resolveUserDataDir(allocator, b_conf.user_data_dir) catch return false;
    defer allocator.free(resolved_dir);

    // Ownership anchor: must have a cdp-sup.pid file pointing to a currently living process
    const pid = readPidFile(allocator, resolved_dir) orelse {
        // Rate-limited (not reset on transient health flaps) to avoid log spam
        const now = time.getTimestamp();
        const last = slot.last_unmanaged_warn.load(.acquire);
        if ((last == 0 or now - last >= UNMANAGED_WARN_INTERVAL_SECONDS) and
            slot.last_unmanaged_warn.cmpxchgStrong(last, now, .acq_rel, .acquire) == null)
        {
            std.log.info("[LAUNCHER] Browser on port {d} is running without cdp-sup.pid anchor; will NOT be adopted (unmanaged)", .{b_conf.target_port});
        }
        return false;
    };

    if (isPidAlive(pid)) {
        slot.last_unmanaged_warn.store(0, .release);
        return true;
    }

    std.log.warn("[LAUNCHER] Found stale cdp-sup.pid ({d}) for {s}; cleaning up", .{ pid, b_conf.name });
    deletePidFile(resolved_dir);
    return false;
}

pub fn getLiveTrackedPid(allocator: std.mem.Allocator, b_conf: config.BrowserConfig) ?u32 {
    const resolved_dir = resolveUserDataDir(allocator, b_conf.user_data_dir) catch return null;
    defer allocator.free(resolved_dir);
    const pid = readPidFile(allocator, resolved_dir) orelse return null;
    return if (isPidAlive(pid)) pid else null;
}

fn cleanupStaleSingletonLocks(data_dir: []const u8) void {
    if (comptime builtin.os.tag == .windows) return;
    const names = [_][]const u8{ "SingletonLock", "SingletonSocket", "SingletonCookie" };
    for (names) |name| {
        var path_buf: [1024]u8 = undefined;
        const p = std.fmt.bufPrint(&path_buf, "{s}/{s}", .{ data_dir, name }) catch continue;
        var buf: [1024:0]u8 = undefined;
        if (p.len >= buf.len) continue;
        @memcpy(buf[0..p.len], p);
        buf[p.len] = 0;
        _ = std.c.unlink(&buf);
    }
}

fn reapChildThread(child_in: std.process.Child) void {
    var c = child_in;
    const io_instance = if (builtin.is_test) std.testing.io else main.io;
    _ = c.wait(io_instance) catch {};
}

pub fn isBrowserHealthy(allocator: std.mem.Allocator, host: []const u8, port: u16) bool {
    var resp = http.get(allocator, host, port, "/json/version") catch return false;
    defer resp.deinit();
    return resp.status_code == 200;
}

fn hasFlagPrefix(args: []const []const u8, prefix: []const u8) bool {
    for (args) |a| {
        if (std.mem.startsWith(u8, a, prefix)) return true;
    }
    return false;
}

pub fn appendWindowsQuotedArg(cmdline: *std.ArrayList(u8), allocator: std.mem.Allocator, arg: []const u8) !void {
    const needs_quotes = arg.len == 0 or std.mem.indexOfAny(u8, arg, " \t\"") != null;
    if (!needs_quotes) {
        try cmdline.appendSlice(allocator, arg);
        return;
    }

    try cmdline.append(allocator, '"');
    var backslashes: usize = 0;
    for (arg) |ch| {
        if (ch == '\\') {
            backslashes += 1;
        } else if (ch == '"') {
            try cmdline.appendNTimes(allocator, '\\', backslashes * 2 + 1);
            try cmdline.append(allocator, '"');
            backslashes = 0;
        } else {
            if (backslashes > 0) {
                try cmdline.appendNTimes(allocator, '\\', backslashes);
                backslashes = 0;
            }
            try cmdline.append(allocator, ch);
        }
    }
    if (backslashes > 0) {
        try cmdline.appendNTimes(allocator, '\\', backslashes * 2);
    }
    try cmdline.append(allocator, '"');
}

pub fn launchBrowser(
    allocator: std.mem.Allocator,
    b_conf: config.BrowserConfig,
    s_engine: ?*script.ScriptEngine,
    is_restart: bool,
) !void {
    const resolved_data_dir = try resolveUserDataDir(allocator, b_conf.user_data_dir);
    defer allocator.free(resolved_data_dir);

    var launch_res: script.LaunchResult = .{};
    if (s_engine) |se| {
        launch_res = se.evalLaunch(allocator, b_conf.name, b_conf.target_port, resolved_data_dir, is_restart) catch |err| blk: {
            std.log.warn("[LAUNCHER] init_browser hook failed for {s}: {any}; using defaults", .{ b_conf.name, err });
            break :blk .{};
        };
    }
    defer launch_res.deinit(allocator);

    var exe_path: []const u8 = b_conf.executable;
    if (!std.mem.eql(u8, exe_path, "auto") and exe_path.len > 0) {
        // Explicit path configured
    } else if (launch_res.executable) |hook_exe| {
        exe_path = hook_exe;
    } else {
        std.log.err("[LAUNCHER] Could not resolve executable for browser '{s}'. Return it from init_browser() in config.js", .{b_conf.name});
        return error.ExecutableNotFound;
    }

    const final_data_dir = if (launch_res.user_data_dir) |dir| blk: {
        break :blk try resolveUserDataDir(allocator, dir);
    } else resolved_data_dir;
    defer if (launch_res.user_data_dir != null) allocator.free(final_data_dir);

    var port_buf: [32]u8 = undefined;
    const port_arg = try std.fmt.bufPrint(&port_buf, "--remote-debugging-port={d}", .{b_conf.target_port});

    var data_dir_buf: [1024]u8 = undefined;
    const data_dir_arg = try std.fmt.bufPrint(&data_dir_buf, "--user-data-dir={s}", .{final_data_dir});

    var argv = std.ArrayList([]const u8).empty;
    defer argv.deinit(allocator);

    try argv.append(allocator, exe_path);
    try appendUniqueArg(&argv, allocator, port_arg);
    try appendUniqueArg(&argv, allocator, "--remote-allow-origins=*");
    try appendUniqueArg(&argv, allocator, data_dir_arg);

    if (launch_res.flags.len > 0) {
        for (launch_res.flags) |flag| {
            try appendUniqueArg(&argv, allocator, flag);
        }
    } else {
        try appendUniqueArg(&argv, allocator, "--no-first-run");
        try appendUniqueArg(&argv, allocator, "--no-default-browser-check");
    }

    for (b_conf.extra_args) |arg| {
        try appendUniqueArg(&argv, allocator, arg);
    }

    if (!hasFlagPrefix(argv.items, "--remote-debugging-address=")) {
        try appendUniqueArg(&argv, allocator, "--remote-debugging-address=127.0.0.1");
    }

    // Prevent session-crashed bubbles and background renderer throttling/discarding
    const managed_defaults = [_]struct { prefix: []const u8, flag: []const u8 }{
        .{ .prefix = "--disable-session-crashed-bubble", .flag = "--disable-session-crashed-bubble" },
        .{ .prefix = "--disable-backgrounding-occluded-windows", .flag = "--disable-backgrounding-occluded-windows" },
        .{ .prefix = "--disable-renderer-backgrounding", .flag = "--disable-renderer-backgrounding" },
        .{ .prefix = "--disable-features=", .flag = "--disable-features=CalculateNativeWinOcclusion,IntensiveWakeUpThrottling" },
    };
    for (managed_defaults) |d| {
        if (!hasFlagPrefix(argv.items, d.prefix)) {
            try appendUniqueArg(&argv, allocator, d.flag);
        }
    }

    try appendUniqueArg(&argv, allocator, "about:blank");

    std.log.info("[LAUNCHER] Spawning {s} on port {d} (Profile: {s})...", .{ b_conf.name, b_conf.target_port, final_data_dir });

    if (comptime builtin.os.tag == .windows) {
        var cmdline = std.ArrayList(u8).empty;
        defer cmdline.deinit(allocator);

        for (argv.items, 0..) |arg, arg_i| {
            if (arg_i > 0) try cmdline.append(allocator, ' ');
            try appendWindowsQuotedArg(&cmdline, allocator, arg);
        }
        try cmdline.append(allocator, 0);

        var si = win_k32.STARTUPINFOA{};
        si.cb = @sizeOf(win_k32.STARTUPINFOA);
        var pi: win_k32.PROCESS_INFORMATION = undefined;
        const DETACHED_PROCESS: u32 = 0x00000008;
        const CREATE_BREAKAWAY_FROM_JOB: u32 = 0x01000000;

        var success = win_k32.CreateProcessA(
            null,
            cmdline.items.ptr,
            null,
            null,
            0,
            DETACHED_PROCESS | CREATE_BREAKAWAY_FROM_JOB,
            null,
            null,
            &si,
            &pi,
        );

        if (success != 0) {
            std.log.info("[LAUNCHER] Spawned process with CREATE_BREAKAWAY_FROM_JOB", .{});
        } else {
            const err_code = win_k32.GetLastError();
            if (err_code == 5) {
                std.log.warn("[LAUNCHER] Parent Job Object denies breakaway (code 5); spawning with DETACHED_PROCESS only", .{});
                success = win_k32.CreateProcessA(
                    null,
                    cmdline.items.ptr,
                    null,
                    null,
                    0,
                    DETACHED_PROCESS,
                    null,
                    null,
                    &si,
                    &pi,
                );
            }
        }

        if (success == 0) {
            const err_code = win_k32.GetLastError();
            std.log.err("[LAUNCHER] Failed to spawn {s} via CreateProcessA (GetLastError: {d}, cmdline: '{s}')", .{ b_conf.name, err_code, cmdline.items });
            return error.ProcessSpawnFailed;
        }

        const pid = pi.dwProcessId;
        _ = win_k32.CloseHandle(pi.hThread);
        _ = win_k32.CloseHandle(pi.hProcess);

        if (writePidFile(allocator, final_data_dir, pid)) {
            std.log.info("[LAUNCHER] Recorded detached PID {d} for {s} in {s}/cdp-sup.pid", .{ pid, b_conf.name, final_data_dir });
        } else {
            std.log.warn("[LAUNCHER] Failed to write cdp-sup.pid for {s} (PID {d}) in {s}", .{ b_conf.name, pid, final_data_dir });
        }
    } else {
        var child = std.process.spawn(main.io, .{
            .argv = argv.items,
        }) catch |err| {
            std.log.err("[LAUNCHER] Failed to spawn {s}: {any}", .{ b_conf.name, err });
            return err;
        };

        if (getChildPid(&child)) |pid| {
            if (writePidFile(allocator, final_data_dir, pid)) {
                std.log.info("[LAUNCHER] Recorded PID {d} for {s} in {s}/cdp-sup.pid", .{ pid, b_conf.name, final_data_dir });
            } else {
                std.log.warn("[LAUNCHER] Failed to write cdp-sup.pid for {s} (PID {d}) in {s}", .{ b_conf.name, pid, final_data_dir });
            }
        }

        if (std.Thread.spawn(.{}, reapChildThread, .{child})) |reaper_thread| {
            reaper_thread.detach();
        } else |err| {
            std.log.warn("[LAUNCHER] Failed to spawn child reaper thread for {s}: {any}", .{ b_conf.name, err });
        }
    }

    const slot = getPortSlot(b_conf.target_port);
    _ = slot.spawn_count.fetchAdd(1, .acq_rel);
    slot.last_unmanaged_warn.store(0, .release);

    std.log.info("[LAUNCHER] {s} spawned successfully", .{b_conf.name});
}

pub fn ensureRunning(
    allocator: std.mem.Allocator,
    b_conf: config.BrowserConfig,
    s_engine: ?*script.ScriptEngine,
    is_restart: bool,
) !void {
    // Single-flight launch lock per target port to prevent concurrent spawn stampedes
    const port_mutex = acquirePortMutex(b_conf.target_port);
    port_mutex.lock();
    defer port_mutex.unlock();

    if (isBrowserHealthy(allocator, b_conf.target_host, b_conf.target_port)) {
        if (isProcessAdoptable(allocator, b_conf)) {
            return;
        } else {
            std.log.err("[LAUNCHER] Port {d} is occupied by an unmanaged process (lacks cdp-sup.pid)! Refusing to adopt foreign process.", .{b_conf.target_port});
            return error.PortOccupiedByUnmanagedProcess;
        }
    }

    const resolved_dir = resolveUserDataDir(allocator, b_conf.user_data_dir) catch null;
    defer if (resolved_dir) |d| allocator.free(d);

    if (resolved_dir) |d| {
        if (readPidFile(allocator, d)) |old_pid| {
            if (isPidAlive(old_pid)) {
                if (!is_restart) {
                    std.log.warn("[LAUNCHER] Supervised {s} PID {d} is still alive while port {d} is unresponsive; refusing to spawn duplicate", .{ b_conf.name, old_pid, b_conf.target_port });
                    return error.SupervisedProcessUnresponsive;
                }
                std.log.warn("[LAUNCHER] Supervised {s} PID {d} is alive but unresponsive on port {d}; terminating before restart", .{ b_conf.name, old_pid, b_conf.target_port });
                terminateSupervisedPid(old_pid);
                if (isPidAlive(old_pid)) {
                    std.log.err("[LAUNCHER] Failed to terminate hung {s} PID {d}; aborting restart to preserve cdp-sup.pid", .{ b_conf.name, old_pid });
                    return error.FailedToTerminateHungBrowser;
                }
                deletePidFileIfMatches(allocator, d, old_pid);
            } else {
                deletePidFileIfMatches(allocator, d, old_pid);
            }
        }
        cleanupStaleSingletonLocks(d);
    }

    try launchBrowser(allocator, b_conf, s_engine, is_restart);

    var attempts: usize = 0;
    while (attempts < 60) : (attempts += 1) {
        time.sleepMs(200);
        if (isBrowserHealthy(allocator, b_conf.target_host, b_conf.target_port)) {
            std.log.info("[LAUNCHER] {s} port {d} is now healthy and accepting connections.", .{ b_conf.name, b_conf.target_port });
            return;
        }
    }

    std.log.warn("[LAUNCHER] Timed out waiting for {s} to respond on port {d}", .{ b_conf.name, b_conf.target_port });
    return error.BrowserStartTimeout;
}

/// Delete cdp-sup.pid only if it still names `pid`. A concurrent relaunch may have already
/// written a new anchor for a fresh process; deleting it would orphan that browser.
fn deletePidFileIfMatches(allocator: std.mem.Allocator, data_dir: []const u8, pid: ?u32) void {
    const expected = pid orelse return;
    const current = readPidFile(allocator, data_dir) orelse return;
    if (current == expected) deletePidFile(data_dir);
}

/// True while stopBrowser is tearing down the browser on `port`. The watchdog must not treat
/// a still-responding-but-closing browser as "desired running" during this window.
pub fn isStopping(port: u16) bool {
    return getPortSlot(port).stopping.load(.acquire);
}

pub fn stopBrowser(allocator: std.mem.Allocator, b_conf: config.BrowserConfig) bool {
    const stop_slot = getPortSlot(b_conf.target_port);
    stop_slot.stopping.store(true, .release);
    defer stop_slot.stopping.store(false, .release);
    // Serialize with ensureRunning on the same port so a watchdog relaunch cannot interleave
    // with this stop (and have its fresh cdp-sup.pid deleted by our cleanup).
    const port_mutex = acquirePortMutex(b_conf.target_port);
    port_mutex.lock();
    defer port_mutex.unlock();

    if (!isBrowserHealthy(allocator, b_conf.target_host, b_conf.target_port)) {
        return true;
    }

    // Ownership invariant: never stop a browser process without a valid cdp-sup.pid anchor
    if (!isProcessAdoptable(allocator, b_conf)) {
        std.log.warn("[LAUNCHER] Refusing to stop unmanaged browser on port {d} ({s})", .{ b_conf.target_port, b_conf.name });
        return false;
    }

    const resolved_dir = resolveUserDataDir(allocator, b_conf.user_data_dir) catch null;
    defer if (resolved_dir) |d| allocator.free(d);
    const tracked_pid: ?u32 = if (resolved_dir) |d| readPidFile(allocator, d) else null;

    var graceful_sent = false;
    if (http.get(allocator, b_conf.target_host, b_conf.target_port, "/json/version") catch null) |resp_val| {
        var resp = resp_val;
        defer resp.deinit();

        const search_key = "/devtools/browser/";
        if (resp.status_code == 200) {
            if (std.mem.indexOf(u8, resp.body, search_key)) |key_pos| {
                var path_end: usize = key_pos + search_key.len;
                while (path_end < resp.body.len and resp.body[path_end] != '"' and resp.body[path_end] != ' ' and resp.body[path_end] != '\r' and resp.body[path_end] != '\n') : (path_end += 1) {}
                const ws_path = resp.body[key_pos..path_end];

                const ip = net_util.parseIpv4(b_conf.target_host);
                if (net_util.connectTcp(ip, b_conf.target_port) catch null) |fd| {
                    defer net_util.closeSocket(fd);
                    net_util.setBlocking(fd);
                    net_util.setSocketTimeouts(fd, 2000);

                    var req_buf: [512]u8 = undefined;
                    if (std.fmt.bufPrint(&req_buf,
                        "GET {s} HTTP/1.1\r\n" ++
                        "Host: 127.0.0.1:{d}\r\n" ++
                        "Upgrade: websocket\r\n" ++
                        "Connection: Upgrade\r\n" ++
                        "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n" ++
                        "Sec-WebSocket-Version: 13\r\n\r\n",
                        .{ ws_path, b_conf.target_port },
                    ) catch null) |req| {
                        if (net_util.sendSocket(fd, req)) {
                            var res_buf: [512]u8 = undefined;
                            const bytes_read = net_util.recvSocket(fd, &res_buf);
                            if (bytes_read > 0 and std.mem.indexOf(u8, res_buf[0..@intCast(bytes_read)], "101") != null) {
                                const payload = "{\"id\":9999,\"method\":\"Browser.close\"}";
                                const mask = [4]u8{ 0x3a, 0x7b, 0x1f, 0x92 };
                                var frame: [2 + 4 + payload.len]u8 = undefined;
                                frame[0] = 0x81;
                                frame[1] = 0x80 | @as(u8, payload.len);
                                @memcpy(frame[2..6], &mask);
                                for (payload, 0..) |b, i| {
                                    frame[6 + i] = b ^ mask[i % 4];
                                }
                                graceful_sent = net_util.sendSocket(fd, &frame);
                            }
                        }
                    }
                }
            }
        }
    }

    if (graceful_sent) {
        var attempts: usize = 0;
        while (attempts < 25) : (attempts += 1) {
            time.sleepMs(100);
            const pid_exited = if (tracked_pid) |pid| !isPidAlive(pid) else true;
            const port_down = !isBrowserHealthy(allocator, b_conf.target_host, b_conf.target_port);
            if (pid_exited and port_down) {
                std.log.info("[LAUNCHER] Browser '{s}' (port {d}) stopped cleanly via Browser.close", .{ b_conf.name, b_conf.target_port });
                if (resolved_dir) |d| deletePidFileIfMatches(allocator, d, tracked_pid);
                return true;
            }
        }
    }

    // Fallback: terminate only the tracked supervised PID from cdp-sup.pid;
    // never delete cdp-sup.pid while the process itself is still alive.
    if (tracked_pid) |pid| {
        if (isPidAlive(pid)) {
            std.log.warn("[LAUNCHER] Graceful Browser.close left '{s}' PID {d} alive; terminating supervised PID", .{ b_conf.name, pid });
            terminateSupervisedPid(pid);
        }
        if (isPidAlive(pid)) {
            std.log.err("[LAUNCHER] Supervised PID {d} for '{s}' failed to exit; retaining cdp-sup.pid", .{ pid, b_conf.name });
            return false;
        }
        if (resolved_dir) |d| deletePidFileIfMatches(allocator, d, tracked_pid);
        return !isBrowserHealthy(allocator, b_conf.target_host, b_conf.target_port);
    }

    return false;
}
