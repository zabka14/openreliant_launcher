//! Playing a sound, with SDL. A machine without a sound device is silent, which is no error.

const std = @import("std");
const c = @import("c");

pub const Sound = struct {
    rate: u32,
    channels: u8,
    /// 8, without a sign, or 16, with one and the low byte first.
    bits: u8,
    samples: []const u8,

    fn bytesPerSecond(sound: Sound) usize {
        return @as(usize, sound.rate) * sound.channels * (sound.bits / 8);
    }
};

/// How loud the music is, beside the clicks.
const music_gain = 0.5;

pub const Player = struct {
    /// Null until something is played, and for good without a device.
    ready: ?bool = null,
    click: ?*c.SDL_AudioStream = null,
    music: ?*c.SDL_AudioStream = null,

    /// Ends what plays. Called before the window closes, which ends SDL.
    pub fn close(player: *Player) void {
        player.stopMusic();
        if (player.click) |stream| c.SDL_DestroyAudioStream(stream);
        player.* = .{};
    }

    /// Plays `sound` once, from its start when it plays already.
    pub fn play(player: *Player, sound: Sound) void {
        // The one before may have been of another kind.
        if (player.click) |stream| c.SDL_DestroyAudioStream(stream);
        player.click = player.start(sound) orelse return;
        put(player.click.?, sound);
        // Without this, the last samples wait for more to come.
        _ = c.SDL_FlushAudioStream(player.click.?);
    }

    /// Plays `sound` again and again, for as long as this is called a few times a second. One shorter
    /// than a second isn't music.
    pub fn playMusic(player: *Player, sound: Sound) void {
        if (sound.samples.len < sound.bytesPerSecond()) return;
        const stream = player.music orelse started: {
            const stream = player.start(sound) orelse return;
            _ = c.SDL_SetAudioStreamGain(stream, music_gain);
            player.music = stream;
            break :started stream;
        };
        if (c.SDL_GetAudioStreamQueued(stream) < sound.bytesPerSecond()) put(stream, sound);
    }

    pub fn stopMusic(player: *Player) void {
        if (player.music) |stream| c.SDL_DestroyAudioStream(stream);
        player.music = null;
    }

    fn start(player: *Player, sound: Sound) ?*c.SDL_AudioStream {
        if (player.ready == null) {
            player.ready = c.SDL_InitSubSystem(c.SDL_INIT_AUDIO);
            if (!player.ready.?) note("SDL_InitSubSystem");
        }
        if (!player.ready.?) return null;
        const spec: c.SDL_AudioSpec = .{
            .format = if (sound.bits == 8) c.SDL_AUDIO_U8 else c.SDL_AUDIO_S16LE,
            .channels = sound.channels,
            .freq = @intCast(sound.rate),
        };
        const stream = c.SDL_OpenAudioDeviceStream(c.SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, null, null) orelse {
            note("SDL_OpenAudioDeviceStream");
            // It isn't tried again at each frame.
            player.ready = false;
            return null;
        };
        _ = c.SDL_ResumeAudioStreamDevice(stream);
        return stream;
    }

    fn put(stream: *c.SDL_AudioStream, sound: Sound) void {
        if (!c.SDL_PutAudioStreamData(stream, sound.samples.ptr, @intCast(sound.samples.len))) note("SDL_PutAudioStreamData");
    }
};

fn note(what: []const u8) void {
    std.log.scoped(.sdl).info("{s}: {s}", .{ what, c.SDL_GetError() });
}

test "music goes on for as long as it is asked for, beside the clicks" {
    // Plays nothing, for a machine without a sound device.
    _ = c.SDL_SetHint(c.SDL_HINT_AUDIO_DRIVER, "dummy");
    defer _ = c.SDL_ResetHint(c.SDL_HINT_AUDIO_DRIVER);
    defer c.SDL_QuitSubSystem(c.SDL_INIT_AUDIO);
    var player: Player = .{};
    defer player.close();
    const silence: [2 * 8000 * 2]u8 = @splat(0);
    const music: Sound = .{ .rate = 8000, .channels = 1, .bits = 16, .samples = &silence };
    for (0..3) |_| player.playMusic(music);
    try std.testing.expect(player.ready.?);
    // It isn't put again while there is enough left.
    const queued = c.SDL_GetAudioStreamQueued(player.music.?);
    try std.testing.expect(queued > 0 and queued <= silence.len);
    const click: Sound = .{ .rate = 11025, .channels = 2, .bits = 8, .samples = silence[0..400] };
    for (0..2) |_| player.play(click);
    try std.testing.expect(player.click != null);
    player.stopMusic();
    // Too short to be music.
    player.playMusic(click);
    try std.testing.expectEqual(null, player.music);
}
