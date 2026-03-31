const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    
    // 1. Create the module first
    const audio_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    audio_module.addIncludePath(.{ .cwd_relative = "/usr/local/Cellar/lame/3.100/include" });

    // 2. Pass the pointer to the module here
    const exe = b.addExecutable(.{
        .name = "audio_capture",
        .root_module = audio_module,
    });
    
    // 3. Frameworks should use linkFramework on macOS
    exe.linkLibC();
    exe.linkFramework("CoreFoundation");
    exe.linkFramework("CoreAudio");
    exe.linkFramework("AudioToolbox");
    
    // Add LAME support
    exe.addIncludePath(.{ .cwd_relative = "/usr/local/Cellar/lame/3.100/include" });
    exe.addLibraryPath(.{ .cwd_relative = "/usr/local/Cellar/lame/3.100/lib" });
    exe.linkSystemLibrary("mp3lame");
    
    b.installArtifact(exe);
    
    const run_cmd = b.addRunArtifact(exe);
    // Ensuring the run command depends on the installation
    run_cmd.step.dependOn(b.getInstallStep());
    
    if (b.args) |args| {
        run_cmd.addArgs(args);
    }
    
    const run_step = b.step("run", "运行音频采集程序");
    run_step.dependOn(&run_cmd.step);
}