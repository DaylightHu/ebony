const std = @import("std");

pub fn build(b: *std.Build) void {
    const optimize = b.standardOptimizeOption(.{});
    
    const emit_bench = b.option(
        bool, 
        "emit-bench", 
        "Build the benchmark executable"
        ) orelse false;
    
    const exe = b.addExecutable(.{
        .name = "ebony",
        .root_module = b.createModule(.{
            .root_source_file = b.path("main.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
        })
    });
    exe.root_module.addCSourceFile(.{ .file = b.path("terminal_size.c") });
    b.installArtifact(exe);
    
    if (emit_bench) {
        const bench = b.addExecutable(.{
            .name = "ebony-bench",
            .root_module = b.createModule(.{
                .root_source_file = b.path("benchmark.zig"),
                .target = b.graph.host,
                .optimize = optimize,               
            })            
        });
    b.installArtifact(bench);   
    }   
}