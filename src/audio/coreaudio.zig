const std = @import("std");

const c = @cImport({
    @cInclude("AudioToolbox/AudioToolbox.h");
    @cInclude("CoreAudio/CoreAudioTypes.h");
});

pub const AudioError = error{
    InitializationFailed,
    StartFailed,
    StopFailed,
};

pub const AudioFormat = enum {
    pcm_i16,
};

pub const Input = struct {
    sample_rate: u32,
    channels: u16,
    format: AudioFormat,
    allocator: std.mem.Allocator,
    is_running: bool,
    
    queue: c.AudioQueueRef,
    buffers: [3]c.AudioQueueBufferRef,
    
    // 线程安全队列，用于存储填充好的缓冲区数据
    data_buffer: []u8,
    head: usize = 0,
    tail: usize = 0,
    mutex: std.Thread.Mutex,

    const Self = @This();
    
    pub const InitOptions = struct {
        sample_rate: u32 = 8000,
        channels: u16 = 1,
        format: AudioFormat = .pcm_i16,
        allocator: std.mem.Allocator,
    };
    
    pub fn create(options: InitOptions) !*Self {
        const self = try options.allocator.create(Self);
        errdefer options.allocator.destroy(self);

        const buffer_len = 1024 * 1024; // 1MB circular buffer
        const data_buffer = try options.allocator.alloc(u8, buffer_len);
        errdefer options.allocator.free(data_buffer);

        self.* = Self{
            .sample_rate = options.sample_rate,
            .channels = options.channels,
            .format = options.format,
            .allocator = options.allocator,
            .is_running = false,
            .queue = undefined,
            .buffers = undefined,
            .data_buffer = data_buffer,
            .head = 0,
            .tail = 0,
            .mutex = .{},
        };

        var audio_format = c.AudioStreamBasicDescription{
            .mSampleRate = @as(f64, @floatFromInt(options.sample_rate)),
            .mFormatID = c.kAudioFormatLinearPCM,
            .mFormatFlags = c.kLinearPCMFormatFlagIsSignedInteger | c.kLinearPCMFormatFlagIsPacked,
            .mBytesPerPacket = @as(u32, options.channels) * 2,
            .mFramesPerPacket = 1,
            .mBytesPerFrame = @as(u32, options.channels) * 2,
            .mChannelsPerFrame = options.channels,
            .mBitsPerChannel = 16,
            .mReserved = 0,
        };

        const status = c.AudioQueueNewInput(
            &audio_format,
            inputCallback,
            self, // 现在传递的是堆上的稳定指针
            null,
            null,
            0,
            &self.queue,
        );

        if (status != 0) return error.InitializationFailed;

        // 分配并入队缓冲区
        const buffer_size: u32 = 4096;
        for (0..3) |i| {
            _ = c.AudioQueueAllocateBuffer(self.queue, buffer_size, &self.buffers[i]);
            _ = c.AudioQueueEnqueueBuffer(self.queue, self.buffers[i], 0, null);
        }

        return self;
    }
    
    pub fn destroy(self: *Self) void {
        _ = self.stop() catch {};
        _ = c.AudioQueueDispose(self.queue, 1);
        self.allocator.free(self.data_buffer);
        const allocator = self.allocator;
        allocator.destroy(self);
        std.debug.print("音频输入已释放\n", .{});
    }
    
    pub fn start(self: *Self) !void {
        if (!self.is_running) {
            const status = c.AudioQueueStart(self.queue, null);
            if (status != 0) return error.StartFailed;
            self.is_running = true;
            std.debug.print("开始音频采集 (CoreAudio)\n", .{});
        }
    }
    
    pub fn stop(self: *Self) !void {
        if (self.is_running) {
            const status = c.AudioQueueStop(self.queue, 1);
            if (status != 0) return error.StopFailed;
            self.is_running = false;
            std.debug.print("停止音频采集\n", .{});
        }
    }
    
    pub fn read(self: *Self, buffer: []u8) !usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        
        var bytes_read: usize = 0;
        while (bytes_read < buffer.len and self.head != self.tail) {
            buffer[bytes_read] = self.data_buffer[self.head];
            self.head = (self.head + 1) % self.data_buffer.len;
            bytes_read += 1;
        }
        
        return bytes_read;
    }

    fn inputCallback(
        user_data: ?*anyopaque,
        queue: c.AudioQueueRef,
        buffer: c.AudioQueueBufferRef,
        start_time: ?*const c.AudioTimeStamp,
        num_packets: u32,
        packet_desc: ?*const c.AudioStreamPacketDescription,
    ) callconv(.c) void {
        _ = start_time;
        _ = packet_desc;
        const self = @as(*Self, @ptrCast(@alignCast(user_data.?)));
        
        if (num_packets > 0) {
            const data = @as([*]u8, @ptrCast(buffer.*.mAudioData))[0..buffer.*.mAudioDataByteSize];
            
            self.mutex.lock();
            for (data) |b| {
                const next_tail = (self.tail + 1) % self.data_buffer.len;
                if (next_tail != self.head) {
                    self.data_buffer[self.tail] = b;
                    self.tail = next_tail;
                }
            }
            self.mutex.unlock();
        }
        
        if (self.is_running) {
            _ = c.AudioQueueEnqueueBuffer(queue, buffer, 0, null);
        }
    }
};
