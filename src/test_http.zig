const std = @import("std");
const http = @import("http.zig");
const testing = std.testing;

test "HTTP: parseResponse correctly parses status 200 OK and body" {
    const raw_response =
        "HTTP/1.1 200 OK\r\n" ++
        "Content-Type: application/json; charset=UTF-8\r\n" ++
        "Content-Length: 42\r\n" ++
        "\r\n" ++
        "{\"Browser\":\"Chrome/155.0\",\"status\":\"ok\"}";

    const parsed = http.parseResponse(raw_response);
    try testing.expectEqual(@as(u16, 200), parsed.status_code);
    try testing.expectEqualStrings("{\"Browser\":\"Chrome/155.0\",\"status\":\"ok\"}", parsed.body);
}

test "HTTP: parseResponse correctly parses 404 Not Found" {
    const raw_response =
        "HTTP/1.1 404 Not Found\r\n" ++
        "Connection: close\r\n" ++
        "\r\n" ++
        "Target not found";

    const parsed = http.parseResponse(raw_response);
    try testing.expectEqual(@as(u16, 404), parsed.status_code);
    try testing.expectEqualStrings("Target not found", parsed.body);
}

test "HTTP: parseResponse correctly handles newline-only headers" {
    const raw_response =
        "HTTP/1.1 500 Internal Server Error\n" ++
        "Server: cdp-sup\n\n" ++
        "internal error";

    const parsed = http.parseResponse(raw_response);
    try testing.expectEqual(@as(u16, 500), parsed.status_code);
    try testing.expectEqualStrings("internal error", parsed.body);
}

test "HTTP: parseResponse handles malformed or incomplete payload" {
    const malformed = "GARBAGE DATA NO HTTP";
    const parsed = http.parseResponse(malformed);
    try testing.expectEqual(@as(u16, 0), parsed.status_code);
    try testing.expectEqualStrings("", parsed.body);
}
