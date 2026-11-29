//! Порт минимального среза virtio-pmem (Linux 7.3 drivers/nvdimm/virtio_pmem.c).
//! Чистая логика: PCI ID/feature bit, config start/size, flush request/response
//! и состояние ack. Boot-проба под build-флагом проверяет только
//! host-тестируемую логику, без работы с nvdimm или физической памятью.
//! Источник: drivers/nvdimm/virtio_pmem.c, include/uapi/linux/virtio_pmem.h.
//! GPL-2.0-only / BSD-3-Clause UAPI.

const std = @import("std");

pub const VIRTIO_VENDOR: u16 = 0x1af4;
pub const VIRTIO_DEVICE_PMEM_LEGACY: u16 = 0x101b;
pub const VIRTIO_ID_PMEM: u8 = 27;

pub const FEATURE_SHMEM_REGION: u64 = 1 << 0;
pub const SHMEM_REGION_ID: u32 = 0;
pub const REQ_TYPE_FLUSH: u32 = 0;

pub const Config = struct {
    start: u64 = 0,
    size: u64 = 0,
};

pub const Flush = struct {
    submitted: bool = false,
    acked: bool = false,
    result: u32 = 1,

    pub fn submit(self: *Flush, out: []u8) void {
        putLe32(out, REQ_TYPE_FLUSH);
        self.submitted = true;
        self.acked = false;
        self.result = 1;
    }

    pub fn complete(self: *Flush, raw: [4]u8) void {
        self.result = getLe32(&raw);
        self.acked = self.submitted and self.result == 0;
    }
};

pub fn isSupported(vendor: u16, device: u16) bool {
    return vendor == VIRTIO_VENDOR and device == VIRTIO_DEVICE_PMEM_LEGACY;
}

pub fn featuresSupported(features: u64) bool {
    return (features & ~FEATURE_SHMEM_REGION) == 0 and (features & FEATURE_SHMEM_REGION) != 0;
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

pub fn decodeConfig(raw: [16]u8) Config {
    return .{ .start = getLe64(raw[0..8]), .size = getLe64(raw[8..16]) };
}

pub const Probe = struct {
    status: []const u8 = "failed",
    probe: bool = false,
    feat: bool = false,
    cfg: bool = false,
    req: bool = false,
    resp: bool = false,
    errno: u8 = 1,
};

pub fn probe() Probe {
    var result = Probe{};
    result.probe = isSupported(VIRTIO_VENDOR, VIRTIO_DEVICE_PMEM_LEGACY) and VIRTIO_ID_PMEM == 27;
    result.feat = featuresSupported(FEATURE_SHMEM_REGION) and
        !featuresSupported(FEATURE_SHMEM_REGION | (1 << 1)) and SHMEM_REGION_ID == 0;

    var raw_config: [16]u8 = std.mem.zeroes([16]u8);
    putLe64(raw_config[0..8], 0x1000_0000);
    putLe64(raw_config[8..16], 0x2000_0000);
    const config = decodeConfig(raw_config);
    result.cfg = config.start == 0x1000_0000 and config.size == 0x2000_0000;

    var flush = Flush{};
    var request: [4]u8 = std.mem.zeroes([4]u8);
    flush.submit(&request);
    result.req = getLe32(&request) == REQ_TYPE_FLUSH and flush.submitted and !flush.acked;

    var response: [4]u8 = std.mem.zeroes([4]u8);
    putLe32(&response, 0);
    flush.complete(response);
    result.resp = flush.acked and flush.result == 0;

    if (result.probe and result.feat and result.cfg and result.req and result.resp) {
        result.status = "ok";
        result.errno = 0;
    }
    return result;
}

test "virtio-pmem: PCI ID and features" {
    try std.testing.expect(isSupported(0x1af4, 0x101b));
    try std.testing.expect(!isSupported(0x1af4, 0x1012));
    try std.testing.expect(featuresSupported(FEATURE_SHMEM_REGION));
    try std.testing.expect(!featuresSupported(1 << 1));
}

test "virtio-pmem: config decode" {
    var raw: [16]u8 = std.mem.zeroes([16]u8);
    putLe64(raw[0..8], 0x8000_0000);
    putLe64(raw[8..16], 0x4000_0000);
    const config = decodeConfig(raw);
    try std.testing.expectEqual(@as(u64, 0x8000_0000), config.start);
    try std.testing.expectEqual(@as(u64, 0x4000_0000), config.size);
}

test "virtio-pmem: flush request" {
    var flush = Flush{};
    var request: [4]u8 = std.mem.zeroes([4]u8);
    flush.submit(&request);
    try std.testing.expectEqual(@as(u32, 0), getLe32(&request));
    try std.testing.expect(flush.submitted);
    try std.testing.expect(!flush.acked);
}

test "virtio-pmem: flush ack" {
    var flush = Flush{};
    var request: [4]u8 = std.mem.zeroes([4]u8);
    flush.submit(&request);
    var response: [4]u8 = std.mem.zeroes([4]u8);
    putLe32(&response, 0);
    flush.complete(response);
    try std.testing.expect(flush.acked);
    try std.testing.expectEqual(@as(u32, 0), flush.result);
}

test "virtio-pmem: boot probe" {
    const p = probe();
    try std.testing.expectEqualStrings("ok", p.status);
    try std.testing.expect(p.probe and p.feat and p.cfg and p.req and p.resp);
    try std.testing.expectEqual(@as(u8, 0), p.errno);
}
