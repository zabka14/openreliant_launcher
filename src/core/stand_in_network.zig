//! A network that isn't one, for the tests of what fetches: it answers each address with what the
//! test gave for it. `Release` is a release of the stand-in engine on it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;

const Engine = @import("engines.zig").Engine;
const fetch = @import("fetch.zig");
const releases = @import("releases.zig");
const stand_in = @import("stand_in.zig");
const stand_in_archive = @import("stand_in_archive.zig");

pub const Network = struct {
    memory: std.heap.ArenaAllocator,
    answers: std.StringHashMapUnmanaged(Answer) = .empty,
    /// The addresses asked for, in order.
    asked: std.ArrayList([]const u8) = .empty,
    /// Several jobs can ask at once.
    lock: Io.Mutex = .init,
    /// Set once a request waits on `Answer.stays`.
    waiting: Io.Event = .unset,

    pub const Answer = union(enum) {
        bytes: []const u8,
        fails: fetch.Error,
        /// Gives these first bytes, then nothing until it is cancelled.
        stays: []const u8,
        /// Gives the bytes once this is set.
        late: struct { end: *Io.Event, bytes: []const u8 },
        /// Doesn't end until this is set, even when it is cancelled, as a search for a server's
        /// address on Windows.
        deaf: *Io.Event,
    };

    pub fn init() Network {
        return .{ .memory = .init(testing.allocator) };
    }

    pub fn deinit(self: *Network) void {
        self.memory.deinit();
    }

    pub fn arena(self: *Network) Allocator {
        return self.memory.allocator();
    }

    pub fn put(self: *Network, url: []const u8, answer: Answer) !void {
        try self.answers.put(self.arena(), url, answer);
    }

    /// How many of the addresses asked for are in the repository of `engine`. The launcher looks for a
    /// newer version of itself too.
    pub fn askedOf(self: *const Network, engine: *const Engine) usize {
        var count: usize = 0;
        for (self.asked.items) |url| if (std.mem.find(u8, url, engine.repository) != null) {
            count += 1;
        };
        return count;
    }

    /// Any other address answers `error.NotFound`.
    pub fn network(self: *Network) fetch.Network {
        return .{ .context = self, .getFn = get };
    }

    fn get(context: *anyopaque, request: fetch.Request, out: *Io.Writer) fetch.Error!void {
        const self: *Network = @ptrCast(@alignCast(context));
        {
            try self.lock.lock(testing.io);
            defer self.lock.unlock(testing.io);
            try self.asked.append(self.arena(), try self.arena().dupe(u8, request.url));
        }
        const answer = self.answers.get(request.url) orelse return error.NotFound;
        const bytes = switch (answer) {
            .bytes, .stays => |bytes| bytes,
            .fails => |err| return err,
            .late => |late| late: {
                try late.end.wait(testing.io);
                break :late late.bytes;
            },
            .deaf => |end| {
                self.waiting.set(testing.io);
                end.waitUncancelable(testing.io);
                try testing.io.checkCancel();
                return error.NoNetwork;
            },
        };
        if (request.exact and answer != .stays and bytes.len != request.limit) return error.WrongLength;
        if (bytes.len > request.limit) return error.TooLarge;
        try out.writeAll(bytes);
        const total = if (answer == .stays) bytes.len * 2 else bytes.len;
        if (request.progress) |progress| try progress.report(progress.context, bytes.len, total);
        if (answer == .stays) {
            self.waiting.set(testing.io);
            try testing.io.sleep(.fromSeconds(60), .awake);
            return error.Timeout;
        }
    }

    /// A release of the stand-in engine, with its archive for this system and its checksums.
    pub const Release = struct {
        version: []const u8 = "1.1.0",
        prerelease: bool = false,
        /// As they are between the quotes of GitHub's answer.
        notes: []const u8 = "",
        has_archive: bool = true,
        has_checksums: bool = true,
        /// Gives a digest that isn't the archive's.
        wrong_digest: bool = false,
    };

    /// Puts a release out, and returns the addresses of its files.
    pub fn publish(self: *Network, release: Release) !struct { archive: []const u8, checksums: []const u8 } {
        const memory = self.arena();
        const engine = &stand_in.engine;
        const folder = try std.fmt.allocPrint(memory, "https://github.com/{s}/releases/download/v{s}/", .{ engine.repository, release.version });
        const name: releases.Name = .{ .version = try .parse(release.version), .target = .host };
        const archive_name = try std.mem.concat(memory, u8, &.{ try name.write(memory, engine), releases.Target.host.extension() });
        const sums_name = try std.fmt.allocPrint(memory, "engine-v{s}-sha256sums.txt", .{release.version});
        const archive_url = try std.mem.concat(memory, u8, &.{ folder, archive_name });
        const sums_url = try std.mem.concat(memory, u8, &.{ folder, sums_name });

        const archive = try stand_in_archive.makeEngine(memory, .{ .version = release.version });
        var digest: releases.Digest = undefined;
        std.crypto.hash.sha2.Sha256.hash(archive, &digest, .{});
        if (release.wrong_digest) digest[0] ^= 1;
        try self.put(archive_url, .{ .bytes = archive });
        const sums = try std.fmt.allocPrint(memory, "{x}  {s}\n", .{ &digest, archive_name });
        try self.put(sums_url, .{ .bytes = sums });

        var files: std.ArrayList(u8) = .empty;
        for ([_]struct { bool, []const u8, []const u8, usize }{
            .{ release.has_archive, archive_name, archive_url, archive.len },
            .{ release.has_checksums, sums_name, sums_url, sums.len },
        }) |file| {
            const there, const file_name, const url, const size = file;
            if (!there) continue;
            if (files.items.len > 0) try files.append(memory, ',');
            try files.print(memory, "{{\"name\":\"{s}\",\"size\":{d},\"state\":\"uploaded\",\"browser_download_url\":\"{s}\"}}", .{ file_name, size, url });
        }
        const listed = try std.fmt.allocPrint(memory, "{{\"tag_name\":\"v{s}\",\"prerelease\":{},\"body\":\"{s}\",\"assets\":[{s}]}}", .{ release.version, release.prerelease, release.notes, files.items });
        try self.put(try releases.address(memory, engine.repository, true), .{ .bytes = try std.fmt.allocPrint(memory, "[{s}]", .{listed}) });
        try self.put(try releases.addressOf(memory, engine, name.version), .{ .bytes = listed });
        // GitHub's latest release is never a pre-release.
        if (!release.prerelease) try self.put(try releases.address(memory, engine.repository, false), .{ .bytes = listed });
        return .{ .archive = archive_url, .checksums = sums_url };
    }
};
