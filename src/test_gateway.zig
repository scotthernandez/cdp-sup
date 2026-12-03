const std = @import("std");
const status = @import("status.zig");
const testing = std.testing;

test "Gateway: parseDomainHint extracts domain from query parameter" {
    const req1 = "GET /json/version?domain=example.com HTTP/1.1\r\nHost: 127.0.0.1:9220\r\n\r\n";
    try testing.expectEqualStrings("example.com", status.StatusServer.parseDomainHint(req1).?);

    const req2 = "GET /json/version?target=search&domain=example.org&session=test HTTP/1.1\r\n";
    try testing.expectEqualStrings("example.org", status.StatusServer.parseDomainHint(req2).?);

    const req3 = "GET /json/version HTTP/1.1\r\nHost: 127.0.0.1:9220\r\n\r\n";
    try testing.expect(status.StatusServer.parseDomainHint(req3) == null);

    const req4 = "GET /json/version?session=client_session_01 HTTP/1.1\r\n";
    try testing.expectEqualStrings("client_session_01", status.StatusServer.parseDomainHint(req4).?);
}

test "Gateway: GuidMap thread-safe session registration, remove, and lookup" {
    const allocator = testing.allocator;
    var map = status.GuidMap.init(allocator);
    defer map.deinit(allocator);

    const guid1 = "3b9a7c8e-4f21-4d3b-9a2c-123456789abc";
    const guid2 = "8c7d6e5f-1a2b-3c4d-5e6f-abcdef123456";

    try testing.expect(map.get(guid1) == null);

    try map.put(guid1, 10001, allocator);
    try testing.expectEqual(@as(?u16, 10001), map.get(guid1));

    try map.put(guid2, 10002, allocator);
    try testing.expectEqual(@as(?u16, 10002), map.get(guid2));

    map.remove(guid1, allocator);
    try testing.expect(map.get(guid1) == null);
    try testing.expectEqual(@as(?u16, 10002), map.get(guid2));

    try testing.expect(map.get("non-existent-guid") == null);
}

test "Gateway: GuidMap.prunePort removes only matching port and bounds size" {
    const allocator = testing.allocator;
    var map = status.GuidMap.init(allocator);
    defer map.deinit(allocator);

    try map.put("g1", 9222, allocator);
    try map.put("g2", 9222, allocator);
    try map.put("g3", 9223, allocator);

    map.prunePort(9222, allocator);
    try testing.expect(map.get("g1") == null);
    try testing.expect(map.get("g2") == null);
    try testing.expectEqual(@as(?u16, 9223), map.get("g3"));

    var i: usize = 0;
    while (i < status.MAX_GUID_ENTRIES + 25) : (i += 1) {
        var buf: [32]u8 = undefined;
        const k = try std.fmt.bufPrint(&buf, "guid-{d}", .{i});
        try map.put(k, 9222, allocator);
    }
    try testing.expect(map.count() <= status.MAX_GUID_ENTRIES);
}

test "Gateway: rewriteWebSocketUrls rewrites ws:// and devtoolsFrontendUrl ws= endpoints" {
    const allocator = testing.allocator;
    const input =
        \\{
        \\  "webSocketDebuggerUrl": "ws://127.0.0.1:19222/devtools/page/PAGE_1",
        \\  "devtoolsFrontendUrl": "/devtools/inspector.html?ws=localhost:19222/devtools/page/PAGE_1"
        \\}
    ;
    const out = try status.StatusServer.rewriteWebSocketUrls(allocator, input, 19222, "192.168.1.10:9220");
    defer allocator.free(out);

    try testing.expect(std.mem.indexOf(u8, out, "ws://192.168.1.10:9220/devtools/page/PAGE_1") != null);
    try testing.expect(std.mem.indexOf(u8, out, "ws=192.168.1.10:9220/devtools/page/PAGE_1") != null);
}

test "Gateway: buildUpstreamNewTabPath preserves target URLs and strips gateway hints" {
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings("/json/new", status.StatusServer.buildUpstreamNewTabPath("/json/new", &buf));
    try testing.expectEqualStrings("/json/new?about:blank", status.StatusServer.buildUpstreamNewTabPath("/json/new?about:blank", &buf));
    try testing.expectEqualStrings(
        "/json/new?https://example.com/a?x=1",
        status.StatusServer.buildUpstreamNewTabPath("/json/new?https://example.com/a?x=1", &buf),
    );
    try testing.expectEqualStrings("/json/new", status.StatusServer.buildUpstreamNewTabPath("/json/new?domain=example.com", &buf));
    try testing.expectEqualStrings("/json/new", status.StatusServer.buildUpstreamNewTabPath("/json/new?session=worker1", &buf));
    try testing.expectEqualStrings(
        "/json/new?https://example.com/test",
        status.StatusServer.buildUpstreamNewTabPath("/json/new?domain=example.com&url=https://example.com/test", &buf),
    );
}

test "Gateway: appendJsonEscaped produces valid JSON across special and control characters" {
    const allocator = testing.allocator;
    const raw_input = "browser \"alpha\" \\ test\nline2\r\t\x08\x0c\x01end";

    var out = std.ArrayList(u8).empty;
    defer out.deinit(allocator);
    try out.appendSlice(allocator, "{\"name\":\"");
    try status.appendJsonEscaped(&out, allocator, raw_input);
    try out.appendSlice(allocator, "\"}");

    const Payload = struct { name: []const u8 };
    const parsed = try std.json.parseFromSlice(Payload, allocator, out.items, .{});
    defer parsed.deinit();
    try testing.expectEqualStrings(raw_input, parsed.value.name);
}
