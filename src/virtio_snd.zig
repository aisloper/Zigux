//! Порт минимального среза virtio-sound (Linux 7.3 sound/virtio/virtio_card.c).
//! Чистая логика: PCI ID/feature bit, virtqueues, config-блок и один control-запрос
//! PCM_INFO с разбором ответа. Boot-проба под build-флагом проверяет только
//! host-тестируемую логику, без ALSA,DMA и звукового backend-а.
//! Источник: sound/virtio/virtio_card.c, include/uapi/linux/virtio_snd.h.
//! BSD-3-Clause UAPI.

const std = @import("std");

pub const VIRTIO_VENDOR: u16 = 0x1af4;
pub const VIRTIO_DEVICE_SND_LEGACY: u16 = 0x1019;
pub const VIRTIO_DEVICE_SND_MODERN: u16 = 0x1059;
pub const VIRTIO_ID_SOUND: u8 = 25;

pub const FEATURE_CTLS: u64 = 1 << 0;
pub const FEATURE_KNOWN_MASK: u64 = 0x1;

pub const VQ_CONTROL: u16 = 0;
pub const VQ_EVENT: u16 = 1;
pub const VQ_TX: u16 = 2;
pub const VQ_RX: u16 = 3;

pub const JACK_INFO: u32 = 0x0001;
pub const PCM_INFO: u32 = 0x0100;
pub const CHMAP_INFO: u32 = 0x0200;
pub const CTL_INFO: u32 = 0x0300;
pub const S_OK: u32 = 0x8000;

pub const D_OUTPUT: u8 = 0;
pub const D_INPUT: u8 = 1;

pub const PCM_INFO_SIZE: u32 = 32;

pub const Config = struct {
    jacks: u32 = 0,
    streams: u32 = 0,
    chmaps: u32 = 0,
    controls: u32 = 0,
};

pub const QueryInfo = struct {
    code: u32 = 0,
    start_id: u32 = 0,
    count: u32 = 0,
    size: u32 = 0,
};

pub const PcmInfo = struct {
    hda_fn_nid: u32 = 0,
    features: u32 = 0,
    formats: u64 = 0,
    rates: u64 = 0,
    direction: u8 = 0,
    channels_min: u8 = 0,
    channels_max: u8 = 0,
};

pub fn isSupported(vendor: u16, device: u16) bool {
    return vendor == VIRTIO_VENDOR and
        (device == VIRTIO_DEVICE_SND_LEGACY or device == VIRTIO_DEVICE_SND_MODERN);
}

pub fn featuresSupported(features: u64) bool {
    return (features & ~FEATURE_KNOWN_MASK) == 0;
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
    return .{
        .jacks = getLe32(raw[0..4]),
        .streams = getLe32(raw[4..8]),
        .chmaps = getLe32(raw[8..12]),
        .controls = getLe32(raw[12..16]),
    };
}

pub fn encodeQueryInfo(out: []u8, code: u32, start_id: u32, count: u32, size: u32) void {
    putLe32(out[0..4], code);
    putLe32(out[4..8], start_id);
    putLe32(out[8..12], count);
    putLe32(out[12..16], size);
}

pub fn decodeQueryInfo(raw: [16]u8) QueryInfo {
    return .{
        .code = getLe32(raw[0..4]),
        .start_id = getLe32(raw[4..8]),
        .count = getLe32(raw[8..12]),
        .size = getLe32(raw[12..16]),
    };
}

pub fn responseCode(raw: []const u8) u32 {
    return getLe32(raw[0..4]);
}

pub fn decodePcmInfo(raw: [36]u8) PcmInfo {
    return .{
        .hda_fn_nid = getLe32(raw[4..8]),
        .features = getLe32(raw[8..12]),
        .formats = getLe64(raw[12..20]),
        .rates = getLe64(raw[20..28]),
        .direction = raw[28],
        .channels_min = raw[29],
        .channels_max = raw[30],
    };
}

pub const Probe = struct {
    status: []const u8 = "failed",
    probe: bool = false,
    feat: bool = false,
    vq: bool = false,
    cfg: bool = false,
    ctl: bool = false,
    info: bool = false,
    errno: u8 = 1,
};

pub fn probe() Probe {
    var result = Probe{};
    result.probe = isSupported(VIRTIO_VENDOR, VIRTIO_DEVICE_SND_LEGACY) and
        isSupported(VIRTIO_VENDOR, VIRTIO_DEVICE_SND_MODERN) and VIRTIO_ID_SOUND == 25;
    result.feat = featuresSupported(FEATURE_CTLS) and featuresSupported(0) and
        !featuresSupported(FEATURE_CTLS | (1 << 1));
    result.vq = VQ_CONTROL == 0 and VQ_EVENT == 1 and VQ_TX == 2 and VQ_RX == 3;

    var cfg_raw: [16]u8 = std.mem.zeroes([16]u8);
    putLe32(cfg_raw[0..4], 1);
    putLe32(cfg_raw[4..8], 2);
    putLe32(cfg_raw[8..12], 1);
    putLe32(cfg_raw[12..16], 1);
    const cfg = decodeConfig(cfg_raw);
    result.cfg = cfg.jacks == 1 and cfg.streams == 2 and cfg.chmaps == 1 and cfg.controls == 1;

    var request: [16]u8 = std.mem.zeroes([16]u8);
    encodeQueryInfo(&request, PCM_INFO, 0, cfg.streams, PCM_INFO_SIZE);
    const query = decodeQueryInfo(request);
    result.ctl = query.code == PCM_INFO and query.start_id == 0 and
        query.count == 2 and query.size == PCM_INFO_SIZE;

    var response: [36]u8 = std.mem.zeroes([36]u8);
    putLe32(response[0..4], S_OK);
    putLe32(response[4..8], 0x11);
    putLe32(response[8..12], 1);
    putLe64(response[12..20], 1 << 5);
    putLe64(response[20..28], 1 << 4);
    response[28] = D_OUTPUT;
    response[29] = 1;
    response[30] = 2;
    const info = decodePcmInfo(response);
    result.info = responseCode(&response) == S_OK and info.hda_fn_nid == 0x11 and
        info.features == 1 and info.formats != 0 and info.rates != 0 and
        info.direction == D_OUTPUT and info.channels_min == 1 and info.channels_max == 2 and
        info.channels_min <= info.channels_max;

    if (result.probe and result.feat and result.vq and result.cfg and result.ctl and result.info) {
        result.status = "ok";
        result.errno = 0;
    }
    return result;
}

test "virtio-snd: PCI ID and features" {
    try std.testing.expect(isSupported(0x1af4, 0x1019));
    try std.testing.expect(isSupported(0x1af4, 0x1059));
    try std.testing.expect(!isSupported(0x1af4, 0x101a));
    try std.testing.expect(featuresSupported(FEATURE_CTLS));
    try std.testing.expect(!featuresSupported(FEATURE_CTLS | (1 << 1)));
}

test "virtio-snd: config decode" {
    var raw: [16]u8 = std.mem.zeroes([16]u8);
    putLe32(raw[0..4], 2);
    putLe32(raw[4..8], 3);
    putLe32(raw[8..12], 4);
    putLe32(raw[12..16], 5);
    const cfg = decodeConfig(raw);
    try std.testing.expectEqual(@as(u32, 2), cfg.jacks);
    try std.testing.expectEqual(@as(u32, 3), cfg.streams);
    try std.testing.expectEqual(@as(u32, 4), cfg.chmaps);
    try std.testing.expectEqual(@as(u32, 5), cfg.controls);
}

test "virtio-snd: query info encoding" {
    var raw: [16]u8 = std.mem.zeroes([16]u8);
    encodeQueryInfo(&raw, PCM_INFO, 1, 2, PCM_INFO_SIZE);
    const query = decodeQueryInfo(raw);
    try std.testing.expectEqual(@as(u32, PCM_INFO), query.code);
    try std.testing.expectEqual(@as(u32, 1), query.start_id);
    try std.testing.expectEqual(@as(u32, 2), query.count);
    try std.testing.expectEqual(@as(u32, PCM_INFO_SIZE), query.size);
}

test "virtio-snd: PCM info decode" {
    var raw: [36]u8 = std.mem.zeroes([36]u8);
    putLe32(raw[0..4], S_OK);
    putLe32(raw[4..8], 0x22);
    putLe32(raw[8..12], 3);
    putLe64(raw[12..20], 0x100);
    putLe64(raw[20..28], 0x200);
    raw[28] = D_INPUT;
    raw[29] = 1;
    raw[30] = 4;
    const info = decodePcmInfo(raw);
    try std.testing.expectEqual(@as(u32, S_OK), responseCode(&raw));
    try std.testing.expectEqual(@as(u32, 0x22), info.hda_fn_nid);
    try std.testing.expectEqual(@as(u64, 0x100), info.formats);
    try std.testing.expectEqual(@as(u64, 0x200), info.rates);
    try std.testing.expectEqual(@as(u8, D_INPUT), info.direction);
    try std.testing.expectEqual(@as(u8, 4), info.channels_max);
}

test "virtio-snd: boot probe" {
    const p = probe();
    try std.testing.expectEqualStrings("ok", p.status);
    try std.testing.expect(p.probe and p.feat and p.vq and p.cfg and p.ctl and p.info);
    try std.testing.expectEqual(@as(u8, 0), p.errno);
}
