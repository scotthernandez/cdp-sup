const std = @import("std");
const builtin = @import("builtin");
const config = @import("config.zig");
const http = @import("http.zig");
const main = @import("main.zig");
const time = @import("time.zig");
const script = @import("script.zig");
const net_util = @import("net_util.zig");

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

    var buf: [4096:0]u8 = undefined;
    if (raw_path.len >= buf.len) return try allocator.dupe(u8, raw_path);
    @memcpy(buf[0..raw_path.len], raw_path);
    buf[raw_path.len] = 0;

    if (builtin.os.tag == .windows) {
        _ = win_k32.CreateDirectoryA("data", null);
        _ = win_k32.CreateDirectoryA(&buf, null);

        var full_buf: [4096]u8 = undefined;
        const len = win_k32.GetFullPathNameA(&buf, full_buf.len, &full_buf, null);
        if (len > 0 and len < full_buf.len) {
            return try allocator.dupe(u8, full_buf[0..len]);
        }
    } else {
        _ = std.c.mkdir("data", 0o755);
        _ = std.c.mkdir(&buf, 0o755);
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

pub fn writePidFile(allocator: std.mem.Allocator, data_dir: []const u8, pid: u32) void {
    _ = allocator;
    var path_buf: [1024]u8 = undefined;
    const pid_path = std.fmt.bufPrint(&path_buf, "{s}/cdp-sup.pid", .{data_dir}) catch return;

    var buf: [1024:0]u8 = undefined;
    if (pid_path.len >= buf.len) return;
    @memcpy(buf[0..pid_path.len], pid_path);
    buf[pid_path.len] = 0;

    const f = std.c.fopen(&buf, "wb") orelse return;
    defer _ = std.c.fclose(f);

    var pid_str_buf: [32]u8 = undefined;
    const pid_str = std.fmt.bufPrint(&pid_str_buf, "{d}\n", .{pid}) catch return;
    _ = std.c.fwrite(pid_str.ptr, 1, pid_str.len, f);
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
    // 1. Port must be actively responding with CDP /json/version
    if (!isBrowserHealthy(allocator, b_conf.target_host, b_conf.target_port)) {
        return false;
    }

    // 2. Resolve profile data dir
    const resolved_dir = resolveUserDataDir(allocator, b_conf.user_data_dir) catch return false;
    defer allocator.free(resolved_dir);

    // 3. Verify ownership: must have a cdp-sup.pid file pointing to a currently living process
    const pid = readPidFile(allocator, resolved_dir) orelse {
        // No pid file: this browser was NOT started by cdp-sup (e.g. user personal browser).
        // Safety invariant: NEVER adopt unmanaged or manually started personal browsers.
        std.log.info("[LAUNCHER] Browser on port {d} is running without cdp-sup.pid anchor; will NOT be adopted (unmanaged)", .{b_conf.target_port});
        return false;
    };

    if (isPidAlive(pid)) {
        return true;
    }

    // Stale PID file: PID is dead on OS
    std.log.warn("[LAUNCHER] Found stale cdp-sup.pid ({d}) for {s}; cleaning up", .{ pid, b_conf.name });
    deletePidFile(resolved_dir);
    return false;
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

pub fn launchBrowser(
    allocator: std.mem.Allocator,
    b_conf: config.BrowserConfig,
    s_engine: ?*script.ScriptEngine,
    is_restart: bool,
) !void {
    // 1. Resolve user_data_dir to an absolute path (supporting relative paths)
    const resolved_data_dir = try resolveUserDataDir(allocator, b_conf.user_data_dir);
    defer allocator.free(resolved_data_dir);

    // 2. Query QuickJS on_launch hook if script_engine is provided
    var launch_res: script.LaunchResult = .{};
    if (s_engine) |se| {
        launch_res = se.evalLaunch(allocator, b_conf.name, b_conf.target_port, resolved_data_dir, is_restart) catch |err| blk: {
            std.log.warn("[LAUNCHER] on_launch hook failed for {s}: {any}; using defaults", .{ b_conf.name, err });
            break :blk .{};
        };
    }
    defer launch_res.deinit(allocator);

    // 3. Resolve executable path:
    // Priority: Explicit config.json > QuickJS on_launch hook
    var exe_path: []const u8 = b_conf.executable;

    if (!std.mem.eql(u8, exe_path, "auto") and exe_path.len > 0) {
        // User explicitly specified binary path in config.json
    } else if (launch_res.executable) |hook_exe| {
        // QuickJS on_launch hook dynamically found/specified binary
        exe_path = hook_exe;
    } else {
        std.log.err("[LAUNCHER] Could not resolve executable for browser '{s}'. Return it from init_browser() in config.js or set in config.json", .{b_conf.name});
        return error.ExecutableNotFound;
    }

    // Determine final user_data_dir (can be overridden by on_launch)
    const final_data_dir = if (launch_res.user_data_dir) |dir| dir else resolved_data_dir;

    // Prepare argument list
    var port_buf: [32]u8 = undefined;
    const port_arg = try std.fmt.bufPrint(&port_buf, "--remote-debugging-port={d}", .{b_conf.target_port});

    var data_dir_buf: [1024]u8 = undefined;
    const data_dir_arg = try std.fmt.bufPrint(&data_dir_buf, "--user-data-dir={s}", .{final_data_dir});

    var argv = std.ArrayList([]const u8).empty;
    defer argv.deinit(allocator);

    try argv.append(allocator, exe_path);
    try argv.append(allocator, port_arg);
    try argv.append(allocator, "--remote-debugging-address=0.0.0.0");
    try argv.append(allocator, "--remote-allow-origins=*");
    try argv.append(allocator, data_dir_arg);

    // Append flags from on_launch hook (if any)
    if (launch_res.flags.len > 0) {
        for (launch_res.flags) |flag| {
            try argv.append(allocator, flag);
        }
    } else {
        try argv.append(allocator, "--no-first-run");
        try argv.append(allocator, "--no-default-browser-check");
    }

    for (b_conf.extra_args) |arg| {
        try argv.append(allocator, arg);
    }

    try argv.append(allocator, "about:blank");

    std.log.info("[LAUNCHER] Spawning {s} on port {d} (Profile: {s})...", .{ b_conf.name, b_conf.target_port, final_data_dir });

    if (comptime builtin.os.tag == .windows) {
        var cmdline = std.ArrayList(u8).empty;
        defer cmdline.deinit(allocator);

        for (argv.items, 0..) |arg, arg_i| {
            if (arg_i > 0) try cmdline.append(allocator, ' ');
            const needs_quotes = std.mem.indexOf(u8, arg, " ") != null;
            if (needs_quotes) try cmdline.append(allocator, '"');
            try cmdline.appendSlice(allocator, arg);
            if (needs_quotes) try cmdline.append(allocator, '"');
        }
        try cmdline.append(allocator, 0); // null terminator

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
            if (err_code == 5) { // ERROR_ACCESS_DENIED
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

        writePidFile(allocator, final_data_dir, pid);
        std.log.info("[LAUNCHER] Recorded detached PID {d} for {s} in {s}/cdp-sup.pid", .{ pid, b_conf.name, final_data_dir });
    } else {
        var child = std.process.spawn(main.io, .{
            .argv = argv.items,
        }) catch |err| {
            std.log.err("[LAUNCHER] Failed to spawn {s}: {any}", .{ b_conf.name, err });
            return err;
        };

        if (getChildPid(&child)) |pid| {
            writePidFile(allocator, final_data_dir, pid);
            std.log.info("[LAUNCHER] Recorded PID {d} for {s} in {s}/cdp-sup.pid", .{ pid, b_conf.name, final_data_dir });
        }

        if (std.Thread.spawn(.{}, reapChildThread, .{child})) |reaper_thread| {
            reaper_thread.detach();
        } else |err| {
            std.log.warn("[LAUNCHER] Failed to spawn child reaper thread for {s}: {any}", .{ b_conf.name, err });
        }
    }

    std.log.info("[LAUNCHER] {s} spawned successfully", .{b_conf.name});
}

pub fn ensureRunning(
    allocator: std.mem.Allocator,
    b_conf: config.BrowserConfig,
    s_engine: ?*script.ScriptEngine,
    is_restart: bool,
) !void {
    if (isBrowserHealthy(allocator, b_conf.target_host, b_conf.target_port)) {
        if (isProcessAdoptable(allocator, b_conf)) {
            return;
        } else {
            std.log.err("[LAUNCHER] Port {d} is occupied by an unmanaged process (lacks cdp-sup.pid)! Refusing to adopt foreign process.", .{b_conf.target_port});
            return error.PortOccupiedByUnmanagedProcess;
        }
    }

    try launchBrowser(allocator, b_conf, s_engine, is_restart);

    // Wait up to 5 seconds for port to begin responding
    var attempts: usize = 0;
    while (attempts < 25) : (attempts += 1) {
        time.sleepMs(200);
        if (isBrowserHealthy(allocator, b_conf.target_host, b_conf.target_port)) {
            std.log.info("[LAUNCHER] {s} port {d} is now healthy and accepting connections.", .{ b_conf.name, b_conf.target_port });
            return;
        }
    }

    std.log.warn("[LAUNCHER] Timed out waiting for {s} to respond on port {d}", .{ b_conf.name, b_conf.target_port });
}

pub fn stopBrowser(allocator: std.mem.Allocator, b_conf: config.BrowserConfig) bool {
    if (!isBrowserHealthy(allocator, b_conf.target_host, b_conf.target_port)) {
        return true; // Already stopped
    }

    // 1. Fetch /json/version to extract the webSocketDebuggerUrl path
    var resp = http.get(allocator, b_conf.target_host, b_conf.target_port, "/json/version") catch return false;
    defer resp.deinit();

    if (resp.status_code != 200 or resp.body.len == 0) return false;

    const search_key = "/devtools/browser/";
    const key_pos = std.mem.indexOf(u8, resp.body, search_key) orelse return false;

    var path_end: usize = key_pos + search_key.len;
    while (path_end < resp.body.len and resp.body[path_end] != '"' and resp.body[path_end] != ' ' and resp.body[path_end] != '\r' and resp.body[path_end] != '\n') : (path_end += 1) {}
    const ws_path = resp.body[key_pos..path_end];

    // 2. Connect to upstream browser CDP port
    const ip = net_util.parseIpv4(b_conf.target_host);
    const fd = net_util.connectTcp(ip, b_conf.target_port) catch return false;
    defer net_util.closeSocket(fd);

    net_util.setBlocking(fd);

    // 3. Send WebSocket upgrade handshake
    var req_buf: [512]u8 = undefined;
    const req = std.fmt.bufPrint(&req_buf,
        "GET {s} HTTP/1.1\r\n" ++
        "Host: 127.0.0.1:{d}\r\n" ++
        "Upgrade: websocket\r\n" ++
        "Connection: Upgrade\r\n" ++
        "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n" ++
        "Sec-WebSocket-Version: 13\r\n\r\n",
        .{ ws_path, b_conf.target_port },
    ) catch return false;

    if (!net_util.sendSocket(fd, req)) return false;

    // 4. Read HTTP 101 Switching Protocols response
    var res_buf: [512]u8 = undefined;
    const bytes_read = net_util.recvSocket(fd, &res_buf);
    if (bytes_read <= 0 or std.mem.indexOf(u8, res_buf[0..@intCast(bytes_read)], "101") == null) {
        return false;
    }

    // 5. Send masked WebSocket frame for {"id":9999,"method":"Browser.close"}
    const payload = "{\"id\":9999,\"method\":\"Browser.close\"}";
    const mask = [4]u8{ 0x3a, 0x7b, 0x1f, 0x92 };
    var frame: [2 + 4 + payload.len]u8 = undefined;
    frame[0] = 0x81; // FIN + text
    frame[1] = 0x80 | @as(u8, payload.len); // Masked + payload len
    @memcpy(frame[2..6], &mask);
    for (payload, 0..) |b, i| {
        frame[6 + i] = b ^ mask[i % 4];
    }

    if (!net_util.sendSocket(fd, &frame)) return false;

    // 6. Wait up to 2 seconds for browser process to terminate
    var attempts: usize = 0;
    while (attempts < 20) : (attempts += 1) {
        time.sleepMs(100);
        if (!isBrowserHealthy(allocator, b_conf.target_host, b_conf.target_port)) {
            std.log.info("[LAUNCHER] Browser '{s}' (port {d}) stopped successfully via Browser.close", .{ b_conf.name, b_conf.target_port });
            if (resolveUserDataDir(allocator, b_conf.user_data_dir)) |dir| {
                defer allocator.free(dir);
                deletePidFile(dir);
            } else |_| {}
            return true;
        }
    }

    return false;
}
