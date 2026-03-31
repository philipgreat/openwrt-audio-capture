#!/bin/bash

echo "=========================================="
echo "   音频采集程序 (macOS测试版)"
echo "=========================================="
echo ""

# 检查Zig是否安装
if ! command -v zig &> /dev/null; then
    echo "错误: Zig未安装"
    echo "请从 https://ziglang.org/download/ 下载安装"
    exit 1
fi

echo "Zig版本: $(zig version)"
echo ""

# 编译程序
echo "编译音频采集程序..."
if zig build -Doptimize=ReleaseSafe; then
    echo "编译成功!"
else
    echo "编译失败!"
    exit 1
fi

echo ""

# 创建数据目录
mkdir -p ./data/voice

# 显示配置
echo "当前配置:"
echo "------------------------------------------"
cat config.json | while IFS= read -r line; do
    echo "  $line"
done
echo "------------------------------------------"
echo ""

# 启动UDP接收测试（可选）
echo "可选: 在另一个终端运行以下命令测试UDP接收:"
echo "  nc -l -u 9000 | head -c 10240 | hexdump -C"
echo ""

# 启动音频采集
echo "启动音频采集程序..."
echo "按 Ctrl+C 停止程序"
echo ""

# 运行程序
./zig-out/bin/audio_capture
