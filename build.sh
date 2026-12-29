#!/bin/bash
# 重新编译 LiteRecorder（Command Line Tools 环境直接用 swiftc）
set -e
cd "$(dirname "$0")"
SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk
mkdir -p build
/usr/bin/swiftc -sdk "$SDK" -target x86_64-apple-macos13.0 -O \
  -o build/LiteRecorder Sources/LiteRecorder/*.swift
echo "编译完成: $(pwd)/build/LiteRecorder"
