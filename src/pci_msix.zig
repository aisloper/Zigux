//! Порт минимального среза PCI MSI-X (Linux 7.3 include/uapi/linux/pci_regs.h,
//! drivers/pci/msi/msi.c). Чистая логика: обход capability list, размер таблицы,
//! BIR/offset, decode mask/enable и vector control. Boot-проба под build-флагом
//! проверяет только host-тестируемую логику на синтетическом конфиге.
//! GPL-2.0-or-later (UAPI BSD-3-Clause/GPL-2.0).

const std = @import("std");

pub const PCI_CAPABILITY_LIST: usize = 0x34;
pub const PCI_CAP_ID_MSI: u8 = 0x05;
pub const PCI_CAP_ID_MSIX: u8 = 0x11;
pub const PCI_CAP_LIST_NEXT: usize = 1;

pub const PCI_MSIX_FLAGS: usize = 2;
pub const PCI_MSIX_FLAGS_QSIZE: u16 = 0x07ff;
pub const PCI_MSIX_FLAGS_MASKALL: u16 = 0x4000;
pub const PCI_MSIX_FLAGS_ENABLE: u16 = 0x8000;
pub const PCI_MSIX_TABLE: usize = 4;
pub const PCI_MSIX_TABLE_BIR: u32 = 0x00000007;
pub const PCI_MSIX_TABLE_OFFSET: u32 = 0xfffffff8;
pub const PCI_CAP_MSIX_SIZEOF: usize = 12;

pub const PCI_MSIX_ENTRY_SIZE: usize = 16;
pub const PCI_MSIX_ENTRY_VECTOR_CTRL: usize = 0x0c;
pub const PCI_MSIX_ENTRY_CTRL_MASKBIT: u32 = 0x00000001;

pub const Table = struct {
    bir: u32 = 0,
    offset: u32 = 0,
};

pub fn findCap(config: []const u8, cap_id: u8) ?usize {
    if (config.len < 0x40) return null;
    var pos: usize = config[PCI_CAPABILITY_LIST];
    var steps: usize = 0;
    while (pos != 0 and pos + 2 <= config.len and steps < 64) : (steps += 1) {
        if (config[pos] == cap_id) return pos;
        pos = config[pos + PCI_CAP_LIST_NEXT];
    }
    return null;
}

pub fn tableSize(flags: u16) usize {
    return @as(usize, flags & PCI_MSIX_FLAGS_QSIZE) + 1;
}

pub fn decodeTable(raw: u32) Table {
    return .{
        .bir = raw & PCI_MSIX_TABLE_BIR,
        .offset = raw & PCI_MSIX_TABLE_OFFSET,
    };
}

pub fn enabled(flags: u16) bool {
    return (flags & PCI_MSIX_FLAGS_ENABLE) != 0;
}

pub fn maskAll(flags: u16) bool {
    return (flags & PCI_MSIX_FLAGS_MASKALL) != 0;
}

pub fn vectorMasked(raw: u32) bool {
    return (raw & PCI_MSIX_ENTRY_CTRL_MASKBIT) != 0;
}

pub const Probe = struct {
    status: []const u8 = "failed",
    probe: bool = false,
    cap: bool = false,
    size: bool = false,
    bar: bool = false,
    ctrl: bool = false,
    errno: u8 = 1,
};

pub fn probe() Probe {
    var result = Probe{};
    result.probe = PCI_CAP_ID_MSI == 0x05 and PCI_CAP_ID_MSIX == 0x11 and
        PCI_CAP_LIST_NEXT == 1 and PCI_MSIX_FLAGS == 2 and PCI_MSIX_TABLE == 4 and
        PCI_CAP_MSIX_SIZEOF == 12 and PCI_MSIX_ENTRY_SIZE == 16 and
        PCI_MSIX_ENTRY_VECTOR_CTRL == 0x0c;

    var config: [0x60]u8 = std.mem.zeroes([0x60]u8);
    config[PCI_CAPABILITY_LIST] = 0x40;
    config[0x40] = PCI_CAP_ID_MSI;
    config[0x41] = 0x50;
    config[0x50] = PCI_CAP_ID_MSIX;
    config[0x51] = 0;

    const cap = findCap(&config, PCI_CAP_ID_MSIX);
    result.cap = cap != null and cap.? == 0x50 and
        findCap(&config, PCI_CAP_ID_MSI).? == 0x40 and
        findCap(&config, 0x12) == null;

    const cap_offset = cap orelse return result;
    const flags: u16 = @as(u16, config[cap_offset + PCI_MSIX_FLAGS]) |
        (@as(u16, config[cap_offset + PCI_MSIX_FLAGS + 1]) << 8);
    config[cap_offset + PCI_MSIX_FLAGS] = @truncate(7);
    config[cap_offset + PCI_MSIX_FLAGS + 1] = @truncate(PCI_MSIX_FLAGS_ENABLE >> 8);
    const decoded_flags: u16 = @as(u16, config[cap_offset + PCI_MSIX_FLAGS]) |
        (@as(u16, config[cap_offset + PCI_MSIX_FLAGS + 1]) << 8);
    result.size = tableSize(0x0007) == 8 and tableSize(0x07ff) == 2048 and
        tableSize(decoded_flags) == 8 and flags == 0;

    config[cap_offset + PCI_MSIX_TABLE] = 0x04;
    config[cap_offset + PCI_MSIX_TABLE + 1] = 0x20;
    const raw_table: u32 = @as(u32, config[cap_offset + PCI_MSIX_TABLE]) |
        (@as(u32, config[cap_offset + PCI_MSIX_TABLE + 1]) << 8) |
        (@as(u32, config[cap_offset + PCI_MSIX_TABLE + 2]) << 16) |
        (@as(u32, config[cap_offset + PCI_MSIX_TABLE + 3]) << 24);
    const table = decodeTable(raw_table);
    result.bar = table.bir == 4 and table.offset == 0x2000 and
        decodeTable(0x00000003).bir == 3 and decodeTable(0x00000003).offset == 0;

    result.ctrl = enabled(decoded_flags) and !maskAll(decoded_flags) and
        maskAll(decoded_flags | PCI_MSIX_FLAGS_MASKALL) and
        vectorMasked(PCI_MSIX_ENTRY_CTRL_MASKBIT) and
        !vectorMasked(0) and
        (PCI_MSIX_ENTRY_SIZE * 8 + PCI_MSIX_ENTRY_VECTOR_CTRL) == 140;

    if (result.probe and result.cap and result.size and result.bar and result.ctrl) {
        result.status = "ok";
        result.errno = 0;
    }
    return result;
}

test "pci-msix: capability constants" {
    try std.testing.expectEqual(@as(u8, 0x11), PCI_CAP_ID_MSIX);
    try std.testing.expectEqual(@as(usize, 12), PCI_CAP_MSIX_SIZEOF);
    try std.testing.expectEqual(@as(usize, 16), PCI_MSIX_ENTRY_SIZE);
    try std.testing.expectEqual(@as(u16, 0x07ff), PCI_MSIX_FLAGS_QSIZE);
}

test "pci-msix: capability walk" {
    var config: [0x60]u8 = std.mem.zeroes([0x60]u8);
    config[PCI_CAPABILITY_LIST] = 0x40;
    config[0x40] = PCI_CAP_ID_MSI;
    config[0x41] = 0x50;
    config[0x50] = PCI_CAP_ID_MSIX;
    try std.testing.expectEqual(@as(?usize, 0x40), findCap(&config, PCI_CAP_ID_MSI));
    try std.testing.expectEqual(@as(?usize, 0x50), findCap(&config, PCI_CAP_ID_MSIX));
    try std.testing.expectEqual(@as(?usize, null), findCap(&config, 0x12));
}

test "pci-msix: table size" {
    try std.testing.expectEqual(@as(usize, 1), tableSize(0));
    try std.testing.expectEqual(@as(usize, 8), tableSize(7));
    try std.testing.expectEqual(@as(usize, 2048), tableSize(0x07ff));
}

test "pci-msix: table and control decode" {
    const table = decodeTable(0x00002004);
    try std.testing.expectEqual(@as(u32, 4), table.bir);
    try std.testing.expectEqual(@as(u32, 0x2000), table.offset);
    try std.testing.expect(enabled(PCI_MSIX_FLAGS_ENABLE));
    try std.testing.expect(maskAll(PCI_MSIX_FLAGS_MASKALL));
    try std.testing.expect(vectorMasked(PCI_MSIX_ENTRY_CTRL_MASKBIT));
}

test "pci-msix: boot probe" {
    const p = probe();
    try std.testing.expectEqualStrings("ok", p.status);
    try std.testing.expect(p.probe and p.cap and p.size and p.bar and p.ctrl);
    try std.testing.expectEqual(@as(u8, 0), p.errno);
}
