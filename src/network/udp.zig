const std = @import("std");
const net = std.net;
const posix = std.posix;

pub const UDPSender = struct {
    socket: net.Stream,
    address: net.Address,
    allocator: std.mem.Allocator,
    packet_count: u64 = 0,
    total_bytes: u64 = 0,
    
    const Self = @This();
    
    pub fn init(target: []const u8, port: u16, allocator: std.mem.Allocator) !Self {
        std.debug.print("初始化UDP发送器: {s}:{}\n", .{target, port});
        
        const address = try net.Address.parseIp(target, port);
        const fd = try posix.socket(address.any.family, posix.SOCK.DGRAM, posix.IPPROTO.UDP);
        errdefer posix.close(fd);
        
        try posix.connect(fd, &address.any, address.getOsSockLen());
        
        return Self{
            .socket = .{ .handle = fd },
            .address = address,
            .allocator = allocator,
            .packet_count = 0,
            .total_bytes = 0,
        };
    }
    
    pub fn deinit(self: *Self) void {
        self.socket.close();
        std.debug.print("UDP发送器关闭\n", .{});
    }
    
    pub fn send(self: *Self, data: []const u8) !void {
        const bytes_sent = try self.socket.write(data);
        if (bytes_sent != data.len) {
            std.debug.print("UDP发送不完整: {}/{} 字节\n", .{bytes_sent, data.len});
        }
        
        self.packet_count += 1;
        self.total_bytes += bytes_sent;
        
        if (self.packet_count % 100 == 0) {
            const kb_sent = self.total_bytes / 1024;
            std.debug.print("UDP已发送: {} 包, {} KB\n", .{self.packet_count, kb_sent});
        }
    }
};
