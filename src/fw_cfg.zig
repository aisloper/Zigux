//! Порт минимального среза QEMU fw_cfg (Linux 7.3 drivers/firmware/qemu_fw_cfg.c).
//! Чистая логика: selector keys, big-endian file directory, сигнатура "QEMU",
//! revision ID и разбор entry. Boot-проба под build-флагом проверяет только
//! host-тестируемую логику, без реального IO-порта 0x510/0x511.
//! Источник: drivers/firmware/qemu_fw_cfg.c, include/uapi/linux/qemu_fw_cfg.h.
//! BSD-3-Clause UAPI.

const std = @import("std");

pub const FW_CFG_SIGNATURE: u16 = 0x00;
pub const FW_CFG_ID: u16 = 0x01;
pub const FW_CFG_FILE_DIR: u16 = 0x19;
pub const FW_CFG_FILE_FIRST: u16 = 0x20;
pub const FW_CFG_INVALID: u16 = 0xffff;

pub const CTL_SIZE: usize = 2;
pub const SIG_SIZE: usize = 4;
pub const MAX_FILE_PATH: usize = 56;
pub const FILE_ENTRY_SIZE: usize = 64;
pub const VERSION: u32 = 1 << 0;
pub const VERSION_DMA: u32 = 1 << 1;

pub const File = struct {
    size: u32 = 0,
    select: u16 = 0,
    name: []const u8 = "",
};

pub fn getBe16(input: []const u8) u16 {
    return (@as(u16, input[0]) << 8) | @as(u16, input[1]);
}

pub fn getBe32(input: []const u8) u32 {
    return (@as(u32, input[0]) << 24) |
        (@as(u32, input[1]) << 16) |
        (@as(u32, input[2]) << 8) |
        @as(u32, input[3]);
}

pub fn getLe32(input: []const u8) u32 {
    return @as(u32, input[0]) |
        (@as(u32, input[1]) << 8) |
        (@as(u32, input[2]) << 16) |
        (@as(u32, input[3]) << 24);
}

pub fn signatureValid(raw: [SIG_SIZE]u8) bool {
    return raw[0] == 'Q' and raw[1] == 'E' and raw[2] == 'M' and raw[3] == 'U';
}

pub fn idValid(raw: [4]u8) bool {
    const id = getLe32(&raw);
    return (id & VERSION) != 0;
}

pub fn dirCount(raw: [4]u8) u32 {
    return getBe32(&raw);
}

pub fn decodeFile(raw: *const [FILE_ENTRY_SIZE]u8) File {
    var name_len: usize = 0;
    while (name_len < MAX_FILE_PATH and raw[8 + name_len] != 0) : (name_len += 1) {}
    return .{
        .size = getBe32(raw[0..4]),
        .select = getBe16(raw[4..6]),
        .name = raw[8 .. 8 + name_len],
    };
}

pub fn validSelect(select: u16) bool {
    return select >= FW_CFG_FILE_FIRST and select != FW_CFG_INVALID;
}

pub const Probe = struct {
    status: []const u8 = "failed",
    probe: bool = false,
    sig: bool = false,
    id: bool = false,
    dir: bool = false,
    file: bool = false,
    errno: u8 = 1,
};

pub fn probe() Probe {
    var result = Probe{};
    result.probe = FW_CFG_SIGNATURE == 0x00 and FW_CFG_ID == 0x01 and
        FW_CFG_FILE_DIR == 0x19 and FW_CFG_FILE_FIRST == 0x20 and
        CTL_SIZE == 2 and MAX_FILE_PATH == 56 and FILE_ENTRY_SIZE == 64;

    result.sig = signatureValid([4]u8{ 'Q', 'E', 'M', 'U' }) and
        !signatureValid([4]u8{ 'Q', 'E', 'M', 'X' });
    var id_raw: [4]u8 = std.mem.zeroes([4]u8);
    id_raw[0] = VERSION | VERSION_DMA;
    result.id = idValid(id_raw) and getLe32(&id_raw) == 0x03;

    var count_raw: [4]u8 = std.mem.zeroes([4]u8);
    count_raw[3] = 2;
    const count = dirCount(count_raw);
    result.dir = count == 2;

    var first_raw: [FILE_ENTRY_SIZE]u8 = std.mem.zeroes([FILE_ENTRY_SIZE]u8);
    first_raw[2] = 0x12;
    first_raw[3] = 0x34;
    first_raw[5] = 0x20;
    const name = "opt/ziglinux/test";
    @memcpy(first_raw[8 .. 8 + name.len], name);
    const first = decodeFile(&first_raw);

    var second_raw: [FILE_ENTRY_SIZE]u8 = std.mem.zeroes([FILE_ENTRY_SIZE]u8);
    second_raw[3] = 0x20;
    second_raw[5] = 0x21;
    @memcpy(second_raw[8..22], "etc/vmcoreinfo");
    const second = decodeFile(&second_raw);

    result.file = first.size == 0x1234 and first.select == 0x0020 and
        std.mem.eql(u8, first.name, name) and second.size == 0x20 and
        second.select == 0x0021 and std.mem.eql(u8, second.name, "etc/vmcoreinfo") and
        validSelect(first.select) and validSelect(second.select) and
        !validSelect(FW_CFG_INVALID) and !validSelect(FW_CFG_FILE_DIR);

    if (result.probe and result.sig and result.id and result.dir and result.file) {
        result.status = "ok";
        result.errno = 0;
    }
    return result;
}

test "fwcfg: selector keys and endian helpers" {
    try std.testing.expectEqual(@as(u16, 0x19), FW_CFG_FILE_DIR);
    try std.testing.expectEqual(@as(u16, 0x20), FW_CFG_FILE_FIRST);
    const be: [4]u8 = .{ 0, 0, 0, 2 };
    try std.testing.expectEqual(@as(u32, 2), getBe32(&be));
    const le: [4]u8 = .{ 3, 0, 0, 0 };
    try std.testing.expectEqual(@as(u32, 3), getLe32(&le));
}

test "fwcfg: signature and id" {
    try std.testing.expect(signatureValid([4]u8{ 'Q', 'E', 'M', 'U' }));
    try std.testing.expect(!signatureValid([4]u8{ 'Q', 'E', 'M', 'X' }));
    const raw: [4]u8 = .{ VERSION | VERSION_DMA, 0, 0, 0 };
    try std.testing.expect(idValid(raw));
    try std.testing.expectEqual(@as(u32, 3), getLe32(&raw));
}

test "fwcfg: directory count" {
    const raw: [4]u8 = .{ 0, 1, 0, 0 };
    try std.testing.expectEqual(@as(u32, 0x00010000), dirCount(raw));
}

test "fwcfg: file entry decode" {
    var raw: [FILE_ENTRY_SIZE]u8 = std.mem.zeroes([FILE_ENTRY_SIZE]u8);
    raw[2] = 0x12;
    raw[3] = 0x34;
    raw[5] = 0x20;
    @memcpy(raw[8..22], "etc/vmcoreinfo");
    const f = decodeFile(&raw);
    try std.testing.expectEqual(@as(u32, 0x1234), f.size);
    try std.testing.expectEqual(@as(u16, 0x0020), f.select);
    try std.testing.expect(std.mem.eql(u8, f.name, "etc/vmcoreinfo"));
    try std.testing.expect(validSelect(f.select));
}

test "fwcfg: boot probe" {
    const p = probe();
    try std.testing.expectEqualStrings("ok", p.status);
    try std.testing.expect(p.probe and p.sig and p.id and p.dir and p.file);
    try std.testing.expectEqual(@as(u8, 0), p.errno);
}
