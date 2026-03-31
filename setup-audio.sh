# 更新build.zig文件
cat > audio_capture_mac/build.zig << 'EOF'
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    
    const exe = b.addExecutable(.{
        .name = "audio_capture",
        .target = target,
        .optimize = optimize,
    });
    
    // 添加源代码文件
    exe.addCSourceFile(.{
        .file = .{ .path = "src/main.zig" },
        .flags = &[_][]const u8{},
    });
    
    exe.addCSourceFile(.{
        .file = .{ .path = "src/audio/coreaudio.zig" },
        .flags = &[_][]const u8{},
    });
    
    exe.addCSourceFile(.{
        .file = .{ .path = "src/file/writer.zig" },
        .flags = &[_][]const u8{},
    });
    
    exe.addCSourceFile(.{
        .file = .{ .path = "src/network/udp.zig" },
        .flags = &[_][]const u8{},
    });
    
    exe.linkLibC();
    
    // macOS框架链接
    exe.linkSystemLibrary2("CoreFoundation", .{});
    exe.linkSystemLibrary2("CoreAudio", .{});
    exe.linkSystemLibrary2("AudioToolbox", .{});
    
    b.installArtifact(exe);
    
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    
    if (b.args) |args| {
        run_cmd.addArgs(args);
    }
    
    const run_step = b.step("run", "运行音频采集程序");
    run_step.dependOn(&run_cmd.step);
    
    const test_step = b.step("test", "运行测试");
    const tests = b.addTest(.{
        .root_source_file = .{ .path = "src/main.zig" },
        .target = target,
        .optimize = optimize,
    });
    test_step.dependOn(&tests.step);
}
EOF

# 更新main.zig添加模块导入
cat > audio_capture_mac/src/main.zig << 'EOF'
const std = @import("std");
const fs = std.fs;
const os = std.os;
const time = std.time;

// 导入模块
const Audio = @import("audio/coreaudio.zig");
const FileWriter = @import("file/writer.zig");
const Network = @import("network/udp.zig");

const Config = struct {
    sample_rate: u32 = 8000,
    channels: u16 = 1,
    bits_per_sample: u16 = 16,
    save_path: []const u8 = "./data/voice/",
    udp_target: ?[]const u8 = null,
    udp_port: u16 = 9000,
    max_file_duration: u64 = 3600,
    max_file_size_mb: u64 = 50,
};

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const config = try loadConfig(allocator);
    defer if (config.udp_target) |target| allocator.free(target);
    defer allocator.free(config.save_path);

    std.debug.print("音频采集器启动\n", .{});
    std.debug.print("采样率: {} Hz\n", .{config.sample_rate});
    std.debug.print("保存路径: {s}\n", .{config.save_path});
    if (config.udp_target) |target| {
        std.debug.print("UDP目标: {s}:{}\n", .{target, config.udp_port});
    }

    try fs.cwd().makePath(config.save_path);

    var audio_input = try Audio.Input.init(.{
        .sample_rate = config.sample_rate,
        .channels = config.channels,
        .allocator = allocator,
    });
    defer audio_input.deinit();

    var file_writer = try FileWriter.init(.{
        .save_path = config.save_path,
        .sample_rate = config.sample_rate,
        .channels = config.channels,
        .bits_per_sample = config.bits_per_sample,
        .max_duration = config.max_file_duration,
        .max_size_mb = config.max_file_size_mb,
        .allocator = allocator,
    });
    defer file_writer.deinit();

    var udp_sender: ?Network.UDPSender = null;
    if (config.udp_target) |target| {
        udp_sender = try Network.UDPSender.init(target, config.udp_port, allocator);
    }
    defer if (udp_sender) |*sender| sender.deinit();

    std.debug.print("开始音频采集...\n", .{});
    std.debug.print("按 Ctrl+C 停止\n", .{});

    const signal_fd = try setupSignalHandler();
    defer os.close(signal_fd);

    try captureLoop(&audio_input, &file_writer, udp_sender, signal_fd, allocator);
}

fn loadConfig(allocator: std.mem.Allocator) !Config {
    const config_path = "config.json";
    
    if (fs.cwd().openFile(config_path, .{})) |file| {
        defer file.close();
        const file_size = (try file.stat()).size;
        const config_data = try allocator.alloc(u8, file_size);
        defer allocator.free(config_data);
        _ = try file.readAll(config_data);
        
        var parser = std.json.Parser.init(allocator, false);
        defer parser.deinit();
        const tree = try parser.parse(config_data);
        defer tree.deinit();
        const root = tree.root.Object;
        
        const save_path = if (root.get("save_path")) |path|
            try allocator.dupe(u8, path.String)
        else
            try allocator.dupe(u8, "./data/voice/");
            
        const udp_target = if (root.get("udp_target")) |target|
            if (target != .null) try allocator.dupe(u8, target.String) else null
        else
            null;
        
        return Config{
            .sample_rate = if (root.get("sample_rate")) |rate| @as(u32, @intCast(rate.Integer)) else 8000,
            .channels = if (root.get("channels")) |ch| @as(u16, @intCast(ch.Integer)) else 1,
            .bits_per_sample = if (root.get("bits_per_sample")) |bps| @as(u16, @intCast(bps.Integer)) else 16,
            .save_path = save_path,
            .udp_target = udp_target,
            .udp_port = if (root.get("udp_port")) |port| @as(u16, @intCast(port.Integer)) else 9000,
            .max_file_duration = if (root.get("max_file_duration")) |dur| @as(u64, @intCast(dur.Integer)) else 3600,
            .max_file_size_mb = if (root.get("max_file_size_mb")) |size| @as(u64, @intCast(size.Integer)) else 50,
        };
    } else |_| {
        return Config{
            .save_path = try allocator.dupe(u8, "./data/voice/"),
            .udp_target = null,
        };
    }
}

fn setupSignalHandler() !os.fd_t {
    var pipe: [2]os.fd_t = undefined;
    try os.pipe(&pipe, 0);
    const sa = os.Sigaction{
        .handler = .{ .handler = signalHandler },
        .mask = os.empty_sigset,
        .flags = 0,
    };
    try os.sigaction(os.SIG.INT, &sa, null);
    try os.sigaction(os.SIG.TERM, &sa, null);
    return pipe[0];
}

fn signalHandler(sig: c_int) callconv(.C) void {
    _ = sig;
}

fn captureLoop(
    audio_input: *Audio.Input,
    file_writer: *FileWriter,
    udp_sender: ?Network.UDPSender,
    signal_fd: os.fd_t,
    allocator: std.mem.Allocator,
) !void {
    const buffer_size = 4096;
    const buffer = try allocator.alloc(u8, buffer_size);
    defer allocator.free(buffer);
    
    var poll_fds = [_]os.pollfd{
        .{ .fd = signal_fd, .events = os.POLL.IN, .revents = undefined },
    };
    
    var running = true;
    while (running) {
        const events = try os.poll(&poll_fds, 0);
        if (events > 0 and (poll_fds[0].revents & os.POLL.IN) != 0) {
            var sig_buf: [1]u8 = undefined;
            _ = try os.read(signal_fd, &sig_buf);
            std.debug.print("\n收到停止信号，正在退出...\n", .{});
            running = false;
            break;
        }
        
        const bytes_read = try audio_input.read(buffer);
        if (bytes_read == 0) {
            std.time.sleep(10 * std.time.ns_per_ms);
            continue;
        }
        
        const slice = buffer[0..bytes_read];
        try file_writer.write(slice);
        
        if (udp_sender) |*sender| {
            sender.send(slice) catch |err| {
                std.debug.print("UDP发送失败: {}\n", .{err});
            };
        }
        
        const target_duration_ns = (buffer_size * std.time.ns_per_s) / 
            (audio_input.sample_rate * audio_input.channels * 2);
        std.time.sleep(target_duration_ns / 2);
    }
    std.debug.print("音频采集停止\n", .{});
}
EOF

echo "修复完成！"
echo "现在可以编译运行："
echo "cd audio_capture_mac"
echo "zig build run"



