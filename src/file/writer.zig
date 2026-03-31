const std = @import("std");
const fs = std.fs;
const time = std.time;

const lame = @cImport({
    @cInclude("lame/lame.h");
    @cInclude("time.h");
});

pub const FileWriter = struct {
    save_path: []const u8,
    sample_rate: u32,
    channels: u16,
    bits_per_sample: u16,
    max_duration: u64,
    max_size_mb: u64,
    allocator: std.mem.Allocator,
    
    current_file: ?fs.File,
    file_start_time: i64,
    bytes_written: u64,
    file_index: u32,
    file_count: u32 = 0,
    
    lame_handle: ?*lame.lame_global_flags,
    mp3_buffer: []u8,
    
    const Self = @This();
    
    pub const InitOptions = struct {
        save_path: []const u8,
        sample_rate: u32,
        channels: u16,
        bits_per_sample: u16,
        max_duration: u64,
        max_size_mb: u64,
        allocator: std.mem.Allocator,
    };
    
    pub fn init(options: InitOptions) !Self {
        std.debug.print("初始化文件写入器 (MP3模式)\n", .{});
        std.debug.print("保存路径: {s}\n", .{options.save_path});
        std.debug.print("最大文件时长: {}秒\n", .{options.max_duration});
        std.debug.print("最大文件大小: {}MB\n", .{options.max_size_mb});
        
        const gfp = lame.lame_init() orelse return error.LameInitFailed;
        _ = lame.lame_set_in_samplerate(gfp, @intCast(options.sample_rate));
        _ = lame.lame_set_num_channels(gfp, @intCast(options.channels));
        _ = lame.lame_set_brate(gfp, 128); // 128kbps
        _ = lame.lame_set_quality(gfp, 5); // 5 is medium, 2 is high
        
        if (lame.lame_init_params(gfp) < 0) {
            _ = lame.lame_close(gfp);
            return error.LameParamInitFailed;
        }

        // MP3 buffer size estimation: 1.25 * num_samples + 7200
        const mp3_buffer_size = 32768; // Sufficient for 4096 bytes of PCM
        const mp3_buffer = try options.allocator.alloc(u8, mp3_buffer_size);

        return Self{
            .save_path = options.save_path,
            .sample_rate = options.sample_rate,
            .channels = options.channels,
            .bits_per_sample = options.bits_per_sample,
            .max_duration = options.max_duration,
            .max_size_mb = options.max_size_mb * 1024 * 1024,
            .allocator = options.allocator,
            .current_file = null,
            .file_start_time = 0,
            .bytes_written = 0,
            .file_index = 0,
            .lame_handle = gfp,
            .mp3_buffer = mp3_buffer,
        };
    }
    
    pub fn deinit(self: *Self) void {
        if (self.current_file) |*file| {
            // Flush LAME buffer before closing
            if (self.lame_handle) |gfp| {
                const mp3_bytes = lame.lame_encode_flush(gfp, self.mp3_buffer.ptr, @intCast(self.mp3_buffer.len));
                if (mp3_bytes > 0) {
                    _ = file.write(self.mp3_buffer[0..@intCast(mp3_bytes)]) catch {};
                }
            }
            file.close();
            std.debug.print("关闭当前文件\n", .{});
        }
        if (self.lame_handle) |gfp| {
            _ = lame.lame_close(gfp);
        }
        self.allocator.free(self.mp3_buffer);
        std.debug.print("总共写入 {} 个文件\n", .{self.file_count});
    }
    
    pub fn write(self: *Self, data: []const u8) !void {
        const now = time.timestamp();
        
        if (self.current_file == null or 
            self.shouldCreateNewFile(now)) {
            try self.createNewFile(now);
        }
        
        if (self.current_file) |*file| {
            // Encode to MP3
            const pcm_samples = @divTrunc(data.len, @as(usize, 2 * self.channels));
            const pcm_data = @as([*]const i16, @ptrCast(@alignCast(data.ptr)));
            
            const mp3_bytes = if (self.channels == 2)
                lame.lame_encode_buffer_interleaved(self.lame_handle.?, @as([*]i16, @ptrFromInt(@intFromPtr(pcm_data))), @intCast(pcm_samples), self.mp3_buffer.ptr, @intCast(self.mp3_buffer.len))
            else
                lame.lame_encode_buffer(self.lame_handle.?, pcm_data, pcm_data, @intCast(pcm_samples), self.mp3_buffer.ptr, @intCast(self.mp3_buffer.len));

            if (mp3_bytes < 0) {
                return error.LameEncodingFailed;
            }

            const mp3_slice = self.mp3_buffer[0..@intCast(mp3_bytes)];
            const bytes_written = try file.write(mp3_slice);
            self.bytes_written += bytes_written;
            
            if (self.bytes_written % (1024 * 1024) == 0) {
                const mb_written = self.bytes_written / (1024 * 1024);
                std.debug.print("当前文件已写入: {} MB\n", .{mb_written});
            }
            
            if (bytes_written != mp3_slice.len) {
                return error.WriteIncomplete;
            }
        }
    }
    
    fn shouldCreateNewFile(self: *Self, now: i64) bool {
        if (now - self.file_start_time >= self.max_duration) {
            std.debug.print("达到最大时长，创建新文件\n", .{});
            return true;
        }
        
        if (self.bytes_written >= self.max_size_mb) {
            std.debug.print("达到最大大小，创建新文件\n", .{});
            return true;
        }
        
        return false;
    }




    fn formatTimestampUtcPlus8(buf: []u8, ts: i64) ![]const u8 {
        if (ts < 0) return error.InvalidTimestamp;

        const ts_u64: u64 = @intCast(ts);
        const ts_plus_8 = ts_u64 + 8 * 60 * 60;

        const epoch = std.time.epoch.EpochSeconds{ .secs = ts_plus_8 };
        const epoch_day = epoch.getEpochDay();
        const year_day = epoch_day.calculateYearDay();
        const month_day = year_day.calculateMonthDay();
        const day_seconds = epoch.getDaySeconds();

        return std.fmt.bufPrint(
            buf,
            "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}-{d:0>2}-{d:0>2}",
            .{
                year_day.year,
                month_day.month.numeric(),
                month_day.day_index + 1,
                day_seconds.getHoursIntoDay(),
                day_seconds.getMinutesIntoHour(),
                day_seconds.getSecondsIntoMinute(),
            },
        );
    }








    
    fn createNewFile(self: *Self, timestamp: i64) !void {
        if (self.current_file) |*file| {
            // Flush LAME buffer before closing
            if (self.lame_handle) |gfp| {
                const mp3_bytes = lame.lame_encode_flush(gfp, self.mp3_buffer.ptr, @intCast(self.mp3_buffer.len));
                if (mp3_bytes > 0) {
                    _ = file.write(self.mp3_buffer[0..@intCast(mp3_bytes)]) catch {};
                }
            }
            file.close();
            std.debug.print("关闭旧文件\n", .{});
        }
        
        var name_buffer: [256]u8 = undefined;
        var time_buf: [32]u8 = undefined;
        const time_str = try formatTimestampUtcPlus8(&time_buf, timestamp);



        const filename = try std.fmt.bufPrint(
            &name_buffer,
            "voice-{s}.mp3",
            .{ time_str }
        );
                
        var path_buffer: [512]u8 = undefined;
        const full_path = try std.fmt.bufPrint(
            &path_buffer,
            "{s}{s}",
            .{ self.save_path, filename }
        );
        
        self.current_file = try fs.cwd().createFile(full_path, .{});
        self.file_start_time = timestamp;
        self.bytes_written = 0;
        self.file_index += 1;
        self.file_count += 1;
        
        std.debug.print("创建新文件: {s}\n", .{full_path});
    }
    
    
    pub fn cleanupOldFiles(self: *Self, max_age_days: u32) !void {
        var dir = fs.cwd().openIterableDir(self.save_path, .{}) catch {
            std.debug.print("无法打开目录: {s}\n", .{self.save_path});
            return;
        };
        defer dir.close();
        
        var iter = dir.iterate();
        const now = time.timestamp();
        const max_age = @as(i64, @intCast(max_age_days)) * 24 * 3600;
        var deleted_count: u32 = 0;
        
        while (try iter.next()) |entry| {
            const file_path = try fs.path.join(self.allocator, &.{self.save_path, entry.name});
            defer self.allocator.free(file_path);
            
            const stat = fs.cwd().statFile(file_path) catch continue;
            const file_age = now - @divTrunc(stat.mtime, std.time.ns_per_s);
            
            if (file_age > max_age) {
                fs.cwd().deleteFile(file_path) catch |err| {
                    std.debug.print("删除文件失败 {s}: {}\n", .{file_path, err});
                    continue;
                };
                deleted_count += 1;
            }
        }
        
        if (deleted_count > 0) {
            std.debug.print("清理了 {} 个旧文件\n", .{deleted_count});
        }
    }
};
