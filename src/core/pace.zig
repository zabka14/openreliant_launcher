//! How often the launcher looks at something that nothing tells it about, such as a file: it draws
//! up to a hundred frames a second, and looking a few times a second is enough.

const std = @import("std");
const Io = std.Io;

pub const Pace = struct {
    last: ?Io.Timestamp = null,

    const interval: Io.Duration = .fromMilliseconds(250);

    /// Whether it is time to look again, and then counts as looking.
    pub fn due(pace: *Pace, io: Io) bool {
        return pace.dueAt(.now(io, .awake));
    }

    fn dueAt(pace: *Pace, now: Io.Timestamp) bool {
        if (pace.last) |last| if (last.durationTo(now).nanoseconds < interval.nanoseconds) return false;
        pace.last = now;
        return true;
    }
};

test Pace {
    // Moments made by hand, so that a busy machine changes nothing.
    const start: Io.Timestamp = .now(std.testing.io, .awake);
    const almost: Io.Duration = .fromNanoseconds(Pace.interval.nanoseconds - 1);
    var pace: Pace = .{};
    try std.testing.expect(pace.dueAt(start));
    try std.testing.expect(!pace.dueAt(start));
    try std.testing.expect(!pace.dueAt(start.addDuration(almost)));
    const second = start.addDuration(Pace.interval);
    try std.testing.expect(pace.dueAt(second));
    // The wait starts again.
    try std.testing.expect(!pace.dueAt(second.addDuration(almost)));
}
