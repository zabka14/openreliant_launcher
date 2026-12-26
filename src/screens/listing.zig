//! What the engine lists for the player, such as the controllers it sees: its answer as it is, as text
//! that can be copied.

const strings = @import("../core/strings.zig");
const gui = @import("../ui/gui.zig");
const Page = @import("../ui/page.zig").Page;
const widgets = @import("../ui/widgets.zig");
const View = @import("view.zig").View;

pub const Listing = struct {
    pub fn draw(_: *Listing, view: *View) void {
        const launcher = view.launcher;
        const page: Page = .begin(.initMany(&.{ .title, .text, .content, .buttons }));
        defer page.end();
        const shown = launcher.listing;
        const engine = launcher.game.engine.name;
        const answer = if (shown) |listing| listing.answer else null;
        {
            page.open(.title);
            defer page.close();
            widgets.title(if (shown) |listing| listing.what.label else strings.listing.title);
        }
        {
            page.open(.text);
            defer page.close();
            if (launcher.notice) |notice| {
                widgets.problem(notice.text);
            } else if (shown) |listing| {
                if (listing.failed) |err| {
                    widgets.problem(gui.fill(strings.listing.failed, .{ .engine = engine, .reason = strings.reason(err) }));
                } else if (answer) |given| {
                    if (!given.whole)
                        widgets.problem(gui.fill(strings.listing.partial, .{ .engine = engine }))
                    else
                        widgets.text(if (given.text.len > 0) listing.what.explanation else gui.fill(strings.listing.nothing, .{ .engine = engine }));
                } else widgets.text(gui.fill(strings.listing.running, .{ .engine = engine }));
            }
        }
        const text = if (answer) |given| given.text else "";
        {
            page.open(.content);
            defer page.close();
            if (text.len > 0) widgets.output(text);
        }
        {
            page.open(.buttons);
            defer page.close();
            if (widgets.button(strings.common.back, .{})) {
                view.go = .launch_options;
                view.close_listing = true;
            }
            if (widgets.button(strings.listing.copy, .{ .enabled = text.len > 0 })) gui.copy(text);
            if (shown) |listing| if (widgets.button(strings.listing.again, .{ .enabled = launcher.canPlay() })) {
                view.list = listing.what;
            };
        }
    }
};
