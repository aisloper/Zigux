//! Порт минимального среза virtio-console (Linux 7.3
//! include/uapi/linux/virtio_console.h, drivers/char/virtio_console.c).
//! Чистая логика: feature bits, config (cols/rows/max_nr_ports/emerg_wr),
//! control-сообщения и жизненный цикл порта. Boot-проба использует
//! синтетические буферы, без реального virtqueue/MMIO.
//! BSD-2-Clause / GPL-2.0-or-later (совместимый порт).

const std = @import("std");

pub const VIRTIO_CONSOLE_F_SIZE: u8 = 0;
pub const VIRTIO_CONSOLE_F_MULTIPORT: u8 = 1;
pub const VIRTIO_CONSOLE_F_EMERG_WRITE: u8 = 2;
pub const VIRTIO_CONSOLE_BAD_ID: u32 = std.math.maxInt(u32);
pub const VIRTCONS_MAX_PORTS: u32 = 0x8000;

pub const VIRTIO_CONSOLE_DEVICE_READY: u16 = 0;
pub const VIRTIO_CONSOLE_PORT_ADD: u16 = 1;
pub const VIRTIO_CONSOLE_PORT_REMOVE: u16 = 2;
pub const VIRTIO_CONSOLE_PORT_READY: u16 = 3;
pub const VIRTIO_CONSOLE_CONSOLE_PORT: u16 = 4;
pub const VIRTIO_CONSOLE_RESIZE: u16 = 5;
pub const VIRTIO_CONSOLE_PORT_OPEN: u16 = 6;
pub const VIRTIO_CONSOLE_PORT_NAME: u16 = 7;

pub const CONFIG_SIZE: usize = 12;
pub const CONTROL_SIZE: usize = 8;

pub const Config = struct {
    cols: u16,
    rows: u16,
    max_nr_ports: u32,
    emerg_wr: u32,
};

pub const Control = struct {
    id: u32,
    event: u16,
    value: u16,
};

pub fn hasFeature(features: u64, bit: u8) bool {
    return (features & (@as(u64, 1) << @as(u6, @intCast(bit)))) != 0;
}

pub fn getLe16(raw: []const u8, at: usize) u16 {
    return @as(u16, raw[at]) | (@as(u16, raw[at + 1]) << 8);
}

pub fn getLe32(raw: []const u8, at: usize) u32 {
    return @as(u32, raw[at]) |
        (@as(u32, raw[at + 1]) << 8) |
        (@as(u32, raw[at + 2]) << 16) |
        (@as(u32, raw[at + 3]) << 24);
}

pub fn parseConfig(raw: []const u8) ?Config {
    if (raw.len < CONFIG_SIZE) return null;
    return .{
        .cols = getLe16(raw, 0),
        .rows = getLe16(raw, 2),
        .max_nr_ports = getLe32(raw, 4),
        .emerg_wr = getLe32(raw, 8),
    };
}

pub fn parseControl(raw: []const u8) ?Control {
    if (raw.len < CONTROL_SIZE) return null;
    return .{
        .id = getLe32(raw, 0),
        .event = getLe16(raw, 4),
        .value = getLe16(raw, 6),
    };
}

pub fn validPort(id: u32, cfg: Config) bool {
    return id != VIRTIO_CONSOLE_BAD_ID and id < cfg.max_nr_ports and
        cfg.max_nr_ports <= VIRTCONS_MAX_PORTS;
}

pub fn emergencyWrite(ch: u8) u32 {
    return 1 | (@as(u32, ch) << 8);
}

pub fn emergencyByte(word: u32) ?u8 {
    if ((word & 1) == 0) return null;
    return @truncate(word >> 8);
}

pub const Probe = struct {
    status: []const u8 = "failed",
    probe: bool = false,
    feat: bool = false,
    cfg: bool = false,
    ctl: bool = false,
    port: bool = false,
    errno: u8 = 1,
};

pub fn probe() Probe {
    var result = Probe{};
    result.probe = VIRTIO_CONSOLE_F_SIZE == 0 and
        VIRTIO_CONSOLE_F_MULTIPORT == 1 and
        VIRTIO_CONSOLE_F_EMERG_WRITE == 2 and
        VIRTIO_CONSOLE_BAD_ID == 0xffff_ffff and
        VIRTCONS_MAX_PORTS == 0x8000 and CONFIG_SIZE == 12 and CONTROL_SIZE == 8;

    const features: u64 = 0x7;
    result.feat = hasFeature(features, VIRTIO_CONSOLE_F_SIZE) and
        hasFeature(features, VIRTIO_CONSOLE_F_MULTIPORT) and
        hasFeature(features, VIRTIO_CONSOLE_F_EMERG_WRITE) and
        !hasFeature(0, VIRTIO_CONSOLE_F_MULTIPORT) and
        !hasFeature(0x1, VIRTIO_CONSOLE_F_EMERG_WRITE);

    var raw_config: [CONFIG_SIZE]u8 = std.mem.zeroes([CONFIG_SIZE]u8);
    raw_config[0] = 0x50;
    raw_config[1] = 0x00;
    raw_config[2] = 0x18;
    raw_config[4] = 4;
    raw_config[8] = 0;
    const cfg = parseConfig(&raw_config);
    result.cfg = cfg != null and cfg.?.cols == 80 and cfg.?.rows == 24 and
        cfg.?.max_nr_ports == 4 and cfg.?.emerg_wr == 0 and
        parseConfig(raw_config[0..11]) == null;

    if (cfg == null) return result;

    var raw_control: [CONTROL_SIZE]u8 = std.mem.zeroes([CONTROL_SIZE]u8);
    raw_control[0] = 2;
    raw_control[4] = @truncate(VIRTIO_CONSOLE_PORT_ADD);
    raw_control[6] = 0;
    const ctl = parseControl(&raw_control);
    result.ctl = ctl != null and ctl.?.id == 2 and
        ctl.?.event == VIRTIO_CONSOLE_PORT_ADD and ctl.?.value == 0 and
        parseControl(raw_control[0..7]) == null and
        VIRTIO_CONSOLE_DEVICE_READY == 0 and
        VIRTIO_CONSOLE_PORT_REMOVE == 2 and
        VIRTIO_CONSOLE_PORT_NAME == 7;

    result.port = validPort(2, cfg.?) and !validPort(4, cfg.?) and
        !validPort(VIRTIO_CONSOLE_BAD_ID, cfg.?) and
        emergencyByte(emergencyWrite('Z')) == 'Z' and
        emergencyByte(0) == null;

    if (result.probe and result.feat and result.cfg and result.ctl and result.port) {
        result.status = "ok";
        result.errno = 0;
    }
    return result;
}

test "virtio-console: feature bits and constants" {
    try std.testing.expect(hasFeature(0x2, VIRTIO_CONSOLE_F_MULTIPORT));
    try std.testing.expect(!hasFeature(0x1, VIRTIO_CONSOLE_F_MULTIPORT));
    try std.testing.expectEqual(@as(u32, 0x8000), VIRTCONS_MAX_PORTS);
}

test "virtio-console: config decode" {
    var raw: [CONFIG_SIZE]u8 = std.mem.zeroes([CONFIG_SIZE]u8);
    raw[0] = 0x50;
    raw[2] = 0x18;
    raw[4] = 4;
    const cfg = parseConfig(&raw).?;
    try std.testing.expectEqual(@as(u16, 80), cfg.cols);
    try std.testing.expectEqual(@as(u16, 24), cfg.rows);
    try std.testing.expectEqual(@as(u32, 4), cfg.max_nr_ports);
}

test "virtio-console: control decode" {
    var raw: [CONTROL_SIZE]u8 = std.mem.zeroes([CONTROL_SIZE]u8);
    raw[0] = 1;
    raw[4] = @truncate(VIRTIO_CONSOLE_PORT_OPEN);
    raw[6] = 1;
    const ctl = parseControl(&raw).?;
    try std.testing.expectEqual(@as(u32, 1), ctl.id);
    try std.testing.expectEqual(@as(u16, VIRTIO_CONSOLE_PORT_OPEN), ctl.event);
    try std.testing.expectEqual(@as(u16, 1), ctl.value);
}

test "virtio-console: port and emergency write" {
    const cfg = Config{ .cols = 80, .rows = 24, .max_nr_ports = 4, .emerg_wr = 0 };
    try std.testing.expect(validPort(0, cfg));
    try std.testing.expect(!validPort(4, cfg));
    try std.testing.expect(emergencyByte(emergencyWrite('Z')) == 'Z');
}

test "virtio-console: boot probe" {
    const p = probe();
    try std.testing.expectEqualStrings("ok", p.status);
    try std.testing.expect(p.probe and p.feat and p.cfg and p.ctl and p.port);
    try std.testing.expectEqual(@as(u8, 0), p.errno);
}
