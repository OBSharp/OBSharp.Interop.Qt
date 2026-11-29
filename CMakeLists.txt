cmake_minimum_required(VERSION 3.20)

# CMake 目标沿用项目名；原生共享库的实际产物名由 code-gen.cmake 里的
# OBSHARP_SHIM_LIBRARY_NAME（obsharp-qt-shim）决定。
project(obsharp-qt-shim LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# 准备 Qt6 依赖
include("${CMAKE_CURRENT_SOURCE_DIR}/cmake/obs-deps.cmake")

# 生成 Qt 绑定源码
include("${CMAKE_CURRENT_SOURCE_DIR}/cmake/code-gen.cmake")

# 原生库与托管绑定（含本项目自身的 CMakeLists.txt）同处一个项目目录。
add_subdirectory(src/OBSharp.Interop.Qt.runtime)
