//! Порт минимального среза virtio-rtc (Linux 7.3 drivers/virtio/virtio_rtc_driver.c).
//! Чистая логика: PCI ID/feature bit, virtqueues, control-запросы CFG/CLOCK_CAP
//! и READ с разбором ответов. Boot-проба под build-флагом проверяет только
//! host-тестируемую логику, без реального RTC/PTP и alarmq.
//! Источник: drivers/virtio/virtio_rtc_driver.c, include/uapi/linux/virtio_rtc.h.
//! GPL-2.0-or-later / BSD-3-Clause UAPI.

const std = @import("std");

pub const VIRTIO_VENDOR: u16 = 0x1af4;
pub const VIRTIO_DEVICE_RTC_LEGACY: u16 = 0x1011;
pub const VIRTIO_DEVICE_RTC_MODERN: u16 = 0x1051;
pub const VIRTIO_ID_CLOCK: u8 = 17;

pub const FEATURE_ALARM: u64 = 1 << 0;
pub const FEATURE_KNOWN_MASK: u64 = 0x1;

pub const REQUEST_VQ: u16 = 0;
pub const ALARM_VQ: u16 = 1;

pub const REQ_READ: u16 = 0x0001;
pub const REQ_READ_CROSS: u16 = 0x0002;
pub const REQ_CFG: u16 = 0x1000;
pub const REQ_CLOCK_CAP: u16 = 0x1001;
pub const REQ_CROSS_CAP: u16 = 0x1002;
pub const REQ_READ_ALARM: u16 = 0x1003;
pub const REQ_SET_ALARM: u16 = 0x1004;
pub const REQ_SET_ALARM_ENABLED: u16 = 0x1005;
pub const NOTIF_ALARM: u16 = 0x2000;

pub const S_OK: u8 = 0;
pub const S_EOPNOTSUPP: u8 = 2;
pub const S_ENODEV: u8 = 3;
pub const S_EINVAL: u8 = 4;
pub const S_EIO: u8 = 5;

pub const CLOCK_UTC: u8 = 0;
pub const CLOCK_TAI: u8 = 1;
pub const CLOCK_MONOTONIC: u8 = 2;
pub const CLOCK_UTC_SMEARED: u8 = 3;
pub const CLOCK_UTC_MAYBE_SMEARED: u8 = 4;
pub const SMEAR_UNSPECIFIED: u8 = 0;
pub const FLAG_ALARM_CAP: u8 = 1 << 0;

pub const Config = struct {
    num_clocks: u16 = 0,
};

pub const ClockCap = struct {
    clock_type: u8 = 0,
    smear: u8 = 0,
    flags: u8 = 0,
};

pub const Read = struct {
    clock_id: u16 = 0,
    reading: u64 = 0,
};

pub fn isSupported(vendor: u16, device: u16) bool {
    return vendor == VIRTIO_VENDOR and
        (device == VIRTIO_DEVICE_RTC_LEGACY or device == VIRTIO_DEVICE_RTC_MODERN);
}

pub fn featuresSupported(features: u64) bool {
    return (features & ~FEATURE_KNOWN_MASK) == 0;
}

pub fn putLe16(out: []u8, value: u16) void {
    out[0] = @truncate(value);
    out[1] = @truncate(value >> 8);
}

pub fn getLe16(input: []const u8) u16 {
    return @as(u16, input[0]) | (@as(u16, input[1]) << 8);
}

pub fn putLe32(out: []u8, value: u32) void {
    out[0] = @truncate(value);
    out[1] = @truncate(value >> 8);
    out[2] = @truncate(value >> 16);
    out[3] = @truncate(value >> 24);
}

pub fn getLe32(input: []const u8) u32 {
    return @as(u32, input[0]) |
        (@as(u32, input[1]) << 8) |
        (@as(u32, input[2]) << 16) |
        (@as(u32, input[3]) << 24);
}

pub fn putLe64(out: []u8, value: u64) void {
    var i: usize = 0;
    while (i < 8) : (i += 1) out[i] = @truncate(value >> @intCast(i * 8));
}

pub fn getLe64(input: []const u8) u64 {
    var result: u64 = 0;
    var i: usize = 0;
    while (i < 8) : (i += 1) result |= @as(u64, input[i]) << @intCast(i * 8);
    return result;
}

pub fn encodeHead(out: []u8, msg_type: u16) void {
    var i: usize = 0;
    while (i < 8) : (i += 1) out[i] = 0;
    putLe16(out[0..2], msg_type);
}

pub fn headType(raw: []const u8) u16 {
    return getLe16(raw[0..2]);
}

pub fn responseStatus(raw: []const u8) u8 {
    return raw[0];
}

pub fn encodeRead(out: []u8, clock_id: u16) void {
    encodeHead(out, REQ_READ);
    putLe16(out[8..10], clock_id);
}

pub fn encodeClockCap(out: []u8, clock_id: u16) void {
    encodeHead(out, REQ_CLOCK_CAP);
    putLe16(out[8..10], clock_id);
}

pub fn decodeConfig(raw: []const u8) Config {
    return .{ .num_clocks = getLe16(raw[8..10]) };
}

pub fn decodeClockCap(raw: []const u8) ClockCap {
    return .{
        .clock_type = raw[8],
        .smear = raw[9],
        .flags = raw[10],
    };
}

pub fn decodeRead(raw: []const u8) Read {
    return .{ .reading = getLe64(raw[8..16]) };
}

pub const Probe = struct {
    status: []const u8 = "failed",
    probe: bool = false,
    feat: bool = false,
    vq: bool = false,
    cfg: bool = false,
    cap: bool = false,
    read: bool = false,
    errno: u8 = 1,
};

pub fn probe() Probe {
    var result = Probe{};
    result.probe = isSupported(VIRTIO_VENDOR, VIRTIO_DEVICE_RTC_LEGACY) and
        isSupported(VIRTIO_VENDOR, VIRTIO_DEVICE_RTC_MODERN) and VIRTIO_ID_CLOCK == 17;
    result.feat = featuresSupported(FEATURE_ALARM) and featuresSupported(0) and
        !featuresSupported(FEATURE_ALARM | (1 << 1));
    result.vq = REQUEST_VQ == 0 and ALARM_VQ == 1 and REQUEST_VQ != ALARM_VQ;

    var cfg_request: [8]u8 = std.mem.zeroes([8]u8);
    encodeHead(&cfg_request, REQ_CFG);
    var cfg_raw: [10]u8 = std.mem.zeroes([10]u8);
    cfg_raw[0] = S_OK;
    putLe16(cfg_raw[8..10], 2);
    const cfg = decodeConfig(&cfg_raw);
    result.cfg = headType(&cfg_request) == REQ_CFG and
        responseStatus(&cfg_raw) == S_OK and cfg.num_clocks == 2;

    var cap_request: [10]u8 = std.mem.zeroes([10]u8);
    encodeClockCap(&cap_request, 0);
    var cap_raw: [16]u8 = std.mem.zeroes([16]u8);
    cap_raw[0] = S_OK;
    cap_raw[8] = CLOCK_MONOTONIC;
    cap_raw[9] = SMEAR_UNSPECIFIED;
    cap_raw[10] = FLAG_ALARM_CAP;
    const cap = decodeClockCap(&cap_raw);
    result.cap = headType(&cap_request) == REQ_CLOCK_CAP and
        getLe16(cap_request[8..10]) == 0 and responseStatus(&cap_raw) == S_OK and
        cap.clock_type == CLOCK_MONOTONIC and cap.smear == SMEAR_UNSPECIFIED and
        (cap.flags & FLAG_ALARM_CAP) != 0;

    var read_request: [10]u8 = std.mem.zeroes([10]u8);
    encodeRead(&read_request, 1);
    var first_raw: [16]u8 = std.mem.zeroes([16]u8);
    first_raw[0] = S_OK;
    putLe64(first_raw[8..16], 0x1000);
    var second_raw: [16]u8 = std.mem.zeroes([16]u8);
    second_raw[0] = S_OK;
    putLe64(second_raw[8..16], 0x1010);
    const first = decodeRead(&first_raw);
    const second = decodeRead(&second_raw);
    result.read = headType(&read_request) == REQ_READ and
        getLe16(read_request[8..10]) == 1 and first.reading == 0x1000 and
        second.reading > first.reading and second.reading - first.reading == 0x10;

    if (result.probe and result.feat and result.vq and result.cfg and result.cap and result.read) {
        result.status = "ok";
        result.errno = 0;
    }
    return result;
}

test "virtio-rtc: PCI ID and features" {
    try std.testing.expect(isSupported(0x1af4, 0x1011));
    try std.testing.expect(isSupported(0x1af4, 0x1051));
    try std.testing.expect(!isSupported(0x1af4, 0x1012));
    try std.testing.expect(featuresSupported(FEATURE_ALARM));
    try std.testing.expect(featuresSupported(0));
    try std.testing.expect(!featuresSupported(FEATURE_ALARM | (1 << 1)));
}

test "virtio-rtc: request headers" {
    var head: [8]u8 = std.mem.zeroes([8]u8);
    encodeHead(&head, REQ_CFG);
    try std.testing.expectEqual(@as(u16, 0x1000), headType(&head));

    var read: [10]u8 = std.mem.zeroes([10]u8);
    encodeRead(&read, 3);
    try std.testing.expectEqual(@as(u16, REQ_READ), headType(&read));
    try std.testing.expectEqual(@as(u16, 3), getLe16(read[8..10]));

    var cap: [10]u8 = std.mem.zeroes([10]u8);
    encodeClockCap(&cap, 1);
    try std.testing.expectEqual(@as(u16, REQ_CLOCK_CAP), headType(&cap));
    try std.testing.expectEqual(@as(u16, 1), getLe16(cap[8..10]));
}

test "virtio-rtc: config and capability decode" {
    var cfg_raw: [10]u8 = std.mem.zeroes([10]u8);
    cfg_raw[0] = S_OK;
    putLe16(cfg_raw[8..10], 4);
    const cfg = decodeConfig(&cfg_raw);
    try std.testing.expectEqual(@as(u16, 4), cfg.num_clocks);

    var cap_raw: [16]u8 = std.mem.zeroes([16]u8);
    cap_raw[8] = CLOCK_UTC_SMEARED;
    cap_raw[9] = 1;
    cap_raw[10] = FLAG_ALARM_CAP;
    const cap = decodeClockCap(&cap_raw);
    try std.testing.expectEqual(@as(u8, CLOCK_UTC_SMEARED), cap.clock_type);
    try std.testing.expectEqual(@as(u8, 1), cap.smear);
    try std.testing.expect((cap.flags & FLAG_ALARM_CAP) != 0);
}

test "virtio-rtc: read response decode" {
    var raw: [16]u8 = std.mem.zeroes([16]u8);
    raw[0] = S_OK;
    putLe64(raw[8..16], 0x1122334455667788);
    const decoded = decodeRead(&raw);
    try std.testing.expectEqual(@as(u8, S_OK), responseStatus(&raw));
    try std.testing.expectEqual(@as(u64, 0x1122334455667788), decoded.reading);
}

test "virtio-rtc: boot probe" {
    const p = probe();
    try std.testing.expectEqualStrings("ok", p.status);
    try std.testing.expect(p.probe and p.feat and p.vq and p.cfg and p.cap and p.read);
    try std.testing.expectEqual(@as(u8, 0), p.errno);
}
