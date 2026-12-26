//! How often the launcher looks at something that nothing tells it about, such as a file: it draws
//! up to a hundred frames a second, and looking a few times a second is enough.

const std = @import("std");
const Io = std.Io;

pub const Pace = struct {
    last: ?Io.Timestamp = null,

    const interval: Io.Duration = .fromMilliseconds(250);

    /// Whether it is time to look again, and then counts as looking.
    pub fn due(pace: *Pace, io: Io) bool {
        const now: Io.Timestamp = .now(io, .awake);
        if (pace.last) |last| if (last.durationTo(now).nanoseconds < interval.nanoseconds) return false;
        pace.last = now;
        return true;
    }
};

test Pace {
    const io = std.testing.io;
    var pace: Pace = .{};
    try std.testing.expect(pace.due(io));
    try std.testing.expect(!pace.due(io));
    try io.sleep(Pace.interval, .awake);
    try std.testing.expect(pace.due(io));
}
