const std = @import("std");
const fs = std.fs;
const posix = std.posix;
const time = std.time;

// 导入模块
const Audio = @import("audio/coreaudio.zig");
const FileWriter = @import("file/writer.zig").FileWriter;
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

    var audio_input = try Audio.Input.create(.{
        .sample_rate = config.sample_rate,
        .channels = config.channels,
        .allocator = allocator,
    });
    defer audio_input.destroy();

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

    // var udp_sender: ?Network.UDPSender = null;
    // if (config.udp_target) |target| {
    //     udp_sender = try Network.UDPSender.init(target, config.udp_port, allocator);
    // }
    // defer if (udp_sender) |*sender| sender.deinit();

    std.debug.print("开始音频采集...\n", .{});
    std.debug.print("按 Ctrl+C 停止\n", .{});

    const signal_fd = try setupSignalHandler();
    defer posix.close(signal_fd);

    try audio_input.start();
    try captureLoop(audio_input, &file_writer, null, signal_fd, allocator);
}

fn loadConfig(allocator: std.mem.Allocator) !Config {
    const config_path = "config.json";
    
    const file = fs.cwd().openFile(config_path, .{}) catch |err| switch (err) {
        error.FileNotFound => return Config{
            .save_path = try allocator.dupe(u8, "./data/voice/"),
            .udp_target = null,
        },
        else => return err,
    };
    defer file.close();

    const config_data = try file.readToEndAlloc(allocator, 1024 * 1024);
    defer allocator.free(config_data);

    const parsed = std.json.parseFromSlice(Config, allocator, config_data, .{ .ignore_unknown_fields = true }) catch |err| {
        std.debug.print("解析配置文件失败: {s}, 使用默认配置\n", .{@errorName(err)});
        return Config{
            .save_path = try allocator.dupe(u8, "./data/voice/"),
            .udp_target = null,
        };
    };
    defer parsed.deinit();

    // 复制需要保留的动态分配内存
    return Config{
        .sample_rate = parsed.value.sample_rate,
        .channels = parsed.value.channels,
        .bits_per_sample = parsed.value.bits_per_sample,
        .save_path = try allocator.dupe(u8, parsed.value.save_path),
        .udp_target = if (parsed.value.udp_target) |target| try allocator.dupe(u8, target) else null,
        .udp_port = parsed.value.udp_port,
        .max_file_duration = parsed.value.max_file_duration,
        .max_file_size_mb = parsed.value.max_file_size_mb,
    };
}

var global_signal_pipe_write: ?posix.fd_t = null;

fn setupSignalHandler() !posix.fd_t {
    const pipe = try posix.pipe();
    global_signal_pipe_write = pipe[1];
    
    const sa = posix.Sigaction{
        .handler = .{ .handler = signalHandler },
        .mask = posix.sigemptyset(),
        .flags = 0,
    };
    posix.sigaction(posix.SIG.INT, &sa, null);
    posix.sigaction(posix.SIG.TERM, &sa, null);
    return pipe[0];
}

fn signalHandler(sig: c_int) callconv(.c) void {
    _ = sig;
    if (global_signal_pipe_write) |fd| {
        _ = posix.write(fd, "!") catch {};
    }
}

fn captureLoop(
    audio_input: *Audio.Input,
    file_writer: *FileWriter,
    udp_sender: ?*Network.UDPSender,
    signal_fd: posix.fd_t,
    allocator: std.mem.Allocator,
) !void {
    const buffer_size = 4096;
    const buffer = try allocator.alloc(u8, buffer_size);
    defer allocator.free(buffer);
    
    var poll_fds = [_]posix.pollfd{
        .{ .fd = signal_fd, .events = posix.POLL.IN, .revents = undefined },
    };
    
    var running = true;
    while (running) {
        const events = try posix.poll(&poll_fds, 0);
        if (events > 0 and (poll_fds[0].revents & posix.POLL.IN) != 0) {
            var sig_buf: [1]u8 = undefined;
            _ = try posix.read(signal_fd, &sig_buf);
            std.debug.print("\n收到停止信号，正在退出...\n", .{});
            running = false;
            break;
        }
        
        const bytes_read = try audio_input.read(buffer);
        if (bytes_read == 0) {
            std.Thread.sleep(10 * std.time.ns_per_ms);
            continue;
        }
        
        const slice = buffer[0..bytes_read];
        try file_writer.write(slice);
        
        if (udp_sender) |sender| {
            sender.send(slice) catch |err| {
                std.debug.print("UDP发送失败: {}\n", .{err});
            };
        }
        
        const target_duration_ns = (@as(u64, buffer_size) * std.time.ns_per_s) / 
            (audio_input.sample_rate * audio_input.channels * 2);
        std.Thread.sleep(target_duration_ns / 2);
    }
    std.debug.print("音频采集停止\n", .{});
}
