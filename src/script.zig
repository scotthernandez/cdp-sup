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
// Alias for backward compatibility if referenced elsewhere
pub const default_rules_js = default_config_js;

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

pub fn jsConsoleLog(ctx: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    _ = this_val;
    var i: usize = 0;
    while (i < @as(usize, @intCast(argc))) : (i += 1) {
        const str = qjs.JS_ToCString(ctx.?, argv[i]);
        if (str) |s| {
            defer qjs.JS_FreeCString(ctx.?, s);
            std.debug.print("{s} ", .{std.mem.span(s)});
        }
    }
    std.debug.print("\n", .{});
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

const AsyncFetchArgs = struct {
    url: []const u8,
    method: []const u8,
    body: ?[]const u8,
    content_type: ?[]const u8,
};

fn runAsyncFetchWorker(args: AsyncFetchArgs) void {
    const alloc = std.heap.smp_allocator;
    defer alloc.free(args.url);
    defer alloc.free(args.method);
    defer if (args.body) |b| alloc.free(b);
    defer if (args.content_type) |ct| alloc.free(ct);

    const res = doHttpFetch(alloc, args.url, args.method, args.body, args.content_type);
    if (res.body.len > 0) alloc.free(res.body);
}

fn doHttpFetch(allocator: std.mem.Allocator, url: []const u8, method_str: []const u8, body: ?[]const u8, content_type_opt: ?[]const u8) struct { status: u16, body: []const u8 } {
    const io_instance = if (builtin.is_test) std.testing.io else main.io;
    var client = std.http.Client{
        .allocator = allocator,
        .io = io_instance,
    };
    defer client.deinit();

    var method = std.http.Method.GET;
    if (std.mem.eql(u8, method_str, "POST")) {
        method = .POST;
    } else if (std.mem.eql(u8, method_str, "PUT")) {
        method = .PUT;
    } else if (std.mem.eql(u8, method_str, "DELETE")) {
        method = .DELETE;
    } else if (std.mem.eql(u8, method_str, "HEAD")) {
        method = .HEAD;
    }

    var writer_buf: [64 * 1024]u8 = undefined;
    var writer = std.Io.Writer.fixed(&writer_buf);

    const effective_ct: ?[]const u8 = if (content_type_opt) |ct|
        ct
    else if (body != null)
        "application/json"
    else
        null;

    const res = client.fetch(.{
        .location = .{ .url = url },
        .method = method,
        .payload = body,
        .headers = .{
            .content_type = if (effective_ct) |ct| .{ .override = ct } else .default,
        },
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

    var method_buf: [16]u8 = undefined;
    var method_str: []const u8 = "GET";
    var body_opt: ?[]const u8 = null;
    var body_c_ptr: ?[*:0]const u8 = null;
    defer if (body_c_ptr) |b_c| qjs.JS_FreeCString(ctx.?, b_c);
    var ct_buf: [128]u8 = undefined;
    var ct_opt: ?[]const u8 = null;
    var is_async = false;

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
                        const copy_len = @min(ct_span.len, ct_buf.len);
                        @memcpy(ct_buf[0..copy_len], ct_span[0..copy_len]);
                        ct_opt = ct_buf[0..copy_len];
                        break;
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

    const alloc = std.heap.smp_allocator;
    if (is_async) {
        const url_copy = alloc.dupe(u8, url) catch return qjs.JS_UNDEFINED;
        const method_copy = alloc.dupe(u8, method_str) catch {
            alloc.free(url_copy);
            return qjs.JS_UNDEFINED;
        };
        const body_copy = if (body_opt) |b| (alloc.dupe(u8, b) catch null) else null;
        const ct_copy = if (ct_opt) |ct| (alloc.dupe(u8, ct) catch null) else null;

        const worker_args = AsyncFetchArgs{
            .url = url_copy,
            .method = method_copy,
            .body = body_copy,
            .content_type = ct_copy,
        };
        const thread = std.Thread.spawn(.{}, runAsyncFetchWorker, .{worker_args}) catch {
            alloc.free(url_copy);
            alloc.free(method_copy);
            if (body_copy) |b| alloc.free(b);
            if (ct_copy) |ct| alloc.free(ct);
            return qjs.JS_UNDEFINED;
        };
        thread.detach();

        return makeResponse(ctx.?, 200, true, "", true);
    }

    const result = doHttpFetch(alloc, url, method_str, body_opt, ct_opt);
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

    const res = qjs.JS_Eval(ctx.?, content.ptr, content.len, path_c, qjs.JS_EVAL_TYPE_GLOBAL);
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

pub fn loadConfigDirAlloc(allocator: std.mem.Allocator, dir_path: []const u8) ![:0]u8 {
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

    var concatenated = std.ArrayList(u8).empty;
    errdefer concatenated.deinit(allocator);

    for (filenames.items) |fname| {
        var sub_path_buf: [1024]u8 = undefined;
        const sub_path = try std.fmt.bufPrint(&sub_path_buf, "{s}/{s}", .{ dir_path, fname });

        const file_content = try readFileAlloc(allocator, sub_path, 256 * 1024);
        defer allocator.free(file_content);

        try concatenated.appendSlice(allocator, "\n// --- File: ");
        try concatenated.appendSlice(allocator, fname);
        try concatenated.appendSlice(allocator, " ---\n");
        try concatenated.appendSlice(allocator, file_content);
        try concatenated.appendSlice(allocator, "\n");
    }

    return try concatenated.toOwnedSliceSentinel(allocator, 0);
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

        // Check if custom config file or directory exists
        var code_to_run: []const u8 = default_config_js;
        var allocated_code: ?[:0]u8 = null;
        defer {
            if (allocated_code) |c| allocator.free(c);
        }

        if (custom_path.len > 0) {
            if (isDirectory(custom_path)) {
                if (loadConfigDirAlloc(allocator, custom_path)) |dir_content| {
                    code_to_run = dir_content;
                    allocated_code = dir_content;
                    self.is_custom = true;
                    std.debug.print("[CONFIG] Loaded modular configuration directory from: {s}\n", .{custom_path});
                } else |err| {
                    std.debug.print("[CONFIG] Failed to load config directory '{s}' ({any}); using embedded default configuration.\n", .{ custom_path, err });
                }
            } else if (readFileAlloc(allocator, custom_path, 256 * 1024)) |content| {
                code_to_run = content;
                allocated_code = content;
                self.is_custom = true;
                std.debug.print("[CONFIG] Loaded custom configuration from: {s}\n", .{custom_path});
            } else |_| {
                std.debug.print("[CONFIG] Custom configuration '{s}' not found; using embedded default configuration.\n", .{custom_path});
            }
        }

        try self.evalScript(code_to_run);

        return self;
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
        const warn_fn = qjs.JS_NewCFunction(self.ctx, jsConsoleLog, "warn", 1);
        const err_fn = qjs.JS_NewCFunction(self.ctx, jsConsoleLog, "error", 1);

        _ = qjs.JS_SetPropertyStr(self.ctx, console_obj, "log", log_fn);
        _ = qjs.JS_SetPropertyStr(self.ctx, console_obj, "warn", warn_fn);
        _ = qjs.JS_SetPropertyStr(self.ctx, console_obj, "error", err_fn);
        _ = qjs.JS_SetPropertyStr(self.ctx, global, "console", console_obj);

        // 2. env, sleep, fetch, exec, fileExists
        const env_fn = qjs.JS_NewCFunction(self.ctx, jsEnv, "env", 1);
        _ = qjs.JS_SetPropertyStr(self.ctx, global, "env", env_fn);

        const sleep_fn = qjs.JS_NewCFunction(self.ctx, jsSleep, "sleep", 1);
        _ = qjs.JS_SetPropertyStr(self.ctx, global, "sleep", sleep_fn);

        const fetch_fn = qjs.JS_NewCFunction(self.ctx, jsFetch, "fetch", 2);
        _ = qjs.JS_SetPropertyStr(self.ctx, global, "fetch", fetch_fn);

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

        // 4. Prelude (Response, process.env proxy, fs.existsSync)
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
            \\    pubUrl ? `Resolve: ${pubUrl}/resolve?browser=${encodeURIComponent(bName)}` : '',
            \\    pubUrl ? `Rotate: ${pubUrl}/rotate?browser=${encodeURIComponent(bName)}&restart=true` : ''
            \\  ].filter(Boolean);
            \\  const bodyText = lines.join('\\n');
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
            \\      text: `[cdp-sup] ${hostLabel} - ${kind} challenge\\n${bodyText}`,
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
            \\    }
            \\  };
            \\  const candidates = (registry[target] && registry[target][platform]) || [];
            \\  for (let i = 0; i < candidates.length; i++) {
            \\    if (fs.existsSync(candidates[i])) return candidates[i];
            \\  }
            \\  return null;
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
                std.debug.print("[PRELUDE ERROR] {s}\n", .{std.mem.span(s)});
            }
        }
    }

    pub fn evalRaw(self: *ScriptEngine, code: []const u8) bool {
        self.lockJs();
        defer self.mutex.unlock();

        const val = qjs.JS_Eval(self.ctx, code.ptr, code.len, "<evalRaw>", qjs.JS_EVAL_TYPE_GLOBAL);
        defer qjs.JS_FreeValue(self.ctx, val);

        if (qjs.JS_IsException(val)) {
            logJsException(self.ctx, "Exception in evalRaw");
            return false;
        }

        return qjs.JS_ToBool(self.ctx, val) != 0;
    }

    fn evalScript(self: *ScriptEngine, code: []const u8) !void {
        const val = qjs.JS_Eval(self.ctx, code.ptr, code.len, "<config>", qjs.JS_EVAL_TYPE_GLOBAL);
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
                std.debug.print("[CONFIG ERROR] Line {d}: Syntax or runtime error in configuration: {s}\n", .{ line_num, std.mem.span(s) });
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
                    std.debug.print("[SCRIPT ERROR] {s}: {s}\n{s}\n", .{ prefix, std.mem.span(s), std.mem.span(stk) });
                    return;
                }
            }
            std.debug.print("[SCRIPT ERROR] {s}: {s}\n", .{ prefix, std.mem.span(s) });
        } else {
            std.debug.print("[SCRIPT ERROR] {s}\n", .{prefix});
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
                if (std.mem.eql(u8, std.mem.span(c), "round_robin")) {
                    return .{ .strategy = "round_robin" };
                }
            }
        }

        return .{ .strategy = "least_tabs" };
    }

    pub fn evalChallenge(self: *ScriptEngine, browser_name: []const u8, title: []const u8, url: []const u8, challenge: []const u8) ChallengeAction {
        return self.evalChallengeDetailed(browser_name, 0, "", title, url, challenge);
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

    pub fn evalConfigureBrowsers(
        self: *ScriptEngine,
        allocator: std.mem.Allocator,
        configured: []const config.BrowserConfig,
        base_port: u16,
        bind_address: []const u8,
        lan_ip: []const u8,
    ) ![]DiscoveredBrowser {
        self.lockJs();
        defer self.mutex.unlock();

        var out = std.ArrayList(DiscoveredBrowser).empty;
        errdefer {
            for (out.items) |*b| b.deinit(allocator);
            out.deinit(allocator);
        }

        const global = qjs.JS_GetGlobalObject(self.ctx);
        defer qjs.JS_FreeValue(self.ctx, global);

        const fn_val = qjs.JS_GetPropertyStr(self.ctx, global, "configure_browsers");
        defer qjs.JS_FreeValue(self.ctx, fn_val);

        if (qjs.JS_IsFunction(self.ctx, fn_val) == 0) {
            for (configured) |b| {
                try out.append(allocator, .{
                    .name = try allocator.dupe(u8, b.name),
                    .target_port = b.target_port,
                    .executable = try allocator.dupe(u8, b.executable),
                    .user_data_dir = try allocator.dupe(u8, b.user_data_dir),
                    .flags = &.{},
                    .enabled = b.enabled,
                });
            }
            return try out.toOwnedSlice(allocator);
        }

        const conf_arr = qjs.JS_NewArray(self.ctx);
        for (configured, 0..) |b, i| {
            const b_obj = qjs.JS_NewObject(self.ctx);
            _ = qjs.JS_SetPropertyStr(self.ctx, b_obj, "name", qjs.JS_NewStringLen(self.ctx, b.name.ptr, b.name.len));
            _ = qjs.JS_SetPropertyStr(self.ctx, b_obj, "target_port", qjs.JS_NewInt32(self.ctx, b.target_port));
            _ = qjs.JS_SetPropertyStr(self.ctx, b_obj, "executable", qjs.JS_NewStringLen(self.ctx, b.executable.ptr, b.executable.len));
            _ = qjs.JS_SetPropertyStr(self.ctx, b_obj, "user_data_dir", qjs.JS_NewStringLen(self.ctx, b.user_data_dir.ptr, b.user_data_dir.len));
            _ = qjs.JS_SetPropertyStr(self.ctx, b_obj, "enabled", qjs.JS_NewBool(self.ctx, if (b.enabled) 1 else 0));
            _ = qjs.JS_SetPropertyUint32(self.ctx, conf_arr, @intCast(i), b_obj);
        }

        const ctx_obj = qjs.JS_NewObject(self.ctx);
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "base_port", qjs.JS_NewInt32(self.ctx, base_port));
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "bind_address", qjs.JS_NewStringLen(self.ctx, bind_address.ptr, bind_address.len));
        _ = qjs.JS_SetPropertyStr(self.ctx, ctx_obj, "lan_ip", qjs.JS_NewStringLen(self.ctx, lan_ip.ptr, lan_ip.len));

        var args = [_]qjs.JSValue{ conf_arr, ctx_obj };
        const result = qjs.JS_Call(self.ctx, fn_val, global, 2, &args);
        defer qjs.JS_FreeValue(self.ctx, result);
        defer qjs.JS_FreeValue(self.ctx, conf_arr);
        defer qjs.JS_FreeValue(self.ctx, ctx_obj);

        if (qjs.JS_IsException(result)) {
            logJsException(self.ctx, "Exception in configure_browsers(configured, ctx)");
            return try out.toOwnedSlice(allocator);
        }

        if (qjs.JS_IsArray(self.ctx, result) != 0) {
            const len_val = qjs.JS_GetPropertyStr(self.ctx, result, "length");
            defer qjs.JS_FreeValue(self.ctx, len_val);
            var len: i32 = 0;
            _ = qjs.JS_ToInt32(self.ctx, &len, len_val);

            var i: i32 = 0;
            while (i < len) : (i += 1) {
                const item = qjs.JS_GetPropertyUint32(self.ctx, result, @intCast(i));
                defer qjs.JS_FreeValue(self.ctx, item);

                if (qjs.JS_IsObject(item)) {
                    var b_name: []const u8 = "browser";
                    var b_exe: []const u8 = "auto";
                    var b_dir: []const u8 = "";
                    var b_port: u16 = 0;
                    var b_enabled: bool = true;

                    const name_val = qjs.JS_GetPropertyStr(self.ctx, item, "name");
                    defer qjs.JS_FreeValue(self.ctx, name_val);
                    if (qjs.JS_ToCString(self.ctx, name_val)) |s| {
                        defer qjs.JS_FreeCString(self.ctx, s);
                        b_name = try allocator.dupe(u8, std.mem.span(s));
                    } else {
                        b_name = try allocator.dupe(u8, "browser");
                    }
                    errdefer allocator.free(b_name);

                    const exe_val = qjs.JS_GetPropertyStr(self.ctx, item, "executable");
                    defer qjs.JS_FreeValue(self.ctx, exe_val);
                    if (qjs.JS_ToCString(self.ctx, exe_val)) |s| {
                        defer qjs.JS_FreeCString(self.ctx, s);
                        b_exe = try allocator.dupe(u8, std.mem.span(s));
                    } else {
                        b_exe = try allocator.dupe(u8, "auto");
                    }
                    errdefer allocator.free(b_exe);

                    const dir_val = qjs.JS_GetPropertyStr(self.ctx, item, "user_data_dir");
                    defer qjs.JS_FreeValue(self.ctx, dir_val);
                    if (qjs.JS_ToCString(self.ctx, dir_val)) |s| {
                        defer qjs.JS_FreeCString(self.ctx, s);
                        b_dir = try allocator.dupe(u8, std.mem.span(s));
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
        }

        return try out.toOwnedSlice(allocator);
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

        var fn_val = qjs.JS_GetPropertyStr(self.ctx, global, "init_browser");
        if (qjs.JS_IsFunction(self.ctx, fn_val) == 0) {
            qjs.JS_FreeValue(self.ctx, fn_val);
            fn_val = qjs.JS_GetPropertyStr(self.ctx, global, "on_launch");
        }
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

        var report = TestReport{};

        std.debug.print("\n=====================================================\n", .{});
        std.debug.print("   cdp-sup :: Rule Validation & Dry Run Runner       \n", .{});
        std.debug.print("=====================================================\n", .{});
        std.debug.print("Testing: {s} (QuickJS Engine)\n\n", .{if (self.is_custom) "custom configuration file" else "embedded default configuration"});

        // 1. Hook presence checks
        {
            const global = qjs.JS_GetGlobalObject(self.ctx);
            defer qjs.JS_FreeValue(self.ctx, global);

            const hooks = [_][]const u8{ "configure_browsers", "route", "on_challenge", "should_reap" };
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
        const conf_res = try self.evalConfigureBrowsers(allocator, &.{}, 10000, "0.0.0.0", "127.0.0.1");
        var launch_res = try self.evalLaunch(allocator, "browser_a", 10001, "./data/browser_a", false);
        self.lockJs();

        defer {
            for (conf_res) |*b| b.deinit(allocator);
            allocator.free(conf_res);
        }
        defer launch_res.deinit(allocator);

        if (conf_res.len >= 1) {
            std.debug.print("  ✔ [configure_browsers] configured {d} browser(s) dynamically\n", .{conf_res.len});
            report.passed += 1;
        } else {
            std.debug.print("  ✖ [configure_browsers] failed to return any browsers\n", .{});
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
            std.debug.print("  ✔ [on_launch]          returns valid config (flags: {d}, exe: {s})\n", .{ launch_res.flags.len, if (launch_res.executable) |e| e else "auto" });
            report.passed += 1;
        } else {
            std.debug.print("  ✖ [on_launch]          expected launch flags or executable\n", .{});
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
    pub const dumpDefaultRules = dumpDefaultConfig;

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
