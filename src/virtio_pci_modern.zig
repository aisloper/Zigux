//! Порт минимального среза virtio-pci modern (Linux 7.3
//! drivers/virtio/virtio_pci_modern_dev.c, include/uapi/linux/virtio_pci.h).
//! Чистая логика: vendor capability, проверки BAR/length/align, common config
//! и notify multiplier. Boot-проба под build-флагом работает на синтетическом
//! конфиге, без реального pci_iomap.
//! GPL-2.0-or-later.

const std = @import("std");

pub const PCI_CAP_ID_VNDR: u8 = 0x09;
pub const VIRTIO_PCI_CAP_COMMON_CFG: u8 = 1;
pub const VIRTIO_PCI_CAP_NOTIFY_CFG: u8 = 2;
pub const VIRTIO_PCI_CAP_ISR_CFG: u8 = 3;
pub const VIRTIO_PCI_CAP_DEVICE_CFG: u8 = 4;
pub const VIRTIO_PCI_CAP_PCI_CFG: u8 = 5;

pub const CAP_CFG_TYPE: usize = 3;
pub const CAP_BAR: usize = 4;
pub const CAP_ID: usize = 5;
pub const CAP_OFFSET: usize = 8;
pub const CAP_LENGTH: usize = 12;
pub const CAP_SIZE: usize = 16;

pub const COMMON_DEVICE_FEATURE_SELECT: usize = 0;
pub const COMMON_DEVICE_FEATURE: usize = 4;
pub const COMMON_GUEST_FEATURE_SELECT: usize = 8;
pub const COMMON_GUEST_FEATURE: usize = 12;
pub const COMMON_MSIX_CONFIG: usize = 16;
pub const COMMON_NUM_QUEUES: usize = 18;
pub const COMMON_DEVICE_STATUS: usize = 20;
pub const COMMON_CONFIG_GENERATION: usize = 21;
pub const COMMON_QUEUE_SELECT: usize = 22;
pub const COMMON_QUEUE_SIZE: usize = 24;
pub const COMMON_QUEUE_NOTIFY_OFF: usize = 30;
pub const COMMON_QUEUE_DESC_LO: usize = 32;

pub const Cap = struct {
    offset: usize = 0,
    cfg_type: u8 = 0,
    bar: u8 = 0,
    id: u8 = 0,
    length: u32 = 0,
    cap_offset: u32 = 0,
};

pub fn getLe32(raw: []const u8) u32 {
    return @as(u32, raw[0]) |
        (@as(u32, raw[1]) << 8) |
        (@as(u32, raw[2]) << 16) |
        (@as(u32, raw[3]) << 24);
}

pub fn decodeCap(config: []const u8, offset: usize) ?Cap {
    if (offset + CAP_SIZE > config.len) return null;
    if (config[offset] != PCI_CAP_ID_VNDR) return null;
    return .{
        .offset = offset,
        .cfg_type = config[offset + CAP_CFG_TYPE],
        .bar = config[offset + CAP_BAR],
        .id = config[offset + CAP_ID],
        .cap_offset = getLe32(config[offset + CAP_OFFSET ..][0..4]),
        .length = getLe32(config[offset + CAP_LENGTH ..][0..4]),
    };
}

pub fn findCap(config: []const u8, cfg_type: u8) ?Cap {
    if (config.len < 0x40) return null;
    var pos: usize = config[0x34];
    var steps: usize = 0;
    while (pos != 0 and pos + 2 <= config.len and steps < 64) : (steps += 1) {
        if (config[pos] == PCI_CAP_ID_VNDR) {
            if (decodeCap(config, pos)) |cap| {
                if (cap.cfg_type == cfg_type) return cap;
            }
        }
        pos = config[pos + 1];
    }
    return null;
}

pub fn mapValid(cap: Cap, modern_bars: u32, minlen: u32, start: u32, alignment: u32) bool {
    if (cap.bar >= 6 or (modern_bars & (@as(u32, 1) << @intCast(cap.bar))) == 0) return false;
    if (cap.length <= start or cap.length - start < minlen) return false;
    if (start + cap.cap_offset < cap.cap_offset) return false;
    if (((cap.cap_offset + start) & (alignment - 1)) != 0) return false;
    return true;
}

pub fn notifyMultiplier(config: []const u8, cap: Cap) ?u32 {
    if (cap.cfg_type != VIRTIO_PCI_CAP_NOTIFY_CFG) return null;
    const at = cap.offset + CAP_SIZE;
    if (at + 4 > config.len) return null;
    return getLe32(config[at..][0..4]);
}

pub const Probe = struct {
    status: []const u8 = "failed",
    probe: bool = false,
    cap: bool = false,
    map: bool = false,
    common: bool = false,
    notify: bool = false,
    errno: u8 = 1,
};

pub fn probe() Probe {
    var result = Probe{};
    result.probe = PCI_CAP_ID_VNDR == 0x09 and CAP_SIZE == 16 and
        COMMON_NUM_QUEUES == 18 and COMMON_DEVICE_STATUS == 20 and
        COMMON_QUEUE_SIZE == 24 and COMMON_QUEUE_NOTIFY_OFF == 30;

    var config: [0xc0]u8 = std.mem.zeroes([0xc0]u8);
    const cap_offsets = [_]usize{ 0x40, 0x50, 0x90, 0xa0 };
    const caps = [_]u8{ VIRTIO_PCI_CAP_COMMON_CFG, VIRTIO_PCI_CAP_NOTIFY_CFG, VIRTIO_PCI_CAP_ISR_CFG, VIRTIO_PCI_CAP_DEVICE_CFG };
    config[0x34] = 0x40;
    for (caps, 0..) |cfg_type, i| {
        const at = cap_offsets[i];
        config[at] = PCI_CAP_ID_VNDR;
        config[at + CAP_CFG_TYPE] = cfg_type;
        config[at + CAP_BAR] = 1;
        config[at + CAP_ID] = @intCast(i);
        config[at + CAP_OFFSET] = 0;
        config[at + CAP_OFFSET + 1] = @intCast(i + 1);
        config[at + CAP_LENGTH] = 0x40;
        config[at + CAP_LENGTH + 1] = 1;
        config[at + 1] = if (i + 1 < caps.len) @intCast(cap_offsets[i + 1]) else 0;
    }
    config[0x50 + CAP_SIZE] = 0x08;

    const common = findCap(&config, VIRTIO_PCI_CAP_COMMON_CFG);
    const notify = findCap(&config, VIRTIO_PCI_CAP_NOTIFY_CFG);
    result.cap = common != null and common.?.bar == 1 and common.?.id == 0 and
        common.?.cap_offset == 0x100 and common.?.length == 0x140 and
        findCap(&config, VIRTIO_PCI_CAP_ISR_CFG) != null and
        findCap(&config, VIRTIO_PCI_CAP_DEVICE_CFG) != null and
        findCap(&config, VIRTIO_PCI_CAP_PCI_CFG) == null;

    if (common == null or notify == null) return result;
    const unaligned = Cap{ .bar = 1, .cap_offset = 0x104, .length = 0x140 };
    result.map = mapValid(common.?, 0x02, 20, 0, 4) and
        !mapValid(common.?, 0x02, 20, 0x140, 4) and
        !mapValid(common.?, 0x01, 20, 0, 4) and
        !mapValid(unaligned, 0x02, 20, 0, 8);

    result.common = COMMON_DEVICE_FEATURE_SELECT == 0 and COMMON_DEVICE_FEATURE == 4 and
        COMMON_GUEST_FEATURE_SELECT == 8 and COMMON_GUEST_FEATURE == 12 and
        COMMON_MSIX_CONFIG == 16 and COMMON_CONFIG_GENERATION == 21 and
        COMMON_QUEUE_SELECT == 22 and COMMON_QUEUE_DESC_LO == 32;

    result.notify = notifyMultiplier(&config, notify.?) == 0x08 and
        notifyMultiplier(&config, common.?) == null and
        notify.?.cap_offset == 0x200 and notify.?.length == 0x140;

    if (result.probe and result.cap and result.map and result.common and result.notify) {
        result.status = "ok";
        result.errno = 0;
    }
    return result;
}

test "virtio-pci-modern: capability constants" {
    try std.testing.expectEqual(@as(u8, 0x09), PCI_CAP_ID_VNDR);
    try std.testing.expectEqual(@as(u8, 1), VIRTIO_PCI_CAP_COMMON_CFG);
    try std.testing.expectEqual(@as(usize, 16), CAP_SIZE);
}

test "virtio-pci-modern: LE32 and capability decode" {
    const raw: [4]u8 = .{ 0x00, 0x10, 0x00, 0x00 };
    try std.testing.expectEqual(@as(u32, 0x1000), getLe32(&raw));
    var config: [0x20]u8 = std.mem.zeroes([0x20]u8);
    config[0] = PCI_CAP_ID_VNDR;
    config[CAP_CFG_TYPE] = VIRTIO_PCI_CAP_NOTIFY_CFG;
    config[CAP_BAR] = 2;
    config[CAP_OFFSET] = 0x40;
    const cap = decodeCap(&config, 0).?;
    try std.testing.expectEqual(@as(u8, 2), cap.bar);
    try std.testing.expectEqual(@as(u32, 0x40), cap.cap_offset);
}

test "virtio-pci-modern: map validation" {
    const cap = Cap{ .bar = 1, .cap_offset = 0x100, .length = 0x140 };
    try std.testing.expect(mapValid(cap, 0x02, 20, 0, 4));
    try std.testing.expect(!mapValid(cap, 0x01, 20, 0, 4));
    try std.testing.expect(!mapValid(cap, 0x02, 20, 0x140, 4));
}

test "virtio-pci-modern: common config offsets" {
    try std.testing.expectEqual(@as(usize, 0), COMMON_DEVICE_FEATURE_SELECT);
    try std.testing.expectEqual(@as(usize, 21), COMMON_CONFIG_GENERATION);
    try std.testing.expectEqual(@as(usize, 32), COMMON_QUEUE_DESC_LO);
}

test "virtio-pci-modern: boot probe" {
    const p = probe();
    try std.testing.expectEqualStrings("ok", p.status);
    try std.testing.expect(p.probe and p.cap and p.map and p.common and p.notify);
    try std.testing.expectEqual(@as(u8, 0), p.errno);
}
