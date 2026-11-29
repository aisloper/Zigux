//! Порт минимального среза PCI ROM (Linux 7.3 drivers/pci/rom.c,
//! include/uapi/linux/pci_regs.h). Чистая логика: ROM BAR enable/disable,
//! заголовок 0xAA55, data structure "PCIR", размер образа и обход образов.
//! Boot-проба под build-флагом работает на синтетическом образе, без реального
//! pci_iomap/ioremap.
//! GPL-2.0-or-later.

const std = @import("std");

pub const PCI_ROM_ADDRESS: usize = 0x30;
pub const PCI_ROM_ADDRESS_ENABLE: u32 = 1 << 0;
pub const PCI_ROM_ADDRESS_MASK: u32 = ~@as(u32, 0x7ff);

pub const PCI_ROM_HEADER_SIZE: usize = 0x1a;
pub const PCI_ROM_POINTER_TO_DATA_STRUCT: usize = 0x18;
pub const PCI_ROM_LAST_IMAGE_INDICATOR: usize = 0x15;
pub const PCI_ROM_LAST_IMAGE_INDICATOR_BIT: u8 = 1 << 7;
pub const PCI_ROM_IMAGE_LEN: usize = 0x10;
pub const PCI_ROM_IMAGE_SECTOR_SIZE: usize = 512;
pub const PCI_ROM_IMAGE_SIGNATURE: u16 = 0xaa55;

pub const PCI_ROM_DATA_STRUCT_SIGNATURE: u32 = 0x52494350;
pub const PCI_ROM_DATA_STRUCT_LEN: usize = 0x0a;
pub const PCI_ROM_DATA_STRUCT_MIN_LEN: usize = 0x18;

pub fn barEnable(raw: u32, start: u32) u32 {
    return (raw & PCI_ROM_ADDRESS_MASK) | start | PCI_ROM_ADDRESS_ENABLE;
}

pub fn barDisable(raw: u32) u32 {
    return raw & ~PCI_ROM_ADDRESS_ENABLE;
}

pub fn barAddress(raw: u32) u32 {
    return raw & PCI_ROM_ADDRESS_MASK;
}

pub fn getLe16(raw: []const u8) u16 {
    return @as(u16, raw[0]) | (@as(u16, raw[1]) << 8);
}

pub fn getLe32(raw: []const u8) u32 {
    return @as(u32, raw[0]) |
        (@as(u32, raw[1]) << 8) |
        (@as(u32, raw[2]) << 16) |
        (@as(u32, raw[3]) << 24);
}

pub fn headerValid(image: []const u8, at: usize, size: usize) bool {
    if (at + PCI_ROM_HEADER_SIZE > size or at + PCI_ROM_HEADER_SIZE > image.len) return false;
    if (getLe16(image[at..][0..2]) != PCI_ROM_IMAGE_SIGNATURE) return false;
    const len_sectors = getLe16(image[at + PCI_ROM_IMAGE_LEN ..][0..2]);
    const declared: usize = @as(usize, len_sectors) * PCI_ROM_IMAGE_SECTOR_SIZE;
    if (declared == 0 or at + declared > size) return false;
    const dir_at = getLe16(image[at + PCI_ROM_POINTER_TO_DATA_STRUCT ..][0..2]);
    if (dir_at == 0) return false;
    const dir = at + @as(usize, dir_at);
    if (dir + PCI_ROM_DATA_STRUCT_MIN_LEN > size or dir + PCI_ROM_DATA_STRUCT_MIN_LEN > image.len) return false;
    return getLe32(image[dir..][0..4]) == PCI_ROM_DATA_STRUCT_SIGNATURE and
        @as(usize, getLe16(image[dir + PCI_ROM_DATA_STRUCT_LEN ..][0..2])) >= PCI_ROM_DATA_STRUCT_MIN_LEN;
}

pub fn lastImage(image: []const u8, at: usize) bool {
    return (image[at + PCI_ROM_LAST_IMAGE_INDICATOR] & PCI_ROM_LAST_IMAGE_INDICATOR_BIT) != 0;
}

pub fn imageSpan(image: []const u8, at: usize) usize {
    const len_sectors = getLe16(image[at + PCI_ROM_IMAGE_LEN ..][0..2]);
    return @as(usize, len_sectors) * PCI_ROM_IMAGE_SECTOR_SIZE;
}

pub fn getRomSize(image: []const u8) ?usize {
    if (image.len < PCI_ROM_HEADER_SIZE) return null;
    if (!headerValid(image, 0, image.len)) return null;
    var at: usize = 0;
    var steps: usize = 0;
    while (steps < 32) : (steps += 1) {
        const span = imageSpan(image, at);
        if (span == 0 or at + span > image.len) return null;
        at += span;
        if (lastImage(image, at - span)) return at;
        if (at + PCI_ROM_HEADER_SIZE > image.len or !headerValid(image, at, image.len)) return null;
    }
    return null;
}

pub const Probe = struct {
    status: []const u8 = "failed",
    probe: bool = false,
    bar: bool = false,
    header: bool = false,
    dir: bool = false,
    size: bool = false,
    errno: u8 = 1,
};

pub fn probe() Probe {
    var result = Probe{};
    result.probe = PCI_ROM_ADDRESS == 0x30 and PCI_ROM_ADDRESS_ENABLE == 1 and
        PCI_ROM_HEADER_SIZE == 0x1a and PCI_ROM_IMAGE_SECTOR_SIZE == 512 and
        PCI_ROM_IMAGE_SIGNATURE == 0xaa55 and PCI_ROM_DATA_STRUCT_MIN_LEN == 0x18;

    const enabled = barEnable(0x0000_0001, 0xfeb0_0000);
    result.bar = barAddress(enabled) == 0xfeb0_0000 and
        (enabled & PCI_ROM_ADDRESS_ENABLE) != 0 and
        barDisable(enabled) == 0xfeb0_0000 and
        barAddress(barEnable(0xffff_f801, 0xfeb0_0000)) == 0xffff_f800;

    var image: [0x1000]u8 = std.mem.zeroes([0x1000]u8);
    result.header = headerValid(&image, 0, image.len) == false;

    // First image: 512 bytes, data structure at 0x40.
    image[0] = 0x55;
    image[1] = 0xaa;
    image[PCI_ROM_IMAGE_LEN] = 0x01;
    image[PCI_ROM_IMAGE_LEN + 1] = 0x00;
    image[PCI_ROM_POINTER_TO_DATA_STRUCT] = 0x40;
    image[0x40] = 0x50;
    image[0x41] = 0x43;
    image[0x42] = 0x49;
    image[0x43] = 0x52;
    image[0x40 + PCI_ROM_DATA_STRUCT_LEN] = 0x18;

    result.header = headerValid(&image, 0, image.len);
    result.dir = getLe32(image[0x40..][0..4]) == PCI_ROM_DATA_STRUCT_SIGNATURE and
        @as(usize, getLe16(image[0x40 + PCI_ROM_DATA_STRUCT_LEN ..][0..2])) == PCI_ROM_DATA_STRUCT_MIN_LEN;

    // Second, last image: another 512 bytes.
    const second = 0x200;
    image[second] = 0x55;
    image[second + 1] = 0xaa;
    image[second + PCI_ROM_IMAGE_LEN] = 0x01;
    image[second + PCI_ROM_POINTER_TO_DATA_STRUCT] = 0x40;
    image[second + 0x40] = 0x50;
    image[second + 0x41] = 0x43;
    image[second + 0x42] = 0x49;
    image[second + 0x43] = 0x52;
    image[second + 0x40 + PCI_ROM_DATA_STRUCT_LEN] = 0x18;
    image[second + PCI_ROM_LAST_IMAGE_INDICATOR] = PCI_ROM_LAST_IMAGE_INDICATOR_BIT;

    result.size = getRomSize(&image) == 0x400 and
        getRomSize(image[0..0x200]) == null and
        getRomSize(image[0..0x100]) == null;

    if (result.probe and result.bar and result.header and result.dir and result.size) {
        result.status = "ok";
        result.errno = 0;
    }
    return result;
}

test "pci-rom: BAR constants" {
    try std.testing.expectEqual(@as(usize, 0x30), PCI_ROM_ADDRESS);
    try std.testing.expectEqual(@as(u32, 1), PCI_ROM_ADDRESS_ENABLE);
    try std.testing.expectEqual(@as(u32, 0xffff_f800), PCI_ROM_ADDRESS_MASK);
}

test "pci-rom: BAR enable and disable" {
    const enabled = barEnable(0x1, 0xfeb0_0000);
    try std.testing.expectEqual(@as(u32, 0xfeb0_0000), barAddress(enabled));
    try std.testing.expect((enabled & PCI_ROM_ADDRESS_ENABLE) != 0);
    try std.testing.expectEqual(@as(u32, 0xfeb0_0000), barDisable(enabled));
}

test "pci-rom: signature and data structure" {
    try std.testing.expectEqual(@as(u16, 0xaa55), PCI_ROM_IMAGE_SIGNATURE);
    try std.testing.expectEqual(@as(u32, 0x52494350), PCI_ROM_DATA_STRUCT_SIGNATURE);
    try std.testing.expectEqual(@as(usize, 0x18), PCI_ROM_DATA_STRUCT_MIN_LEN);
}

test "pci-rom: image span and last indicator" {
    var image: [0x400]u8 = std.mem.zeroes([0x400]u8);
    image[PCI_ROM_IMAGE_LEN] = 2;
    try std.testing.expectEqual(@as(usize, 0x400), imageSpan(&image, 0));
    image[PCI_ROM_LAST_IMAGE_INDICATOR] = PCI_ROM_LAST_IMAGE_INDICATOR_BIT;
    try std.testing.expect(lastImage(&image, 0));
}

test "pci-rom: boot probe" {
    const p = probe();
    try std.testing.expectEqualStrings("ok", p.status);
    try std.testing.expect(p.probe and p.bar and p.header and p.dir and p.size);
    try std.testing.expectEqual(@as(u8, 0), p.errno);
}
