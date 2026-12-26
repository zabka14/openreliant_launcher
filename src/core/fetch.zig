//! Fetching files from the network, over HTTPS alone. `Http` does it. What fetches is given a
//! `Network`, so that its tests answer in its place (`stand_in_network.zig`).
//!
//! A request names the launcher, and says nothing else of the player or of their machine. It isn't
//! kept waiting: it ends when nothing comes for a while, and when its job is cancelled.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Uri = std.Uri;

pub const user_agent = "OpenReliant-Launcher";

/// Why something wasn't fetched. `strings.reason` says each in words.
pub const Error = error{
    /// The server can't be reached: most often, there is no network.
    NoNetwork,
    /// The connection couldn't be made secure.
    NoSecureConnection,
    /// The address, or the one the server sent to, isn't an HTTPS one, or is none at all.
    NotHttps,
    /// The connection ended before the file did.
    Interrupted,
    /// Nothing came for too long.
    Timeout,
    TooLarge,
    /// The answer isn't as long as the caller knows it must be.
    WrongLength,
    /// The address, or the one the server sent to, is on this computer.
    OwnComputer,
    NotFound,
    /// The server takes no more requests from this address for now.
    TooManyRequests,
    ServerFailed,
    /// Any other answer that isn't the file.
    BadAnswer,
    /// `out` failed, and knows why.
    WriteFailed,
} || Io.ConcurrentError || Allocator.Error || Io.Cancelable;

pub const Request = struct {
    url: []const u8,
    /// The type of answer asked for, where the server has several.
    accept: ?[]const u8 = null,
    /// The most bytes to take. A longer answer is `error.TooLarge`.
    limit: u64,
    /// Whether the answer must have `limit` bytes. Any other length is `error.WrongLength`, as soon as
    /// it is known.
    exact: bool = false,
    reach: Reach = .https,
    /// How long the server may send nothing. Null for what the network is set to.
    patience: ?Io.Duration = null,
    /// How long it may take in all.
    within: ?Io.Duration = null,
    progress: ?Progress = null,
};

/// The addresses a request may go to, those that a server sends to included.
pub const Reach = enum {
    /// Those that say HTTPS.
    https,
    /// What a stranger wrote may name them: one of HTTP is asked over HTTPS, and this computer is
    /// refused.
    stranger,
    /// As `stranger`, but this computer may be asked, over HTTP too. A server elsewhere can't send to it.
    own_computer,

    /// The address to ask in place of `uri`. `from_own` is whether what named it is on this computer.
    fn secured(reach: Reach, uri: Uri, from_own: bool) error{ NotHttps, OwnComputer }!Uri {
        const is_https = std.ascii.eqlIgnoreCase(uri.scheme, "https");
        if (reach == .https) return if (is_https or isTestServer(uri)) uri else error.NotHttps;
        if (!is_https and !std.ascii.eqlIgnoreCase(uri.scheme, "http")) return error.NotHttps;
        const own = isOwnComputer(uri);
        if (own and !(reach == .own_computer and from_own)) return error.OwnComputer;
        var asked = uri;
        asked.scheme = if (is_https or !own) "https" else "http";
        return asked;
    }
};

/// Whether `url` can be the address of a repository, as far as its words tell: one that isn't can't be
/// asked by the launcher, nor by the game. This computer is allowed, since the player says it is theirs.
pub fn isAddress(url: []const u8) bool {
    for (url) |byte| if (std.ascii.isControl(byte) or byte == ' ') return false;
    const uri = Uri.parse(url) catch return false;
    _ = Reach.own_computer.secured(uri, true) catch return false;
    var buffer: [Io.net.HostName.max_len]u8 = undefined;
    _ = Io.net.HostName.fromUri(uri, &buffer) catch return false;
    return true;
}

/// Whether `uri` names this computer by a name or an address that always does, in any of the forms that
/// systems take. One whose name can't be read counts too. A name of the network's that leads here
/// isn't told apart.
pub fn isOwnComputer(uri: Uri) bool {
    var buffer: [Io.net.HostName.max_len]u8 = undefined;
    const raw = (uri.host orelse return false).toRaw(&buffer) catch return true;
    const name = std.mem.trimEnd(u8, std.mem.trim(u8, raw, "[]"), ".");
    if (std.ascii.eqlIgnoreCase(name, "localhost") or std.ascii.endsWithIgnoreCase(name, ".localhost")) return true;
    if (parseIp4(name)) |address| return isOwnIp4(address);
    const bytes = (Io.net.Ip6Address.parse(name, 0) catch return false).bytes;
    if (std.mem.allEqual(u8, bytes[0..15], 0)) return bytes[15] <= 1;
    const holds_ip4 = std.mem.allEqual(u8, bytes[0..10], 0) and bytes[10] == 0xff and bytes[11] == 0xff;
    return holds_ip4 and isOwnIp4(std.mem.readInt(u32, bytes[12..16], .big));
}

fn isOwnIp4(address: u32) bool {
    return address >> 24 == 127 or address == 0;
}

/// The IPv4 address `name`, as systems read one: up to four numbers between dots, in base ten, in
/// base eight after a `0` or in base sixteen after `0x`, the last of which fills what is left.
fn parseIp4(name: []const u8) ?u32 {
    var value: u32 = 0;
    var left: u6 = 32;
    var parts = std.mem.splitScalar(u8, name, '.');
    while (parts.next()) |part| {
        if (part.len == 0) return null;
        const base: u8, const digits = if (std.ascii.startsWithIgnoreCase(part, "0x"))
            .{ 16, part[2..] }
        else if (part.len > 1 and part[0] == '0')
            .{ 8, part[1..] }
        else
            .{ 10, part };
        const number: u32 = if (digits.len == 0) 0 else std.fmt.parseInt(u32, digits, base) catch return null;
        if (parts.peek() == null) {
            if (left < 32 and number >> @intCast(left) != 0) return null;
            return value | number;
        }
        // The last of four has 8 bits left.
        if (number > 0xff or left == 8) return null;
        left -= 8;
        value |= number << @intCast(left);
    }
    unreachable;
}

/// Told how far a request is, a few times a second, from the thread that made the request.
pub const Progress = struct {
    context: *anyopaque,
    report: *const fn (context: *anyopaque, received: u64, total: ?u64) Io.Cancelable!void,
};

pub const Network = struct {
    context: *anyopaque,
    getFn: *const fn (context: *anyopaque, request: Request, out: *Io.Writer) Error!void,

    /// Writes what is at the request's address to `out`, and doesn't flush it.
    pub fn get(network: Network, request: Request, out: *Io.Writer) Error!void {
        return network.getFn(network.context, request, out);
    }

    /// Fetches an answer that fits in memory, such as a list.
    pub fn read(network: Network, arena: Allocator, request: Request) Error![]const u8 {
        var out: Io.Writer.Allocating = .init(arena);
        network.get(request, &out.writer) catch |err| return switch (err) {
            error.WriteFailed => error.OutOfMemory,
            else => |other| other,
        };
        return out.written();
    }

    pub const DownloadError = Error || Io.File.OpenError || Io.File.Writer.Error;

    /// Fetches a file into `folder`, as `name`. One that fails leaves a part of it there.
    pub fn download(network: Network, io: Io, request: Request, folder: Io.Dir, name: []const u8) DownloadError!void {
        const file = try folder.createFile(io, name, .{});
        defer file.close(io);
        var buffer: [64 * 1024]u8 = undefined;
        var out = file.writer(io, &buffer);
        network.get(request, &out.interface) catch |err| return switch (err) {
            error.WriteFailed => out.err orelse err,
            else => |other| other,
        };
        out.interface.flush() catch return out.err.?;
    }
};

/// The network itself. It stays where it is in memory once `network` is called.
pub const Http = struct {
    client: std.http.Client,
    /// How long a server may send nothing.
    patience: Io.Duration = .fromSeconds(30),

    pub fn init(gpa: Allocator, io: Io) Http {
        // The addresses that a server sends to can be long, and its headers with them.
        return .{ .client = .{ .allocator = gpa, .io = io, .read_buffer_size = 32 * 1024 } };
    }

    /// No request may be running.
    pub fn deinit(http: *Http) void {
        http.client.deinit();
        http.* = undefined;
    }

    pub fn network(http: *Http) Network {
        return .{ .context = http, .getFn = get };
    }

    /// How often the progress is told, and the wait for the server is checked.
    const pace: Io.Duration = .fromMilliseconds(100);

    /// Runs the transfer apart, and watches it: the standard library's client has no time limit.
    fn get(context: *anyopaque, request: Request, out: *Io.Writer) Error!void {
        const http: *Http = @ptrCast(@alignCast(context));
        const io = http.client.io;
        var transfer: Transfer = .{ .client = &http.client, .request = request, .out = out };
        var running = try io.concurrent(Transfer.run, .{&transfer});
        // Once it has ended, this does nothing.
        defer running.cancel(io) catch {};

        const patience = request.patience orelse http.patience;
        const started: Io.Timestamp = .now(io, .awake);
        var told: u64 = 0;
        var heard: u32 = 0;
        var moved = started;
        while (true) {
            transfer.ended.waitTimeout(io, .{ .duration = .{ .raw = pace, .clock = .awake } }) catch |err| switch (err) {
                error.Timeout => {},
                error.Canceled => |canceled| return canceled,
            };
            const ended = transfer.ended.isSet();
            const answers = transfer.answers.load(.monotonic);
            const received = transfer.received.load(.monotonic);
            if (received != told or answers != heard) moved = .now(io, .awake);
            heard = answers;
            if (received != told) {
                told = received;
                const total = transfer.total.load(.monotonic);
                if (request.progress) |progress| try progress.report(progress.context, received, if (total == 0) null else total);
            }
            if (ended) return running.await(io);
            if (moved.untilNow(io, .awake).nanoseconds >= patience.nanoseconds) return error.Timeout;
            if (request.within) |within| if (started.untilNow(io, .awake).nanoseconds >= within.nanoseconds) return error.Timeout;
        }
    }
};

const Transfer = struct {
    client: *std.http.Client,
    request: Request,
    out: *Io.Writer,
    received: std.atomic.Value(u64) = .init(0),
    /// 0 while the server hasn't said.
    total: std.atomic.Value(u64) = .init(0),
    /// The answers that began to come, with those that sent elsewhere.
    answers: std.atomic.Value(u32) = .init(0),
    ended: Io.Event = .unset,

    const longest_redirects = 5;
    const longest_address = 8 * 1024;

    fn run(transfer: *Transfer) Error!void {
        defer transfer.ended.set(transfer.client.io);
        var addresses: [longest_redirects * longest_address]u8 = undefined;
        var spare: []u8 = &addresses;
        var uri = Uri.parse(transfer.request.url) catch return error.BadAnswer;
        // Each address is checked before it is asked, where the client would follow any.
        var from_own = true;
        for (0..longest_redirects + 1) |_| {
            uri = try transfer.request.reach.secured(uri, from_own);
            from_own = isOwnComputer(uri);
            uri = try transfer.ask(uri, &spare) orelse return;
        }
        return error.BadAnswer;
    }

    /// Fetches what is at `uri`, or returns the address the server sent to, kept in `spare`.
    fn ask(transfer: *Transfer, uri: Uri, spare: *[]u8) Error!?Uri {
        const accept: []const std.http.Header = if (transfer.request.accept) |accept| &.{.{ .name = "accept", .value = accept }} else &.{};
        var request = transfer.client.request(.GET, uri, .{
            // Without this, ending a request would wait for the rest of its answer.
            .keep_alive = false,
            .redirect_behavior = .unhandled,
            .headers = .{ .user_agent = .{ .override = user_agent }, .accept_encoding = .{ .override = "identity" } },
            .extra_headers = accept,
        }) catch |err| return connectionError(err);
        defer request.deinit();
        request.accept_encoding = @splat(false);
        request.accept_encoding[@backingInt(std.http.ContentEncoding.identity)] = true;
        request.sendBodiless() catch |err| {
            request.connection.?.closing = true;
            return connectionError(err);
        };
        var response = request.receiveHead(&.{}) catch |err| return switch (err) {
            error.HttpHeadersInvalid, error.HttpHeadersOversize, error.HttpContentEncodingUnsupported => error.BadAnswer,
            else => connectionError(err),
        };
        const head = &response.head;
        _ = transfer.answers.fetchAdd(1, .monotonic);
        if (head.status != .ok) switch (head.status.class()) {
            .redirect => {
                const location = head.location orelse return error.BadAnswer;
                if (location.len > @min(longest_address, spare.len)) return error.BadAnswer;
                @memcpy(spare.*[0..location.len], location);
                return uri.resolveInPlace(location.len, spare) catch return error.BadAnswer;
            },
            else => return statusError(head),
        };

        const limit = transfer.request.limit;
        const exact = transfer.request.exact;
        const too_large: Error = if (exact) error.WrongLength else error.TooLarge;
        const expected = head.content_length;
        if (expected) |length| {
            if (length > limit) return too_large;
            if (exact and length != limit) return error.WrongLength;
            transfer.total.store(length, .monotonic);
        }
        var buffer: [4096]u8 = undefined;
        const body = response.reader(&buffer);
        var received: u64 = 0;
        while (true) {
            received += body.stream(transfer.out, .limited64(limit - received +| 1)) catch |err| switch (err) {
                // The client doesn't tell when an answer is shorter than the server said.
                error.EndOfStream => {
                    if (received != expected orelse received) return error.Interrupted;
                    return if (exact and received != limit) error.WrongLength else null;
                },
                error.WriteFailed => |failed| return failed,
                error.ReadFailed => return error.Interrupted,
            };
            if (received > limit) return too_large;
            transfer.received.store(received, .monotonic);
        }
    }
};

/// Whether `uri` is on the tests' own server, which has no certificate.
fn isTestServer(uri: Uri) bool {
    if (!builtin.is_test or !std.mem.eql(u8, uri.scheme, "http")) return false;
    return switch (uri.host orelse return false) {
        .raw, .percent_encoded => |host| std.mem.eql(u8, host, "127.0.0.1"),
    };
}

/// What went wrong before the server answered.
fn connectionError(err: anyerror) Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Canceled => error.Canceled,
        error.TlsInitializationFailed, error.CertificateBundleLoadFailure => error.NoSecureConnection,
        // The rest is the many ways not to reach a server.
        else => error.NoNetwork,
    };
}

fn statusError(head: *const std.http.Client.Response.Head) Error {
    switch (head.status) {
        .not_found, .gone => return error.NotFound,
        .too_many_requests => return error.TooManyRequests,
        // How GitHub refuses an address that asked too often.
        .forbidden => {
            var headers = head.iterateHeaders();
            while (headers.next()) |header| {
                if (std.ascii.eqlIgnoreCase(header.name, "x-ratelimit-remaining") and std.mem.eql(u8, header.value, "0")) return error.TooManyRequests;
            }
        },
        else => if (head.status.class() == .server_error) return error.ServerFailed,
    }
    return error.BadAnswer;
}

const testing = std.testing;

/// A server on this machine that answers each connection with the next of its answers, as they are.
const Server = struct {
    listening: Io.net.Server,
    running: Io.Future(void),
    answers: []const Answer,
    /// The requests it had, one after the other.
    asked: std.ArrayList(u8) = .empty,

    const Answer = struct {
        text: []const u8,
        /// Keeps the connection open after it, until the server is stopped.
        stays: bool = false,
    };

    fn create(answers: []const Answer) !*Server {
        const server = try testing.allocator.create(Server);
        errdefer testing.allocator.destroy(server);
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        server.* = .{ .listening = try address.listen(testing.io, .{}), .running = undefined, .answers = answers };
        errdefer server.listening.deinit(testing.io);
        server.running = try testing.io.concurrent(serve, .{server});
        return server;
    }

    fn destroy(server: *Server) void {
        server.running.cancel(testing.io);
        server.listening.deinit(testing.io);
        server.asked.deinit(testing.allocator);
        testing.allocator.destroy(server);
    }

    fn serve(server: *Server) void {
        for (server.answers) |answer| server.serveOne(answer) catch return;
    }

    fn serveOne(server: *Server, answer: Answer) !void {
        const stream = try server.listening.accept(testing.io);
        defer stream.close(testing.io);
        var read_buffer: [4096]u8 = undefined;
        var reader = stream.reader(testing.io, &read_buffer);
        while (true) {
            const line = try reader.interface.takeDelimiterInclusive('\n');
            try server.asked.appendSlice(testing.allocator, line);
            if (std.mem.eql(u8, line, "\r\n")) break;
        }
        var write_buffer: [4096]u8 = undefined;
        var writer = stream.writer(testing.io, &write_buffer);
        try writer.interface.writeAll(answer.text);
        try writer.interface.flush();
        if (answer.stays) try testing.io.sleep(.fromSeconds(60), .awake);
    }

    fn url(server: *const Server, arena: Allocator, path: []const u8) ![]const u8 {
        return std.fmt.allocPrint(arena, "http://127.0.0.1:{d}{s}", .{ server.listening.socket.address.getPort(), path });
    }
};

/// Asks a server that gives `answers` for `/file`.
fn testRead(arena: Allocator, answers: []const Server.Answer, limit: u64, patience: Io.Duration) ![]const u8 {
    return testAsk(arena, answers, .{ .url = "", .limit = limit, .patience = patience });
}

/// Asks a server that gives `answers` for `/file`, as `request` says for the rest.
fn testAsk(arena: Allocator, answers: []const Server.Answer, request: Request) ![]const u8 {
    const server: *Server = try .create(answers);
    defer server.destroy();
    var http: Http = .init(testing.allocator, testing.io);
    defer http.deinit();
    var asked = request;
    asked.url = try server.url(arena, "/file");
    return http.network().read(arena, asked);
}

const patient: Io.Duration = .fromSeconds(20);
const whole = "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello";

test "a file is fetched, and the request names the launcher and nothing else" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const server: *Server = try .create(&.{.{ .text = whole }});
    defer server.destroy();
    var http: Http = .init(testing.allocator, testing.io);
    defer http.deinit();
    const answer = try http.network().read(arena, .{ .url = try server.url(arena, "/a/file"), .accept = "application/json", .limit = 5 });
    try testing.expectEqualStrings("hello", answer);
    const port = server.listening.socket.address.getPort();
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "GET /a/file HTTP/1.1\r\n" ++
        "host: 127.0.0.1:{d}\r\n" ++
        "user-agent: OpenReliant-Launcher\r\n" ++
        "connection: close\r\n" ++
        "accept-encoding: identity\r\n" ++
        "accept: application/json\r\n\r\n", .{port}), server.asked.items);
}

test "an answer in pieces is put together" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const answer = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nhel\r\n2\r\nlo\r\n0\r\n\r\n";
    try testing.expectEqualStrings("hello", try testRead(memory.allocator(), &.{.{ .text = answer }}, 5, patient));
    try testing.expectError(error.TooLarge, testRead(memory.allocator(), &.{.{ .text = answer }}, 4, patient));
}

test "an answer that isn't the file says why" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    for ([_]struct { []const u8, anyerror }{
        .{ "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n", error.NotFound },
        .{ "HTTP/1.1 403 Forbidden\r\nX-RateLimit-Remaining: 0\r\nContent-Length: 0\r\n\r\n", error.TooManyRequests },
        .{ "HTTP/1.1 403 Forbidden\r\nX-RateLimit-Remaining: 12\r\nContent-Length: 0\r\n\r\n", error.BadAnswer },
        .{ "HTTP/1.1 429 Too Many Requests\r\nContent-Length: 0\r\n\r\n", error.TooManyRequests },
        .{ "HTTP/1.1 206 Partial Content\r\nContent-Length: 5\r\n\r\nhello", error.BadAnswer },
        .{ "HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n", error.ServerFailed },
        .{ "HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\nhello", error.Interrupted },
        .{ "HTTP/1.1 200 OK\r\nContent-Length: 101\r\n\r\nhello", error.TooLarge },
        .{ "SSH-2.0\r\n\r\n", error.BadAnswer },
        .{ "HTTP/1.1 302 Found\r\nContent-Length: 0\r\n\r\n", error.BadAnswer },
    }) |case| {
        const answer, const expected = case;
        try testing.expectError(expected, testRead(memory.allocator(), &.{.{ .text = answer }}, 100, patient));
    }
}

test "a redirect is followed, but never out of HTTPS" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    try testing.expectEqualStrings("hello", try testRead(arena, &.{
        .{ .text = "HTTP/1.1 302 Found\r\nLocation: /elsewhere\r\nContent-Length: 4\r\n\r\ngone" },
        .{ .text = whole },
    }, 100, patient));
    for ([_][]const u8{ "http://example.test/file", "ftp://example.test/file", "http://127.0.0.1.example.test/", "file:///file" }) |address| {
        const answer = try std.fmt.allocPrint(arena, "HTTP/1.1 302 Found\r\nLocation: {s}\r\nContent-Length: 0\r\n\r\n", .{address});
        try testing.expectError(error.NotHttps, testRead(arena, &.{.{ .text = answer }}, 100, patient));
    }
    const forever: Server.Answer = .{ .text = "HTTP/1.1 302 Found\r\nLocation: /file\r\nContent-Length: 0\r\n\r\n" };
    try testing.expectError(error.BadAnswer, testRead(arena, &@as([Transfer.longest_redirects + 1]Server.Answer, @splat(forever)), 100, patient));

    var http: Http = .init(testing.allocator, testing.io);
    defer http.deinit();
    try testing.expectError(error.NotHttps, http.network().read(arena, .{ .url = "http://example.test/file", .limit = 100 }));
}

test "what a stranger names is asked over HTTPS, and never on this computer" {
    for ([_]struct { []const u8, anyerror![]const u8, anyerror![]const u8 }{
        .{ "https://example.test/a", "https", "https" },
        .{ "HTTP://example.test/a", "https", "https" },
        .{ "ftp://example.test/a", error.NotHttps, error.NotHttps },
        .{ "file:///a", error.NotHttps, error.NotHttps },
        .{ "http://127.0.0.1/a", error.OwnComputer, "http" },
        .{ "https://localhost/a", error.OwnComputer, "https" },
    }) |case| {
        const address, const stranger, const own = case;
        const uri: Uri = try .parse(address);
        for ([_]Reach{ .stranger, .own_computer }, [_]anyerror![]const u8{ stranger, own }) |reach, expected| {
            if (expected) |scheme| {
                try testing.expectEqualStrings(scheme, (try reach.secured(uri, true)).scheme);
            } else |err| try testing.expectError(err, reach.secured(uri, true));
        }
        // A server elsewhere can't send here.
        if (isOwnComputer(uri)) try testing.expectError(error.OwnComputer, Reach.own_computer.secured(uri, false));
    }
}

test isAddress {
    for ([_][]const u8{ "https://a.test/mods.json", "HTTPS://A.test:8443", "http://a.test/mods.json", "http://127.0.0.1:8000/mods.json", "https://a.test/\u{e9}t\u{e9}.json?a=b" }) |url| try testing.expect(isAddress(url));
    for ([_][]const u8{ "", "a.test/mods.json", "https://", "https:a.test", "ftp://a.test/", "file:///mods.json", "https://a.test/my mods.json", "https://a b.test/", "https://a.test/\n", "https://a.test:port/", "C:\\mods.json" }) |url| try testing.expect(!isAddress(url));
}

test isOwnComputer {
    for ([_][]const u8{
        "localhost",  "LOCALHOST.", "a.localhost", "127.0.0.1", "127.1",      "127.255.255.255", "0.0.0.0",            "0",            "2130706433", "0x7f.1",
        "0177.0.0.1", "[::1]",      "[::]",        "0x",        "0x7f000001", "%6cocalhost",     "[::ffff:127.0.0.1]", "[::ffff:0:0]",
    }) |host| {
        var buffer: [64]u8 = undefined;
        try testing.expect(isOwnComputer(try .parse(try std.fmt.bufPrint(&buffer, "http://{s}/a", .{host}))));
    }
    for ([_][]const u8{
        "example.test", "localhost.example.test", "notlocalhost",  "128.0.0.1", "10.0.0.1",          "1",          "127.0.0.1.example.test", "127.0.0.0.1",
        "127.0.0.256",  "[::2]",                  "[2001:db8::1]", "127..1",    "[::ffff:10.0.0.1]", "4294967296",
    }) |host| {
        var buffer: [64]u8 = undefined;
        try testing.expect(!isOwnComputer(try .parse(try std.fmt.bufPrint(&buffer, "http://{s}/a", .{host}))));
    }
}

test "a repository on this computer is read, and one elsewhere can't lead here" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const elsewhere: Server.Answer = .{ .text = "HTTP/1.1 302 Found\r\nLocation: /elsewhere\r\nContent-Length: 0\r\n\r\n" };
    try testing.expectEqualStrings("hello", try testAsk(arena, &.{ elsewhere, .{ .text = whole } }, .{ .url = "", .limit = 100, .reach = .own_computer }));
    try testing.expectError(error.OwnComputer, testAsk(arena, &.{.{ .text = whole }}, .{ .url = "", .limit = 100, .reach = .stranger }));
}

test "an answer of another length than the one it must have is refused at once" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    try testing.expectEqualStrings("hello", try testAsk(arena, &.{.{ .text = whole }}, .{ .url = "", .limit = 5, .exact = true }));
    // The server says it, and stays silent after.
    for ([_]u64{ 4, 6 }) |limit| {
        try testing.expectError(error.WrongLength, testAsk(arena, &.{.{ .text = whole, .stays = true }}, .{ .url = "", .limit = limit, .exact = true, .patience = patient }));
    }
    // It doesn't say it.
    try testing.expectError(error.WrongLength, testAsk(arena, &.{.{ .text = "HTTP/1.1 200 OK\r\n\r\nhello, and more", .stays = true }}, .{ .url = "", .limit = 5, .exact = true, .patience = patient }));
    try testing.expectError(error.WrongLength, testAsk(arena, &.{.{ .text = "HTTP/1.1 200 OK\r\n\r\nhell" }}, .{ .url = "", .limit = 5, .exact = true, .patience = patient }));
}

test "a request can have a time in all" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const started: Io.Timestamp = .now(testing.io, .awake);
    const answer = "HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\nhello";
    try testing.expectError(error.Timeout, testAsk(memory.allocator(), &.{.{ .text = answer, .stays = true }}, .{ .url = "", .limit = 100, .patience = patient, .within = .fromMilliseconds(300) }));
    try testing.expect(started.untilNow(testing.io, .awake).toSeconds() < 10);
}

test "a server that isn't there is no network" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const server: *Server = try .create(&.{});
    const url = try server.url(memory.allocator(), "/file");
    server.destroy();
    var http: Http = .init(testing.allocator, testing.io);
    defer http.deinit();
    try testing.expectError(error.NoNetwork, http.network().read(memory.allocator(), .{ .url = url, .limit = 100 }));
}

test "a server that stops sending is given up" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    for ([_][]const u8{ "", "HTTP/1.1 200 OK\r\n", "HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\nhello" }) |answer| {
        const started: Io.Timestamp = .now(testing.io, .awake);
        try testing.expectError(error.Timeout, testRead(memory.allocator(), &.{.{ .text = answer, .stays = true }}, 100, .fromMilliseconds(300)));
        try testing.expect(started.untilNow(testing.io, .awake).toSeconds() < 10);
    }
}

test "a file is written as it comes, with its progress, and cancelling stops it" {
    var memory: std.heap.ArenaAllocator = .init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const Seen = struct {
        received: u64 = 0,
        total: ?u64 = null,
        begun: Io.Event = .unset,

        fn report(context: *anyopaque, received: u64, total: ?u64) Io.Cancelable!void {
            const seen: *@This() = @ptrCast(@alignCast(context));
            seen.received = received;
            seen.total = total;
            seen.begun.set(testing.io);
        }
    };
    const server: *Server = try .create(&.{ .{ .text = whole }, .{ .text = "HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\nhello", .stays = true } });
    defer server.destroy();
    var http: Http = .init(testing.allocator, testing.io);
    defer http.deinit();
    http.patience = patient;
    var request: Request = .{ .url = try server.url(arena, "/file"), .limit = 100 };

    var seen: Seen = .{};
    request.progress = .{ .context = &seen, .report = Seen.report };
    try http.network().download(testing.io, request, tmp.dir, "file");
    try testing.expectEqualStrings("hello", try tmp.dir.readFileAlloc(testing.io, "file", arena, .unlimited));
    try testing.expectEqual(5, seen.received);
    try testing.expectEqual(5, seen.total.?);

    seen = .{};
    var running = try testing.io.concurrent(Network.download, .{ http.network(), testing.io, request, tmp.dir, "part" });
    try seen.begun.wait(testing.io);
    const started: Io.Timestamp = .now(testing.io, .awake);
    try testing.expectError(error.Canceled, running.cancel(testing.io));
    try testing.expect(started.untilNow(testing.io, .awake).toSeconds() < 5);
    try testing.expectEqual(6, seen.total.?);
}
