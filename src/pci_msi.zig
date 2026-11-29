//! Порт минимального среза PCI MSI (Linux 7.3 include/uapi/linux/pci_regs.h,
//! arch/x86/include/asm/msi.h, drivers/pci/msi/msi.c). Чистая логика:
//! capability 0x05, message control (qmask/qsize/64bit/maskbit), адрес
//! 0xFEE00000 + destination и data message (vector/delivery/polarity/trigger).
//! Boot-проба работает на синтетическом конфиге, без реального MMIO.
//! GPL-2.0-or-later.

const std = @import("std");

pub const PCI_CAP_ID_MSI: u8 = 0x05;
pub const PCI_MSI_FLAGS: usize = 0x02;
pub const PCI_MSI_FLAGS_ENABLE: u16 = 0x0001;
pub const PCI_MSI_FLAGS_QMASK: u16 = 0x000e;
pub const PCI_MSI_FLAGS_QSIZE: u16 = 0x0070;
pub const PCI_MSI_FLAGS_64BIT: u16 = 0x0080;
pub const PCI_MSI_FLAGS_MASKBIT: u16 = 0x0100;

pub const PCI_MSI_ADDRESS_LO: usize = 0x04;
pub const PCI_MSI_ADDRESS_HI: usize = 0x08;
pub const PCI_MSI_DATA_32: usize = 0x08;
pub const PCI_MSI_DATA_64: usize = 0x0c;

pub const X86_MSI_BASE_ADDRESS_LOW: u32 = 0xfee;
pub const X86_MSI_BASE_ADDRESS_HIGH: u32 = 0;

pub const Message = struct {
    address_lo: u32,
    address_hi: u32,
    data: u16,
};

pub fn maxVectors(flags: u16) u4 {
    return @truncate((flags & PCI_MSI_FLAGS_QMASK) >> 1);
}

pub fn vectorCount(flags: u16) u4 {
    return @truncate((flags & PCI_MSI_FLAGS_QSIZE) >> 4);
}

pub fn is64Bit(flags: u16) bool {
    return (flags & PCI_MSI_FLAGS_64BIT) != 0;
}

pub fn maskBitCapable(flags: u16) bool {
    return (flags & PCI_MSI_FLAGS_MASKBIT) != 0;
}

pub fn enabled(flags: u16) bool {
    return (flags & PCI_MSI_FLAGS_ENABLE) != 0;
}

pub fn addressLo(dest: u8, logical: bool) u32 {
    return (X86_MSI_BASE_ADDRESS_LOW << 20) |
        (@as(u32, dest) << 12) |
        (if (logical) @as(u32, 1) << 2 else 0);
}

pub fn messageData(vector: u8, delivery_mode: u3, logical: bool, active_low: bool, level: bool) u16 {
    var data: u16 = vector;
    data |= @as(u16, delivery_mode) << 8;
    if (logical) data |= @as(u16, 1) << 11;
    if (active_low) data |= @as(u16, 1) << 14;
    if (level) data |= @as(u16, 1) << 15;
    return data;
}

pub fn makeMessage(dest: u8, vector: u8, is_64: bool) Message {
    return .{
        .address_lo = addressLo(dest, false),
        .address_hi = if (is_64) X86_MSI_BASE_ADDRESS_HIGH else 0,
        .data = messageData(vector, 0, false, false, false),
    };
}

pub fn getLe16(config: []const u8, at: usize) u16 {
    return @as(u16, config[at]) | (@as(u16, config[at + 1]) << 8);
}

pub fn getLe32(config: []const u8, at: usize) u32 {
    return @as(u32, config[at]) |
        (@as(u32, config[at + 1]) << 8) |
        (@as(u32, config[at + 2]) << 16) |
        (@as(u32, config[at + 3]) << 24);
}

pub fn messageFromConfig(config: []const u8, cap: usize) Message {
    const flags = getLe16(config, cap + PCI_MSI_FLAGS);
    const data_at = if (is64Bit(flags)) PCI_MSI_DATA_64 else PCI_MSI_DATA_32;
    return .{
        .address_lo = getLe32(config, cap + PCI_MSI_ADDRESS_LO),
        .address_hi = if (is64Bit(flags)) getLe32(config, cap + PCI_MSI_ADDRESS_HI) else 0,
        .data = getLe16(config, cap + data_at),
    };
}

pub const Probe = struct {
    status: []const u8 = "failed",
    probe: bool = false,
    flags: bool = false,
    addr: bool = false,
    data: bool = false,
    msg: bool = false,
    errno: u8 = 1,
};

pub fn probe() Probe {
    var result = Probe{};
    result.probe = PCI_CAP_ID_MSI == 0x05 and PCI_MSI_FLAGS == 0x02 and
        PCI_MSI_FLAGS_ENABLE == 1 and PCI_MSI_FLAGS_QMASK == 0x0e and
        PCI_MSI_FLAGS_QSIZE == 0x70 and PCI_MSI_FLAGS_64BIT == 0x80 and
        PCI_MSI_FLAGS_MASKBIT == 0x100 and PCI_MSI_ADDRESS_LO == 0x04 and
        PCI_MSI_DATA_32 == 0x08 and PCI_MSI_DATA_64 == 0x0c and
        X86_MSI_BASE_ADDRESS_LOW == 0xfee;

    const flags: u16 = PCI_MSI_FLAGS_ENABLE | (4 << 1) | (4 << 4) |
        PCI_MSI_FLAGS_64BIT | PCI_MSI_FLAGS_MASKBIT;
    result.flags = enabled(flags) and maxVectors(flags) == 4 and
        vectorCount(flags) == 4 and is64Bit(flags) and maskBitCapable(flags) and
        maxVectors(0) == 0 and !is64Bit(0) and !maskBitCapable(0) and !enabled(0);

    result.addr = addressLo(7, false) == 0xfee0_7000 and
        addressLo(7, true) == 0xfee0_7004 and
        (addressLo(0, false) & 0xfff) == 0;

    const data = messageData(0x62, 0, false, false, false);
    result.data = data == 0x0062 and
        messageData(0x62, 1, false, false, false) == 0x0162 and
        messageData(0x62, 0, true, false, false) == 0x0862 and
        messageData(0x62, 0, false, true, false) == 0x4062 and
        messageData(0x62, 0, false, false, true) == 0x8062;

    var config: [0x20]u8 = std.mem.zeroes([0x20]u8);
    const cap: usize = 0x10;
    config[cap] = PCI_CAP_ID_MSI;
    config[cap + PCI_MSI_FLAGS] = @truncate(flags);
    config[cap + PCI_MSI_FLAGS + 1] = @truncate(flags >> 8);
    const msg = makeMessage(7, 0x62, true);
    config[cap + PCI_MSI_ADDRESS_LO] = @truncate(msg.address_lo);
    config[cap + PCI_MSI_ADDRESS_LO + 1] = @truncate(msg.address_lo >> 8);
    config[cap + PCI_MSI_ADDRESS_LO + 2] = @truncate(msg.address_lo >> 16);
    config[cap + PCI_MSI_ADDRESS_LO + 3] = @truncate(msg.address_lo >> 24);
    config[cap + PCI_MSI_ADDRESS_HI] = @truncate(msg.address_hi);
    config[cap + PCI_MSI_DATA_64] = @truncate(msg.data);
    config[cap + PCI_MSI_DATA_64 + 1] = @truncate(msg.data >> 8);
    const decoded = messageFromConfig(&config, cap);
    result.msg = decoded.address_lo == 0xfee0_7000 and decoded.address_hi == 0 and
        decoded.data == 0x0062;

    if (result.probe and result.flags and result.addr and result.data and result.msg) {
        result.status = "ok";
        result.errno = 0;
    }
    return result;
}

test "pci-msi: capability constants" {
    try std.testing.expectEqual(@as(u8, 0x05), PCI_CAP_ID_MSI);
    try std.testing.expectEqual(@as(u16, 0x0001), PCI_MSI_FLAGS_ENABLE);
    try std.testing.expectEqual(@as(u16, 0x0080), PCI_MSI_FLAGS_64BIT);
    try std.testing.expectEqual(@as(u32, 0xfee), X86_MSI_BASE_ADDRESS_LOW);
}

test "pci-msi: message control decode" {
    const flags: u16 = PCI_MSI_FLAGS_ENABLE | (4 << 1) | (4 << 4) | PCI_MSI_FLAGS_64BIT;
    try std.testing.expect(enabled(flags));
    try std.testing.expectEqual(@as(u4, 4), maxVectors(flags));
    try std.testing.expectEqual(@as(u4, 4), vectorCount(flags));
    try std.testing.expect(is64Bit(flags));
    try std.testing.expect(!maskBitCapable(flags));
}

test "pci-msi: address and data" {
    try std.testing.expectEqual(@as(u32, 0xfee0_7000), addressLo(7, false));
    try std.testing.expectEqual(@as(u16, 0x0062), messageData(0x62, 0, false, false, false));
    try std.testing.expectEqual(@as(u16, 0x8062), messageData(0x62, 0, false, false, true));
}

test "pci-msi: config message decode" {
    var config: [0x20]u8 = std.mem.zeroes([0x20]u8);
    const cap: usize = 0x10;
    config[cap + PCI_MSI_FLAGS] = @truncate(PCI_MSI_FLAGS_64BIT);
    config[cap + PCI_MSI_ADDRESS_LO + 2] = 0xe0;
    config[cap + PCI_MSI_ADDRESS_LO + 3] = 0xfe;
    config[cap + PCI_MSI_DATA_64] = 0x62;
    const msg = messageFromConfig(&config, cap);
    try std.testing.expectEqual(@as(u32, 0xfee0_0000), msg.address_lo);
    try std.testing.expectEqual(@as(u16, 0x0062), msg.data);
}

test "pci-msi: boot probe" {
    const p = probe();
    try std.testing.expectEqualStrings("ok", p.status);
    try std.testing.expect(p.probe and p.flags and p.addr and p.data and p.msg);
    try std.testing.expectEqual(@as(u8, 0), p.errno);
}
