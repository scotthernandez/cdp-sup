const std = @import("std");
const builtin = @import("builtin");
const config = @import("config.zig");
const main = @import("main.zig");
const time = @import("time.zig");
const launcher = @import("launcher.zig");
const sync = @import("sync.zig");

pub const qjs = struct {
    pub const JSRuntime = opaque {};
    pub const JSContext = opaque {};
    pub const JSValue = extern struct {
        u: u64 = 0,
        tag: i64 = 3,
    };

    pub const JS_TAG_FIRST: i64 = -9;
    pub const JS_TAG_NULL: i64 = 2;
    pub const JS_TAG_UNDEFINED: i64 = 3;
    pub const JS_TAG_EXCEPTION: i64 = 6;
    pub const JS_TAG_OBJECT: i64 = -1;
    pub const JS_TAG_STRING: i64 = -7;

    pub const JS_NULL: JSValue = .{ .u = 0, .tag = JS_TAG_NULL };
    pub const JS_UNDEFINED: JSValue = .{ .u = 0, .tag = JS_TAG_UNDEFINED };
    pub const JS_EXCEPTION: JSValue = .{ .u = 0, .tag = JS_TAG_EXCEPTION };

    pub const JS_EVAL_TYPE_GLOBAL: c_int = 0;

    pub fn JS_IsException(v: JSValue) bool {
        return v.tag == JS_TAG_EXCEPTION;
    }

    pub fn JS_IsObject(v: JSValue) bool {
        return v.tag == JS_TAG_OBJECT;
    }

    pub fn JS_IsUndefined(v: JSValue) bool {
        return v.tag == JS_TAG_UNDEFINED;
    }

    pub fn JS_IsNull(v: JSValue) bool {
        return v.tag == JS_TAG_NULL;
    }

    pub fn JS_IsString(v: JSValue) bool {
        return v.tag == JS_TAG_STRING;
    }

    pub extern "c" fn JS_NewRuntime() ?*JSRuntime;
    pub extern "c" fn JS_UpdateStackTop(rt: *JSRuntime) void;
    pub extern "c" fn JS_FreeRuntime(rt: *JSRuntime) void;
    pub extern "c" fn JS_NewContext(rt: *JSRuntime) ?*JSContext;
    pub extern "c" fn JS_FreeContext(ctx: *JSContext) void;
    pub extern "c" fn JS_GetGlobalObject(ctx: *JSContext) JSValue;
    pub extern "c" fn JS_NewObject(ctx: *JSContext) JSValue;
    pub extern "c" fn JS_NewArray(ctx: *JSContext) JSValue;
    pub extern "c" fn JS_NewStringLen(ctx: *JSContext, str: [*c]const u8, len: usize) JSValue;
    extern "c" fn JS_NewString_wrap(ctx: *JSContext, str: [*c]const u8) JSValue;
    extern "c" fn JS_NewInt32_wrap(ctx: *JSContext, val: i32) JSValue;
    extern "c" fn JS_NewInt64_wrap(ctx: *JSContext, val: i64) JSValue;
    extern "c" fn JS_NewBool_wrap(ctx: *JSContext, val: c_int) JSValue;
    extern "c" fn JS_NewCFunction_wrap(ctx: *JSContext, func: *const fn(?*JSContext, JSValue, c_int, [*c]JSValue) callconv(.c) JSValue, name: [*c]const u8, length: c_int) JSValue;
    extern "c" fn JS_FreeValue_wrap(ctx: *JSContext, v: JSValue) void;

    pub fn JS_NewString(ctx: *JSContext, str: [*c]const u8) JSValue {
        return JS_NewString_wrap(ctx, str);
    }
    pub fn JS_NewInt32(ctx: *JSContext, val: i32) JSValue {
        return JS_NewInt32_wrap(ctx, val);
    }
    pub fn JS_NewInt64(ctx: *JSContext, val: i64) JSValue {
        return JS_NewInt64_wrap(ctx, val);
    }
    pub fn JS_NewBool(ctx: *JSContext, val: c_int) JSValue {
        return JS_NewBool_wrap(ctx, val);
    }
    pub fn JS_NewCFunction(ctx: *JSContext, func: *const fn(?*JSContext, JSValue, c_int, [*c]JSValue) callconv(.c) JSValue, name: [*c]const u8, length: c_int) JSValue {
        return JS_NewCFunction_wrap(ctx, func, name, length);
    }
    pub fn JS_FreeValue(ctx: *JSContext, v: JSValue) void {
        JS_FreeValue_wrap(ctx, v);
    }
    pub extern "c" fn JS_SetPropertyStr(ctx: *JSContext, this_obj: JSValue, prop: [*c]const u8, val: JSValue) c_int;
    pub extern "c" fn JS_SetPropertyUint32(ctx: *JSContext, this_obj: JSValue, idx: u32, val: JSValue) c_int;
    pub extern "c" fn JS_GetPropertyStr(ctx: *JSContext, this_obj: JSValue, prop: [*c]const u8) JSValue;
    pub extern "c" fn JS_GetPropertyUint32(ctx: *JSContext, this_obj: JSValue, idx: u32) JSValue;
    pub extern "c" fn JS_IsFunction(ctx: *JSContext, val: JSValue) c_int;
    pub extern "c" fn JS_IsArray(ctx: *JSContext, val: JSValue) c_int;
    pub extern "c" fn JS_Call(ctx: *JSContext, func_obj: JSValue, this_obj: JSValue, argc: c_int, argv: [*c]JSValue) JSValue;
    pub extern "c" fn JS_Eval(ctx: *JSContext, input: [*c]const u8, input_len: usize, filename: [*c]const u8, eval_flags: c_int) JSValue;
    pub extern "c" fn JS_GetException(ctx: *JSContext) JSValue;
    pub extern "c" fn JS_ToString(ctx: *JSContext, val: JSValue) JSValue;
    pub extern "c" fn JS_ToCStringLen2(ctx: *JSContext, plen: ?*usize, val: JSValue, cesu8: c_int) ?[*:0]const u8;
    pub extern "c" fn JS_FreeCString(ctx: *JSContext, ptr: ?[*:0]const u8) void;
    pub extern "c" fn JS_ToInt32(ctx: *JSContext, pres: *i32, val: JSValue) c_int;
    pub extern "c" fn JS_ToBool(ctx: *JSContext, val: JSValue) c_int;

    pub fn JS_ToCString(ctx: *JSContext, val: JSValue) ?[*:0]const u8 {
        return JS_ToCStringLen2(ctx, null, val, 0);
    }
};

pub const default_config_js = @embedFile("default_config.js");

pub const RouteStatus = enum {
    new,
    failover,
};

pub const FailReason = enum {
    @"unreachable",
    crash,
    cooldown,
    challenge,
};

pub const RequestInfo = struct {
    domain: ?[]const u8 = null,
    client_ip: []const u8 = "127.0.0.1",
    path: []const u8 = "/",
};

pub const BrowserMetric = struct {
    name: []const u8,
    target_port: u16,
    is_healthy: bool,
    tab_count: usize,
    last_active_time: i64 = 0,
    request_count: usize = 0,
    error_count: usize = 0,
};

pub const RouteContext = struct {
    status: RouteStatus,
    failed_browser_name: ?[]const u8 = null,
    fail_reason: ?FailReason = null,
    request: RequestInfo,
    browsers: []const BrowserMetric,
};

pub const RouteDecision = struct {
    target_port: ?u16 = null,
    strategy: ?[]const u8 = null,
};

pub const ChallengeAction = union(enum) {
    failover: void,
    notify_only: void,
    ignore: void,
    cooldown: u32,
    await_human: u32,
};

var dry_run_fetch = std.atomic.Value(bool).init(false);

const DotEnvEntry = struct {
    key: []u8,
    val: []u8,
};

var dotenv_mutex: Mutex = .{};
var dotenv_entries: std.ArrayList(DotEnvEntry) = .empty;

pub fn setDotEnvValue(key: []const u8, val: []const u8) !void {
    if (key.len == 0) return;
    const alloc = std.heap.smp_allocator;
    dotenv_mutex.lock();
    defer dotenv_mutex.unlock();

    for (dotenv_entries.items) |*entry| {
        if (std.mem.eql(u8, entry.key, key)) {
            const new_val = try alloc.dupe(u8, val);
            alloc.free(entry.val);
            entry.val = new_val;
            return;
        }
    }

    const k_dup = try alloc.dupe(u8, key);
    errdefer alloc.free(k_dup);
    const v_dup = try alloc.dupe(u8, val);
    errdefer alloc.free(v_dup);
    try dotenv_entries.append(alloc, .{ .key = k_dup, .val = v_dup });
}

pub fn getDotEnvValue(key: []const u8) ?[]const u8 {
    dotenv_mutex.lock();
    defer dotenv_mutex.unlock();
    for (dotenv_entries.items) |entry| {
        if (std.mem.eql(u8, entry.key, key)) return entry.val;
    }
    return null;
}

pub fn clearDotEnv() void {
    const alloc = std.heap.smp_allocator;
    dotenv_mutex.lock();
    defer dotenv_mutex.unlock();
    for (dotenv_entries.items) |entry| {
        alloc.free(entry.key);
        alloc.free(entry.val);
    }
    dotenv_entries.clearRetainingCapacity();
}

pub fn parseDotEnvContent(content: []const u8) void {
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;

        const clean_line = if (std.mem.startsWith(u8, line, "export "))
            std.mem.trimStart(u8, line["export ".len..], " \t")
        else
            line;

        const eq_idx = std.mem.indexOfScalar(u8, clean_line, '=') orelse continue;
        const key = std.mem.trim(u8, clean_line[0..eq_idx], " \t");
        if (key.len == 0) continue;

        var val = std.mem.trim(u8, clean_line[eq_idx + 1 ..], " \t");
        if (val.len >= 2 and ((val[0] == '"' and val[val.len - 1] == '"') or (val[0] == '\'' and val[val.len - 1] == '\''))) {
            val = val[1 .. val.len - 1];
        } else if (std.mem.indexOf(u8, val, " #")) |cmt| {
            val = std.mem.trimEnd(u8, val[0..cmt], " \t");
        }
        setDotEnvValue(key, val) catch {};
    }
}

pub fn loadDotEnvFile(path: []const u8) void {
    if (path.len == 0) return;
    const alloc = std.heap.smp_allocator;
    const content = readFileAlloc(alloc, path, 128 * 1024) catch return;
    defer alloc.free(content);
    parseDotEnvContent(content);
}

pub fn loadEnvForConfig(config_path: []const u8, explicit_env_file: ?[]const u8) void {
    loadDotEnvFile(".env");
    if (config_path.len > 0) {
        if (isDirectory(config_path)) {
            var p_buf: [1024]u8 = undefined;
            if (std.fmt.bufPrint(&p_buf, "{s}/.env", .{config_path}) catch null) |sub_env| {
                loadDotEnvFile(sub_env);
            }
        } else if (std.mem.lastIndexOfAny(u8, config_path, "/\\")) |sep| {
            var p_buf: [1024]u8 = undefined;
            if (std.fmt.bufPrint(&p_buf, "{s}/.env", .{config_path[0..sep]}) catch null) |sub_env| {
                loadDotEnvFile(sub_env);
            }
        }
    }
    if (explicit_env_file) |ef| {
        loadDotEnvFile(ef);
    }
}

pub fn redactSecretUrl(url: []const u8, buf: []u8) []const u8 {
    var pos: usize = 0;
    var out_len: usize = 0;
    const marker = "<REDACTED>";

    while (pos < url.len and out_len < buf.len) {
        const tok_m = std.mem.indexOfPos(u8, url, pos, "token=");
        const bot_m = std.mem.indexOfPos(u8, url, pos, "/bot");

        var use_tok = false;
        var next_m: ?usize = null;
        if (tok_m) |ti| {
            if (bot_m) |bi| {
                if (ti <= bi) {
                    next_m = ti;
                    use_tok = true;
                } else {
                    next_m = bi;
                }
            } else {
                next_m = ti;
                use_tok = true;
            }
        } else if (bot_m) |bi| {
            next_m = bi;
        }

        const idx = next_m orelse {
            const rem = @min(url.len - pos, buf.len - out_len);
            @memcpy(buf[out_len .. out_len + rem], url[pos .. pos + rem]);
            out_len += rem;
            break;
        };

        const prefix_len: usize = if (use_tok) "token=".len else "/bot".len;
        const copy_pre = @min((idx + prefix_len) - pos, buf.len - out_len);
        @memcpy(buf[out_len .. out_len + copy_pre], url[pos .. pos + copy_pre]);
        out_len += copy_pre;

        const m_copy = @min(marker.len, buf.len - out_len);
        @memcpy(buf[out_len .. out_len + m_copy], marker[0..m_copy]);
        out_len += m_copy;

        var scan = idx + prefix_len;
        while (scan < url.len) : (scan += 1) {
            const c = url[scan];
            if (use_tok and c == '&') break;
            if (!use_tok and (c == '/' or c == '?')) break;
        }
        pos = scan;
    }

    return buf[0..out_len];
}

pub const TabInfo = struct {
    id: []const u8,
    url: []const u8,
    title: []const u8,
    is_blank: bool = false,
    is_orphan: bool = false,
    age_seconds: i64 = 0,
};

pub const ReapContext = struct {
    tab: TabInfo,
    browser_name: []const u8 = "",
    tab_count: usize = 0,
    active_ws_count: usize = 0,
    can_reap: bool = false,
};

const js_log = std.log.scoped(.js);

fn emitJsConsole(ctx: ?*qjs.JSContext, argc: c_int, argv: [*c]qjs.JSValue, comptime level: std.log.Level) void {
    var buf: [2048]u8 = undefined;
    var pos: usize = 0;
    const count: usize = if (argc > 0) @intCast(argc) else 0;
    for (0..count) |i| {
        const str = qjs.JS_ToCString(ctx.?, argv[i]) orelse continue;
        defer qjs.JS_FreeCString(ctx.?, str);
        const span = std.mem.span(str);
        if (pos > 0 and pos < buf.len) {
            buf[pos] = ' ';
            pos += 1;
        }
        const copy_len = @min(span.len, buf.len - pos);
        if (copy_len > 0) {
            @memcpy(buf[pos .. pos + copy_len], span[0..copy_len]);
            pos += copy_len;
        }
    }
    const msg = buf[0..pos];
    switch (level) {
        .info => js_log.info("{s}", .{msg}),
        .warn => js_log.warn("{s}", .{msg}),
        .err => if (builtin.is_test) js_log.warn("[console.error] {s}", .{msg}) else js_log.err("{s}", .{msg}),
        .debug => js_log.debug("{s}", .{msg}),
    }
}

pub fn jsConsoleLog(ctx: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    _ = this_val;
    emitJsConsole(ctx, argc, argv, .info);
    return qjs.JS_UNDEFINED;
}

pub fn jsConsoleWarn(ctx: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    _ = this_val;
    emitJsConsole(ctx, argc, argv, .warn);
    return qjs.JS_UNDEFINED;
}

pub fn jsConsoleError(ctx: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    _ = this_val;
    emitJsConsole(ctx, argc, argv, .err);
    return qjs.JS_UNDEFINED;
}

pub fn jsEnv(ctx: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    if (argc < 1) return qjs.JS_UNDEFINED;
    const key_c = qjs.JS_ToCString(ctx.?, argv[0]) orelse return qjs.JS_UNDEFINED;
    defer qjs.JS_FreeCString(ctx.?, key_c);

    if (std.c.getenv(key_c)) |val_c| {
        const span = std.mem.span(val_c);
        return qjs.JS_NewStringLen(ctx.?, span.ptr, span.len);
    }
    if (getDotEnvValue(std.mem.span(key_c))) |val| {
        return qjs.JS_NewStringLen(ctx.?, val.ptr, val.len);
    }
    return qjs.JS_UNDEFINED;
}

pub fn jsSleep(ctx: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    if (argc < 1) return qjs.JS_UNDEFINED;
    var ms: i32 = 0;
    if (qjs.JS_ToInt32(ctx.?, &ms, argv[0]) == 0 and ms > 0) {
        time.sleepMs(@intCast(ms));
    }
    return qjs.JS_UNDEFINED;
}

const OwnedHeader = struct {
    name: []u8,
    value: []u8,
};

fn freeOwnedHeaders(allocator: std.mem.Allocator, headers: []const OwnedHeader) void {
    for (headers) |h| {
        allocator.free(h.name);
        allocator.free(h.value);
    }
    if (headers.len > 0) allocator.free(headers);
}

fn isSafeHeaderSegment(s: []const u8) bool {
    for (s) |c| {
        if (c == '\r' or c == '\n' or c == 0) return false;
    }
    return true;
}

const AsyncFetchArgs = struct {
    url: []const u8,
    method: []const u8,
    body: ?[]const u8,
    headers: []const OwnedHeader,
};

fn runAsyncFetchWorker(args: AsyncFetchArgs) void {
    const alloc = std.heap.smp_allocator;
    defer alloc.free(args.url);
    defer alloc.free(args.method);
    defer if (args.body) |b| alloc.free(b);
    defer freeOwnedHeaders(alloc, args.headers);

    const res = doHttpFetch(alloc, args.url, args.method, args.body, args.headers);
    if (res.body.len > 0) alloc.free(res.body);
}

fn doHttpFetch(
    allocator: std.mem.Allocator,
    url: []const u8,
    method_str: []const u8,
    body: ?[]const u8,
    headers: []const OwnedHeader,
) struct { status: u16, body: []const u8 } {
    const io_instance = if (builtin.is_test) std.testing.io else main.io;
    var client = std.http.Client{
        .allocator = allocator,
        .io = io_instance,
    };
    defer client.deinit();

    var method = std.http.Method.GET;
    if (std.ascii.eqlIgnoreCase(method_str, "POST")) {
        method = .POST;
    } else if (std.ascii.eqlIgnoreCase(method_str, "PUT")) {
        method = .PUT;
    } else if (std.ascii.eqlIgnoreCase(method_str, "DELETE")) {
        method = .DELETE;
    } else if (std.ascii.eqlIgnoreCase(method_str, "HEAD")) {
        method = .HEAD;
    } else if (std.ascii.eqlIgnoreCase(method_str, "PATCH")) {
        method = .PATCH;
    }

    var writer_buf: [64 * 1024]u8 = undefined;
    var writer = std.Io.Writer.fixed(&writer_buf);

    var req_headers = std.http.Client.Request.Headers{};
    var extra_list = std.ArrayList(std.http.Header).empty;
    defer extra_list.deinit(allocator);

    var has_ct = false;
    for (headers) |h| {
        if (std.ascii.eqlIgnoreCase(h.name, "content-type")) {
            req_headers.content_type = .{ .override = h.value };
            has_ct = true;
        } else if (std.ascii.eqlIgnoreCase(h.name, "authorization")) {
            req_headers.authorization = .{ .override = h.value };
        } else if (std.ascii.eqlIgnoreCase(h.name, "user-agent")) {
            req_headers.user_agent = .{ .override = h.value };
        } else if (std.ascii.eqlIgnoreCase(h.name, "host")) {
            req_headers.host = .{ .override = h.value };
        } else if (std.ascii.eqlIgnoreCase(h.name, "connection")) {
            req_headers.connection = .{ .override = h.value };
        } else if (std.ascii.eqlIgnoreCase(h.name, "accept-encoding")) {
            req_headers.accept_encoding = .{ .override = h.value };
        } else {
            extra_list.append(allocator, .{ .name = h.name, .value = h.value }) catch {};
        }
    }
    if (!has_ct and body != null) {
        req_headers.content_type = .{ .override = "application/json" };
    }

    const res = client.fetch(.{
        .location = .{ .url = url },
        .method = method,
        .payload = body,
        .headers = req_headers,
        .extra_headers = extra_list.items,
        .response_writer = &writer,
        .keep_alive = false,
    }) catch |err| {
        var redact_buf: [512]u8 = undefined;
        const safe_url = redactSecretUrl(url, &redact_buf);
        std.log.warn("[SCRIPT-FETCH] Request to {s} failed: {any}", .{ safe_url, err });
        return .{ .status = 0, .body = "" };
    };

    const status_val: u16 = @intFromEnum(res.status);
    if (status_val >= 400) {
        var redact_buf: [512]u8 = undefined;
        const safe_url = redactSecretUrl(url, &redact_buf);
        std.log.warn("[SCRIPT-FETCH] Request to {s} returned HTTP {d}", .{ safe_url, status_val });
    }
    const body_copy = allocator.dupe(u8, writer_buf[0..writer.end]) catch "";
    return .{ .status = status_val, .body = body_copy };
}

fn makeResponse(ctx: *qjs.JSContext, status: u16, ok: bool, body: []const u8, is_async: bool) qjs.JSValue {
    const global = qjs.JS_GetGlobalObject(ctx);
    defer qjs.JS_FreeValue(ctx, global);

    const make_fn = qjs.JS_GetPropertyStr(ctx, global, "__makeResponse");
    defer qjs.JS_FreeValue(ctx, make_fn);

    if (qjs.JS_IsFunction(ctx, make_fn) == 0) {
        return qjs.JS_UNDEFINED;
    }

    const str_val = qjs.JS_NewStringLen(ctx, body.ptr, body.len);
    defer qjs.JS_FreeValue(ctx, str_val);

    var args = [_]qjs.JSValue{
        qjs.JS_NewInt32(ctx, @intCast(status)),
        qjs.JS_NewBool(ctx, if (ok) 1 else 0),
        str_val,
        qjs.JS_NewBool(ctx, if (is_async) 1 else 0),
    };
    return qjs.JS_Call(ctx, make_fn, global, 4, &args);
}

pub fn jsFetch(ctx: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    if (argc < 1) return qjs.JS_UNDEFINED;
    const url_c = qjs.JS_ToCString(ctx.?, argv[0]) orelse return qjs.JS_UNDEFINED;
    defer qjs.JS_FreeCString(ctx.?, url_c);
    const url = std.mem.span(url_c);

    const alloc = std.heap.smp_allocator;
    var method_buf: [16]u8 = undefined;
    var method_str: []const u8 = "GET";
    var body_opt: ?[]const u8 = null;
    var body_c_ptr: ?[*:0]const u8 = null;
    defer if (body_c_ptr) |b_c| qjs.JS_FreeCString(ctx.?, b_c);
    var is_async = false;

    var owned_headers = std.ArrayList(OwnedHeader).empty;
    defer {
        for (owned_headers.items) |h| {
            alloc.free(h.name);
            alloc.free(h.value);
        }
        owned_headers.deinit(alloc);
    }

    if (argc >= 2 and qjs.JS_IsObject(argv[1])) {
        const method_val = qjs.JS_GetPropertyStr(ctx.?, argv[1], "method");
        defer qjs.JS_FreeValue(ctx.?, method_val);
        if (!qjs.JS_IsUndefined(method_val)) {
            if (qjs.JS_ToCString(ctx.?, method_val)) |m_c| {
                defer qjs.JS_FreeCString(ctx.?, m_c);
                const m_span = std.mem.span(m_c);
                const copy_len = @min(m_span.len, method_buf.len);
                @memcpy(method_buf[0..copy_len], m_span[0..copy_len]);
                method_str = method_buf[0..copy_len];
            }
        }

        const body_val = qjs.JS_GetPropertyStr(ctx.?, argv[1], "body");
        defer qjs.JS_FreeValue(ctx.?, body_val);
        if (!qjs.JS_IsUndefined(body_val) and !qjs.JS_IsNull(body_val)) {
            body_c_ptr = qjs.JS_ToCString(ctx.?, body_val);
            if (body_c_ptr) |b_c| {
                body_opt = std.mem.span(b_c);
                if (std.mem.eql(u8, method_str, "GET")) {
                    method_str = "POST";
                }
            }
        }

        const flat_val = qjs.JS_GetPropertyStr(ctx.?, argv[1], "__headers_flat");
        defer qjs.JS_FreeValue(ctx.?, flat_val);
        if (qjs.JS_IsArray(ctx.?, flat_val) != 0) {
            const len_val = qjs.JS_GetPropertyStr(ctx.?, flat_val, "length");
            defer qjs.JS_FreeValue(ctx.?, len_val);
            var len: i32 = 0;
            _ = qjs.JS_ToInt32(ctx.?, &len, len_val);

            var idx: i32 = 0;
            while (idx + 1 < len) : (idx += 2) {
                const k_val = qjs.JS_GetPropertyUint32(ctx.?, flat_val, @intCast(idx));
                defer qjs.JS_FreeValue(ctx.?, k_val);
                const v_val = qjs.JS_GetPropertyUint32(ctx.?, flat_val, @intCast(idx + 1));
                defer qjs.JS_FreeValue(ctx.?, v_val);

                const k_c = qjs.JS_ToCString(ctx.?, k_val) orelse continue;
                defer qjs.JS_FreeCString(ctx.?, k_c);
                const v_c = qjs.JS_ToCString(ctx.?, v_val) orelse continue;
                defer qjs.JS_FreeCString(ctx.?, v_c);

                const k_span = std.mem.span(k_c);
                const v_span = std.mem.span(v_c);
                if (k_span.len == 0 or !isSafeHeaderSegment(k_span) or !isSafeHeaderSegment(v_span)) continue;

                const k_dup = alloc.dupe(u8, k_span) catch continue;
                const v_dup = alloc.dupe(u8, v_span) catch {
                    alloc.free(k_dup);
                    continue;
                };
                owned_headers.append(alloc, .{ .name = k_dup, .value = v_dup }) catch {
                    alloc.free(k_dup);
                    alloc.free(v_dup);
                };
            }
        } else {
            const hdrs_val = qjs.JS_GetPropertyStr(ctx.?, argv[1], "headers");
            defer qjs.JS_FreeValue(ctx.?, hdrs_val);
            if (qjs.JS_IsObject(hdrs_val)) {
                for ([_][*:0]const u8{ "Content-Type", "content-type" }) |hk| {
                    const ct_val = qjs.JS_GetPropertyStr(ctx.?, hdrs_val, hk);
                    defer qjs.JS_FreeValue(ctx.?, ct_val);
                    if (!qjs.JS_IsUndefined(ct_val) and !qjs.JS_IsNull(ct_val)) {
                        if (qjs.JS_ToCString(ctx.?, ct_val)) |ct_c| {
                            defer qjs.JS_FreeCString(ctx.?, ct_c);
                            const ct_span = std.mem.span(ct_c);
                            if (isSafeHeaderSegment(ct_span)) {
                                const k_dup = alloc.dupe(u8, "Content-Type") catch break;
                                const v_dup = alloc.dupe(u8, ct_span) catch {
                                    alloc.free(k_dup);
                                    break;
                                };
                                owned_headers.append(alloc, .{ .name = k_dup, .value = v_dup }) catch {
                                    alloc.free(k_dup);
                                    alloc.free(v_dup);
                                };
                            }
                            break;
                        }
                    }
                }
            }
        }

        const async_val = qjs.JS_GetPropertyStr(ctx.?, argv[1], "async");
        defer qjs.JS_FreeValue(ctx.?, async_val);
        if (!qjs.JS_IsUndefined(async_val)) {
            is_async = (qjs.JS_ToBool(ctx.?, async_val) != 0);
        }
    }

    if (dry_run_fetch.load(.acquire)) {
        return makeResponse(ctx.?, 200, true, "{\"ok\":true,\"dry_run\":true}", is_async);
    }

    if (is_async) {
        const url_copy = alloc.dupe(u8, url) catch return qjs.JS_UNDEFINED;
        const method_copy = alloc.dupe(u8, method_str) catch {
            alloc.free(url_copy);
            return qjs.JS_UNDEFINED;
        };
        const body_copy = if (body_opt) |b| (alloc.dupe(u8, b) catch null) else null;
        const headers_slice = owned_headers.toOwnedSlice(alloc) catch &.{};

        const worker_args = AsyncFetchArgs{
            .url = url_copy,
            .method = method_copy,
            .body = body_copy,
            .headers = headers_slice,
        };
        const thread = std.Thread.spawn(.{}, runAsyncFetchWorker, .{worker_args}) catch {
            alloc.free(url_copy);
            alloc.free(method_copy);
            if (body_copy) |b| alloc.free(b);
            freeOwnedHeaders(alloc, headers_slice);
            return qjs.JS_UNDEFINED;
        };
        thread.detach();

        return makeResponse(ctx.?, 200, true, "", true);
    }

    const result = doHttpFetch(alloc, url, method_str, body_opt, owned_headers.items);
    defer if (result.body.len > 0) alloc.free(result.body);

    return makeResponse(ctx.?, result.status, result.status >= 200 and result.status < 300, result.body, false);
}

fn makeExecResult(ctx: *qjs.JSContext, code: u8, ok: bool) qjs.JSValue {
    const global = qjs.JS_GetGlobalObject(ctx);
    defer qjs.JS_FreeValue(ctx, global);

    const make_fn = qjs.JS_GetPropertyStr(ctx, global, "__makeExecResult");
    defer qjs.JS_FreeValue(ctx, make_fn);

    if (qjs.JS_IsFunction(ctx, make_fn) == 0) {
        return qjs.JS_UNDEFINED;
    }

    var args = [_]qjs.JSValue{
        qjs.JS_NewInt32(ctx, @intCast(code)),
        qjs.JS_NewBool(ctx, if (ok) 1 else 0),
    };
    return qjs.JS_Call(ctx, make_fn, global, 2, &args);
}

pub fn jsExec(ctx: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    if (argc < 1) return qjs.JS_UNDEFINED;
    const cmd_c = qjs.JS_ToCString(ctx.?, argv[0]) orelse return qjs.JS_UNDEFINED;
    defer qjs.JS_FreeCString(ctx.?, cmd_c);
    const cmd = std.mem.span(cmd_c);

    var arg_list = std.ArrayList([]const u8).empty;
    defer {
        if (arg_list.items.len > 1) {
            for (arg_list.items[1..]) |s| std.heap.smp_allocator.free(s);
        }
        arg_list.deinit(std.heap.smp_allocator);
    }
    arg_list.append(std.heap.smp_allocator, cmd) catch return qjs.JS_UNDEFINED;

    if (argc >= 2 and qjs.JS_IsArray(ctx.?, argv[1]) != 0) {
        var idx: u32 = 0;
        while (true) : (idx += 1) {
            const item = qjs.JS_GetPropertyUint32(ctx.?, argv[1], idx);
            if (qjs.JS_IsUndefined(item)) break;
            defer qjs.JS_FreeValue(ctx.?, item);
            if (qjs.JS_ToCString(ctx.?, item)) |item_c| {
                defer qjs.JS_FreeCString(ctx.?, item_c);
                const str = std.heap.smp_allocator.dupe(u8, std.mem.span(item_c)) catch break;
                arg_list.append(std.heap.smp_allocator, str) catch break;
            }
        }
    }

    const io_instance = if (builtin.is_test) std.testing.io else main.io;
    var child = std.process.spawn(io_instance, .{
        .argv = arg_list.items,
    }) catch |err| {
        std.log.warn("[SCRIPT-EXEC] Failed to spawn {s}: {any}", .{ cmd, err });
        return makeExecResult(ctx.?, 127, false);
    };

    const term = child.wait(io_instance) catch |err| {
        std.log.warn("[SCRIPT-EXEC] Child wait error: {any}", .{err});
        return makeExecResult(ctx.?, 1, false);
    };

    const code: u8 = switch (term) {
        .exited => |c| c,
        else => 1,
    };

    return makeExecResult(ctx.?, code, code == 0);
}

pub fn jsLoad(ctx: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    if (argc < 1) return qjs.JS_UNDEFINED;
    const path_c = qjs.JS_ToCString(ctx.?, argv[0]) orelse return qjs.JS_UNDEFINED;
    defer qjs.JS_FreeCString(ctx.?, path_c);
    const path = std.mem.span(path_c);

    const alloc = std.heap.smp_allocator;
    const content = readFileAlloc(alloc, path, 512 * 1024) catch |err| {
        std.log.warn("[SCRIPT-LOAD] Failed to load '{s}': {any}", .{ path, err });
        return qjs.JS_UNDEFINED;
    };
    defer alloc.free(content);

    const global = qjs.JS_GetGlobalObject(ctx.?);
    defer qjs.JS_FreeValue(ctx.?, global);

    // Isolate caller's configure/test definitions while loading child script so any hooks
    // defined in the child file are captured into the chain at the load() site.
    const prev_cfg = qjs.JS_GetPropertyStr(ctx.?, global, "configure");
    const prev_test = qjs.JS_GetPropertyStr(ctx.?, global, "test");
    _ = qjs.JS_SetPropertyStr(ctx.?, global, "configure", qjs.JS_UNDEFINED);
    _ = qjs.JS_SetPropertyStr(ctx.?, global, "test", qjs.JS_UNDEFINED);

    const res = qjs.JS_Eval(ctx.?, content.ptr, content.len, path_c, qjs.JS_EVAL_TYPE_GLOBAL);

    if (!qjs.JS_IsException(res)) {
        const cap_fn = qjs.JS_GetPropertyStr(ctx.?, global, "__captureHooks");
        defer qjs.JS_FreeValue(ctx.?, cap_fn);
        if (qjs.JS_IsFunction(ctx.?, cap_fn) != 0) {
            const cap_res = qjs.JS_Call(ctx.?, cap_fn, global, 0, null);
            qjs.JS_FreeValue(ctx.?, cap_res);
        }
    }

    _ = qjs.JS_SetPropertyStr(ctx.?, global, "configure", prev_cfg);
    _ = qjs.JS_SetPropertyStr(ctx.?, global, "test", prev_test);
    return res;
}

// Windows directory listing APIs
const WIN32_FIND_DATAA = extern struct {
    dwFileAttributes: u32,
    ftCreationTime: [2]u32,
    ftLastAccessTime: [2]u32,
    ftLastWriteTime: [2]u32,
    nFileSizeHigh: u32,
    nFileSizeLow: u32,
    dwReserved0: u32,
    dwReserved1: u32,
    cFileName: [260]u8,
    cAlternateFileName: [14]u8,
};
extern "kernel32" fn GetFileAttributesA(lpFileName: [*:0]const u8) callconv(.winapi) u32;
extern "kernel32" fn FindFirstFileA(lpFileName: [*:0]const u8, lpFindFileData: *WIN32_FIND_DATAA) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn FindNextFileA(hFindFile: *anyopaque, lpFindFileData: *WIN32_FIND_DATAA) callconv(.winapi) c_int;
extern "kernel32" fn FindClose(hFindFile: *anyopaque) callconv(.winapi) c_int;

// POSIX directory listing APIs (Linux / macOS)
extern "c" fn opendir(name: [*c]const u8) ?*anyopaque;
extern "c" fn closedir(dirp: *anyopaque) c_int;
const Dirent = extern struct {
    d_ino: usize,
    d_off: isize,
    d_reclen: u16,
    d_type: u8,
    d_name: [256]u8,
};
extern "c" fn readdir(dirp: *anyopaque) ?*Dirent;

pub fn isDirectory(path: []const u8) bool {
    var buf: [1024:0]u8 = undefined;
    if (path.len >= buf.len) return false;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;

    if (builtin.os.tag == .windows) {
        const attrs = GetFileAttributesA(&buf);
        if (attrs == 0xFFFFFFFF) return false;
        return (attrs & 0x10) != 0; // FILE_ATTRIBUTE_DIRECTORY
    } else {
        const d = opendir(&buf) orelse return false;
        _ = closedir(d);
        return true;
    }
}

pub fn listConfigDirFiles(allocator: std.mem.Allocator, dir_path: []const u8) ![][:0]u8 {
    var filenames = std.ArrayList([]const u8).empty;
    defer {
        for (filenames.items) |name| allocator.free(name);
        filenames.deinit(allocator);
    }

    if (builtin.os.tag == .windows) {
        var pattern_buf: [1024:0]u8 = undefined;
        const separator = if (std.mem.endsWith(u8, dir_path, "/") or std.mem.endsWith(u8, dir_path, "\\")) "" else "\\";
        const pattern_slice = std.fmt.bufPrint(pattern_buf[0 .. pattern_buf.len - 1], "{s}{s}*", .{ dir_path, separator }) catch return error.NameTooLong;
        pattern_buf[pattern_slice.len] = 0;
        const pattern: [*:0]const u8 = pattern_buf[0..pattern_slice.len :0];

        var find_data: WIN32_FIND_DATAA = undefined;
        const handle = FindFirstFileA(pattern, &find_data);
        const invalid_handle = @as(?*anyopaque, @ptrFromInt(std.math.maxInt(usize)));
        if (handle == null or handle == invalid_handle) {
            return error.FileNotFound;
        }
        defer _ = FindClose(handle.?);

        while (true) {
            const name_len = std.mem.indexOfScalar(u8, &find_data.cFileName, 0) orelse find_data.cFileName.len;
            const name = find_data.cFileName[0..name_len];
            if (std.mem.endsWith(u8, name, ".js")) {
                const name_dupe = try allocator.dupe(u8, name);
                try filenames.append(allocator, name_dupe);
            }
            if (FindNextFileA(handle.?, &find_data) == 0) break;
        }
    } else {
        var buf: [1024:0]u8 = undefined;
        if (dir_path.len >= buf.len) return error.NameTooLong;
        @memcpy(buf[0..dir_path.len], dir_path);
        buf[dir_path.len] = 0;

        const dir = opendir(&buf) orelse return error.FileNotFound;
        defer _ = closedir(dir);

        while (readdir(dir)) |entry| {
            const name_len = std.mem.indexOfScalar(u8, &entry.d_name, 0) orelse entry.d_name.len;
            const name = entry.d_name[0..name_len];
            if (std.mem.endsWith(u8, name, ".js")) {
                const name_dupe = try allocator.dupe(u8, name);
                try filenames.append(allocator, name_dupe);
            }
        }
    }

    if (filenames.items.len == 0) {
        return error.NoConfigFilesFound;
    }

    // Alphanumeric sort
    std.mem.sort([]const u8, filenames.items, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lessThan);

    var paths = std.ArrayList([:0]u8).empty;
    errdefer {
        for (paths.items) |p| allocator.free(p);
        paths.deinit(allocator);
    }

    const sep = if (std.mem.endsWith(u8, dir_path, "/") or std.mem.endsWith(u8, dir_path, "\\")) "" else "/";
    for (filenames.items) |fname| {
        const total_len = dir_path.len + sep.len + fname.len;
        const full = try allocator.allocSentinel(u8, total_len, 0);
        errdefer allocator.free(full);
        _ = std.fmt.bufPrint(full, "{s}{s}{s}", .{ dir_path, sep, fname }) catch unreachable;
        try paths.append(allocator, full);
    }

    return try paths.toOwnedSlice(allocator);
}

pub fn jsFileExists(ctx: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    if (argc < 1) return qjs.JS_NewBool(ctx.?, 0);
    const path_c = qjs.JS_ToCString(ctx.?, argv[0]) orelse return qjs.JS_NewBool(ctx.?, 0);
    defer qjs.JS_FreeCString(ctx.?, path_c);
    const path = std.mem.span(path_c);
    const exists = launcher.fileExists(path);
    return qjs.JS_NewBool(ctx.?, if (exists) 1 else 0);
}

pub const LaunchResult = struct {
    executable: ?[]const u8 = null,
    user_data_dir: ?[]const u8 = null,
    flags: [][]const u8 = &.{},

    pub fn deinit(self: *LaunchResult, allocator: std.mem.Allocator) void {
        if (self.executable) |e| allocator.free(e);
        if (self.user_data_dir) |u| allocator.free(u);
        for (self.flags) |f| allocator.free(f);
        if (self.flags.len > 0) allocator.free(self.flags);
    }
};

pub const Mutex = sync.Mutex;

pub const ScriptEngine = struct {
    allocator: std.mem.Allocator,
    rt: *qjs.JSRuntime,
    ctx: *qjs.JSContext,
    is_custom: bool,
    mutex: Mutex = .{},

    fn lockJs(self: *ScriptEngine) void {
        self.mutex.lock();
        qjs.JS_UpdateStackTop(self.rt);
    }

    pub fn init(allocator: std.mem.Allocator, custom_path: []const u8) !ScriptEngine {
        const rt = qjs.JS_NewRuntime() orelse return error.JsRuntimeInitFailed;
        errdefer qjs.JS_FreeRuntime(rt);

        const ctx = qjs.JS_NewContext(rt) orelse return error.JsContextInitFailed;
        errdefer qjs.JS_FreeContext(ctx);

        var self = ScriptEngine{
            .allocator = allocator,
            .rt = rt,
            .ctx = ctx,
            .is_custom = false,
        };

        // Setup console.log and global helpers (env, sleep, fetch, exec, process.env)
        try self.setupGlobals();

        var loaded_custom = false;
        if (custom_path.len > 0) {
            if (isDirectory(custom_path)) {
                if (listConfigDirFiles(allocator, custom_path)) |files| {
                    defer {
                        for (files) |f| allocator.free(f);
                        allocator.free(files);
                    }
                    for (files) |file_path| {
                        const file_content = try readFileAlloc(allocator, file_path, 256 * 1024);
                        defer allocator.free(file_content);
                        try self.evalScriptNamed(file_content, file_path);
                        self.captureHooks();
                    }
                    self.is_custom = true;
                    loaded_custom = true;
                    std.log.info("[CONFIG] Loaded modular configuration directory ({d} files) from: {s}", .{ files.len, custom_path });
                } else |err| {
                    std.log.warn("[CONFIG] Failed to load config directory '{s}' ({any}); using embedded default configuration.", .{ custom_path, err });
                }
            } else if (readFileAlloc(allocator, custom_path, 256 * 1024)) |content| {
                defer allocator.free(content);
                try self.evalScriptNamed(content, custom_path);
                self.captureHooks();
                self.is_custom = true;
                loaded_custom = true;
                std.log.info("[CONFIG] Loaded custom configuration from: {s}", .{custom_path});
            } else |_| {
                std.log.info("[CONFIG] Custom configuration '{s}' not found; using embedded default configuration.", .{custom_path});
            }
        }

        if (!loaded_custom) {
            try self.evalScriptNamed(default_config_js, "<default_config.js>");
            self.captureHooks();
        }

        try self.checkDeprecatedHooks();
        self.finalizeHooks();

        return self;
    }

    fn captureHooks(self: *ScriptEngine) void {
        const global = qjs.JS_GetGlobalObject(self.ctx);
        defer qjs.JS_FreeValue(self.ctx, global);

        const cap_fn = qjs.JS_GetPropertyStr(self.ctx, global, "__captureHooks");
        defer qjs.JS_FreeValue(self.ctx, cap_fn);
        if (qjs.JS_IsFunction(self.ctx, cap_fn) != 0) {
            const res = qjs.JS_Call(self.ctx, cap_fn, global, 0, null);
            qjs.JS_FreeValue(self.ctx, res);
        }
    }

    fn finalizeHooks(self: *ScriptEngine) void {
        const global = qjs.JS_GetGlobalObject(self.ctx);
        defer qjs.JS_FreeValue(self.ctx, global);

        const fin_fn = qjs.JS_GetPropertyStr(self.ctx, global, "__finalizeHooks");
        defer qjs.JS_FreeValue(self.ctx, fin_fn);
        if (qjs.JS_IsFunction(self.ctx, fin_fn) != 0) {
            const res = qjs.JS_Call(self.ctx, fin_fn, global, 0, null);
            qjs.JS_FreeValue(self.ctx, res);
        }
    }

    fn checkDeprecatedHooks(self: *ScriptEngine) !void {
        const global = qjs.JS_GetGlobalObject(self.ctx);
        defer qjs.JS_FreeValue(self.ctx, global);

        const cb_val = qjs.JS_GetPropertyStr(self.ctx, global, "configure_browsers");
        defer qjs.JS_FreeValue(self.ctx, cb_val);
        if (qjs.JS_IsFunction(self.ctx, cb_val) != 0) {
            std.log.warn("[CONFIG ERROR] 'configure_browsers()' was replaced by 'configure(cfg)'. Please update your configuration.", .{});
            return error.DeprecatedHookConfigureBrowsers;
        }

        const ol_val = qjs.JS_GetPropertyStr(self.ctx, global, "on_launch");
        defer qjs.JS_FreeValue(self.ctx, ol_val);
        if (qjs.JS_IsFunction(self.ctx, ol_val) != 0) {
            std.log.warn("[CONFIG ERROR] 'on_launch()' was removed; rename it to 'init_browser(ctx)'.", .{});
            return error.DeprecatedHookOnLaunch;
        }
    }

    pub fn deinit(self: *ScriptEngine) void {
        qjs.JS_FreeContext(self.ctx);
        qjs.JS_FreeRuntime(self.rt);
    }

    fn setupGlobals(self: *ScriptEngine) !void {
        const global = qjs.JS_GetGlobalObject(self.ctx);
        defer qjs.JS_FreeValue(self.ctx, global);

        // 1. console
        const console_obj = qjs.JS_NewObject(self.ctx);
        const log_fn = qjs.JS_NewCFunction(self.ctx, jsConsoleLog, "log", 1);
        const warn_fn = qjs.JS_NewCFunction(self.ctx, jsConsoleWarn, "warn", 1);
        const err_fn = qjs.JS_NewCFunction(self.ctx, jsConsoleError, "error", 1);

        _ = qjs.JS_SetPropertyStr(self.ctx, console_obj, "log", log_fn);
        _ = qjs.JS_SetPropertyStr(self.ctx, console_obj, "warn", warn_fn);
        _ = qjs.JS_SetPropertyStr(self.ctx, console_obj, "error", err_fn);
        _ = qjs.JS_SetPropertyStr(self.ctx, global, "console", console_obj);

        // 2. env, sleep, fetch, exec, fileExists
        const env_fn = qjs.JS_NewCFunction(self.ctx, jsEnv, "env", 1);
        _ = qjs.JS_SetPropertyStr(self.ctx, global, "env", env_fn);

        const sleep_fn = qjs.JS_NewCFunction(self.ctx, jsSleep, "sleep", 1);
        _ = qjs.JS_SetPropertyStr(self.ctx, global, "sleep", sleep_fn);

        const fetch_fn = qjs.JS_NewCFunction(self.ctx, jsFetch, "__native_fetch", 2);
        _ = qjs.JS_SetPropertyStr(self.ctx, global, "__native_fetch", fetch_fn);

        const exec_fn = qjs.JS_NewCFunction(self.ctx, jsExec, "exec", 2);
        _ = qjs.JS_SetPropertyStr(self.ctx, global, "exec", exec_fn);

        const file_exists_fn = qjs.JS_NewCFunction(self.ctx, jsFileExists, "fileExists", 1);
        _ = qjs.JS_SetPropertyStr(self.ctx, global, "fileExists", file_exists_fn);

        const load_fn = qjs.JS_NewCFunction(self.ctx, jsLoad, "load", 1);
        _ = qjs.JS_SetPropertyStr(self.ctx, global, "load", load_fn);

        // fs object
        const fs_obj = qjs.JS_NewObject(self.ctx);
        const exists_sync_fn = qjs.JS_NewCFunction(self.ctx, jsFileExists, "existsSync", 1);
        _ = qjs.JS_SetPropertyStr(self.ctx, fs_obj, "existsSync", exists_sync_fn);
        _ = qjs.JS_SetPropertyStr(self.ctx, global, "fs", fs_obj);

        // 3. process object (platform & arch)
        const process_obj = qjs.JS_NewObject(self.ctx);
        const platform_str = if (builtin.os.tag == .windows) "win32" else if (builtin.os.tag == .macos) "darwin" else "linux";
        const arch_str = if (builtin.cpu.arch == .x86_64) "x64" else if (builtin.cpu.arch == .aarch64) "arm64" else "unknown";
        _ = qjs.JS_SetPropertyStr(self.ctx, process_obj, "platform", qjs.JS_NewStringLen(self.ctx, platform_str.ptr, platform_str.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, process_obj, "arch", qjs.JS_NewStringLen(self.ctx, arch_str.ptr, arch_str.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, global, "process", process_obj);

        // 4. Prelude (Response, fetch wrapper, process.env proxy, fs.existsSync, discovery, notifiers)
        const prelude =
            \\globalThis.__makeResponse = function(status, ok, body, is_async) {
            \\  return {
            \\    status: status,
            \\    ok: ok,
            \\    body: body,
            \\    async: is_async || false,
            \\    text: function() { return this.body; },
            \\    json: function() {
            \\      try { return JSON.parse(this.body); } catch(e) { return null; }
            \\    }
            \\  };
            \\};
            \\globalThis.__makeExecResult = function(code, ok) {
            \\  return {
            \\    exit_code: code,
            \\    ok: ok
            \\  };
            \\};
            \\globalThis.fetch = function(url, options) {
            \\  if (options && typeof options === 'object' && options.headers && typeof options.headers === 'object' && !Array.isArray(options.headers)) {
            \\    const flat = [];
            \\    const keys = Object.keys(options.headers);
            \\    for (let i = 0; i < keys.length; i++) {
            \\      const k = keys[i];
            \\      const v = options.headers[k];
            \\      if (v !== undefined && v !== null) {
            \\        flat.push(String(k), String(v));
            \\      }
            \\    }
            \\    const copy = {};
            \\    const optKeys = Object.keys(options);
            \\    for (let i = 0; i < optKeys.length; i++) {
            \\      copy[optKeys[i]] = options[optKeys[i]];
            \\    }
            \\    copy.__headers_flat = flat;
            \\    return __native_fetch(url, copy);
            \\  }
            \\  return __native_fetch(url, options);
            \\};
            \\globalThis.fs = {
            \\  existsSync: globalThis.fileExists
            \\};
            \\globalThis.process.env = new Proxy({}, {
            \\  get: function(_, prop) {
            \\    return typeof prop === 'string' ? globalThis.env(prop) : undefined;
            \\  }
            \\});
            \\globalThis.hasChallengeNotifier = function() {
            \\  return Boolean((env('GOTIFY_URL') && env('GOTIFY_TOKEN')) || (env('TELEGRAM_BOT_TOKEN') && env('TELEGRAM_CHAT_ID')));
            \\};
            \\globalThis.notifyChallenge = function(ctx) {
            \\  const bName = (ctx && ctx.browser && ctx.browser.name) ? ctx.browser.name : 'browser';
            \\  const kind = (ctx && ctx.challenge) ? ctx.challenge : 'generic';
            \\  const title = (ctx && ctx.tab && ctx.tab.title) ? ctx.tab.title : '';
            \\  const tabUrl = (ctx && ctx.tab && ctx.tab.url) ? ctx.tab.url : '';
            \\  const hostLabel = env('CDP_HOST_LABEL') || 'cdp-sup';
            \\  const uiUrl = env('CDP_UI_URL') || '';
            \\  const pubUrl = (env('CDP_PUBLIC_URL') || '').replace(/\/+$/, '');
            \\
            \\  console.log(`[SENTINEL ALERT] ${kind} detected on ${bName}: "${title}"`);
            \\  if ((ctx && ctx.dry_run) || globalThis.__CDP_DRY_RUN || !hasChallengeNotifier()) {
            \\    return;
            \\  }
            \\
            \\  const lines = [
            \\    `Host: ${hostLabel}`,
            \\    `Browser: ${bName} (${kind})`,
            \\    title ? `Title: ${title}` : '',
            \\    tabUrl ? `Page: ${tabUrl}` : '',
            \\    uiUrl ? `UI: ${uiUrl}` : '',
            \\    pubUrl ? `Blocked: ${pubUrl}/blocked` : '',
            \\    pubUrl ? `Resolve: ${pubUrl}/resolve?browser=${encodeURIComponent(bName)}` : '',
            \\    pubUrl ? `Rotate: ${pubUrl}/rotate?browser=${encodeURIComponent(bName)}&restart=true` : ''
            \\  ].filter(Boolean);
            \\  const bodyText = lines.join('\n');
            \\
            \\  const gUrl = env('GOTIFY_URL');
            \\  const gToken = env('GOTIFY_TOKEN');
            \\  if (gUrl && gToken) {
            \\    const sep = gUrl.indexOf('?') >= 0 ? '&' : '?';
            \\    const prio = Number(env('GOTIFY_PRIORITY') || '8');
            \\    fetch(`${gUrl}${sep}token=${gToken}`, {
            \\      method: 'POST',
            \\      headers: { 'Content-Type': 'application/json' },
            \\      body: JSON.stringify({
            \\        title: `[cdp-sup] ${hostLabel}: ${kind} challenge (${bName})`,
            \\        message: bodyText,
            \\        priority: prio,
            \\        extras: { 'client::display': { contentType: 'text/plain' } }
            \\      }),
            \\      async: true
            \\    });
            \\  }
            \\
            \\  const tgEnabled = env('TELEGRAM_ENABLED');
            \\  const tgToken = env('TELEGRAM_BOT_TOKEN');
            \\  const tgChat = env('TELEGRAM_CHAT_ID');
            \\  if (tgToken && tgChat && tgEnabled !== 'false') {
            \\    const payload = {
            \\      chat_id: tgChat,
            \\      text: `[cdp-sup] ${hostLabel} - ${kind} challenge\n${bodyText}`,
            \\      disable_web_page_preview: true
            \\    };
            \\    const tgThread = env('TELEGRAM_THREAD_ID');
            \\    if (tgThread) {
            \\      const tid = Number(tgThread);
            \\      if (!Number.isNaN(tid) && tid > 0) payload.message_thread_id = tid;
            \\    }
            \\    fetch(`https://api.telegram.org/bot${tgToken}/sendMessage`, {
            \\      method: 'POST',
            \\      headers: { 'Content-Type': 'application/json' },
            \\      body: JSON.stringify(payload),
            \\      async: true
            \\    });
            \\  }
            \\};
            \\globalThis.findBrowser = function(name) {
            \\  const platform = (typeof process !== 'undefined' && process.platform) || 'win32';
            \\  const target = (name || '').toLowerCase();
            \\  const envKey = `${target.toUpperCase()}_PATH`;
            \\  if (process.env && process.env[envKey]) {
            \\    const custom = process.env[envKey];
            \\    if (fs.existsSync(custom)) return custom;
            \\  }
            \\  const winProgFiles = (process.env && process.env.ProgramFiles) || 'C:\\Program Files';
            \\  const winProgFilesX86 = (process.env && process.env['ProgramFiles(x86)']) || 'C:\\Program Files (x86)';
            \\  const winLocalApp = (process.env && process.env.LOCALAPPDATA) || '';
            \\  const registry = {
            \\    chrome: {
            \\      win32: [winProgFiles + '\\Google\\Chrome\\Application\\chrome.exe', winProgFilesX86 + '\\Google\\Chrome\\Application\\chrome.exe', winLocalApp + '\\Google\\Chrome\\Application\\chrome.exe'],
            \\      darwin: ['/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'],
            \\      linux: ['/usr/bin/google-chrome', '/usr/bin/google-chrome-stable', '/usr/bin/chromium', '/usr/bin/chromium-browser']
            \\    },
            \\    edge: {
            \\      win32: [winProgFilesX86 + '\\Microsoft\\Edge\\Application\\msedge.exe', winProgFiles + '\\Microsoft\\Edge\\Application\\msedge.exe'],
            \\      darwin: ['/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge'],
            \\      linux: ['/usr/bin/microsoft-edge', '/usr/bin/microsoft-edge-stable']
            \\    },
            \\    brave: {
            \\      win32: [winProgFiles + '\\BraveSoftware\\Brave-Browser\\Application\\brave.exe', winLocalApp + '\\BraveSoftware\\Brave-Browser\\Application\\brave.exe'],
            \\      darwin: ['/Applications/Brave Browser.app/Contents/MacOS/Brave Browser'],
            \\      linux: ['/usr/bin/brave-browser', '/usr/bin/brave']
            \\    },
            \\    chromium: {
            \\      win32: [winLocalApp + '\\Chromium\\Application\\chrome.exe', winProgFiles + '\\Chromium\\Application\\chrome.exe'],
            \\      darwin: ['/Applications/Chromium.app/Contents/MacOS/Chromium'],
            \\      linux: ['/usr/bin/chromium', '/usr/bin/chromium-browser', '/snap/bin/chromium']
            \\    },
            \\    vivaldi: {
            \\      win32: [winLocalApp + '\\Vivaldi\\Application\\vivaldi.exe', winProgFiles + '\\Vivaldi\\Application\\vivaldi.exe'],
            \\      darwin: ['/Applications/Vivaldi.app/Contents/MacOS/Vivaldi'],
            \\      linux: ['/usr/bin/vivaldi', '/usr/bin/vivaldi-stable']
            \\    },
            \\    opera: {
            \\      win32: [winLocalApp + '\\Programs\\Opera\\launcher.exe', winLocalApp + '\\Programs\\Opera GX\\launcher.exe', winProgFiles + '\\Opera\\launcher.exe'],
            \\      darwin: ['/Applications/Opera.app/Contents/MacOS/Opera', '/Applications/Opera GX.app/Contents/MacOS/Opera'],
            \\      linux: ['/usr/bin/opera']
            \\    },
            \\    arc: {
            \\      win32: [winLocalApp + '\\Arc\\Arc.exe', winLocalApp + '\\Programs\\Arc\\Arc.exe'],
            \\      darwin: ['/Applications/Arc.app/Contents/MacOS/Arc'],
            \\      linux: []
            \\    },
            \\    thorium: {
            \\      win32: [winLocalApp + '\\Thorium\\Application\\thorium.exe', winProgFiles + '\\Thorium\\Application\\thorium.exe'],
            \\      darwin: ['/Applications/Thorium.app/Contents/MacOS/Thorium'],
            \\      linux: ['/usr/bin/thorium-browser', '/usr/bin/thorium']
            \\    }
            \\  };
            \\  const candidates = (registry[target] && registry[target][platform]) || [];
            \\  for (let i = 0; i < candidates.length; i++) {
            \\    if (fs.existsSync(candidates[i])) return candidates[i];
            \\  }
            \\  return null;
            \\};
            \\globalThis.discoverBrowsers = function() {
            \\  const supported = ['chrome', 'edge', 'brave', 'chromium', 'vivaldi', 'opera', 'arc', 'thorium'];
            \\  const discovered = [];
            \\  for (let i = 0; i < supported.length; i++) {
            \\    const name = supported[i];
            \\    const exe = findBrowser(name);
            \\    if (exe) {
            \\      discovered.push({
            \\        name: name,
            \\        target_port: 0,
            \\        executable: exe,
            \\        user_data_dir: `./data/${name}`,
            \\        flags: ['--disable-blink-features=AutomationControlled', '--no-first-run', '--no-default-browser-check'],
            \\        enabled: true
            \\      });
            \\    }
            \\  }
            \\  if (discovered.length === 0) {
            \\    discovered.push({
            \\      name: 'chrome',
            \\      target_port: 0,
            \\      executable: 'auto',
            \\      user_data_dir: './data/chrome',
            \\      flags: ['--no-first-run', '--no-default-browser-check'],
            \\      enabled: true
            \\    });
            \\  }
            \\  return discovered;
            \\};
            \\globalThis.__configure_chain = [];
            \\globalThis.__test_chain = [];
            \\globalThis.__captureHooks = function() {
            \\  if (typeof globalThis.configure === 'function') {
            \\    globalThis.__configure_chain.push(globalThis.configure);
            \\    globalThis.configure = undefined;
            \\  }
            \\  if (typeof globalThis.test === 'function') {
            \\    globalThis.__test_chain.push(globalThis.test);
            \\    globalThis.test = undefined;
            \\  }
            \\};
            \\globalThis.__enrichBrowsers = function(list) {
            \\  return list.map(function(b) {
            \\    const name = (b && b.name) ? String(b.name) : '';
            \\    const exe = (b && b.executable && b.executable !== 'auto') ? b.executable : (name ? findBrowser(name) : null);
            \\    return {
            \\      name: name,
            \\      target_port: (b && typeof b.target_port === 'number') ? b.target_port : 0,
            \\      executable: exe || 'auto',
            \\      user_data_dir: (b && b.user_data_dir) ? String(b.user_data_dir) : (name ? `./data/${name}` : ''),
            \\      flags: (b && Array.isArray(b.flags)) ? b.flags : ['--disable-blink-features=AutomationControlled', '--no-first-run', '--no-default-browser-check'],
            \\      enabled: (!b || b.enabled !== false)
            \\    };
            \\  });
            \\};
            \\globalThis.__defaultSupervisor = function() {
            \\  return {
            \\    bind_address: '0.0.0.0',
            \\    lan_ip: '0.0.0.0',
            \\    status_port: 9220,
            \\    base_port: 9222,
            \\    log_file: '',
            \\    watchdog: {
            \\      enabled: true,
            \\      interval_seconds: 5,
            \\      auto_restart: true,
            \\      max_consecutive_failures: 3,
            \\      cooldown_seconds: 60,
            \\      lazy: true,
            \\      idle_timeout_seconds: 300
            \\    },
            \\    reaper: {
            \\      enabled: true,
            \\      interval_seconds: 30,
            \\      keep_minimum_tabs: 1,
            \\      blank_tab_grace_seconds: 30,
            \\      orphan_tab_grace_seconds: 60
            \\    }
            \\  };
            \\};
            \\globalThis.__mergeConfig = function(base, patch) {
            \\  if (!patch || typeof patch !== 'object') return base;
            \\  const out = {
            \\    bind_address: base.bind_address,
            \\    lan_ip: base.lan_ip,
            \\    status_port: base.status_port,
            \\    base_port: base.base_port,
            \\    log_file: base.log_file,
            \\    watchdog: Object.assign({}, base.watchdog),
            \\    reaper: Object.assign({}, base.reaper),
            \\    browsers: base.browsers
            \\  };
            \\  if (typeof patch.bind_address === 'string' && patch.bind_address.length > 0) {
            \\    out.bind_address = patch.bind_address;
            \\    if (typeof patch.lan_ip !== 'string') {
            \\      out.lan_ip = patch.bind_address;
            \\    }
            \\  }
            \\  if (typeof patch.lan_ip === 'string' && patch.lan_ip.length > 0) {
            \\    out.lan_ip = patch.lan_ip;
            \\  }
            \\  if (typeof patch.status_port === 'number') out.status_port = patch.status_port;
            \\  if (typeof patch.base_port === 'number') out.base_port = patch.base_port;
            \\  if (typeof patch.log_file === 'string') out.log_file = patch.log_file;
            \\  if (patch.watchdog && typeof patch.watchdog === 'object') {
            \\    Object.assign(out.watchdog, patch.watchdog);
            \\  }
            \\  if (patch.reaper && typeof patch.reaper === 'object') {
            \\    Object.assign(out.reaper, patch.reaper);
            \\  }
            \\  if (Array.isArray(patch.browsers)) {
            \\    out.browsers = globalThis.__enrichBrowsers(patch.browsers);
            \\  }
            \\  return out;
            \\};
            \\globalThis.__runConfigure = function(defaults) {
            \\  let acc = globalThis.__mergeConfig(globalThis.__defaultSupervisor(), defaults || {});
            \\  if (globalThis.configure === globalThis.__composed_configure) {
            \\    for (let i = 0; i < globalThis.__configure_chain.length; i++) {
            \\      const res = globalThis.__configure_chain[i](acc);
            \\      if (res && typeof res === 'object') {
            \\        acc = globalThis.__mergeConfig(acc, res);
            \\      }
            \\    }
            \\  } else if (typeof globalThis.configure === 'function') {
            \\    const res = globalThis.configure(acc);
            \\    if (res && typeof res === 'object') {
            \\      acc = globalThis.__mergeConfig(acc, res);
            \\    }
            \\  }
            \\  if (!Array.isArray(acc.browsers)) {
            \\    acc.browsers = globalThis.discoverBrowsers();
            \\  }
            \\  return acc;
            \\};
            \\globalThis.__finalizeHooks = function() {
            \\  globalThis.__composed_configure = function(defaults) {
            \\    return globalThis.__runConfigure(defaults);
            \\  };
            \\  globalThis.configure = globalThis.__composed_configure;
            \\  if (globalThis.__test_chain.length > 0) {
            \\    globalThis.test = function(assert) {
            \\      for (let i = 0; i < globalThis.__test_chain.length; i++) {
            \\        globalThis.__test_chain[i](assert);
            \\      }
            \\    };
            \\  }
            \\};
        ;
        const p_val = qjs.JS_Eval(self.ctx, prelude.ptr, prelude.len, "<prelude>", qjs.JS_EVAL_TYPE_GLOBAL);
        defer qjs.JS_FreeValue(self.ctx, p_val);
        if (qjs.JS_IsException(p_val)) {
            const ex = qjs.JS_GetException(self.ctx);
            defer qjs.JS_FreeValue(self.ctx, ex);
            const str = qjs.JS_ToCString(self.ctx, ex);
            if (str) |s| {
                defer qjs.JS_FreeCString(self.ctx, s);
                std.log.warn("[PRELUDE ERROR] {s}", .{std.mem.span(s)});
            }
        }
    }

    pub fn evalRaw(self: *ScriptEngine, code: []const u8) bool {
        self.lockJs();
        defer self.mutex.unlock();

        const z_code = self.allocator.allocSentinel(u8, code.len, 0) catch return false;
        defer self.allocator.free(z_code);
        @memcpy(z_code, code);

        const val = qjs.JS_Eval(self.ctx, z_code.ptr, code.len, "<evalRaw>", qjs.JS_EVAL_TYPE_GLOBAL);
        defer qjs.JS_FreeValue(self.ctx, val);

        if (qjs.JS_IsException(val)) {
            logJsException(self.ctx, "Exception in evalRaw");
            return false;
        }

        return qjs.JS_ToBool(self.ctx, val) != 0;
    }

    fn evalScriptNamed(self: *ScriptEngine, code: []const u8, filename: []const u8) !void {
        const z_name = try self.allocator.allocSentinel(u8, filename.len, 0);
        defer self.allocator.free(z_name);
        @memcpy(z_name, filename);

        const val = qjs.JS_Eval(self.ctx, code.ptr, code.len, z_name.ptr, qjs.JS_EVAL_TYPE_GLOBAL);
        defer qjs.JS_FreeValue(self.ctx, val);

        if (qjs.JS_IsException(val)) {
            const ex = qjs.JS_GetException(self.ctx);
            defer qjs.JS_FreeValue(self.ctx, ex);
            const str = qjs.JS_ToCString(self.ctx, ex);
            if (str) |s| {
                defer qjs.JS_FreeCString(self.ctx, s);
                const line_val = qjs.JS_GetPropertyStr(self.ctx, ex, "lineNumber");
                defer qjs.JS_FreeValue(self.ctx, line_val);
                var line_num: i32 = 0;
                _ = qjs.JS_ToInt32(self.ctx, &line_num, line_val);
                std.log.warn("[CONFIG ERROR] {s}:{d}: Syntax or runtime error in configuration: {s}", .{ filename, line_num, std.mem.span(s) });
            }
            return error.ScriptEvalFailed;
        }
    }

    fn logJsException(ctx: *qjs.JSContext, prefix: []const u8) void {
        const ex = qjs.JS_GetException(ctx);
        defer qjs.JS_FreeValue(ctx, ex);
        const str_val = qjs.JS_ToString(ctx, ex);
        defer qjs.JS_FreeValue(ctx, str_val);
        const str = qjs.JS_ToCString(ctx, str_val);
        if (str) |s| {
            defer qjs.JS_FreeCString(ctx, s);
            const stack_val = qjs.JS_GetPropertyStr(ctx, ex, "stack");
            defer qjs.JS_FreeValue(ctx, stack_val);
            if (qjs.JS_IsString(stack_val)) {
                const stack_str = qjs.JS_ToCString(ctx, stack_val);
                if (stack_str) |stk| {
                    defer qjs.JS_FreeCString(ctx, stk);
                    std.log.warn("[SCRIPT ERROR] {s}: {s}\n{s}", .{ prefix, std.mem.span(s), std.mem.span(stk) });
                    return;
                }
            }
            std.log.warn("[SCRIPT ERROR] {s}: {s}", .{ prefix, std.mem.span(s) });
        } else {
            std.log.warn("[SCRIPT ERROR] {s}", .{prefix});
        }
    }

    pub fn evalRoute(self: *ScriptEngine, r_ctx: RouteContext) RouteDecision {
        self.lockJs();
        defer self.mutex.unlock();

        const global = qjs.JS_GetGlobalObject(self.ctx);
        defer qjs.JS_FreeValue(self.ctx, global);

        const fn_val = qjs.JS_GetPropertyStr(self.ctx, global, "route");
        defer qjs.JS_FreeValue(self.ctx, fn_val);

        if (qjs.JS_IsFunction(self.ctx, fn_val) == 0) {
            return .{ .strategy = "least_tabs" };
        }

        // Build JS RouteContext
        const ctx_obj = qjs.JS_NewObject(self.ctx);

        const status_str = if (r_ctx.status == .new) "new" else "failover";
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "status", qjs.JS_NewStringLen(self.ctx, status_str.ptr, status_str.len));

        if (r_ctx.failed_browser_name) |failed_name| {
            const failed_obj = qjs.JS_NewObject(self.ctx);
            _ = qjs.JS_SetPropertyStr(self.ctx, failed_obj, "name", qjs.JS_NewStringLen(self.ctx, failed_name.ptr, failed_name.len));
            _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "failed_browser", failed_obj);
        } else {
            _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "failed_browser", qjs.JS_NULL);
        }

        if (r_ctx.fail_reason) |reason| {
            const reason_str = @tagName(reason);
            _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "fail_reason", qjs.JS_NewStringLen(self.ctx, reason_str.ptr, reason_str.len));
        } else {
            _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "fail_reason", qjs.JS_NULL);
        }

        // Request object
        const req_obj = qjs.JS_NewObject(self.ctx);
        if (r_ctx.request.domain) |d| {
            _ = qjs.JS_SetPropertyStr(self.ctx, req_obj, "domain", qjs.JS_NewStringLen(self.ctx, d.ptr, d.len));
        } else {
            _ = qjs.JS_SetPropertyStr(self.ctx, req_obj, "domain", qjs.JS_NULL);
        }
        _ = qjs.JS_SetPropertyStr(self.ctx, req_obj, "client_ip", qjs.JS_NewStringLen(self.ctx, r_ctx.request.client_ip.ptr, r_ctx.request.client_ip.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, req_obj, "path", qjs.JS_NewStringLen(self.ctx, r_ctx.request.path.ptr, r_ctx.request.path.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "request", req_obj);

        // Browsers array
        const browsers_arr = qjs.JS_NewArray(self.ctx);
        for (r_ctx.browsers, 0..) |b, i| {
            const b_obj = qjs.JS_NewObject(self.ctx);
            _ = qjs.JS_SetPropertyStr(self.ctx, b_obj, "name", qjs.JS_NewStringLen(self.ctx, b.name.ptr, b.name.len));
            _ = qjs.JS_SetPropertyStr(self.ctx, b_obj, "target_port", qjs.JS_NewInt32(self.ctx, b.target_port));
            _ = qjs.JS_SetPropertyStr(self.ctx, b_obj, "is_healthy", qjs.JS_NewBool(self.ctx, if (b.is_healthy) 1 else 0));
            _ = qjs.JS_SetPropertyStr(self.ctx, b_obj, "tab_count", qjs.JS_NewInt32(self.ctx, @intCast(b.tab_count)));
            _ = qjs.JS_SetPropertyStr(self.ctx, b_obj, "last_active_time", qjs.JS_NewInt64(self.ctx, b.last_active_time));
            _ = qjs.JS_SetPropertyStr(self.ctx, b_obj, "request_count", qjs.JS_NewInt64(self.ctx, @intCast(b.request_count)));
            _ = qjs.JS_SetPropertyStr(self.ctx, b_obj, "error_count", qjs.JS_NewInt64(self.ctx, @intCast(b.error_count)));
            _ = qjs.JS_SetPropertyUint32(self.ctx, browsers_arr, @intCast(i), b_obj);
        }
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "browsers", browsers_arr);

        // Strategy dictionary
        const strat_obj = qjs.JS_NewObject(self.ctx);
        _ = qjs.JS_SetPropertyStr(self.ctx, strat_obj, "least_tabs", qjs.JS_NewString(self.ctx, "least_tabs"));
        _ = qjs.JS_SetPropertyStr(self.ctx, strat_obj, "round_robin", qjs.JS_NewString(self.ctx, "round_robin"));
        _ = qjs.JS_SetPropertyStr(self.ctx, strat_obj, "first_healthy", qjs.JS_NewString(self.ctx, "first_healthy"));
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "strategy", strat_obj);

        // Call route(ctx)
        var args = [_]qjs.JSValue{ctx_obj};
        const result = qjs.JS_Call(self.ctx, fn_val, global, 1, &args);
        defer qjs.JS_FreeValue(self.ctx, result);
        defer qjs.JS_FreeValue(self.ctx, ctx_obj);

        if (qjs.JS_IsException(result)) {
            logJsException(self.ctx, "Exception in route(ctx)");
            return .{ .strategy = "least_tabs" };
        }

        // Parse result: either browser object with target_port, or string strategy
        if (qjs.JS_IsObject(result)) {
            const port_val = qjs.JS_GetPropertyStr(self.ctx, result, "target_port");
            defer qjs.JS_FreeValue(self.ctx, port_val);
            var port: i32 = 0;
            if (qjs.JS_ToInt32(self.ctx, &port, port_val) == 0 and port > 0) {
                return .{ .target_port = @intCast(port) };
            }
        } else if (qjs.JS_IsString(result)) {
            const c_str = qjs.JS_ToCString(self.ctx, result);
            if (c_str) |c| {
                defer qjs.JS_FreeCString(self.ctx, c);
                const strat = std.mem.span(c);
                if (std.mem.eql(u8, strat, "round_robin")) {
                    return .{ .strategy = "round_robin" };
                } else if (std.mem.eql(u8, strat, "first_healthy")) {
                    return .{ .strategy = "first_healthy" };
                }
            }
        }

        return .{ .strategy = "least_tabs" };
    }

    pub fn evalChallenge(self: *ScriptEngine, browser_name: []const u8, title: []const u8, url: []const u8, challenge: []const u8) ChallengeAction {
        return self.evalChallengeWithBrowsers(browser_name, 0, "", title, url, challenge, &.{});
    }

    pub fn evalChallengeDetailed(
        self: *ScriptEngine,
        browser_name: []const u8,
        target_port: u16,
        tab_id: []const u8,
        title: []const u8,
        url: []const u8,
        challenge: []const u8,
    ) ChallengeAction {
        return self.evalChallengeWithBrowsers(browser_name, target_port, tab_id, title, url, challenge, &.{});
    }

    pub fn evalChallengeWithBrowsers(
        self: *ScriptEngine,
        browser_name: []const u8,
        target_port: u16,
        tab_id: []const u8,
        title: []const u8,
        url: []const u8,
        challenge: []const u8,
        browsers: []const BrowserMetric,
    ) ChallengeAction {
        self.lockJs();
        defer self.mutex.unlock();

        const global = qjs.JS_GetGlobalObject(self.ctx);
        defer qjs.JS_FreeValue(self.ctx, global);

        const fn_val = qjs.JS_GetPropertyStr(self.ctx, global, "on_challenge");
        defer qjs.JS_FreeValue(self.ctx, fn_val);

        if (qjs.JS_IsFunction(self.ctx, fn_val) == 0) {
            return .failover;
        }

        const ctx_obj = qjs.JS_NewObject(self.ctx);

        const b_obj = qjs.JS_NewObject(self.ctx);
        _ = qjs.JS_SetPropertyStr(self.ctx, b_obj, "name", qjs.JS_NewStringLen(self.ctx, browser_name.ptr, browser_name.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, b_obj, "target_port", qjs.JS_NewInt32(self.ctx, @intCast(target_port)));
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "browser", b_obj);

        const tab_obj = qjs.JS_NewObject(self.ctx);
        _ = qjs.JS_SetPropertyStr(self.ctx, tab_obj, "id", qjs.JS_NewStringLen(self.ctx, tab_id.ptr, tab_id.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, tab_obj, "title", qjs.JS_NewStringLen(self.ctx, title.ptr, title.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, tab_obj, "url", qjs.JS_NewStringLen(self.ctx, url.ptr, url.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "tab", tab_obj);

        const browsers_arr = qjs.JS_NewArray(self.ctx);
        for (browsers, 0..) |bm, i| {
            const bm_obj = qjs.JS_NewObject(self.ctx);
            _ = qjs.JS_SetPropertyStr(self.ctx, bm_obj, "name", qjs.JS_NewStringLen(self.ctx, bm.name.ptr, bm.name.len));
            _ = qjs.JS_SetPropertyStr(self.ctx, bm_obj, "target_port", qjs.JS_NewInt32(self.ctx, bm.target_port));
            _ = qjs.JS_SetPropertyStr(self.ctx, bm_obj, "is_healthy", qjs.JS_NewBool(self.ctx, if (bm.is_healthy) 1 else 0));
            _ = qjs.JS_SetPropertyStr(self.ctx, bm_obj, "tab_count", qjs.JS_NewInt32(self.ctx, @intCast(bm.tab_count)));
            _ = qjs.JS_SetPropertyStr(self.ctx, bm_obj, "last_active_time", qjs.JS_NewInt64(self.ctx, bm.last_active_time));
            _ = qjs.JS_SetPropertyStr(self.ctx, bm_obj, "request_count", qjs.JS_NewInt64(self.ctx, @intCast(bm.request_count)));
            _ = qjs.JS_SetPropertyStr(self.ctx, bm_obj, "error_count", qjs.JS_NewInt64(self.ctx, @intCast(bm.error_count)));
            _ = qjs.JS_SetPropertyUint32(self.ctx, browsers_arr, @intCast(i), bm_obj);
        }
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "browsers", browsers_arr);

        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "challenge", qjs.JS_NewStringLen(self.ctx, challenge.ptr, challenge.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "dry_run", qjs.JS_NewBool(self.ctx, if (dry_run_fetch.load(.acquire)) 1 else 0));

        var args = [_]qjs.JSValue{ctx_obj};
        const result = qjs.JS_Call(self.ctx, fn_val, global, 1, &args);
        defer qjs.JS_FreeValue(self.ctx, result);
        defer qjs.JS_FreeValue(self.ctx, ctx_obj);

        if (qjs.JS_IsException(result)) {
            logJsException(self.ctx, "Exception in on_challenge(ctx)");
            return .failover;
        }

        if (qjs.JS_IsString(result)) {
            const c_str = qjs.JS_ToCString(self.ctx, result);
            if (c_str) |c| {
                defer qjs.JS_FreeCString(self.ctx, c);
                const s = std.mem.span(c);
                if (std.mem.eql(u8, s, "ignore")) return .ignore;
                if (std.mem.eql(u8, s, "notify_only")) return .notify_only;
                if (std.mem.eql(u8, s, "await_human")) return .{ .await_human = 900 };
                if (std.mem.eql(u8, s, "failover")) return .failover;
            }
        } else if (qjs.JS_IsObject(result)) {
            const act_val = qjs.JS_GetPropertyStr(self.ctx, result, "action");
            defer qjs.JS_FreeValue(self.ctx, act_val);

            var hold_sec: u32 = 900;
            const hold_val = qjs.JS_GetPropertyStr(self.ctx, result, "hold_seconds");
            defer qjs.JS_FreeValue(self.ctx, hold_val);
            if (!qjs.JS_IsUndefined(hold_val) and !qjs.JS_IsNull(hold_val)) {
                var h_int: i32 = 0;
                if (qjs.JS_ToInt32(self.ctx, &h_int, hold_val) == 0 and h_int > 0) {
                    hold_sec = @intCast(h_int);
                }
            }

            if (qjs.JS_IsString(act_val)) {
                if (qjs.JS_ToCString(self.ctx, act_val)) |ac| {
                    defer qjs.JS_FreeCString(self.ctx, ac);
                    const s = std.mem.span(ac);
                    if (std.mem.eql(u8, s, "await_human")) return .{ .await_human = hold_sec };
                    if (std.mem.eql(u8, s, "notify_only")) return .notify_only;
                    if (std.mem.eql(u8, s, "ignore")) return .ignore;
                    if (std.mem.eql(u8, s, "failover")) return .failover;
                    if (std.mem.eql(u8, s, "cooldown")) {
                        const cd_val = qjs.JS_GetPropertyStr(self.ctx, result, "cooldown");
                        defer qjs.JS_FreeValue(self.ctx, cd_val);
                        var cd_int: i32 = 60;
                        _ = qjs.JS_ToInt32(self.ctx, &cd_int, cd_val);
                        return .{ .cooldown = if (cd_int > 0) @intCast(cd_int) else 60 };
                    }
                }
            }

            const cd_val = qjs.JS_GetPropertyStr(self.ctx, result, "cooldown");
            defer qjs.JS_FreeValue(self.ctx, cd_val);
            if (!qjs.JS_IsUndefined(cd_val) and !qjs.JS_IsNull(cd_val)) {
                var cd_int: i32 = 0;
                if (qjs.JS_ToInt32(self.ctx, &cd_int, cd_val) == 0 and cd_int > 0) {
                    return .{ .cooldown = @intCast(cd_int) };
                }
            }
        }

        return .failover;
    }

    pub fn evalChallengeResolved(self: *ScriptEngine, browser_name: []const u8, target_port: u16, prev_title: []const u8) void {
        if (dry_run_fetch.load(.acquire)) return;
        self.lockJs();
        defer self.mutex.unlock();

        const global = qjs.JS_GetGlobalObject(self.ctx);
        defer qjs.JS_FreeValue(self.ctx, global);

        const fn_val = qjs.JS_GetPropertyStr(self.ctx, global, "on_challenge_resolved");
        defer qjs.JS_FreeValue(self.ctx, fn_val);
        if (qjs.JS_IsFunction(self.ctx, fn_val) == 0) return;

        const ctx_obj = qjs.JS_NewObject(self.ctx);
        const b_obj = qjs.JS_NewObject(self.ctx);
        _ = qjs.JS_SetPropertyStr(self.ctx, b_obj, "name", qjs.JS_NewStringLen(self.ctx, browser_name.ptr, browser_name.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, b_obj, "target_port", qjs.JS_NewInt32(self.ctx, @intCast(target_port)));
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "browser", b_obj);
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "previous_title", qjs.JS_NewStringLen(self.ctx, prev_title.ptr, prev_title.len));

        var args = [_]qjs.JSValue{ctx_obj};
        const result = qjs.JS_Call(self.ctx, fn_val, global, 1, &args);
        defer qjs.JS_FreeValue(self.ctx, result);
        defer qjs.JS_FreeValue(self.ctx, ctx_obj);

        if (qjs.JS_IsException(result)) {
            logJsException(self.ctx, "Exception in on_challenge_resolved(ctx)");
        }
    }

    pub fn evalShouldReapDetailed(self: *ScriptEngine, r_ctx: ReapContext) bool {
        self.lockJs();
        defer self.mutex.unlock();

        const default_decision = r_ctx.can_reap and (r_ctx.tab.is_blank or r_ctx.tab.is_orphan);

        const global = qjs.JS_GetGlobalObject(self.ctx);
        defer qjs.JS_FreeValue(self.ctx, global);

        const fn_val = qjs.JS_GetPropertyStr(self.ctx, global, "should_reap");
        defer qjs.JS_FreeValue(self.ctx, fn_val);

        if (qjs.JS_IsFunction(self.ctx, fn_val) == 0) {
            return default_decision;
        }

        const ctx_obj = qjs.JS_NewObject(self.ctx);
        const tab_obj = qjs.JS_NewObject(self.ctx);
        _ = qjs.JS_SetPropertyStr(self.ctx, tab_obj, "id", qjs.JS_NewStringLen(self.ctx, r_ctx.tab.id.ptr, r_ctx.tab.id.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, tab_obj, "url", qjs.JS_NewStringLen(self.ctx, r_ctx.tab.url.ptr, r_ctx.tab.url.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, tab_obj, "title", qjs.JS_NewStringLen(self.ctx, r_ctx.tab.title.ptr, r_ctx.tab.title.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, tab_obj, "is_blank", qjs.JS_NewBool(self.ctx, if (r_ctx.tab.is_blank) 1 else 0));
        _ = qjs.JS_SetPropertyStr(self.ctx, tab_obj, "is_orphan", qjs.JS_NewBool(self.ctx, if (r_ctx.tab.is_orphan) 1 else 0));
        _ = qjs.JS_SetPropertyStr(self.ctx, tab_obj, "age_seconds", qjs.JS_NewInt64(self.ctx, r_ctx.tab.age_seconds));
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "tab", tab_obj);

        const browser_obj = qjs.JS_NewObject(self.ctx);
        _ = qjs.JS_SetPropertyStr(self.ctx, browser_obj, "name", qjs.JS_NewStringLen(self.ctx, r_ctx.browser_name.ptr, r_ctx.browser_name.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, browser_obj, "tab_count", qjs.JS_NewInt32(self.ctx, @intCast(r_ctx.tab_count)));
        _ = qjs.JS_SetPropertyStr(self.ctx, browser_obj, "active_ws_count", qjs.JS_NewInt32(self.ctx, @intCast(r_ctx.active_ws_count)));
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "browser", browser_obj);

        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "can_reap", qjs.JS_NewBool(self.ctx, if (r_ctx.can_reap) 1 else 0));

        var args = [_]qjs.JSValue{ctx_obj};
        const result = qjs.JS_Call(self.ctx, fn_val, global, 1, &args);
        defer qjs.JS_FreeValue(self.ctx, result);
        defer qjs.JS_FreeValue(self.ctx, ctx_obj);

        if (qjs.JS_IsException(result)) {
            logJsException(self.ctx, "Exception in should_reap(ctx)");
            return default_decision;
        }

        return qjs.JS_ToBool(self.ctx, result) != 0;
    }

    pub fn evalShouldReap(self: *ScriptEngine, is_blank: bool, can_reap: bool) bool {
        return self.evalShouldReapDetailed(.{
            .tab = .{
                .id = "",
                .url = if (is_blank) "about:blank" else "",
                .title = "",
                .is_blank = is_blank,
                .is_orphan = false,
                .age_seconds = 0,
            },
            .can_reap = can_reap,
        });
    }

    fn parseFlagsArray(
        ctx: *qjs.JSContext,
        allocator: std.mem.Allocator,
        arr: qjs.JSValue,
        flags_list: *std.ArrayList([]const u8),
    ) !void {
        const len_val = qjs.JS_GetPropertyStr(ctx, arr, "length");
        defer qjs.JS_FreeValue(ctx, len_val);
        var len: i32 = 0;
        _ = qjs.JS_ToInt32(ctx, &len, len_val);

        var i: i32 = 0;
        while (i < len) : (i += 1) {
            const item = qjs.JS_GetPropertyUint32(ctx, arr, @intCast(i));
            defer qjs.JS_FreeValue(ctx, item);
            const str = qjs.JS_ToCString(ctx, item);
            if (str) |s| {
                defer qjs.JS_FreeCString(ctx, s);
                try flags_list.append(allocator, try allocator.dupe(u8, std.mem.span(s)));
            }
        }
    }

    pub const DiscoveredBrowser = struct {
        name: []const u8,
        target_port: u16 = 0,
        executable: []const u8 = "auto",
        user_data_dir: []const u8 = "",
        flags: [][]const u8 = &.{},
        enabled: bool = true,

        pub fn deinit(self: *DiscoveredBrowser, allocator: std.mem.Allocator) void {
            allocator.free(self.name);
            allocator.free(self.executable);
            allocator.free(self.user_data_dir);
            for (self.flags) |f| allocator.free(f);
            if (self.flags.len > 0) allocator.free(self.flags);
        }
    };

    pub const ConfigureResult = struct {
        bind_address: ?[]const u8 = null,
        lan_ip: ?[]const u8 = null,
        status_port: u16 = 9220,
        base_port: u16 = 9222,
        log_file: ?[]const u8 = null,
        watchdog: config.WatchdogConfig = .{},
        reaper: config.ReaperConfig = .{},
        browsers: []DiscoveredBrowser = &.{},

        pub fn deinit(self: *ConfigureResult, allocator: std.mem.Allocator) void {
            if (self.bind_address) |s| allocator.free(s);
            if (self.lan_ip) |s| allocator.free(s);
            if (self.log_file) |s| allocator.free(s);
            for (self.browsers) |*b| b.deinit(allocator);
            if (self.browsers.len > 0) allocator.free(self.browsers);
        }
    };

    fn readOptionalPort(ctx: *qjs.JSContext, obj: qjs.JSValue, prop: [*:0]const u8, fallback: u16) u16 {
        const v = qjs.JS_GetPropertyStr(ctx, obj, prop);
        defer qjs.JS_FreeValue(ctx, v);
        if (qjs.JS_IsUndefined(v) or qjs.JS_IsNull(v)) return fallback;
        var p: i32 = 0;
        if (qjs.JS_ToInt32(ctx, &p, v) == 0 and p > 0 and p <= 65535) {
            return @intCast(p);
        }
        return 0;
    }

    fn readOptionalU32(ctx: *qjs.JSContext, obj: qjs.JSValue, prop: [*:0]const u8, fallback: u32) u32 {
        const v = qjs.JS_GetPropertyStr(ctx, obj, prop);
        defer qjs.JS_FreeValue(ctx, v);
        if (qjs.JS_IsUndefined(v) or qjs.JS_IsNull(v)) return fallback;
        var n: i32 = 0;
        if (qjs.JS_ToInt32(ctx, &n, v) == 0 and n >= 0) {
            return @intCast(n);
        }
        return 0;
    }

    fn readOptionalBool(ctx: *qjs.JSContext, obj: qjs.JSValue, prop: [*:0]const u8, fallback: bool) bool {
        const v = qjs.JS_GetPropertyStr(ctx, obj, prop);
        defer qjs.JS_FreeValue(ctx, v);
        if (qjs.JS_IsUndefined(v) or qjs.JS_IsNull(v)) return fallback;
        return qjs.JS_ToBool(ctx, v) != 0;
    }

    fn readOptionalStringAlloc(ctx: *qjs.JSContext, allocator: std.mem.Allocator, obj: qjs.JSValue, prop: [*:0]const u8) !?[]const u8 {
        const v = qjs.JS_GetPropertyStr(ctx, obj, prop);
        defer qjs.JS_FreeValue(ctx, v);
        if (!qjs.JS_IsString(v)) return null;
        if (qjs.JS_ToCString(ctx, v)) |s| {
            defer qjs.JS_FreeCString(ctx, s);
            return try allocator.dupe(u8, std.mem.span(s));
        }
        return null;
    }

    pub fn evalConfigure(
        self: *ScriptEngine,
        allocator: std.mem.Allocator,
        defaults: config.Config,
    ) !ConfigureResult {
        self.lockJs();
        defer self.mutex.unlock();

        var res = ConfigureResult{
            .status_port = defaults.status_port,
            .base_port = defaults.base_port,
            .watchdog = defaults.watchdog,
            .reaper = defaults.reaper,
        };
        errdefer res.deinit(allocator);

        const global = qjs.JS_GetGlobalObject(self.ctx);
        defer qjs.JS_FreeValue(self.ctx, global);

        const run_fn = qjs.JS_GetPropertyStr(self.ctx, global, "__runConfigure");
        defer qjs.JS_FreeValue(self.ctx, run_fn);
        if (qjs.JS_IsFunction(self.ctx, run_fn) == 0) {
            return res;
        }

        const def_obj = qjs.JS_NewObject(self.ctx);
        _ = qjs.JS_SetPropertyStr(self.ctx, def_obj, "bind_address", qjs.JS_NewStringLen(self.ctx, defaults.bind_address.ptr, defaults.bind_address.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, def_obj, "lan_ip", qjs.JS_NewStringLen(self.ctx, defaults.lan_ip.ptr, defaults.lan_ip.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, def_obj, "status_port", qjs.JS_NewInt32(self.ctx, defaults.status_port));
        _ = qjs.JS_SetPropertyStr(self.ctx, def_obj, "base_port", qjs.JS_NewInt32(self.ctx, defaults.base_port));
        _ = qjs.JS_SetPropertyStr(self.ctx, def_obj, "log_file", qjs.JS_NewStringLen(self.ctx, defaults.log_file.ptr, defaults.log_file.len));

        const wd_obj = qjs.JS_NewObject(self.ctx);
        _ = qjs.JS_SetPropertyStr(self.ctx, wd_obj, "enabled", qjs.JS_NewBool(self.ctx, if (defaults.watchdog.enabled) 1 else 0));
        _ = qjs.JS_SetPropertyStr(self.ctx, wd_obj, "interval_seconds", qjs.JS_NewInt32(self.ctx, @intCast(defaults.watchdog.interval_seconds)));
        _ = qjs.JS_SetPropertyStr(self.ctx, wd_obj, "auto_restart", qjs.JS_NewBool(self.ctx, if (defaults.watchdog.auto_restart) 1 else 0));
        _ = qjs.JS_SetPropertyStr(self.ctx, wd_obj, "max_consecutive_failures", qjs.JS_NewInt32(self.ctx, @intCast(defaults.watchdog.max_consecutive_failures)));
        _ = qjs.JS_SetPropertyStr(self.ctx, wd_obj, "cooldown_seconds", qjs.JS_NewInt32(self.ctx, @intCast(defaults.watchdog.cooldown_seconds)));
        _ = qjs.JS_SetPropertyStr(self.ctx, wd_obj, "lazy", qjs.JS_NewBool(self.ctx, if (defaults.watchdog.lazy) 1 else 0));
        _ = qjs.JS_SetPropertyStr(self.ctx, wd_obj, "idle_timeout_seconds", qjs.JS_NewInt32(self.ctx, @intCast(defaults.watchdog.idle_timeout_seconds)));
        _ = qjs.JS_SetPropertyStr(self.ctx, def_obj, "watchdog", wd_obj);

        const rp_obj = qjs.JS_NewObject(self.ctx);
        _ = qjs.JS_SetPropertyStr(self.ctx, rp_obj, "enabled", qjs.JS_NewBool(self.ctx, if (defaults.reaper.enabled) 1 else 0));
        _ = qjs.JS_SetPropertyStr(self.ctx, rp_obj, "interval_seconds", qjs.JS_NewInt32(self.ctx, @intCast(defaults.reaper.interval_seconds)));
        _ = qjs.JS_SetPropertyStr(self.ctx, rp_obj, "keep_minimum_tabs", qjs.JS_NewInt32(self.ctx, @intCast(defaults.reaper.keep_minimum_tabs)));
        _ = qjs.JS_SetPropertyStr(self.ctx, rp_obj, "blank_tab_grace_seconds", qjs.JS_NewInt32(self.ctx, @intCast(defaults.reaper.blank_tab_grace_seconds)));
        _ = qjs.JS_SetPropertyStr(self.ctx, rp_obj, "orphan_tab_grace_seconds", qjs.JS_NewInt32(self.ctx, @intCast(defaults.reaper.orphan_tab_grace_seconds)));
        _ = qjs.JS_SetPropertyStr(self.ctx, def_obj, "reaper", rp_obj);

        var args = [_]qjs.JSValue{def_obj};
        const result = qjs.JS_Call(self.ctx, run_fn, global, 1, &args);
        defer qjs.JS_FreeValue(self.ctx, result);
        defer qjs.JS_FreeValue(self.ctx, def_obj);

        if (qjs.JS_IsException(result)) {
            logJsException(self.ctx, "Exception in configure(cfg)");
            return error.ConfigureHookFailed;
        }

        if (!qjs.JS_IsObject(result)) {
            return res;
        }

        res.bind_address = try readOptionalStringAlloc(self.ctx, allocator, result, "bind_address");
        res.lan_ip = try readOptionalStringAlloc(self.ctx, allocator, result, "lan_ip");
        res.log_file = try readOptionalStringAlloc(self.ctx, allocator, result, "log_file");
        res.status_port = readOptionalPort(self.ctx, result, "status_port", defaults.status_port);
        res.base_port = readOptionalPort(self.ctx, result, "base_port", defaults.base_port);

        const wd_res = qjs.JS_GetPropertyStr(self.ctx, result, "watchdog");
        defer qjs.JS_FreeValue(self.ctx, wd_res);
        if (qjs.JS_IsObject(wd_res)) {
            res.watchdog.enabled = readOptionalBool(self.ctx, wd_res, "enabled", defaults.watchdog.enabled);
            res.watchdog.interval_seconds = readOptionalU32(self.ctx, wd_res, "interval_seconds", defaults.watchdog.interval_seconds);
            res.watchdog.auto_restart = readOptionalBool(self.ctx, wd_res, "auto_restart", defaults.watchdog.auto_restart);
            res.watchdog.max_consecutive_failures = readOptionalU32(self.ctx, wd_res, "max_consecutive_failures", defaults.watchdog.max_consecutive_failures);
            res.watchdog.cooldown_seconds = readOptionalU32(self.ctx, wd_res, "cooldown_seconds", defaults.watchdog.cooldown_seconds);
            res.watchdog.lazy = readOptionalBool(self.ctx, wd_res, "lazy", defaults.watchdog.lazy);
            res.watchdog.idle_timeout_seconds = readOptionalU32(self.ctx, wd_res, "idle_timeout_seconds", defaults.watchdog.idle_timeout_seconds);
        }

        const rp_res = qjs.JS_GetPropertyStr(self.ctx, result, "reaper");
        defer qjs.JS_FreeValue(self.ctx, rp_res);
        if (qjs.JS_IsObject(rp_res)) {
            res.reaper.enabled = readOptionalBool(self.ctx, rp_res, "enabled", defaults.reaper.enabled);
            res.reaper.interval_seconds = readOptionalU32(self.ctx, rp_res, "interval_seconds", defaults.reaper.interval_seconds);
            res.reaper.keep_minimum_tabs = @intCast(readOptionalU32(self.ctx, rp_res, "keep_minimum_tabs", @intCast(defaults.reaper.keep_minimum_tabs)));
            res.reaper.blank_tab_grace_seconds = readOptionalU32(self.ctx, rp_res, "blank_tab_grace_seconds", defaults.reaper.blank_tab_grace_seconds);
            res.reaper.orphan_tab_grace_seconds = readOptionalU32(self.ctx, rp_res, "orphan_tab_grace_seconds", defaults.reaper.orphan_tab_grace_seconds);
        }

        var out = std.ArrayList(DiscoveredBrowser).empty;
        errdefer {
            for (out.items) |*b| b.deinit(allocator);
            out.deinit(allocator);
        }

        const browsers_val = qjs.JS_GetPropertyStr(self.ctx, result, "browsers");
        defer qjs.JS_FreeValue(self.ctx, browsers_val);
        if (qjs.JS_IsArray(self.ctx, browsers_val) != 0) {
            const len_val = qjs.JS_GetPropertyStr(self.ctx, browsers_val, "length");
            defer qjs.JS_FreeValue(self.ctx, len_val);
            var len: i32 = 0;
            _ = qjs.JS_ToInt32(self.ctx, &len, len_val);

            var i: i32 = 0;
            while (i < len) : (i += 1) {
                const item = qjs.JS_GetPropertyUint32(self.ctx, browsers_val, @intCast(i));
                defer qjs.JS_FreeValue(self.ctx, item);
                if (!qjs.JS_IsObject(item)) continue;

                var b_name: []const u8 = "";
                var b_exe: []const u8 = "";
                var b_dir: []const u8 = "";
                var b_port: u16 = 0;
                var b_enabled: bool = true;

                const name_val = qjs.JS_GetPropertyStr(self.ctx, item, "name");
                defer qjs.JS_FreeValue(self.ctx, name_val);
                if (!qjs.JS_IsUndefined(name_val) and !qjs.JS_IsNull(name_val)) {
                    if (qjs.JS_ToCString(self.ctx, name_val)) |s| {
                        defer qjs.JS_FreeCString(self.ctx, s);
                        b_name = try allocator.dupe(u8, std.mem.span(s));
                    } else {
                        b_name = try allocator.dupe(u8, "");
                    }
                } else {
                    b_name = try allocator.dupe(u8, "");
                }
                errdefer allocator.free(b_name);

                const exe_val = qjs.JS_GetPropertyStr(self.ctx, item, "executable");
                defer qjs.JS_FreeValue(self.ctx, exe_val);
                if (!qjs.JS_IsUndefined(exe_val) and !qjs.JS_IsNull(exe_val)) {
                    if (qjs.JS_ToCString(self.ctx, exe_val)) |s| {
                        defer qjs.JS_FreeCString(self.ctx, s);
                        b_exe = try allocator.dupe(u8, std.mem.span(s));
                    } else {
                        b_exe = try allocator.dupe(u8, "auto");
                    }
                } else {
                    b_exe = try allocator.dupe(u8, "auto");
                }
                errdefer allocator.free(b_exe);

                const dir_val = qjs.JS_GetPropertyStr(self.ctx, item, "user_data_dir");
                defer qjs.JS_FreeValue(self.ctx, dir_val);
                if (!qjs.JS_IsUndefined(dir_val) and !qjs.JS_IsNull(dir_val)) {
                    if (qjs.JS_ToCString(self.ctx, dir_val)) |s| {
                        defer qjs.JS_FreeCString(self.ctx, s);
                        b_dir = try allocator.dupe(u8, std.mem.span(s));
                    } else {
                        b_dir = try allocator.dupe(u8, "");
                    }
                } else {
                    b_dir = try allocator.dupe(u8, "");
                }
                errdefer allocator.free(b_dir);

                const port_val = qjs.JS_GetPropertyStr(self.ctx, item, "target_port");
                defer qjs.JS_FreeValue(self.ctx, port_val);
                var p_int: i32 = 0;
                _ = qjs.JS_ToInt32(self.ctx, &p_int, port_val);
                if (p_int > 0 and p_int <= 65535) {
                    b_port = @intCast(p_int);
                }

                const en_val = qjs.JS_GetPropertyStr(self.ctx, item, "enabled");
                defer qjs.JS_FreeValue(self.ctx, en_val);
                if (!qjs.JS_IsUndefined(en_val)) {
                    b_enabled = (qjs.JS_ToBool(self.ctx, en_val) != 0);
                }

                var flags_list = std.ArrayList([]const u8).empty;
                errdefer {
                    for (flags_list.items) |fl| allocator.free(fl);
                    flags_list.deinit(allocator);
                }
                const flags_val = qjs.JS_GetPropertyStr(self.ctx, item, "flags");
                defer qjs.JS_FreeValue(self.ctx, flags_val);
                if (qjs.JS_IsArray(self.ctx, flags_val) != 0) {
                    try parseFlagsArray(self.ctx, allocator, flags_val, &flags_list);
                }

                try out.append(allocator, .{
                    .name = b_name,
                    .target_port = b_port,
                    .executable = b_exe,
                    .user_data_dir = b_dir,
                    .flags = try flags_list.toOwnedSlice(allocator),
                    .enabled = b_enabled,
                });
            }
        }

        res.browsers = try out.toOwnedSlice(allocator);
        return res;
    }

    pub fn evalLaunch(
        self: *ScriptEngine,
        allocator: std.mem.Allocator,
        browser_name: []const u8,
        target_port: u16,
        data_dir: []const u8,
        is_restart: bool,
    ) !LaunchResult {
        self.lockJs();
        defer self.mutex.unlock();

        var res = LaunchResult{};
        errdefer res.deinit(allocator);

        var flags_list = std.ArrayList([]const u8).empty;
        errdefer {
            for (flags_list.items) |f| allocator.free(f);
            flags_list.deinit(allocator);
        }

        const global = qjs.JS_GetGlobalObject(self.ctx);
        defer qjs.JS_FreeValue(self.ctx, global);

        const fn_val = qjs.JS_GetPropertyStr(self.ctx, global, "init_browser");
        defer qjs.JS_FreeValue(self.ctx, fn_val);

        if (qjs.JS_IsFunction(self.ctx, fn_val) == 0) {
            return res;
        }

        const ctx_obj = qjs.JS_NewObject(self.ctx);
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "browser", qjs.JS_NewStringLen(self.ctx, browser_name.ptr, browser_name.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "browser_name", qjs.JS_NewStringLen(self.ctx, browser_name.ptr, browser_name.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "target_port", qjs.JS_NewInt32(self.ctx, target_port));
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "user_data_dir", qjs.JS_NewStringLen(self.ctx, data_dir.ptr, data_dir.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "is_restart", qjs.JS_NewBool(self.ctx, if (is_restart) 1 else 0));

        var args = [_]qjs.JSValue{ctx_obj};
        const result = qjs.JS_Call(self.ctx, fn_val, global, 1, &args);
        defer qjs.JS_FreeValue(self.ctx, result);
        defer qjs.JS_FreeValue(self.ctx, ctx_obj);

        if (qjs.JS_IsException(result)) {
            logJsException(self.ctx, "Exception in init_browser(ctx)");
            return res;
        }

        if (qjs.JS_IsArray(self.ctx, result) != 0) {
            try parseFlagsArray(self.ctx, allocator, result, &flags_list);
        } else if (qjs.JS_IsObject(result)) {
            const exe_val = qjs.JS_GetPropertyStr(self.ctx, result, "executable");
            defer qjs.JS_FreeValue(self.ctx, exe_val);
            if (!qjs.JS_IsUndefined(exe_val) and !qjs.JS_IsNull(exe_val)) {
                if (qjs.JS_ToCString(self.ctx, exe_val)) |exe_c| {
                    defer qjs.JS_FreeCString(self.ctx, exe_c);
                    res.executable = try allocator.dupe(u8, std.mem.span(exe_c));
                }
            }

            const dir_val = qjs.JS_GetPropertyStr(self.ctx, result, "user_data_dir");
            defer qjs.JS_FreeValue(self.ctx, dir_val);
            if (!qjs.JS_IsUndefined(dir_val) and !qjs.JS_IsNull(dir_val)) {
                if (qjs.JS_ToCString(self.ctx, dir_val)) |dir_c| {
                    defer qjs.JS_FreeCString(self.ctx, dir_c);
                    res.user_data_dir = try allocator.dupe(u8, std.mem.span(dir_c));
                }
            }

            const flags_val = qjs.JS_GetPropertyStr(self.ctx, result, "flags");
            defer qjs.JS_FreeValue(self.ctx, flags_val);
            if (qjs.JS_IsArray(self.ctx, flags_val) != 0) {
                try parseFlagsArray(self.ctx, allocator, flags_val, &flags_list);
            } else {
                const args_val = qjs.JS_GetPropertyStr(self.ctx, result, "args");
                defer qjs.JS_FreeValue(self.ctx, args_val);
                if (qjs.JS_IsArray(self.ctx, args_val) != 0) {
                    try parseFlagsArray(self.ctx, allocator, args_val, &flags_list);
                }
            }
        }

        res.flags = try flags_list.toOwnedSlice(allocator);
        return res;
    }

    pub const TestReport = struct {
        passed: usize = 0,
        failed: usize = 0,
        custom_assertions: usize = 0,
    };

    pub fn runRuleSelfTest(self: *ScriptEngine, allocator: std.mem.Allocator) !TestReport {
        dry_run_fetch.store(true, .release);
        defer dry_run_fetch.store(false, .release);

        self.lockJs();
        defer self.mutex.unlock();

        {
            const global = qjs.JS_GetGlobalObject(self.ctx);
            defer qjs.JS_FreeValue(self.ctx, global);
            _ = qjs.JS_SetPropertyStr(self.ctx, global, "__CDP_DRY_RUN", qjs.JS_NewBool(self.ctx, 1));
        }
        defer {
            const global = qjs.JS_GetGlobalObject(self.ctx);
            defer qjs.JS_FreeValue(self.ctx, global);
            _ = qjs.JS_SetPropertyStr(self.ctx, global, "__CDP_DRY_RUN", qjs.JS_NewBool(self.ctx, 0));
        }

        var report = TestReport{};

        std.debug.print("\n=====================================================\n", .{});
        std.debug.print("   cdp-sup :: Rule Validation & Dry Run Runner       \n", .{});
        std.debug.print("=====================================================\n", .{});
        std.debug.print("Testing: {s} (QuickJS Engine)\n\n", .{if (self.is_custom) "custom configuration file" else "embedded default configuration"});

        // 1. Hook presence checks
        {
            const global = qjs.JS_GetGlobalObject(self.ctx);
            defer qjs.JS_FreeValue(self.ctx, global);

            const hooks = [_][]const u8{ "configure", "route", "on_challenge", "should_reap", "init_browser" };
            for (hooks) |h| {
                var h_buf: [32:0]u8 = undefined;
                @memcpy(h_buf[0..h.len], h);
                h_buf[h.len] = 0;
                const fn_val = qjs.JS_GetPropertyStr(self.ctx, global, &h_buf);
                defer qjs.JS_FreeValue(self.ctx, fn_val);

                if (qjs.JS_IsFunction(self.ctx, fn_val) != 0) {
                    std.debug.print("  ✔ [Hook Defined]       {s}()\n", .{h});
                    report.passed += 1;
                } else {
                    std.debug.print("  ⚠ [Hook Missing]       {s}() is not defined\n", .{h});
                }
            }
        }

        // 2. Synthetic route() domain tests
        const mock_browsers = [_]BrowserMetric{
            .{ .name = "browser_a", .target_port = 10001, .is_healthy = true, .tab_count = 1 },
            .{ .name = "browser_b", .target_port = 10002, .is_healthy = true, .tab_count = 0 },
        };

        // Note: Unlock mutex temporarily during eval helpers because eval helpers acquire the mutex
        self.mutex.unlock();
        const initial_decision = self.evalRoute(.{
            .status = .new,
            .request = .{ .domain = null, .client_ip = "127.0.0.1", .path = "/" },
            .browsers = &mock_browsers,
        });
        const fail_decision = self.evalRoute(.{
            .status = .failover,
            .failed_browser_name = "browser_a",
            .fail_reason = .challenge,
            .request = .{ .domain = null, .client_ip = "127.0.0.1", .path = "/" },
            .browsers = &mock_browsers,
        });
        const ch_action = self.evalChallenge("browser_a", "Security Check", "", "cloudflare");
        const reap_blank = self.evalShouldReap(true, true);
        const reap_last = self.evalShouldReap(true, false);
        const default_cfg = try config.getDefaultConfig(allocator);
        var conf_res = try self.evalConfigure(allocator, default_cfg);
        var launch_res = try self.evalLaunch(allocator, "browser_a", 10001, "./data/browser_a", false);
        self.lockJs();

        defer conf_res.deinit(allocator);
        defer launch_res.deinit(allocator);

        const cfg_valid = conf_res.status_port > 0 and
            conf_res.base_port > 0 and
            conf_res.watchdog.interval_seconds > 0 and
            conf_res.reaper.interval_seconds > 0 and
            conf_res.browsers.len >= 1;
        if (cfg_valid) {
            std.debug.print("  ✔ [configure]          valid supervisor config & {d} browser(s)\n", .{conf_res.browsers.len});
            report.passed += 1;
        } else {
            std.debug.print("  ✖ [configure]          invalid supervisor config or empty browser list\n", .{});
            report.failed += 1;
        }

        if (initial_decision.strategy != null or initial_decision.target_port != null) {
            std.debug.print("  ✔ [route: initial]     session routed successfully\n", .{});
            report.passed += 1;
        } else {
            std.debug.print("  ✖ [route: initial]     routing failed to produce strategy or target port\n", .{});
            report.failed += 1;
        }

        if (fail_decision.target_port != 10001) {
            std.debug.print("  ✔ [route: failover]    failover safely bypassed failed browser\n", .{});
            report.passed += 1;
        } else {
            std.debug.print("  ✖ [route: failover]    failover re-selected failed browser!\n", .{});
            report.failed += 1;
        }

        switch (ch_action) {
            .failover, .await_human, .cooldown, .notify_only => {
                std.debug.print("  ✔ [on_challenge]       Cloudflare block handled -> returns '{s}'\n", .{@tagName(ch_action)});
                report.passed += 1;
            },
            .ignore => {
                std.debug.print("  ✖ [on_challenge]       unexpected challenge action: ignore\n", .{});
                report.failed += 1;
            },
        }

        if (reap_blank and !reap_last) {
            std.debug.print("  ✔ [should_reap]        reaps blank tab, protects last tab\n", .{});
            report.passed += 1;
        } else {
            std.debug.print("  ✖ [should_reap]        guard check failed (reap_blank={}, reap_last={})\n", .{ reap_blank, reap_last });
            report.failed += 1;
        }

        if (launch_res.flags.len >= 1 or launch_res.executable != null) {
            std.debug.print("  ✔ [init_browser]       returns valid config (flags: {d}, exe: {s})\n", .{ launch_res.flags.len, if (launch_res.executable) |e| e else "auto" });
            report.passed += 1;
        } else {
            std.debug.print("  ✖ [init_browser]       expected launch flags or executable\n", .{});
            report.failed += 1;
        }

        // 7. Optional user test() hook execution
        {
            const global = qjs.JS_GetGlobalObject(self.ctx);
            defer qjs.JS_FreeValue(self.ctx, global);

            const test_fn = qjs.JS_GetPropertyStr(self.ctx, global, "test");
            defer qjs.JS_FreeValue(self.ctx, test_fn);

            if (qjs.JS_IsFunction(self.ctx, test_fn) != 0) {
                const harness_code =
                    \\(function() {
                    \\  var passed = 0;
                    \\  var assert = {
                    \\    ok: function(c, m) { if (!c) throw new Error(m || 'assert.ok failed'); passed++; },
                    \\    equal: function(a, b, m) { if (a !== b) throw new Error((m || 'assert.equal failed') + ': expected ' + b + ', got ' + a); passed++; },
                    \\    notEqual: function(a, b, m) { if (a === b) throw new Error((m || 'assert.notEqual failed') + ': expected not ' + b); passed++; }
                    \\  };
                    \\  globalThis.__CDP_DRY_RUN = true;
                    \\  try { test(assert); } finally { globalThis.__CDP_DRY_RUN = false; }
                    \\  return passed;
                    \\})()
                ;
                const result = qjs.JS_Eval(self.ctx, harness_code.ptr, harness_code.len, "<test-harness>", qjs.JS_EVAL_TYPE_GLOBAL);
                defer qjs.JS_FreeValue(self.ctx, result);

                if (qjs.JS_IsException(result)) {
                    const ex = qjs.JS_GetException(self.ctx);
                    defer qjs.JS_FreeValue(self.ctx, ex);
                    const c_str = qjs.JS_ToCString(self.ctx, ex);
                    if (c_str) |s| {
                        defer qjs.JS_FreeCString(self.ctx, s);
                        std.debug.print("  ✖ [custom test()]     {s}\n", .{std.mem.span(s)});
                    }
                    report.failed += 1;
                } else {
                    var user_count: i32 = 0;
                    _ = qjs.JS_ToInt32(self.ctx, &user_count, result);
                    std.debug.print("  ✔ [custom test()]     {d} user assertions PASSED\n", .{user_count});
                    report.custom_assertions = @intCast(@max(0, user_count));
                    report.passed += 1;
                }
            }
        }

        std.debug.print("\nSummary: {d} passed, {d} failed ({d} custom user assertions)\n\n", .{ report.passed, report.failed, report.custom_assertions });
        return report;
    }
};

    pub fn dumpDefaultConfig(dest_path: []const u8) !void {
        try writeFile(dest_path, default_config_js);
    }

extern "c" fn fseek(stream: ?*anyopaque, offset: c_long, whence: c_int) c_int;
extern "c" fn ftell(stream: ?*anyopaque) c_long;
const SEEK_SET: c_int = 0;
const SEEK_END: c_int = 2;

pub fn readFileAlloc(allocator: std.mem.Allocator, path: []const u8, max_size: usize) ![:0]u8 {
    var buf: [4096:0]u8 = undefined;
    if (path.len >= buf.len) return error.NameTooLong;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;

    const f = std.c.fopen(&buf, "rb") orelse return error.FileNotFound;
    defer _ = std.c.fclose(f);

    _ = fseek(f, 0, SEEK_END);
    const size: usize = @intCast(ftell(f));
    _ = fseek(f, 0, SEEK_SET);

    if (size > max_size) return error.StreamTooLong;
    const memory = try allocator.allocSentinel(u8, size, 0);
    errdefer allocator.free(memory);

    const read_bytes = std.c.fread(memory.ptr, 1, size, f);
    if (read_bytes != size) return error.UnexpectedEndOfStream;

    return memory;
}

pub fn writeFile(path: []const u8, content: []const u8) !void {
    var buf: [4096:0]u8 = undefined;
    if (path.len >= buf.len) return error.NameTooLong;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;

    const f = std.c.fopen(&buf, "wb") orelse return error.AccessDenied;
    defer _ = std.c.fclose(f);

    const written = std.c.fwrite(content.ptr, 1, content.len, f);
    if (written != content.len) return error.DiskFull;
}
